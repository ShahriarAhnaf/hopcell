// Screens that show and change every setting of a device: a repeater far away, or the connected radio.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'contacts.dart';
import 'home.dart';
import 'knobs.dart';
import 'link.dart';
import 'look.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'remote.dart';
import 'screens.dart';
import 'settings.dart';

final _radio = HopCellLink.instance.radio;

/// What was read, so that going back and forth doesn't fill the air. Null: the device doesn't have it.
final Map<String, Map<String, String?>> _known = {};

/// Forgets what was read.
void forgetKnobs() => _known.clear();

/// [contact] null: the connected radio.
Future<String?> _ask(Contact? contact, String line, {int tries = 2}) async {
  if (contact != null) return _radio.askCommand(contact, line, tries: tries);
  try {
    if ((_radio.about?.protocol ?? 0) < 14) throw const NotHere();
    return await _radio.askHere(line);
  } on RadioRefused catch (_) {
    throw const NotHere();
  }
}

/// Runs one thing and says how it went.
Future<void> _do(BuildContext context, Contact? contact, Doing d) async {
  var line = d.line;
  if (d.sure != null && !await sure(context, '${d.title}?', d.sure!, d.title) || !context.mounted) return;
  if (line.contains('{}')) {
    final v = await askText(context, d.title, max: 130, button: 'Send');
    if (v == null || v.isEmpty || !context.mounted) return;
    line = line.replaceFirst('{}', v);
  }
  say(context, 'Asking...');
  try {
    if (d.quiet) {
      await _radio.askCommand(contact!, line, tries: 1).timeout(const Duration(seconds: 6), onTimeout: () => null);
      if (context.mounted) say(context, 'Sent. It doesn\'t confirm this one.');
      return;
    }
    final said = await _ask(contact, line, tries: 1);
    if (!context.mounted) return;
    say(context, said == null ? 'No answer. It may still have done it.' : isNo(said) ? 'It said no: ${said.trim()}' : 'Done.');
  } on NotHere catch (_) {
    if (context.mounted) say(context, 'This device can\'t do that.');
  } catch (_) {
    if (context.mounted) say(context, 'The radio didn\'t answer. Try again.');
  }
}

/// A row for each section.
class SectionRows extends StatelessWidget {
  final Contact? contact;
  const SectionRows(this.contact, {super.key});
  @override
  Widget build(BuildContext context) {
    final l = Look.of(context), c = contact;
    Widget row(String t, String about, Widget to) => PanelRow(title: t, about: about, trailing: Icon(Icons.chevron_right, color: l.soft), onTap: () => goTo(context, to));
    return Panel(children: [
      if (c != null && c.kind == Kind.repeater) row('Neighbours', 'Repeaters it hears by itself', NeighboursScreen(c)),
      if (c != null && c.kind != Kind.sensor) row('People with access', 'Who may look, write or change settings', PeopleScreen(c)),
      for (final s in c == null ? hereSections(_radio) : farSections(c.kind)) row(s.title, s.about, SectionScreen(c, s.title)),
      if (c != null) row('Regions', 'Where messages may go', RegionsScreen(c)),
    ]);
  }
}

/// All settings of the connected MeshCore radio.
class RadioSettingsScreen extends StatelessWidget {
  const RadioSettingsScreen({super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _radio,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('All radio settings')),
      body: SafeArea(child: ListView(children: [
        if (!_radio.isOn || _radio.self == null) Padding(padding: const EdgeInsets.all(16), child: Text('Connect your radio first.', style: softText(context, 16))) else const SectionRows(null),
      ])),
    ),
  );
}

class SectionScreen extends StatefulWidget {
  final Contact? contact;
  final String title;
  const SectionScreen(this.contact, this.title, {super.key});
  @override
  State<SectionScreen> createState() => _SectionScreenState();
}

class _SectionScreenState extends State<SectionScreen> {
  late final Section _s = (widget.contact == null ? hereSections(_radio) : farSections(widget.contact!.kind)).firstWhere((s) => s.title == widget.title);
  late final String _device = '${widget.contact?.id ?? hex(_radio.self!.key)}|${widget.title}';
  Map<String, String?> get _values => _known[_device] ??= {};
  Map<String, String> _sensors = {};
  String? _now; // what is being read or saved
  bool _stopped = false; // no answer
  bool _gone = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  Future<String?> _say(String line) => _ask(widget.contact, line);

  void _set(void Function() f) {
    if (!_gone) setState(f);
  }

