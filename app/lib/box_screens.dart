// The screens for your own repeaters: relays, sensors, who may use them, and everything else they can do.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'boxes.dart';
import 'device.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'recovery.dart';
import 'screens.dart';
import 'settings.dart';
import 'tower_backup.dart';

final _boxes = Boxes.instance;
final _radio = MeshRadio.instance;
final _link = HopCellLink.instance;

Widget _words(BuildContext c, String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: Text(s, style: softText(c, 15.5)));
Widget _head(BuildContext c, String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 22, 16, 8), child: Text(s, style: smallTitle(c)));

/// Does it, and says what went wrong if it did.
Future<T?> _try<T>(BuildContext c, Future<T> Function() f) async {
  try {
    return await f();
  } on BoxProblem catch (e) {
    if (c.mounted) say(c, e.words);
  } on RadioRefused catch (e) {
    if (c.mounted) say(c, '$e');
  } catch (_) {
    if (c.mounted) say(c, 'The radio didn\'t answer. Try again.');
  }
  return null;
}

/// Runs a line on the box, says what it said, and reads its state again.
Future<void> tellBox(BuildContext c, Box b, String line) async {
  final said = await _try(c, () async {
    try {
      return await _boxes.order(b.key, line);
    } on BoxProblem {
      if (line != 'restart') rethrow;
      return ['It is restarting.']; // too busy with that to answer
    }
  });
  if (said == null) return;
  if (c.mounted) say(c, said.isEmpty ? 'Done.' : said.join('\n'));
  if (c.mounted) await _try(c, () => _boxes.look(b.key));
}

// --- When a radio is lost ---

/// Something slow, with a sign that it is busy.
Future<T> _slow<T>(BuildContext c, String words, Future<T> Function() f) async {
  final pages = Navigator.of(c, rootNavigator: true);
  final box = DialogRoute<void>(context: c, barrierDismissible: false, builder: (_) => PopScope(canPop: false, child: AlertDialog(content: Row(children: [const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)), const SizedBox(width: 20), Expanded(child: Text(words))]))));
  unawaited(pages.push(box));
  try {
    return await f();
  } finally {
    if (box.isActive) pages.removeRoute(box);
  }
}

Future<bool> _itIsMe(BuildContext c, String why) async {
  final you = await itIsYou(why);
  if (you == null && c.mounted) say(c, 'Set a screen lock on this phone first. Without one, anyone who picks it up could act for you.');
  return you == true && c.mounted;
}

/// Twice, as nobody can get it back. Null: stopped, or it wasn't good enough.
Future<String?> _newPassword(BuildContext c) async {
  final first = await askText(c, 'Choose a password', hint: 'At least ${LockedFile.leastPassword} characters', button: 'Next', hidden: true);
  if (first == null || !c.mounted) return null;
  if (first.length < LockedFile.leastPassword) {
    say(c, 'Use at least ${LockedFile.leastPassword} characters.');
    return null;
  }
  final second = await askText(c, 'Type it again', hint: 'Nobody can get it back for you', button: 'Next', hidden: true);
  if (second == null || !c.mounted) return null;
  if (first == second) return first;
  say(c, 'Those are not the same. Nothing was changed.');
  return null;
}

/// The text of a file that the person picks, if [good] knows it.
Future<String?> _pickFile(BuildContext c, int most, bool Function(String) good, String other) async {
  try {
    final f = await openFile();
    if (f == null) return null;
    if (await f.length() > most) throw const FormatException();
    final text = await f.readAsString();
    if (!good(text)) throw const FormatException();
    return text;
  } catch (_) {
    if (c.mounted) say(c, other);
    return null;
  }
}

String _fileName(String s) => s.replaceAll(RegExp(r'[^\w -]'), '');

// --- The backup of a tower ---

Future<void> towerBackup(BuildContext c, Box b, {bool puts = false}) => puts ? _putBack(c, b) : _saveBackup(c, b);

Future<List<String>> _settingsOf(Box b) async {
  final said = await _boxes.order(b.key, 'backup'), lines = TowerBackup.read(said);
  if (lines == null) throw BoxProblem(said.isEmpty || said.first.startsWith('keep|') ? 'Not everything arrived. Try again.' : said.first);
  return lines;
}

Future<void> _saveBackup(BuildContext c, Box b) async {
  if (!await sure(c, 'Back up ${b.name}?', 'One file gets all its settings: relays and sensors, who may use them, pins, radio settings and place. The app locks it with a password that you choose.\n\nIt can\'t give the tower to anyone. For a lost radio, save a recovery code too.', 'Next') || !c.mounted) return;
  final password = await _newPassword(c);
  if (password == null || !c.mounted || !await _itIsMe(c, 'Back up ${b.name}') || !c.mounted) return;
  final file = await _try(c, () => _slow(c, 'Reading its settings and locking them...', () async => TowerBackup(b.id, b.name, DateTime.now(), await _settingsOf(b)).lock(password)));
  if (file == null || !c.mounted) return;
  final done = await SharePlus.instance.share(ShareParams(files: [XFile.fromData(utf8.encode(file), mimeType: 'application/json')], fileNameOverrides: ['HopCell tower ${_fileName(b.name)}.json']));
  if (c.mounted) say(c, done.status == ShareResultStatus.dismissed ? 'You didn\'t save the file.' : 'Backed up. Without its password, the file is of no use.');
}

