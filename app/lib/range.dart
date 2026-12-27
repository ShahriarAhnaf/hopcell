// How far the radio reaches: a record of the signal where you went, a test while you walk, a look at other
// LoRa settings, and which repeaters hear each other.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import 'air.dart';
import 'contacts.dart' show kindIcon;
import 'look.dart';
import 'person_tools.dart';
import 'place.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'settings.dart';

final _radio = MeshRadio.instance;

// --- The record ---

/// The best signal in one square of about 100 metres. Null: a test got no answer there.
class Spot {
  final LatLng at;
  final double? snr;
  final DateTime seen;
  const Spot(this.at, this.snr, this.seen);
}

class Coverage extends ChangeNotifier {
  Coverage._();
  static final Coverage instance = Coverage._();

  static const most = 4000;
  StreamSubscription<dynamic>? _sub;
  bool get isOn => _sub != null;

  Map<String, dynamic> get _all => (_radio.saved.app['coverage'] as Map?)?.cast<String, dynamic>() ?? {};

  List<Spot> get spots => [
    for (final e in _all.entries)
      if ((e.key.split(' ').map(int.tryParse).toList(), e.value) case ([final int a, final int b], [final Object? snr, final int t])) Spot(LatLng((a + .5) / 1000, (b + .5) / 700), (snr as num?)?.toDouble(), DateTime.fromMillisecondsSinceEpoch(t * 1000)),
  ];

  Future<bool> start() async {
    if (isOn) return true;
    if (!await PhoneGps.instance.follow('coverage', 15)) return false;
    _sub ??= _radio.frames.listen((f) {
      if (f.length < 4 || f[0] != 0x88 || towerHeard(f.sublist(3)) == null) return;
      add(PhoneGps.instance.last, FrameReader(f).i8() / 4, DateTime.now());
    });
    notifyListeners();
    return true;
  }

  void stop() {
    unawaited(_sub?.cancel());
    _sub = null;
    PhoneGps.instance.leave('coverage');
    notifyListeners();
  }

  void add(Place? p, double? snr, DateTime now) {
    if (p == null || p.metres > 50 || p.minutes > 1) return;
    final all = _all, key = '${(p.lat * 1000).floor()} ${(p.lon * 700).floor()}', t = now.millisecondsSinceEpoch ~/ 1000, had = all[key];
    // The best of a day. After that, what it is now counts.
    if (had case [final num best, final int seen] when t - seen < 86400 && (snr == null || snr <= best)) return;
    all[key] = [snr, t];
    if (all.length > most) all.remove(all.keys.reduce((a, b) => ((all[a] as List)[1] as int) <= ((all[b] as List)[1] as int) ? a : b));
    _radio.saved.app['coverage'] = all;
    _radio.saved.changed('app');
    notifyListeners();
  }

  void clear() {
    _radio.saved.app.remove('coverage');
    _radio.saved.changed('app');
    notifyListeners();
  }
}

