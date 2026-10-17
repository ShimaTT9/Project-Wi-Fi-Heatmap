import 'dart:math' as math;

/// Median of [values]; the mean of the two middle values for an even count.
double median(List<double> values) {
  assert(values.isNotEmpty);
  final sorted = List.of(values)..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
}

/// Mean after dropping the single highest and lowest value, so one unusual
/// round does not pull the result. With fewer than 3 values, the plain mean.
double trimmedMean(List<double> values) {
  assert(values.isNotEmpty);
  final sorted = List.of(values)..sort();
  final kept = sorted.length >= 3 ? sorted.sublist(1, sorted.length - 1) : sorted;
  return kept.reduce((a, b) => a + b) / kept.length;
}

/// Mean absolute difference between consecutive values, in the order they
/// were taken. For ping samples this is the jitter. 0 for fewer than 2 values.
double meanAbsDiff(List<double> values) {
  if (values.length < 2) return 0;
  var sum = 0.0;
  for (var i = 1; i < values.length; i++) {
    sum += (values[i] - values[i - 1]).abs();
  }
  return sum / (values.length - 1);
}

/// Latency summary of a speed test's ping phase, in milliseconds.
typedef PingStats = ({double median, double jitter, double min, double max, int count});

/// Null when no request got through.
PingStats? pingStats(List<double> latenciesMs) {
  if (latenciesMs.isEmpty) return null;
  return (
    median: median(latenciesMs),
    jitter: meanAbsDiff(latenciesMs),
    min: latenciesMs.reduce(math.min),
    max: latenciesMs.reduce(math.max),
    count: latenciesMs.length,
  );
}
