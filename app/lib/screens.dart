// Settings > Updates and other smaller screens that didn't need a file of their own.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'channels.dart';
import 'connect.dart';
import 'data_dot.dart';
import 'boxes.dart';
import 'link.dart';
import 'look.dart';
import 'networks.dart';
import 'place.dart';
import 'radio/frames.dart';
import 'safety.dart';
import 'update.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;
const _repo = 'bclml/hopcell';

void _go(BuildContext c, Widget w) => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => w));
void _say(BuildContext c, String s) {
  if (c.mounted) ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(s)));
}

/// Rebuilds when anything about the radio changes.
class _Live extends StatelessWidget {
  final String title;
  final List<Widget> Function(BuildContext context) children;
  final List<Widget>? actions;
  const _Live({required this.title, required this.children, this.actions});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _link,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: Text(title), actions: actions),
      body: SafeArea(child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 96), children: children(context))),
    ),
  );
}

Widget _note(BuildContext c, String s) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 8),
  child: Text(s, style: Theme.of(c).textTheme.bodyMedium?.copyWith(color: Theme.of(c).colorScheme.onSurfaceVariant)),
);
Widget _head(BuildContext c, String s) => Padding(
  padding: const EdgeInsets.only(top: 20, bottom: 4),
  child: Text(s, style: Theme.of(c).textTheme.titleMedium),
);

Future<String?> askText(BuildContext context, String title, {String start = '', String? hint, int? max, String button = 'Save', bool hidden = false}) {
  final c = TextEditingController(text: start);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(controller: c, autofocus: true, obscureText: hidden, maxLength: max, decoration: InputDecoration(hintText: hint)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, c.text.trim()), child: Text(button)),
      ],
    ),
  );
}

typedef Ask = Future<List<String>> Function(String line);

/// Without [ask] it goes to the connected radio.
Future<void> runAndShow(BuildContext context, String line, {Ask? ask}) async {
  List<String> said;
  try {
    said = await (ask ?? _link.ask)(line);
  } on BoxProblem catch (e) {
    said = [e.words];
  }
  if (context.mounted) _say(context, said.isEmpty ? 'No answer from the radio.' : said.join('\n'));
}

/// Three seconds, so it can't happen by accident.
/// It stays in the channel it is pressed in. In Public it goes out over HaLow and LoRa at once.
class EmergencyButton extends StatefulWidget {
  final Channel channel;
  const EmergencyButton(this.channel, {super.key});
  @override
  State<EmergencyButton> createState() => _EmergencyButtonState();
}

