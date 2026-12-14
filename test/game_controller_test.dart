import 'dart:async';

import 'package:dartchess/dartchess.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:maia_chess/core/constants/difficulty_levels.dart';
import 'package:maia_chess/data/providers.dart';
import 'package:maia_chess/data/repositories/game_repository.dart';
import 'package:maia_chess/engine_ffi/maia_engine/maia_service.dart';
import 'package:maia_chess/engine_ffi/stockfish_engine/stockfish_service.dart';
import 'package:maia_chess/engine_ffi/stockfish_engine/stockfish_analysis.dart';
import 'package:maia_chess/features/game/application/game_controller.dart';
import 'package:maia_chess/features/game/application/game_state.dart';

void main() {
  Future<Role?> noPromotion() async => null;

  group('game rules and state', () {
    test('detects checkmate in Scholar\'s Mate', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(gameControllerProvider.notifier);

      for (final uci in [
        'e2e4',
        'e7e5',
        'd1h5',
        'b8c6',
        'f1c4',
        'g8f6',
        'h5f7',
      ]) {
        final move = NormalMove.fromUci(uci);
        await controller.attemptDragMove(
          move.from,
          move.to,
          onPromotion: noPromotion,
        );
      }

      final state = container.read(gameControllerProvider);
      expect(state.isGameOver, isTrue);
      expect(state.result, GameResult.vitoriaBrancas);
      expect(state.sanHistory.last, 'Qxf7#');
    });

    test('detects stalemate and insufficient material', () {
      final stalemate = _stateFromFen('8/8/8/8/8/1pk5/p7/K7 w - - 0 70');
      expect(stalemate.position.isStalemate, isTrue);
      expect(stalemate.isGameOver, isTrue);
      expect(stalemate.result, GameResult.empate);

      final insufficient = _stateFromFen('8/8/8/8/6k1/2N5/2K5/8 w - - 0 1');
      expect(insufficient.position.isInsufficientMaterial, isTrue);
      expect(insufficient.isGameOver, isTrue);
      expect(insufficient.result, GameResult.empate);
    });

    test('adjudicates a draw by the fifty-move rule', () {
      final state = _stateFromFen('8/8/8/8/8/2k5/6R1/2K5 w - - 100 51');

      expect(state.position.isGameOver, isFalse);
      expect(state.isDrawByFiftyMoveRule, isTrue);
      expect(state.isGameOver, isTrue);
      expect(state.result, GameResult.empate);
    });

    test('adjudicates the third repetition of a position', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(gameControllerProvider.notifier);

      for (final uci in [
        'g1f3',
        'g8f6',
        'f3g1',
        'f6g8',
        'g1f3',
        'g8f6',
        'f3g1',
        'f6g8',
      ]) {
        final move = NormalMove.fromUci(uci);
        await controller.attemptDragMove(
          move.from,
          move.to,
          onPromotion: noPromotion,
        );
      }

      final state = container.read(gameControllerProvider);
      expect(state.isDrawByThreefoldRepetition, isTrue);
      expect(state.result, GameResult.empate);

      // The interface does not accept additional moves after game over.
      await controller.attemptDragMove(
        Square.e2,
        Square.e4,
        onPromotion: noPromotion,
      );
      expect(container.read(gameControllerProvider).sanHistory.length, 8);
    });

    test(
      'castling uses the conventional destination and moves king and rook',
      () {
        final state = _stateFromFen('r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1');
        final destinations = state.legalDestinationsFrom(Square.e1).toSet();

        expect(destinations, containsAll([Square.g1, Square.c1]));
        expect(destinations, isNot(contains(Square.h1)));
        expect(destinations, isNot(contains(Square.a1)));

        final (castled, san) = state.position.makeSan(
          const NormalMove(from: Square.e1, to: Square.g1),
        );
        expect(san, 'O-O');
        expect(castled.board.pieceAt(Square.g1)?.role, Role.king);
        expect(castled.board.pieceAt(Square.f1)?.role, Role.rook);
      },
    );

    test('en passant removes the captured pawn', () {
      final state = _stateFromFen('6bk/7b/8/3pP3/8/8/8/Q3K3 w - d6 0 2');
      const move = NormalMove(from: Square.e5, to: Square.d6);

      expect(state.position.isLegal(move), isTrue);
      final (after, san) = state.position.makeSan(move);
      expect(san, startsWith('exd6'));
      expect(after.board.pieceAt(Square.d6)?.role, Role.pawn);
      expect(after.board.pieceAt(Square.d5), isNull);
    });

    test('accepts promotion to queen, rook, bishop, and knight', () {
      final state = _stateFromFen('7k/P7/8/8/8/8/8/7K w - - 0 1');

      for (final role in [Role.queen, Role.rook, Role.bishop, Role.knight]) {
        final move = NormalMove(
          from: Square.a7,
          to: Square.a8,
          promotion: role,
        );
        expect(state.position.isLegal(move), isTrue, reason: '$role');
        final (after, _) = state.position.makeSan(move);
        expect(after.board.pieceAt(Square.a8)?.role, role);
      }
    });

    test('silently ignores an illegal move', () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final controller = container.read(gameControllerProvider.notifier);

      await controller.attemptDragMove(
        Square.b1,
        Square.b3,
        onPromotion: noPromotion,
      );

      final state = container.read(gameControllerProvider);
      expect(state.sanHistory, isEmpty);
      expect(state.position, Chess.initial);
    });
  });

  group('AI game flow with injected engines', () {
    testWidgets('a fast Maia-3 reply leaves the player move visible first', (
      tester,
    ) async {
      final maia = FakeMaiaEngine(onMove: (_, _) async => 'e7e5');
      final container = _engineContainer(maiaFactory: () => maia);
      addTearDown(container.dispose);
      final controller = container.read(gameControllerProvider.notifier);
      await controller.startVsAi(humanSide: Side.white, levelRating: 1100);

      final reply = controller.attemptDragMove(
        Square.e2,
        Square.e4,
        onPromotion: noPromotion,
      );
      await tester.pump();
      expect(maia.requestedFens, hasLength(1));

      await tester.pump(const Duration(milliseconds: 499));
      final waiting = container.read(gameControllerProvider);
      expect(waiting.uciHistory, ['e2e4']);
      expect(waiting.aiThinking, isTrue);
      expect(controller.selectForDrag(Square.e7), isFalse);

      await tester.pump(const Duration(milliseconds: 601));
      final played = container.read(gameControllerProvider);
      expect(played.uciHistory, ['e2e4', 'e7e5']);
      expect(played.aiThinking, isFalse);
      await reply;
    });

    testWidgets(
      'a slow Maia-3 search applies its reply as soon as it returns',
      (tester) async {
        final answer = Completer<String>();
        final maia = FakeMaiaEngine(onMove: (_, _) => answer.future);
        final container = _engineContainer(maiaFactory: () => maia);
        addTearDown(container.dispose);
        final controller = container.read(gameControllerProvider.notifier);
        await controller.startVsAi(humanSide: Side.white, levelRating: 1100);

        final reply = controller.attemptDragMove(
          Square.e2,
          Square.e4,
          onPromotion: noPromotion,
        );
        await tester.pump();
        expect(maia.requestedFens, hasLength(1));
        await tester.pump(const Duration(milliseconds: 1200));
        expect(container.read(gameControllerProvider).uciHistory, ['e2e4']);

        answer.complete('e7e5');
        await tester.pump();
        expect(container.read(gameControllerProvider).uciHistory, [
          'e2e4',
          'e7e5',
        ]);
        await reply;
      },
    );

    testWidgets('restarting cancels a delayed Maia-3 reply immediately', (
      tester,
    ) async {
      final maia = FakeMaiaEngine(onMove: (_, _) async => 'e7e5');
      final container = _engineContainer(maiaFactory: () => maia);
      addTearDown(container.dispose);
      final controller = container.read(gameControllerProvider.notifier);
      await controller.startVsAi(humanSide: Side.white, levelRating: 1100);

      var replyFinished = false;
      unawaited(
        controller
            .attemptDragMove(Square.e2, Square.e4, onPromotion: noPromotion)
            .then((_) => replyFinished = true),
      );
      await tester.pump();
      expect(maia.requestedFens, hasLength(1));
      expect(replyFinished, isFalse);

      await controller.reset();
      await tester.pump();
      expect(replyFinished, isTrue);
      final restarted = container.read(gameControllerProvider);
      expect(restarted.uciHistory, isEmpty);
      expect(restarted.aiThinking, isFalse);
      final persisted = await container
          .read(gameRepositoryProvider)
          .getActiveGame();
      expect(persisted!.moves, isEmpty);
    });

    test(
      'undo takes back the human and AI pair and sets evaluated=false',
      () async {
        final maia = FakeMaiaEngine(onMove: (_, _) async => 'e7e5');
        final container = _engineContainer(maiaFactory: () => maia);
        addTearDown(() async {
          await container
              .read(gameControllerProvider.notifier)
              .shutdownEngines();
          container.dispose();
        });
        final controller = container.read(gameControllerProvider.notifier);

        expect(
          await controller.startVsAi(humanSide: Side.white, levelRating: 1100),
          isTrue,
        );
        await controller.attemptDragMove(
          Square.e2,
          Square.e4,
          onPromotion: noPromotion,
        );
        expect(container.read(gameControllerProvider).sanHistory, ['e4', 'e5']);

        await controller.undo();
        final afterUndo = container.read(gameControllerProvider);
        final persisted = await container
            .read(gameRepositoryProvider)
            .getActiveGame();
        expect(afterUndo.aiSide, Side.black);
        expect(afterUndo.position, Chess.initial);
        expect(afterUndo.sanHistory, isEmpty);
        expect(afterUndo.evaluated, isFalse);
        expect(persisted!.moves, isEmpty);
        expect(persisted.evaluated, isFalse);
      },
    );

    test(
      'a player choosing Black receives the automatic opening Maia-3 move',
      () async {
        final maia = FakeMaiaEngine(onMove: (_, _) async => 'e2e4');
        final container = _engineContainer(maiaFactory: () => maia);
        addTearDown(() async {
          await container
              .read(gameControllerProvider.notifier)
              .shutdownEngines();
          container.dispose();
        });
        final controller = container.read(gameControllerProvider.notifier);

        final started = await controller.startVsAi(
          humanSide: Side.black,
          levelRating: 1100,
        );
        final state = container.read(gameControllerProvider);

        expect(started, isTrue);
        expect(state.aiSide, Side.white);
        expect(state.sanHistory, ['e4']);
        expect(state.position.turn, Side.black);
        expect(maia.requestedFens, hasLength(1));
        expect(state.canUndo, isFalse);

        await controller.undo();
        expect(container.read(gameControllerProvider).sanHistory, ['e4']);
      },
    );

    test(
      'campaign cannot undo, request analysis, or lose eligibility',
      () async {
        final repository = FakeGameRepository();
        var stockfishStarts = 0;
        final container = _engineContainer(
          maiaFactory: () => FakeMaiaEngine(onMove: (_, _) async => 'e7e5'),
          stockfishFactory: () {
            stockfishStarts++;
            return FakeStockfishEngine(onMove: (_, _) async => 'g1f3');
          },
          warmup: true,
          repository: repository,
        );
        addTearDown(() async {
          await container
              .read(gameControllerProvider.notifier)
              .shutdownEngines();
          container.dispose();
        });
        final controller = container.read(gameControllerProvider.notifier);

        expect(
          await controller.startVsAi(
            humanSide: Side.white,
            levelRating: 1100,
            campaignMode: true,
          ),
          isTrue,
        );
        await controller.attemptDragMove(
          Square.e2,
          Square.e4,
          onPromotion: noPromotion,
        );
        final before = container.read(gameControllerProvider);
        expect(before.campaignMode, isTrue);
        expect(before.canUndo, isFalse);
        expect(before.sanHistory, ['e4', 'e5']);

        await controller.undo();
        await controller.markAsNotEvaluated();
        await expectLater(controller.getHint(), throwsStateError);
        await expectLater(controller.getOpponentThreats(), throwsStateError);

        expect(container.read(gameControllerProvider), same(before));
        expect(stockfishStarts, 0);
        final saved = (await repository.getActiveGame())!;
        expect(saved.campaignMode, isTrue);
        expect(saved.evaluated, isTrue);
        expect(saved.moves.map((move) => move.san), ['e4', 'e5']);

        // A save made unrated by an older app stays unrated after an update.
        await repository.saveOngoing(saved.copyWith(evaluated: false));
        expect(await controller.restoreActiveGame(), isTrue);
        expect(container.read(gameControllerProvider).canUndo, isFalse);
        expect(container.read(gameControllerProvider).evaluated, isFalse);

        await controller.reset();
        final restarted = (await repository.getActiveGame())!;
        expect(restarted.id, isNot(saved.id));
        expect(restarted.campaignMode, isTrue);
        expect(restarted.evaluated, isTrue);
        expect(restarted.moves, isEmpty);
        expect(stockfishStarts, 0);
      },
    );

    test(
      'resume replays autosave without duplicating the automatic opening',
      () async {
        final repository = FakeGameRepository();
        final firstMaia = FakeMaiaEngine(onMove: (_, _) async => 'e2e4');
        final firstContainer = _engineContainer(
          maiaFactory: () => firstMaia,
          repository: repository,
        );
        final firstController = firstContainer.read(
          gameControllerProvider.notifier,
        );
        expect(
          await firstController.startVsAi(
            humanSide: Side.black,
            levelRating: 1100,
          ),
          isTrue,
        );
        await firstController.shutdownEngines();
        firstContainer.dispose();

        final restoredMaia = FakeMaiaEngine(onMove: (_, _) async => 'd2d4');
        final restoredContainer = _engineContainer(
          maiaFactory: () => restoredMaia,
          repository: repository,
        );
        addTearDown(() async {
          await restoredContainer
              .read(gameControllerProvider.notifier)
              .shutdownEngines();
          restoredContainer.dispose();
        });

        expect(
          await restoredContainer
              .read(gameControllerProvider.notifier)
              .restoreActiveGame(),
          isTrue,
        );
        final restored = restoredContainer.read(gameControllerProvider);
        expect(restored.sanHistory, ['e4']);
        expect(restored.position.turn, Side.black);
        expect(restoredMaia.requestedFens, isEmpty);
      },
    );

    test(
      'autosave read failure is exposed without breaking the controller',
      () async {
        final repository = FakeGameRepository(
          activeError: StateError('database unavailable'),
        );
        final container = _engineContainer(
          maiaFactory: () => FakeMaiaEngine(onMove: (_, _) async => 'e2e4'),
          repository: repository,
        );
        addTearDown(container.dispose);

        final restored = await container
            .read(gameControllerProvider.notifier)
            .restoreActiveGame();
        final state = container.read(gameControllerProvider);

        expect(restored, isFalse);
        expect(state.persistenceError, contains('database unavailable'));
        expect(state.position, Chess.initial);
      },
    );

    test(
      'switching 1100 -> 1900 -> 1100 reuses one model and passes both Elos',
      () async {
        final engines = <FakeMaiaEngine>[];
        final container = _engineContainer(
          maiaFactory: () {
            final engine = FakeMaiaEngine(onMove: (_, _) async => 'e2e4');
            engines.add(engine);
            return engine;
          },
        );
        addTearDown(() async {
          await container
              .read(gameControllerProvider.notifier)
              .shutdownEngines();
          container.dispose();
        });
        final controller = container.read(gameControllerProvider.notifier);

        for (final rating in [1100, 1900, 1100]) {
          expect(
            await controller.startVsAi(
              humanSide: Side.black,
              levelRating: rating,
            ),
            isTrue,
          );
        }

        expect(engines, hasLength(1));
        expect(engines.single.disposeCount, 0);
        expect(engines.single.initPaths, ['assets/maia3/maia3-79m-fp32.onnx']);
        expect(engines.single.requestedElos, [1100, 1900, 1100]);
        expect(engines.single.opponentElos, [1100, 1900, 1100]);
      },
    );

    test(
      'a new game cancels the old search without applying a delayed response',
      () async {
        final oldMove = Completer<String>();
        final engines = <FakeMaiaEngine>[];
        final container = _engineContainer(
          maiaFactory: () {
            final isFirst = engines.isEmpty;
            final engine = FakeMaiaEngine(
              onMove: (_, _) => isFirst ? oldMove.future : Future.value('e2e4'),
            );
            engines.add(engine);
            return engine;
          },
        );
        addTearDown(() async {
          await container
              .read(gameControllerProvider.notifier)
              .shutdownEngines();
          container.dispose();
        });
        final controller = container.read(gameControllerProvider.notifier);

        final oldGame = controller.startVsAi(
          humanSide: Side.black,
          levelRating: 1100,
        );
        while (engines.isEmpty || engines.first.requestedFens.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }

        expect(
          await controller.startVsAi(humanSide: Side.white, levelRating: 1100),
          isTrue,
        );
        oldMove.complete('e2e4');
        expect(await oldGame, isFalse);

        final current = container.read(gameControllerProvider);
        expect(engines, hasLength(2));
        expect(engines.first.disposeCount, 1);
        expect(current.aiSide, Side.black);
        expect(current.sanHistory, isEmpty);
        expect(current.position, Chess.initial);
      },
    );

    test('engine startup failure allows a later retry', () async {
      final engines = <FakeMaiaEngine>[];
      final container = _engineContainer(
        maiaFactory: () {
          final engine = FakeMaiaEngine(
            initError: engines.isEmpty ? StateError('native failure') : null,
            onMove: (_, _) async => 'e2e4',
          );
          engines.add(engine);
          return engine;
        },
      );
      addTearDown(() async {
        await container.read(gameControllerProvider.notifier).shutdownEngines();
        container.dispose();
      });
      final controller = container.read(gameControllerProvider.notifier);

      expect(
        await controller.startVsAi(humanSide: Side.white, levelRating: 1100),
        isFalse,
      );
      expect(
        container.read(gameControllerProvider).engineError,
        contains('native failure'),
      );
      expect(engines.first.disposeCount, 1);

      expect(
        await controller.startVsAi(humanSide: Side.white, levelRating: 1100),
        isTrue,
      );
      expect(container.read(gameControllerProvider).engineError, isNull);
      expect(engines, hasLength(2));
    });
  });

  group('DifficultyLevel', () {
    test('has all 16 Maia-3 levels from 600 to 2600', () {
      expect(DifficultyLevel.all.length, 16);
      expect(DifficultyLevel.all.first.rating, 600);
      expect(DifficultyLevel.all.last.rating, 2600);
    });

    test('byRating finds the skill input', () {
      final level = DifficultyLevel.byRating(1500);
      expect(level.rating, 1500);
      expect(level.toString(), 'Maia-3 1500');
    });
  });

  test(
    'Maia-3 receives rebuilt history after undo and autosave restore',
    () async {
      final repository = FakeGameRepository();
      var reply = 'e7e5';
      final maia = FakeMaiaEngine(onMove: (_, _) async => reply);
      final container = _engineContainer(
        maiaFactory: () => maia,
        repository: repository,
      );
      final controller = container.read(gameControllerProvider.notifier);
      try {
        await controller.startVsAi(humanSide: Side.white, levelRating: 2600);
        await controller.attemptDragMove(
          Square.e2,
          Square.e4,
          onPromotion: () async => null,
        );
        expect(maia.requestedHistories.single.length, 2);
        expect(maia.requestedHistories.single.first.fen, Chess.initial.fen);
        await controller.undo();
        reply = 'd7d5';
        await controller.attemptDragMove(
          Square.d2,
          Square.d4,
          onPromotion: () async => null,
        );
        expect(maia.requestedHistories.last.length, 2);
        expect(
          maia.requestedHistories.last.last.board.pieceAt(Square.e2)?.role,
          Role.pawn,
        );
        await controller.flushPersistence();
      } finally {
        await controller.shutdownEngines();
        container.dispose();
      }
      final restoredMaia = FakeMaiaEngine(onMove: (_, _) async => 'g8f6');
      final restored = _engineContainer(
        maiaFactory: () => restoredMaia,
        repository: repository,
      );
      final resumed = restored.read(gameControllerProvider.notifier);
      try {
        expect(await resumed.restoreActiveGame(), isTrue);
        await resumed.attemptDragMove(
          Square.g1,
          Square.f3,
          onPromotion: () async => null,
        );
        expect(restoredMaia.requestedHistories.single.length, 4);
        expect(
          restoredMaia.requestedHistories.single.first.fen,
          Chess.initial.fen,
        );
        expect(restoredMaia.requestedElos, [2600]);
        expect(restoredMaia.opponentElos, [2600]);
        expect(restored.read(gameControllerProvider).uciHistory, [
          'd2d4',
          'd7d5',
          'g1f3',
          'g8f6',
        ]);
      } finally {
        await resumed.shutdownEngines();
        restored.dispose();
      }
    },
  );
}

