import 'dart:io' as io;

import 'package:dartchess/dartchess.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:maia_chess/data/providers.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:maia_chess/data/local/app_database.dart';
import 'package:maia_chess/core/theming/board_theme.dart';
import 'package:maia_chess/data/repositories/drift_game_repository.dart';
import 'package:maia_chess/data/repositories/drift_progress_repository.dart';
import 'package:maia_chess/data/repositories/drift_settings_repository.dart';
import 'package:maia_chess/data/repositories/drift_stats_repository.dart';
import 'package:maia_chess/data/repositories/game_repository.dart';
import 'package:maia_chess/data/repositories/settings_repository.dart';
import 'package:maia_chess/features/history/domain/game_replayer.dart';
import 'package:maia_chess/features/pgn/application/pgn_service.dart';
import 'package:maia_chess/features/stats/domain/player_stats.dart';

void main() {
  late AppDatabase database;
  late DriftGameRepository games;

  setUp(() {
    database = AppDatabase.forTesting(NativeDatabase.memory());
    games = DriftGameRepository(database);
  });

  tearDown(() => database.close());

  test('clock balances and increment survive a database round trip', () async {
    await games.beginGame(
      StoredGame(
        id: 'clock',
        startedAtUtc: DateTime.utc(2026),
        lastModifiedAtUtc: DateTime.utc(2026),
        status: StoredGameStatus.ongoing,
        result: StoredGameResult.ongoing,
        evaluated: true,
        campaignMode: false,
        initialFen: Chess.initial.fen,
        currentFen: Chess.initial.fen,
        moves: const [],
        clockEnabled: true,
        initialTimeMs: 300000,
        incrementMs: 3000,
        whiteTimeMs: 287654,
        blackTimeMs: 300000,
      ),
    );
    final stored = await games.getActiveGame();
    expect(stored!.whiteTimeMs, 287654);
    expect(stored.blackTimeMs, 300000);
    expect(stored.initialTimeMs, 300000);
    expect(stored.incrementMs, 3000);
    expect(stored.copyWith(pgn: 'updated').incrementMs, 3000);
  });

  group('schema and initial migration', () {
    test(
      'creates tables, schema version, defaults, and foreign keys',
      () async {
        final version = await database
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle();
        final tables = await database
            .customSelect("SELECT name FROM sqlite_master WHERE type = 'table'")
            .map((row) => row.read<String>('name'))
            .get();
        final progress = await DriftProgressRepository(database).getAll();
        final settings = await DriftSettingsRepository(database).get();
        final foreignKeys = await database
            .customSelect('PRAGMA foreign_keys')
            .map((row) => row.read<int>('foreign_keys'))
            .getSingle();

        expect(version, 8);
        expect(
          tables,
          containsAll([
            'games',
            'game_moves',
            'difficulty_progress',
            'rating_history',
            'app_settings',
          ]),
        );
        expect(progress.map((row) => row.rating), [
          600,
          800,
          1000,
          1100,
          1200,
          1300,
          1400,
          1500,
          1600,
          1700,
          1800,
          1900,
          2000,
          2200,
          2400,
          2600,
        ]);
        expect(progress.first.unlocked, isTrue);
        expect(progress.skip(1).every((row) => !row.unlocked), isTrue);
        expect(
          progress.every((row) => row.wins.white == 0 && row.wins.black == 0),
          isTrue,
        );
        expect(settings.showAttackedPieces, isFalse);
        expect(settings.ownAttackedPiecesOnly, isFalse);
        expect(settings.defaultTimeMinutes, 10);
        expect(settings.boardTheme, BoardTheme.brown);
        expect(settings.pieceSet, StoredPieceSet.cburnett);
        expect(foreignKeys, 1);
      },
    );

    test(
      'v1 migration creates per-side campaign counters and rebuilds derived state',
      () async {
        await database.close();
        final migrated = AppDatabase.forTesting(
          NativeDatabase.memory(
            setup: (raw) {
              raw
                ..execute('''
                CREATE TABLE app_settings (
                  id INTEGER NOT NULL PRIMARY KEY DEFAULT 1,
                  piece_set TEXT NOT NULL DEFAULT 'classic',
                  theme_mode TEXT NOT NULL DEFAULT 'system',
                  default_clock_enabled INTEGER NOT NULL DEFAULT 0,
                  default_time_minutes INTEGER NOT NULL DEFAULT 10,
                  updated_at_utc INTEGER NOT NULL
                )
              ''')
                ..execute('''
                CREATE TABLE games (
                  id TEXT NOT NULL PRIMARY KEY,
                  started_at_utc INTEGER NOT NULL,
                  ended_at_utc INTEGER,
                  last_modified_at_utc INTEGER NOT NULL,
                  status TEXT NOT NULL DEFAULT 'ongoing',
                  level_rating INTEGER,
                  player_side TEXT,
                  result TEXT NOT NULL DEFAULT 'ongoing',
                  termination TEXT,
                  evaluated INTEGER NOT NULL DEFAULT 1,
                  campaign_mode INTEGER NOT NULL DEFAULT 0,
                  initial_fen TEXT NOT NULL,
                  current_fen TEXT NOT NULL,
                  pgn TEXT,
                  clock_enabled INTEGER NOT NULL DEFAULT 0,
                  initial_time_ms INTEGER,
                  white_time_ms INTEGER,
                  black_time_ms INTEGER
                )
              ''')
                ..execute('''
                CREATE TABLE difficulty_progress (
                  rating INTEGER NOT NULL PRIMARY KEY,
                  valid_wins INTEGER NOT NULL DEFAULT 0,
                  unlocked INTEGER NOT NULL DEFAULT 0,
                  updated_at_utc INTEGER NOT NULL
                )
              ''')
                ..execute('''
                CREATE TABLE rating_history (
                  id TEXT NOT NULL PRIMARY KEY,
                  game_id TEXT NOT NULL UNIQUE,
                  recorded_at_utc INTEGER NOT NULL,
                  rating REAL NOT NULL
                )
              ''')
                ..execute('PRAGMA user_version = 1');
            },
          ),
        );
        addTearDown(migrated.close);

        final version = await migrated
            .customSelect('PRAGMA user_version')
            .map((row) => row.read<int>('user_version'))
            .getSingle();
        final columns = await migrated
            .customSelect('PRAGMA table_info(difficulty_progress)')
            .map((row) => row.read<String>('name'))
            .get();
        final progress = await DriftProgressRepository(migrated).getAll();

        expect(version, 8);
        expect(columns, containsAll(['white_wins', 'black_wins']));
        expect(progress, hasLength(16));
        expect(progress.first.unlocked, isTrue);
        expect(progress.every((item) => item.wins.fraction == 0), isTrue);
      },
    );

    test(
      'v2 migration preserves preferences and adopts Cburnett and Brown',
      () async {
        await database.close();
        final migrated = AppDatabase.forTesting(
          NativeDatabase.memory(
            setup: (raw) {
              raw
                ..execute('''
                CREATE TABLE app_settings (
                  id INTEGER NOT NULL PRIMARY KEY DEFAULT 1,
                  piece_set TEXT NOT NULL DEFAULT 'classic',
                  theme_mode TEXT NOT NULL DEFAULT 'system',
                  default_clock_enabled INTEGER NOT NULL DEFAULT 0,
                  default_time_minutes INTEGER NOT NULL DEFAULT 10,
                  updated_at_utc INTEGER NOT NULL
                )
              ''')
                ..execute(
                  "INSERT INTO app_settings VALUES (1, 'classic', 'dark', 1, 15, 0)",
                )
                ..execute('''
                CREATE TABLE games (
                  id TEXT NOT NULL PRIMARY KEY,
                  started_at_utc INTEGER NOT NULL,
                  ended_at_utc INTEGER,
                  last_modified_at_utc INTEGER NOT NULL,
                  status TEXT NOT NULL DEFAULT 'ongoing',
                  level_rating INTEGER,
                  player_side TEXT,
                  result TEXT NOT NULL DEFAULT 'ongoing',
                  termination TEXT,
                  evaluated INTEGER NOT NULL DEFAULT 1,
                  campaign_mode INTEGER NOT NULL DEFAULT 0,
                  initial_fen TEXT NOT NULL,
                  current_fen TEXT NOT NULL,
                  pgn TEXT,
                  clock_enabled INTEGER NOT NULL DEFAULT 0,
                  initial_time_ms INTEGER,
                  white_time_ms INTEGER,
                  black_time_ms INTEGER
                )
              ''')
                ..execute(
                  'CREATE TABLE difficulty_progress (rating INTEGER NOT NULL PRIMARY KEY, valid_wins INTEGER NOT NULL DEFAULT 0, window_games INTEGER NOT NULL DEFAULT 0, unlocked INTEGER NOT NULL DEFAULT 0, updated_at_utc INTEGER NOT NULL)',
                )
                ..execute(
                  'CREATE TABLE rating_history (id TEXT NOT NULL PRIMARY KEY, game_id TEXT NOT NULL UNIQUE, recorded_at_utc INTEGER NOT NULL, rating REAL NOT NULL)',
                )
                ..execute('PRAGMA user_version = 2');
            },
          ),
        );
        addTearDown(migrated.close);

        final settings = await DriftSettingsRepository(migrated).get();
        expect(settings.boardTheme, BoardTheme.brown);
        expect(settings.pieceSet, StoredPieceSet.cburnett);
        expect(settings.themeMode, StoredThemeMode.dark);
        expect(settings.defaultClockEnabled, isTrue);
        expect(settings.defaultTimeMinutes, 15);
        final indexes = await migrated
            .customSelect('PRAGMA index_list(games)')
            .map((row) => row.read<String>('name'))
            .get();
        expect(indexes, contains('games_library_modified_id'));
      },
    );

    test(
      'v6 migration recounts saved games by side and keeps the autosave',
      () async {
        final dir = await io.Directory.systemTemp.createTemp('maia-campaign-');
        addTearDown(() => dir.delete(recursive: true));
        final file = io.File('${dir.path}/games.sqlite');
        final legacy = AppDatabase.forTesting(NativeDatabase(file));
        try {
          final repo = DriftGameRepository(legacy);
          for (final hour in [13, 14]) {
            await _campaignResult(
              repo,
              id: 'white-$hour',
              result: StoredGameResult.whiteWin,
              hour: hour,
            );
          }
          await _campaignResult(
            repo,
            id: 'black',
            playerSide: Side.black,
            result: StoredGameResult.blackWin,
            hour: 15,
          );
          await repo.beginGame(_ongoingGame('saved', []));
          await legacy.customStatement('DROP TABLE difficulty_progress');
          await legacy.customStatement(
            'CREATE TABLE difficulty_progress (rating INTEGER PRIMARY KEY, valid_wins INTEGER NOT NULL DEFAULT 0, window_games INTEGER NOT NULL DEFAULT 0, unlocked INTEGER NOT NULL DEFAULT 0, updated_at_utc INTEGER NOT NULL)',
          );
          await legacy.customStatement(
            'INSERT INTO difficulty_progress VALUES (600, 2, 2, 1, 0), (800, 0, 0, 1, 0)',
          );
          await legacy.customStatement(
            'ALTER TABLE app_settings DROP COLUMN default_level_rating',
          );
          await legacy.customStatement(
            'ALTER TABLE app_settings DROP COLUMN default_increment_seconds',
          );
          await legacy.customStatement('PRAGMA user_version = 6');
        } finally {
          await legacy.close();
        }
        final migrated = AppDatabase.forTesting(NativeDatabase(file));
        addTearDown(migrated.close);
        final progress = await DriftProgressRepository(migrated).getAll();
        expect(progress.first.wins.white, 2);
        expect(progress.first.wins.black, 1);
        expect(progress[1].unlocked, isFalse);
        expect(
          (await DriftGameRepository(migrated).getActiveGame())?.id,
          'saved',
        );
        expect(
          await migrated.select(migrated.ratingHistory).get(),
          hasLength(3),
        );
      },
    );

    test('deleting a game cascades to its moves', () async {
      final game = _ongoingGame('cascade', ['e2e4']);
      await games.beginGame(game);
      await games.deleteGame(game.id);

      expect(await database.select(database.gameMoves).get(), isEmpty);
    });
  });

  group('transactional repository', () {
    test('cancelled replacement rolls back the game and its moves', () async {
      final previous = _ongoingGame('previous', ['d2d4', 'd7d5']);
      await games.beginGame(previous);
      await expectLater(
        games.beginGame(
          _ongoingGame('cancelled', ['e2e4']),
          canCommit: () => false,
        ),
        throwsA(isA<GameStartCancelledException>()),
      );
      expect(await games.getGame('cancelled'), isNull);
      final restored = (await games.getActiveGame())!;
      expect(restored.id, previous.id);
      expect(restored.moves.map((move) => move.uci), ['d2d4', 'd7d5']);
      expect(const GameReplayer().replay(restored).positions, hasLength(3));
    });

    test('autosave replaces snapshot and removes undone moves', () async {
      final first = _ongoingGame('autosave', ['e2e4', 'e7e5']);
      await games.beginGame(first);
      await games.saveOngoing(_ongoingGame('autosave', ['e2e4']));

      final restored = await games.getActiveGame();
      expect(restored, isNotNull);
      expect(restored!.moves.map((move) => move.uci), ['e2e4']);
      expect(restored.currentFen, restored.moves.single.fenAfter);
      expect(const GameReplayer().replay(restored).positions, hasLength(2));
    });

    test('starting another game removes only the previous autosave', () async {
      await games.beginGame(_ongoingGame('old', ['d2d4']));
      await games.beginGame(_ongoingGame('new', const []));

      final library = await games.watchLibrary().first;
      expect(library.map((game) => game.id), ['new']);
    });

    test('completion and campaign win are idempotent', () async {
      final ongoing = _ongoingGame(
        'campaign',
        ['e2e4'],
        levelRating: 600,
        playerSide: Side.white,
        campaignMode: true,
      );
      await games.beginGame(ongoing);
      final completed = ongoing.copyWith(
        status: StoredGameStatus.completed,
        result: StoredGameResult.whiteWin,
        termination: GameTermination.checkmate,
        endedAtUtc: DateTime.utc(2026, 8, 5, 13),
        pgn: const PgnService().export(ongoing),
      );

      expect(await games.completeGame(completed), isTrue);
      expect(await games.completeGame(completed), isFalse);
      final progress = await DriftProgressRepository(database).getAll();
      expect(progress.first.wins.white, 1);
      expect(progress.first.wins.black, 0);
      expect(progress[1].unlocked, isFalse);
      expect(await database.select(database.ratingHistory).get(), hasLength(1));
      expect(
        (await games.getGame('campaign'))!.status,
        StoredGameStatus.completed,
      );
    });

    test('an unrated game does not advance the campaign', () async {
      final ongoing = _ongoingGame(
        'not-evaluated',
        ['e2e4'],
        levelRating: 600,
        playerSide: Side.white,
        campaignMode: true,
        evaluated: false,
      );
      await games.beginGame(ongoing);
      await games.completeGame(
        ongoing.copyWith(
          status: StoredGameStatus.completed,
          result: StoredGameResult.whiteWin,
          termination: GameTermination.checkmate,
          endedAtUtc: DateTime.utc(2026, 8, 5, 13),
        ),
      );

      final progress = await DriftProgressRepository(database).getAll();
      expect(progress.first.wins.white, 0);
      expect(await database.select(database.ratingHistory).get(), isEmpty);
    });

    test('rating and results use only rated AI games', () async {
      await _complete(
        games,
        _ongoingGame(
          'a-win',
          ['e2e4'],
          levelRating: 1100,
          playerSide: Side.white,
        ),
        result: StoredGameResult.whiteWin,
        endedAtUtc: DateTime.utc(2026, 8, 5, 13),
      );
      await _complete(
        games,
        _ongoingGame(
          'b-loss',
          ['d2d4'],
          levelRating: 1100,
          playerSide: Side.black,
        ),
        result: StoredGameResult.whiteWin,
        endedAtUtc: DateTime.utc(2026, 8, 5, 14),
      );
      await _complete(
        games,
        _ongoingGame(
          'c-draw',
          ['c2c4'],
          levelRating: 1500,
          playerSide: Side.white,
        ),
        result: StoredGameResult.draw,
        endedAtUtc: DateTime.utc(2026, 8, 5, 15),
      );
      await _complete(
        games,
        _ongoingGame(
          'd-hint',
          ['g1f3'],
          levelRating: 1900,
          playerSide: Side.white,
          evaluated: false,
        ),
        result: StoredGameResult.whiteWin,
        endedAtUtc: DateTime.utc(2026, 8, 5, 16),
      );
      await _complete(
        games,
        _ongoingGame('e-local', ['e2e4']),
        result: StoredGameResult.whiteWin,
        endedAtUtc: DateTime.utc(2026, 8, 5, 17),
      );

      final stats = await DriftStatsRepository(database).get();
      expect(stats.evaluatedGames, 3);
      expect(stats.ratingHistory, hasLength(3));
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(database)],
      );
      addTearDown(container.dispose);
      final record = await container.read(opponentRecordProvider(1100).future);
      expect(record.score.wins, stats.resultsByLevel[1100]!.wins);
      expect(record.score.losses, stats.resultsByLevel[1100]!.losses);
      expect(record.lastResult, PlayerGameOutcome.loss);
      final assisted = await container.read(
        opponentRecordProvider(1900).future,
      );
      expect(assisted.score.total, 0);
      expect(assisted.lastResult, isNull);
      final rated = await games
          .watchLibrarySummaries(limit: 10, levelRating: 1100, ratedOnly: true)
          .first;
      expect(rated.map((g) => g.id), ['b-loss', 'a-win']);
      final filtered = await games
          .watchLibrarySummaries(
            limit: 1,
            offset: 1,
            result: StoredGameResult.whiteWin,
            ratedOnly: true,
          )
          .first;
      expect(filtered.single.id, 'a-win');
      expect(rated.first.currentFen, isNull);
      expect(stats.resultsByLevel[1100]?.wins, 1);
      expect(stats.resultsByLevel[1100]?.losses, 1);
      expect(stats.resultsByLevel[1500]?.draws, 1);
      expect(stats.resultsByLevel[1900], isNull);
      expect(stats.currentStreak, 0);
      expect(stats.recordStreak, 1);
      expect(
        stats.estimatedRating,
        closeTo(stats.ratingHistory.last.value, 0.000001),
      );
    });

    test('campaign needs two wins as each side at the same level', () async {
      final progress = DriftProgressRepository(database);
      for (var i = 0; i < 4; i++) {
        await _campaignResult(
          games,
          id: 'white-$i',
          result: StoredGameResult.whiteWin,
          hour: 13 + i,
        );
      }
      await _campaignResult(
        games,
        id: 'black-win',
        playerSide: Side.black,
        result: StoredGameResult.blackWin,
        hour: 17,
      );
      await _campaignResult(
        games,
        id: 'black-loss',
        playerSide: Side.black,
        result: StoredGameResult.whiteWin,
        hour: 18,
      );
      await _campaignResult(
        games,
        id: 'draw',
        playerSide: Side.black,
        result: StoredGameResult.draw,
        hour: 19,
      );
      await _campaignResult(
        games,
        id: 'other-level',
        levelRating: 800,
        playerSide: Side.black,
        result: StoredGameResult.blackWin,
        hour: 20,
      );
      await _complete(
        games,
        _ongoingGame('free', [], levelRating: 600, playerSide: Side.black),
        result: StoredGameResult.blackWin,
        endedAtUtc: DateTime.utc(2026, 8, 5, 21),
      );
      var levels = await progress.getAll();
      expect(levels.first.wins.white, 2);
      expect(levels.first.wins.black, 1);
      expect(levels[1].unlocked, isFalse);
      await _campaignResult(
        games,
        id: 'last-black-win',
        playerSide: Side.black,
        result: StoredGameResult.blackWin,
        hour: 22,
      );
      await _campaignResult(
        games,
        id: 'later-loss',
        result: StoredGameResult.blackWin,
        hour: 23,
      );
      levels = await progress.getAll();
      expect(levels.first.levelCompleted, isTrue);
      expect(levels[1].unlocked, isTrue);
      expect(levels[2].unlocked, isFalse);
      await games.deleteGame('last-black-win');
      levels = await progress.getAll();
      expect(levels.first.wins.black, 1);
      expect(levels[1].unlocked, isFalse);
    });

    test('deletion rebuilds rating, results, and unlocks', () async {
      await _campaignResult(
        games,
        id: 'rebuild-a-win',
        result: StoredGameResult.whiteWin,
        hour: 13,
      );
      await _campaignResult(
        games,
        id: 'rebuild-b-loss',
        result: StoredGameResult.blackWin,
        hour: 14,
      );
      await _campaignResult(
        games,
        id: 'rebuild-c-win',
        result: StoredGameResult.whiteWin,
        hour: 15,
      );
      expect(
        (await DriftProgressRepository(database).getAll())[1].unlocked,
        isFalse,
      );

      await games.deleteGame('rebuild-c-win');

      final stats = await DriftStatsRepository(database).get();
      final progress = await DriftProgressRepository(database).getAll();
      final history = await database.select(database.ratingHistory).get();
      final expected = const PlayerStatsCalculator().calculate([
        EvaluatedGameSummary(
          gameId: 'rebuild-a-win',
          completedAtUtc: DateTime.utc(2026, 8, 5, 13),
          levelRating: 600,
          outcome: PlayerGameOutcome.win,
        ),
        EvaluatedGameSummary(
          gameId: 'rebuild-b-loss',
          completedAtUtc: DateTime.utc(2026, 8, 5, 14),
          levelRating: 600,
          outcome: PlayerGameOutcome.loss,
        ),
      ]);

      expect(stats.evaluatedGames, 2);
      expect(stats.resultsByLevel[600]?.wins, 1);
      expect(stats.resultsByLevel[600]?.losses, 1);
      expect(
        stats.estimatedRating,
        closeTo(expected.estimatedRating, 0.000001),
      );
      expect(history, hasLength(2));
      expect(progress.first.wins.white, 1);
      expect(progress.first.wins.black, 0);
      expect(progress[1].unlocked, isFalse);
    });

    test(
      'active summary contains the actual board and one last move',
      () async {
        final game = _ongoingGame(
          'paused',
          ['e2e4', 'c7c5'],
          levelRating: 1600,
          playerSide: Side.black,
        );
        await games.beginGame(game);
        final summary = (await games.watchActiveSummary().first)!;
        expect(summary.playerSide, Side.black);
        expect(summary.currentFen, game.currentFen);
        expect(summary.lastSan, 'c5');
        expect(summary.lastUci, 'c7c5');
        expect(summary.moveCount, 2);
      },
    );

    test('settings are typed and persisted', () async {
      final repository = DriftSettingsRepository(database);
      const settings = StoredAppSettings(
        showAttackedPieces: true,
        ownAttackedPiecesOnly: true,
        boardTheme: BoardTheme.blue,
        themeMode: StoredThemeMode.dark,
        defaultClockEnabled: true,
        defaultTimeMinutes: 15,
        defaultIncrementSeconds: 10,
        defaultLevelRating: 1600,
      );
      await repository.save(settings);

      final restored = await repository.get();
      expect(restored.showAttackedPieces, isTrue);
      expect(restored.ownAttackedPiecesOnly, isTrue);
      expect(restored.themeMode, StoredThemeMode.dark);
      expect(restored.boardTheme, BoardTheme.blue);
      expect(restored.pieceSet, StoredPieceSet.cburnett);
      expect(restored.defaultClockEnabled, isTrue);
      expect(restored.defaultTimeMinutes, 15);
      expect(restored.defaultLevelRating, 1600);
      expect(restored.defaultIncrementSeconds, 10);
    });
  });

  group('PGN', () {
    test('imports comments and unknown tags and validates moves', () {
      const source = '''
[Event "Test"]
[X-Custom "preserved"]
[Result "*"]

1. e4 {free-form comment} e5 2. Nf3 (2. Bc4 Nc6) Nc6 *
''';
      final imported = const PgnService().parseImport(
        pgn: source,
        id: 'pgn',
        importedAtUtc: DateTime.utc(2026, 8, 5),
      );

      expect(imported.moves.map((move) => move.uci), [
        'e2e4',
        'e7e5',
        'g1f3',
        'b8c6',
      ]);
      expect(imported.pgn, contains('[X-Custom "preserved"]'));
      expect(imported.pgn, contains('free-form comment'));
      expect(imported.evaluated, isFalse);
      expect(const GameReplayer().replay(imported).positions, hasLength(5));
    });

    test('rejects illegal PGN without partial writes', () async {
      expect(
        () => const PgnService().parseImport(
          pgn: '1. e4 e5 2. Bh6 *',
          id: 'invalid',
          importedAtUtc: DateTime.utc(2026, 8, 5),
        ),
        throwsA(isA<PgnFormatException>()),
      );
      expect(await games.watchLibrary().first, isEmpty);
    });

    test('rejects move text ignored by the parser inside a variation', () {
      expect(
        () => const PgnService().parseImport(
          pgn: '1. e4 e5 2. Nf3 (2. Bc4 garbage Nc6) Nc6 *',
          id: 'invalid-variation',
          importedAtUtc: DateTime.utc(2026, 8, 5),
        ),
        throwsA(
          isA<PgnFormatException>().having(
            (error) => error.message,
            'message',
            contains('variation'),
          ),
        ),
      );
    });

    test('exported PGN can be imported with the same move sequence', () {
      final original = _ongoingGame(
        'roundtrip',
        ['e2e4', 'e7e5', 'g1f3', 'b8c6'],
        levelRating: 1500,
        playerSide: Side.white,
      );
      final exported = const PgnService().export(original);
      final imported = const PgnService().parseImport(
        pgn: exported,
        id: 'roundtrip-import',
        importedAtUtc: DateTime.utc(2026, 8, 5),
      );

      expect(
        imported.moves.map((move) => move.uci),
        original.moves.map((move) => move.uci),
      );
      expect(imported.currentFen, original.currentFen);
    });
  });
}

