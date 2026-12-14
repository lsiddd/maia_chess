import 'dart:async';
import 'package:dartchess/dartchess.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import '../../../core/theming/app_page_route.dart';
import '../../../core/theming/app_theme.dart';
import '../../../data/providers.dart';
import '../../../data/repositories/game_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../difficulty/presentation/opponent.dart';
import '../../hints/application/visual_hint_controller.dart';
import '../../history/domain/game_replayer.dart';
import '../../review/presentation/game_review_screen.dart';
import '../../settings/presentation/appearance_screen.dart';
import '../../tactics/application/live_threat_controller.dart';
import '../application/game_controller.dart';
import '../application/game_state.dart';
import 'board_accessibility.dart';
import 'chess_board_widget.dart';
import 'game_move_history.dart';
import 'game_toolbar.dart';
import 'game_clocks.dart';

class GameScreen extends ConsumerStatefulWidget {
  const GameScreen({super.key, this.animateOpening = false});
  final bool animateOpening;
  @override
  ConsumerState<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends ConsumerState<GameScreen>
    with WidgetsBindingObserver {
  late final GameController _controller;
  late final LiveThreatController _plans;
  bool _flipped = false;
  bool _paused = false;
  late bool _opening = widget.animateOpening;
  Animation<double>? _routeAnimation;

  void _whenVisible(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    _routeAnimation?.removeStatusListener(_whenVisible);
    _routeAnimation = null;
    if (_paused || _appearanceOpen) return;
    final opening = _opening;
    if (opening) setState(() => _opening = false);
    _controller.activateSession(playOpeningSound: opening);
  }

  bool _savingSettings = false;
  bool _appearanceOpen = false;
  bool _postGameActionPending = false;
  int _planIndex = 0;
  String? _noticeText;
  Timer? _noticeTimer;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(gameControllerProvider.notifier);
    _plans = ref.read(liveThreatControllerProvider.notifier);
    ref.listenManual(appSettingsProvider, (previous, next) {
      if (next.valueOrNull?.showAttackedPieces == true) {
        _markAttackAssistance();
      }
    }, fireImmediately: true);
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle == AppLifecycleState.paused ||
          lifecycle == AppLifecycleState.hidden) {
        didChangeAppLifecycleState(lifecycle!);
        return;
      }
      _routeAnimation = ModalRoute.of(context)?.animation;
      if (_routeAnimation == null ||
          _routeAnimation!.isCompleted ||
          MediaQuery.disableAnimationsOf(context)) {
        _whenVisible(AnimationStatus.completed);
      } else {
        _routeAnimation!.addStatusListener(_whenVisible);
      }
    });
    unawaited(WakelockPlus.enable());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_paused &&
        (state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden) &&
        !ref.read(gameControllerProvider).isGameOver) {
      setState(() => _paused = true);
      _controller.suspendSession();
      unawaited(WakelockPlus.disable());
    }
    _plans.setPaused(_paused || state != AppLifecycleState.resumed);
    _controller.setClockPaused(
      _paused ||
          state != AppLifecycleState.resumed ||
          _appearanceOpen ||
          _routeAnimation != null,
    );
    if (state != AppLifecycleState.resumed) {
      ref.read(visualHintProvider.notifier).clear();
      unawaited(_controller.cancelHint());
      unawaited(_controller.flushPersistence());
    }
  }

  @override
  void dispose() {
    _routeAnimation?.removeStatusListener(_whenVisible);
    _controller.releaseAfterNavigation();
    _noticeTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_controller.cancelHint());
    unawaited(WakelockPlus.disable());
    super.dispose();
  }

  void _notice(String message) {
    if (!mounted) return;
    _noticeTimer?.cancel();
    setState(() => _noticeText = message);
    _noticeTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => _noticeText = null);
    });
  }

  Future<void> _hint() async {
    final game = ref.read(gameControllerProvider);
    if (!game.allowsAssistance) return;
    if (game.isGameOver) {
      _notice('Game over: no move is available.');
      return;
    }
    try {
      await ref.read(visualHintProvider.notifier).toggle();
    } on HintCancelledException {
      /* Position or interaction changed. */
    } catch (_) {
      _notice('Could not calculate a hint. Tap Hint to try again.');
    }
  }

  Future<void> _settings({bool? attacks, bool? ownOnly}) async {
    if (_savingSettings || !ref.read(gameControllerProvider).allowsAssistance) {
      return;
    }
    setState(() => _savingSettings = true);
    try {
      final repository = ref.read(settingsRepositoryProvider);
      final current = await repository.get();
      await repository.save(
        current.copyWith(
          showAttackedPieces: attacks,
          ownAttackedPiecesOnly: ownOnly,
        ),
      );
    } catch (_) {
      _notice('Could not save the preference.');
    } finally {
      if (mounted) setState(() => _savingSettings = false);
    }
  }

  void _markAttackAssistance() {
    scheduleMicrotask(() {
      if (!mounted ||
          ref.read(appSettingsProvider).valueOrNull?.showAttackedPieces !=
              true) {
        return;
      }
      final game = ref.read(gameControllerProvider);
      if (game.allowsAssistance && !game.isGameOver) {
        unawaited(_controller.markAsNotEvaluated());
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final game = ref.watch(gameControllerProvider);
    final plans = ref.watch(liveThreatControllerProvider);
    final hint = ref.watch(visualHintProvider);
    final settings =
        ref.watch(appSettingsProvider).valueOrNull ?? const StoredAppSettings();
    final base = game.aiSide?.opposite ?? Side.white;
    final orientation = _flipped ? base.opposite : base;
    if (_paused) {
      return Scaffold(
        appBar: AppBar(title: const Text('Game paused')),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 580),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      game.position.turn == Side.white
                          ? 'White to move'
                          : 'Black to move',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    StaticChessBoardWidget(
                      position: game.position,
                      orientation: orientation,
                      lastMove: game.uciHistory.isEmpty
                          ? null
                          : Move.parse(game.uciHistory.last) as NormalMove?,
                    ),
                    if (game.clockEnabled) GameClocks(orientation: orientation),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: () {
                        setState(() => _paused = false);
                        _plans.setPaused(false);
                        unawaited(WakelockPlus.enable());
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted && !_paused) {
                            _whenVisible(AnimationStatus.completed);
                          }
                        });
                      },
                      icon: const Icon(Symbols.play_arrow_rounded),
                      label: const Text('Continue'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final showAttacks = game.allowsAssistance && settings.showAttackedPieces;
    final candidates = game.allowsAssistance
        ? plans.result?.threats ?? const []
        : const [];
    final selectedPlan = candidates.isEmpty
        ? null
        : candidates[_planIndex % candidates.length];
    ref.listen<GameState>(gameControllerProvider, (previous, next) {
      if (_noticeText != null &&
          (previous?.position.fen != next.position.fen ||
              previous?.aiThinking != next.aiThinking)) {
        _noticeTimer?.cancel();
        setState(() => _noticeText = null);
      }
      if (previous?.position.fen != next.position.fen) _planIndex = 0;
      if (previous?.engineError != next.engineError &&
          next.engineError != null) {
        _notice(next.engineError!);
      }
      if (previous?.persistenceError != next.persistenceError &&
          next.persistenceError != null) {
        _notice(next.persistenceError!);
      }
      if (!(previous?.isGameOver ?? false) && next.isGameOver) {
        _notice(gameResultDescription(next));
      }
      if (previous?.gameId != next.gameId &&
          next.allowsAssistance &&
          settings.showAttackedPieces &&
          !next.isGameOver) {
        _markAttackAssistance();
      }
    });
    ref.listen<LiveThreatState>(liveThreatControllerProvider, (previous, next) {
      if (next.error != null && previous?.error != next.error) {
        _notice('Analysis unavailable. Turn Plans off and on to try again.');
      }
    });
    final busy = game.aiThinking;
    const campaignToolTip = 'Unavailable in the campaign';
    final toolbar = GameActionBar(
      tools: [
        GameToolButton(
          label: 'Undo',
          icon: Symbols.undo_rounded,
          tooltip: game.allowsAssistance ? null : 'Undo · $campaignToolTip',
          onPressed: game.canUndo && !busy && !game.isGameOver
              ? _controller.undo
              : null,
        ),
        GameToolButton(
          key: const Key('hint-button'),
          label: 'Hint',
          icon: Symbols.lightbulb_rounded,
          active: game.allowsAssistance && hint != null,
          loading: game.allowsAssistance && game.hintThinking,
          tooltip: game.allowsAssistance
              ? 'Show the piece suggested by Stockfish. This makes the game unrated.'
              : 'Hint · $campaignToolTip',
          onPressed:
              game.allowsAssistance &&
                  (game.isGameOver || (!busy && !game.isAiTurn))
              ? _hint
              : null,
        ),
        GameToolButton(
          key: const Key('toggle-attacked-pieces'),
          label: 'Attacks',
          icon: Symbols.crop_free_rounded,
          active: showAttacks,
          tooltip: game.allowsAssistance ? null : 'Attacks · $campaignToolTip',
          onPressed: !game.allowsAssistance || _savingSettings
              ? null
              : () {
                  unawaited(_settings(attacks: !showAttacks));
                  if (!showAttacks && !game.isGameOver) {
                    unawaited(_controller.markAsNotEvaluated());
                  }
                },
        ),
        GameToolButton(
          key: const Key('show-opponent-threats'),
          label: 'Plans',
          icon: Symbols.trending_up_rounded,
          tooltip: game.allowsAssistance
              ? 'Opponent plans'
              : 'Plans · $campaignToolTip',
          active: game.allowsAssistance && plans.enabled,
          loading: game.allowsAssistance && plans.loading,
          onPressed: game.allowsAssistance
              ? () {
                  _planIndex = 0;
                  _plans.setEnabled(!plans.enabled);
                  if (!plans.enabled && game.position.isCheck) {
                    _notice('Get out of check before viewing opponent plans.');
                  }
                }
              : null,
        ),
      ],
      more: GameToolButton(
        label: 'More',
        icon: Symbols.more_horiz_rounded,
        onPressed: _more,
      ),
    );
    final board = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 640),
        child: ChessBoardWidget(
          holdOpening: _opening,
          orientation: orientation,
          showAttackedPieces: showAttacks,
          attackedSide: settings.ownAttackedPiecesOnly
              ? game.aiSide?.opposite ?? game.position.turn
              : null,
          hintSquare: game.allowsAssistance ? hint : null,
          threats: selectedPlan == null ? const [] : [selectedPlan],
        ),
      ),
    );
    final status = Row(
      children: [
        Expanded(
          child: _TurnStatus(
            game: game,
            onRetry: _controller.retryAiMove,
            onRetrySave: _controller.saveGame,
            notice: _noticeText,
          ),
        ),
        if (candidates.length > 1)
          IconButton(
            key: const Key('next-opponent-plan'),
            tooltip: 'Next opponent plan',
            onPressed: () => setState(
              () => _planIndex = (_planIndex + 1) % candidates.length,
            ),
            icon: FittedBox(
              child: Text(
                '${_planIndex % candidates.length + 1}/${candidates.length}',
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ),
          ),
      ],
    );
    final history = GameMoveHistory(game: game, orientation: orientation);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: MediaQuery.sizeOf(context).height < 500 ? 48 : 56,
        title: Row(
          children: [
            if (game.levelRating != null) ...[
              MaiaMark(rating: game.levelRating!, size: 32),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                game.aiSide == null
                    ? 'Local game'
                    : 'Maia · ${game.levelRating}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          if (game.isGameOver && game.gameId != null) ...[
            if (game.sanHistory.isNotEmpty)
              IconButton(
                tooltip: 'Review game',
                onPressed: _postGameActionPending
                    ? null
                    : () => _afterGame(review: true),
                icon: const Icon(Symbols.analytics_rounded),
              ),
            IconButton(
              tooltip: 'Rematch',
              onPressed: _postGameActionPending
                  ? null
                  : () => _afterGame(review: false),
              icon: const Icon(Symbols.replay_rounded),
            ),
          ],
        ],
      ),
      body: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth >= 560 &&
                  constraints.maxWidth > constraints.maxHeight) {
                return Row(
                  children: [
                    Expanded(child: board),
                    const SizedBox(width: 16),
                    SizedBox(
                      width: constraints.maxWidth < 620 ? 260 : 300,
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            status,
                            if (game.clockEnabled)
                              GameClocks(orientation: orientation),
                            const SizedBox(height: 12),
                            toolbar,
                            history,
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              }
              // On tall phones, keep context and controls next to the board.
              // The flexible board still yields space to enlarged text.
              if (constraints.maxHeight >= constraints.maxWidth + 240) {
                return Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        status,
                        if (game.clockEnabled)
                          GameClocks(orientation: orientation),
                        Flexible(
                          child: AspectRatio(aspectRatio: 1, child: board),
                        ),
                        toolbar,
                        history,
                      ],
                    ),
                  ),
                );
              }
              return Column(
                children: [
                  status,
                  if (game.clockEnabled) GameClocks(orientation: orientation),
                  Expanded(child: board),
                  toolbar,
                  history,
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Future<void> _afterGame({required bool review}) async {
    if (_postGameActionPending) return;
    final game = ref.read(gameControllerProvider);
    final id = game.gameId;
    if (id == null || !game.isGameOver) return;
    setState(() => _postGameActionPending = true);
    try {
      await _controller.flushPersistence();
      if (!mounted || ref.read(gameControllerProvider).gameId != id) return;
      if (ref.read(gameControllerProvider).persistenceError != null) {
        await _controller.saveGame();
        if (!mounted || ref.read(gameControllerProvider).gameId != id) return;
        final error = ref.read(gameControllerProvider).persistenceError;
        if (error != null) {
          _notice(error);
          return;
        }
      }
      if (!review) {
        await _controller.reset(redrawSide: true);
        return;
      }
      final saved = await ref.read(gameRepositoryProvider).getGame(id);
      if (!mounted || ref.read(gameControllerProvider).gameId != id) return;
      if (saved == null || saved.status != StoredGameStatus.completed) {
        _notice('The completed game could not be loaded.');
        return;
      }
      final replayed = await const GameReplayer().replayAsync(saved);
      if (!mounted || ref.read(gameControllerProvider).gameId != id) return;
      await Navigator.of(context).push(
        AppPageRoute<void>(
          builder: (_) => GameReviewScreen(game: saved, replayed: replayed),
        ),
      );
    } catch (error) {
      _notice(
        'Could not ${review ? 'open the review' : 'start a rematch'}: $error',
      );
    } finally {
      if (mounted) setState(() => _postGameActionPending = false);
    }
  }

  Future<void> _more() async {
    final game = ref.read(gameControllerProvider);
    final settings =
        ref.read(appSettingsProvider).valueOrNull ?? const StoredAppSettings();
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final menuAction in [
                ('flip', Symbols.swap_vert_rounded, 'Rotate board'),
                ('save', Symbols.save_rounded, 'Save game'),
                ('settings', Symbols.palette_rounded, 'Appearance'),
                if (game.allowsAssistance) ...[
                  (
                    'filter',
                    Symbols.filter_alt_rounded,
                    settings.ownAttackedPiecesOnly
                        ? 'Attacks: show all pieces'
                        : 'Attacks: my pieces only',
                  ),
                  ('help', Symbols.help_rounded, 'Tool help'),
                ],
                ('reset', Symbols.restart_alt_rounded, 'Restart'),
                if (!game.isGameOver)
                  ('resign', Symbols.flag_rounded, 'Resign'),
              ])
                ListTile(
                  iconColor: menuAction.$1 == 'resign'
                      ? Theme.of(context).colorScheme.error
                      : null,
                  textColor: menuAction.$1 == 'resign'
                      ? Theme.of(context).colorScheme.error
                      : null,
                  leading: Icon(menuAction.$2),
                  title: Text(menuAction.$3),
                  onTap: () => Navigator.pop(context, menuAction.$1),
                ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  !game.allowsAssistance
                      ? 'Hints, attacks, plans, and undo are unavailable in the campaign.'
                      : 'The game is saved automatically after every move. Assistance and undo make it unrated.',
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'flip':
        setState(() => _flipped = !_flipped);
      case 'save':
        await _controller.saveGame();
        if (!mounted) return;
        final error = ref.read(gameControllerProvider).persistenceError;
        _notice(error ?? 'Game saved.');
      case 'settings':
        _appearanceOpen = true;
        _controller.setClockPaused(true);
        try {
          await Navigator.of(
            context,
          ).push(AppPageRoute(builder: (_) => const AppearanceScreen()));
        } finally {
          _appearanceOpen = false;
          if (mounted &&
              !_paused &&
              WidgetsBinding.instance.lifecycleState ==
                  AppLifecycleState.resumed) {
            _controller.setClockPaused(false);
          }
        }
      case 'filter':
        await _settings(ownOnly: !settings.ownAttackedPiecesOnly);
      case 'help':
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Game tools'),
            content: const SingleChildScrollView(
              child: Text(
                'Hint: an amber outline marks only the piece suggested by Stockfish. Tap again to hide it.\n\n'
                'Attacks: a single square border marks an attacked piece without geometric defence; a double rounded border marks an attacked, defended piece. This does not guarantee a material gain or loss: pins and exchanges require tactical analysis.\n\n'
                'Opponent plans: an arrow shows one Stockfish option if the opponent could move now. It is not a proven threat. Use the counter to switch plans.\n\n'
                'Undo: against Maia-3, returns to your previous decision. In local play, it takes back one move. Assistance and undo make the game unrated.',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Got it'),
              ),
            ],
          ),
        );
      case 'reset':
        await _reset();
      case 'resign':
        await _resign();
    }
  }

  Future<void> _resign() async {
    final game = ref.read(gameControllerProvider);
    if (game.isGameOver) return;
    final side = game.resigningSide;
    final sideName = side == Side.white ? 'White' : 'Black';
    final opponentName = side == Side.white ? 'Black' : 'White';
    final draws = game.position.hasInsufficientMaterial(side.opposite);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          game.aiSide == null ? 'Resign as $sideName?' : 'Resign game?',
        ),
        content: Text(
          draws
              ? 'The game will end in a draw because $opponentName has insufficient mating material. This cannot be undone.'
              : '${game.aiSide == null ? opponentName : 'Maia-3'} will win. The game will stay in your history. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep playing'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Resign'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final current = ref.read(gameControllerProvider);
    if (current.gameId != game.gameId || current.resigningSide != side) return;
    await _controller.resign();
  }

  Future<void> _reset() async {
    if (ref.read(gameControllerProvider).sanHistory.isNotEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Restart game?'),
          content: const Text(
            'The current progress in this game will be lost.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Restart'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    await _controller.reset();
  }
}

class _TurnStatus extends StatelessWidget {
  const _TurnStatus({
    required this.game,
    required this.onRetry,
    required this.onRetrySave,
    this.notice,
  });
  final String? notice;
  final GameState game;
  final VoidCallback onRetry;
  final VoidCallback onRetrySave;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final turn =
        notice ??
        (game.persistenceError != null
            ? game.persistenceError!
            : game.isGameOver
            ? gameResultDescription(game)
            : game.engineError != null
            ? 'Maia-3 unavailable'
            : game.position.isCheck
            ? 'Check'
            : game.aiSide == null
            ? (game.position.turn == Side.white
                  ? 'White to move'
                  : 'Black to move')
            : game.isAiTurn
            ? 'Maia-3 to move'
            : 'Your turn');
    final mode = game.campaignMode
        ? 'Campaign'
        : game.aiSide == null
        ? 'Local'
        : 'Practice';
    return Semantics(
      key: const Key('turn-status'),
      liveRegion: true,
      label:
          '${lastMoveAnnouncement(game)} $turn. $mode. ${game.evaluated ? 'Rated' : 'Unrated'}',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 32,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppRadius.pill),
                color: game.position.isCheck || game.engineError != null
                    ? colors.error
                    : colors.primary,
              ),
            ),
            const SizedBox(width: AppSpacing.m),
            Expanded(
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Tooltip(
                      message: turn,
                      child: Text(
                        turn,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    if (MediaQuery.textScalerOf(context).scale(14) < 22)
                      Text(
                        '$mode${game.evaluated ? '' : ' · Unrated'}',
                        style: Theme.of(context).textTheme.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (game.persistenceError != null)
              IconButton(
                tooltip: 'Retry save',
                onPressed: onRetrySave,
                icon: const Icon(Symbols.save_rounded),
              )
            else if (game.engineError != null)
              IconButton(
                tooltip: 'Try again',
                onPressed: onRetry,
                icon: const Icon(Symbols.refresh_rounded),
              )
            else if (game.aiThinking)
              const Padding(
                padding: EdgeInsets.all(AppSpacing.s),
                child: SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