Future<void> _putBack(BuildContext c, Box b) async {
  final text = await _pickFile(c, 100000, TowerBackup.file.isOne, 'That is not the backup of a tower.');
  if (text == null || !c.mounted) return;
  final password = await askText(c, 'Its password', button: 'Open', hidden: true);
  if (password == null || !c.mounted) return;
  final f = await _slow(c, 'Opening it...', () => TowerBackup.open(text, password));
  if (!c.mounted) return;
  if (f == null) return say(c, 'That is another password, or the file is damaged.');
  await putBackup(c, b, f);
}

/// Shows what will change, asks, and then does it.
Future<void> putBackup(BuildContext c, Box b, TowerBackup f) async {
  final now = await _try(c, () => _slow(c, 'Comparing it with the tower...', () => _settingsOf(b)));
  if (now == null || !c.mounted) return;
  final orders = f.changes(now), people = TowerBackup.people(orders, now);
  if (orders.isEmpty) return say(c, 'The tower has all these settings already.');
  final about = [
    if (f.key != b.id) 'This is the backup of another tower, ${f.name}. ${b.name} gets the same settings, also its name and place.',
    'Made ${MaterialLocalizations.of(c).formatMediumDate(f.made)}. ${orders.length == 1 ? '1 setting changes' : '${orders.length} settings change'}.',
    if (people.isNotEmpty) people.join('\n'),
    'Relays switch off if their settings change.',
  ].join('\n\n');
  if (!await sure(c, 'Put the backup back?', about, 'Put it back') || !c.mounted || !await _itIsMe(c, 'Change the settings of ${b.name}') || !c.mounted) return;
  var done = 0;
  final left = await _try(c, () => _slow(c, 'Putting it back. Stay near a tower...', () async {
    for (final o in orders) {
      await _boxes.order(b.key, o);
      done++;
    }
    return f.changes(await _settingsOf(b)); // the tower has the last word on what it took
  }));
  if (!c.mounted) return;
  await _try(c, () => _boxes.look(b.key));
  if (!c.mounted) return;
  if (left == null) return say(c, 'It stopped after $done of ${orders.length}. Put the backup back again to do the rest.');
  if (left.isNotEmpty) {
    // Without keys: nobody can read those.
    final words = [for (final l in left) l.replaceAll(RegExp(r' [0-9a-f]{64}'), '')];
    await showDialog<void>(context: c, builder: (d) => AlertDialog(title: const Text('Not everything was taken'), content: SingleChildScrollView(child: Text('The tower did not take these:\n\n${words.join('\n')}')), actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('OK'))]));
    if (!c.mounted) return;
  }
  if (orders.any(TowerBackup.needsRestart)) {
    if (await sure(c, 'Restart ${b.name}?', 'Its pins, Bluetooth code and HaLow channel only count after a restart. It is away for a few seconds.', 'Restart') && c.mounted) await tellBox(c, b, 'restart');
  } else if (left.isEmpty) {
    say(c, 'Done. ${b.name} has the settings of the backup.');
  }
}

/// Asks the tower for a new code, and saves it in a file that is locked with a password.
Future<void> saveRecovery(BuildContext c, Box b, {bool again = false}) async {
  if (!await sure(c, 'Save a recovery code?', 'If you lose your radio, the code gives ${b.name} to your new one. The app locks it with a password that you choose. Whoever has both the file and the password can take the tower, so keep them apart.${again ? '\n\nThe code that you saved before stops working.' : ''}', 'Next') || !c.mounted) return;
  final password = await _newPassword(c);
  if (password == null || !c.mounted) return;
  if (!await _itIsMe(c, 'Make a recovery code for ${b.name}') || !c.mounted) return;
  final file = await _try(c, () => _slow(c, 'Making the code and locking it...', () async {
    final said = await _boxes.order(b.key, 'own code'), code = RecoveryCode.read(said);
    if (code == null || code.key != b.id) throw BoxProblem(said.isEmpty ? 'The tower gave no code. Try again.' : said.first.startsWith('code|') ? 'That code is damaged. Try again.' : said.first);
    return code.lock(password);
  }));
  if (file == null || !c.mounted) return;
  final done = await SharePlus.instance.share(ShareParams(files: [XFile.fromData(utf8.encode(file), mimeType: 'application/json')], fileNameOverrides: ['HopCell recovery ${_fileName(b.name)}.json']));
  if (!c.mounted) return;
  say(c, done.status == ShareResultStatus.dismissed ? 'You didn\'t save the file. Make the code again: older ones no longer work.' : 'Keep that file and its password in different places.');
  await _try(c, () => _boxes.look(b.key));
}

