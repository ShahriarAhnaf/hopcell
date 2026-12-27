// Staying safe: an SOS that keeps saying where you are, "I'm OK", and an alarm when someone doesn't check in.
import 'dart:async';

import 'package:flutter/material.dart';

import 'channels.dart';
import 'chat.dart';
import 'look.dart';
import 'place.dart';
import 'places.dart';
import 'radio/frames.dart';
import 'radio/radio.dart';
import 'radio/saved.dart';
import 'settings.dart';

final _radio = MeshRadio.instance;

Future<bool> _write(String id, String text) async {
  final person = _radio.contact(id), group = _radio.channels.where((c) => c.id == id).firstOrNull;
  if (person == null && group == null) return false;
  try {
    person != null ? await _radio.write(person, text) : await _radio.writeTo(group!, text);
    return true;
  } catch (_) {
    return false;
  }
}

// --- After an SOS: the place, again and again, until it is over ---

class SosFollow extends ChangeNotifier {
  SosFollow._();
  static final SosFollow instance = SosFollow._();

  /// Often enough to be found, and seldom enough to leave room for the answers.
  static const every = Duration(minutes: 5), longest = Duration(hours: 24);
  Timer? _clock;
  DateTime _said = DateTime(1970);
  bool _busy = false;

  Map<Object?, Object?>? get _now => _radio.saved.app['sos'] as Map?;
  List<String> get to => [for (final x in _now?['to'] as List? ?? const []) '$x'];
  bool get isOn => _now != null;

  void _keep(Map<String, Object?>? now) {
    now == null ? _radio.saved.app.remove('sos') : _radio.saved.app['sos'] = now;
    _radio.saved.changed('app');
    notifyListeners();
  }

  /// The app was closed and opened again during an SOS.
  void start() {
    if (isOn) unawaited(_go());
  }

  Future<void> begin(Iterable<String> ids) async {
    final all = {...to, ...ids}.toList();
    if (all.isEmpty) return;
    _keep({'to': all, 'since': DateTime.now().millisecondsSinceEpoch});
    _said = DateTime.now(); // the SOS itself says the first place
    await _go();
  }

  Future<void> _go() async {
    _clock ??= Timer.periodic(const Duration(seconds: 20), (_) => unawaited(look(DateTime.now())));
    await PhoneGps.instance.follow('sos', 60);
  }

  Future<void> look(DateTime now) async {
    final since = _now?['since'];
    if (since is! int || _busy) return;
    if (now.difference(DateTime.fromMillisecondsSinceEpoch(since)) > longest) return _end();
    if (!_radio.isOn || now.difference(_said) < every) return;
    final p = PhoneGps.instance.last;
    if (p == null || !p.fresh) return;
    _busy = true;
    _said = now;
    for (final id in to) {
      await _write(id, '$sosUpdate I am at ${p.words}.');
    }
    _busy = false;
  }

  void _end() {
    _clock?.cancel();
    _clock = null;
    PhoneGps.instance.leave('sos');
    _keep(null);
  }

  @visibleForTesting
  void forget() => _end();

  /// Whether everyone who got the SOS was told that it is over.
  Future<bool> cancel() async {
    final ids = to;
    var all = true;
    for (final id in ids) {
      // A channel that was left, or a contact that was removed, can't be told any more. It must not keep the SOS on.
      if (_radio.isOn && _radio.contact(id) == null && !_radio.channels.any((c) => c.id == id)) continue;
      if (!await _write(id, sosOver)) all = false;
    }
    if (all) _end();
    return all;
  }
}

class SosOverButton extends StatelessWidget {
  final String id;
  const SosOverButton(this.id, {super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: SosFollow.instance,
    builder: (context, _) => !SosFollow.instance.to.contains(id)
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(children: [
              Text('Your SOS is on. It says where you are every 5 minutes.', textAlign: TextAlign.center, style: softText(context, 15)),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () async {
                    if (!await sure(context, 'Are you safe?', 'Everyone who got your SOS is told that it is over.', 'I am safe')) return;
                    final ok = await SosFollow.instance.cancel();
                    if (!ok && context.mounted) say(context, 'That was not sent, so your SOS is still on. Check the connection to your radio.');
                  },
                  child: const Text('I am safe: end the SOS'),
                ),
              ),
            ]),
          ),
  );
}

// --- I'm OK, and checking in later ---

const okStart = 'I\'m OK.';
const checkInOver = 'Check-in cancelled.';
String checkInText(Duration time) => 'Check-in: I will say I\'m OK within ${time.inMinutes} min.';
Duration? readCheckIn(String text) {
  final m = RegExp(r"^Check-in: I will say I'm OK within (\d{1,4}) min\.$").firstMatch(text);
  return m == null ? null : Duration(minutes: int.parse(m[1]!));
}

String okText(Place? p) => p != null && p.fresh ? '$okStart I am at ${p.words}.' : okStart;

/// Someone said they would check in, and hasn't yet.
class CheckIn {
  final String id; // the conversation
  final Message said;
  final DateTime by;
  const CheckIn(this.id, this.said, this.by);
}

