// Tools that work with HopCell's towers: the link test, the quietest channel, the bulletin board, and a tower's history.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'box_screens.dart';
import 'boxes.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'networks.dart';
import 'radio/radio.dart';
import 'screens.dart';
import 'settings.dart';

final _boxes = Boxes.instance;
final _radio = MeshRadio.instance;
final _link = HopCellLink.instance;

Widget _words(BuildContext c, String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: Text(s, style: softText(c, 15.5)));

/// Who does the test: the connected radio, or one of your own repeaters.
class _Doer {
  final String name;
  final Box? box;
  const _Doer(this.name, this.box);
  bool get tower => box != null || _link.status?.isTower == true;
  Future<List<String>> ask(String line) => box == null ? _link.ask(line) : _boxes.order(box!.key, line);
}

List<_Doer> _doers({bool towersOnly = false}) => [
  if (_radio.isOn && _link.isHopCell && (!towersOnly || _link.status?.isTower == true)) _Doer(_link.status?.isTower == true ? _link.status!.tower : 'This radio', null),
  if (_boxes.works) for (final b in _boxes.all) if (b.owner && b.kept && b.tower) _Doer(b.name, b),
];

/// The same start for each of these pages: which repeater, and what went wrong.
mixin _Doing<T extends StatefulWidget> on State<T> {
  _Doer? _who;
  bool _busy = false;
  String _problem = '';
  bool get towersOnly => false;

  void _begin() => WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_boxes.all.isEmpty ? _boxes.find().catchError((Object _) {}) : Future<void>.value()));

  _Doer? get _doer {
    final all = _doers(towersOnly: towersOnly);
    return all.where((d) => d.box?.id == _who?.box?.id && (_who != null)).firstOrNull ?? all.firstOrNull;
  }

  Future<void> _do(Future<void> Function(_Doer) f) async {
    final d = _doer;
    if (d == null || _busy) return;
    setState(() {
      _busy = true;
      _problem = '';
    });
    try {
      await f(d);
    } on BoxProblem catch (e) {
      _problem = e.words;
    } catch (_) {
      _problem = 'The radio didn\'t answer. Try again.';
    }
    if (mounted) setState(() => _busy = false);
  }

  Widget _choose(BuildContext context, String label, void Function() changed) {
    final all = _doers(towersOnly: towersOnly), now = _doer;
    if (now == null) return _words(context, towersOnly ? 'Connect your HopCell radio. This shows repeaters that are locked to you.' : 'Connect a HopCell radio first.');
    if (all.length < 2) return _words(context, '$label: ${now.name}');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: DropdownButtonFormField<String>(
        key: ValueKey(now.box?.id ?? ''),
        initialValue: now.box?.id ?? '',
        isExpanded: true,
        decoration: InputDecoration(labelText: label),
        items: [for (final d in all) DropdownMenuItem(value: d.box?.id ?? '', child: Text(d.name))],
        onChanged: _busy ? null : (v) => setState(() {
          _who = all.firstWhere((d) => (d.box?.id ?? '') == v);
          _problem = '';
          changed();
        }),
      ),
    );
  }
}

Widget _page(BuildContext c, String title, bool busy, List<Widget> children, {List<Widget>? actions, Widget? button}) => Scaffold(
  appBar: AppBar(title: Text(title), actions: actions),
  floatingActionButton: button,
  body: SafeArea(child: ListView(padding: const EdgeInsets.only(top: 8, bottom: 96), children: [if (busy) const LinearProgressIndicator(), ...children])),
);

// --- How fast a HaLow link is ---

class LinkTestScreen extends StatefulWidget {
  const LinkTestScreen({super.key});
  @override
  State<LinkTestScreen> createState() => _LinkTestScreenState();
}

class _LinkTestScreenState extends State<LinkTestScreen> with _Doing {
  List<String>? _beside;
  List<String>? _result;

  @override
  void initState() {
    super.initState();
    _begin();
  }

  Future<void> _neighbours() => _do((d) async {
    final said = await d.ask('speed');
    _beside = [for (final l in said) if (l.trim().startsWith('beside|')) l.trim().substring(7)];
  });

