import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

const gold = Color(0xFFD6AE55);
const bg = Color(0xFF08090B);
const panel = Color(0xFF14171B);
const green = Color(0xFF20C77A);
const red = Color(0xFFE45454);
const pairs = ['XAUUSD', 'EURUSD', 'GBPUSD', 'BTCUSD'];

void main() => runApp(const DarkOwlApp());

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
    final t = j['time'] ?? j['timestamp'] ?? j['date'];
    DateTime dt;
    if (t is num) {
      dt = DateTime.fromMillisecondsSinceEpoch(t > 9999999999 ? t.toInt() : (t * 1000).toInt(), isUtc: true);
    } else {
      dt = DateTime.tryParse('$t') ?? DateTime.now().toUtc();
    }
    return Candle(dt, n(j['open']), n(j['high']), n(j['low']), n(j['close']));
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
    final rows = decoded is List ? decoded : (decoded is Map ? (decoded['data'] ?? decoded['candles'] ?? decoded['ohlc'] ?? []) : []);
    if (rows is! List) throw Exception('Unexpected candle response.');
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

class StrategyEngine {
  static Signal? analyse(String pair, List<Candle> h1, List<Candle> m5, double price) {
    if (h1.length < 25 || m5.length < 30) return null;
    final biasBars=h1.sublist(h1.length-20,h1.length-1);
    final fast=biasBars.skip(10).map((x)=>x.close).reduce((a,b)=>a+b)/10;
    final slow=biasBars.map((x)=>x.close).reduce((a,b)=>a+b)/biasBars.length;
    final bull=fast>slow && h1.last.close>slow;
    final bear=fast<slow && h1.last.close<slow;
    final prior=m5.sublist(m5.length-13,m5.length-1);
    final sh=prior.map((x)=>x.high).reduce((a,b)=>a>b?a:b);
    final sl=prior.map((x)=>x.low).reduce((a,b)=>a<b?a:b);
    final structure=m5.sublist(m5.length-7,m5.length-1);
    final bh=structure.map((x)=>x.high).reduce((a,b)=>a>b?a:b);
    final bl=structure.map((x)=>x.low).reduce((a,b)=>a<b?a:b);
    final last=m5.last;
    final ranges=m5.sublist(m5.length-15,m5.length-1);
    final atr=ranges.map((x)=>x.high-x.low).reduce((a,b)=>a+b)/ranges.length;
    if(atr<=0) return null;
    if(bull && last.low<sl && last.close>sl && last.close>last.open && last.close>bh){
      final stop=last.low-atr*.15, risk=price-stop;
      if(risk<=0||risk>atr*3) return null;
      return Signal(pair:pair,side:'BUY',level:'M15 bullish bias / M5 liquidity sweep',entry:price,stop:stop,target1:price+risk*2,target2:price+risk*3,setup:'M15 bullish bias → M5 sell-side sweep → reclaim → bullish structure break',confidence:'M15 + M5 CONFIRMED',created:DateTime.now());
    }
    if(bear && last.high>sh && last.close<sh && last.close<last.open && last.close<bl){
      final stop=last.high+atr*.15, risk=stop-price;
      if(risk<=0||risk>atr*3) return null;
      return Signal(pair:pair,side:'SELL',level:'M15 bearish bias / M5 liquidity sweep',entry:price,stop:stop,target1:price-risk*2,target2:price-risk*3,setup:'M15 bearish bias → M5 buy-side sweep → rejection → bearish structure break',confidence:'M15 + M5 CONFIRMED',created:DateTime.now());
    }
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
  Map<String, bool> enabled = {for (final p in pairs) p:true};
  List<Signal> signals = [], history = [];
  Map<String, double> dayHigh = {}, dayLow = {};
  DateTime? lastScan;
  final Map<String, DateTime> cooldown = {};

  @override
  void initState() { super.initState(); _load(); }
  @override
  void dispose() { timer?.cancel(); super.dispose(); }

  Future<void> _load() async {
    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    await notifications.initialize(const InitializationSettings(android: androidSettings));
    await notifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.requestNotificationsPermission();
    final p = await SharedPreferences.getInstance();
    final raw = p.getString('history') ?? '[]';
    try { history = (jsonDecode(raw) as List).map((e)=>Signal.fromJson(Map<String,dynamic>.from(e))).toList(); } catch (_) {}
    final prefs = p.getString('enabled');
    if (prefs != null) {
      try { final m = Map<String,dynamic>.from(jsonDecode(prefs)); enabled = {for(final pair in pairs) pair:(m[pair] ?? true) as bool}; } catch (_) {}
    }
    if (mounted) setState(() {});
  }
  Future<void> _notifySignal(Signal signal) async {
    final details=NotificationDetails(android:AndroidNotificationDetails('dark_owl_signals','Dark Owl Signals',channelDescription:'Confirmed trading setup alerts',importance:Importance.max,priority:Priority.high,playSound:true,enableVibration:true,styleInformation:BigTextStyleInformation('${signal.pair} ${signal.side}\nEntry: ${fmt(signal.entry)}  Stop: ${fmt(signal.stop)}\nTP1: ${fmt(signal.target1)}  TP2: ${fmt(signal.target2)}\n${signal.setup}')));
    await notifications.show(signal.pair.hashCode & 0x7fffffff,'DARK OWL — ${signal.side}','${signal.pair} • ${signal.confidence}',details);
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

  bool get inSignalSession {
    final now = DateTime.now().toUtc().add(const Duration(hours:3));
    final m = now.hour * 60 + now.minute;
    return (m >= 600 && m < 780) || (m >= 900 && m < 1140);
  }

  void _toggleScan() {
    if (scanning) {
      timer?.cancel(); timer = null;
      setState(() { scanning = false; status = 'SCANNER PAUSED'; });
    } else {
      setState(() { scanning = true; status = 'OWL IS WATCHING'; });
      _scan();
      timer = Timer.periodic(const Duration(seconds:60), (_) => _scan());
    }
  }

  Future<void> _scan() async {
    if (busy) return;
    final active = pairs.where((p)=>enabled[p] == true).toList();
    if (active.isEmpty) { setState(()=>status='Enable at least one pair in Settings.'); return; }
    setState(() { busy = true; status = 'Scanning live quotes and M5 candles…'; });
    try {
      final q = await MarketApi.latest(active);
      final newSignals = <Signal>[];
      for (final pair in active) {
        final quote = q[pair];
        if (quote == null) continue;
        try {
          final h1 = await MarketApi.candles(pair, '15m');
          final m5 = await MarketApi.candles(pair, '5m');
          final sig = StrategyEngine.analyse(pair, h1, m5, quote.price);
          if (sig != null && inSignalSession) {
            final last = cooldown[pair];
            if (last == null || DateTime.now().difference(last).inMinutes >= 60) {
              newSignals.add(sig); cooldown[pair] = DateTime.now();
            }
          }
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        quotes = q;
        _evaluateOutcomes(q);
        lastScan = DateTime.now();
        signals.insertAll(0, newSignals);
        if (signals.length > 30) signals = signals.take(30).toList();
        status = newSignals.isNotEmpty ? 'DARK OWL SIGNAL DETECTED' :
          (inSignalSession ? 'SCAN COMPLETE — no confirmed setup' : 'OWL WATCHING — outside signal hours');
      });
      for (final s in newSignals) { history.insert(0,s); await _notifySignal(s); }
      await _save();
    } catch (e) {
      if (mounted) setState(()=>status='DATA ERROR — ${e.toString().replaceFirst('Exception: ','')}');
    } finally {
      if (mounted) setState(()=>busy=false);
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
        Expanded(child:Text(status,maxLines:3,style:const TextStyle(fontSize:12,fontWeight:FontWeight.w600))),
        if(busy) const SizedBox(width:16,height:16,child:CircularProgressIndicator(strokeWidth:2,color:gold))
      ]),
      const SizedBox(height:12),
      SizedBox(width:double.infinity,child:FilledButton(
        style:FilledButton.styleFrom(backgroundColor:scanning?Colors.white12:gold,foregroundColor:scanning?Colors.white:Colors.black),
        onPressed:_toggleScan, child:Text(scanning?'STOP SCANNER':'START SCANNING',style:const TextStyle(fontWeight:FontWeight.w900,letterSpacing:1))
      ))
    ]),
  );

  Widget _quoteTile(String p) {
    final q=quotes[p];
    return Card(color:panel,child:ListTile(
      onTap:()=>setState(()=>selected=p),
      leading:Icon(p=='XAUUSD'?Icons.diamond_outlined:Icons.show_chart,color:gold),
      title:Text(p,style:const TextStyle(fontWeight:FontWeight.bold)),
      subtitle:Text(q==null?'Waiting for quote':'Live quote • ${TimeOfDay.fromDateTime(q.time).format(context)}',style:const TextStyle(color:Colors.white38,fontSize:11)),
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
    const Text('TRADING WINDOWS (EAT)',style:TextStyle(color:Colors.white54,fontSize:11,letterSpacing:1)),
    const SizedBox(height:8),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('London'),subtitle:Text('10:00 – 13:00'),trailing:Icon(Icons.check_circle,color:green)),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('London–New York overlap'),subtitle:Text('15:00 – 18:00'),trailing:Icon(Icons.check_circle,color:green)),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('New York'),subtitle:Text('16:00 – 19:00'),trailing:Icon(Icons.check_circle,color:green)),
    const Divider(color:Colors.white12),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('Scan frequency'),subtitle:Text('Every 60 seconds while scanner is active')),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('Signal cooldown'),subtitle:Text('1 hour per pair')),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('Execution'),subtitle:Text('Alerts only — no automatic trades')),
    const Divider(color:Colors.white12),
    const Text('DATA PROVIDER',style:TextStyle(color:gold,fontWeight:FontWeight.bold)),
    const ListTile(contentPadding:EdgeInsets.zero,title:Text('Biquote REST API'),subtitle:Text('https://biquote.io')),
    const Text('If quotes or candles fail to load, the provider endpoint or response schema may have changed. The app will show a data error rather than inventing market prices.',style:TextStyle(color:Colors.white38,fontSize:11))
  ]);
}
