// Tools for one person or repeater: ping, compass, confirming who they are, and signal history.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart' as map;

import 'air.dart';
import 'look.dart';
import 'place.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'settings.dart';

final _radio = MeshRadio.instance;

Widget _words(BuildContext c, String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 12), child: Text(s, style: softText(c, 15.5)));
Widget _middle(BuildContext c, String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 12), child: SizedBox(width: double.infinity, child: Text(s, textAlign: TextAlign.center, style: softText(c, 15.5))));

// --- Ping ---

Future<void> ping(BuildContext context, Contact c) async {
  Ping? p;
  var asked = false;
  await attempt(context, () async {
    final answer = Air.instance.ping(c);
    if (context.mounted) say(context, 'Asking ${c.name}...');
    p = await answer;
    asked = true;
  });
  if (!asked || !context.mounted) return;
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  await showDialog<void>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(p == null ? 'No answer' : '${c.name} answered'),
      content: Text(p == null ? 'It may be off or out of range. Some radios are set not to answer.' : 'It took ${(p!.took.inMilliseconds / 1000).toStringAsFixed(1)} seconds. ${p!.words}'),
      actions: [FilledButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
    ),
  );
}

/// Which regions a repeater passes messages on for.
Future<void> askRegions(BuildContext context, Contact c) async {
  say(context, 'Asking...');
  List<String>? all;
  if (!await attempt(context, () async => all = await Air.instance.regions(c)) || !context.mounted) return;
  if (all == null) return say(context, 'No answer from ${c.name}.');
  await showDialog<void>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text('Regions of ${c.name}'),
      content: Text(all!.isEmpty ? 'It has none.' : 'It passes these on:\n${all!.map((r) => r == '*' ? 'Messages without a region' : r).join('\n')}'),
      actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))],
    ),
  );
}

// --- Is it really them? ---

/// The same on both phones, and only for these two keys: 20 digits.
String confirmCode(List<int> a, List<int> b) {
  final x = hex(a), y = hex(b), both = x.compareTo(y) < 0 ? '$x$y' : '$y$x';
  final h = sha256.convert(utf8.encode('HopCell confirm $both')).bytes;
  return [
    for (var i = 0; i < 4; i++)
      (h.sublist(i * 6, i * 6 + 6).fold(BigInt.zero, (BigInt n, int v) => (n << 8) + BigInt.from(v)) % BigInt.from(100000)).toString().padLeft(5, '0'),
  ].join(' ');
}

bool isConfirmed(Contact c) => (_radio.saved.app['confirmed'] as List? ?? const []).contains(c.id);
void setConfirmed(Contact c, {required bool yes}) {
  _radio.saved.app['confirmed'] = [for (final x in _radio.saved.app['confirmed'] as List? ?? const []) if (x != c.id) x, if (yes) c.id];
  _radio.choose('confirmedOnce', true); // saves it, and tells every screen
}

class ConfirmScreen extends StatelessWidget {
  final Contact contact;
  const ConfirmScreen(this.contact, {super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _radio,
    builder: (context, _) {
      final mine = _radio.myKey, yes = isConfirmed(contact);
      return Scaffold(
        appBar: AppBar(title: Text('Is it really ${contact.name}?')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              _words(context, 'Open this page on both phones, side by side or while you hear each other\'s voice. The numbers must be the same. If they aren\'t, someone else is using this name.'),
              if (mine == null)
                _words(context, 'Connect your radio once first.')
              else ...[
                Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20), child: Center(child: SelectableText(confirmCode(mine, contact.key).replaceFirstMapped(RegExp(r'^(\S+ \S+) '), (m) => '${m[1]}\n'), textAlign: TextAlign.center, style: bigTitle(context).copyWith(letterSpacing: 2)))),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: yes
                      ? OutlinedButton(onPressed: () => setConfirmed(contact, yes: false), child: const Text('Not confirmed any more'))
                      : FilledButton(onPressed: () => setConfirmed(contact, yes: true), child: const Text('The numbers are the same')),
                ),
                if (yes) Padding(padding: const EdgeInsets.only(top: 12), child: _words(context, 'You confirmed ${contact.name}. The app says so in your conversation.')),
              ],
            ],
          ),
        ),
      );
    },
  );
}

// --- Compass ---

const _compass = MethodChannel('hopcell/compass');

String howFar(double metres) => metres < 1000 ? '${metres.round()} m' : '${(metres / 1000).toStringAsFixed(metres < 10000 ? 1 : 0)} km';
String towards(double degrees) => const ['north', 'northeast', 'east', 'southeast', 'south', 'southwest', 'west', 'northwest'][((degrees % 360) / 45).round() % 8];

class CompassScreen extends StatefulWidget {
  final String name;
  final double lat, lon;
  final DateTime? seen; // when they said they were there
  const CompassScreen(this.name, this.lat, this.lon, {super.key, this.seen});
  @override
  State<CompassScreen> createState() => _CompassScreenState();
}

class _CompassScreenState extends State<CompassScreen> {
  Place? _me;
  double? _facing; // degrees from true north. Null: this phone has no compass
  bool _looking = true, _asking = false;
  late final Timer _clock;