class CoverageScreen extends StatelessWidget {
  const CoverageScreen({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Coverage.instance,
    builder: (context, _) {
      final c = Coverage.instance, all = c.spots, heard = all.where((s) => s.snr != null).length;
      return Scaffold(
        appBar: AppBar(title: const Text('Coverage recorder')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('While it is on, your phone writes down how well your radio hears repeaters where you are. It only listens, and nothing leaves your phone. See it on the map: press Layers, then "My coverage".', style: softText(context, 15.5)),
              const SizedBox(height: 20),
              Text(all.isEmpty ? 'Nothing recorded yet' : '$heard ${heard == 1 ? 'place' : 'places'} with signal${all.length > heard ? ', ${all.length - heard} without' : ''}', style: smallTitle(context)),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: c.isOn
                    ? c.stop
                    : !_radio.isOn
                    ? null
                    : () async {
                        if (!await c.start() && context.mounted) say(context, 'Android did not allow it to use your location.');
                      },
                child: Text(c.isOn ? 'Stop' : 'Start recording'),
              ),
              if (all.isNotEmpty) ...[
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: () async {
                    if (await sure(context, 'Delete the record?', 'Every place in it is removed from your phone.', 'Delete')) c.clear();
                  },
                  child: const Text('Delete the record'),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

// --- A test while I walk ---

class RangeTry {
  final DateTime at;
  final double? snr, metres; // null: no answer, or how far isn't known
  const RangeTry(this.at, this.snr, this.metres);
}

class RangeTest extends ChangeNotifier {
  RangeTest._();
  static final RangeTest instance = RangeTest._();

  /// Every test is sent on a channel that everyone shares.
  static const every = Duration(minutes: 1), most = 60;
  Contact? to;
  final List<RangeTry> tries = []; // newest first
  bool _busy = false, _going = false;
  DateTime _last = DateTime(1970);
  Timer? _clock;
  bool get isOn => _going;

  /// The furthest answer.
  double? get best => tries.where((t) => t.snr != null && t.metres != null).map((t) => t.metres!).fold<double?>(null, (a, b) => a == null || b > a ? b : a);

  Future<bool> start(Contact c) async {
    if (!await PhoneGps.instance.follow('range', 15)) return false;
    to = c;
    tries.clear();
    _going = true;
    _last = DateTime(1970);
    _clock?.cancel();
    _clock = Timer.periodic(const Duration(seconds: 5), (_) => unawaited(look(DateTime.now())));
    notifyListeners();
    unawaited(look(DateTime.now()));
    return true;
  }

  void stop() {
    _going = false;
    _clock?.cancel();
    PhoneGps.instance.leave('range');
    notifyListeners();
  }

  Future<void> look(DateTime now) async {
    final c = to;
    if (!_going || _busy || c == null || !_radio.isOn || now.difference(_last) < every || Air.instance.left > Duration.zero) return;
    _busy = true;
    _last = now;
    try {
      final place = PhoneGps.instance.last, answer = await Air.instance.trace([c.id.substring(0, 2)]);
      final here = place != null && place.fresh ? LatLng(place.lat, place.lon) : null;
      // The weaker of the two ways is what counts.
      final snr = answer?.map((s) => s.snr).reduce((a, b) => a < b ? a : b);
      tries.insert(0, RangeTry(now, snr, here == null || !c.hasPlace ? null : const Distance(roundResult: false).as(LengthUnit.Meter, here, LatLng(c.lat!, c.lon!))));
      Coverage.instance.add(place, snr, now);
      if (tries.length >= most) stop();
    } on RadioRefused catch (_) {
      stop(); // this radio can't
      tries.clear();
      to = null;
    } catch (_) {
      // The connection to the radio: tried again the next minute.
    } finally {
      _busy = false;
      notifyListeners();
    }
  }
}

class RangeScreen extends StatelessWidget {
  const RangeScreen({super.key});

  Future<void> _start(BuildContext context) async {
    final all = _radio.contacts.where((c) => c.kind == Kind.repeater).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (all.isEmpty) return say(context, 'Your radio knows no repeaters yet.');
    final c = await showModalBottomSheet<Contact>(
      context: context,
      showDragHandle: true,
      builder: (s) => SafeArea(child: ListView(shrinkWrap: true, children: [
        Text('Test with', textAlign: TextAlign.center, style: smallTitle(s)),
        for (final x in all) ListTile(leading: HexIcon(kindIcon(x.kind), size: 36), title: Text(x.name), subtitle: x.hasPlace ? null : const Text('Its place is not known, so there is no distance'), onTap: () => Navigator.pop(s, x)),
      ])),
    );
    if (c != null && context.mounted && !await RangeTest.instance.start(c) && context.mounted) say(context, 'Android did not allow it to use your location.');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([RangeTest.instance, _radio]),
    builder: (context, _) {
      final t = RangeTest.instance, best = t.best;
      return Scaffold(
        appBar: AppBar(title: const Text('Range test')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Walk or drive away. Once a minute your radio asks one repeater to answer, up to ${RangeTest.most} times.', style: softText(context, 15.5)),
                    const SizedBox(height: 16),
                    if (t.to != null) ...[
                      Text('${t.isOn ? 'Testing' : 'Tested'} with ${t.to!.name}', style: smallTitle(context)),
                      if (best != null) Text('Furthest answer: ${howFar(best)}', style: bigTitle(context)),
                      const SizedBox(height: 12),
                    ],
                    FilledButton(onPressed: t.isOn ? t.stop : _radio.isOn ? () => unawaited(_start(context)) : null, child: Text(t.isOn ? 'Stop' : 'Start')),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
              for (final x in t.tries)
                PanelRow(
                  leading: Icon(x.snr == null ? Icons.close : Icons.check, color: x.snr == null ? Look.of(context).red : Look.of(context).ok),
                  title: x.snr == null ? 'No answer' : '${x.snr} dB',
                  about: [if (x.metres != null) howFar(x.metres!), shortTime(context, x.at)].join(', '),
                ),
            ],
          ),
        ),
      );
    },
  );
}

// --- Other LoRa settings ---

class LoraSet {
  final String name;
  final int khz, hz, spreading, coding;
  const LoraSet(this.name, this.khz, this.hz, this.spreading, this.coding);
  String get words => '${khz / 1000} MHz, ${hz / 1000} kHz, SF$spreading';
}

/// What MeshCore networks in Canada and the United States use. All of it is inside 902 to 928 MHz.
const _usual = [
  LoraSet('USA and Canada', 910525, 62500, 7, 5),
  LoraSet('USA and Canada, longer range', 910525, 62500, 8, 5),
  LoraSet('Older setting, wide', 910525, 250000, 10, 5),
  LoraSet('Older setting, long range', 910525, 250000, 11, 5),
];

class LoraScan extends ChangeNotifier {
  LoraScan._();
  static final LoraScan instance = LoraScan._();
  static Duration each = const Duration(seconds: 60);

  List<LoraSet> sets = const [];
  final Map<LoraSet, int> heard = {};
  LoraSet? now;
  bool _stop = false;

  /// If the app or phone stopped during a scan, the radio gets its own settings back.
  void start() => _radio.addListener(_putBack);
  bool _fixing = false;
  Future<void> _putBack() async {
    final was = _radio.saved.app['loraWas'];
    if (now != null || _fixing || !_radio.isOn || _radio.loading || _radio.self == null) return;
    if (was case {'key': final String key, 'khz': final int khz, 'hz': final int hz, 'sf': final int sf, 'cr': final int cr}) {
      if (key != hex(_radio.self!.key)) return;
      _fixing = true;
      try {
        await _radio.setLora(khz, hz, sf, cr);
        _forget();
      } catch (_) {
        // Tried again when something changes.
      } finally {
        _fixing = false;
      }
    }
  }

  void _forget() {
    _radio.saved.app.remove('loraWas');
    _radio.saved.changed('app');
  }

  Future<void> scan() async {
    final me = _radio.self!;
    final mine = LoraSet('What you have now', me.khz, me.bandwidth, me.spreading, me.coding);
    sets = [mine, for (final s in _usual) if (s.words != mine.words) s];
    heard.clear();
    _stop = false;
    _radio.saved.app['loraWas'] = {'key': hex(me.key), 'khz': mine.khz, 'hz': mine.hz, 'sf': mine.spreading, 'cr': mine.coding};
    _radio.saved.changed('app');
    await _radio.saved.write().timeout(const Duration(seconds: 3), onTimeout: () {});
    final sub = _radio.frames.listen((f) {
      if (f.isNotEmpty && f[0] == 0x88 && now != null) {
        heard[now!] = (heard[now!] ?? 0) + 1;
        notifyListeners();
      }
    });
    try {
      for (final s in sets) {
        if (_stop) break;
        now = s;
        heard[s] = 0;
        notifyListeners();
        if (s != mine) await _radio.setLora(s.khz, s.hz, s.spreading, s.coding);
        for (var i = 0; i < each.inSeconds && !_stop && _radio.isOn; i++) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      }
    } finally {
      unawaited(sub.cancel());
      now = null;
      notifyListeners();
      await _putBack();
    }
  }

  void stop() => _stop = true;
}

class LoraScanScreen extends StatelessWidget {
  const LoraScanScreen({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([LoraScan.instance, _radio]),
    builder: (context, _) {
      final s = LoraScan.instance, l = Look.of(context);
      return Scaffold(
        appBar: AppBar(title: const Text('LoRa settings scan')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Listens for a minute on each setting MeshCore networks use here, to find which one is busy around you. During the scan you miss messages. Your own settings come back at the end.', style: softText(context, 15.5)),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: s.now != null ? s.stop : _radio.isOn && _radio.self != null ? () => unawaited(attempt(context, s.scan)) : null,
                      child: Text(s.now != null ? 'Stop' : 'Start'),
                    ),
                    const SizedBox(height: 16),
                  ],
                ),
              ),
              for (final x in s.sets)
                PanelRow(
                  title: x.name,
                  about: x.words,
                  trailing: Text(s.now == x ? 'Listening, ${s.heard[x] ?? 0}' : s.heard[x] == null ? '' : '${s.heard[x]} heard', style: softText(context).copyWith(fontWeight: FontWeight.w600, color: (s.heard[x] ?? 0) > 0 ? l.ok : null)),
                ),
              if (s.now == null && s.heard.length > 1) Padding(padding: const EdgeInsets.all(16), child: Text('To change your setting: Settings, then the LoRa settings of your radio.', style: softText(context))),
            ],
          ),
        ),
      );
    },
  );
}