  Future<void> _read() async {
    _set(() => _stopped = false);
    try {
      if (_s.lora && !_values.containsKey('radio')) {
        _set(() => _now = 'radio');
        final v = await _say('get radio');
        if (v == null) throw const NoAnswer();
        _values['radio'] = v.startsWith('> ') && v.split(',').length == 4 ? v.substring(2).trim() : null;
      }
      for (final k in _s.knobs) {
        if (_gone) return;
        if (_values.containsKey(k.id) || k.blind) continue;
        if (k.only != null && _values[k.only] != null) continue; // it has the newer one
        _set(() => _now = k.id);
        try {
          _values[k.id] = await k.load(_say);
        } on NotHere catch (_) {
          _values[k.id] = null;
        } on RadioRefused catch (e) {
          if (e.code == 0) rethrow; // not connected
          _values[k.id] = null;
        }
      }
      if (_s.sensors && !_gone) await _readSensors();
    } catch (_) {
      _stopped = true;
    }
    _set(() => _now = null);
  }

  Future<void> _readSensors() async {
    _set(() => _now = 'sensors');
    final all = <String, String>{};
    if (widget.contact == null) {
      try {
        for (final x in FrameReader(await _radio.ask([40], {21})).rest().split(',')) {
          final at = x.indexOf(':');
          if (at > 0) all[x.substring(0, at)] = x.substring(at + 1);
        }
      } on RadioRefused catch (_) {}
      if (_values['gps'] != null) all.remove('gps'); // shown above already
    } else {
      int? from = 0;
      while (from != null && !_gone) {
        final said = await _say(from == 0 ? 'sensor list' : 'sensor list $from');
        if (said == null) throw const NoAnswer();
        final (some, next) = readSensors(said);
        all.addAll(some);
        from = next != null && next > from ? next : null;
      }
    }
    _sensors = all;
  }

  Future<void> _save(Knob k, String v) async {
    if (k.warning != null && !(k.isToggle && (v == 'on') == (k.id == 'repeat'))) {
      if (!await sure(context, '${k.title}: ${k.secret ? 'change it?' : '${k.inWords(v)}?'}', k.warning!, 'Change it') || !mounted) return;
    }
    setState(() => _now = k.id);
    try {
      await k.save(_say, v);
      if (!k.blind) _values[k.id] = v;
      if (mounted) say(context, 'Saved.');
    } on NotHere catch (_) {
      _values[k.id] = null;
      if (mounted) say(context, 'This device doesn\'t have that setting.');
    } on NotTaken catch (e) {
      if (mounted) say(context, 'It didn\'t take that: ${e.why}');
    } on NoAnswer catch (_) {
      _values.remove(k.id);
      if (mounted) say(context, 'No answer, so it is not certain that it changed. Read it again.');
    } on RadioRefused catch (e) {
      if (mounted) say(context, '$e');
    } catch (_) {
      if (mounted) say(context, 'The radio didn\'t answer. Try again.');
    }
    _set(() => _now = null);
  }