class _EmergencyButtonState extends State<EmergencyButton> with SingleTickerProviderStateMixin {
  late final AnimationController _hold = AnimationController(vsync: this, duration: const Duration(seconds: 3))
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) unawaited(_call());
    });
  final _recorder = Recorder();
  Timer? _end;
  bool _recording = false, _sending = false;
  String _said = ''; // what the radio answered

  @override
  void dispose() {
    _hold.dispose();
    _end?.cancel();
    if (_recording) unawaited(_finish()); // leaving the channel sends what was said so far
    super.dispose();
  }

  Channel get _to => widget.channel;
  bool get _public => openToAll(_to);

  /// Voice needs HaLow, so a HopCell radio, and Public or one of HopCell's own channels.
  bool get _voice => _link.isHopCell && (_public || ofHopCell(_to));

  /// Over HaLow, by the radio itself. What it answered, and whether it went.
  Future<(bool, String)> _overHaLow(String? place) async {
    List<String> said;
    try {
      said = await _link.ask('emergency${place == null ? '' : ' $place'}');
    } catch (_) {
      said = const [];
    }
    return (said.any((l) => l.startsWith('Calling for help')), said.isEmpty ? 'The radio did not answer.' : said.join('\n'));
  }

  Channel? get _loraPublic => _radio.channels.where((c) => c.isPublic).firstOrNull;

  Future<(bool, String)> _asText(Channel? c, String text) async {
    if (c == null) return (false, 'Your radio does not have MeshCore\'s Public channel.');
    final way = ofHopCell(c) ? 'HaLow' : 'LoRa';
    try {
      await _radio.writeTo(c, text);
      return (true, 'SOS sent to ${channelName(c)} over $way.');
    } catch (_) {
      return (false, 'No SOS went out over $way.');
    }
  }

  Future<void> _call() async {
    unawaited(HapticFeedback.heavyImpact());
    final here = await knownPlace(); // at most a second: the SOS never waits for GPS
    final both = await Future.wait([
      if (_public && _link.isHopCell) _overHaLow(here != null && here.fresh ? here.words : null),
      _asText(_public ? _loraPublic : _to, 'SOS. EMERGENCY. I need help. ${inSos(here)}'),
    ]);
    final went = both.any((x) => x.$1), words = [for (final x in both) x.$2].join('\n');
    _link.event('Emergency used, ${went ? 'taken by the radio' : 'NOT taken by the radio'}');
    if (mounted) setState(() => _said = went ? '$words${here != null && here.fresh ? '\nIt says where you are.' : ''}' : 'NOT SENT. $words Find help another way.');
    if (_voice && mounted) await _speak();
    if (went) unawaited(SosFollow.instance.begin([for (final c in _public ? _radio.channels.where(openToAll) : [_to]) c.id]));
    if (went && (here == null || here.minutes >= 1 || here.metres > PhoneGps.sosMetres)) await _sendPlace(here != null && here.fresh ? here : null);
  }

  Future<void> _speak() async {
    if (!await _recorder.start(full: () => unawaited(_finish()))) {
      if (mounted) _say(context, 'The microphone is not allowed, so there is no voice message.');
      return;
    }
    if (!mounted) return unawaited(_recorder.stop());
    setState(() => _recording = true);
    _end = Timer(const Duration(seconds: 30), _finish);
  }

  /// The phone's newest place, in a second message, once it has one. An old one is never sent, nor one
  /// that is rougher than what went out already and not as exact as was asked for.
  Future<void> _sendPlace(Place? had) async {
    final first = _said;
    if (mounted) setState(() => _said = '$first\nFinding where you are...');
    final here = await findPlace();
    var went = false;
    if (here != null && here.fresh && (had == null || here.metres <= PhoneGps.sosMetres || here.metres < had.metres)) {
      for (final c in _public ? _radio.channels.where(openToAll).toList() : [_to]) {
        if ((await _asText(c, 'SOS. ${inSos(here)}')).$1) went = true;
      }
    }
    if (!mounted) return;
    setState(() => _said = '$first${went ? '\nYour place was sent too.' : had != null ? '' : '\nNo location available. Write below where you are.'}');
  }

  Future<void> _finish() async {
    if (!_recording) return;
    _end?.cancel();
    _recording = false;
    _sending = true;
    if (mounted) setState(() {});
    final sound = await _recorder.stop();
    final wrong = await _link.sendRecording(_public ? winternetPublic : _to.number, null, _public ? 2 : 0, _public, _recorder.seconds.clamp(1, 30), sound);
    if (!mounted) return;
    setState(() => _sending = false);
    _say(context, wrong == null ? 'Your voice message is on its way.' : 'Voice message not sent. $wrong');
  }

  Widget _words(Color red) => Semantics(liveRegion: true, child: Text(_said, textAlign: TextAlign.center, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: _said.startsWith('NOT') ? red : null)));

  @override
  Widget build(BuildContext context) {
    final on = _radio.isOn && _link.status?.isTower != true;
    final red = Theme.of(context).colorScheme.error;
    if (_recording) {
      return Column(children: [
        if (_said.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: _words(red)),
        FilledButton.icon(
        style: FilledButton.styleFrom(backgroundColor: red, minimumSize: const Size.fromHeight(96)),
        onPressed: _finish,
        icon: const Icon(Icons.stop),
        label: const Text('Say what is wrong and where you are.\nTap when finished. (30 seconds at most)', textAlign: TextAlign.center),
        ),
      ]);
    }
    return Semantics(
      button: true,
      label: 'Emergency. Hold for 3 seconds. This does not call 911.',
      child: GestureDetector(
        onTapDown: on && !_sending ? (_) => _hold.forward(from: 0) : null,
        onTapUp: (_) => _hold.isCompleted ? null : _hold.reset(),
        onTapCancel: () => _hold.isCompleted ? null : _hold.reset(),
        child: AnimatedBuilder(
          animation: _hold,
          builder: (context, _) => Column(
              children: [
                if (_said.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: _words(red)),
                Opacity(opacity: on ? 1 : .4, child: Container(
                  constraints: const BoxConstraints(minHeight: 58, maxHeight: 58),
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(color: Look.of(context).card, borderRadius: BorderRadius.circular(14), border: Border.all(color: red, width: 2)),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      FractionallySizedBox(alignment: Alignment.centerLeft, widthFactor: _hold.value, child: ColoredBox(color: red.withValues(alpha: .3))),
                      Center(child: Text(_sending ? 'Sending...' : 'Emergency: hold 3 seconds', style: TextStyle(color: red, fontWeight: FontWeight.w700, fontSize: 17))),
                    ],
                  ),
                )),
                const SizedBox(height: 6),
                Text('${!on ? 'Connect your own radio first.' : _public ? 'Goes to Public${_link.isHopCell ? ' and the admins' : ''}, with where you are.' : 'Goes to ${channelName(_to)} only, with where you are.'} This does not call 911.', textAlign: TextAlign.center, style: softText(context, 14)),
              ],
            ),
        ),
      ),
    );
  }
}

class RecordingsScreen extends StatelessWidget {
  const RecordingsScreen({super.key});
  @override
  Widget build(BuildContext context) => _Live(
    title: 'Recordings',
    children: (context) {
      final all = _link.recordings.where((r) => r.complete).toList().reversed.toList();
      if (all.isEmpty) return [_note(context, 'Voice messages appear here.')];
      return [
        for (final r in all)
          Card(
            color: r.emergency ? Theme.of(context).colorScheme.errorContainer : null,
            child: ListTile(
              leading: IconButton(icon: const Icon(Icons.play_arrow), tooltip: 'Play', onPressed: () => _link.playRecording(r)),
              title: Text(_who(r)),
              subtitle: Text('${r.emergency ? 'EMERGENCY · ' : ''}${r.seconds} s · ${TimeOfDay.fromDateTime(r.sent).format(context)}, ${MaterialLocalizations.of(context).formatShortDate(r.sent)} · ${_state(r)}'),
              trailing: IconButton(icon: const Icon(Icons.delete_outline), tooltip: 'Delete', onPressed: () => _link.deleteRecording(r)),
            ),
          ),
      ];
    },
  );
  static String _who(Recording r) {
    final where = r.place == 255 ? '' : _link.placeName(r.place);
    if (r.mine) return 'To ${r.place == 255 ? _link.nameOf(r.from) : where}';
    return '${_link.nameOf(r.from)}${where.isEmpty ? '' : ' in $where'}';
  }

  static String _state(Recording r) {
    if (!r.mine) return r.state == 3 ? 'played' : 'new';
    return const ['sent', 'waiting to be delivered', 'delivered', 'played', 'failed'][r.state.clamp(0, 4)];
  }
}

/// One line of the board's answer to "role ... check", such as "MISSING: LoRa board. It doesn't answer."
class PartLine {
  final String state, name, about;
  const PartLine(this.state, this.name, this.about);
  bool get ok => state == 'OK';
  bool get missing => state == 'MISSING';
  static final _form = RegExp(r'^(OK|MISSING|OPTIONAL): ([^.]+)\. (.+)$');
  static List<PartLine> all(List<String> lines) => [
    for (final l in lines)
      if (_form.firstMatch(l) case final m?) PartLine(m[1]!, m[2]!, m[3]!),
  ];
}

/// What the board has and lacks for its new job, before it changes. Gives back true to go on.
class RoleSheet extends StatelessWidget {
  final bool tower;
  final List<PartLine> parts; // none with old firmware
  const RoleSheet({super.key, required this.tower, required this.parts});

