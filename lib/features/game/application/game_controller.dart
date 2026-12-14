import 'dart:async';
import 'dart:math';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/difficulty_levels.dart';
import '../../../data/providers.dart';
import '../../../data/repositories/game_repository.dart';
import '../../../engine_ffi/maia_engine/maia_service.dart';
import '../../../engine_ffi/maia_engine/maia_model_asset.dart';
import '../../../engine_ffi/stockfish_engine/stockfish_analysis.dart';
import '../../../engine_ffi/stockfish_engine/stockfish_service.dart';
import '../../history/domain/game_replayer.dart';
import '../../hints/domain/hint_result.dart';
import 'game_persistence.dart';
import '../../tactics/domain/tactical_analysis.dart';
import 'game_clock.dart';
import 'game_state.dart';
import 'move_feedback.dart';
import 'time_control.dart';

typedef MaiaEngineFactory = MaiaEngine Function();
typedef StockfishEngineFactory = StockfishEngine Function();
typedef MaiaModelResolver = Future<String> Function();
typedef _HintCacheKey = ({int gameGeneration, String fen, int movetimeMs});

/// Cancellation is accepted until the replacement transaction reaches its
/// final commit check. After that point the caller waits for durability.
class GameStartRequest {
  final _cancellation = Completer<void>();
  bool _committed = false;
  void Function()? _onCancel;

  bool get isCancelled => _cancellation.isCompleted;

  void cancel() {
    if (_committed || isCancelled) return;
    _cancellation.complete();
    _onCancel?.call();
  }

  bool _commit() {
    if (isCancelled) return false;
    _committed = true;
    return true;
  }
}

/// Inject engine contracts and weights extraction so controller flows can be
/// tested without native FFI.
final maiaEngineFactoryProvider = Provider<MaiaEngineFactory>(
  (ref) => MaiaService.new,
);
final stockfishEngineFactoryProvider = Provider<StockfishEngineFactory>(
  (ref) => StockfishService.new,
);
final maiaModelResolverProvider = Provider<MaiaModelResolver>(
  (ref) => MaiaModelAsset.resolve,
);
final hintTotalTimeoutProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 120),
);
final stockfishWarmupEnabledProvider = Provider<bool>((ref) => false);

/// Coordinate rules, persistence, and engines. Maia-3 selects opponent moves;
/// Stockfish calculates hints and opponent plans. Attack highlights use
/// geometric board analysis.
class GameController extends Notifier<GameState> {
  GameController({this.onOpeningMove});

  // A table preview owns a separate controller. Only a legal move can ask
  // the parent to start a real session with its own autosave and engines.
  final void Function(NormalMove move)? onOpeningMove;

  static const _minimumMaiaReplyMs = 500;
  static const _maximumMaiaReplyMs = 1100;

  Timer? _clockTimer;
  int? _clockCheckpointMs;
  bool _clockPaused = false;

  final _random = Random();
  void Function()? _cancelMaiaReplyDelay;
  MaiaEngine? _maia;
  StockfishEngine? _stockfish;
  Future<StockfishEngine>? _stockfishStartup;

  Future<HintResult>? _hintInFlight;
  ({_HintCacheKey key, HintResult result})? _cachedHint;
  ({String fen, Future<ThreatResult> future, Completer<Never> cancellation})?
  _threatInFlight;
  int _threatGeneration = 0;
  Future<void> _stockfishSearchTail = Future.value();
  int _reviewEngineOwners = 0;
  ({int gameGeneration, String fen, ThreatResult result})? _cachedThreats;
  Completer<Never>? _hintCancellation;
  int _hintGeneration = 0;
  int _gameGeneration = 0;
  bool _promotionPending = false;
  bool _isDisposed = false;
  late final _persistence = GamePersistence(
    () => ref.read(gameRepositoryProvider),
  );
  Future<void>? _engineDisposal;
  Future<void> _gameStartTail = Future.value();
  GameStartRequest? _activeStart;

  @override
  GameState build() {
    _isDisposed = false;
    ref.onDispose(() {
      _isDisposed = true;
      _activeStart?.cancel();
      _invalidateCurrentGame();
      _hintGeneration++;
      cancelOpponentThreats();
      final cancellation = _hintCancellation;
      if (cancellation != null && !cancellation.isCompleted) {
        cancellation.completeError(
          const HintCancelledException('Controller disposed'),
        );
      }
      unawaited(_disposeEngines());
    });
    return GameState.initial();
  }

  /// Start a local two-player game and dispose engines from any previous AI
  /// game.
  Future<void> startTwoPlayers({
    bool deferActivation = false,
    TimeControl timeControl = const TimeControl(),
  }) async {
    timeControl.validate();
    _activeStart?.cancel();
    final generation = _invalidateCurrentGame();
    await _gameStartTail;
    if (!_isCurrentGame(generation)) return;
    await _cancelHint('A new game was started.');
    if (!_isCurrentGame(generation)) return;
    _disposeInBackground(_disposeEngines());
    if (!_isCurrentGame(generation)) return;
    _clockPaused = deferActivation;
    state = _withTimeControl(GameState.initial(), timeControl);
    if (await _beginPersistedGame() && _isCurrentGame(generation)) {
      _startClock();
    }
  }

  /// Start an AI game with [humanSide] against Maia-3 at [levelRating]
  /// (600–2600). Load the shared Maia-3 model and play the opening move
  /// immediately when Maia-3 is White.
  Future<bool> startVsAi({
    required Side humanSide,
    required int levelRating,
    bool campaignMode = false,
    TimeControl timeControl = const TimeControl(),
    GameStartRequest? request,
    NormalMove? openingMove,
    bool deferActivation = false,
  }) async {
    timeControl.validate();
    if (openingMove != null &&
        (humanSide != Side.white || !Chess.initial.isLegal(openingMove))) {
      throw ArgumentError.value(openingMove, 'openingMove');
    }
    DifficultyLevel.byRating(levelRating); // Validate before changing state.
    if (request?.isCancelled == true) return Future.value(false);
    _activeStart?.cancel();
    final gameGeneration = _invalidateCurrentGame();
    final startRequest = request ?? GameStartRequest();
    _activeStart = startRequest;
    startRequest._onCancel = () {
      if (!_isCurrentGame(gameGeneration)) return;
      _invalidateCurrentGame();
      if (state.aiThinking || (state.isAiTurn && !state.isGameOver)) {
        state = state.copyWith(
          aiThinking: false,
          engineError: 'Maia-3 reply interrupted. Try again to continue.',
        );
      }
      unawaited(
        _discardMaia().then<void>((_) {}, onError: (Object _, StackTrace _) {}),
      );
    };
    final operation = _gameStartTail.then(
      (_) => _prepareVsAi(
        humanSide: humanSide,
        levelRating: levelRating,
        campaignMode: campaignMode,
        timeControl: timeControl,
        generation: gameGeneration,
        request: startRequest,
        openingMove: openingMove,
        deferActivation: deferActivation,
      ),
    );
    void finish() {
      startRequest._onCancel = null;
      if (identical(_activeStart, startRequest)) _activeStart = null;
    }

    _gameStartTail = operation.then<void>((started) {
      finish();
      if (started &&
          !deferActivation &&
          openingMove != null &&
          _isCurrentGame(gameGeneration)) {
        unawaited(_maybePlayAiTurn());
      }
    }, onError: (Object _, StackTrace _) => finish());
    return Future.any<bool>([
      operation,
      startRequest._cancellation.future.then((_) => false),
    ]);
  }

