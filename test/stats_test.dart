import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/stats.dart';

void main() {
  test('median of an odd count is the middle value', () {
    expect(median([5, 1, 3]), 3);
  });

  test('median of an even count is the mean of the two middle values', () {
    // The old ping code took the upper middle value (40) instead
    expect(median([10, 40, 30, 20]), 25);
  });

  test('trimmed mean drops the highest and lowest round', () {
    expect(trimmedMean([10, 50, 52, 54, 300]), closeTo(52, 1e-9));
  });

  test('trimmed mean of 1–2 values is the plain mean', () {
    expect(trimmedMean([10]), 10);
    expect(trimmedMean([10, 20]), 15);
  });

  test('jitter is the mean change between consecutive samples', () {
    // |22-20| + |19-22| + |24-19| = 2 + 3 + 5 = 10 over 3 steps
    expect(meanAbsDiff([20, 22, 19, 24]), closeTo(10 / 3, 1e-9));
    expect(meanAbsDiff([20]), 0);
  });

  test('ping stats keep decimals; null when no request got through', () {
    expect(pingStats([]), isNull);
    final s = pingStats([20.4, 22.0, 19.6, 24.0])!;
    expect(s.median, closeTo(21.2, 1e-9));
    expect(s.jitter, closeTo((1.6 + 2.4 + 4.4) / 3, 1e-9));
    expect(s.min, 19.6);
    expect(s.max, 24.0);
    expect(s.count, 4);
  });
}