  @override
  Widget build(BuildContext context) {
    final missing = parts.where((p) => p.missing).toList(), extra = parts.where((p) => !p.missing && !p.ok).toList(), ok = parts.where((p) => p.ok).toList();
    final job = tower ? 'tower' : 'radio', colors = Theme.of(context).colorScheme;
    Widget head(String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text(s, style: smallTitle(context)));
    Widget row(PartLine p, IconData i, Color? c) => ListTile(leading: Icon(i, color: c), title: Text(p.name), subtitle: Text(p.about));
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .8),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Flexible(
            child: ListView(shrinkWrap: true, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text(
                  parts.isEmpty
                      ? 'This firmware can\'t check its parts. Update it first to see what is missing.'
                      : missing.isEmpty
                      ? 'This board has what a $job needs.'
                      : 'This board can\'t work as a $job yet.',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              if (missing.isNotEmpty) head('Missing'),
              for (final p in missing) row(p, Icons.cancel_outlined, colors.error),
              if (extra.isNotEmpty) head('Good to have'),
              for (final p in extra) row(p, Icons.radio_button_unchecked, null),
              if (ok.isNotEmpty) head('Ready'),
              for (final p in ok) row(p, Icons.check_circle, colors.primary),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Row(children: [
              Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel'))),
              const SizedBox(width: 12),
              Expanded(child: FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(missing.isEmpty && parts.isNotEmpty ? 'Switch' : 'Switch anyway'))),
            ]),
          ),
        ]),
      ),
    );
  }
}

class AccessScreen extends StatelessWidget {
  const AccessScreen({super.key});
  @override
  Widget build(BuildContext context) => _Live(
    title: 'Network access',
    children: (context) {
      final s = _link.status;
      if (s == null) return [_note(context, 'Connect to a radio first.')];
      return [
        if (!_radio.atHome) _step(context, s.transmits, 'Confirm the HaLow module', 'Read the "IC:" number on the module and type it. The radio stays off until then.', () async {
          final v = await askText(context, 'IC number on the label', hint: '10224A-...');
          if (v != null && v.isNotEmpty && context.mounted) await runAndShow(context, 'label $v');
        }),
        if (!s.isTower) ...[
          _step(context, s.hasOwner, 'Choose the network', 'Paste the network owner\'s public key. The owner or an admin gives it to you.', () async {
            final v = await askText(context, 'Network owner\'s key', hint: '64 letters and numbers');
            if (v != null && v.isNotEmpty && context.mounted) await runAndShow(context, 'owner ${v.replaceFirst('owner ', '')}');
          }),
          _step(context, _radio.myName.isNotEmpty, 'Your name', _radio.myName.isEmpty ? 'Not set' : _radio.myName, () async {
            final v = await askText(context, 'Your name', start: _radio.myName, max: 24);
            if (v != null && v.isNotEmpty && context.mounted) await runAndShow(context, 'name $v');
          }),
          _step(context, s.hasKey, 'Get your key', s.hasKey ? 'You are: ${levelNames[s.level.clamp(0, 5)]}' : 'When a tower is in range, it asks an admin. Tap to see your code, and read it to the admin so they know it is you.', () => runAndShow(context, 'id')),
        ] else ...[
          if (s.version >= netFirmware && !s.hasOwner)
            if (Networks.instance.setup case final line?)
              _step(context, false, 'Finish: put it on my network', 'Its key is ready', () async {
                final said = await _link.ask('id');
                if (!context.mounted) return;
                if (!said.any((l) => l.contains(Networks.instance.tower!.key))) return _say(context, 'This is another tower than the one you made the key for.');
                final answer = await _link.ask(line, secret: true);
                if (answer.contains('Tower is ready.')) {
                  Networks.instance.setup = null;
                  Networks.instance.tower = null;
                }
                if (!context.mounted) return;
                _say(context, answer.isEmpty ? 'No answer from the tower.' : answer.join('\n'));
              })
            else
              _step(context, s.hasOwner, 'Put it on my network', 'Then connect to your own radio, and open Networks', () async {
                String? find(List<String> said, String name) => said.map((l) => RegExp('^$name +([0-9a-f]+)\$').firstMatch(l.trim())?[1]).nonNulls.firstOrNull;
                final said = await _link.ask('id'), key = find(said, 'signing key'), hardware = find(said, 'hardware ID');
                if (!context.mounted) return;
                if (key == null || hardware == null) return _say(context, 'The tower didn\'t answer. Try again.');
                Networks.instance.tower = (key: key, hardware: hardware);
                _say(context, 'Now connect to your own radio, and open Networks in Settings.');
              }),
          _step(context, s.hasOwner, 'Set up this tower', 'Paste the line made by the owner\'s computer. It holds a secret: don\'t send it to anyone.', () async {
            final v = await askText(context, 'Setup line', hint: 'setup ...');
            if (v != null && v.startsWith('setup ') && context.mounted) await runAndShow(context, v);
          }),
          ListTile(leading: const Icon(Icons.person_add), title: const Text('People asking for access'), subtitle: const Text('Check each code with the person'), onTap: () => _go(context, const RequestsScreen())),
          ListTile(leading: const Icon(Icons.hub), title: const Text('Link to another tower'), subtitle: const Text('Type the other tower\'s HaLow address, or "off"'), onTap: () async {
            final v = await askText(context, 'Other tower\'s address');
            if (v != null && v.isNotEmpty && context.mounted) await runAndShow(context, 'uplink $v');
          }),
          ListTile(leading: const Icon(Icons.tag), title: const Text('This tower\'s HaLow address'), onTap: () => runAndShow(context, 'address')),
        ],
        _head(context, 'This device'),
        ListTile(
          leading: const Icon(Icons.swap_horiz),
          title: Text(s.isTower ? 'Turn it into a radio' : 'Turn it into a tower'),
          subtitle: const Text('The same program does both'),
          onTap: () => unawaited(_changeRole(context, !s.isTower)),
        ),
      ];
    },
  );
  /// Tower or radio. The board looks at its own parts first (core/src/parts.cpp) and says what is
  /// missing. Whoever holds it decides.
  static Future<void> _changeRole(BuildContext context, bool tower) async {
    final job = tower ? 'tower' : 'radio';
    List<String> said;
    try {
      said = await _link.ask('role $job check');
    } on BoxProblem catch (e) {
      said = [e.words];
    }
    if (!context.mounted) return;
    final parts = PartLine.all(said);
    // Firmware before 8 doesn't know its parts, and answers how to use the command.
    final old = said.any((l) => l.contains('Use: role tower'));
    if (parts.isEmpty && !old) return _say(context, said.isEmpty ? 'No answer from the radio.' : said.join('\n'));
    final yes = await showModalBottomSheet<bool>(context: context, showDragHandle: true, isScrollControlled: true, builder: (_) => RoleSheet(tower: tower, parts: parts));
    if (yes != true || !context.mounted) return;
    try {
      said = await _link.ask(old ? 'role $job' : 'role $job anyway');
    } on BoxProblem catch (e) {
      said = [e.words];
    }
    if (!context.mounted) return;
    // Only a saved change needs the restart.
    if (!said.any((l) => l.startsWith('Saved.'))) return _say(context, said.isEmpty ? 'No answer from the radio. Nothing changed.' : said.last);
    _say(context, 'It restarts as a $job.');
    await _link.command('restart');
  }