GameState _stateFromFen(String fen) => GameState(
  position: Chess.fromSetup(Setup.parseFen(fen)),
  positionHistory: const [],
  sanHistory: const [],
  uciHistory: const [],
  moveActorHistory: const [],
  moveTimeHistoryUtc: const [],
);

ProviderContainer _engineContainer({
  required MaiaEngineFactory maiaFactory,
  StockfishEngineFactory? stockfishFactory,
  bool? warmup,
  Duration timeout = const Duration(seconds: 2),
  FakeGameRepository? repository,
}) {
  final persistence = repository ?? FakeGameRepository();
  var nextId = 0;
  return ProviderContainer(
    overrides: [
      maiaEngineFactoryProvider.overrideWithValue(maiaFactory),
      stockfishEngineFactoryProvider.overrideWithValue(
        stockfishFactory ??
            () => FakeStockfishEngine(onMove: (_, _) async => 'e2e4'),
      ),
      if (warmup != null)
        stockfishWarmupEnabledProvider.overrideWithValue(warmup),
      maiaModelResolverProvider.overrideWithValue(
        () async => 'assets/maia3/maia3-79m-fp32.onnx',
      ),
      hintTotalTimeoutProvider.overrideWithValue(timeout),
      gameRepositoryProvider.overrideWithValue(persistence),
      gameIdFactoryProvider.overrideWithValue(() => 'game-${nextId++}'),
    ],
  );
}

