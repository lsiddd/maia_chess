import 'package:drift/drift.dart';

import '../../core/constants/difficulty_levels.dart';
import '../../core/theming/board_theme.dart';
import '../local/app_database.dart';
import 'settings_repository.dart';

class DriftSettingsRepository implements SettingsRepository {
  DriftSettingsRepository(this._db);

  final AppDatabase _db;

  @override
  Stream<StoredAppSettings> watch() {
    return (_db.select(
      _db.appSettings,
    )..where((row) => row.id.equals(1))).watchSingle().map(_map);
  }

  @override
  Future<StoredAppSettings> get() async {
    final row = await (_db.select(
      _db.appSettings,
    )..where((row) => row.id.equals(1))).getSingle();
    return _map(row);
  }

  @override
  Future<void> save(StoredAppSettings settings) async {
    settings.timeControl.validate();
    if (!DifficultyLevel.all.any(
      (d) => d.rating == settings.defaultLevelRating,
    )) {
      throw ArgumentError.value(
        settings.defaultLevelRating,
        'defaultLevelRating',
      );
    }
    await _db
        .into(_db.appSettings)
        .insertOnConflictUpdate(
          AppSettingsCompanion.insert(
            id: const Value(1),
            showAttackedPieces: Value(settings.showAttackedPieces),
            ownAttackedPiecesOnly: Value(settings.ownAttackedPiecesOnly),
            pieceSet: Value(settings.pieceSet.name),
            boardTheme: Value(settings.boardTheme.name),
            themeMode: Value(settings.themeMode.name),
            defaultClockEnabled: Value(settings.defaultClockEnabled),
            defaultLevelRating: Value(settings.defaultLevelRating),
            defaultIncrementSeconds: Value(settings.defaultIncrementSeconds),
            defaultTimeMinutes: Value(settings.defaultTimeMinutes),
            updatedAtUtc: DateTime.now().toUtc(),
          ),
        );
  }

  StoredAppSettings _map(AppSettingsRow row) {
    return StoredAppSettings(
      showAttackedPieces: row.showAttackedPieces,
      ownAttackedPiecesOnly: row.ownAttackedPiecesOnly,
      pieceSet: StoredPieceSet.values.byName(row.pieceSet),
      boardTheme: BoardTheme.values.byName(row.boardTheme),
      themeMode: StoredThemeMode.values.byName(row.themeMode),
      defaultClockEnabled: row.defaultClockEnabled,
      defaultLevelRating: row.defaultLevelRating,
      defaultIncrementSeconds: row.defaultIncrementSeconds,
      defaultTimeMinutes: row.defaultTimeMinutes,
    );
  }
}