  Future<bool> _prepareVsAi({
    required Side humanSide,
    required int levelRating,
    required bool campaignMode,
    required TimeControl timeControl,
    required int generation,
    required GameStartRequest request,
    required NormalMove? openingMove,
    required bool deferActivation,
  }) async {
    bool active() => _isCurrentGame(generation) && !request.isCancelled;
    Future<T> cancellable<T>(Future<T> operation) => Future.any<T>([
      operation,
      request._cancellation.future.then<T>(
        (_) => throw const GameStartCancelledException(),
      ),
    ]);
    if (!active()) return false;
    await _cancelHint('A new game was started.');
    if (!active()) return false;
    if (state.aiThinking) {
      await _discardMaia();
      if (!active()) return false;
      state = state.copyWith(
        aiThinking: false,
        engineError: 'Maia-3 reply interrupted. Try again to continue.',
      );
    }

    var candidate = _withTimeControl(GameState.initial(), timeControl).copyWith(
      aiSide: humanSide.opposite,
      levelRating: levelRating,
      campaignMode: campaignMode,
    );
    var persisting = false;
    var persisted = false;
    try {
      await cancellable(_ensureEngineLoaded(levelRating, stillNeeded: active));
      if (!active()) return false;
      candidate = candidate.copyWith(startedAtUtc: DateTime.now().toUtc());
      if (openingMove != null) {
        candidate = _stateAfterMove(
          candidate,
          openingMove,
          actor: GameMoveActor.player,
        );
      } else if (candidate.isAiTurn) {
        final uci = await cancellable(
          _maia!.getMove(
            [candidate.position],
            selfElo: levelRating,
            opponentElo: levelRating,
          ),
        );
        if (!active()) return false;
        final move = Move.parse(uci);
        if (move == null) {
          throw StateError('Maia-3 returned an invalid move: "$uci"');
        }
        candidate = _stateAfterMove(candidate, move, actor: GameMoveActor.maia);
      }
      candidate = candidate.copyWith(gameId: ref.read(gameIdFactoryProvider)());
      final snapshot = _snapshot(
        candidate,
        status: StoredGameStatus.ongoing,
        result: StoredGameResult.ongoing,
      );
      final repository = ref.read(gameRepositoryProvider);
      persisting = true;
      await _queuePersistence(() {
        if (!active()) throw const GameStartCancelledException();
        return repository.beginGame(
          snapshot,
          canCommit: () => active() && request._commit(),
        );
      });
      persisted = true;
      if (!active()) return false;
      _clockPaused = deferActivation;
      state = candidate;
      _startClock();
      if (!deferActivation && candidate.sanHistory.isNotEmpty) {
        unawaited(ref.read(moveSoundPlayerProvider)(candidate.sanHistory.last));
      }
      if (!deferActivation && !candidate.isAiTurn) {
        unawaited(_warmUpStockfish());
      }
      return true;
    } on GameStartCancelledException {
      return false;
    } catch (error) {
      if (active()) {
        state = persisting
            ? state.copyWith(
                aiThinking: false,
                persistenceError: 'Could not start autosave: $error',
              )
            : state.copyWith(aiThinking: false, engineError: 'Maia-3: $error');
      }
      return false;
    } finally {
      if (!persisted) _disposeInBackground(_discardMaia());
    }
  }

  /// Restore the sole active autosave. Replay every UCI move and check
  /// intermediate FENs before exposing state. If only the human move was
  /// saved, Maia-3 responds once; an already saved Maia-3 reply is not
  /// duplicated.
  Future<bool> restoreActiveGame({bool deferActivation = false}) async {
    _activeStart?.cancel();
    final generation = _invalidateCurrentGame();
    await _gameStartTail;
    if (!_isCurrentGame(generation)) return false;
    await _cancelHint('A saved game was restored.');
    if (!_isCurrentGame(generation)) return false;
    await _disposeEngines();
    if (!_isCurrentGame(generation)) return false;

    StoredGame? stored;
    try {
      await flushPersistence();
      if (!_isCurrentGame(generation)) return false;
      // Never replace unsaved session state with an older database snapshot.
      if (state.persistenceError != null && state.gameId != null) {
        await _persistCurrentGame();
        if (!_isCurrentGame(generation) || state.persistenceError != null) {
          return false;
        }
        if (state.isGameOver) return false;
      }
      stored = await ref.read(gameRepositoryProvider).getActiveGame();
    } catch (error) {
      if (!_isCurrentGame(generation)) return false;
      state = GameState.initial().copyWith(
        persistenceError: 'Could not open the autosave: $error',
      );
      return false;
    }
    if (!_isCurrentGame(generation) || stored == null) return false;
    late final ReplayedGame replayed;
    try {
      replayed = await const GameReplayer().replayAsync(stored);
    } catch (error) {
      if (!_isCurrentGame(generation)) return false;
      state = GameState.initial().copyWith(
        persistenceError: 'Could not restore the game: $error',
      );
      return false;
    }

    if (!_isCurrentGame(generation)) return false;
    final aiSide = stored.levelRating == null
        ? null
        : stored.playerSide?.opposite;
    _clockPaused = deferActivation;
    state = GameState(
      position: replayed.positions.last,
      positionHistory: replayed.positions
          .take(replayed.positions.length - 1)
          .toList(growable: false),
      sanHistory: stored.moves.map((move) => move.san).toList(growable: false),
      uciHistory: stored.moves.map((move) => move.uci).toList(growable: false),
      moveActorHistory: stored.moves
          .map((move) => move.actor)
          .toList(growable: false),
      moveTimeHistoryUtc: stored.moves
          .map((move) => move.playedAtUtc)
          .toList(growable: false),
      evaluated: stored.evaluated,
      aiSide: aiSide,
      levelRating: stored.levelRating,
      gameId: stored.id,
      startedAtUtc: stored.startedAtUtc,
      campaignMode: stored.campaignMode,
      clockEnabled: stored.clockEnabled,
      initialTimeMs: stored.initialTimeMs,
      incrementMs: stored.incrementMs,
      whiteTimeMs: stored.whiteTimeMs,
      blackTimeMs: stored.blackTimeMs,
    );

    if (state.isGameOver) {
      await _persistCurrentGame();
      return _isCurrentGame(generation);
    }

    if (stored.levelRating != null) {
      state = state.copyWith(aiThinking: true);
      try {
        await _ensureEngineLoaded(
          stored.levelRating!,
          stillNeeded: () => _isCurrentGame(generation),
        );
      } catch (error) {
        if (_isCurrentGame(generation)) {
          state = state.copyWith(
            aiThinking: false,
            engineError: 'Maia-3: $error',
          );
        }
        return false;
      }
      if (!_isCurrentGame(generation)) return false;
      state = state.copyWith(aiThinking: false);
      _startClock();
      return deferActivation || await _maybePlayAiTurn();
    }
    _startClock();
    return true;
  }

