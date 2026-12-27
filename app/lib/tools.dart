// The Tools tab: ways to look at the network and test it.
import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import 'air.dart';
import 'contacts.dart';
import 'home.dart';
import 'look.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'screens.dart';
import 'range.dart';
import 'settings.dart';
import 'signal_map.dart';
import 'tower_tools.dart';

final _radio = MeshRadio.instance;
final _air = Air.instance;

String _dB(double v) => '${v == v.roundToDouble() ? v.round() : v.toStringAsFixed(1)} dB';

/// The same scale as the bars at the top of every tab.
int barsFor(double snr) => snr >= 8 ? 5 : snr >= 4 ? 4 : snr >= 0 ? 3 : snr >= -4 ? 2 : 1;

class ToolsTab extends StatelessWidget {
  const ToolsTab({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: everything(),
    builder: (context, _) {
      final l = Look.of(context), on = _radio.isOn;
      Widget row(IconData i, String t, String about, Widget to) =>
          PanelRow(leading: Icon(i, color: l.ink), title: t, about: about, trailing: Icon(Icons.chevron_right, color: l.soft), onTap: () => goTo(context, to));
      return SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            const TabTop('Tools'),
            if (!on) Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 16), child: Text('Connect a radio to use these.', style: softText(context, 16))),
            Panel(children: [
              row(Icons.radar, 'Nearby repeaters', 'Asks who can hear you directly', const NearScreen()),
              row(Icons.route, 'Trace a path', 'The signal at each step of a route', const TraceScreen()),
              row(Icons.receipt_long, 'Packet log', 'Everything the radio hears over LoRa', const PacketsScreen()),
              row(Icons.show_chart, 'Background noise', 'How quiet the LoRa channel is here', const NoiseScreen()),
              row(Icons.social_distance, 'Range test', 'Asks a repeater every minute while you walk', const RangeScreen()),
              row(Icons.edit_location_outlined, 'Signal map', 'Records the signal where you go, and shares it', const SignalMapScreen()),
              row(Icons.tune, 'LoRa settings scan', 'Finds which settings are in use around you', const LoraScanScreen()),
              row(Icons.difference_outlined, 'Duplicate IDs', 'Repeaters a route can\'t tell apart', const SameIdsScreen()),
            ]),
            Padding(padding: const EdgeInsets.fromLTRB(16, 22, 16, 8), child: Text('HopCell towers', style: smallTitle(context))),
            Panel(children: [
              row(Icons.push_pin_outlined, 'Bulletin board', 'Notes on the tower for everyone', const BoardScreen()),
              row(Icons.speed, 'HaLow link test', 'Speed and loss between towers', const LinkTestScreen()),
              row(Icons.graphic_eq, 'Quietest HaLow channel', 'Who else is on each channel', const QuietScreen()),
              row(Icons.solar_power_outlined, 'Battery, sun and signal', 'The last week of your towers', const PickHistoryScreen()),
            ]),
          ],
        ),
      );
    },
  );
}

Widget _page(BuildContext c, String title, List<Widget> children, {List<Widget>? actions}) => Scaffold(
  appBar: AppBar(title: Text(title), actions: actions),
  body: SafeArea(child: ListView(padding: const EdgeInsets.only(top: 8, bottom: 24), children: children)),
);

Widget _words(BuildContext c, String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 12), child: Text(s, style: softText(c, 15.5)));

// --- Nearby repeaters ---

class NearScreen extends StatefulWidget {
  const NearScreen({super.key});
  @override
  State<NearScreen> createState() => _NearScreenState();
}

class _NearScreenState extends State<NearScreen> {
  List<NearNode>? _found;
  bool _busy = false;

  Future<void> _ask() async {
    setState(() => _busy = true);
    await attempt(context, () async {
      final all = await _air.whoIsNear(soFar: (x) => mounted ? setState(() => _found = x) : null);
      if (mounted) setState(() => _found = all);
    });
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => _page(context, 'Nearby repeaters', [
    _words(context, 'Your radio asks once, and every repeater, room and sensor that hears it directly answers. Nobody passes the question on.'),
    Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: FilledButton.icon(onPressed: _busy || !_radio.isOn ? null : () => unawaited(_ask()), icon: const Icon(Icons.radar), label: Text(_busy ? 'Listening for answers...' : 'Ask now')),
    ),
    if (_found case final all? when all.isEmpty && !_busy) _words(context, 'Nobody answered. Older repeaters can\'t, and some are set not to.'),
    if (_found case final all? when all.isNotEmpty)
      Panel(children: [
        for (final n in all)
          PanelRow(
            leading: HexIcon(kindIcon(n.kind)),
            title: _radio.withKey(n.key)?.name ?? '${n.kind.words} ${hex(n.key.sublist(0, 4)).toUpperCase()}',
            about: 'You hear it at ${_dB(n.heard)}, it hears you at ${_dB(n.hearsMe)}',
            trailing: Semantics(label: '${barsFor(min(n.heard, n.hearsMe))} of 5 bars', child: Bars(barsFor(min(n.heard, n.hearsMe)))),
          ),
      ]),
  ]);
}

