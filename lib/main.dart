import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_background/flutter_background.dart';

const gold = Color(0xFFD6AE55);
const bg = Color(0xFF08090B);
const panel = Color(0xFF14171B);
const green = Color(0xFF20C77A);
const red = Color(0xFFE45454);
const pairs = ['XAUUSD', 'EURUSD', 'GBPUSD', 'BTCUSD'];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DarkOwlApp());
}

class DarkOwlApp extends StatelessWidget {
  const DarkOwlApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'DARK OWL STRATEGY',
    theme: ThemeData.dark(useMaterial3: true).copyWith(
      scaffoldBackgroundColor: bg,
      colorScheme: const ColorScheme.dark(primary: gold, surface: panel),
      appBarTheme: const AppBarTheme(backgroundColor: bg, foregroundColor: gold),
      cardColor: panel,
    ),
    home: const OwlHome(),
  );
}

class Candle {
  final DateTime time;
  final double open, high, low, close;
  Candle(this.time, this.open, this.high, this.low, this.close);
  factory Candle.fromJson(Map<String, dynamic> j) {
    double n(dynamic v) => v is num ? v.toDouble() : double.parse('$v');
    // BiQuote OHLC uses openTime (Unix milliseconds). Never substitute "now":
    // that makes a missing timestamp look like an unfinished candle.
    final t = j['openTime'] ?? j['open_time'] ?? j['time'] ?? j['timestamp'] ?? j['date'];
    if (t == null) throw const FormatException('Candle timestamp is missing.');
    DateTime dt;
    if (t is num) {
      dt = DateTime.fromMillisecondsSinceEpoch(
        t > 9999999999 ? t.toInt() : (t * 1000).toInt(), isUtc: true);
    } else {
      final raw = '$t'.trim();
      final numeric = num.tryParse(raw);
      if (numeric != null) {
        dt = DateTime.fromMillisecondsSinceEpoch(
          numeric > 9999999999 ? numeric.toInt() : (numeric * 1000).toInt(), isUtc: true);
      } else {
        final parsed = DateTime.tryParse(raw);
        if (parsed == null) throw FormatException('Invalid candle timestamp: $raw');
        dt = parsed.toUtc();
      }
    }
    final candle = Candle(dt, n(j['open'] ?? j['o']), n(j['high'] ?? j['h']),
        n(j['low'] ?? j['l']), n(j['close'] ?? j['c']));
    if (![candle.open, candle.high, candle.low, candle.close].every((v) => v.isFinite) ||
        candle.high < candle.low || candle.high < candle.open ||
        candle.high < candle.close || candle.low > candle.open ||
        candle.low > candle.close) {
      throw const FormatException('Invalid OHLC candle values.');
    }
    return candle;
  }
}

class Quote {
  final String symbol;
  final double price;
  final DateTime time;
  Quote(this.symbol, this.price, this.time);
}

class MarketApi {
  static const base = 'https://biquote.io';

  static Future<Map<String, Quote>> latest(List<String> symbols) async {
    final uri = Uri.parse('$base/api/latest').replace(
      queryParameters: {'symbols': symbols},
    );

    final res = await http.get(uri).timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw Exception('Quote server HTTP ${res.statusCode}');
    }

    final decoded = jsonDecode(res.body);
    final out = <String, Quote>{};

    double? readPrice(dynamic item) {
      if (item is! Map) return null;

      final m = Map<String, dynamic>.from(item);
      final candidates = [
        m['mid'],
        m['price'],
        m['close'],
        m['last'],
      ];

      for (final candidate in candidates) {
        final value = candidate is num
            ? candidate.toDouble()
            : double.tryParse('$candidate');

        if (value != null && value > 0) return value;
      }

      final bid = m['bid'];
      final ask = m['ask'];

      final b = bid is num ? bid.toDouble() : double.tryParse('$bid');
      final a = ask is num ? ask.toDouble() : double.tryParse('$ask');

      if (b != null && a != null && b > 0 && a > 0) {
        return (b + a) / 2;
      }

      return null;
    }

    void addQuote(String symbol, dynamic item) {
      final sym = symbol.toUpperCase();
      if (!symbols.map((e) => e.toUpperCase()).contains(sym)) return;

      final value = item is num
          ? (item > 0 ? item.toDouble() : null)
          : readPrice(item);

      if (value != null && value > 0) {
        out[sym] = Quote(sym, value, DateTime.now());
      }
    }

    if (decoded is List) {
      for (final item in decoded) {
        if (item is Map) {
          final m = Map<String, dynamic>.from(item);
          final symbol =
              '${m['symbol'] ?? m['pair'] ?? m['ticker'] ?? ''}';
          if (symbol.isNotEmpty) addQuote(symbol, m);
        }
      }
    } else if (decoded is Map) {
      dynamic rows = decoded;

      for (final key in ['data', 'quotes', 'results']) {
        if (decoded[key] is List || decoded[key] is Map) {
          rows = decoded[key];
          break;
        }
      }

      if (rows is List) {
        for (final item in rows) {
          if (item is Map) {
            final m = Map<String, dynamic>.from(item);
            final symbol =
                '${m['symbol'] ?? m['pair'] ?? m['ticker'] ?? ''}';
            if (symbol.isNotEmpty) addQuote(symbol, m);
          }
        }
      } else if (rows is Map) {
        rows.forEach((key, value) {
          addQuote('$key', value);
        });
      }
    }

    if (out.isEmpty) {
      throw Exception('No valid Biquote prices recognised.');
    }

    return out;
  }

  static Future<List<Candle>> candles(String symbol, String interval) async {
    final uri = Uri.parse('$base/api/$symbol/ohlc').replace(queryParameters: {'interval': interval});
    final res = await http.get(uri).timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) throw Exception('Candle server HTTP ${res.statusCode}');
    final decoded = jsonDecode(res.body);
    dynamic rows = decoded;
    for (var depth = 0; depth < 4 && rows is Map; depth++) {
      final map = Map<String, dynamic>.from(rows);
      dynamic next;
      for (final key in ['data', 'candles', 'ohlc', 'bars', 'result']) {
        if (map.containsKey(key)) { next = map[key]; break; }
      }
      if (next == null) break;
      rows = next;
    }
    if (rows is Map) {
      final map = Map<String, dynamic>.from(rows);
      for (final key in ['data', 'candles', 'ohlc', 'bars']) {
        if (map[key] is List) { rows = map[key]; break; }
      }
    }
    if (rows is! List) throw Exception('Unexpected $interval candle response format for $symbol.');
    final out = <Candle>[];
    for (final e in rows) {
      if (e is Map) {
        try { out.add(Candle.fromJson(Map<String, dynamic>.from(e))); } catch (_) {}
      }
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    if (out.length < 12) throw Exception('Not enough $interval candle history for $symbol.');
    return out;
  }
}