Future<void> _complete(
  DriftGameRepository repository,
  StoredGame ongoing, {
  required StoredGameResult result,
  required DateTime endedAtUtc,
}) async {
  await repository.beginGame(ongoing);
  await repository.completeGame(
    ongoing.copyWith(
      status: StoredGameStatus.completed,
      result: result,
      termination: GameTermination.unknown,
      endedAtUtc: endedAtUtc,
      lastModifiedAtUtc: endedAtUtc,
    ),
  );
}

Future<void> _campaignResult(
  DriftGameRepository repository, {
  required String id,
  required StoredGameResult result,
  required int hour,
  Side playerSide = Side.white,
  int levelRating = 600,
}) {
  return _complete(
    repository,
    _ongoingGame(
      id,
      const [],
      levelRating: levelRating,
      playerSide: playerSide,
      campaignMode: true,
    ),
    result: result,
    endedAtUtc: DateTime.utc(2026, 8, 5, hour),
  );
}

StoredGame _ongoingGame(
  String id,
  List<String> ucis, {
  int? levelRating,
  Side? playerSide,
  bool campaignMode = false,
  bool evaluated = true,
}) {
  var position = Chess.initial;
  final now = DateTime.utc(2026, 8, 5, 12);
  final moves = <StoredGameMove>[];
  for (var index = 0; index < ucis.length; index++) {
    final move = Move.parse(ucis[index])!;
    final (after, san) = position.makeSan(move);
    position = after as Chess;
    moves.add(
      StoredGameMove(
        ply: index + 1,
        uci: move.uci,
        san: san,
        fenAfter: position.fen,
        actor: levelRating == null
            ? GameMoveActor.player
            : index.isEven
            ? GameMoveActor.player
            : GameMoveActor.maia,
        playedAtUtc: now.add(Duration(seconds: index)),
      ),
    );
  }
  return StoredGame(
    id: id,
    startedAtUtc: now,
    lastModifiedAtUtc: now,
    status: StoredGameStatus.ongoing,
    levelRating: levelRating,
    playerSide: playerSide,
    result: StoredGameResult.ongoing,
    evaluated: evaluated,
    campaignMode: campaignMode,
    initialFen: Chess.initial.fen,
    currentFen: position.fen,
    moves: moves,
  );
}
