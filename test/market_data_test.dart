import 'package:flutter_test/flutter_test.dart';
import 'package:dark_owl_strategy/main.dart';

void main() {
  group('BiQuote candle parsing', () {
    test('reads BiQuote openTime milliseconds as UTC candle-open time', () {
      final expected = DateTime.utc(2026, 12, 23, 13, 45);
      final candle = Candle.fromJson({
        'openTime': expected.millisecondsSinceEpoch,
        'open': 100.0,
        'high': 103.0,
        'low': 99.0,
        'close': 102.0,
      });

      expect(candle.time, expected);
      expect(candle.open, 100.0);
      expect(candle.high, 103.0);
      expect(candle.low, 99.0);
      expect(candle.close, 102.0);
    });

    test('reads numeric-string timestamps and short OHLC keys', () {
      final expected = DateTime.utc(2026, 12, 23, 13, 45);
      final candle = Candle.fromJson({
        'open_time': '${expected.millisecondsSinceEpoch}',
        'o': '100',
        'h': '103',
        'l': '99',
        'c': '102',
      });

      expect(candle.time, expected);
      expect(candle.close, 102.0);
    });

    test('rejects missing timestamps instead of inventing the current time', () {
      expect(
        () => Candle.fromJson({
          'open': 100,
          'high': 103,
          'low': 99,
          'close': 102,
        }),
        throwsFormatException,
      );
    });

    test('rejects impossible OHLC ranges', () {
      expect(
        () => Candle.fromJson({
          'openTime': 1798033500000,
          'open': 100,
          'high': 98,
          'low': 99,
          'close': 101,
        }),
        throwsFormatException,
      );
    });
  });
}