  @override
  void initState() {
    super.initState();
    _compass.setMethodCallHandler((c) async {
      if (c.method == 'facing' && mounted) setState(() => _facing = (c.arguments as num).toDouble());
    });
    unawaited(_turnOn());
    unawaited(_look());
    _clock = Timer.periodic(const Duration(seconds: 10), (_) => unawaited(_look()));
  }

  Future<void> _turnOn() async {
    try {
      await _compass.invokeMethod<bool>('start', [widget.lat, widget.lon]);
    } catch (_) {} // no compass: the direction is still given in words
  }

  Future<void> _look() async {
    if (_asking) return;
    _asking = true;
    if (_me == null) {
      final p = await knownPlace();
      if (mounted && p != null && p.fresh) setState(() => _me = p);
    }
    final p = await findPlace();
    _asking = false;
    if (!mounted) return;
    setState(() {
      _looking = false;
      if (p != null) _me = p;
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    _compass.setMethodCallHandler(null);
    unawaited(_compass.invokeMethod<void>('stop').catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context), me = _me;
    final Widget body;
    if (me == null) {
      body = _words(context, _looking ? 'Finding where you are...' : 'Your phone can\'t find where you are. Turn on its location, and go where it sees the sky.');
    } else {
      const d = map.Distance();
      final a = map.LatLng(me.lat, me.lon), b = map.LatLng(widget.lat, widget.lon);
      final metres = d.as(map.LengthUnit.Meter, a, b), way = d.bearing(a, b) % 360, facing = _facing;
      body = Column(
        children: [
          const SizedBox(height: 24),
          Semantics(
            label: 'It is ${towards(way)} of you',
            child: Transform.rotate(angle: (way - (facing ?? 0)) * pi / 180, child: Icon(Icons.navigation, size: 190, color: l.pine)),
          ),
          const SizedBox(height: 24),
          Text(howFar(metres), style: bigTitle(context)),
          Text('${way.round() % 360}°, ${towards(way)}', style: smallTitle(context)),
          const SizedBox(height: 16),
          _middle(context, facing == null ? 'This phone has no compass, so the arrow is right only when the top of the phone points north.' : 'Hold the phone flat. Keep it away from metal and magnets.'),
          _middle(context, [
            'Your place is within ${me.metres.ceil()} m.',
            if (widget.seen != null) '${widget.name} was there ${shortTime(context, widget.seen!)}, and may have moved.',
          ].join(' ')),
        ],
      );
    }
    return Scaffold(appBar: AppBar(title: Text('To ${widget.name}')), body: SafeArea(child: ListView(children: [body])));
  }
}

// --- Signal history ---

class SignalScreen extends StatelessWidget {
  final Contact contact;
  const SignalScreen(this.contact, {super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Air.instance,
    builder: (context, _) {
      final l = Look.of(context), all = Air.instance.history(contact);
      return Scaffold(
        appBar: AppBar(title: const Text('Signal history')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              _words(context, 'How well your radio heard ${contact.name} directly over LoRa in the last 7 days: the best of every half hour. Higher is better.'),
              if (all.isEmpty)
                _words(context, 'Not heard directly yet. This fills in by itself while your radio is connected.')
              else ...[
                Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('${all.last.$2} dB', style: bigTitle(context))),
                _words(context, 'Last heard ${shortTime(context, all.last.$1)}. Best ${all.map((x) => x.$2).reduce(max)}, worst ${all.map((x) => x.$2).reduce(min)} dB'),
                Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: SizedBox(height: 220, child: CustomPaint(painter: _History(all, l.pine, l.line, softText(context))))),
                Padding(
                  padding: const EdgeInsets.fromLTRB(60, 6, 16, 0),
                  child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [Text('7 days ago', style: softText(context, 13)), Text('Now', style: softText(context, 13))]),
                ),
                if (withId(contact.id.substring(0, 2)).length > 1) Padding(padding: const EdgeInsets.only(top: 12), child: _words(context, 'Another repeater has the same short ID, so some of these may be from that one.')),
              ],
            ],
          ),
        ),
      );
    },
  );
}

class _History extends CustomPainter {
  final List<(DateTime, double)> all;
  final Color color, grid;
  final TextStyle words;
  _History(this.all, this.color, this.grid, this.words);
  @override
  void paint(Canvas canvas, Size size) {
    const left = 44.0, low = -20, high = 15;
    double y(num v) => size.height - 8 - (v.clamp(low, high) - low) / (high - low) * (size.height - 16);
    for (final v in [-20, -10, 0, 10]) {
      canvas.drawLine(Offset(left, y(v)), Offset(size.width, y(v)), Paint()..color = grid);
      final t = TextPainter(text: TextSpan(text: '$v', style: words.copyWith(fontSize: 13)), textDirection: TextDirection.ltr)..layout();
      t.paint(canvas, Offset(0, y(v) - t.height / 2));
    }
    final now = DateTime.now();
    for (final (t, snr) in all) {
      final x = size.width - 4 - now.difference(t).inMinutes / (7 * 24 * 60) * (size.width - left - 4);
      canvas.drawCircle(Offset(max(left, x), y(snr)), 3, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_History old) => true;
}