  Widget _step(BuildContext c, bool done, String t, String sub, VoidCallback tap) =>
      ListTile(leading: Icon(done ? Icons.check_circle : Icons.radio_button_unchecked, color: done ? Theme.of(c).colorScheme.primary : null), title: Text(t), subtitle: Text(sub), onTap: tap);
}

/// On a tower: who is asking to join. The keys themselves are made on the owner's computer.
class RequestsScreen extends StatefulWidget {
  const RequestsScreen({super.key});
  @override
  State<RequestsScreen> createState() => _RequestsScreenState();
}

/// Only letters, digits, spaces and a few harmless marks, so a name can't add a command of its own.
String safeInCommand(String name) {
  final s = name.replaceAll(RegExp(r'[^\p{L}\p{N} ._-]', unicode: true), '').trim().replaceFirst(RegExp(r'^[-. ]+'), '');
  return s.isEmpty ? 'member' : s;
}

class _RequestsScreenState extends State<RequestsScreen> {
  List<(String code, String key, String tag, String name)> _open = [];
  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    final said = await _link.ask('requests');
    final form = RegExp(r'^(\S+)  key ([0-9a-f]{64})  tag ([0-9a-f]{32})  "(.*?)"  ');
    if (!mounted) return;
    setState(() => _open = [
      for (final l in said)
        if (form.firstMatch(l) case final m?) (m[1]!, m[2]!, m[3]!, m[4]!),
    ]);
  }

  @override
  Widget build(BuildContext context) => _Live(
    title: 'People asking for access',
    actions: [IconButton(icon: const Icon(Icons.refresh), tooltip: 'Look again', onPressed: _read)],
    children: (context) => [
      _note(context, 'First ask the person to read you their code. If it is not the same, decline. An admin can let them in from their own radio, under Networks. Or copy the command, run it on the owner\'s computer, and paste the line it prints here.'),
      if (_open.isEmpty) _note(context, 'Nobody is waiting.'),
      for (final q in _open)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(q.$4, style: Theme.of(context).textTheme.titleMedium),
                Text('Code ${q.$1}', style: Theme.of(context).textTheme.titleLarge),
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: 'hopcell_admin key owner.txt ${q.$2} ${q.$3} user "${safeInCommand(q.$4)}"'));
                        if (context.mounted) _say(context, 'Copied. Change "user" for another level.');
                      },
                      child: const Text('Copy the command'),
                    ),
                    TextButton(
                      onPressed: () async {
                        final v = await askText(context, 'Paste the "approve" line');
                        if (v == null || !v.startsWith('approve ') || !context.mounted) return;
                        await runAndShow(context, v);
                        await _read();
                      },
                      child: const Text('Paste the approval'),
                    ),
                    TextButton(
                      onPressed: () async {
                        await _link.ask('decline ${q.$1}');
                        await _read();
                      },
                      child: const Text('Decline'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      const Divider(),
      ListTile(leading: const Icon(Icons.block), title: const Text('Paste a ban or removal'), subtitle: const Text('The "notice" line from the owner\'s computer. It spreads to linked towers.'), onTap: () async {
        final v = await askText(context, 'Paste the "notice" line');
        if (v != null && v.startsWith('notice ') && context.mounted) await runAndShow(context, v);
      }),
    ],
  );
}

class ReadyScreen extends StatelessWidget {
  const ReadyScreen({super.key});