class CheckIns extends ChangeNotifier {
  CheckIns._();
  static final CheckIns instance = CheckIns._();

  static const grace = Duration(minutes: 10); // a message can take a while to arrive
  void Function(String id, String title, String text, {required bool alarm})? onNews;
  Timer? _clock;

  void start() => _clock ??= Timer.periodic(const Duration(seconds: 30), (_) => look(DateTime.now()));

  /// Everyone who still has to, me too.
  /// [only]: one conversation.
  List<CheckIn> open({String? only, DateTime? at}) {
    final out = <CheckIn>[];
    // By time, not by number: in a busy channel hundreds of messages can come after it. It counts for at most
    // 24 hours and another 24 after that, and a message can be two days old when it arrives.
    final since = (at ?? DateTime.now()).subtract(const Duration(hours: 96));
    for (final e in _radio.saved.conversations.entries) {
      if (only != null && e.key != only) continue;
      final done = <String>{};
      for (final m in e.value.messages.reversed.takeWhile((m) => m.at.isAfter(since))) {
        final who = m.mine ? '' : m.who;
        if (m.command || done.contains('${m.mine}$who')) continue;
        final time = readCheckIn(m.text);
        if (time != null) out.add(CheckIn(e.key, m, m.at.add(time)));
        if (time != null || m.text.startsWith(okStart) || m.text == checkInOver) done.add('${m.mine}$who');
      }
    }
    return out;
  }

  CheckIn? mine(String id) => open(only: id).where((c) => c.said.mine && c.said.state != Sent.failed && DateTime.now().difference(c.by) < const Duration(hours: 24)).firstOrNull;

  void look(DateTime now) {
    final told = [for (final x in _radio.saved.app['checkIns'] as List? ?? const []) '$x'], before = told.length;
    for (final c in open(at: now)) {
      if (c.said.mine && c.said.state == Sent.failed) continue;
      if (now.difference(c.by) > const Duration(hours: 24)) continue; // the app was off all day
      final key = '${c.id} ${c.said.stamp} ${c.said.who}';
      final late = c.said.mine ? now.isAfter(c.by.subtract(grace)) : now.isAfter(c.by.add(grace));
      if (!late || told.contains(key)) continue;
      told.add(key);
      c.said.mine
          ? onNews?.call(c.id, 'Time to check in', 'Open the conversation and press "I\'m OK".', alarm: false)
          : onNews?.call(c.id, '${c.said.who} did not check in', 'They said they would by now. Try to reach them. If you can\'t, get help.', alarm: true);
    }
    if (told.length == before) return;
    _radio.saved.app['checkIns'] = told.length > 100 ? told.sublist(told.length - 100) : told;
    _radio.saved.changed('app');
  }
}

Future<void> sayOk(BuildContext context, String id) async {
  final sent = await _write(id, okText(await knownPlace()));
  if (context.mounted) say(context, sent ? 'Sent.' : 'That was not sent. Check the connection to your radio.');
}

/// In the menu of a person or channel.
List<Widget> safetyItems(BuildContext context, BuildContext sheet, {Contact? person, Channel? group}) {
  final id = person?.id ?? group!.id, name = person?.name ?? channelName(group!);
  return [
    ListTile(
      enabled: _radio.isOn,
      leading: const Icon(Icons.check_circle_outline),
      title: const Text('Say "I\'m OK"'),
      onTap: () {
        Navigator.pop(sheet);
        unawaited(sayOk(context, id));
      },
    ),
    ListTile(
      enabled: _radio.isOn,
      leading: const Icon(Icons.timer_outlined),
      title: const Text('Check in later'),
      onTap: () {
        Navigator.pop(sheet);
        unawaited(_choose(context, id, name));
      },
    ),
  ];
}

Future<void> _choose(BuildContext context, String id, String name) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) => SafeArea(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Check in with $name', style: smallTitle(sheet)),
          Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 8), child: Text('If you don\'t press "I\'m OK" in time, their HopCell app sounds an alarm. Their phone must be on and connected to their radio.', textAlign: TextAlign.center, style: softText(sheet))),
          for (final (words, minutes) in const [('Within 1 hour', 60), ('Within 2 hours', 120), ('Within 4 hours', 240), ('Within 8 hours', 480), ('Within 24 hours', 1440)])
            ListTile(
              leading: const Icon(Icons.schedule),
              title: Text(words),
              onTap: () async {
                Navigator.pop(sheet);
                final sent = await _write(id, checkInText(Duration(minutes: minutes)));
                if (context.mounted) say(context, sent ? 'Sent. Your phone reminds you 10 minutes before.' : 'That was not sent. Check the connection to your radio.');
              },
            ),
        ],
      ),
    ),
  ),
);

/// Above the message box, while I still have to check in here.
class CheckInBar extends StatelessWidget {
  final String id;
  const CheckInBar(this.id, {super.key});
  @override
  Widget build(BuildContext context) {
    final c = CheckIns.instance.mine(id);
    if (c == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
      child: Wrap(spacing: 10, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('Check in by ${shortTime(context, c.by)}', style: smallTitle(context).copyWith(fontSize: 17)),
        FilledButton(onPressed: () => unawaited(sayOk(context, id)), child: const Text('I\'m OK')),
        TextButton(onPressed: () => unawaited(_write(id, checkInOver)), child: const Text('Cancel it')),
      ]),
    );
  }
}