  /// Select, switch, or clear a piece on a tap of [square]. Play a legal
  /// destination, consulting [onPromotion] when needed. Ignore input while
  /// the AI or a promotion is active, or after game over.
  Future<void> onSquareTapped(
    Square square, {
    required Future<Role?> Function() onPromotion,
  }) async {
    if (_promotionPending ||
        state.isGameOver ||
        state.isAiTurn ||
        state.aiThinking) {
      return;
    }

    if (_hintInFlight != null) {
      final position = state.position;
      await cancelHint();
      if (_isDisposed || !identical(position, state.position)) return;
    }
    final selected = state.selectedSquare;

    if (selected == null) {
      if (_hasOwnPieceAt(square)) {
        state = state.copyWith(selectedSquare: square);
      }
      return;
    }

    if (selected == square) {
      state = state.copyWith(clearSelection: true);
      return;
    }

    final legalDestinations = state.legalDestinationsFrom(selected);
    if (!legalDestinations.contains(square)) {
      // Switch to another own piece, or clear selection on an unrelated
      // square.
      state = _hasOwnPieceAt(square)
          ? state.copyWith(selectedSquare: square)
          : state.copyWith(clearSelection: true);
      return;
    }

    final position = state.position;
    final generation = _gameGeneration;
    final promotion = state.isPromotion(selected, square)
        ? await _choosePromotion(onPromotion)
        : null;
    if (_isDisposed ||
        generation != _gameGeneration ||
        !identical(position, state.position) ||
        (state.isPromotion(selected, square) && promotion == null)) {
      return;
    }

    await _applyMove(
      NormalMove(from: selected, to: square, promotion: promotion),
      actor: GameMoveActor.player,
    );
    if (_isCurrentGame(generation)) await _maybePlayAiTurn();
  }

  /// Select the drag origin without toggling selection. Return false when
  /// interaction is unavailable.
  bool selectForDrag(Square square) {
    if (_promotionPending ||
        state.isGameOver ||
        state.isAiTurn ||
        state.aiThinking ||
        !_hasOwnPieceAt(square)) {
      return false;
    }
    unawaited(cancelHint());
    if (state.selectedSquare != square) {
      state = state.copyWith(selectedSquare: square);
    }
    return true;
  }

  /// Attempt a drag from [from] to [to], using [onPromotion] when required.
  /// Ignore illegal moves and unavailable interaction, as in
  /// [onSquareTapped].
  Future<void> attemptDragMove(
    Square from,
    Square to, {
    required Future<Role?> Function() onPromotion,
  }) async {
    if (_promotionPending ||
        state.isGameOver ||
        state.isAiTurn ||
        state.aiThinking) {
      return;
    }
    if (_hintInFlight != null) {
      final position = state.position;
      await cancelHint();
      if (_isDisposed || !identical(position, state.position)) return;
    }
    if (!_hasOwnPieceAt(from)) return;
    if (!state.legalDestinationsFrom(from).contains(to)) return;

    final position = state.position;
    final generation = _gameGeneration;
    final promotion = state.isPromotion(from, to)
        ? await _choosePromotion(onPromotion)
        : null;
    if (_isDisposed ||
        generation != _gameGeneration ||
        !identical(position, state.position) ||
        (state.isPromotion(from, to) && promotion == null)) {
      return;
    }

    await _applyMove(
      NormalMove(from: from, to: to, promotion: promotion),
      actor: GameMoveActor.player,
    );
    if (_isCurrentGame(generation)) await _maybePlayAiTurn();
  }

  Future<Role?> _choosePromotion(Future<Role?> Function() choose) async {
    _promotionPending = true;
    try {
      return await choose();
    } finally {
      _promotionPending = false;
    }
  }

  /// Validate and apply a move through the rules engine, including moves from
  /// native engines. Throw [PlayException] if the move is illegal in the
  /// current position.
  Future<void> _applyMove(Move move, {required GameMoveActor actor}) async {
    _settleClock();
    if (state.isGameOver) return;
    final next = _stateAfterMove(state, move, actor: actor);
    if (onOpeningMove != null) {
      state = next.copyWith(aiThinking: true);
      unawaited(ref.read(moveSoundPlayerProvider)(next.sanHistory.last));
      onOpeningMove!(move as NormalMove);
      return;
    }
    state = next;
    _startClock();
    unawaited(ref.read(moveSoundPlayerProvider)(next.sanHistory.last));
    await _persistCurrentGame();
  }

  GameState _stateAfterMove(
    GameState before,
    Move move, {
    required GameMoveActor actor,
  }) {
    final (newPosition, san) = before.position.makeSan(move);
    final now = DateTime.now().toUtc();
    return before.copyWith(
      whiteTimeMs: before.clockEnabled && before.position.turn == Side.white
          ? before.whiteTimeMs! + before.incrementMs
          : before.whiteTimeMs,
      blackTimeMs: before.clockEnabled && before.position.turn == Side.black
          ? before.blackTimeMs! + before.incrementMs
          : before.blackTimeMs,
      position: newPosition as Chess,
      positionHistory: [...before.positionHistory, before.position],
      sanHistory: [...before.sanHistory, san],
      uciHistory: [...before.uciHistory, move.uci],
      moveActorHistory: [...before.moveActorHistory, actor],
      moveTimeHistoryUtc: [...before.moveTimeHistoryUtc, now],
      clearSelection: true,
      clearPersistenceError: true,
    );
  }

  /// Concede as the human against Maia, or as the side to move locally.
  Future<void> resign() async {
    if (_isDisposed || _activeStart != null || state.isGameOver) return;
    _settleClock();
    if (state.isGameOver) return;
    _invalidateCurrentGame();
    _maia?.cancel();
    state = state.copyWith(
      resignedSide: state.resigningSide,
      aiThinking: false,
      hintThinking: false,
      clearSelection: true,
      clearEngineError: true,
    );
    unawaited(cancelHint());
    cancelOpponentThreats();
    _publishClock();
    await saveGame();
  }