  Future<void> _edit(BuildContext context, ReadyMessage m) async {
    final places = <String>{
      'Public',
      for (final c in _radio.channels)
        if (c.number >= firstGroup && c.name.isNotEmpty) c.name,
      for (final c in _radio.contacts) _link.people.containsKey(c.id) ? c.name : 'mesh ${c.name}',
      for (final c in _radio.channels)
        if (c.number < winternetPublic && c.name.isNotEmpty) 'mesh ${c.name}',
    }.toList();
    var to = m.type == 0 ? 'Public' : m.target;
    if (!places.contains(to)) places.add(to);
    final text = TextEditingController(text: m.text);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          scrollable: true,
          title: Text('Message ${m.number}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: to,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Send to'),
                items: [for (final p in places) DropdownMenuItem(value: p, child: Text(p.startsWith('mesh ') ? '${p.substring(5)} (MeshCore)' : p))],
                onChanged: (v) => set(() => to = v ?? to),
              ),
              TextField(controller: text, maxLines: null, decoration: InputDecoration(labelText: 'Text', helperText: '${utf8.encode(text.text).length} of 133'), onChanged: (_) => set(() {})),
            ],
          ),
          actions: [
            if (m.type != 0) TextButton(onPressed: () => Navigator.pop(context, 'message ${m.number} off'), child: const Text('Remove')),
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(
              onPressed: text.text.trim().isEmpty || utf8.encode(text.text.trim()).length > 133 ? null : () => Navigator.pop(context, 'message ${m.number} $to: ${text.text.trim()}'),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !context.mounted) return;
    await runAndShow(context, result);
    await _link.refresh();
  }

  @override
  Widget build(BuildContext context) => _Live(
    title: 'Ready-made messages',
    actions: [IconButton(icon: const Icon(Icons.refresh), tooltip: 'Read from the radio', onPressed: _link.refresh)],
    children: (context) => [
      _note(context, 'Turn the rotary switch or knob to choose one, then press the send button. A switch position sends the message with the same number. They are kept in the radio, so they work without the phone.'),
      for (final m in _link.ready)
        Card(
          child: ListTile(
            leading: CircleAvatar(child: Text('${m.number}')),
            title: Text(m.type == 0 ? 'Empty' : m.text),
            subtitle: m.type == 0 ? null : Text('To ${m.to}${m.type >= 4 ? ' (MeshCore)' : ''}${m.number == (_link.status?.selected ?? -1) + 1 ? ' · selected' : ''}'),
            trailing: m.type == 0 ? null : IconButton(icon: const Icon(Icons.send), tooltip: 'Send now', onPressed: () => runAndShow(context, 'message ${m.number} send')),
            onTap: () => _edit(context, m),
          ),
        ),
    ],
  );
}

class DevicesScreen extends StatelessWidget {
  const DevicesScreen({super.key});

  Future<void> _edit(BuildContext context, WiredPart d) async {
    final n = d.numbers;
    final isSwitch = d.name == 'switch';
    final pins = <int?>[for (var i = 0; i < d.wires.length; i++) i < n.length && (d.option.isEmpty || i < d.wires.length) ? n[i] : null];
    final option = TextEditingController(text: n.length > d.wires.length ? '${n[d.wires.length]}' : '');
    final result = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          title: Text(d.title),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < d.wires.length; i++)
                  DropdownButtonFormField<int?>(
                    initialValue: pins[i],
                    decoration: InputDecoration(labelText: d.wires[i]),
                    items: [const DropdownMenuItem(value: null, child: Text('Not connected')), for (final p in {..._link.freePins, ?pins[i]}) DropdownMenuItem(value: p, child: Text('Pin $p'))],
                    onChanged: (v) => set(() => pins[i] = v),
                  ),
                if (d.option.isNotEmpty) TextField(controller: option, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: _optionName(d.option), hintText: 'Leave empty for the usual value')),
              ],
            ),
          ),
          actions: [
            if (d.current.isNotEmpty) TextButton(onPressed: () => Navigator.pop(context, 'device ${d.name} off'), child: const Text('Remove')),
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
            FilledButton(
              onPressed: (isSwitch ? pins.whereType<int>().length < 2 : pins.contains(null)) ? null : () => Navigator.pop(context, 'device ${d.name} ${pins.whereType<int>().join(' ')} ${option.text.trim()}'.trim()),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !context.mounted) return;
    await runAndShow(context, result);
    await _link.refresh();
  }

  static String _optionName(String o) => switch (o) {
    'divider' => 'Voltage divider x 100 (200 = half)',
    'speed' => 'Speed in baud',
    'message' => 'Ready-made message to send (1 to 16)',
    _ => o,
  };

  @override
  Widget build(BuildContext context) => _Live(
    title: 'Pins and sensors',
    actions: [IconButton(icon: const Icon(Icons.refresh), tooltip: 'Read from the radio', onPressed: _link.refresh)],
    children: (context) => [
      _note(context, 'Choose what you wired to which pin. Buttons and contacts connect the pin to ground. A light or beeper needs its own resistor or transistor. The radio refuses pins that are already used.'),
      for (final d in _link.devices)
        Card(
          child: ListTile(
            title: Text(d.title),
            subtitle: Text(d.current.isEmpty ? 'Not connected' : d.wires.length == 1 ? 'Pin ${d.numbers.first}' : [for (var i = 0; i < d.numbers.length && i < d.wires.length; i++) '${d.wires[i]}: pin ${d.numbers[i]}'].join(', ')),
            trailing: const Icon(Icons.edit),
            onTap: () => _edit(context, d),
          ),
        ),
      const SizedBox(height: 12),
      FilledButton(onPressed: () => _link.command('restart'), child: const Text('Restart the radio to use the changes')),
    ],
  );
}

/// Whether HaLow and LoRa each work right now. A word and a mark, never colour alone.
class RadioLink {
  final String name, words;
  final bool ok;
  const RadioLink(this.name, this.ok, this.words);

  static List<RadioLink> all() {
    final s = _link.status;
    if (!_radio.isOn) return const [];
    if (!_link.isHopCell) return const [RadioLink('HaLow', false, 'this radio has none'), RadioLink('LoRa', true, 'connected')];
    if (s == null) return const [];
    return [
      RadioLink('HaLow', s.transmits && (s.isTower || s.connected), !s.transmits ? 'off' : s.isTower ? 'on' : s.connected ? 'connected' : 'no tower in range'),
      RadioLink('LoRa', s.lora, s.lora ? 'connected' : 'not connected'),
    ];
  }
}

/// The same two, in words, for the Settings tab.
class RadioLinks extends StatelessWidget {
  const RadioLinks({super.key});
  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Wrap(
      spacing: 18,
      runSpacing: 8,
      children: [
        for (final x in RadioLink.all())
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(x.ok ? Icons.check_circle : Icons.cancel_outlined, size: 20, color: x.ok ? l.ok : l.soft),
              const SizedBox(width: 6),
              Text('${x.name}: ${x.words}', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: l.ink)),
            ],
          ),
      ],
    );
  }
}