  Future<void> _test(String to) => _do((d) async {
    setState(() => _result = null);
    final before = (await d.ask('speed')).where((l) => l.trim().startsWith('speed|')).firstOrNull;
    final said = (await d.ask(to.isEmpty ? 'speed test' : 'speed $to')).join(' ').trim();
    if (!said.startsWith('Testing')) {
      _problem = said == 'NO TOWER' ? 'No tower in range.' : said.isEmpty ? 'No answer.' : said;
      return;
    }
    // It takes up to 20 seconds. The same numbers twice in a row are only believed at the end.
    for (var i = 0; i < 9; i++) {
      await Future<void>.delayed(const Duration(seconds: 3));
      if (!mounted) return;
      final now = (await d.ask('speed')).where((l) => l.trim().startsWith('speed|')).firstOrNull;
      if (now == null || (now == before && i < 8)) continue;
      _result = now.trim().split('|').skip(1).toList();
      return;
    }
    _problem = 'The test didn\'t finish. Try again.';
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_boxes, everything()]),
    builder: (context, _) {
      final l = Look.of(context), d = _doer, r = _result, beside = _beside;
      return _page(context, 'HaLow link test', _busy, [
        _words(context, 'Sends a short burst over HaLow in both directions, and shows how fast it was and how much got lost. It uses the channel for a few seconds, so don\'t repeat it all the time.'),
        _choose(context, 'From', () => _beside = _result = null),
        if (d != null && !d.tower) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: FilledButton.icon(onPressed: _busy ? null : () => unawaited(_test('')), icon: const Icon(Icons.speed), label: const Text('Test the link to its tower'))),
        if (d != null && d.tower && beside == null) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: FilledButton(onPressed: _busy ? null : () => unawaited(_neighbours()), child: const Text('Show the towers it is linked to'))),
        if (d != null && d.tower && beside != null)
          beside.isEmpty
              ? _words(context, 'It is not linked to another tower.')
              : Panel(children: [for (final n in beside) PanelRow(leading: Icon(Icons.cell_tower, color: l.ink), title: n, about: 'Linked. Tap to test', onTap: _busy ? null : () => unawaited(_test(n)))]),
        if (_busy) _words(context, 'Up to 25 seconds...'),
        if (_problem.isNotEmpty) _words(context, _problem),
        if (r != null && r.length >= 5) ...[
          const SizedBox(height: 16),
          Panel(children: [
            PanelRow(leading: Icon(Icons.arrow_upward, color: l.ink), title: 'To ${r[0]}: ${r[1]}', about: '${r[2]}% lost'),
            PanelRow(leading: Icon(Icons.arrow_downward, color: l.ink), title: 'Back: ${r[3]}', about: '${r[4]}% lost'),
          ]),
        ] else if (r != null)
          _words(context, r.join(', ')),
      ]);
    },
  );
}

// --- The quietest HaLow channel ---

class QuietScreen extends StatefulWidget {
  const QuietScreen({super.key});
  @override
  State<QuietScreen> createState() => _QuietScreenState();
}

class _QuietScreenState extends State<QuietScreen> with _Doing {
  List<({int channel, int width, double mhz, int others, int? strongest})>? _found;

  @override
  void initState() {
    super.initState();
    _begin();
  }

  Future<void> _look() => _do((d) async {
    setState(() => _found = null);
    final said = (await d.ask('quiet scan')).join(' ').trim();
    if (!said.startsWith('Looking')) {
      _problem = said.isEmpty ? 'No answer.' : said.startsWith('Unknown') ? 'It needs firmware $boxFirmware or newer.' : said;
      return;
    }
    await Future<void>.delayed(const Duration(seconds: 15));
    if (!mounted) return;
    final all = [
      for (final l in await d.ask('quiet'))
        if (l.trim().split('|') case ['quiet', final c, final w, final khz, final n, final s])
          if ([c, w, khz, n].map(int.tryParse).toList() case [final c?, final w?, final khz?, final n?]) (channel: c, width: w, mhz: khz / 1000, others: n, strongest: int.tryParse(s)),
    ];
    // Fewest others first. Of the same number, the weakest, and then the widest.
    all.sort((a, b) => a.others != b.others ? a.others - b.others : (a.strongest ?? -200) != (b.strongest ?? -200) ? (a.strongest ?? -200) - (b.strongest ?? -200) : b.width - a.width);
    _found = all;
  });

  Future<void> _use(_Doer d, int channel) async {
    if (!await sure(context, 'Move ${d.name} to channel $channel?', 'Towers only link to each other on the same channel. If it is linked to others, it loses them until they move too, and you may lose it from here.${keepsOwn(channel)}', 'Move it')) return;
    await _do((d) async => _problem = (await d.ask('channel $channel')).join(' '));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_boxes, everything()]),
    builder: (context, _) {
      final l = Look.of(context), d = _doer, found = _found;
      return _page(context, 'Quietest HaLow channel', _busy, [
        _words(context, 'Looks for other HaLow networks on every channel that is allowed in Canada, ours included. Its HaLow link can drop for a few seconds. Other things that use 902 to 928 MHz, such as smart meters, don\'t show up here.'),
        _choose(context, 'Look with', () => _found = null),
        if (d != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: FilledButton.icon(onPressed: _busy ? null : () => unawaited(_look()), icon: const Icon(Icons.graphic_eq), label: Text(_busy ? 'Looking...' : 'Look now'))),
        if (_problem.isNotEmpty) _words(context, _problem),
        if (found != null && found.isNotEmpty) ...[
          const SizedBox(height: 16),
          Panel(children: [
            for (final (i, c) in found.indexed)
              PanelRow(
                leading: Icon(i == 0 ? Icons.star : Icons.graphic_eq, color: i == 0 ? l.ok : l.ink),
                title: 'Channel ${c.channel}, ${c.width} MHz wide',
                about: '${c.mhz.toStringAsFixed(1)} MHz, ${c.others == 0 ? 'nobody else' : '${c.others} ${c.others == 1 ? 'network' : 'networks'}, strongest ${c.strongest} dBm'}',
                onTap: d == null || !d.tower || _busy ? null : () => unawaited(_use(d, c.channel)),
              ),
          ]),
          _words(context, d?.tower == true ? 'Tap one to use it. Wider is faster, narrower reaches further.' : 'A radio follows its tower. The owner of the tower chooses the channel.'),
        ],
      ]);
    },
  );
}