  Future<void> _edit(Knob k) async {
    final was = _values[k.id] ?? '';
    if (k.choices != null) {
      final v = await showModalBottomSheet<String>(
        context: context,
        showDragHandle: true,
        builder: (c) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(k.title, style: smallTitle(c)),
            for (final e in k.choices!.entries) ListTile(title: Text(e.value), trailing: e.key == was ? const Icon(Icons.check) : null, onTap: () => Navigator.pop(c, e.key)),
          ]),
        ),
      );
      if (v != null && v != was && mounted) await _save(k, v);
      return;
    }
    final v = await askText(context, k.unit.isEmpty ? k.title : '${k.title} (${k.unit})', start: k.secret ? '' : was, hint: k.isNumber ? '${k.least} to ${k.most}' : k.empty ? 'Empty for none' : null, hidden: k.secret);
    if (v == null || !mounted) return;
    final typed = k.isNumber ? v.replaceAll(',', '.') : v;
    final wrong = k.wrong(typed);
    if (wrong != null) return say(context, wrong);
    await _save(k, typed);
  }

  Future<void> _editSensor(String name, String was) async {
    final v = await askText(context, name, start: was);
    if (v == null || v.isEmpty || v == was || !mounted) return;
    try {
      if (widget.contact == null) {
        await _radio.order([41, ...shortText('$name:$v', 140)]);
      } else {
        final said = await _say('sensor set $name $v');
        if (said == null) throw const NoAnswer();
        if (!said.trim().toLowerCase().startsWith('ok')) throw NotTaken(said.trim());
      }
      _set(() => _sensors[name] = v);
      if (mounted) say(context, 'Saved.');
    } catch (e) {
      if (mounted) say(context, e is NotTaken ? 'It didn\'t take that: ${e.why}' : 'That was not saved.');
    }
  }

  Widget _row(Knob k) {
    final l = Look.of(context), v = _values[k.id], busy = _now == k.id, free = _now == null && _radio.isOn;
    final about = [
      if (k.blind) 'Type a new one to change it' else if (k.secret) v!.isEmpty ? 'Not set' : 'Set' else if (!k.isToggle) k.inWords(v!),
      if (k.about.isNotEmpty) k.about,
    ].join('. ');
    if (k.isToggle) {
      return SwitchListTile(title: Text(k.title, style: rowTitle(context)), subtitle: about.isEmpty ? null : Text(about, style: softText(context)), value: v == 'on', onChanged: free ? (on) => unawaited(_save(k, on ? 'on' : 'off')) : null);
    }
    if (k.fixed) {
      return ListTile(title: Text(k.title, style: rowTitle(context)), subtitle: SelectableText(about, style: softText(context)));
    }
    return ListTile(
      title: Text(k.title, style: rowTitle(context)),
      subtitle: Text(about, style: softText(context)),
      trailing: busy ? const SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2.5)) : Icon(Icons.edit_outlined, color: l.soft),
      onTap: free ? () => unawaited(_edit(k)) : null,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _radio,
    builder: (context, _) {
      final c = widget.contact;
      final rows = [for (final k in _s.knobs) if ((k.blind && _values[k.id] == null && !_values.containsKey(k.id)) || _values[k.id] != null) k];
      final all = _s.knobs.where((k) => k.only == null).length, done = _s.knobs.where((k) => k.only == null && (k.blind || _values.containsKey(k.id))).length;
      final radio = _values['radio']?.split(',');
      return Scaffold(
        appBar: AppBar(title: Text(widget.title), actions: [
          IconButton(tooltip: 'Read again', icon: const Icon(Icons.refresh), onPressed: _now != null || !_radio.isOn ? null : () {
            setState(_values.clear);
            unawaited(_read());
          }),
        ]),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              if (_now != null && !_stopped && done < all)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(c == null ? 'Reading your radio...' : 'Asking ${c.name}, $done of $all', style: softText(context)),
                    const SizedBox(height: 6),
                    LinearProgressIndicator(value: all == 0 ? null : done / all),
                  ]),
                ),
              if (_stopped) SignInFirst(c, onDone: () => unawaited(_read())),
              if (radio != null)
                ListTile(
                  title: Text('Frequency and speed', style: rowTitle(context)),
                  subtitle: Text('${radio[0]} MHz, ${radio[1]} kHz, SF${radio[2]}, 4/${radio[3]}', style: softText(context)),
                  trailing: Icon(Icons.edit_outlined, color: Look.of(context).soft),
                  onTap: _now != null ? null : () async {
                    final v = await Navigator.of(context).push(MaterialPageRoute<String>(builder: (_) => FarLoraScreen(c!, radio)));
                    if (v != null) _set(() => _values['radio'] = v);
                  },
                ),
              Panel(children: [
                for (final k in rows) _row(k),
                for (final e in _sensors.entries) ListTile(title: Text(e.key, style: rowTitle(context)), subtitle: Text(e.value, style: softText(context)), trailing: Icon(Icons.edit_outlined, color: Look.of(context).soft), onTap: () => unawaited(_editSensor(e.key, e.value))),
              ]),
              if (_now == null && !_stopped && rows.isEmpty && _sensors.isEmpty && radio == null) Padding(padding: const EdgeInsets.all(16), child: Text('This device has none of these.', style: softText(context, 16))),
              if (_s.doings.isNotEmpty && c != null && !(_s.title == 'GPS' && rows.isEmpty)) ...[
                const SizedBox(height: 14),
                Panel(children: [for (final d in _s.doings) ListTile(title: Text(d.title, style: rowTitle(context)), subtitle: d.about.isEmpty ? null : Text(d.about, style: softText(context)), onTap: _now != null || !_radio.isOn ? null : () => unawaited(_do(context, c, d)))]),
              ],
            ],
          ),
        ),
      );
    },
  );
}