// --- Shared lists ---

class SharedList {
  final String name;
  final Map<String, bool> items = {}; // and whether it is done
  SharedList(this.name);
}

final _change = RegExp(r'^List ([^:]{1,30}): (\+|done|not done|remove) (.+)$');

/// The lists in a conversation, made again from its messages, so everyone sees the same.
List<SharedList> listsIn(Iterable<Message> messages) {
  final out = <String, SharedList>{};
  for (final m in [...messages]..sort((a, b) => a.stamp.compareTo(b.stamp))) {
    if (m.command || m.state == Sent.failed) continue;
    final x = _change.firstMatch(m.text);
    if (x == null) continue;
    final name = x[1]!.trim(), key = name.toLowerCase(), how = x[2]!;
    final list = how == '+' ? out[key] ??= SharedList(name) : out[key];
    if (list == null) continue;
    for (final one in x[3]!.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty)) {
      final same = list.items.keys.where((k) => k.toLowerCase() == one.toLowerCase()).firstOrNull;
      if (how == '+' && same == null) list.items[one] = false;
      if (how == 'done' && same != null) list.items[same] = true;
      if (how == 'not done' && same != null) list.items[same] = false;
      if (how == 'remove' && same != null) list.items.remove(same);
    }
    if (list.items.isEmpty) out.remove(key);
  }
  return out.values.toList();
}

/// The messages that add these things: as few as fit.
List<String> addTexts(String name, List<String> items, int most) {
  final out = <String>[];
  for (final i in items) {
    final longer = out.isEmpty ? '' : '${out.last}, $i';
    longer.isNotEmpty && bytesOf(longer) <= most ? out.last = longer : out.add('List $name: + $i');
  }
  return out;
}

class ListsScreen extends StatelessWidget {
  final Contact? person;
  final Channel? group;
  const ListsScreen({super.key, this.person, this.group});

  String get _id => person?.id ?? group!.id;
  int get _most => group != null && !ofHopCell(group!) ? mostOverLora : MeshRadio.maxText;

  Future<void> _send(BuildContext context, String text) async {
    if (!await _write(_id, text) && context.mounted) say(context, 'That was not sent. Check the connection to your radio.');
  }

  Future<void> _add(BuildContext context, String? to) async {
    final name = TextEditingController(text: to), items = TextEditingController();
    final yes = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(to == null ? 'New list' : 'Add to $to'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          if (to == null) TextField(controller: name, autofocus: true, maxLength: 24, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(hintText: 'Name, like Supplies')),
          TextField(controller: items, autofocus: to != null, minLines: 2, maxLines: 6, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(hintText: 'One thing on each line')),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Add'))],
      ),
    );
    final n = name.text.replaceAll(':', ' ').trim(), all = items.text.split(RegExp('[\n,]')).map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (yes != true || !context.mounted) return;
    if (n.isEmpty || all.isEmpty) return say(context, 'It needs a name and at least one thing.');
    final texts = addTexts(n, all, _most);
    if (texts.any((s) => bytesOf(s) > _most)) return say(context, 'One of those is too long.');
    if (texts.length > 5) return say(context, 'That is too much at once. Add it in parts.');
    for (final s in texts) {
      if (context.mounted) await _send(context, s);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _radio,
    builder: (context, _) {
      final all = listsIn(_radio.saved.conversations[_id]?.messages ?? const []), on = _radio.isOn;
      return Scaffold(
        appBar: AppBar(title: const Text('Shared lists')),
        floatingActionButton: on ? FloatingActionButton.extended(onPressed: () => unawaited(_add(context, null)), icon: const Icon(Icons.add), label: const Text('New list')) : null,
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 96),
            children: [
              Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 8), child: Text('With ${person?.name ?? channelName(group!)}. Every change is a short message, so everyone here sees the same list.', style: softText(context, 15.5))),
              for (final x in all) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 0),
                  child: Row(children: [
                    Expanded(child: Text('${x.name}, ${x.items.values.where((v) => v).length} of ${x.items.length} done', style: smallTitle(context))),
                    IconButton(tooltip: 'Add to ${x.name}', icon: const Icon(Icons.add), onPressed: on ? () => unawaited(_add(context, x.name)) : null),
                  ]),
                ),
                for (final e in x.items.entries)
                  CheckboxListTile(
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(e.key),
                    value: e.value,
                    onChanged: on ? (v) => unawaited(_send(context, 'List ${x.name}: ${v == true ? 'done' : 'not done'} ${e.key}')) : null,
                    secondary: IconButton(tooltip: 'Remove ${e.key}', icon: const Icon(Icons.close), onPressed: on ? () => unawaited(_send(context, 'List ${x.name}: remove ${e.key}')) : null),
                  ),
              ],
            ],
          ),
        ),
      );
    },
  );
}
