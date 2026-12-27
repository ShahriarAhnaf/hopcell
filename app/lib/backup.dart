// A copy of the settings in one file: the app's, the contacts and channels, and the radio's.
// Never the radio's own private key: whoever has that key is you.
import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import 'knobs.dart';
import 'link.dart';
import 'look.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'settings.dart';

final _radio = MeshRadio.instance;
final _link = HopCellLink.instance;

/// Choices of the app that are worth keeping. What only counts for a moment stays out.
const _kept = ['notify', 'notifyPeople', 'notifyChannels', 'notifyNew', 'phoneGps', 'placeMetres', 'sosMetres', 'alerts', 'quietSos', 'confirmed', 'pins', 'lines', 'areas', 'hidden', 'canadaMap'];

/// Has its own line, is a password, or is a number that belongs to this one device.
bool _leftOut(Knob k) => k.fixed || k.secret || k.blind || k.id == 'pin' || k.id == 'client repeat' || k.id == 'ble.name';

Future<String?> _ask(String line) async {
  if ((_radio.about?.protocol ?? 0) < 14) throw const NotHere();
  try {
    return await _radio.askHere(line);
  } on RadioRefused catch (_) {
    throw const NotHere();
  }
}

class Backup {
  final DateTime made;
  final Map<String, dynamic> app;
  final List<Contact> contacts;
  final List<(String name, List<int> secret)> channels;
  final Map<String, dynamic>? radio;
  const Backup(this.made, this.app, this.contacts, this.channels, this.radio);

  static Future<Backup> make({void Function(String)? doing}) async {
    final me = _radio.isOn ? _radio.self : null, knobs = <String, String>{};
    if (me != null && _radio.about != null && !_radio.about!.board.contains('HopCell')) {
      for (final s in hereSections(_radio)) {
        for (final k in s.knobs) {
          if (_leftOut(k) || (k.only != null && knobs.containsKey(k.only))) continue;
          doing?.call(k.title);
          try {
            knobs[k.id] = await k.load(_ask);
          } on NotHere catch (_) {
            // This radio doesn't have it.
          } on RadioRefused catch (e) {
            if (e.code == 0) rethrow; // not connected any more
          }
        }
      }
    }
    final hop = me != null && _link.isHopCell;
    if (hop) {
      doing?.call('Pins and ready-made messages');
      await _link.refresh();
    }
    return Backup(
      DateTime.now(),
      {for (final k in _kept) if (_radio.saved.app[k] != null) k: jsonDecode(jsonEncode(_radio.saved.app[k]))},
      _radio.contacts.toList(),
      [for (final c in _radio.channels) (c.name, c.secret)],
      me == null ? null : {'name': me.name, 'khz': me.khz, 'hz': me.bandwidth, 'sf': me.spreading, 'cr': me.coding, 'power': me.power, 'knobs': knobs,
        // What a HopCell radio has besides: lines that it understands itself.
        if (hop && [..._link.devices.where((d) => d.current.isNotEmpty), ..._link.ready.where((m) => m.type != 0)].isNotEmpty) 'lines': [
          for (final d in _link.devices) if (d.current.isNotEmpty) 'device ${d.current}',
          for (final m in _link.ready) if (m.type != 0) 'message ${m.number} ${m.target}: ${m.text}',
        ],
      },
    );
  }

  String get text => const JsonEncoder.withIndent(' ').convert({
    'HopCell backup': 1,
    'made': made.toUtc().toIso8601String(),
    'app': app,
    'contacts': [for (final c in contacts) c.saved],
    'channels': [for (final (name, secret) in channels) {'name': name, 'secret': hex(secret)}],
    'radio': ?radio,
  });

  /// Null: it is something else, or damaged. Nothing in it is trusted before it was looked at.
  static Backup? read(String s) {
    try {
      final j = jsonDecode(s) as Map<String, dynamic>;
      if (j['HopCell backup'] != 1) return null;
      final app = j['app'] as Map<String, dynamic>, radio = j['radio'] as Map<String, dynamic>?;
      if (radio != null && (radio['name'] is! String || radio['knobs'] is! Map || ['khz', 'hz', 'sf', 'cr', 'power'].any((k) => radio[k] is! int))) return null;
      // Only pins and messages: a file from somewhere else can't give the radio any other order.
      if (radio?['lines'] case final List<dynamic> all) radio!['lines'] = [for (final x in all) if (x is String && x.length < 250 && RegExp(r'^(device [a-z0-9-]+( \d{1,7}){1,12}|message \d{1,2} [^:\n]+: [^\n]+)$').hasMatch(x)) x];
      return Backup(
        DateTime.parse(j['made'] as String).toLocal(),
        {for (final k in _kept) if (app[k] != null && _right(k, app[k])) k: app[k]},
        [for (final c in j['contacts'] as List) Contact.load(c as Map<String, dynamic>)].where((c) => c.key.length == 32 && c.route.length == 64).toList(),
        [for (final c in j['channels'] as List) if (c case {'name': final String name, 'secret': final String secret} when isHex(secret, 16)) (name, unhex(secret))],
        radio,
      );
    } catch (_) {
      return null;
    }
  }