/// No answer: almost always because you are not signed in as admin, or it is too far.
class SignInFirst extends StatelessWidget {
  final Contact? contact;
  final VoidCallback onDone;
  const SignInFirst(this.contact, {super.key, required this.onDone});
  @override
  Widget build(BuildContext context) {
    final c = contact, admin = c != null && _radio.signedIn[c.id] == true;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(c == null ? 'The radio didn\'t answer.' : admin ? 'No answer from ${c.name}. It may be out of range now.' : 'No answer. ${c.name} only shows this to admins. Sign in with its admin password.', style: softText(context, 16)),
          const SizedBox(height: 12),
          if (c != null && !admin)
            FilledButton(onPressed: !_radio.isOn ? null : () async {
              if (await signIn(context, c)) onDone();
            }, child: const Text('Sign in')),
          TextButton(onPressed: !_radio.isOn ? null : onDone, child: const Text('Try again')),
        ],
      ),
    );
  }
}

/// The four values that have to be the same on both sides.
class FarLoraScreen extends StatefulWidget {
  final Contact contact;
  final List<String> was;
  const FarLoraScreen(this.contact, this.was, {super.key});
  @override
  State<FarLoraScreen> createState() => _FarLoraScreenState();
}

class _FarLoraScreenState extends State<FarLoraScreen> {
  late final _mhz = TextEditingController(text: widget.was[0]);
  late String _width = widget.was[1], _spreading = widget.was[2], _coding = widget.was[3];
  bool _busy = false;

  @override
  void dispose() {
    _mhz.dispose();
    super.dispose();
  }

  Future<void> _go({required bool trial}) async {
    final mhz = double.tryParse(_mhz.text.trim().replaceAll(',', '.'));
    if (mhz == null || mhz < 150 || mhz > 2500) return say(context, 'That is not a frequency in MHz.');
    final v = '$mhz,$_width,$_spreading,$_coding';
    if (!trial && !await sure(context, 'Change it for good?', 'If your radio doesn\'t use the same values, you can\'t reach ${widget.contact.name} after it restarts. Try them for 10 minutes first.', 'Change it') || !mounted) return;
    setState(() => _busy = true);
    String? said;
    try {
      said = await _radio.askCommand(widget.contact, trial ? 'tempradio $v,10' : 'set radio $v');
    } catch (_) {}
    if (!mounted) return;
    setState(() => _busy = false);
    say(context, said == null ? 'No answer.' : isNo(said) ? 'It didn\'t take that: ${said.trim()}' : trial ? 'It uses them for 10 minutes, then goes back by itself.' : 'Saved. It changes when it restarts: go to Device, then Restart.');
    if (said != null && !isNo(said) && !trial) Navigator.pop(context, v);
  }

  Widget _choice(String label, String now, List<String> all, String Function(String) words, void Function(String) set) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: DropdownButtonFormField<String>(
      initialValue: now,
      isExpanded: true,
      decoration: InputDecoration(labelText: label),
      items: [for (final v in all.any((x) => double.parse(x) == double.tryParse(now)) ? [for (final x in all) double.parse(x) == double.tryParse(now) ? now : x] : [now, ...all]) DropdownMenuItem(value: v, child: Text(words(v)))],
      onChanged: (v) => set(v ?? now),
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Frequency and speed')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('These have to be the same on every radio of the network. Use only what is allowed where the device is.', style: softText(context, 15.5)),
          const SizedBox(height: 16),
          TextField(controller: _mhz, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Frequency', suffixText: 'MHz')),
          _choice('Bandwidth', _width, const ['7.8', '10.4', '15.6', '20.8', '31.25', '41.7', '62.5', '125', '250', '500'], (v) => '$v kHz', (v) => _width = v),
          _choice('Spreading factor', _spreading, const ['5', '6', '7', '8', '9', '10', '11', '12'], (v) => v, (v) => _spreading = v),
          _choice('Coding rate', _coding, const ['5', '6', '7', '8'], (v) => '4/$v', (v) => _coding = v),
          const SizedBox(height: 20),
          FilledButton(onPressed: _busy ? null : () => unawaited(_go(trial: true)), child: Text(_busy ? 'Asking...' : 'Try for 10 minutes')),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: _busy ? null : () => unawaited(_go(trial: false)), child: const Text('Change it for good')),
        ],
      ),
    ),
  );
}

/// A list that is asked for once, and again when something in it changed.
abstract class _ListState<W extends StatefulWidget, T> extends State<W> {
  List<T>? all;
  bool busy = true;
  Contact get contact;
  Future<List<T>?> fetch();

  @override
  void initState() {
    super.initState();
    unawaited(read());
  }