/// Gives a tower to this radio with the file of its lost owner.
Future<void> openRecovery(BuildContext c) async {
  final me = _radio.myKey, name = safeInCommand(_radio.myName);
  if (me == null || name.isEmpty) return say(c, 'Give your radio a name first, under Settings.');
  final text = await _pickFile(c, 5000, RecoveryCode.isOne, 'That is not the recovery file of a tower.');
  if (text == null || !c.mounted) return;
  final password = await askText(c, 'Its password', button: 'Open', hidden: true);
  if (password == null || !c.mounted) return;
  final r = await _slow(c, 'Opening it...', () => RecoveryCode.open(text, password));
  if (!c.mounted) return;
  if (r == null) return say(c, 'That is another password, or the file is damaged.');
  final how = await showDialog<String>(
    context: c,
    builder: (d) => AlertDialog(
      title: Text('Take back ${r.name}?'),
      content: const Text('It then belongs to this radio, and the lost one can\'t change it any more. Its settings and the people on its lists stay.\n\nThis radio has to be on the network and in reach of a tower. If that doesn\'t work, use the USB cable at the tower.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(d, 'usb'), child: const Text('By USB')),
        FilledButton(onPressed: () => Navigator.pop(d, 'air'), child: const Text('Take it back')),
      ],
    ),
  );
  if (how == null || !c.mounted || !await _itIsMe(c, 'Take back ${r.name}') || !c.mounted) return;
  if (how == 'usb') {
    await Clipboard.setData(ClipboardData(text: 'recover ${r.code} ${hex(me)} $name'));
    if (c.mounted) say(c, 'Copied. Paste this line into the command line of the tower, over USB. Don\'t send it to anyone.');
    return;
  }
  final key = unhex(r.key);
  final said = await _try(c, () => _boxes.order(key, 'recover ${r.code} $name'));
  if (said == null || !c.mounted) return;
  say(c, said.join('\n'));
  if (!said.join().startsWith('It is yours')) return;
  // The file held its key, so there is no code to compare.
  await _try(c, () async {
    await _boxes.keep(Box(key, r.name, owner: true), true);
    await _boxes.find();
  });
}

String _ago(int seconds) => seconds < 120 ? 'just started' : seconds < 7200 ? 'on for ${seconds ~/ 60} minutes' : seconds < 172800 ? 'on for ${seconds ~/ 3600} hours' : 'on for ${seconds ~/ 86400} days';

// --- The list ---

class BoxesScreen extends StatefulWidget {
  const BoxesScreen({super.key});
  @override
  State<BoxesScreen> createState() => _BoxesScreenState();
}

class _BoxesScreenState extends State<BoxesScreen> {
  bool _looking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_find()));
  }

  Future<void> _find() async {
    if (_looking || !_boxes.works || !mounted) return;
    setState(() => _looking = true);
    await _try(context, _boxes.find);
    await Future<void>.delayed(const Duration(seconds: 6));
    if (mounted) setState(() => _looking = false);
  }

  /// One that isn't kept yet: its code has to be the one that the box itself shows.
  Future<void> _open(Box b) async {
    if (!b.kept) {
      final code = await _try(context, () => _boxes.codeOf(b.key));
      if (code == null || !mounted) return;
      if (code.isEmpty) return say(context, 'The radio didn\'t answer. Try again.');
      if (!await sure(context, 'Is this the right one?', '${b.name}\n\nCode: $code\n\n${b.owner ? 'It showed its code over USB when you locked it. If that was another one, someone is pretending to be your repeater.' : 'Ask its owner for the code. If theirs is another one, someone is pretending to be it.'}', 'It\'s the same')) return;
      if (!mounted || await _try(context, () async { await _boxes.keep(b, true); return true; }) == null) return;
    }
    if (mounted) goTo(context, BoxScreen(b));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_boxes, everything()]),
    builder: (context, _) {
      final l = Look.of(context), on = _boxes.works, alerts = _boxes.alerts;
      final me = _radio.myKey, mine = me == null ? null : Box(me, _radio.myName.isEmpty ? 'This radio' : _radio.myName, owner: true, tower: false, kept: true);
      return Scaffold(
        appBar: AppBar(title: const Text('My repeaters'), actions: [IconButton(tooltip: 'Look again', onPressed: on && !_looking ? () => unawaited(_find()) : null, icon: const Icon(Icons.refresh))]),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              if (!on) _words(context, _radio.isOn && _link.status?.isTower == true ? 'You are connected to a tower. Connect to your own radio: it is the key to your repeaters.' : 'Connect your HopCell radio first. It needs firmware ${firmwareName(boxFirmware)} or newer.'),
              if (on && _boxes.all.isEmpty) _words(context, _looking ? 'Looking...' : 'None found. A repeater has to be on, in reach over HaLow, and locked to this radio.'),
              if (_boxes.all.isNotEmpty)
                Panel(children: [
                  for (final b in _boxes.all)
                    PanelRow(
                      leading: Icon(b.owner ? Icons.cell_tower : Icons.toggle_on_outlined, color: l.ink),
                      title: b.name,
                      about: !b.kept ? 'New. Tap to check its code' : b.owner ? 'Yours, firmware ${firmwareName(b.version)}' : 'You may use something on it',
                      trailing: Icon(Icons.chevron_right, color: l.soft),
                      onTap: () => unawaited(_open(b)),
                    ),
                ]),
              if (on && mine != null) ...[
                _head(context, 'On this radio'),
                Panel(children: [PanelRow(leading: Icon(Icons.cable, color: l.ink), title: 'Relays and sensors of ${mine.name}', trailing: Icon(Icons.chevron_right, color: l.soft), onTap: () => goTo(context, BoxScreen(mine)))]),
              ],
              if (on && me != null) ...[
                _head(context, 'Lost your old radio?'),
                Panel(children: [PanelRow(leading: Icon(Icons.lock_reset, color: l.ink), title: 'Take back a tower', about: 'With its recovery file and password', trailing: Icon(Icons.chevron_right, color: l.soft), onTap: () => unawaited(openRecovery(context)))]),
              ],
              if (me != null) ...[_head(context, 'Lock a repeater to you'), ClaimHelp(line: 'claim ${hex(me)} ${safeInCommand(_radio.myName)}')],
              if (alerts.isNotEmpty) ...[
                _head(context, 'Alerts'),
                Panel(children: [for (final (at, name, text) in alerts.take(20)) PanelRow(title: text, about: '$name, ${shortTime(context, at)}')]),
              ],
            ],
          ),
        ),
      );
    },
  );
}