void showSignal(BuildContext context) => unawaited(showModalBottomSheet<void>(context: context, showDragHandle: true, isScrollControlled: true, builder: (_) => const _SignalSheet()));

/// Five bars, like a phone, with HaLow and LoRa beside them. Green: this radio has a key for the
/// network. Red: it doesn't. Tap it to see why, and what to do.
class SignalPill extends StatelessWidget {
  /// Whether to flash when something is received. Screens that have their own dot say no.
  final bool dot;
  const SignalPill({super.key, this.dot = true});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_link, _radio]),
    builder: (context, _) {
      final l = Look.of(context), s = _link.status;
      final on = _radio.isOn, hop = _link.isHopCell, tower = on && hop && (s?.isTower ?? false), many = !on ? 0 : hop ? _link.bars : _radio.signal.$1;
      final links = RadioLink.all();
      if (on && links.isEmpty) return const SizedBox.shrink();
      final color = !on ? l.soft : !hop || _link.hasKey ? l.ok : l.red;
      final words = !on
          ? 'No radio connected'
          : [if (!tower) '${!hop ? '' : _link.hasKey ? 'Registered, ' : 'Not registered, '}$many of 5 bars from the tower to your radio', for (final x in links) '${x.name} ${x.words}'].join('. ');
      return Tooltip(
        message: words,
        child: Semantics(
          button: true,
          label: words,
          excludeSemantics: true,
          child: Material(
            color: l.card,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => on ? showSignal(context) : findRadio(context),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  child: MediaQuery.withNoTextScaling(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!tower) ...[Bars(many, color: color), const SizedBox(width: 6)],
                        if (!on) ...[Icon(Icons.link_off, size: 20, color: l.red), const SizedBox(width: 6), Text('Connect', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: l.ink))],
                        if (on && hop && !tower) ...[Icon(_link.hasKey ? Icons.check : Icons.close, size: 16, color: color), const SizedBox(width: 8)],
                        if (on)
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final x in links)
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(x.ok ? Icons.check_circle : Icons.cancel_outlined, size: 13, color: x.ok ? l.ok : l.soft),
                                    const SizedBox(width: 4),
                                    Text(x.name, style: TextStyle(fontSize: 13, height: 1.35, fontWeight: x.ok ? FontWeight.w700 : FontWeight.w500, color: x.ok ? l.ink : l.soft)),
                                  ],
                                ),
                            ],
                          ),
                        if (on && dot) ...[const SizedBox(width: 8), DataDot(frames: _radio.frames)],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _SignalSheet extends StatelessWidget {
  const _SignalSheet();

  static (String, String) _why(int r) => switch (r) {
    0 => ('Connected', 'This radio is on the network.'),
    1 => ('The HaLow radio is off', 'Confirm the certification number on the HaLow module.'),
    2 => ('No network chosen', 'Paste the network owner\'s key. The owner or an admin gives it to you.'),
    3 => ('No name yet', 'The admin needs to know who is asking. Set your name.'),
    4 => ('The radio doesn\'t know the time', 'Reconnect the app: it sets the clock.'),
    5 => ('No HopCell tower in range', _link.hasKey ? 'You have a key. The radio connects by itself when a tower is near.' : 'Go closer to a tower to ask for a key.'),
    6 => ('Waiting for an admin', 'Your request was sent. Read your code to an admin, so they know it is you.'),
    7 => ('This radio is banned', 'The owner of that network can undo it. A ban from all joined networks only ends with a vote of the admins.'),
    8 => ('Your key no longer works', 'It expired or was removed. The radio is asking for a new one.'),
    10 => ('The tower has too many requests', 'It tries again by itself. Ask an admin to look at the waiting list.'),
    _ => ('The tower refused this radio', 'Check that you chose the right network and that the time is right.'),
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_link, _radio]),
    builder: (context, _) {
      if (!_link.isHopCell || _link.status?.isTower == true) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_link.isHopCell ? 'HopCell tower' : 'MeshCore radio', style: smallTitle(context)),
                const SizedBox(height: 12),
                const RadioLinks(),
                const SizedBox(height: 12),
                Text(_link.isHopCell ? 'To measure the signal where it stands, use "Test a tower spot" in the Settings tab.' : 'Text goes over LoRa. Voice, data and network keys need a HopCell radio.'),
                if (!_link.isHopCell) ...[
                  const SizedBox(height: 12),
                  Text(_radio.signal.$1 == 0 ? 'Signal between your radio and the nearest repeater: none heard yet' : 'Signal between your radio and the nearest repeater: ${_radio.signal.$1} of 5 (${_radio.signal.$2} dBm), over LoRa.'),
                ],
              ],
            ),
          ),
        );
      }
      final r = _link.registration;
      final why = _why(r);
      final setup = r >= 1 && r <= 3;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_link.hasKey ? 'Registered' : 'Not registered', style: smallTitle(context).copyWith(fontSize: 26, color: _link.hasKey ? Look.of(context).ok : Look.of(context).red)),
              const SizedBox(height: 12),
              Text(why.$1, style: Theme.of(context).textTheme.titleMedium),
              Text(why.$2),
              const SizedBox(height: 12),
              Text(_link.bars == 0
                  ? 'Signal between your radio and the tower: none'
                  : 'Signal between your radio and the tower: ${_link.bars} of 5${_link.rssi == 0 ? '' : ' (${_link.rssi} dBm)'}, ${_link.meterMethod == 2 ? 'over LoRa, the nearest repeater' : 'over HaLow, ${_link.status?.tower ?? ''}'}'),
              const SizedBox(height: 12),
              const RadioLinks(),
              const SizedBox(height: 20),
              if (setup)
                FilledButton(
                  onPressed: () {
                    Navigator.pop(context);
                    _go(context, const AccessScreen());
                  },
                  child: const Text('Fix it'),
                )
              else if (!_link.hasKey && r != 7)
                FilledButton(
                  onPressed: () async {
                    final said = await _link.ask('join');
                    if (!context.mounted) return;
                    if (said.isEmpty) return _say(context, 'No answer from the radio.');
                    await showDialog<void>(
                      context: context,
                      builder: (context) => AlertDialog(
                        title: const Text('Key requested'),
                        content: Text('${said.join('\n')}\n\nThe request reaches the admins through the nearest tower.'),
                        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('OK'))],
                      ),
                    );
                  },
                  child: const Text('Ask for a key'),
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Shown while choosing where a tower goes.
class PlacementScreen extends StatefulWidget {
  const PlacementScreen({super.key});
  @override
  State<PlacementScreen> createState() => _PlacementScreenState();
}