  Future<void> read() async {
    if (mounted) setState(() => busy = true);
    List<T>? got;
    try {
      got = await fetch();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      busy = false;
      all = got;
    });
  }

  /// Sends commands one after the other, then reads the list again.
  Future<void> change(List<String> lines) async {
    setState(() => busy = true);
    try {
      for (final line in lines) {
        final said = await _radio.askCommand(contact, line);
        if (!mounted) return;
        if (said == null || isNo(said)) {
          say(context, said == null ? 'No answer.' : 'It said no: ${said.trim()}');
          break;
        }
      }
    } catch (_) {
      if (mounted) say(context, 'The radio didn\'t answer. Try again.');
    }
    await read();
  }

  Widget page(String title, String nothing, List<Widget> Function(List<T> all) rows, {List<Widget> more = const []}) => Scaffold(
    appBar: AppBar(title: Text(title), actions: [IconButton(tooltip: 'Read again', icon: const Icon(Icons.refresh), onPressed: busy ? null : () => unawaited(read()))]),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          if (busy) const Padding(padding: EdgeInsets.fromLTRB(16, 4, 16, 12), child: LinearProgressIndicator()),
          if (!busy && all == null) SignInFirst(contact, onDone: () => unawaited(read())),
          if (all?.isEmpty ?? false) Padding(padding: const EdgeInsets.all(16), child: Text(nothing, style: softText(context, 16))),
          if (all != null) Panel(children: rows(all!)),
          if (all != null) ...more,
        ],
      ),
    ),
  );
}

String _nameOf(List<int> key) => _radio.withKey(key)?.name ?? 'Key ${hex(key.take(4).toList())}';

class NeighboursScreen extends StatefulWidget {
  final Contact contact;
  const NeighboursScreen(this.contact, {super.key});
  @override
  State<NeighboursScreen> createState() => _NeighboursScreenState();
}

class _NeighboursScreenState extends _ListState<NeighboursScreen, Neighbour> {
  @override
  Contact get contact => widget.contact;
  @override
  Future<List<Neighbour>?> fetch() => _radio.askNeighbours(contact);

  @override
  Widget build(BuildContext context) => page('Neighbours', 'It hears no other repeater.', (all) => [
    for (final n in all)
      ListTile(
        title: Text(_nameOf(n.key), style: rowTitle(context)),
        subtitle: Text('${n.snr} dB, heard ${n.ago < 120 ? '${n.ago} seconds' : long(n.ago)} ago', style: softText(context)),
        trailing: IconButton(tooltip: 'Remove from the list', icon: const Icon(Icons.close), onPressed: busy ? null : () => unawaited(change(['neighbor.remove ${hex(n.key)}']))),
      ),
  ], more: [
    Padding(padding: const EdgeInsets.all(16), child: OutlinedButton(onPressed: busy ? null : () => unawaited(_do(context, contact, const Doing('Look for more', 'discover.neighbors'))), child: const Text('Look for more'))),
  ]);
}

class PeopleScreen extends StatefulWidget {
  final Contact contact;
  const PeopleScreen(this.contact, {super.key});
  @override
  State<PeopleScreen> createState() => _PeopleScreenState();
}

class _PeopleScreenState extends _ListState<PeopleScreen, (Uint8List, int)> {
  static const _levels = {0: 'No access', 1: 'May look', 2: 'May look and write', 3: 'Admin'};
  @override
  Contact get contact => widget.contact;
  @override
  Future<List<(Uint8List, int)>?> fetch() => _radio.askAccess(contact);

  Future<void> _pick(String name, String key, int? was) async {
    final v = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(name, style: smallTitle(c)),
          for (final e in _levels.entries) ListTile(title: Text(e.value), trailing: e.key == was ? const Icon(Icons.check) : null, onTap: () => Navigator.pop(c, e.key)),
        ]),
      ),
    );
    if (v != null && v != was && mounted) await change(['setperm $key $v']);
  }

  Future<void> _add() async {
    final people = _radio.contacts.where((c) => c.kind == Kind.person).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final c = await showModalBottomSheet<Contact>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (s) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(s).height * .6,
          child: ListView(children: [for (final p in people) ListTile(leading: contactIcon(p, size: 40), title: Text(p.name), onTap: () => Navigator.pop(s, p))]),
        ),
      ),
    );
    if (c != null && mounted) await _pick(c.name, c.id, null);
  }

  @override
  Widget build(BuildContext context) => page('People with access', 'Nobody has more than a guest\'s access.', (all) => [
    for (final (key, level) in all)
      ListTile(
        title: Text(listStarts(_radio.myKey, key) ? 'You' : _nameOf(key), style: rowTitle(context)),
        subtitle: Text(_levels[level]!, style: softText(context)),
        trailing: Icon(Icons.edit_outlined, color: Look.of(context).soft),
        onTap: busy ? null : () => unawaited(_pick(_nameOf(key), hex(key), level)),
      ),
  ], more: [
    Padding(padding: const EdgeInsets.all(16), child: OutlinedButton.icon(onPressed: busy ? null : () => unawaited(_add()), icon: const Icon(Icons.person_add_alt), label: const Text('Give someone access'))),
  ]);
}