class FakeGameRepository implements GameRepository {
  @override
  Stream<List<GameSummary>> watchLibrarySummaries({
    required int limit,
    int? levelRating,
    StoredGameResult? result,
    bool ratedOnly = false,
    int offset = 0,
  }) => watchLibrary(
    limit: limit,
    offset: offset,
  ).map((rows) => rows.map(GameSummary.fromGame).toList());
  @override
  Stream<GameSummary?> watchActiveSummary() => watchActiveGame().map(
    (game) => game == null ? null : GameSummary.fromGame(game),
  );

  FakeGameRepository({this.activeError});

  final Object? activeError;
  final Map<String, StoredGame> games = {};

  @override
  Future<void> beginGame(StoredGame game, {bool Function()? canCommit}) async {
    if (canCommit != null && !canCommit()) {
      throw const GameStartCancelledException();
    }
    games.removeWhere((_, stored) => stored.status == StoredGameStatus.ongoing);
    games[game.id] = game;
  }

  @override
  Future<bool> completeGame(StoredGame game) async {
    if (games[game.id]?.status == StoredGameStatus.completed) return false;
    games[game.id] = game;
    return true;
  }

  @override
  Future<void> deleteGame(String id) async {
    games.remove(id);
  }

  @override
  Future<StoredGame?> getActiveGame() async {
    if (activeError case final error?) throw error;
    return games.values
        .where((game) => game.status == StoredGameStatus.ongoing)
        .firstOrNull;
  }