// --- Trace a path ---

class TraceScreen extends StatefulWidget {
  const TraceScreen({super.key});
  @override
  State<TraceScreen> createState() => _TraceScreenState();
}

class _TraceScreenState extends State<TraceScreen> {
  final List<String> _way = [];
  List<TraceStep>? _steps;
  bool _busy = false, _lost = false;

  void _change(void Function() f) => setState(() {
    f();
    _steps = null;
    _lost = false;
  });

  Future<void> _add() async {
    final all = _radio.contacts.where((c) => c.repeats || c.kind == Kind.room).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (s) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final c in all) ListTile(leading: HexIcon(kindIcon(c.kind), size: 36), title: Text(c.name), subtitle: Text('ID ${c.id.substring(0, 2).toUpperCase()}'), onTap: () => Navigator.pop(s, c.id.substring(0, 2))),
            ListTile(leading: const Icon(Icons.keyboard), title: const Text('Type an ID'), onTap: () => Navigator.pop(s, '')),
          ],
        ),
      ),
    );
    if (id == null || !mounted) return;
    if (id.isNotEmpty) return _change(() => _way.add(id));
    final typed = (await askText(context, 'The first 2 letters or numbers of its key', max: 2))?.trim().toLowerCase();
    if (typed == null || typed.isEmpty || !mounted) return;
    isHex(typed, 1) ? _change(() => _way.add(typed)) : say(context, 'An ID has two characters, 0 to 9 or A to F.');
  }

  Future<void> _go() async {
    _change(() => _busy = true);
    await attempt(context, () async {
      final s = await _air.trace(_way);
      if (!mounted) return;
      setState(() {
        _steps = s;
        _lost = s == null;
      });
    });
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context), steps = _steps;
    return _page(context, 'Trace a path', [
      _words(context, 'Choose the repeaters in order, nearest first. A small packet goes out along them and comes back the same way, and each one notes how well it heard it.'),
      if (_way.isNotEmpty)
        Panel(children: [
          for (var i = 0; i < _way.length; i++)
            PanelRow(
              leading: SizedBox(width: 26, child: Text('${i + 1}', textAlign: TextAlign.center, style: smallTitle(context))),
              title: nameOf(_way[i]),
              about: 'ID ${_way[i].toUpperCase()}',
              trailing: IconButton(tooltip: 'Remove', onPressed: _busy ? null : () => _change(() => _way.removeAt(i)), icon: const Icon(Icons.close)),
            ),
        ]),
      Padding(
        padding: const EdgeInsets.all(16),
        child: Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(onPressed: _busy || _way.length >= 20 ? null : () => unawaited(_add()), icon: const Icon(Icons.add), label: const Text('Add a repeater')),
            FilledButton.icon(onPressed: _busy || _way.isEmpty || !_radio.isOn ? null : () => unawaited(_go()), icon: const Icon(Icons.route), label: Text(_busy ? 'Waiting for it...' : 'Test it')),
          ],
        ),
      ),
      if (_lost) _words(context, 'It didn\'t come back. One of the steps doesn\'t work, or a packet got lost. Try again, or try fewer repeaters.'),
      if (steps != null)
        Panel(children: [
          for (var i = 0; i < steps.length; i++)
            PanelRow(
              leading: Icon(i == steps.length - 1 ? Icons.home_outlined : i < _way.length ? Icons.arrow_forward : Icons.arrow_back, color: l.ink),
              title: steps[i].id.isEmpty ? 'Back at your radio' : nameOf(steps[i].id),
              about: 'Heard ${i == 0 ? 'your radio' : nameOf(steps[i - 1].id)} at ${_dB(steps[i].snr)}',
              trailing: Semantics(label: '${barsFor(steps[i].snr)} of 5 bars', child: Bars(barsFor(steps[i].snr))),
            ),
        ]),
    ]);
  }
}

// --- Packet log ---