class Signal {
  final String pair, side, level, setup, confidence;
  final double entry, stop, target1, target2;
  final DateTime created;
  String outcome;
  Signal({required this.pair, required this.side, required this.level, required this.setup,
    required this.confidence, required this.entry, required this.stop, required this.target1,
    required this.target2, required this.created, this.outcome = 'OPEN'});
  Map<String, dynamic> toJson() => {
    'pair':pair,'side':side,'level':level,'setup':setup,'confidence':confidence,
    'entry':entry,'stop':stop,'target1':target1,'target2':target2,
    'created':created.toIso8601String(),'outcome':outcome
  };
  factory Signal.fromJson(Map<String,dynamic> j) => Signal(
    pair:j['pair'], side:j['side'], level:j['level'], setup:j['setup'],
    confidence:j['confidence'], entry:(j['entry'] as num).toDouble(),
    stop:(j['stop'] as num).toDouble(), target1:(j['target1'] as num).toDouble(),
    target2:(j['target2'] as num).toDouble(), created:DateTime.parse(j['created']),
    outcome:j['outcome'] ?? 'OPEN');
}

class MarketLevels {
  final Map<String,double> values;
  MarketLevels(this.values);
  double? operator [](String key)=>values[key];
  Iterable<double> get all=>values.values;
  static MarketLevels fromCandles(List<Candle> bars) {
    final out=<String,double>{};
    if(bars.isEmpty) return MarketLevels(out);
    DateTime eat(DateTime t)=>t.toUtc().add(const Duration(hours:3));
    final today=eat(DateTime.now().toUtc());
    final day=DateTime(today.year,today.month,today.day);
    final prev=day.subtract(const Duration(days:1));
    final current=<Candle>[], previous=<Candle>[];
    for(final c in bars) {
      final t=eat(c.time);
      final d=DateTime(t.year,t.month,t.day);
      if(d==day) current.add(c);
      if(d==prev) previous.add(c);
    }
    if(previous.isNotEmpty) {
      out['PDH']=previous.map((c)=>c.high).reduce((a,b)=>math.max(a,b).toDouble());
      out['PDL']=previous.map((c)=>c.low).reduce((a,b)=>math.min(a,b).toDouble());
    }
    void session(String name,int from,int to) {
      final selected=current.where((c) {
        final t=eat(c.time);
        final m=t.hour*60+t.minute;
        return m>=from*60 && m<to*60;
      }).toList();
      if(selected.isNotEmpty) {
        out['$name High']=selected.map((c)=>c.high).reduce(math.max);
        out['$name Low']=selected.map((c)=>c.low).reduce(math.min);
      }
    }
    session('Asian',3,11);
    session('London',10,13);
    session('New York',16,19);
    return MarketLevels(out);
  }
}

class StrategyEngine {
  static List<int> _swingHighs(List<Candle> b) {
    final r=<int>[];
    for(int i=2;i<b.length-2;i++) {
      if(b[i].high>b[i-1].high && b[i].high>b[i-2].high &&
         b[i].high>=b[i+1].high && b[i].high>=b[i+2].high) r.add(i);
    }
    return r;
  }
  static List<int> _swingLows(List<Candle> b) {
    final r=<int>[];
    for(int i=2;i<b.length-2;i++) {
      if(b[i].low<b[i-1].low && b[i].low<b[i-2].low &&
         b[i].low<=b[i+1].low && b[i].low<=b[i+2].low) r.add(i);
    }
    return r;
  }
  static bool _bullReject(Candle c,Candle? prev) {
    final range=c.high-c.low;
    if(range<=0 || c.close<=c.open) return false;
    final body=(c.close-c.open).abs();
    final lower=math.min(c.open,c.close)-c.low;
    final engulf=prev!=null && prev.close<prev.open && c.close>prev.open && c.open<prev.close;
    return engulf || (lower>=body*1.5 && (c.high-c.close)<=range*.25);
  }
  static bool _bearReject(Candle c,Candle? prev) {
    final range=c.high-c.low;
    if(range<=0 || c.close>=c.open) return false;
    final body=(c.close-c.open).abs();
    final upper=c.high-math.max(c.open,c.close);
    final engulf=prev!=null && prev.close>prev.open && c.close<prev.open && c.open>prev.close;
    return engulf || (upper>=body*1.5 && (c.close-c.low)<=range*.25);
  }
  static String lastReason = 'Not analysed';

