import 'package:dartchess/dartchess.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:maia_chess/data/providers.dart';
import 'package:maia_chess/data/repositories/game_repository.dart';
import 'package:maia_chess/data/repositories/settings_repository.dart';
import 'package:maia_chess/features/game/application/game_controller.dart';
import 'package:maia_chess/features/game/application/move_feedback.dart';
import 'package:maia_chess/features/game/presentation/chess_board_widget.dart';
import 'package:maia_chess/features/game/presentation/game_screen.dart';
import 'package:maia_chess/features/game/presentation/play_table.dart';
import 'package:maia_chess/features/stats/domain/player_stats.dart';
import 'package:maia_chess/main.dart';

import 'game_controller_test.dart' show FakeGameRepository, FakeMaiaEngine;
import 'support_game_settings.dart';

void main() {
  late FakeGameRepository games;
  late FakeMaiaEngine engine;
  late MemorySettings settings;
  late List<String> sounds;
  late int draws;

  Future<void> table(
    WidgetTester tester,
    Side first, {
    GameSummary? saved,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 850);
    addTearDown(tester.view.reset);
    games = FakeGameRepository();
    settings = MemorySettings(
      const StoredAppSettings(defaultLevelRating: 1400),
    );
    addTearDown(settings.close);
    sounds = [];
    draws = 0;
    engine = FakeMaiaEngine(
      onMove: (_, _) async => first == Side.white ? 'e7e5' : 'd2d4',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsRepositoryProvider.overrideWithValue(settings),
          gameRepositoryProvider.overrideWithValue(games),
          activeGameProvider.overrideWith((_) => Stream.value(saved)),
          opponentRecordProvider.overrideWith(
            (_, rating) => Stream.value((
              score: const LevelResults(wins: 2, losses: 1),
              lastResult: PlayerGameOutcome.win,
            )),
          ),
          drawSideProvider.overrideWithValue(
            () => draws++ == 0 ? first : first.opposite,
          ),
          maiaEngineFactoryProvider.overrideWithValue(() => engine),
          maiaModelResolverProvider.overrideWithValue(() async => 'model'),
          moveSoundPlayerProvider.overrideWithValue((san) async {
            sounds.add(san);
          }),
        ],
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final drag in [true, false]) {
    testWidgets('White starts with one legal move (drag=$drag)', (
      tester,
    ) async {
      await table(tester, Side.white);
      final e2 = find.byKey(const ValueKey('board-square-6-4'));
      final e4 = find.byKey(const ValueKey('board-square-4-4'));
      await tester.tap(e2);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('board-square-3-4')));
      await tester.pumpAndSettle();
      expect(games.games, isEmpty);
      expect(engine.initPaths, isEmpty);
      expect(sounds, isEmpty);
      if (drag) {
        await tester.drag(e2, tester.getCenter(e4) - tester.getCenter(e2));
      } else {
        await tester.tap(e2);
        await tester.pump();
        await tester.tap(e4);
      }
      await tester.pumpAndSettle();
      expect(find.byType(GameScreen), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(games.games.values.single.levelRating, 1400);
      expect(games.games.values.single.moves.first.uci, 'e2e4');
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(games.games.values.single.moves.map((m) => m.uci), [
        'e2e4',
        'e7e5',
      ]);
      expect(sounds, ['e4', 'e5']);
      expect(draws, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'Black keeps the draw across tabs and hears the opening only on the board',
    (tester) async {
      await table(tester, Side.black);
      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(850, 400);
      await tester.pumpAndSettle();
      expect(find.byType(NavigationRail), findsOneWidget);
      await tester.tap(find.text('Play'));
      await tester.pumpAndSettle();
      expect(draws, 1);
      expect(engine.initPaths, isEmpty);
      await tester.tap(find.text('Play as Black'));
      await tester.pump();
      expect(sounds, isEmpty);
      await tester.pumpAndSettle();
      expect(find.byType(GameScreen), findsOneWidget);
      expect(sounds, ['d4']);
      expect(engine.requestedFens, hasLength(1));
      expect(games.games.values.single.playerSide, Side.black);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Apply remembers the level and clock but only changes this table side',
    (tester) async {
      await table(tester, Side.black);
      await tester.tap(find.byKey(const Key('opponent')));
      await tester.pumpAndSettle();
      expect(find.text('3 rated games · Last result: Win'), findsOneWidget);
      await tester.tap(find.text('White'));
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(
        tester.element(find.text('1600')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('1600'));
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(
        tester.element(find.text('Clock')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clock'));
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(
        tester.element(find.text('3 + 2')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('3 + 2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(settings.value.defaultLevelRating, 1600);
      expect(settings.value.defaultClockEnabled, isTrue);
      expect(settings.value.defaultTimeMinutes, 3);
      expect(settings.value.defaultIncrementSeconds, 2);
      expect(find.byType(ChessBoardWidget), findsOneWidget);
      expect(draws, 1);
      expect(games.games, isEmpty);
    },
  );

  testWidgets('Quick clock settings preserve the draw and level', (
    tester,
  ) async {
    await table(tester, Side.white);
    await tester.tap(find.text('Unlimited time'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clock'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('3 + 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(find.text('3 + 2'), findsOneWidget);
    expect(settings.value.defaultIncrementSeconds, 2);
    expect(settings.value.defaultLevelRating, 1400);
    expect(draws, 1);
    expect(games.games, isEmpty);
  });

  testWidgets('A pending Maia reply waits for an explicit resume', (
    tester,
  ) async {
    await table(tester, Side.white);
    await tester.tap(find.byKey(const ValueKey('board-square-6-4')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('board-square-4-4')));
    // The route animation completes before activation. Stop on the first
    // request, before the minimum reply delay elapses.
    for (var frame = 0; frame < 30 && engine.requestedFens.isEmpty; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(engine.requestedFens, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(games.games.values.single.moves, hasLength(1));
    expect(sounds, ['e4']);
    await tester.tap(find.text('Continue'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(games.games.values.single.moves, hasLength(2));
    expect(sounds, ['e4', 'e5']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final mode in ['local', 'campaign', 'free']) {
    testWidgets(
      'Restoring $mode shows the actual paused position without loading engines',
      (tester) async {
        final local = mode == 'local';
        final move = NormalMove.fromUci('b2b3');
        final position = Chess.initial.play(move);
        await table(
          tester,
          Side.white,
          saved: GameSummary(
            id: 'saved',
            lastModifiedAtUtc: DateTime.utc(2026),
            status: StoredGameStatus.ongoing,
            result: StoredGameResult.ongoing,
            evaluated: true,
            campaignMode: mode == 'campaign',
            levelRating: local ? null : 1600,
            playerSide: local ? null : Side.black,
            moveCount: 1,
            currentFen: position.fen,
            lastUci: 'b2b3',
            lastSan: 'b3',
            whiteTimeMs: 100000,
            blackTimeMs: 89000,
          ),
        );
        final board = tester.widget<StaticChessBoardWidget>(
          find.byType(StaticChessBoardWidget),
        );
        expect(board.position.fen, position.fen);
        expect(board.lastMove?.uci, 'b2b3');
        expect(board.orientation, local ? Side.white : Side.black);
        expect(find.text('Continue'), findsOneWidget);
        expect(find.textContaining('Black to move'), findsOneWidget);
        await tester.pump(const Duration(seconds: 20));
        expect(find.textContaining('1:29', findRichText: true), findsOneWidget);
        expect(engine.initPaths, isEmpty);
        expect(games.games, isEmpty);
      },
    );
  }
}
