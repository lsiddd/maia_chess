import '../../features/stats/domain/player_stats.dart';

typedef OpponentRecord = ({LevelResults score, PlayerGameOutcome? lastResult});

abstract interface class StatsRepository {
  Stream<OpponentRecord> watchOpponent(int rating);

  Stream<PlayerStatsSnapshot> watch();

  Future<PlayerStatsSnapshot> get();
}