  /// Undo one ply in local play, or return to the previous human decision
  /// against Maia-3 in free play. Mark the game unrated, excluding it from
  /// rating and streaks.
  Future<void> undo() async {
    if (state.isGameOver || !state.canUndo || state.aiThinking) {
      return;
    }
    if (_hintInFlight != null) {
      final position = state.position;
      final generation = _gameGeneration;
      await cancelHint();
      if (!_isCurrentGame(generation) || !identical(position, state.position)) {
        return;
      }
    }
    _settleClock();
    if (state.isGameOver) return;
    final history = [...state.positionHistory];
    final sanHistory = [...state.sanHistory];
    final uciHistory = [...state.uciHistory];
    final actorHistory = [...state.moveActorHistory];
    final timeHistory = [...state.moveTimeHistoryUtc];

    var previousPosition = history.removeLast();
    sanHistory.removeLast();
    uciHistory.removeLast();
    actorHistory.removeLast();
    timeHistory.removeLast();

    // Against Maia-3, keep undoing until the turn returns to the human player.
    if (state.aiSide != null) {
      while (history.isNotEmpty && previousPosition.turn == state.aiSide) {
        previousPosition = history.removeLast();
        sanHistory.removeLast();
        uciHistory.removeLast();
        actorHistory.removeLast();
        timeHistory.removeLast();
      }
    }

    state = state.copyWith(
      position: previousPosition,
      positionHistory: history,
      sanHistory: sanHistory,
      uciHistory: uciHistory,
      moveActorHistory: actorHistory,
      moveTimeHistoryUtc: timeHistory,
      clearSelection: true,
      evaluated: false,
    );
    // Undo retains the remaining balances; it never refunds time or adds increment.
    _startClock();
    await _persistCurrentGame();
  }

  /// Mark the game unrated without changing the board; persist the
  /// eligibility change before assistance is delivered.
  Future<bool> markAsNotEvaluated() async {
    if (!state.allowsAssistance) return false;
    if (state.evaluated) state = state.copyWith(evaluated: false);
    // A prior request may have changed memory while its write failed or is
    // still pending. Every assistance request must await a durable snapshot.
    return _persistCurrentGame();
  }

  Future<void> _persistAssistanceEligibility() async {
    if (!await markAsNotEvaluated()) {
      throw StateError('Could not save the unrated game. Try again.');
    }
  }

  /// Calculate a legal Stockfish move for the captured request position.
  /// Assistance makes the game unrated even if the search fails.
  Future<HintResult> getHint({
    int stockfishMovetimeMs = StockfishEngine.defaultMovetimeMs,
  }) {
    if (!state.allowsAssistance) {
      return Future.error(StateError('Hints are unavailable in the campaign.'));
    }
    final existing = _hintInFlight;
    if (existing != null) return existing;
    if (stockfishMovetimeMs <= 0) {
      return Future.error(
        ArgumentError.value(
          stockfishMovetimeMs,
          'stockfishMovetimeMs',
          'must be positive',
        ),
      );
    }

    if (_promotionPending ||
        state.aiThinking ||
        state.hintThinking ||
        state.isAiTurn ||
        state.isGameOver) {
      return Future.error(
        StateError('Hints are unavailable at this point in the game.'),
      );
    }

    // Requesting assistance changes eligibility immediately, so engine
    // failure cannot reverse the game rule.
    final evaluationPersistence = _persistAssistanceEligibility();

    final position = state.position;
    cancelOpponentThreats();
    final generation = ++_hintGeneration;
    final cancellation = Completer<Never>();
    _hintCancellation = cancellation;
    state = state.copyWith(hintThinking: true, clearEngineError: true);

    final calculation = _calculateHint(
      position: position,
      stockfishMovetimeMs: stockfishMovetimeMs,
      generation: generation,
      prerequisite: evaluationPersistence,
    );
    final raced = Future.any<HintResult>([calculation, cancellation.future]);
    final timeout = ref.read(hintTotalTimeoutProvider);
    late final Future<HintResult> exposed;
    exposed = raced.timeout(
      timeout,
      onTimeout: () async {
        await _abortHintAfterFailure(generation);
        throw TimeoutException(
          'The hint exceeded the total timeout of ${timeout.inSeconds}s',
        );
      },
    );
    _hintInFlight = exposed;

    // Clean up on success and failure without creating an unobserved error
    // future, as an unawaited `whenComplete` could do.
    unawaited(
      exposed.then<void>(
        (_) => _finishHint(exposed),
        onError: (Object error, StackTrace stackTrace) => _finishHint(exposed),
      ),
    );
    return exposed;
  }

  /// Analyse the captured hypothetical opponent position without blocking
  /// moves. Discard stale results and serialise Stockfish searches, including
  /// hints requested during analysis.
  Future<ThreatResult> getOpponentThreats() {
    if (!state.allowsAssistance) {
      return Future.error(
        StateError('Opponent plans are unavailable in the campaign.'),
      );
    }
    if (_promotionPending ||
        state.aiThinking ||
        state.hintThinking ||
        state.isAiTurn ||
        state.isGameOver ||
        state.position.isCheck) {
      return Future.error(
        StateError('Analysis is unavailable in this position.'),
      );
    }
    final fen = state.position.fen;
    final pending = _threatInFlight;
    if (pending != null && pending.fen == fen) return pending.future;
    cancelOpponentThreats();
    final generation = _threatGeneration;
    final gameGeneration = _gameGeneration;
    final position = opponentThreatPosition(state.position);
    final prerequisite = _persistAssistanceEligibility();
    final cancellation = Completer<Never>();
    final future = Future.any<ThreatResult>([
      _calculateThreats(
        position,
        fen,
        generation,
        gameGeneration,
        prerequisite,
      ),
      cancellation.future,
    ]);
    _threatInFlight = (fen: fen, future: future, cancellation: cancellation);
    void finish() {
      if (identical(_threatInFlight?.future, future)) _threatInFlight = null;
    }

    unawaited(
      future.then<void>(
        (_) => finish(),
        onError: (Object _, StackTrace _) => finish(),
      ),
    );
    return future;
  }

  /// Cancel result delivery and queued searches. An active native search runs
  /// to its configured budget (normally one second), subject to service
  /// timeouts; avoid recreating the engine after every move.
  void cancelOpponentThreats() {
    _threatGeneration++;
    final cancellation = _threatInFlight?.cancellation;
    _threatInFlight = null;
    if (cancellation != null && !cancellation.isCompleted) {
      cancellation.completeError(
        const HintCancelledException('The opponent-plan position changed.'),
      );
    }
  }

