import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../features/stats/domain/player_stats.dart';
import 'local/app_database.dart';
import 'repositories/drift_game_repository.dart';
import 'repositories/drift_progress_repository.dart';
import 'repositories/drift_settings_repository.dart';
import 'repositories/drift_stats_repository.dart';
import 'repositories/game_repository.dart';
import 'repositories/progress_repository.dart';
import 'repositories/settings_repository.dart';
import 'repositories/stats_repository.dart';

final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final database = AppDatabase();
  ref.onDispose(database.close);
  return database;
});

final gameRepositoryProvider = Provider<GameRepository>(
  (ref) => DriftGameRepository(ref.watch(appDatabaseProvider)),
);

final progressRepositoryProvider = Provider<ProgressRepository>(
  (ref) => DriftProgressRepository(ref.watch(appDatabaseProvider)),
);

final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => DriftSettingsRepository(ref.watch(appDatabaseProvider)),
);

final statsRepositoryProvider = Provider<StatsRepository>(
  (ref) => DriftStatsRepository(ref.watch(appDatabaseProvider)),
);

final gameIdFactoryProvider = Provider<String Function()>(
  (ref) => const Uuid().v4,
);

final activeGameProvider = StreamProvider<GameSummary?>(
  (ref) => ref.watch(gameRepositoryProvider).watchActiveSummary(),
);

typedef GameFilter = ({int? level, StoredGameResult? result, bool ratedOnly});
const allGames = (level: null, result: null, ratedOnly: false);
final gameFilterProvider = StateProvider<GameFilter>((ref) => allGames);

final opponentRecordProvider = StreamProvider.autoDispose
    .family<OpponentRecord, int>(
      (ref, rating) => ref.watch(statsRepositoryProvider).watchOpponent(rating),
    );

const gameLibraryPageSize = 50;

final gameLibraryPageProvider = StateProvider.autoDispose<int>((ref) => 0);

final gameLibraryProvider = StreamProvider.autoDispose<List<GameSummary>>((
  ref,
) {
  final page = ref.watch(gameLibraryPageProvider);
  final filter = ref.watch(gameFilterProvider);
  return ref
      .watch(gameRepositoryProvider)
      .watchLibrarySummaries(
        limit: gameLibraryPageSize + 1,
        levelRating: filter.level,
        result: filter.result,
        ratedOnly: filter.ratedOnly,
        offset: page * gameLibraryPageSize,
      );
});

final difficultyProgressProvider =
    StreamProvider<List<DifficultyProgressModel>>(
      (ref) => ref.watch(progressRepositoryProvider).watchAll(),
    );

final appSettingsProvider = StreamProvider<StoredAppSettings>(
  (ref) => ref.watch(settingsRepositoryProvider).watch(),
);

final playerStatsProvider = StreamProvider.autoDispose<PlayerStatsSnapshot>(
  (ref) => ref.watch(statsRepositoryProvider).watch(),
);