// --- A tower's last week ---

class PickHistoryScreen extends StatefulWidget {
  const PickHistoryScreen({super.key});
  @override
  State<PickHistoryScreen> createState() => _PickHistoryScreenState();
}

class _PickHistoryScreenState extends State<PickHistoryScreen> with _Doing {
  @override
  bool get towersOnly => true;
  @override
  void initState() {
    super.initState();
    _begin();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_boxes, everything()]),
    builder: (context, _) {
      final l = Look.of(context), all = _doers(towersOnly: true);
      return _page(context, 'Battery, sun and signal', _busy, [
        _words(context, 'Each of your towers writes down its battery, solar panel, signal and people every hour, and keeps a week of it.'),
        if (all.isEmpty) _words(context, 'Connect to one of your towers, or to your own radio. Only towers that are locked to you show up.'),
        if (all.isNotEmpty) Panel(children: [for (final d in all) PanelRow(leading: Icon(Icons.cell_tower, color: l.ink), title: d.name, trailing: Icon(Icons.chevron_right, color: l.soft), onTap: () => goTo(context, HistoryScreen(name: d.name, ask: d.ask)))]),
      ]);
    },
  );
}

// --- The bulletin board ---

class BoardScreen extends StatefulWidget {
  const BoardScreen({super.key});
  @override
  State<BoardScreen> createState() => _BoardScreenState();
}

class _BoardScreenState extends State<BoardScreen> {
  static const _longest = 120; // bytes
  bool _busy = false, _read = false;
  String _problem = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_do(_boxes.readBoard)));
  }

  Future<bool> _do(Future<void> Function() f) async {
    if (_busy || !mounted) return false;
    setState(() {
      _busy = true;
      _problem = '';
    });
    try {
      await f();
      _read = true;
    } on BoxProblem catch (e) {
      _problem = e.words;
    } catch (_) {
      _problem = 'The radio didn\'t answer. Try again.';
    }
    if (mounted) setState(() => _busy = false);
    return _problem.isEmpty;
  }

  Future<void> _write() async {
    final text = (await askText(context, 'Your note. Everyone on the network can read it', max: _longest, button: 'Next'))?.trim();
    if (text == null || text.isEmpty || !mounted) return;
    if (utf8.encode(text).length > _longest) return say(context, 'That is too long for the board.');
    final days = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (s) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [for (final (n, t) in const [(1, 'For a day'), (3, 'For 3 days'), (7, 'For a week'), (30, 'For 30 days')]) ListTile(title: Text(t), onTap: () => Navigator.pop(s, n))])),
    );
    if (days == null || !mounted) return;
    if (await _do(() => _boxes.post(text, days))) await _do(_boxes.readBoard);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_boxes, everything()]),
    builder: (context, _) => _page(
      context,
      'Bulletin board',
      _busy,
      [
        _words(context, 'Notes that stay on your tower for everyone who comes by. The board isn\'t private.'),
        if (_problem.isNotEmpty) _words(context, _problem),
        if (_read && _boxes.notes.isEmpty && _problem.isEmpty && !_busy) _words(context, 'Nothing on it.'),
        if (_boxes.notes.isNotEmpty)
          Panel(children: [
            for (final n in _boxes.notes)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 4, 12),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(n.text, style: rowTitle(context)),
                      Text('${n.mine ? 'You' : n.name}, ${shortTime(context, n.at)}. Until ${shortDay(n.until)}', style: softText(context)),
                    ]),
                  ),
                  if (n.mine)
                    IconButton(
                      tooltip: 'Remove this note',
                      icon: const Icon(Icons.close),
                      onPressed: _busy ? null : () async {
                        if (await _do(() => _boxes.unpost(n))) await _do(_boxes.readBoard);
                      },
                    ),
                ]),
              ),
          ]),
      ],
      actions: [IconButton(tooltip: 'Read again', onPressed: _busy ? null : () => unawaited(_do(_boxes.readBoard)), icon: const Icon(Icons.refresh))],
      button: _boxes.works ? FloatingActionButton.extended(onPressed: _busy ? null : () => unawaited(_write()), icon: const Icon(Icons.push_pin_outlined), label: const Text('Write a note')) : null,
    ),
  );
}

String shortDay(DateTime t) => '${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][t.month - 1]} ${t.day}';