/// The line that makes someone the owner. Only the USB cable takes it, so nobody can do it from a distance.
class ClaimHelp extends StatelessWidget {
  final String line;
  const ClaimHelp({super.key, required this.line});
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _words(context, 'Connect it to a computer with a USB cable, open its command line, and send this. It works over USB only, so nobody can take a repeater from a distance. Once it is locked, only you can change it, and it still passes on everyone\'s messages.'),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: SelectableText(line, style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5))),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        child: OutlinedButton.icon(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: line));
            if (context.mounted) say(context, 'Copied.');
          },
          icon: const Icon(Icons.copy),
          label: const Text('Copy the line'),
        ),
      ),
    ],
  );
}

// --- One repeater ---

class BoxScreen extends StatefulWidget {
  final Box box;
  const BoxScreen(this.box, {super.key});
  @override
  State<BoxScreen> createState() => _BoxScreenState();
}

class _BoxScreenState extends State<BoxScreen> {
  Box get _b => widget.box;
  bool _busy = false;
  String _problem = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_look()));
  }

  Future<void> _look() async {
    if (_busy || !mounted) return;
    setState(() => _busy = true);
    try {
      await _boxes.look(_b.key);
      _problem = '';
    } on BoxProblem catch (e) {
      _problem = e.words;
    } catch (_) {
      _problem = 'The radio didn\'t answer. Try again.';
    }
    if (mounted) setState(() => _busy = false);
  }

  /// The tower already has the new version. It only runs it after this, and only the one that was shown.
  Future<void> _install((int, String, bool) u) async {
    final ok = await sure(
      context,
      'Install update ${firmwareName(u.$1)} on ${_b.name}?',
      u.$3
          ? 'It restarts, and is off the air for about a minute. Its LoRa board is updated too, if it needs it.'
          : 'This one is not signed by your network\'s owner. Only install it if you sent it yourself: a bad one can take the tower over.',
      'Install',
    );
    if (!ok || !mounted) return;
    final you = await itIsYou('Install update ${firmwareName(u.$1)} on ${_b.name}');
    if (!mounted) return;
    if (you == null) return say(context, 'Set a screen lock on this phone first. Without one, anyone who picks it up could act for you.');
    if (!you) return;
    await _tell('update ${u.$2}');
    if (mounted) await _look();
  }

  Future<void> _tell(String line) async {
    if (_busy) return;
    setState(() => _busy = true);
    await tellBox(context, _b, line);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _press(Port p, bool on) async {
    if (_busy) return;
    final you = await itIsYou('${on ? p.mode == 'switch' ? 'Switch on' : 'Press' : 'Switch off'} ${p.name}');
    if (!mounted) return;
    if (you == null) return say(context, 'Set a screen lock on this phone first. Without one, anyone who picks it up could use your relays.');
    if (you) await _tell('relay ${p.number} ${on ? 'on' : 'off'}');
  }

  Future<void> _owners(BoxReport r) async {
    final what = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (s) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final o in r.owners)
              ListTile(
                leading: const Icon(Icons.key),
                title: Text(o.name.isEmpty ? 'No name' : o.name),
                subtitle: Text(o.key == hex(_radio.myKey!) ? 'This radio' : 'Backup owner. Tap to remove'),
                onTap: o.key == hex(_radio.myKey!) ? null : () => Navigator.pop(s, 'own remove ${o.key}'),
              ),
            if (r.owners.length < 2) ListTile(leading: const Icon(Icons.person_add_outlined), title: const Text('Add a backup owner'), subtitle: const Text('In case you lose your radio'), onTap: () => Navigator.pop(s, 'own backup')),
            ListTile(leading: const Icon(Icons.redeem), title: const Text('Hand it over'), subtitle: const Text('To a new owner. You lose it'), onTap: () => Navigator.pop(s, 'own give')),
            ListTile(leading: const Icon(Icons.lock_open), title: const Text('Unlock it'), subtitle: const Text('It belongs to nobody, and its relays stop working'), onTap: () => Navigator.pop(s, 'own unlock')),
          ],
        ),
      ),
    );
    if (what == null || !mounted) return;
    var line = what;
    if (what == 'own backup' || what == 'own give') {
      final c = await pickPerson(context, what == 'own give' ? 'The new owner' : 'The backup owner');
      if (c == null || !mounted) return;
      line = '$what ${c.id} ${safeInCommand(c.name)}';
      if (!await sure(context, what == 'own give' ? 'Give ${_b.name} to ${c.name}?' : 'Make ${c.name} a backup owner?', what == 'own give' ? 'You lose all control over it. Only they can give it back.' : 'They can do everything you can, and can remove you too.', what == 'own give' ? 'Give it' : 'Add')) return;
    } else if (!await sure(context, what == 'own unlock' ? 'Unlock ${_b.name}?' : 'Remove this backup owner?', what == 'own unlock' ? 'Whoever reaches its USB socket can take it. Everyone on its lists is removed.' : 'They can no longer change or use it.', what == 'own unlock' ? 'Unlock' : 'Remove')) {
      return;
    }
    if (mounted) await _tell(line);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_boxes, _radio]),
    builder: (context, _) {
      final l = Look.of(context), r = _boxes.reports[_b.id], own = r?.owner ?? false;
      Widget act(IconData i, String t, String about, VoidCallback f) => PanelRow(leading: Icon(i, color: l.ink), title: t, about: about, trailing: Icon(Icons.chevron_right, color: l.soft), onTap: _busy ? null : f);
      return Scaffold(
        appBar: AppBar(title: Text(r?.name ?? _b.name), actions: [IconButton(tooltip: 'Read again', onPressed: _busy ? null : () => unawaited(_look()), icon: const Icon(Icons.refresh))]),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              if (_busy) const LinearProgressIndicator(),
              if (_problem.isNotEmpty) _words(context, _problem),
              if (r == null && _problem.isEmpty) _words(context, 'Asking it...'),
              if (r != null) ...[
                _words(context, [
                  r.tower ? 'Tower, firmware ${firmwareName(r.version)}' : 'Radio, firmware ${firmwareName(r.version)}',
                  if (r.battery != null && r.tower) 'battery ${r.battery}%',
                  if (r.connected != null && r.tower) '${r.connected} connected',
                  _ago(r.seconds),
                ].join(', ')),
                if (!r.locked) ...[
                  _words(context, 'It belongs to nobody yet. Its relays and sensors work once it is locked to its owner.'),
                  ClaimHelp(line: _b.isMyRadio ? 'claim me' : 'claim ${hex(_radio.myKey!)} ${safeInCommand(_radio.myName)}'),
                ],
                if (own && r.update != null)
                  Panel(children: [
                    PanelRow(
                      leading: Icon(Icons.system_update_alt, color: l.ink),
                      title: 'Update ${r.update!.$1} is here',
                      about: r.update!.$3 ? 'Signed by your network\'s owner' : 'Not signed. Someone sent it from a phone nearby',
                      trailing: FilledButton(onPressed: _busy ? null : () => unawaited(_install(r.update!)), child: const Text('Install')),
                    ),
                  ]),
                if (r.ports.isNotEmpty) ...[
                  _head(context, 'Relays and sensors'),
                  Panel(children: [for (final p in r.ports) _port(context, p, own)]),
                ] else if (r.locked)
                  _words(context, 'You may not use anything on it any more.'),
                if (own) ...[
                  _head(context, 'This ${r.tower ? 'repeater' : 'radio'}'),
                  Panel(children: [
                    act(Icons.badge_outlined, 'Name', r.name, () async {
                      final v = await askText(context, 'Name', start: r.name, max: 24);
                      if (v != null && v.isNotEmpty && mounted) await _tell('own name ${safeInCommand(v)}');
                    }),
                    act(Icons.key, 'Owners', r.owners.map((o) => o.name.isEmpty ? 'No name' : o.name).join(', '), () => unawaited(_owners(r))),
                    if (r.recovery != null) act(Icons.lock_reset, 'Recovery code', r.recovery! ? 'Made. Tap to make a new one' : 'Not made yet. Without one, a lost radio is a lost tower', () => unawaited(saveRecovery(context, _b, again: r.recovery!))),
                    if (r.tower && r.version >= TowerBackup.firmware)
                      act(Icons.save_outlined, 'Backup', 'Save all its settings, or put them back', () async {
                        final puts = await showModalBottomSheet<bool>(context: context, showDragHandle: true, builder: (c) => SafeArea(child: Column(mainAxisSize: MainAxisSize.min, children: [
                          ListTile(leading: const Icon(Icons.save_outlined), title: const Text('Save a backup'), subtitle: const Text('In a file that is locked with your password'), onTap: () => Navigator.pop(c, false)),
                          ListTile(leading: const Icon(Icons.settings_backup_restore), title: const Text('Put a backup back'), subtitle: const Text('Also on another tower that is yours'), onTap: () => Navigator.pop(c, true)),
                        ])));
                        if (puts != null && mounted) await towerBackup(this.context, _b, puts: puts);
                      }),
                    if (r.tower) act(Icons.show_chart, 'Battery, sun and signal', 'Every hour of the last week', () => goTo(context, HistoryScreen(name: r.name, ask: (x) => _boxes.order(_b.key, x)))),
                    if (r.tower) act(Icons.tune, 'All tower settings', 'Channel, LoRa, updates, people, log and restart', () => goTo(context, DeviceScreen(name: r.name, ask: (x) => _boxes.order(_b.key, x)))),
                    if (r.loraBoard.isNotEmpty) PanelRow(leading: Icon(Icons.memory, color: l.ink), title: 'LoRa board', about: r.loraBoard),
                    act(Icons.terminal, 'Command line', 'Everything it can do', () => goTo(context, BoxCommandScreen(_b))),
                  ]),
                  if (r.used.isNotEmpty) ...[
                    _head(context, 'What happened'),
                    Panel(children: [for (final (at, text) in r.used.reversed.take(40)) PanelRow(title: text, about: shortTime(context, at))]),
                  ],
                ],
              ],
              if (!_b.isMyRadio)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
                  child: TextButton(
                    onPressed: () async {
                      if (!await sure(context, 'Take it off this list?', 'You get no more alerts from it. Nothing changes on the repeater, and it shows up again the next time you look.', 'Take off') || !context.mounted) return;
                      await _try(context, () => _boxes.keep(_b, false));
                      if (context.mounted) Navigator.pop(context);
                    },
                    child: const Text('Take off this list'),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );

  Widget _port(BuildContext context, Port p, bool own) {
    final l = Look.of(context), relay = p.use == 'relay';
    final set = p.use == 'off' ? 'Not used' : p.pin == 0 ? '${relay ? 'Relay' : 'Sensor'}, no pin yet' : p.state;
    return PanelRow(
      leading: Icon(relay ? Icons.power_settings_new : p.use == 'sensor' ? Icons.sensors : Icons.remove_circle_outline, color: relay && p.on == true ? l.ok : l.ink),
      title: p.name,
      about: set,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (relay && p.pin != 0)
          p.mode == 'switch' || p.on == true
              ? Switch(value: p.on == true, onChanged: _busy ? null : (v) => unawaited(_press(p, v)))
              : FilledButton(onPressed: _busy ? null : () => unawaited(_press(p, true)), child: Text(p.mode == 'pulse' ? 'Press' : 'Start')),
        if (own) IconButton(tooltip: 'Settings of ${p.name}', onPressed: _busy ? null : () => goTo(context, PortScreen(_b, p.number)), icon: const Icon(Icons.settings_outlined)),
      ]),
      onTap: own && !_busy ? () => goTo(context, PortScreen(_b, p.number)) : null,
    );
  }
}