  // Quasimodo (QML) reversal route. It is an additional route; the original
  // sweep -> CHoCH -> BOS -> iFVG route below remains unchanged.
  static Signal? _qmlSignal(String pair, List<Candle> b, bool bullish, bool bearish, MarketLevels levels) {
    if (b.length < 35) return null;
    final pivots = <MapEntry<String,int>>[
      ..._swingLows(b).map((i) => MapEntry('L', i)),
      ..._swingHighs(b).map((i) => MapEntry('H', i)),
    ]..sort((a, z) => a.value.compareTo(z.value));

    // Keep an alternating pivot sequence; for consecutive pivots of the same
    // type retain the more extreme one.
    final alternating = <MapEntry<String,int>>[];
    for (final p in pivots) {
      if (alternating.isEmpty || alternating.last.key != p.key) {
        alternating.add(p);
      } else {
        final old = alternating.last.value;
        final moreExtreme = p.key == 'H' ? b[p.value].high > b[old].high
                                         : b[p.value].low < b[old].low;
        if (moreExtreme) alternating[alternating.length - 1] = p;
      }
    }

    final last = b.last;
    final prev = b.length > 1 ? b[b.length - 2] : null;

    if (bullish) {
      for (int i = alternating.length - 5; i >= 0; i--) {
        final p = alternating.sublist(i, i + 5);
        if (p[0].key != 'L' || p[1].key != 'H' || p[2].key != 'L' ||
            p[3].key != 'H' || p[4].key != 'L') continue;
        final leftLow = b[p[0].value].low;
        final headLow = b[p[2].value].low;
        final neckline = math.max(b[p[1].value].high, b[p[3].value].high).toDouble();
        final rightLow = b[p[4].value].low;
        if (!(headLow < leftLow && rightLow > headLow && rightLow < neckline)) continue;
        // The QML head must sweep and reclaim a mapped institutional/session low.
        final headCandle = b[p[2].value];
        final sweptLow = levels.values.entries.where((e) =>
          e.key.endsWith('Low') && headCandle.low < e.value && headCandle.close > e.value).toList();
        if (sweptLow.isEmpty) continue;
        final liquidityName = sweptLow.first.key;
        // Require a completed-candle neckline break AFTER the right shoulder,
        // followed by a later retest/rejection on the latest closed candle.
        var brokeNeckline = false;
        for (int j = p[4].value + 1; j < b.length - 1; j++) {
          if (b[j].close > neckline) { brokeNeckline = true; break; }
        }
        if (!brokeNeckline || last.low > neckline || last.high < neckline ||
            last.close <= neckline || !_bullReject(last, prev)) continue;
        final entry = last.close;
        final stop = math.min(rightLow, headLow) -
            (b[p[4].value].high - b[p[4].value].low) * .10;
        final risk = entry - stop;
        if (risk <= 0) continue;
        return Signal(pair: pair, side: 'BUY', level: 'BULLISH QML • $liquidityName SWEEP',
          entry: entry, stop: stop, target1: entry + risk * 2,
          target2: entry + risk * 3,
          setup: 'Bullish QML: lower-low head → higher right shoulder → neckline break → retest → bullish rejection',
          confidence: 'M15 BULLISH • M5 QML CONFIRMED', created: last.time.toLocal());
      }
    }

    if (bearish) {
      for (int i = alternating.length - 5; i >= 0; i--) {
        final p = alternating.sublist(i, i + 5);
        if (p[0].key != 'H' || p[1].key != 'L' || p[2].key != 'H' ||
            p[3].key != 'L' || p[4].key != 'H') continue;
        final leftHigh = b[p[0].value].high;
        final headHigh = b[p[2].value].high;
        final neckline = math.min(b[p[1].value].low, b[p[3].value].low).toDouble();
        final rightHigh = b[p[4].value].high;
        if (!(headHigh > leftHigh && rightHigh < headHigh && rightHigh > neckline)) continue;
        // The QML head must sweep and reclaim a mapped institutional/session high.
        final headCandle = b[p[2].value];
        final sweptHigh = levels.values.entries.where((e) =>
          e.key.endsWith('High') && headCandle.high > e.value && headCandle.close < e.value).toList();
        if (sweptHigh.isEmpty) continue;
        final liquidityName = sweptHigh.first.key;
        var brokeNeckline = false;
        for (int j = p[4].value + 1; j < b.length - 1; j++) {
          if (b[j].close < neckline) { brokeNeckline = true; break; }
        }
        if (!brokeNeckline || last.high < neckline || last.low > neckline ||
            last.close >= neckline || !_bearReject(last, prev)) continue;
        final entry = last.close;
        final stop = math.max(rightHigh, headHigh) +
            (b[p[4].value].high - b[p[4].value].low) * .10;
        final risk = stop - entry;
        if (risk <= 0) continue;
        return Signal(pair: pair, side: 'SELL', level: 'BEARISH QML • $liquidityName SWEEP',
          entry: entry, stop: stop, target1: entry - risk * 2,
          target2: entry - risk * 3,
          setup: 'Bearish QML: higher-high head → lower right shoulder → neckline break → retest → bearish rejection',
          confidence: 'M15 BEARISH • M5 QML CONFIRMED', created: last.time.toLocal());
      }
    }
    return null;
  }