class _PlacementScreenState extends State<PlacementScreen> {
  Timer? _again;
  @override
  void initState() {
    super.initState();
    unawaited(_link.listenAround());
    _again = Timer.periodic(const Duration(seconds: 3), (_) => unawaited(_link.listenAround()));
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  static const _words = ['May not work', 'Weak', 'Good', 'Strong'];

  @override
  Widget build(BuildContext context) => _Live(
    title: 'Test a tower spot',
    children: (context) {
      final s = _link.status;
      return [
        _note(context, 'Stand the device where you want it, with its antennas on, and wait about 20 seconds. Then try another spot. Higher is nearly always better.'),
        _method(context, 1, 'HaLow', 'Other towers', s?.transmits == true
            ? 'No other tower heard here. That is fine for a first tower: it still serves the people around it.'
            : 'HaLow is off. Confirm the module\'s label in Network access first.'),
        _method(context, 2, 'LoRa', 'MeshCore repeaters heard directly', _link.devices.any((d) => d.name == 'lora' && d.current.isNotEmpty)
            ? 'No repeater heard yet. Quiet networks can take a few minutes.'
            : 'No LoRa radio is set up. Add it in Pins and sensors.'),
        _method(context, 3, 'Bluetooth', 'Between this device and your phone', 'Not measured yet.'),
        _note(context, 'The words are rules of thumb. They have not been checked against real radios yet. Looking for other towers pauses while people are connected to this one.'),
      ];
    },
  );

  Widget _method(BuildContext context, int method, String title, String about, String none) {
    final all = _link.heard.where((h) => h.method == method).toList();
    final colors = Theme.of(context).colorScheme;
    final best = all.isEmpty ? null : all.map((h) => h.quality).reduce((a, b) => a > b ? a : b);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
              if (best != null) Text(_words[best], style: Theme.of(context).textTheme.titleMedium?.copyWith(color: best >= 2 ? colors.primary : colors.error)),
            ]),
            Text(about),
            if (all.isEmpty) _note(context, none),
            for (final h in all) ...[
              const SizedBox(height: 12),
              Text(h.name.isNotEmpty ? h.name : method == 2 ? 'Repeater ${h.id}' : 'Tower ${h.id}'),
              const SizedBox(height: 4),
              LinearProgressIndicator(
                minHeight: 10,
                borderRadius: BorderRadius.circular(5),
                value: ((h.rssi + 120) / 80).clamp(0.02, 1.0),
                color: h.quality >= 2 ? colors.primary : colors.error,
              ),
              const SizedBox(height: 4),
              Text('${_words[h.quality]} · ${h.rssi} dBm${h.snr == null ? '' : ' · ${h.snr!.toStringAsFixed(0)} dB above the noise'} · ${h.age < 5 ? 'now' : '${h.age} s ago'}'),
            ],
          ],
        ),
      ),
    );
  }
}

bool _told = false;

/// Says once that a new version is out.
Future<void> tellAboutUpdate(BuildContext context) async {
  if (_told) return;
  _told = true;
  final u = AppUpdate.instance;
  await u.check();
  if (u.newer == null || !context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      duration: const Duration(seconds: 12),
      content: Text('HopCell ${u.newer} is out.'),
      action: SnackBarAction(
        label: 'Update',
        onPressed: () {
          if (context.mounted) _go(context, const UpdatesScreen());
          unawaited(u.install());
        },
      ),
    ),
  );
}

class UpdatesScreen extends StatefulWidget {
  const UpdatesScreen({super.key});
  @override
  State<UpdatesScreen> createState() => _UpdatesScreenState();
}

class _UpdatesScreenState extends State<UpdatesScreen> {
  String _app = '';
  bool _checked = false;
  @override
  void initState() {
    super.initState();
    unawaited(_look());
  }

  Future<void> _look() async {
    final p = await PackageInfo.fromPlatform();
    await AppUpdate.instance.check();
    if (mounted) setState(() { _app = p.version; _checked = true; });
  }

  Future<void> _push() async {
    final f = await openFile();
    if (f == null) return;
    final wrong = await _link.pushUpdate(await f.readAsBytes());
    if (mounted && wrong != null) _say(context, wrong);
  }