  @override
  Future<StoredGame?> getGame(String id) async => games[id];

  @override
  Future<void> importGame(StoredGame game) async {
    games[game.id] = game;
  }

  @override
  Future<void> saveOngoing(StoredGame game) async {
    games[game.id] = game;
  }

  @override
  Stream<StoredGame?> watchActiveGame() => Stream.value(
    games.values
        .where((game) => game.status == StoredGameStatus.ongoing)
        .firstOrNull,
  );

  @override
  Stream<List<StoredGame>> watchLibrary({int? limit, int offset = 0}) {
    final page = games.values.skip(offset);
    return Stream.value((limit == null ? page : page.take(limit)).toList());
  }
}

class FakeMaiaEngine implements MaiaEngine {
  FakeMaiaEngine({required this.onMove, this.initError});
  final Future<String> Function(String fen, int elo) onMove;
  final Object? initError;
  final List<String> initPaths = [];
  final List<String> requestedFens = [];
  final List<List<Chess>> requestedHistories = [];
  final List<int> requestedElos = [];
  final List<int> opponentElos = [];
  int disposeCount = 0;
  int cancelCount = 0;
  bool _ready = false;
  @override
  bool get isReady => _ready;
  @override
  Future<void> init(String modelPath) async {
    initPaths.add(modelPath);
    if (initError != null) throw initError!;
    _ready = true;
  }