/// A person from the contacts.
Future<Contact?> pickPerson(BuildContext context, String title) async {
  final all = _radio.contacts.where((c) => c.kind == Kind.person).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  if (all.isEmpty) {
    say(context, 'Add them to your contacts first.');
    return null;
  }
  return showModalBottomSheet<Contact>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (s) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(s).height * .7),
        child: ListView(shrinkWrap: true, children: [
          Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text(title, style: smallTitle(s))),
          for (final c in all) ListTile(leading: PersonIcon(c.name), title: Text(c.name), onTap: () => Navigator.pop(s, c)),
        ]),
      ),
    ),
  );
}

// --- One relay or sensor ---

class PortScreen extends StatefulWidget {
  final Box box;
  final int number;
  const PortScreen(this.box, this.number, {super.key});
  @override
  State<PortScreen> createState() => _PortScreenState();
}

class _PortScreenState extends State<PortScreen> {
  bool _busy = false;

  Future<void> _tell(String what) => _line('relay ${widget.number} $what');
  Future<void> _line(String line) async {
    if (_busy) return;
    setState(() => _busy = true);
    await tellBox(context, widget.box, line);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _ask(String title, String what, {String start = '', int? max, bool empty = false}) async {
    final v = (await askText(context, title, start: start, max: max))?.trim();
    if (v == null || (v.isEmpty && !empty) || !mounted) return;
    await _tell('$what ${v.isEmpty ? '-' : safeInCommand(v)}');
  }

  Future<void> _number(String title, String hint, int least, int most, String Function(int) line) async {
    final v = await askText(context, title, hint: hint);
    if (v == null || !mounted) return;
    final n = int.tryParse(v);
    if (n == null || n < least || n > most) return say(context, 'Type a number from $least to $most.');
    await _line(line(n));
  }

  Future<void> _mode() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (s) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: const Text('On and off'), subtitle: const Text('Stays on until you switch it off. For a light'), onTap: () => Navigator.pop(s, 'switch')),
          ListTile(title: const Text('Short press'), subtitle: const Text('Lets go by itself after 1 to 10 seconds. For a gate button'), onTap: () => Navigator.pop(s, 'pulse')),
          ListTile(title: const Text('On for a set time'), subtitle: const Text('Then switches off by itself. For a pump'), onTap: () => Navigator.pop(s, 'timed')),
        ]),
      ),
    );
    if (v == null || !mounted) return;
    if (v == 'switch') return _tell('mode switch');
    if (v == 'pulse') return _number('Seconds to press', '1 to 10', 1, 10, (n) => 'relay ${widget.number} mode pulse $n');
    await _number('Minutes to stay on', '1 to 1440', 1, 1440, (n) => 'relay ${widget.number} mode timed ${n * 60}');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _boxes,
    builder: (context, _) {
      final l = Look.of(context), p = _boxes.reports[widget.box.id]?.ports.where((p) => p.number == widget.number).firstOrNull;
      if (p == null) return Scaffold(appBar: AppBar(), body: _words(context, 'Read it again from the page before this one.'));
      final relay = p.use == 'relay', sensor = p.use == 'sensor';
      Widget act(String t, String about, VoidCallback f) => PanelRow(title: t, about: about, trailing: Icon(Icons.chevron_right, color: l.soft), onTap: _busy ? null : f);
      return Scaffold(
        appBar: AppBar(title: Text(p.name)),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              if (_busy) const LinearProgressIndicator(),
              Padding(
                padding: const EdgeInsets.all(16),
                child: SegmentedButton<String>(
                  segments: const [ButtonSegment(value: 'off', label: Text('Not used')), ButtonSegment(value: 'relay', label: Text('Relay')), ButtonSegment(value: 'sensor', label: Text('Sensor'))],
                  selected: {p.use},
                  showSelectedIcon: false,
                  onSelectionChanged: _busy ? null : (v) => unawaited(_tell('use ${v.first}')),
                ),
              ),
              _words(context, relay
                  ? 'Wire the pin to a relay board, never straight to a lamp, pump or motor. The pins are 3.3 volts. Household power behind the relay is work for an electrician. After a restart it is always off.'
                  : sensor
                  ? 'A switch or contact between the pin and ground: a door, a float in a tank, a motion detector with a relay output. Never put more than 3.3 volts on the pin.'
                  : 'Choose what you wired to it.'),
              if (relay || sensor)
                Panel(children: [
                  act('Name', p.name, () => unawaited(_ask('Name', 'name', start: p.name, max: 24))),
                  act('Pin', p.pin == 0 ? 'None. It does nothing without one' : 'Pin ${p.pin}', () => unawaited(_number('Pin number', 'The number on the board', 1, 48, (n) => 'device relay${p.number} $n'))),
                  if (relay) ...[
                    act('How it switches', p.mode == 'switch' ? 'On and off' : p.mode == 'pulse' ? 'Short press, ${p.seconds} s' : 'On for ${p.seconds % 60 == 0 ? '${p.seconds ~/ 60} minutes' : '${p.seconds} s'}', () => unawaited(_mode())),
                    SwitchListTile(title: const Text('The relay board switches on low'), subtitle: const Text('Many cheap ones do. Turn it on if the relay works the wrong way round'), value: p.low, onChanged: _busy ? null : (v) => unawaited(_tell('level ${v ? 'low' : 'high'}'))),
                    SwitchListTile(title: const Text('Tell me when someone uses it'), value: p.tell, onChanged: _busy ? null : (v) => unawaited(_tell('tell ${v ? 'on' : 'off'}'))),
                  ] else ...[
                    act('Alert when it closes', p.closed.isEmpty ? 'No alert' : p.closed, () => unawaited(_ask('What the alert says. Empty: no alert', 'closed', start: p.closed, max: 60, empty: true))),
                    act('Alert when it opens', p.opened.isEmpty ? 'No alert' : p.opened, () => unawaited(_ask('What the alert says. Empty: no alert', 'opened', start: p.opened, max: 60, empty: true))),
                    act('Shortest time between alerts', p.gap == 0 ? 'None' : '${p.gap} minutes', () => unawaited(_number('Minutes between alerts', '0 to 1440', 0, 1440, (n) => 'relay ${p.number} gap $n'))),
                  ],
                ]),
              if (relay || sensor) ...[
                _head(context, relay ? 'Who may use it' : 'Who gets the alerts'),
                Panel(children: [
                  const PanelRow(leading: Icon(Icons.key), title: 'You and your backup owner'),
                  for (final m in p.may)
                    PanelRow(
                      leading: PersonIcon(m.name),
                      title: m.name.isEmpty ? 'No name' : m.name,
                      trailing: IconButton(
                        tooltip: 'Remove ${m.name}',
                        icon: const Icon(Icons.close),
                        onPressed: _busy ? null : () => unawaited(_tell('remove ${m.key}')),
                      ),
                    ),
                  if (p.may.length < 8)
                    PanelRow(
                      leading: Icon(Icons.person_add_outlined, color: l.ink),
                      title: 'Add someone',
                      onTap: _busy
                          ? null
                          : () async {
                              final c = await pickPerson(context, relay ? 'Who may use ${p.name}' : 'Who gets alerts from ${p.name}');
                              if (c != null && mounted) await _tell('allow ${c.id} ${safeInCommand(c.name)}');
                            },
                    ),
                ]),
                _words(context, 'Nobody else can, not even the admins of the network. The list is in the repeater itself. Someone you remove is out as soon as it says "Removed".'),
              ],
              if (relay || sensor) Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: OutlinedButton(onPressed: _busy ? null : () async {
                if (await sure(context, 'Restart it?', 'A new pin works after a restart. It is away for a few seconds.', 'Restart') && mounted) await _line('restart');
              }, child: const Text('Restart to use a new pin'))),
            ],
          ),
        ),
      );
    },
  );
}