  void _ensureThreatActive(int generation, int gameGeneration, String fen) {
    if (_isDisposed ||
        generation != _threatGeneration ||
        gameGeneration != _gameGeneration ||
        state.position.fen != fen ||
        state.hintThinking ||
        state.aiThinking ||
        state.isAiTurn ||
        state.isGameOver) {
      throw const HintCancelledException('The opponent-plan position changed.');
    }
  }

  Future<ThreatResult> _calculateThreats(
    Chess position,
    String fen,
    int generation,
    int gameGeneration,
    Future<void> prerequisite,
  ) async {
    await prerequisite;
    void ensureActive() => _ensureThreatActive(generation, gameGeneration, fen);
    final result = await _queueStockfishSearch(() async {
      ensureActive();
      final cached = _cachedThreats;
      if (cached != null &&
          cached.gameGeneration == gameGeneration &&
          cached.fen == fen) {
        return cached.result;
      }
      if (position.legalMoves.values.every((moves) => moves.isEmpty)) {
        return ThreatResult(position: position, threats: const []);
      }
      StockfishEngine? engine;
      try {
        return await (() async {
          final startup = _ensureStockfishLoaded();
          engine = _stockfish;
          engine = await startup;
          ensureActive();
          final lines = await engine!.getTopMoves(position.fen);
          ensureActive();
          return ThreatResult.fromLines(position, lines);
        })().timeout(ref.read(hintTotalTimeoutProvider));
      } on HintCancelledException {
        rethrow;
      } catch (_) {
        // An analysis failure must not dispose Maia-3 while it may be replying.
        final currentRequest =
            generation == _threatGeneration &&
            gameGeneration == _gameGeneration;
        final failedEngine = engine ?? (currentRequest ? _stockfish : null);
        if (failedEngine != null && identical(_stockfish, failedEngine)) {
          _stockfish = null;
          _stockfishStartup = null;
          await _trackEngineDisposal([failedEngine.dispose()]);
        }
        rethrow;
      }
    });
    ensureActive();
    _cachedThreats = (gameGeneration: gameGeneration, fen: fen, result: result);
    return result;
  }

  Future<T> _queueStockfishSearch<T>(Future<T> Function() search) {
    final operation = _stockfishSearchTail.then((_) => search());
    _stockfishSearchTail = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  /// Share the native singleton and queue without changing live-game state.
  /// The review route holds a lease until its analysis requests are cancelled.
  void Function() acquireStockfishForReview() {
    if (_isDisposed) throw StateError('Controller disposed');
    final generation = _gameGeneration;
    _reviewEngineOwners++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (!_isCurrentGame(generation)) return;
      if (--_reviewEngineOwners == 0) {
        _disposeInBackground(_discardStockfish());
      }
    };
  }

  Future<List<StockfishLine>> searchStockfishForReview({
    required String fen,
    required String initialFen,
    required List<String> moves,
    required int count,
    required int movetimeMs,
    required void Function() ensureActive,
  }) => _queueStockfishSearch(() async {
    ensureActive();
    final engine = await _ensureStockfishLoaded();
    ensureActive();
    final lines = await (engine is StockfishService
        ? engine.getTopMovesWithHistory(
            initialFen,
            moves,
            count: count,
            movetimeMs: movetimeMs,
          )
        : engine.getTopMoves(fen, count: count, movetimeMs: movetimeMs));
    ensureActive();
    if (!identical(_stockfish, engine)) {
      throw StateError('Stockfish became unavailable during review.');
    }
    return lines;
  });

  Future<HintResult> _calculateHint({
    required Chess position,
    required int stockfishMovetimeMs,
    required int generation,
    required Future<void> prerequisite,
  }) async {
    try {
      await prerequisite;
      _ensureHintActive(generation);
      final key = (
        gameGeneration: _gameGeneration,
        fen: position.fen,
        movetimeMs: stockfishMovetimeMs,
      );
      final cached = _cachedHint;
      if (cached != null && cached.key == key) {
        return cached.result;
      }

      final uci = await _calculateStockfishHint(
        position,
        stockfishMovetimeMs,
        generation,
      );
      _ensureHintActive(generation);
      final move = Move.parse(uci);
      if (move is! NormalMove) throw StateError('Invalid hint move.');
      final result = HintResult(
        fen: position.fen,
        move: move,
        stockfishSan: _sanFor(position, uci),
      );
      _cachedHint = (key: key, result: result);
      return result;
    } on HintCancelledException {
      rethrow;
    } catch (_) {
      await _abortHintAfterFailure(generation);
      rethrow;
    }
  }

  Future<String> _calculateStockfishHint(
    Chess position,
    int movetimeMs,
    int generation,
  ) async {
    final uci = await _queueStockfishSearch(() async {
      _ensureHintActive(generation);
      final engine = await _ensureStockfishLoaded();
      _ensureHintActive(generation);
      return engine.getBestMove(position.fen, movetimeMs: movetimeMs);
    });
    _ensureHintActive(generation);
    return uci;
  }

  /// Convert UCI to SAN using the position captured at request time, never
  /// the state at search completion.
  String _sanFor(Chess position, String uci) {
    final move = Move.parse(uci);
    if (move == null) {
      throw StateError('Engine returned invalid UCI: "$uci"');
    }
    try {
      final (_, san) = position.makeSan(move);
      return san;
    } on PlayException catch (error) {
      throw StateError(
        'Engine returned illegal move "$uci" for ${position.fen}: $error',
      );
    }
  }

  /// Restart from the initial position, preserving local/AI mode, level, and
  /// campaign mode.
  Future<void> reset({bool redrawSide = false}) async {
    _activeStart?.cancel();
    _settleClock();
    final generation = _invalidateCurrentGame();
    await _gameStartTail;
    if (!_isCurrentGame(generation)) return;
    await _cancelHint('The game was restarted.');
    if (!_isCurrentGame(generation)) return;
    if (state.aiThinking) {
      await _discardMaia();
      if (!_isCurrentGame(generation)) return;
      state = state.copyWith(
        aiThinking: false,
        engineError: 'Maia-3 reply interrupted. Try again to continue.',
      );
    }
    final previous = state;
    final candidate = _withTimeControl(GameState.initial(), state.timeControl)
        .copyWith(
          aiSide: redrawSide && state.aiSide != null
              ? (_random.nextBool() ? Side.white : Side.black)
              : state.aiSide,
          levelRating: state.levelRating,
          campaignMode: state.campaignMode,
          gameId: ref.read(gameIdFactoryProvider)(),
          startedAtUtc: DateTime.now().toUtc(),
        );
    final snapshot = _snapshot(
      candidate,
      status: StoredGameStatus.ongoing,
      result: StoredGameResult.ongoing,
    );
    final repository = ref.read(gameRepositoryProvider);
    try {
      await _queuePersistence(
        () => repository.beginGame(
          snapshot,
          // Interaction or another navigation can supersede a pending reset.
          canCommit: () =>
              _isCurrentGame(generation) && identical(state, previous),
        ),
      );
    } on GameStartCancelledException {
      if (_isCurrentGame(generation)) _startClock();
      return;
    } catch (error) {
      if (_isCurrentGame(generation)) {
        state = state.copyWith(
          persistenceError: 'Could not start autosave: $error',
        );
        _startClock();
      }
      return;
    }
    if (!_isCurrentGame(generation)) return;
    state = candidate;
    _startClock();
    await _maybePlayAiTurn();
  }