class PacketsScreen extends StatelessWidget {
  const PacketsScreen({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _air,
    builder: (context, _) {
      final all = _air.packets;
      String two(int n) => n.toString().padLeft(2, '0');
      return Scaffold(
        appBar: AppBar(
          title: const Text('Packet log'),
          actions: [
            IconButton(tooltip: _air.paused ? 'Go on' : 'Pause', onPressed: () => _air.pause(!_air.paused), icon: Icon(_air.paused ? Icons.play_arrow : Icons.pause)),
            IconButton(tooltip: 'Clear', onPressed: all.isEmpty ? null : _air.clear, icon: const Icon(Icons.delete_outline)),
          ],
        ),
        body: SafeArea(
          child: all.isEmpty
              ? Padding(padding: const EdgeInsets.all(20), child: Text(_air.paused ? 'Paused.' : 'Nothing heard yet. Packets appear here as they arrive.', style: softText(context, 16)))
              : ListView.separated(
                  itemCount: all.length,
                  separatorBuilder: (c, _) => Divider(height: 1, thickness: 1, color: Look.of(c).line),
                  itemBuilder: (_, i) {
                    final p = all[i], t = p.at;
                    return PanelRow(
                      title: p.words,
                      about: '${two(t.hour)}:${two(t.minute)}:${two(t.second)}, ${_dB(p.snr)}, ${p.rssi} dBm, ${p.size} bytes',
                      trailing: Text(p.type == 9 ? '' : p.flood ? (p.way.isEmpty ? 'Direct' : '${p.way.length} ${p.way.length == 1 ? 'hop' : 'hops'}') : 'On a route', style: softText(context)),
                      onTap: p.way.isEmpty ? null : () => say(context, [for (final id in p.way) nameOf(id)].join(' > ')),
                    );
                  },
                ),
        ),
      );
    },
  );
}

// --- Background noise ---

class NoiseScreen extends StatefulWidget {
  const NoiseScreen({super.key});
  @override
  State<NoiseScreen> createState() => _NoiseScreenState();
}

class _NoiseScreenState extends State<NoiseScreen> {
  static const _most = 150; // five minutes
  final List<int> _seen = [];
  String _problem = '';
  bool _asking = false;
  late final Timer _clock;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 2), (_) => unawaited(_look()));
    unawaited(_look());
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  Future<void> _look() async {
    if (_asking || !_radio.isOn) return;
    _asking = true;
    try {
      final n = await _air.noise();
      if (!mounted) return;
      setState(() {
        _problem = '';
        if (n >= 0) return; // it hasn't measured yet
        _seen.add(n);
        if (_seen.length > _most) _seen.removeAt(0);
      });
    } on RadioRefused catch (e) {
      if (!mounted) return;
      setState(() => _problem = '$e');
      if (e.code == 1) _clock.cancel();
    } catch (_) {
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return _page(context, 'Background noise', [
      _words(context, 'A lower number is quieter, and quieter means more range. It is measured every 2 seconds while this page is open. Nothing is sent.'),
      if (_problem.isNotEmpty) _words(context, _problem),
      if (_seen.isNotEmpty) ...[
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: Text('${_seen.last} dBm', style: bigTitle(context))),
        _words(context, 'Quietest ${_seen.reduce(min)}, loudest ${_seen.reduce(max)}, average ${(_seen.reduce((a, b) => a + b) / _seen.length).round()} dBm'),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: SizedBox(height: 220, child: CustomPaint(painter: _Line(_seen.toList(), _most, l.pine, l.line, softText(context))))),
      ] else if (_problem.isEmpty)
        _words(context, _radio.isOn ? 'Measuring...' : 'No radio connected.'),
    ]);
  }
}

class _Line extends CustomPainter {
  final List<int> seen;
  final int most;
  final Color color, grid;
  final TextStyle words;
  _Line(this.seen, this.most, this.color, this.grid, this.words);

  @override
  void paint(Canvas canvas, Size size) {
    final low = (seen.reduce(min) / 10).floor() * 10, high = max((seen.reduce(max) / 10).ceil() * 10, low + 10);
    const left = 44.0;
    double y(num v) => size.height - 8 - (v - low) / (high - low) * (size.height - 16);
    for (var v = low; v <= high; v += 10) {
      canvas.drawLine(Offset(left, y(v)), Offset(size.width, y(v)), Paint()..color = grid);
      final t = TextPainter(text: TextSpan(text: '$v', style: words.copyWith(fontSize: 13)), textDirection: TextDirection.ltr)..layout();
      t.paint(canvas, Offset(0, y(v) - t.height / 2));
    }
    double x(int i) => size.width - (seen.length - 1 - i) * (size.width - left) / (most - 1);
    final line = Path()..moveTo(x(0), y(seen.first));
    for (var i = 1; i < seen.length; i++) {
      line.lineTo(x(i), y(seen[i]));
    }
    canvas.drawPath(line, Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 2..strokeJoin = StrokeJoin.round);
    canvas.drawCircle(Offset(x(seen.length - 1), y(seen.last)), 4, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_Line old) => true;
}

// --- Duplicate IDs ---

class SameIdsScreen extends StatelessWidget {
  const SameIdsScreen({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _radio,
    builder: (context, _) {
      final bytes = ((_radio.about?.idSize ?? 0) + 1).clamp(1, 3), found = sameIds(_radio.contacts, bytes);
      return _page(context, 'Duplicate IDs', [
        _words(context, 'A route names each repeater by the first ${bytes * 2} characters of its key. When two in the same area share them, messages can take a wrong turn. The owner of one can give it a new key.'),
        if (found.isEmpty) _words(context, 'No duplicates among the repeaters and rooms in your contacts.'),
        for (final (id, who) in found) ...[
          Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text('ID ${id.toUpperCase()}', style: smallTitle(context))),
          Panel(children: [for (final c in who) PanelRow(leading: contactIcon(c), title: c.name, about: c.lastHeard == null ? c.kind.words : '${c.kind.words}, last heard ${shortTime(context, c.lastHeard!)}', onTap: () => openContact(context, c))]),
        ],
      ]);
    },
  );
}
