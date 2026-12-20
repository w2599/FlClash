import 'package:fl_clash/common/num.dart';
import 'package:test/test.dart';

void main() {
  group('num.fixed', () {
    test('removes trailing zeros', () {
      expect(1.50.fixed(), '1.5');
    });

    test('keeps significant decimals', () {
      expect(1.23.fixed(), '1.23');
    });

    test('removes decimal point when all zeros', () {
      expect(5.00.fixed(), '5');
    });

    test('respects custom decimals', () {
      expect(1.2345.fixed(decimals: 3), '1.234');
    });

    test('handles integers', () {
      expect(42.fixed(), '42');
    });
  });

  group('num.traffic', () {
    test('bytes for small values', () {
      final result = 500.traffic;
      expect(result.value, '500');
      expect(result.unit, 'B');
    });

    test('kilobytes', () {
      final result = 1536.traffic;
      expect(result.value, '1.5');
      expect(result.unit, 'KB');
    });

    test('megabytes', () {
      final result = (1024 * 1024 * 2.5).traffic;
      expect(result.value, '2.5');
      expect(result.unit, 'MB');
    });

    test('gigabytes', () {
      final result = (1024 * 1024 * 1024 * 3.0).traffic;
      expect(result.value, '3');
      expect(result.unit, 'GB');
    });

    test('zero bytes', () {
      final result = 0.traffic;
      expect(result.value, '0');
      expect(result.unit, 'B');
    });
  });

  group('num.shortTraffic', () {
    const mb = 1024 * 1024;

    test('keeps two decimals for speeds below 10 MB', () {
      expect(0.shortTraffic.value, '0.00');
      expect((512 * 1024).shortTraffic.value, '0.50');
      expect(mb.shortTraffic.value, '1.00');
      expect((9.99 * mb).shortTraffic.value, '9.99');
    });

    test('keeps one decimal from 10 MB and whole MB from 100 MB', () {
      expect((10 * mb).shortTraffic.value, '10.0');
      expect((10.12 * mb).shortTraffic.value, '10.1');
      expect((99.9 * mb).shortTraffic.value, '99.9');
      expect((100 * mb).shortTraffic.value, '100');
      expect((100.6 * mb).shortTraffic.value, '101');
      expect((1024 * mb).shortTraffic.unit, ' MB');
    });

    test('drops a decimal when rounding crosses a threshold', () {
      expect((10 * mb - 1).shortTraffic.value, '10.0');
      expect((100 * mb - 1).shortTraffic.value, '100');
    });
  });
}