  /// Retry a failed AI reply without resetting the game. The failed engine is
  /// replaced on retry; the synchronous thinking flag prevents duplicate
  /// searches from rapid taps.
  Future<void> retryAiMove() async {
    if (state.engineError == null ||
        state.aiThinking ||
        state.hintThinking ||
        !state.isAiTurn ||
        state.isGameOver) {
      return;
    }
    await _maybePlayAiTurn();
  }

  Future<bool> _maybePlayAiTurn() async {
    if (_isDisposed || _activeStart != null || state.aiThinking) return false;
    if (state.levelRating != null && !state.isGameOver) {
      unawaited(_warmUpStockfish());
    }
    if (!state.isAiTurn || state.isGameOver) return true;

    final gameGeneration = _gameGeneration;
    final fen = state.position.fen;
    // Start the wait alongside the search so slow searches add no delay.
    final replyDelay = Completer<void>();
    final timer = Timer(
      Duration(
        milliseconds:
            _minimumMaiaReplyMs +
            _random.nextInt(_maximumMaiaReplyMs - _minimumMaiaReplyMs + 1),
      ),
      replyDelay.complete,
    );
    void cancelDelay() {
      if (replyDelay.isCompleted) return;
      timer.cancel();
      replyDelay.complete();
    }

    _cancelMaiaReplyDelay = cancelDelay;
    state = state.copyWith(aiThinking: true, clearEngineError: true);
    try {
      final levelRating = state.levelRating!;
      if (_maia?.isReady != true) {
        _settleClock();
        _stopClock();
        _publishClock();
        if (!_isCurrentGame(gameGeneration)) return false;
      }
      await _ensureEngineLoaded(
        levelRating,
        stillNeeded: () => _isCurrentGame(gameGeneration),
      );
      if (!_isCurrentGame(gameGeneration)) return false;
      _startClock();
      final uci = await _maia!.getMove(
        [...state.positionHistory, state.position],
        selfElo: levelRating,
        opponentElo: levelRating,
      );
      final move = Move.parse(uci);
      if (move == null) {
        throw StateError('Maia-3 returned an invalid move: "$uci"');
      }
      await replyDelay.future;
      // Check generation and FEN as well as turn, so a late reply cannot
      // affect a restarted game.
      if (_isCurrentGame(gameGeneration) &&
          state.isAiTurn &&
          !state.isGameOver &&
          state.position.fen == fen) {
        await _applyMove(move, actor: GameMoveActor.maia);
        return true;
      }
      return false;
    } catch (e) {
      if (_isCurrentGame(gameGeneration)) {
        _settleClock();
        _stopClock();
        _publishClock();
        final failedEngine = _maia;
        _maia = null;
        var errorMessage = 'Maia-3: $e';
        if (failedEngine != null) {
          try {
            await _trackEngineDisposal([failedEngine.dispose()]);
          } catch (shutdownError) {
            // Cleanup failure must not prevent the player from retrying.
            errorMessage =
                '$errorMessage\nEngine shutdown failed: $shutdownError';
          }
        }
        if (!_isCurrentGame(gameGeneration)) return false;
        state = state.copyWith(engineError: errorMessage);
        _publishClock();
        await _persistCurrentGame();
      }
      return false;
    } finally {
      cancelDelay();
      if (_isCurrentGame(gameGeneration)) {
        _cancelMaiaReplyDelay = null;
        state = state.copyWith(aiThinking: false);
        _startClock();
      }
    }
  }

  Future<void> _ensureEngineLoaded(
    int levelRating, {
    bool Function()? stillNeeded,
  }) async {
    void ensureActive() {
      if (_isDisposed || stillNeeded?.call() == false) {
        throw const GameStartCancelledException();
      }
    }

    ensureActive();
    final disposal = _engineDisposal;
    if (disposal != null) {
      await disposal.timeout(const Duration(seconds: 30));
    }
    ensureActive();
    if (_maia?.isReady == true) return;

    final previous = _maia;
    _maia = null;
    if (previous != null) {
      await _trackEngineDisposal([previous.dispose()]);
    }
    ensureActive();

    DifficultyLevel.byRating(levelRating);
    final engine = ref.read(maiaEngineFactoryProvider)();
    _maia = engine;
    try {
      final weightsPath = await ref.read(maiaModelResolverProvider)();
      ensureActive();
      if (!identical(_maia, engine)) {
        throw StateError('Maia-3 engine was disposed during startup');
      }
      await engine.init(weightsPath).timeout(const Duration(seconds: 30));
      ensureActive();
      if (!identical(_maia, engine) || !engine.isReady) {
        throw StateError('Maia-3 engine was not ready after startup');
      }
    } catch (_) {
      if (identical(_maia, engine)) {
        _maia = null;
        _disposeInBackground(_trackEngineDisposal([engine.dispose()]));
      }
      rethrow;
    }
  }

  /// Warm up Stockfish NNUE on Android while the player views or plays the
  /// game. An optional warmup failure does not interrupt play; the next hint
  /// retries startup.
  Future<void> _warmUpStockfish() async {
    if (_isDisposed ||
        !state.allowsAssistance ||
        !ref.read(stockfishWarmupEnabledProvider)) {
      return;
    }
    try {
      await _ensureStockfishLoaded();
    } on Object {
      // _initializeStockfish has already disposed the failed engine.
    }
  }

  Future<StockfishEngine> _ensureStockfishLoaded() {
    if (_isDisposed) {
      return Future.error(const HintCancelledException('Controller disposed'));
    }
    final disposal = _engineDisposal;
    if (disposal != null) {
      return disposal.then((_) => _ensureStockfishLoaded());
    }
    final pending = _stockfishStartup;
    if (pending != null) return pending;
    final engine = _stockfish ??= ref.read(stockfishEngineFactoryProvider)();
    if (engine.isReady) return Future.value(engine);

    final loading = _initializeStockfish(engine);
    _stockfishStartup = loading;
    void finish() {
      if (identical(_stockfishStartup, loading)) _stockfishStartup = null;
    }

    unawaited(
      loading.then<void>(
        (_) => finish(),
        onError: (Object error, StackTrace stackTrace) => finish(),
      ),
    );
    return loading;
  }