// --- Its command line ---

class BoxCommandScreen extends StatefulWidget {
  final Box box;
  const BoxCommandScreen(this.box, {super.key});
  @override
  State<BoxCommandScreen> createState() => _BoxCommandScreenState();
}

class _BoxCommandScreenState extends State<BoxCommandScreen> {
  final _text = TextEditingController();
  final _lines = <String>[];
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final line = _text.text.trim();
    if (line.isEmpty || _busy) return;
    if (switchesRelay(line) && await itIsYou(line) != true) return;
    if (!mounted) return;
    _text.clear();
    setState(() {
      _busy = true;
      _lines.add('> $line');
    });
    List<String> said;
    try {
      said = await _boxes.order(widget.box.key, line);
    } on BoxProblem catch (e) {
      said = [e.words];
    } catch (_) {
      said = ['The radio didn\'t answer.'];
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _lines.addAll(said);
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(widget.box.name)),
    body: SafeArea(
      child: Column(children: [
        Expanded(
          child: ListView(
            reverse: true,
            padding: const EdgeInsets.all(12),
            children: [for (final l in _lines.reversed) SelectableText(l, style: const TextStyle(fontFamily: 'monospace', fontSize: 13))],
          ),
        ),
        if (_busy) const LinearProgressIndicator(),
        Padding(
          padding: const EdgeInsets.all(8),
          child: TextField(
            controller: _text,
            autocorrect: false,
            onSubmitted: (_) => unawaited(_send()),
            decoration: InputDecoration(hintText: 'status', suffixIcon: IconButton(icon: const Icon(Icons.send), tooltip: 'Send', onPressed: _busy ? null : () => unawaited(_send()))),
          ),
        ),
      ]),
    ),
  );
}