  static Signal? analyse(String pair,List<Candle> m15,List<Candle> m5,double price) {
    lastReason = 'Checking market structure';
    if(m15.length<35 || m5.length<45) {
      lastReason = 'Insufficient history: need 35 M15 and 45 M5 candles';
      return null;
    }
    final now=DateTime.now().toUtc();
    final closed15=m15.where((c)=>c.time.toUtc().add(const Duration(minutes:15)).isBefore(now) || c.time.toUtc().add(const Duration(minutes:15)).isAtSameMomentAs(now)).toList();
    final closed5=m5.where((c)=>c.time.toUtc().add(const Duration(minutes:5)).isBefore(now) || c.time.toUtc().add(const Duration(minutes:5)).isAtSameMomentAs(now)).toList();
    if(closed15.length<30 || closed5.length<35) {
      lastReason = 'Insufficient CLOSED candles: need 30 M15 and 35 M5';
      return null;
    }
    final levels=MarketLevels.fromCandles(closed15.length>250?closed15.sublist(closed15.length-250):closed15);
    final highs=_swingHighs(closed15), lows=_swingLows(closed15);
    if(highs.length<2 || lows.length<2) {
      lastReason = 'Waiting for two confirmed M15 swing highs and lows';
      return null;
    }
    final h1=closed15[highs[highs.length-1]].high, h0=closed15[highs[highs.length-2]].high;
    final l1=closed15[lows[lows.length-1]].low, l0=closed15[lows[lows.length-2]].low;
    // Confirm direction from either a completed HH/HL or LH/LL sequence,
    // or a completed M15 candle closing beyond the latest confirmed swing.
    // The breakout alternative avoids remaining directionless during a valid
    // structure break while still requiring a closed candle (never live price).
    final lastM15Close=closed15.last.close;
    final bullish=(h1>h0 && l1>l0) || lastM15Close>h1;
    final bearish=(h1<h0 && l1<l0) || lastM15Close<l1;
    if(!bullish && !bearish) {
      lastReason = 'M15 has no HH/HL, LH/LL, or confirmed swing-break close';
      return null;
    }

    var sawSweep = false, sawChoch = false, sawBos = false;
    var sawZone = false, sawRetest = false, sawRejection = false;
    final b=closed5.length>100?closed5.sublist(closed5.length-100):closed5;
    final last=b.last, prev=b.length>1?b[b.length-2]:null;
    final qmlSignal = _qmlSignal(pair, b, bullish, bearish, levels);
    if (qmlSignal != null) return qmlSignal;
    final levelMap=levels.values;
    // Include confirmed M5 swing liquidity as well as higher-timeframe levels.
    // These are completed-candle pivots only; the M15 bias and all later
    // CHoCH/BOS/iFVG/retest/rejection confirmations remain mandatory.
    final m5SwingHighs=_swingHighs(b);
    final m5SwingLows=_swingLows(b);
    final supports=<MapEntry<String,double>>[
      ...levelMap.entries.where((e)=>e.key.endsWith('Low')),
      ...lows.reversed.take(5).map((i)=>MapEntry('M15 Support',closed15[i].low)),
      ...m5SwingLows.reversed.take(8).map((i)=>MapEntry('M5 Swing Low',b[i].low))
    ];
    final resistances=<MapEntry<String,double>>[
      ...levelMap.entries.where((e)=>e.key.endsWith('High')),
      ...highs.reversed.take(5).map((i)=>MapEntry('M15 Resistance',closed15[i].high)),
      ...m5SwingHighs.reversed.take(8).map((i)=>MapEntry('M5 Swing High',b[i].high))
    ];
    final recentStart=math.max(5,b.length-30).toInt();
    if(bullish) {
      for(int si=recentStart;si<b.length-8;si++) {
        final sweep=b[si];
        final swept=supports.where((e)=>sweep.low<e.value && sweep.close>e.value).toList();
        if(swept.isEmpty) continue;
        sawSweep = true;
        final priorHighs=_swingHighs(b.sublist(0,si));
        if(priorHighs.isEmpty) continue;
        final chochLevel=b[priorHighs.last].high;
        int ci=-1;
        for(int j=si+1;j<b.length-5;j++) { if(b[j].close>chochLevel){ci=j;break;} }
        if(ci<0) continue;
        sawChoch = true;
        final bosLevel=b[ci].high;
        int bi=-1;
        for(int j=ci+1;j<b.length-3;j++) { if(b[j].close>bosLevel){bi=j;break;} }
        if(bi<0) continue;
        sawBos = true;
        for(int gi=math.max(2,si-20).toInt();gi<ci;gi++) {
          final upper=b[gi-2].low, lower=b[gi].high;
          if(upper<=lower) continue;
          final flipped=b.skip(gi+1).take(ci-gi).any((c)=>c.close>upper);
          if(!flipped) continue;
          sawZone = true;
          final touched=last.low<=upper && last.high>=lower;
          if(!touched) continue;
          sawRetest = true;
          if(!_bullReject(last,prev) || last.close<upper) continue;
          sawRejection = true;
          final stop=sweep.low-(sweep.high-sweep.low)*.10, entry=last.close, risk=entry-stop;
          if(risk<=0) continue;
          final above=resistances.map((e)=>e.value).where((v)=>v>entry).toList()..sort();
          final tp2=above.isNotEmpty?above.first:entry+risk*3;
          return Signal(pair:pair,side:'BUY',level:swept.first.key,entry:entry,stop:stop,target1:entry+risk*2,target2:tp2,setup:'PD/session/support sweep → reclaim → M5 CHoCH → BOS → bullish iFVG retest → bullish rejection',confidence:'M15 BULLISH • M5 CONFIRMED',created:last.time.toLocal());
        }
      }
    }
    if(bearish) {
      for(int si=recentStart;si<b.length-8;si++) {
        final sweep=b[si];
        final swept=resistances.where((e)=>sweep.high>e.value && sweep.close<e.value).toList();
        if(swept.isEmpty) continue;
        sawSweep = true;
        final priorLows=_swingLows(b.sublist(0,si));
        if(priorLows.isEmpty) continue;
        final chochLevel=b[priorLows.last].low;
        int ci=-1;
        for(int j=si+1;j<b.length-5;j++) { if(b[j].close<chochLevel){ci=j;break;} }
        if(ci<0) continue;
        sawChoch = true;
        final bosLevel=b[ci].low;
        int bi=-1;
        for(int j=ci+1;j<b.length-3;j++) { if(b[j].close<bosLevel){bi=j;break;} }
        if(bi<0) continue;
        sawBos = true;
        for(int gi=math.max(2,si-20);gi<ci;gi++) {
          final lower=b[gi-2].high, upper=b[gi].low;
          if(lower>=upper) continue;
          final flipped=b.skip(gi+1).take(ci-gi).any((c)=>c.close<lower);
          if(!flipped) continue;
          sawZone = true;
          final touched=last.high>=lower && last.low<=upper;
          if(!touched) continue;
          sawRetest = true;
          if(!_bearReject(last,prev) || last.close>lower) continue;
          sawRejection = true;
          final stop=sweep.high+(sweep.high-sweep.low)*.10, entry=last.close, risk=stop-entry;
          if(risk<=0) continue;
          final below=supports.map((e)=>e.value).where((v)=>v<entry).toList()..sort((a,b)=>b.compareTo(a));
          final tp2=below.isNotEmpty?below.first:entry-risk*3;
          return Signal(pair:pair,side:'SELL',level:swept.first.key,entry:entry,stop:stop,target1:entry-risk*2,target2:tp2,setup:'PD/session/resistance sweep → reclaim → M5 CHoCH → BOS → bearish iFVG retest → bearish rejection',confidence:'M15 BEARISH • M5 CONFIRMED',created:last.time.toLocal());
        }
      }
    }
    lastReason = !sawSweep
        ? 'No M5 liquidity sweep of a tracked PD/session/swing level'
        : !sawChoch
            ? 'Sweep found; waiting for M5 CHoCH'
            : !sawBos
                ? 'CHoCH found; waiting for a second M5 BOS close'
                : !sawZone
                    ? 'BOS found; waiting for a valid inverted FVG zone'
                    : !sawRetest
                        ? 'iFVG found; price has not retested the zone'
                        : !sawRejection
                            ? 'Zone retested; waiting for a confirmed rejection candle'
                            : 'Setup did not pass final risk checks';
    return null;
  }
}
class OwlHome extends StatefulWidget {
  const OwlHome({super.key});
  @override
  State<OwlHome> createState() => _OwlHomeState();
}

class _OwlHomeState extends State<OwlHome> {
  final FlutterLocalNotificationsPlugin notifications = FlutterLocalNotificationsPlugin();
  int tab = 0;
  bool scanning = false, busy = false;
  Timer? timer;
  String status = 'READY — waiting for scan';
  String selected = 'XAUUSD';
  Map<String, Quote> quotes = {};
  final Map<String, String> pairStatus = {for (final p in pairs) p:'NOT SCANNED'};
  Map<String, bool> enabled = {for (final p in pairs) p:true};
  List<Signal> signals = [], history = [];
  Map<String, double> dayHigh = {}, dayLow = {};
  Map<String, MarketLevels> levelsByPair = {};
  DateTime? lastScan;
  static Timer? _sharedScanTimer;
  static _OwlHomeState? _scannerOwner;

  late final Future<void> notificationsReady;

  @override
  void initState() {
    super.initState();
    notificationsReady = _initializeNotifications();
    _scannerOwner = this;
    _load();
  }
  @override
  void dispose() {
    // Keep the shared scan timer alive while Android runs the foreground service.
    super.dispose();
  }