  Future<StockfishEngine> _initializeStockfish(StockfishEngine engine) async {
    try {
      await engine.init();
      if (!identical(_stockfish, engine) || !engine.isReady) {
        throw StateError('Stockfish was disposed during startup');
      }
      return engine;
    } catch (_) {
      if (identical(_stockfish, engine)) {
        _stockfish = null;
        await engine.dispose();
      }
      rethrow;
    }
  }

  void _ensureHintActive(int generation) {
    if (generation != _hintGeneration) {
      throw const HintCancelledException('The hint was cancelled.');
    }
  }

  void _finishHint(Future<Object> operation) {
    if (!identical(_hintInFlight, operation)) return;
    _hintInFlight = null;
    _hintCancellation = null;
    if (!_isDisposed && state.hintThinking) {
      state = state.copyWith(hintThinking: false);
    }
  }

  /// Cancel a pending hint on interaction, screen exit, or app suspension.
  Future<void> cancelHint() => _hintInFlight == null
      ? Future.value()
      : _cancelHint('The hint was cancelled.');

  Future<void> _cancelHint(String reason) async {
    cancelOpponentThreats();
    if (_hintInFlight == null) return;
    _hintGeneration++;
    final cancellation = _hintCancellation;
    if (cancellation != null && !cancellation.isCompleted) {
      cancellation.completeError(HintCancelledException(reason));
    }
    await _discardStockfish();
  }

  Future<void> _abortHintAfterFailure(int generation) async {
    if (generation != _hintGeneration) return;
    _hintGeneration++;
    await _discardStockfish();
  }

  Future<void> _discardStockfish() {
    final engine = _stockfish;
    _stockfish = null;
    _stockfishStartup = null;
    _stockfishSearchTail = Future.value();
    _cachedHint = null;
    _cachedThreats = null;
    return _trackEngineDisposal([if (engine != null) engine.dispose()]);
  }

  Future<void> _disposeEngines() {
    final maia = _maia;
    final stockfish = _stockfish;
    _maia = null;
    _stockfish = null;
    _stockfishStartup = null;
    _cachedHint = null;
    _cachedThreats = null;
    return _trackEngineDisposal([
      if (maia != null) maia.dispose(),
      if (stockfish != null) stockfish.dispose(),
    ]);
  }

  // Local chess does not depend on native shutdown. Keep the shutdown tracked
  // so a subsequent AI session still cannot reuse native resources too early.
  void _disposeInBackground(Future<void> disposal) {
    final generation = _gameGeneration;
    unawaited(
      disposal.catchError((Object error) {
        if (_isCurrentGame(generation)) {
          state = state.copyWith(engineError: 'Engine shutdown failed: $error');
        }
      }),
    );
  }

  Future<void> _trackEngineDisposal(List<Future<void>> operations) {
    final previous = _engineDisposal;
    if (operations.isEmpty) return previous ?? Future.value();
    late final Future<void> disposal;
    disposal = Future.wait<void>([?previous, ...operations])
        .then<void>((_) {})
        .whenComplete(() {
          if (identical(_engineDisposal, disposal)) _engineDisposal = null;
        });
    _engineDisposal = disposal;
    return disposal;
  }

  Future<void> _discardMaia() {
    final maia = _maia;
    _maia = null;
    return _trackEngineDisposal([if (maia != null) maia.dispose()]);
  }

  Future<bool> _beginPersistedGame({Side? playerSide}) async {
    if (_isDisposed) return false;
    final generation = _gameGeneration;
    final id = ref.read(gameIdFactoryProvider)();
    final now = DateTime.now().toUtc();
    state = state.copyWith(
      gameId: id,
      startedAtUtc: now,
      clearPersistenceError: true,
    );
    final snapshot = _snapshot(
      state,
      status: StoredGameStatus.ongoing,
      result: StoredGameResult.ongoing,
    );
    try {
      await _queuePersistence(
        () => !_isCurrentGame(generation)
            ? Future.value()
            : ref
                  .read(gameRepositoryProvider)
                  .beginGame(
                    StoredGame(
                      id: snapshot.id,
                      startedAtUtc: snapshot.startedAtUtc,
                      lastModifiedAtUtc: snapshot.lastModifiedAtUtc,
                      status: snapshot.status,
                      levelRating: snapshot.levelRating,
                      playerSide: playerSide,
                      result: snapshot.result,
                      evaluated: snapshot.evaluated,
                      campaignMode: snapshot.campaignMode,
                      initialFen: snapshot.initialFen,
                      currentFen: snapshot.currentFen,
                      pgn: snapshot.pgn,
                      clockEnabled: snapshot.clockEnabled,
                      initialTimeMs: snapshot.initialTimeMs,
                      incrementMs: snapshot.incrementMs,
                      whiteTimeMs: snapshot.whiteTimeMs,
                      blackTimeMs: snapshot.blackTimeMs,
                      moves: snapshot.moves,
                    ),
                  ),
      );
      return _isCurrentGame(generation) && state.gameId == id;
    } catch (error) {
      if (!_isDisposed && state.gameId == id) {
        state = state.copyWith(
          clearGameId: true,
          persistenceError: 'Could not start autosave: $error',
        );
      }
      return false;
    }
  }

  Future<bool> _persistCurrentGame() async {
    // Unsaved local sessions have no rated autosave that could be restored.
    if (state.gameId == null || state.startedAtUtc == null) return true;
    final snapshotState = state;
    final completed = snapshotState.isGameOver;
    final snapshot = _snapshot(
      snapshotState,
      status: completed ? StoredGameStatus.completed : StoredGameStatus.ongoing,
      result: completed
          ? _storedResult(snapshotState.result)
          : StoredGameResult.ongoing,
      termination: completed ? _termination(snapshotState) : null,
    );
    try {
      await _persistence.save(snapshot);
      if (!_isDisposed &&
          state.gameId == snapshot.id &&
          state.persistenceError != null) {
        state = state.copyWith(clearPersistenceError: true);
      }
      return true;
    } catch (error) {
      if (!_isDisposed && state.gameId == snapshot.id) {
        state = state.copyWith(persistenceError: 'Autosave failed: $error');
      }
      return false;
    }
  }

  StoredGame _snapshot(
    GameState game, {
    required StoredGameStatus status,
    required StoredGameResult result,
    GameTermination? termination,
  }) => _persistence.snapshot(
    game,
    status: status,
    result: result,
    termination: termination,
  );

  Future<void> _queuePersistence(Future<void> Function() action) =>
      _persistence.enqueue(action);