  @override
  Widget build(BuildContext context) => _Live(
    title: 'Updates',
    children: (context) {
      final s = _link.status;
      final what = s?.isTower == true ? 'tower' : 'radio';
      return [
        _head(context, 'App'),
        ListenableBuilder(
          listenable: AppUpdate.instance,
          builder: (context, _) {
            final u = AppUpdate.instance;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  leading: const Icon(Icons.phone_android),
                  title: Text('HopCell $_app'),
                  subtitle: Text(u.progress != null
                      ? 'Downloading ${u.newer}, ${(u.progress! * 100).floor()}%'
                      : u.busy
                      ? 'Opening the installer...'
                      : u.newer != null
                      ? 'Version ${u.newer} is out, ${(u.size / 1000000).ceil()} MB'
                      : _checked
                      ? 'No newer version found'
                      : 'Checking...'),
                  trailing: u.newer == null || u.busy ? null : FilledButton(onPressed: () => unawaited(u.install()), child: const Text('Update now')),
                ),
                if (u.busy) LinearProgressIndicator(value: u.progress),
                if (u.wrong != null) _note(context, u.wrong!),
              ],
            );
          },
        ),
        _note(context, 'Android asks before it installs. Your messages stay. This uses your phone\'s own internet. The radio network never does.'),
        _head(context, 'Connected $what'),
        if (s == null) _note(context, 'Connect to a HopCell radio or tower to see its firmware.'),
        if (_radio.atHome) _note(context, 'You use a home radio. Its owner updates it. Your part of it comes with this app.'),
        if (s != null && !_radio.atHome) ...[
          ListTile(leading: const Icon(Icons.memory), title: Text('Firmware ${firmwareName(s.version)}'), subtitle: Text(s.updateReady ? 'A new version is installed. It starts at the next restart.' : s.percent > 0 ? 'Getting a new version: ${s.percent}%' : 'Running')),
          SwitchListTile(
            secondary: const Icon(Icons.autorenew),
            title: const Text('Install updates automatically'),
            subtitle: Text(s.isTower
                ? 'Off: it gets a newer version from another tower, then asks its owner. On: it doesn\'t ask. Only versions signed by the network\'s owner.'
                : 'On: this radio takes a newer version from its tower by itself. Only versions signed by the network\'s owner.'),
            value: s.automatic,
            onChanged: (v) => _link.command(v ? 'updates on' : 'updates off'),
          ),
          if (!s.automatic) ListTile(leading: const Icon(Icons.download), title: const Text('Install the waiting version now'), enabled: s.updateWaiting || s.isTower, onTap: () => runAndShow(context, 'update')),
          _head(context, 'Push an update to this $what'),
          _note(context, 'Pick a firmware file from this phone. "hopcell-update.bin" goes to this device only. A ".hop" file signed by the network\'s owner also spreads to other towers and radios. Stay close: it takes several minutes.'),
          if (_link.updateProgress != null) ...[
            LinearProgressIndicator(value: _link.updateProgress),
            _note(context, '${(_link.updateProgress! * 100).toStringAsFixed(0)}%  ${_link.updateNote}'),
            if (_link.updateProgress! < 1) TextButton(onPressed: _link.stopUpdate, child: const Text('Stop')),
          ] else
            FilledButton.icon(onPressed: _push, icon: const Icon(Icons.upload_file), label: const Text('Choose a file')),
          if (s.updateReady) FilledButton(onPressed: () => _link.command('restart'), child: const Text('Restart now')),
        ],
      ];
    },
  );
}

class CommandScreen extends StatefulWidget {
  const CommandScreen({super.key});
  @override
  State<CommandScreen> createState() => _CommandScreenState();
}

class _CommandScreenState extends State<CommandScreen> {
  final _text = TextEditingController();
  Future<void> _send() async {
    final line = _text.text.trim();
    if (line.isEmpty || (switchesRelay(line) && await itIsYou(line) != true) || !mounted) return;
    unawaited(_link.command(line));
    _text.clear();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _link,
    builder: (context, _) => Scaffold(
      appBar: AppBar(title: const Text('Command line')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                reverse: true,
                padding: const EdgeInsets.all(12),
                children: [for (final l in _link.lines.reversed) SelectableText(l, style: const TextStyle(fontFamily: 'monospace', fontSize: 13))],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: TextField(
                controller: _text,
                autocorrect: false,
                onSubmitted: (_) => _send(),
                decoration: InputDecoration(hintText: 'status', suffixIcon: IconButton(icon: const Icon(Icons.send), tooltip: 'Send', onPressed: _send)),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class ReportScreen extends StatefulWidget {
  const ReportScreen({super.key});
  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  final _what = TextEditingController(), _log = TextEditingController();
  String _about = 'app';

  @override
  void initState() {
    super.initState();
    _about = !_link.isHopCell ? 'app' : _link.status?.isTower == true ? 'tower firmware' : 'radio firmware';
    unawaited(_gather());
  }

  Future<void> _gather() async {
    final p = await PackageInfo.fromPlatform();
    final radio = _link.isHopCell ? await _link.ask('report') : <String>[];
    _log.text = [
      'App ${p.version} (${p.buildNumber}), ${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      '',
      'App log (UTC):',
      ..._link.events,
      if (radio.isNotEmpty) ...['', 'Firmware log:', ...radio],
    ].join('\n');
    if (mounted) setState(() {});
  }

  Future<void> _send() async {
    var log = _log.text;
    // A web address can only be so long. The newest lines matter most.
    if (log.length > 5000) {
      await Clipboard.setData(ClipboardData(text: log));
      log = '(The full log was copied to the clipboard. Paste it here.)\n...\n${log.substring(log.length - 4500)}';
    }
    final body = '**What happened**\n${_what.text.trim()}\n\n**Part**: $_about\n\n**Log**\n```\n${log.replaceAll('```', "'''")}\n```';
    final title = _what.text.trim().split('\n').first;
    await launchUrl(Uri.https('github.com', '/$_repo/issues/new', {'title': '[$_about] ${title.length > 80 ? title.substring(0, 80) : title}', 'body': body}), mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Report a problem')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          DropdownButtonFormField<String>(
            initialValue: _about,
            decoration: const InputDecoration(labelText: 'What is it about?'),
            items: [for (final x in const ['app', 'radio firmware', 'tower firmware']) DropdownMenuItem(value: x, child: Text(x[0].toUpperCase() + x.substring(1)))],
            onChanged: (v) => setState(() => _about = v ?? _about),
          ),
          const SizedBox(height: 12),
          TextField(controller: _what, maxLines: null, minLines: 3, onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: 'What happened, and what did you expect?', alignLabelWithHint: true)),
          _head(context, 'What will be sent'),
          _note(context, 'The logs leave out names, keys, places and messages. Read them, and remove anything you don\'t want to share: GitHub issues are public.'),
          TextField(controller: _log, maxLines: null, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
          const SizedBox(height: 16),
          FilledButton.icon(onPressed: _what.text.trim().isEmpty ? null : _send, icon: const Icon(Icons.open_in_new), label: const Text('Open it in GitHub')),
          _note(context, 'You need a GitHub account. Nothing is sent until you press Submit there.'),
        ],
      ),
    ),
  );
}