  static bool _right(String k, Object? v) => switch (k) {
    'alerts' => v is Map && v.values.every((x) => x is bool || x is int || x is String),
    'quietSos' || 'confirmed' || 'hidden' => v is List || v is Map,
    'pins' || 'lines' || 'areas' => v is List,
    'placeMetres' || 'sosMetres' => v is num,
    _ => v is bool,
  };

  /// What is already there stays. A setting comes from the file.
  void putApp() {
    for (final e in app.entries) {
      final had = _radio.saved.app[e.key];
      _radio.saved.app[e.key] = switch ((had, e.value)) {
        (final Map<dynamic, dynamic> a, final Map<dynamic, dynamic> b) => {...a, ...b}.cast<String, dynamic>(),
        (final List<dynamic> a, final List<dynamic> b) => [...a, for (final x in b) if (!a.any((y) => jsonEncode(y) == jsonEncode(x))) x],
        _ => e.value,
      };
    }
    _radio.saved.changed('app');
  }

  /// How many were new, and how many the radio had no room for.
  Future<(int, int)> putPeople({void Function(String)? doing}) async {
    var added = 0, full = 0;
    for (final (name, secret) in channels) {
      if (_radio.channels.any((c) => hex(c.secret) == hex(secret))) continue;
      doing?.call(name);
      try {
        await _radio.addChannel(name, unhex(hex(secret)));
        added++;
      } on RadioRefused catch (e) {
        if (e.code == 0) rethrow;
        full++;
      }
    }
    for (final c in contacts) {
      if (_radio.contact(c.id) != null || c.id == hex(_radio.self!.key)) continue;
      doing?.call(c.name);
      try {
        await _radio.put(c);
        added++;
      } on RadioRefused catch (e) {
        if (e.code == 0) rethrow;
        full++;
      }
    }
    return (added, full);
  }

  /// The names of those that the radio did not take. The LoRa settings go last: they decide who can hear it.
  Future<List<String>> putRadio({void Function(String)? doing}) async {
    final r = radio!, no = <String>[], values = (r['knobs'] as Map).cast<String, dynamic>();
    if (r['name'] != _radio.self!.name) await _radio.rename(r['name'] as String);
    if (_radio.about != null && !_radio.about!.board.contains('HopCell')) {
      for (final s in hereSections(_radio)) {
        for (final k in s.knobs) {
          final v = values[k.id];
          if (_leftOut(k) || v is! String || k.wrong(v) != null || (k.choices != null && !k.choices!.containsKey(v))) continue;
          doing?.call(k.title);
          try {
            if (await k.load(_ask) != v) await k.save(_ask, v);
          } on NotHere catch (_) {
            // This radio doesn't have it.
          } on NotTaken catch (_) {
            no.add(k.title);
          } on RadioRefused catch (e) {
            if (e.code == 0) rethrow;
            no.add(k.title);
          }
        }
      }
    }
    final lines = r['lines'];
    if (_link.isHopCell && lines is List && lines.isNotEmpty) {
      doing?.call('Pins and ready-made messages');
      await _link.refresh();
      final had = {for (final d in _link.devices) 'device ${d.current}'};
      for (final line in lines.cast<String>()) {
        if (had.contains(line)) continue;
        final said = await _link.ask(line);
        if (!said.join().contains(RegExp('saved', caseSensitive: false))) no.add(line.startsWith('device') ? 'the pins of ${line.split(' ')[1]}' : 'ready-made message ${line.split(' ')[1]}');
      }
      await _link.refresh();
    }
    final me = _radio.self!, power = r['power'] as int;
    try {
      if (power != me.power) await _radio.setPower(power > me.maxPower ? me.maxPower : power);
      if ((r['khz'], r['hz'], r['sf'], r['cr']) != (me.khz, me.bandwidth, me.spreading, me.coding)) await _radio.setLora(r['khz'] as int, r['hz'] as int, r['sf'] as int, r['cr'] as int);
    } on RadioRefused catch (e) {
      if (e.code == 0) rethrow;
      no.add('LoRa');
    }
    return no;
  }
}