// --- Who hears whom ---

/// From the routes in packets that were heard: each repeater in one heard the one before it.
class Links extends ChangeNotifier {
  Links._();
  static final Links instance = Links._();
  static const most = 300, days = 7;

  Map<String, dynamic> get _all => (_radio.saved.app['links'] as Map?)?.cast<String, dynamic>() ?? {};
  StreamSubscription<dynamic>? _sub;

  void start() => _sub ??= _radio.frames.listen((f) {
    if (f.length < 4 || f[0] != 0x88) return;
    final p = AirPacket.read(f, DateTime.now());
    if (p != null && p.flood) add(p.way, p.at);
  });

  void add(List<String> way, DateTime now) {
    if (way.length < 2) return;
    final all = _all, t = now.millisecondsSinceEpoch ~/ 60000;
    var changed = false;
    for (var i = 1; i < way.length; i++) {
      final two = [way[i - 1], way[i]]..sort(), key = two.join(' ');
      if (two[0] == two[1] || (all[key] is int && t - (all[key] as int) < 30)) continue;
      all[key] = t;
      changed = true;
    }
    if (!changed) return;
    all.removeWhere((_, v) => v is! int || t - v > days * 1440);
    while (all.length > most) {
      all.remove(all.keys.reduce((a, b) => (all[a] as int) <= (all[b] as int) ? a : b));
    }
    _radio.saved.app['links'] = all;
    _radio.saved.changed('app');
    notifyListeners();
  }

  /// Those that are certain: an ID that two repeaters share says nothing.
  List<(Contact, Contact)> get known => [
    for (final k in _all.keys)
      if (k.split(' ').map(withId).toList() case [[final a], [final b]]) (a, b),
  ];
}