// --- A week of battery, sun, people and signal ---

class HistoryScreen extends StatefulWidget {
  final String name;
  final Ask ask;
  const HistoryScreen({super.key, required this.name, required this.ask});
  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  List<PastHour>? _past;
  int? _low;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_read()));
  }

  void _lowFrom(List<String> said) {
    for (final l in said) {
      if (l.trim().split('|') case ['low', final n]) _low = int.tryParse(n);
    }
  }

  Future<void> _read() async {
    if (!mounted) return;
    setState(() => _busy = true);
    await _try(context, () async {
      final said = await widget.ask('history');
      _past = PastHour.read(said);
      _lowFrom(await widget.ask('low'));
    });
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _change() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (s) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          for (final n in [20, 30, 40, 50, 60]) ListTile(title: Text('Below $n%'), onTap: () => Navigator.pop(s, '$n')),
          ListTile(title: const Text('No alert'), onTap: () => Navigator.pop(s, 'off')),
        ]),
      ),
    );
    if (v == null || !mounted) return;
    setState(() => _busy = true);
    await _try(context, () async => _lowFrom(await widget.ask('low $v')));
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context), past = _past;
    List<Widget> chart(String title, String about, num Function(PastHour) v, {num? least, num? most}) => [
      _head(context, title),
      _words(context, about),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Semantics(label: '$title, now ${v(past!.last)}', child: SizedBox(height: 170, width: double.infinity, child: CustomPaint(painter: _Week([for (final p in past) (p.at, v(p))], least, most, l.pine, l.line, softText(context))))),
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(widget.name), actions: [IconButton(tooltip: 'Read again', onPressed: _busy ? null : () => unawaited(_read()), icon: const Icon(Icons.refresh))]),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            if (_busy) const LinearProgressIndicator(),
            if (past != null)
              Panel(children: [
                PanelRow(leading: Icon(Icons.battery_alert, color: l.ink), title: 'Low battery alert', about: _low == null ? 'Not known' : _low == 0 ? 'Off' : 'Tells the owners below $_low%', trailing: Icon(Icons.chevron_right, color: l.soft), onTap: _busy ? null : () => unawaited(_change())),
              ]),
            if (past == null) _words(context, _busy ? 'Reading a week of it. This can take a few seconds.' : 'Nothing was read.'),
            if (past != null && past.length < 2) _words(context, 'It keeps one line an hour. Look again in a few hours.'),
            if (past != null && past.length >= 2) ...[
              ...chart('Battery', '${past.last.battery}% now, lowest ${past.map((p) => p.battery).reduce(min)}%', (p) => p.battery, least: 0, most: 100),
              if (past.any((p) => p.solarMa != 0)) ...chart('Solar panel', '${(past.last.solarVolts * past.last.solarMa / 1000).toStringAsFixed(1)} watts now, best ${past.map((p) => p.solarVolts * p.solarMa / 1000).reduce(max).toStringAsFixed(1)}', (p) => p.solarVolts * p.solarMa / 1000, least: 0),
              if (past.any((p) => p.rssi != 0)) ...chart('Signal', '${past.last.rssi} dBm now. Closer to 0 is stronger', (p) => p.rssi),
              ...chart('Connected', '${past.last.connected} now, most ${past.map((p) => p.connected).reduce(max)}', (p) => p.connected, least: 0),
            ],
          ],
        ),
      ),
    );
  }
}