  Future<void> _initializeNotifications() async {
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    await notifications.initialize(const InitializationSettings(android: androidSettings));
    final android = notifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android != null) {
      await android.createNotificationChannel(const AndroidNotificationChannel(
        'dark_owl_signals_v2',
        'Dark Owl Signal Alerts',
        description: 'Sound and vibration alerts for confirmed Dark Owl BUY and SELL setups',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      ));
      await android.createNotificationChannel(const AndroidNotificationChannel(
        'dark_owl_status_v1',
        'Dark Owl Scanner Status',
        description: 'Persistent status while the market scanner is running',
        importance: Importance.low,
        playSound: false,
        enableVibration: false,
      ));
      await android.requestNotificationsPermission();
    }
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('history') ?? '[]';
    try { history = (jsonDecode(raw) as List).map((e)=>Signal.fromJson(Map<String,dynamic>.from(e))).toList(); } catch (_) {}
    final wasScanning = p.getBool('scanner_running') ?? false;
    final prefs = p.getString('enabled');
    if (prefs != null) {
      try { final m = Map<String,dynamic>.from(jsonDecode(prefs)); enabled = {for(final pair in pairs) pair:(m[pair] ?? true) as bool}; } catch (_) {}
    }
    if (wasScanning) {
      final ready = await _startBackgroundExecution();
      if (ready) {
        _scannerOwner = this;
        if (mounted) setState(() { scanning = true; status = 'SCANNER RESTORED — running in background'; });
        _sharedScanTimer ??= Timer.periodic(const Duration(seconds: 60), (_) => _scannerOwner?._scan());
        await _showScannerNotification(detail: 'SCANNER RESTORED • MARKET IS BEING REFRESHED EVERY 60 SECONDS');
        _scan();
      }
    }
    if (mounted) setState(() {});
  }

  Future<bool> _startBackgroundExecution() async {
    try {
      final initialized = await FlutterBackground.initialize(
        androidConfig: const FlutterBackgroundAndroidConfig(
          notificationTitle: 'DARK OWL — SCANNING ACTIVE',
          notificationText: 'MARKET IS BEING REFRESHED • automatic 60-second scanning',
          notificationImportance: AndroidNotificationImportance.normal,
          enableWifiLock: true,
        ),
      );
      if (!initialized) return false;
      return await FlutterBackground.enableBackgroundExecution();
    } catch (_) { return false; }
  }

  Future<void> _notifySignal(Signal signal) async {
    try {
      await notificationsReady;
      const channel = 'dark_owl_signals_v2';
      final details = NotificationDetails(android: AndroidNotificationDetails(
        channel,
        'Dark Owl Signal Alerts',
        channelDescription: 'Confirmed trading setup alerts',
        importance: Importance.max,
        priority: Priority.high,
        playSound: true,
        enableVibration: true,
        styleInformation: BigTextStyleInformation(
          '${signal.pair} ${signal.side}\nEntry: ${fmt(signal.entry)}  Stop: ${fmt(signal.stop)}\nTP1: ${fmt(signal.target1)}  TP2: ${fmt(signal.target2)}\n${signal.setup}',
        ),
      ));
      await notifications.show(
        signal.pair.hashCode & 0x7fffffff,
        'DARK OWL — ${signal.side}',
        '${signal.pair} • ${signal.confidence}',
        details,
      );
    } catch (e) {
      if (mounted) setState(() => status = 'SIGNAL SAVED — notification error: $e');
    }
  }

  Future<void> _showScannerNotification({String? detail}) async {
    try {
      await notificationsReady;
      final active = pairs.where((p) => enabled[p] == true).toList();
      final body = detail ?? (active.isEmpty
          ? 'No market pairs enabled'
          : 'Scanning ${active.join(' • ')} • refresh every 60 seconds');
      await notifications.show(
        9001,
        scanning ? 'DARK OWL — SCANNING ACTIVE' : 'DARK OWL — SCANNER PAUSED',
        body,
        const NotificationDetails(android: AndroidNotificationDetails(
          'dark_owl_status_v1',
          'Dark Owl Scanner Status',
          channelDescription: 'Persistent status while the market scanner is running',
          importance: Importance.low,
          priority: Priority.low,
          ongoing: true,
          autoCancel: false,
          onlyAlertOnce: true,
          showWhen: false,
          category: AndroidNotificationCategory.service,
          visibility: NotificationVisibility.public,
        )),
      );
    } catch (_) {
      // Signal alerts remain independent if the status notification cannot be shown.
    }
  }

  Future<void> _hideScannerNotification() async {
    try {
      await notificationsReady;
      await notifications.cancel(9001);
    } catch (_) {}
  }

  Future<void> _sendTestNotification() async {
    try {
      await notificationsReady;
      const channel = 'dark_owl_signals_v2';
      await notifications.show(
        0,
        'DARK OWL — TEST ALERT',
        'Notifications are working. Confirmed BUY/SELL alerts are enabled.',
        const NotificationDetails(android: AndroidNotificationDetails(
          channel,
          'Dark Owl Signal Alerts',
          channelDescription: 'Confirmed trading setup alerts',
          importance: Importance.max,
          priority: Priority.high,
          playSound: true,
          enableVibration: true,
        )),
      );
      if (mounted) setState(() => status = 'TEST ALERT SENT — check your notification shade');
    } catch (e) {
      if (mounted) setState(() => status = 'NOTIFICATION TEST FAILED — $e');
    }
  }

  void _evaluateOutcomes(Map<String, Quote> current) {
    for(final signal in history.where((x)=>x.outcome=='OPEN')) {
      final q=current[signal.pair]; if(q==null) continue;
      final stopped=signal.side=='BUY'?q.price<=signal.stop:q.price>=signal.stop;
      final target=signal.side=='BUY'?q.price>=signal.target1:q.price<=signal.target1;
      if(stopped||target) signal.outcome=target?'WIN':'LOSS';
    }
  }
  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('history', jsonEncode(history.map((e)=>e.toJson()).toList()));
    await p.setString('enabled', jsonEncode(enabled));
  }

  // Kenya uses Africa/Nairobi time (UTC+3 year-round).
  DateTime get eatNow => DateTime.now().toUtc().add(const Duration(hours:3));

  bool get inSignalSession => true; // Signal analysis is enabled 24/7 (EAT).

  String get sessionStatus => '24/7 HUNTING — SIGNAL CONDITIONS ACTIVE';

  Future<void> _toggleScan() async {
    if (scanning) {
      _sharedScanTimer?.cancel();
      _sharedScanTimer = null;
      await (await SharedPreferences.getInstance()).setBool('scanner_running', false);
      if (mounted) setState(() { scanning = false; status = 'SCANNER PAUSED'; });
      await _hideScannerNotification();
      try { await FlutterBackground.disableBackgroundExecution(); } catch (_) {}
    } else {
      final ready = await _startBackgroundExecution();
      if (!ready) {
        if (mounted) setState(() => status = 'BACKGROUND EXECUTION NOT ENABLED — allow the foreground notification and retry');
        return;
      }
      _scannerOwner = this;
      await (await SharedPreferences.getInstance()).setBool('scanner_running', true);
      if (mounted) setState(() { scanning = true; status = sessionStatus; });
      await _showScannerNotification(detail: 'MARKET IS BEING REFRESHED • next refresh in 60 seconds');
      await _scan();
      _sharedScanTimer ??= Timer.periodic(const Duration(seconds: 60), (_) => _scannerOwner?._scan());
    }
  }

  Future<void> _scan() async {
    if (busy) return;
    final active = pairs.where((p)=>enabled[p] == true).toList();
    if (active.isEmpty) { if (mounted) setState(()=>status='Enable at least one pair in Settings.'); return; }
    busy = true;
    if (mounted) setState(() { status = sessionStatus; });
    if (scanning) {
      await _showScannerNotification(detail: 'REFRESHING MARKET NOW • ${active.join(' • ')}');
    }
    try {
      final q = await MarketApi.latest(active);
      final newSignals = <Signal>[];
      for (final pair in active) {
        final quote = q[pair];
        if (quote == null) {
          pairStatus[pair] = 'QUOTE MISSING — check provider symbol/feed';
          continue;
        }
        try {
          pairStatus[pair] = 'FETCHING M15 + M5';
          final m15 = await MarketApi.candles(pair, '15m');
          final m5 = await MarketApi.candles(pair, '5m');
          final marketLevels = MarketLevels.fromCandles(m15);
          levelsByPair[pair] = marketLevels;
          // Early Owl and Asian hours collect/mark levels only; no signal analysis.
          final huntingNow = inSignalSession;
          final sig = huntingNow ? StrategyEngine.analyse(pair, m15, m5, quote.price) : null;
          if (!huntingNow) {
            pairStatus[pair] = 'SESSION CLOSED — scan/mark only';
          } else if (sig == null) {
            pairStatus[pair] = 'WAIT — ${StrategyEngine.lastReason}';
          }
          if (sig != null && huntingNow) {
            final alreadyAlerted = [...history, ...newSignals].any((x) =>
                x.pair == sig.pair &&
                x.side == sig.side &&
                x.created.toUtc().isAtSameMomentAs(sig.created.toUtc()));
            if (alreadyAlerted) {
              pairStatus[pair] = 'WAIT — this M5 candle already generated an alert';
            } else {
              newSignals.add(sig);
              pairStatus[pair] = 'SIGNAL READY — ${sig.side}';
            }
          }
        } catch (e) {
          pairStatus[pair] = 'DATA ERROR — ${e.toString().replaceFirst('Exception: ', '')}';
        }
      }
      quotes = q;
      _evaluateOutcomes(q);
      lastScan = DateTime.now();
      signals.insertAll(0, newSignals);
      if (signals.length > 30) signals = signals.take(30).toList();
      status = newSignals.isNotEmpty ? 'DARK OWL SIGNAL DETECTED' : sessionStatus;
      if (mounted) setState(() {});
      for (final s in newSignals) { history.insert(0,s); await _notifySignal(s); }
      await _save();
    } catch (e) {
      if (mounted) setState(()=>status='DATA ERROR — ${e.toString().replaceFirst('Exception: ','')}');
    } finally {
      busy = false;
      if (mounted) setState(() {});
      if (scanning) {
          final activeCount = pairs.where((p)=>enabled[p] == true).length;
          final time = DateTime.now().toLocal();
          final stamp = '${time.hour.toString().padLeft(2,'0')}:${time.minute.toString().padLeft(2,'0')}';
          final pairSummary = pairs
              .where((p) => enabled[p] == true)
              .map((p) => '$p: ${pairStatus[p] ?? 'WAITING'}')
              .join('  |  ');
          _showScannerNotification(detail: activeCount == 0
              ? 'No market pairs enabled'
              : '$pairSummary  •  Updated $stamp  •  60-sec cycle');
      }
    }
  }

  String fmt(double n) => n.toStringAsFixed(n.abs() >= 100 ? 2 : 5);
  @override
  Widget build(BuildContext context) {
    final pages = [_home(), _chart(), _history(), _settings()];
    return Scaffold(
      appBar: AppBar(
        title: const Row(children:[
          Icon(Icons.remove_red_eye, color:gold, size:25),
          SizedBox(width:9),
          Text('DARK OWL', style:TextStyle(letterSpacing:2, fontWeight:FontWeight.w900)),
          SizedBox(width:6),
          Text('STRATEGY', style:TextStyle(color:Colors.white70, fontSize:13, letterSpacing:1))
        ]),
        actions:[IconButton(onPressed:_scan, icon:const Icon(Icons.refresh,color:gold))],
      ),
      body: SafeArea(child: pages[tab]),
      bottomNavigationBar: NavigationBar(
        backgroundColor:panel, indicatorColor:gold.withOpacity(.18),
        selectedIndex:tab, onDestinationSelected:(v)=>setState(()=>tab=v),
        destinations:const [
          NavigationDestination(icon:Icon(Icons.radar),label:'Home'),
          NavigationDestination(icon:Icon(Icons.candlestick_chart),label:'Chart'),
          NavigationDestination(icon:Icon(Icons.history),label:'History'),
          NavigationDestination(icon:Icon(Icons.tune),label:'Settings'),
        ]),
    );
  }

  Widget _home() => ListView(padding:const EdgeInsets.all(16), children:[
    _owlHero(),
    const SizedBox(height:16),
    _statusCard(),
    const SizedBox(height:12),
    _levelsCard(),
    const SizedBox(height:16),
    Row(mainAxisAlignment:MainAxisAlignment.spaceBetween, children:[
      const Text('LIVE MARKET',style:TextStyle(color:gold,fontWeight:FontWeight.bold,letterSpacing:1.3)),
      Text(lastScan == null ? 'Not scanned' : 'Updated ${TimeOfDay.fromDateTime(lastScan!).format(context)}',
        style:const TextStyle(color:Colors.white38,fontSize:11))
    ]),
    const SizedBox(height:8),
    ...pairs.where((p)=>enabled[p]==true).map((p)=>_quoteTile(p)),
    const SizedBox(height:18),
    const Text('LATEST SIGNALS',style:TextStyle(color:gold,fontWeight:FontWeight.bold,letterSpacing:1.3)),
    const SizedBox(height:8),
    if(signals.isEmpty) _empty('No confirmed signals yet. The owl waits for its setup.'),
    ...signals.map(_signalCard),
    const SizedBox(height:20),
    const Text('Alerts only • Manual execution • No broker connection',textAlign:TextAlign.center,style:TextStyle(color:Colors.white30,fontSize:11)),
  ]);

  Widget _owlHero() => Container(
    padding:const EdgeInsets.all(20),
    decoration:BoxDecoration(gradient:LinearGradient(colors:[const Color(0xFF242018),panel]),borderRadius:BorderRadius.circular(18),border:Border.all(color:gold.withOpacity(.35))),
    child:Row(children:[
      Container(width:74,height:74,decoration:BoxDecoration(shape:BoxShape.circle,color:bg,border:Border.all(color:gold,width:1.4)),
        child:const Center(child:Text('🦉',style:TextStyle(fontSize:43))),
      ),
      const SizedBox(width:16),
      const Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text('WAIT IN SILENCE.',style:TextStyle(color:gold,fontSize:17,fontWeight:FontWeight.w900,letterSpacing:1.2)),
        SizedBox(height:4),
        Text('STRIKE WITH PRECISION.',style:TextStyle(color:Colors.white,fontSize:12,letterSpacing:1)),
        SizedBox(height:7),
        Text('Liquidity • Structure • Imbalance',style:TextStyle(color:Colors.white54,fontSize:11))
      ]))
    ]),
  );

  Widget _statusCard() => Container(
    padding:const EdgeInsets.all(14),
    decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(14),border:Border.all(color:scanning?gold.withOpacity(.7):Colors.white12)),
    child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      Row(children:[
        Icon(scanning?Icons.radar:Icons.pause_circle_outline,color:scanning?gold:Colors.white54),
        const SizedBox(width:8),
        Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(status,maxLines:3,style:const TextStyle(fontSize:12,fontWeight:FontWeight.w600)),
          const SizedBox(height:3),
          Text('AFRICA/NAIROBI • EAT  ${TimeOfDay(hour:eatNow.hour,minute:eatNow.minute).format(context)}',style:const TextStyle(color:Colors.white38,fontSize:9,letterSpacing:.4))
        ])),
        if(busy) const SizedBox(width:16,height:16,child:CircularProgressIndicator(strokeWidth:2,color:gold))
      ]),
      const SizedBox(height:12),
      SizedBox(width:double.infinity,child:FilledButton(
        style:FilledButton.styleFrom(backgroundColor:scanning?Colors.white12:gold,foregroundColor:scanning?Colors.white:Colors.black),
        onPressed:_toggleScan, child:Text(scanning?'STOP SCANNER':'START SCANNING',style:const TextStyle(fontWeight:FontWeight.w900,letterSpacing:1))
      ))
    ]),
  );

  Widget _levelsCard() {
    final levels = levelsByPair[selected];
    final values = levels?.values ?? <String,double>{};
    Widget levelLine(String name) {
      final v = values[name];
      return Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Text(name,style:const TextStyle(color:Colors.white54,fontSize:10)),
        const SizedBox(height:3),
        Text(v == null ? 'Forming / waiting' : fmt(v),style:const TextStyle(color:gold,fontWeight:FontWeight.bold,fontSize:12))
      ]));
    }
    return Container(
      padding:const EdgeInsets.all(14),
      decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(13),border:Border.all(color:gold.withOpacity(.22))),
      child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
        Row(children:[
          const Expanded(child:Text('KEY LEVELS • EAT',style:TextStyle(color:gold,fontWeight:FontWeight.bold,letterSpacing:1))),
          Text(selected,style:const TextStyle(color:Colors.white54,fontSize:10))
        ]),
        const SizedBox(height:10),
        Row(children:[levelLine('PDH'),levelLine('PDL')]),
        const SizedBox(height:10),
        Row(children:[levelLine('Asian High'),levelLine('Asian Low')]),
        const SizedBox(height:10),
        Row(children:[levelLine('London High'),levelLine('London Low')]),
        const SizedBox(height:10),
        Row(children:[levelLine('New York High'),levelLine('New York Low')]),
        const SizedBox(height:8),
        const Text('PDH/PDL and session ranges update with each 60-second market scan. Session levels are liquidity references, not standalone entry signals.',style:TextStyle(color:Colors.white38,fontSize:10))
      ])
    );
  }

  Widget _quoteTile(String p) {
    final q=quotes[p];
    return Card(color:panel,child:ListTile(
      onTap:()=>setState(()=>selected=p),
      leading:Icon(p=='XAUUSD'?Icons.diamond_outlined:Icons.show_chart,color:gold),
      title:Text(p,style:const TextStyle(fontWeight:FontWeight.bold)),
      subtitle:Text(
        '${q==null ? 'Waiting for quote' : 'Live quote • ${TimeOfDay.fromDateTime(q.time).format(context)}'}\n${pairStatus[p] ?? 'NOT SCANNED'}',
        maxLines:3, overflow:TextOverflow.ellipsis,
        style:TextStyle(
          color:(pairStatus[p] ?? '').startsWith('DATA ERROR') || (pairStatus[p] ?? '').startsWith('QUOTE MISSING')
              ? red : Colors.white54,
          fontSize:10,
        ),
      ),
      trailing:Text(q==null?'—':fmt(q.price),style:const TextStyle(color:gold,fontWeight:FontWeight.bold,fontSize:16)),
    ));
  }

  Widget _signalCard(Signal s) => Card(color:panel,margin:const EdgeInsets.only(bottom:10),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(13),side:BorderSide(color:(s.side=='BUY'?green:red).withOpacity(.4))),child:Padding(padding:const EdgeInsets.all(14),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    Row(children:[
      Text('DARK OWL ${s.side}',style:TextStyle(color:s.side=='BUY'?green:red,fontWeight:FontWeight.w900,letterSpacing:1)),
      const Spacer(),Text(s.pair,style:const TextStyle(color:gold,fontWeight:FontWeight.bold))
    ]),
    const SizedBox(height:10),
    Wrap(spacing:16,runSpacing:8,children:[
      _metric('ENTRY',fmt(s.entry)),_metric('STOP',fmt(s.stop)),
      _metric('TP1 1:2',fmt(s.target1)),_metric('TP2',fmt(s.target2))
    ]),
    const Divider(color:Colors.white12,height:22),
    Text(s.level,style:const TextStyle(color:gold,fontSize:12)),
    const SizedBox(height:5),
    Text(s.setup,style:const TextStyle(color:Colors.white70,fontSize:12)),
    const SizedBox(height:7),
    Text('${s.confidence} • M5 setup • ${TimeOfDay.fromDateTime(s.created).format(context)}',style:const TextStyle(color:Colors.white38,fontSize:10))
  ])));

  Widget _metric(String label,String value)=>SizedBox(width:MediaQuery.of(context).size.width/2-42,child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
    Text(label,style:const TextStyle(color:Colors.white38,fontSize:9,letterSpacing:1)),
    const SizedBox(height:3),Text(value,style:const TextStyle(fontWeight:FontWeight.bold,fontSize:13))
  ]));

  Widget _empty(String text)=>Container(padding:const EdgeInsets.all(20),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(12)),child:Text(text,textAlign:TextAlign.center,style:const TextStyle(color:Colors.white38,fontSize:12)));

  Widget _chart() {
    final q=quotes[selected];
    return ListView(padding:const EdgeInsets.all(16),children:[
      const Text('MARKET VIEW',style:TextStyle(color:gold,fontWeight:FontWeight.bold,letterSpacing:1.2)),
      const SizedBox(height:12),
      DropdownButtonFormField<String>(value:selected,dropdownColor:panel,decoration:const InputDecoration(labelText:'Pair',border:OutlineInputBorder()),items:pairs.map((p)=>DropdownMenuItem(value:p,child:Text(p))).toList(),onChanged:(v){if(v!=null)setState(()=>selected=v);}),
      const SizedBox(height:18),
      Container(padding:const EdgeInsets.all(20),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(14)),child:Column(children:[
        Text(selected,style:const TextStyle(color:gold,letterSpacing:2,fontWeight:FontWeight.bold)),
        const SizedBox(height:8),Text(q==null?'—':fmt(q.price),style:const TextStyle(fontSize:30,fontWeight:FontWeight.w900)),
        const SizedBox(height:8),const Text('M5 candles • Structure scan',style:TextStyle(color:Colors.white38,fontSize:11)),
        const SizedBox(height:12),const Text('Chart plotting and annotated CHoCH / BOS / iFVG overlays are planned for the next build. This screen currently shows the selected live quote.',textAlign:TextAlign.center,style:TextStyle(color:Colors.white54,fontSize:12))
      ])),
      const SizedBox(height:15),
      const Text('LATEST SETUP',style:TextStyle(color:gold,fontWeight:FontWeight.bold)),
      ...signals.where((s)=>s.pair==selected).take(3).map(_signalCard),
      if(signals.every((s)=>s.pair!=selected)) _empty('No setup for $selected yet.')
    ]);
  }

  Widget _history() {
    final wins=history.where((s)=>s.outcome=='WIN').length;
    final losses=history.where((s)=>s.outcome=='LOSS').length;
    final closed=wins+losses;
    final rate=closed==0?0:(wins/closed*100);
    return ListView(padding:const EdgeInsets.all(16),children:[
      const Text('SIGNAL HISTORY',style:TextStyle(color:gold,fontWeight:FontWeight.bold,letterSpacing:1.2)),
      const SizedBox(height:12),
      Row(children:[
        _stat('TOTAL', '${history.length}'),_stat('WINS','$wins'),_stat('LOSSES','$losses'),_stat('WIN RATE','${rate.toStringAsFixed(0)}%')
      ]),
      const SizedBox(height:14),
      if(history.isEmpty) _empty('Your signal history will appear here.'),
      ...history.map((s)=>Card(color:panel,child:ListTile(
        leading:Icon(s.side=='BUY'?Icons.north_east:Icons.south_east,color:s.side=='BUY'?green:red),
        title:Text('${s.pair} ${s.side}',style:const TextStyle(fontWeight:FontWeight.bold)),
        subtitle:Text('${s.created.toLocal()} • ${fmt(s.entry)}',style:const TextStyle(fontSize:10,color:Colors.white38)),
        trailing:Text(s.outcome,style:const TextStyle(color:gold,fontSize:10)),
      )))
    ]);
  }

  Widget _stat(String label,String value)=>Expanded(child:Container(margin:const EdgeInsets.only(right:5),padding:const EdgeInsets.symmetric(vertical:14,horizontal:5),decoration:BoxDecoration(color:panel,borderRadius:BorderRadius.circular(10)),child:Column(children:[
    Text(value,style:const TextStyle(color:gold,fontWeight:FontWeight.w900,fontSize:18)),
    const SizedBox(height:4),Text(label,style:const TextStyle(color:Colors.white38,fontSize:8))
  ])));

  Widget _settings()=>ListView(padding:const EdgeInsets.all(16),children:[
    const Text('SETTINGS',style:TextStyle(color:gold,fontWeight:FontWeight.bold,letterSpacing:1.3)),
    const SizedBox(height:12),
    const Text('MARKET PAIRS',style:TextStyle(color:Colors.white54,fontSize:11,letterSpacing:1)),
    ...pairs.map((p)=>SwitchListTile(
      contentPadding:EdgeInsets.zero,title:Text(p),activeColor:gold,
      value:enabled[p]??true,onChanged:(v){setState(()=>enabled[p]=v);_save();}
    )),
    const Divider(color:Colors.white12),
    const Text('DARK OWL SCHEDULE (AFRICA/NAIROBI • EAT)',style:TextStyle(color:Colors.white54,fontSize:11,letterSpacing:1)),
    const SizedBox(height:8),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('24/7 ACTIVE HUNTING'),subtitle:Text('00:00 – 23:59 EAT • Signal conditions are checked at all hours')),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('Daily signal limit'),subtitle:Text('Unlimited • every distinct confirmed setup can alert')),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('Timezone'),subtitle:Text('Africa/Nairobi (EAT, UTC+3)')),
    const Divider(color:Colors.white12),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('Scan frequency'),subtitle:Text('Every 60 seconds while scanner is active')),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('Duplicate protection'),subtitle:Text('One alert per pair, direction, and closed M5 candle')),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('Execution'),subtitle:Text('Alerts only — no automatic trades')),
    const Divider(color:Colors.white12),
    ListTile(
      contentPadding: EdgeInsets.zero,
      title: const Text('Test notifications'),
      subtitle: const Text('Send a test alert with sound and vibration'),
      trailing: IconButton(
        tooltip: 'Send test notification',
        onPressed: _sendTestNotification,
        icon: const Icon(Icons.notifications_active, color: gold),
      ),
    ),
    const Divider(color:Colors.white12),
    const Text('DATA PROVIDER',style:TextStyle(color:gold,fontWeight:FontWeight.bold)),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('Biquote REST API'),subtitle:Text('https://biquote.io')),
    const Text('If quotes or candles fail to load, the provider endpoint or response schema may have changed. The app will show a data error rather than inventing market prices.',style:TextStyle(color:Colors.white38,fontSize:11))
  ]);
}