  @override
  Future<String> getMove(
    List<Chess> positions, {
    required int selfElo,
    required int opponentElo,
  }) {
    requestedFens.add(positions.last.fen);
    requestedHistories.add(List.of(positions));
    requestedElos.add(selfElo);
    opponentElos.add(opponentElo);
    return onMove(positions.last.fen, selfElo);
  }

  @override
  void cancel() {
    cancelCount++;
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
    _ready = false;
  }
}

class FakeStockfishEngine implements StockfishEngine {
  @override
  Future<List<StockfishLine>> getTopMoves(
    String fen, {
    int count = 3,
    int movetimeMs = 1000,
  }) async =>
      throw UnimplementedError('Configure a MultiPV fake for this test.');

  FakeStockfishEngine({required this.onMove, this.initError});

  final Future<String> Function(String fen, int movetimeMs) onMove;
  final Object? initError;
  final List<String> requestedFens = [];
  int disposeCount = 0;
  bool _ready = false;

  @override
  bool get isReady => _ready;

  @override
  Future<void> init() async {
    if (initError != null) throw initError!;
    _ready = true;
  }

  @override
  Future<String> getBestMove(
    String fen, {
    int movetimeMs = StockfishEngine.defaultMovetimeMs,
  }) {
    requestedFens.add(fen);
    return onMove(fen, movetimeMs);
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
    _ready = false;
  }
}
