import 'dart:io' as io;
import 'package:dartchess/dartchess.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:maia_chess/data/local/app_database.dart';
import 'package:maia_chess/data/repositories/drift_game_repository.dart';
import 'package:maia_chess/data/repositories/game_repository.dart';
import 'package:maia_chess/data/repositories/drift_settings_repository.dart';

void main() {
  test(
    'schema 7 remembers free play even if assisted and preserves campaign progress',
    () async {
      final directory = await io.Directory.systemTemp.createTemp('maia-table-');
      addTearDown(() => directory.delete(recursive: true));
      final file = io.File('${directory.path}/games.sqlite');
      final legacy = AppDatabase.forTesting(NativeDatabase(file));
      await legacy.customStatement(
        'UPDATE difficulty_progress SET white_wins=1 WHERE rating=600',
      );
      await legacy.customStatement('''
    INSERT INTO games(id,started_at_utc,last_modified_at_utc,status,result,initial_fen,current_fen,level_rating,player_side,evaluated,campaign_mode,clock_enabled,initial_time_ms,increment_ms)
    VALUES ('first',1,1,'completed','draw','x','x',600,'white',1,0,0,null,0),
      ('latest',2,2,'completed','draw','x','x',1600,'black',0,0,1,0,5000),
      ('local',3,3,'completed','draw','x','x',null,null,1,0,0,null,0),
      ('campaign',4,4,'ongoing','ongoing','x','x',800,'white',1,1,1,120000,0)
    ''');
      await legacy.customStatement(
        'ALTER TABLE app_settings DROP COLUMN default_level_rating',
      );
      await legacy.customStatement(
        'ALTER TABLE app_settings DROP COLUMN default_increment_seconds',
      );
      await legacy.customStatement('PRAGMA user_version=7');
      await legacy.close();
      final db = AppDatabase.forTesting(NativeDatabase(file));
      addTearDown(db.close);
      final repo = DriftSettingsRepository(db);
      final prefs = await repo.get();
      expect(prefs.defaultLevelRating, 1600);
      expect(prefs.timeControl.enabled, isTrue);
      expect(prefs.timeControl.minutes, 0);
      expect(prefs.timeControl.incrementSeconds, 5);
      await repo.save(prefs);
      expect((await db.select(db.difficultyProgress).get()).first.whiteWins, 1);
      expect((await db.select(db.games).get()).length, 4);
    },
  );

  test(
    'schema 5 migration preserves autosave and defaults increment to zero',
    () async {
      final directory = await io.Directory.systemTemp.createTemp(
        'maia-clock-migration-',
      );
      final file = io.File('${directory.path}/games.sqlite');
      final legacy = AppDatabase.forTesting(NativeDatabase(file));
      try {
        await DriftGameRepository(legacy).beginGame(
          StoredGame(
            id: 'timed-game',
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
            initialTimeMs: 60000,
            whiteTimeMs: 45000,
            blackTimeMs: 60000,
          ),
        );
        await legacy.customStatement(
          'ALTER TABLE games DROP COLUMN increment_ms',
        );
        await legacy.customStatement(
          'ALTER TABLE app_settings DROP COLUMN default_level_rating',
        );
        await legacy.customStatement(
          'ALTER TABLE app_settings DROP COLUMN default_increment_seconds',
        );
        await legacy.customStatement('PRAGMA user_version = 5');
      } finally {
        await legacy.close();
      }
      final upgraded = AppDatabase.forTesting(NativeDatabase(file));
      try {
        final restored = await DriftGameRepository(upgraded).getActiveGame();
        expect(restored!.id, 'timed-game');
        expect(restored.whiteTimeMs, 45000);
        expect(restored.blackTimeMs, 60000);
        expect(restored.incrementMs, 0);
        expect(restored.clockEnabled, isTrue);
      } finally {
        await upgraded.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