class BackupScreen extends StatefulWidget {
  final Backup? found; // already opened
  const BackupScreen({super.key, this.found});
  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  String? _doing;
  late Backup? _found = widget.found;
  bool _app = true, _people = true, _set = false;

  void _now(String? s) {
    if (mounted) setState(() => _doing = s);
  }

  Future<void> _save() async {
    if (!await sure(context, 'Save your settings?', 'The file has the keys of your channels in it. Whoever has the file can read them, so only keep it where you trust it. Your radio\'s own private key and passwords are not in it.', 'Save')) return;
    _now('Reading');
    try {
      final b = await Backup.make(doing: _now), d = b.made;
      await SharePlus.instance.share(ShareParams(files: [XFile.fromData(utf8.encode(b.text), mimeType: 'application/json')], fileNameOverrides: ['HopCell backup ${d.year}-${'${d.month}'.padLeft(2, '0')}-${'${d.day}'.padLeft(2, '0')}.json']));
    } catch (_) {
      if (mounted) say(context, 'The radio didn\'t answer. Try again.');
    }
    _now(null);
  }

  Future<void> _open() async {
    Backup? b;
    try {
      final f = await openFile();
      if (f == null) return;
      b = await f.length() > 5000000 ? null : Backup.read(await f.readAsString());
    } catch (_) {
      // The same as a file that isn't one.
    }
    if (!mounted) return;
    if (b == null) return say(context, 'That is not a HopCell backup.');
    setState(() {
      _found = b;
      _set = false;
    });
  }

  Future<void> _put() async {
    final b = _found!, words = <String>[];
    if (_set && !await sure(context, 'Change your radio\'s settings?', 'Its name, LoRa settings and all others become those in the file.', 'Change them')) return;
    _now('Starting');
    try {
      if (_app) {
        b.putApp();
        words.add('App settings are back.');
      }
      if (_people && _radio.isOn) {
        final (added, full) = await b.putPeople(doing: _now);
        words.add('$added contacts and channels added.');
        if (full > 0) words.add('The radio had no room for $full.');
      }
      if (_set && _radio.isOn && b.radio != null) {
        final no = await b.putRadio(doing: _now);
        words.add(no.isEmpty ? 'The radio has its settings.' : 'The radio did not take: ${no.join(', ')}.');
      }
      if (mounted) say(context, words.join(' '));
    } catch (_) {
      if (mounted) say(context, 'The radio stopped answering. You can do it again: nothing is added twice.');
    }
    _now(null);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _radio,
    builder: (context, _) {
      final b = _found, on = _radio.isOn && _radio.self != null, busy = _doing != null;
      return Scaffold(
        appBar: AppBar(title: const Text('Backup')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('One file with the app\'s settings, your pins, contacts and channels, and the settings of your radio. For a new phone or a new radio.', style: softText(context, 15.5)),
              const SizedBox(height: 16),
              FilledButton(onPressed: busy ? null : () => unawaited(_save()), child: const Text('Save a backup')),
              if (!on) Padding(padding: const EdgeInsets.only(top: 6), child: Text('No radio is connected, so its settings won\'t be in it.', style: softText(context))),
              const SizedBox(height: 12),
              OutlinedButton(onPressed: busy ? null : () => unawaited(_open()), child: const Text('Open a backup')),
              if (busy) Padding(padding: const EdgeInsets.only(top: 16), child: Text('$_doing...', style: softText(context, 15.5))),
              if (b != null) ...[
                const SizedBox(height: 24),
                Text('Backup of ${shortTime(context, b.made)}', style: smallTitle(context)),
                CheckboxListTile(contentPadding: EdgeInsets.zero, title: const Text('App settings, pins, lines and areas'), value: _app, onChanged: busy ? null : (v) => setState(() => _app = v!)),
                CheckboxListTile(contentPadding: EdgeInsets.zero, title: Text('${b.contacts.length} contacts and ${b.channels.length} channels'), subtitle: on ? null : const Text('Connect a radio first'), value: _people && on, onChanged: busy || !on ? null : (v) => setState(() => _people = v!)),
                if (b.radio != null) CheckboxListTile(contentPadding: EdgeInsets.zero, title: Text('Settings of the radio ${b.radio!['name']}'), subtitle: on ? null : const Text('Connect a radio first'), value: _set && on, onChanged: busy || !on ? null : (v) => setState(() => _set = v!)),
                const SizedBox(height: 8),
                FilledButton(onPressed: busy || !(_app || (on && (_people || _set))) ? null : () => unawaited(_put()), child: const Text('Put it back')),
              ],
            ],
          ),
        ),
      );
    },
  );
}