bool listStarts(List<int>? whole, List<int> start) => whole != null && hex(whole).startsWith(hex(start));

class RegionsScreen extends StatefulWidget {
  final Contact contact;
  const RegionsScreen(this.contact, {super.key});
  @override
  State<RegionsScreen> createState() => _RegionsScreenState();
}

class _RegionsScreenState extends _ListState<RegionsScreen, Region> {
  String? _usual; // its own messages go here
  bool _cut = false;
  @override
  Contact get contact => widget.contact;
  @override
  Future<List<Region>?> fetch() async {
    final said = await _radio.askCommand(contact, 'region');
    if (said == null) return null;
    if (isNo(said)) return [];
    _cut = said.length > 150;
    final d = await _radio.askCommand(contact, 'region default');
    _usual = d == null ? null : RegExp(r'scope is (\S+)').firstMatch(d)?[1]?.replaceFirst('#', '');
    return Region.read(said);
  }

  void _menu(Region r) => unawaited(showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) {
      Widget item(IconData i, String t, List<String> lines) => ListTile(leading: Icon(i), title: Text(t), onTap: () {
        Navigator.pop(sheet);
        unawaited(change([...lines, 'region save']));
      });
      return SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(r.name == '*' ? 'Everywhere' : r.name, style: smallTitle(sheet)),
          if (!r.home) item(Icons.home_outlined, 'Make this its home', ['region home ${r.name}']),
          if (r.name != '*' && r.name != _usual) item(Icons.campaign_outlined, 'Send its own messages here', ['region default ${r.name}']),
          if (r.name == _usual) item(Icons.campaign_outlined, 'Send its own messages without a region', ['region default <null>']),
          ListTile(leading: const Icon(Icons.add), title: const Text('Add a region inside it'), onTap: () {
            Navigator.pop(sheet);
            unawaited(_add(r.name));
          }),
          if (r.name != '*') item(Icons.delete_outline, 'Remove', ['region remove ${r.name}']),
        ]),
      );
    },
  ));

  Future<void> _add(String parent) async {
    final v = await askText(context, 'Region name', hint: 'Letters, numbers and dashes', max: 29, button: 'Add');
    if (v == null || !mounted) return;
    final name = v.replaceFirst('#', '').toLowerCase();
    if (!RegExp(r'^[a-z0-9-]+$').hasMatch(name)) return say(context, 'Use letters, numbers and dashes.');
    await change([parent == '*' ? 'region put $name' : 'region put $name $parent', 'region save']);
  }

  @override
  Widget build(BuildContext context) => page('Regions', 'This device has no regions.', (all) => [
    for (final r in all)
      ListTile(
        contentPadding: EdgeInsets.only(left: 16.0 + r.depth * 18, right: 8),
        title: Text(r.name == '*' ? 'Everywhere' : r.name, style: rowTitle(context)),
        subtitle: Text([r.name == '*' ? 'Messages without a region' : r.allowed ? 'Passed on' : 'Not passed on', if (r.home) 'home', if (r.name == _usual) 'its own messages go here'].join(', '), style: softText(context)),
        trailing: Switch(value: r.allowed, onChanged: busy ? null : (v) => unawaited(change(['region ${v ? 'allowf' : 'denyf'} ${r.name}', 'region save']))),
        onTap: busy ? null : () => _menu(r),
      ),
  ], more: [
    if (_cut) Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 0), child: Text('The answer was full, so some regions may be missing here.', style: softText(context))),
    if (all?.isNotEmpty ?? false) Padding(padding: const EdgeInsets.all(16), child: OutlinedButton.icon(onPressed: busy ? null : () => unawaited(_add('*')), icon: const Icon(Icons.add), label: const Text('Add a region'))),
  ]);
}