class _Week extends CustomPainter {
  final List<(DateTime, num)> all;
  final num? least, most;
  final Color color, grid;
  final TextStyle words;
  _Week(this.all, this.least, this.most, this.color, this.grid, this.words);

  @override
  void paint(Canvas canvas, Size size) {
    final low = (least ?? all.map((p) => p.$2).reduce(min) - 2).toDouble(), top = (most ?? all.map((p) => p.$2).reduce(max)).toDouble(), high = max(top, low + 1);
    const left = 44.0, under = 22.0;
    final start = all.first.$1, span = max(1, all.last.$1.difference(start).inMinutes);
    double y(num v) => size.height - under - (v - low) / (high - low) * (size.height - under - 10);
    double x(DateTime t) => left + t.difference(start).inMinutes / span * (size.width - left);
    void write(String s, Offset at, {bool middle = false}) {
      final t = TextPainter(text: TextSpan(text: s, style: words.copyWith(fontSize: 12.5)), textDirection: TextDirection.ltr)..layout();
      t.paint(canvas, middle ? Offset((at.dx - t.width / 2).clamp(left, size.width - t.width), at.dy) : at - Offset(0, t.height / 2));
    }
    for (final v in [low, (low + high) / 2, high]) {
      canvas.drawLine(Offset(left, y(v)), Offset(size.width, y(v)), Paint()..color = grid);
      write(high - low < 10 ? v.toStringAsFixed(1) : '${v.round()}', Offset(0, y(v)));
    }
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    for (var d = DateTime(start.year, start.month, start.day + 1); d.isBefore(all.last.$1); d = DateTime(d.year, d.month, d.day + 1)) {
      canvas.drawLine(Offset(x(d), y(high)), Offset(x(d), y(low)), Paint()..color = grid);
      write(days[d.weekday - 1], Offset(x(d), size.height - under + 3), middle: true);
    }
    // A gap where it was off stays a gap.
    final line = Path()..moveTo(x(all.first.$1), y(all.first.$2));
    for (var i = 1; i < all.length; i++) {
      final at = Offset(x(all[i].$1), y(all[i].$2));
      all[i].$1.difference(all[i - 1].$1).inMinutes > 150 ? line.moveTo(at.dx, at.dy) : line.lineTo(at.dx, at.dy);
    }
    canvas.drawPath(line, Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 2..strokeJoin = StrokeJoin.round);
  }

  @override
  bool shouldRepaint(_Week old) => old.all != all || old.color != color;
}