  StoredGameResult _storedResult(GameResult result) => switch (result) {
    GameResult.emAndamento => StoredGameResult.ongoing,
    GameResult.vitoriaBrancas => StoredGameResult.whiteWin,
    GameResult.vitoriaPretas => StoredGameResult.blackWin,
    GameResult.empate => StoredGameResult.draw,
  };

  GameTermination _termination(GameState game) =>
      game.termination ?? GameTermination.unknown;

  /// Explicitly persist the current state; per-move autosave remains active.
  Future<void> saveGame() async {
    _settleClock();
    state = state.copyWith(clearPersistenceError: true);
    if (state.gameId == null &&
        !await _beginPersistedGame(playerSide: state.aiSide?.opposite)) {
      return;
    }
    await _persistCurrentGame();
  }

  /// Wait for queued writes, for tests and flows requiring deterministic
  /// durability.
  Future<void> flushPersistence() => _persistence.flush();

  /// Await cancellation and engine cleanup for integration tests and other
  /// flows using the native singletons. Service shutdown timeouts still
  /// apply.
  void releaseAfterNavigation() {
    final generation = _gameGeneration;
    scheduleMicrotask(() {
      if (_isCurrentGame(generation)) unawaited(releaseSessionResources());
    });
  }

  Future<void> releaseSessionResources() async {
    setClockPaused(true);
    final generation = _gameGeneration;
    await flushPersistence();
    if (!_isCurrentGame(generation)) return;
    state = state.copyWith(aiThinking: false);
    try {
      await shutdownEngines();
    } catch (error) {
      if (!_isDisposed && _gameGeneration == generation + 1) {
        state = state.copyWith(engineError: 'Engine shutdown failed: $error');
      }
    }
  }

  Future<void> shutdownEngines() async {
    _activeStart?.cancel();
    _invalidateCurrentGame();
    await _gameStartTail;
    await _cancelHint('The engines were shut down.');
    await _disposeEngines();
  }

  GameState _withTimeControl(GameState game, TimeControl control) =>
      game.copyWith(
        clockEnabled: control.enabled,
        initialTimeMs: control.enabled ? control.initialTimeMs : null,
        incrementMs: control.enabled ? control.incrementSeconds * 1000 : 0,
        whiteTimeMs: control.enabled ? control.startingTimeMs : null,
        blackTimeMs: control.enabled ? control.startingTimeMs : null,
      );

  /// Invalidate both delayed and in-flight replies before the app can be
  /// suspended. The last persisted position is the one shown on return.
  void suspendSession() {
    if (_isDisposed || state.isGameOver) return;
    setClockPaused(true);
    _invalidateCurrentGame();
    _maia?.cancel();
    cancelOpponentThreats();
    unawaited(cancelHint());
    state = state.copyWith(aiThinking: false, clearSelection: true);
  }

  void activateSession({bool playOpeningSound = false}) {
    if (_isDisposed || state.isGameOver) return;
    setClockPaused(false);
    if (playOpeningSound && state.sanHistory.length == 1) {
      unawaited(ref.read(moveSoundPlayerProvider)(state.sanHistory.single));
    }
    if (state.engineError == null && state.isAiTurn) {
      unawaited(_maybePlayAiTurn());
    }
  }

  /// Offline games pause while the app is backgrounded or the board is closed.
  /// Engine replies already in flight may finish, but do not consume paused time.
  void setClockPaused(bool paused) {
    if (_isDisposed || _clockPaused == paused) return;
    if (!state.clockEnabled) {
      _clockPaused = paused;
      return;
    }
    _settleClock();
    _clockPaused = paused;
    if (paused) {
      _stopClock();
      _publishClock();
      if (state.clockEnabled) unawaited(_persistCurrentGame());
    } else {
      _startClock();
    }
  }

  void _stopClock() {
    _clockTimer?.cancel();
    _clockTimer = null;
    _clockCheckpointMs = null;
  }

  void _startClock() {
    final waitingForSave = state.aiThinking && !state.isAiTurn;
    if (state.isGameOver || waitingForSave) _stopClock();
    if (_clockTimer != null) {
      _publishClock();
      return;
    }
    if (!_clockPaused &&
        state.clockEnabled &&
        !state.isGameOver &&
        state.engineError == null &&
        !waitingForSave) {
      _clockCheckpointMs = ref.read(clockNowMsProvider)();
      _clockTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
        if (_isDisposed) return;
        final reading = _clockReading();
        if (reading.whiteMs == 0 || reading.blackMs == 0) {
          _settleClock();
        } else {
          ref.read(gameClockProvider.notifier).state = reading;
        }
      });
    }
    _publishClock();
  }

  ClockReading _clockReading() {
    final checkpoint = _clockCheckpointMs;
    final elapsed = checkpoint == null
        ? 0
        : max(0, ref.read(clockNowMsProvider)() - checkpoint);
    return ClockReading(
      whiteMs: max(
        0,
        (state.whiteTimeMs ?? 0) -
            (state.position.turn == Side.white ? elapsed : 0),
      ),
      blackMs: max(
        0,
        (state.blackTimeMs ?? 0) -
            (state.position.turn == Side.black ? elapsed : 0),
      ),
      runningSide: checkpoint == null ? null : state.position.turn,
    );
  }

  void _publishClock() {
    ref.read(gameClockProvider.notifier).state = state.clockEnabled
        ? _clockReading()
        : null;
  }

  void _settleClock() {
    if (_clockCheckpointMs == null) return;
    final reading = _clockReading();
    _clockCheckpointMs = ref.read(clockNowMsProvider)();
    state = state.copyWith(
      whiteTimeMs: reading.whiteMs,
      blackTimeMs: reading.blackMs,
    );
    if (state.flaggedSide != null) {
      // Reject late engine replies and promotion dialogs after flag fall.
      _invalidateCurrentGame();
      state = state.copyWith(aiThinking: false, clearSelection: true);
      unawaited(cancelHint());
      cancelOpponentThreats();
      unawaited(_persistCurrentGame());
    }
    _publishClock();
  }

  bool _hasOwnPieceAt(Square square) {
    final piece = state.position.board.pieceAt(square);
    return piece != null && piece.color == state.position.turn;
  }

  int _invalidateCurrentGame() {
    _stopClock();
    _gameGeneration++;
    _reviewEngineOwners = 0;
    _cancelMaiaReplyDelay?.call();
    _cancelMaiaReplyDelay = null;
    return _gameGeneration;
  }

  bool _isCurrentGame(int generation) =>
      !_isDisposed && generation == _gameGeneration;
}

class HintCancelledException implements Exception {
  const HintCancelledException(this.message);

  final String message;

  @override
  String toString() => 'HintCancelledException: $message';
}

final gameControllerProvider = NotifierProvider<GameController, GameState>(
  GameController.new,
);
