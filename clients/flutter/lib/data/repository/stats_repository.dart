import 'package:dio/dio.dart';
import 'package:math_mistakes/core/models/stats.dart';

abstract interface class StatsApi {
  Future<StatsOverview> getStatsOverview({CancelToken? cancelToken});

  Future<List<WeaknessItem>> getStatsWeakness({
    required int subjectId,
    int top = 8,
    CancelToken? cancelToken,
  });

  Future<List<TrendPoint>> getStatsTrend({
    required String range,
    required int subjectId,
    CancelToken? cancelToken,
  });
}

class StatsRepository {
  const StatsRepository(this._api);

  final StatsApi _api;

  Future<StatsSnapshot> getStatsSnapshot(
    StatsFilter filter, {
    CancelToken? cancelToken,
  }) async {
    if (!StatsRange.values.contains(filter.range)) {
      throw ArgumentError.value(filter.range, 'range', 'Unsupported range.');
    }
    final overview = await _api.getStatsOverview(cancelToken: cancelToken);
    final weakness = await _api.getStatsWeakness(
      subjectId: filter.subjectId,
      cancelToken: cancelToken,
    );
    final trend = await _api.getStatsTrend(
      range: filter.range,
      subjectId: filter.subjectId,
      cancelToken: cancelToken,
    );
    return StatsSnapshot(overview: overview, weakness: weakness, trend: trend);
  }
}
