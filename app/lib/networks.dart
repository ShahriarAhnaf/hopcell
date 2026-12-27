// Small networks that join together: your own network, the towers nearby, and what the admins vote about.
// The radio does the work (core/src/joined.cpp). This shows it, and asks the questions.
import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import 'package:share_plus/share_plus.dart';

import 'box_screens.dart';
import 'boxes.dart';
import 'home.dart';
import 'link.dart';
import 'look.dart';
import 'screens.dart';
import 'settings.dart';

final _link = HopCellLink.instance;
final _radio = _link.radio;
final _nets = Networks.instance;

// Firmware 8 has the same pages, but its votes can be faked, and this one no longer counts them.
const netFirmware = 2026122701; // 2026.12.27-1
const halowChannels = {44: '44, 8 MHz wide', 37: '37, 1 MHz wide', 39: '39, 1 MHz wide', 41: '41, 1 MHz wide', 43: '43, 1 MHz wide', 45: '45, 1 MHz wide', 47: '47, 1 MHz wide', 49: '49, 1 MHz wide'};

class NetMember {
  final String id, name, network, code; // a tower has no code
  final String key; // only of towers
  final bool out; // voted out
  const NetMember(this.id, this.name, this.network, {this.code = '', this.key = '', this.out = false});
  bool get tower => code.isEmpty;
}

/// A tower of another network that one of yours hears over HaLow.
class NetSpot {
  final String network, name, key;
  final LatLng? at; // null: its owner didn't say where it is
  final DateTime seen;
  const NetSpot(this.network, this.name, this.key, this.at, this.seen);
}

class NetVote {
  final String id, about, reason, by, mine, subject;
  final int matter, yes, no, voters, needed, state;
  final DateTime ends;
  const NetVote(this.id, this.matter, this.about, this.reason, this.by, this.ends, this.yes, this.no, this.voters, this.needed, this.state, this.mine, this.subject);
  bool get open => state == 0;
}

/// Everything the radio says to "net".
class NetReport {
  bool made = false; // it is on a network at all
  String id = '', name = '';
  bool owner = false;
  int level = 0;
  bool together = false; // joining another network needs a vote of all admins
  final joined = <(String id, String name, bool direct)>[];
  final near = <(String id, String tower, bool joined, String size)>[];
  final spots = <NetSpot>[];
  final asks = <(String id, String name, bool mine)>[];
  final waiting = <(String code, String name, String note)>[];
  final members = <NetMember>[];
  final votes = <NetVote>[];
  (int days, int percent, int least) rules = (5, 80, 50);
  (int seconds, int kb, int hours) limits = (30, 100, 24);
  int channel = 0;
  DateTime? channelFrom;

  bool get admin => owner || level == 5;

  /// The vote about joining with a network, if there is one.
  NetVote? mergeWith(String name) => name.isEmpty ? null : votes.where((v) => v.open && v.matter == 7 && (v.about == 'Join with $name' || v.about.startsWith('Join with $name ('))).firstOrNull;

  NetSpot? spot(String? key) => spots.where((s) => s.key == key).firstOrNull;

  String nameOf(String network) => network == id ? name : joined.where((n) => n.$1 == network).firstOrNull?.$2 ?? 'Another network';

  static DateTime _time(String s) => DateTime.fromMillisecondsSinceEpoch(int.parse(s) * 1000);

  /// Null if part of it is missing.
  static NetReport? read(List<String> lines) {
    final r = NetReport();
    var whole = false;
    for (final line in lines) {
      final w = line.trim().split('|');
      if (w.first != 'net' || w.length < 2) continue;
      try {
        switch (w[1]) {
          case 'none':
            return r;
          case 'me':
            r
              ..made = true
              ..id = w[2]
              ..name = w[3].isEmpty ? 'Your network' : w[3]
              ..owner = w[4] == '1'
              ..level = int.parse(w[6])
              ..together = w[8] == '1';
          case 'with':
            r.joined.add((w[2], w[3], w[4] == '1'));
          case 'near':
            r.near.add((w[2], w[3], w[5] == '1', w[6]));
          case 'spot':
            final at = LatLng(int.parse(w[5]) / 1e6, int.parse(w[6]) / 1e6);
            r.spots.add(NetSpot(w[2], w[3], w[4], at.latitude == 0 && at.longitude == 0 ? null : at, _time(w[7])));
          case 'ask':
            r.asks.add((w[2], w[3], w[4] == 'out'));
          case 'wait':
            r.waiting.add((w[2], w[3], w[4]));
          case 'tower':
            r.members.add(NetMember(w[2], w[3], w[4], out: w[5] == '1', key: w.length > 6 ? w[6] : ''));
          case 'person':
            r.members.add(NetMember(w[2], w[3], w[4], code: w[5]));
          case 'vote':
            r.votes.add(NetVote(w[2], int.parse(w[3]), w[4], w[5], w[6], _time(w[8]), int.parse(w[9]), int.parse(w[10]), int.parse(w[11]), int.parse(w[12]), int.parse(w[13]), w[14], w[15]));
          case 'rules':
            r.rules = (int.parse(w[2]), int.parse(w[3]), int.parse(w[4]));
          case 'limits':
            r.limits = (int.parse(w[2]), int.parse(w[3]), int.parse(w[4]));
          case 'channel':
            r.channel = int.parse(w[2]);
            r.channelFrom = w[3] == '0' ? null : _time(w[3]);
          case 'end':
            whole = r.made;
        }
      } catch (e) {
        _link.event('Networks: ${e.runtimeType}');
      }
    }
    return whole ? r : null;
  }
}

class Networks extends ChangeNotifier {
  Networks._();
  static final Networks instance = Networks._();

  NetReport? now;
  void Function(String text)? onNews;
  Timer? _soon;
  bool _seen = false; // this radio was asked already

  /// A tower on its way into your network. Its setup line holds a secret, so it is never saved.
  ({String key, String hardware})? tower;
  String? setup;

  void made(String line) {
    setup = line;
    notifyListeners();
  }

  bool get works => _radio.isOn && _link.isHopCell && _link.status?.isTower == false && (_link.status?.version ?? 0) >= netFirmware;

  /// The channel that was voted for, also while the app is connected to a tower.
  int get channel => _radio.saved.app['netChannel'] as int? ?? 0;

  void start() {
    _link.onNews = _news;
    _link.removeListener(_look);
    _link.addListener(_look);
  }

  void _look() {
    if (!_radio.isOn) {
      _soon?.cancel();
      _seen = false;
      if (now != null) {
        now = null;
        notifyListeners();
      }
    } else if (works && !_seen) {
      _seen = true;
      _later(6); // after the greeting
    }
  }

  void _later(int seconds) {
    _soon?.cancel();
    _soon = Timer(Duration(seconds: seconds), () => unawaited(read().then((_) {}, onError: (Object _) {})));
  }

  Future<bool> read() async {
    if (!works) return false;
    final r = NetReport.read(await _link.ask('net'));
    if (r == null) return false;
    now = r;
    _link.voiceMost = r.limits.$1;
    _link.fileMost = r.limits.$2 * 1024;
    if (channel != r.channel) {
      _radio.saved.app['netChannel'] = r.channel;
      _radio.saved.changed('app');
    }
    notifyListeners();
    return true;
  }

  /// What happened, newest first.
  List<(DateTime, String)> get news => [for (final n in _radio.saved.app['netNews'] as List? ?? const []) (DateTime.fromMillisecondsSinceEpoch((n as Map)['at'] as int), n['text'] as String)];

  void _news(String text) {
    _radio.saved.app['netNews'] = [
      {'at': DateTime.now().millisecondsSinceEpoch, 'text': text},
      ...(_radio.saved.app['netNews'] as List? ?? const []).take(29),
    ];
    _radio.saved.changed('app');
    onNews?.call(text);
    notifyListeners();
    if (works) _later(2);
  }
}

/// What a tower is to you, and what you can do about it.
({String about, String button, VoidCallback? act}) towerState(BuildContext c, String key, String name) {
  const page = NetworksScreen();
  final own = Boxes.instance.all.where((b) => b.tower && b.id == key && b.owner).firstOrNull;
  if (own != null) return (about: 'Your tower', button: 'Settings', act: () => goTo(c, BoxScreen(own)));
  final r = _nets.now, spot = r?.spot(key);
  final network = spot?.network ?? r?.members.where((m) => m.tower && m.key == key).firstOrNull?.network;
  if (r == null || network == null) return (about: 'A HopCell tower, heard over LoRa. You can ask it to join once one of your towers hears it over HaLow', button: '', act: null);
  if (network == r.id) return (about: 'On your network', button: '', act: null);
  if (r.joined.any((n) => n.$1 == network)) return (about: 'Joined with yours', button: '', act: null);
  final ask = r.asks.where((a) => a.$1 == network).firstOrNull;
  if (ask != null && ask.$3) return (about: 'You asked. Waiting for them', button: '', act: null);
  if (ask != null) return (about: '${ask.$2} asks to join your networks', button: 'Answer', act: () => unawaited(page._asked(c, r, ask)));
  final n = r.near.where((n) => n.$1 == network).firstOrNull;
  final size = n == null || n.$4.isEmpty ? 'Another network' : 'Another network. ${n.$4}';
  if (!(r.owner || r.admin && r.together)) return (about: '$size. The owner of your network can ask it to join', button: '', act: null);
  return (about: size, button: r.together ? 'Start a vote' : 'Ask to join', act: () => unawaited(page._ask(c, r, (network, name, false, n?.$4 ?? ''))));
}

/// One tower with its button, for the map and the contacts.
class TowerPanel extends StatelessWidget {
  final String id, name;
  final DateTime? seen;
  const TowerPanel(this.id, this.name, {super.key, this.seen});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_nets, Boxes.instance, everything()]),
    builder: (context, _) {
      final s = towerState(context, id, name), when = _nets.now?.spot(id)?.seen ?? seen;
      return Panel(children: [
        PanelRow(leading: const HexIcon(Icons.cell_tower, size: 44), title: name, about: when == null ? 'HopCell tower' : 'HopCell tower. Last heard ${shortTime(context, when)}'),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('${s.about}.', style: softText(context, 15.5)),
            if (s.act != null) Padding(padding: const EdgeInsets.only(top: 12), child: FilledButton(onPressed: s.act, child: Text(s.button))),
          ]),
        ),
      ]);
    },
  );
}

void towerSheet(BuildContext context, String key, String name) => unawaited(showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  builder: (_) => SafeArea(child: Padding(padding: const EdgeInsets.only(bottom: 16), child: TowerPanel(key, name, seen: _radio.contact(key)?.lastHeard))),
));

/// The price of a channel other than the one that was voted for. Nothing if this is the one.
String keepsOwn(int channel) => _nets.channel == 0 || _nets.channel == channel ? '' : ' The joined networks voted for channel ${_nets.channel}. On another one, a tower has no HaLow links to theirs.';

// --- Asking the radio ---

/// Android's fingerprint or PIN first. What it says is shown, and the page is read again.
Future<bool> _order(BuildContext c, String why, String line) async {
  if (!await _isYou(c, why) || !c.mounted) return false;
  await runAndShow(c, line);
  await _nets.read();
  return true;
}

Future<bool> _isYou(BuildContext c, String why) async {
  final you = await itIsYou(why);
  if (you == null && c.mounted) say(c, 'Set a screen lock on this phone first. Without one, anyone who picks it up could act for you.');
  return you == true;
}

Future<String?> _reason(BuildContext c, String title) async {
  final v = await askText(c, title, hint: 'Your reason', max: 60, button: 'Next');
  if (v == null || !c.mounted) return null;
  if (v.isEmpty || utf8.encode(v).length > 60) {
    say(c, v.isEmpty ? 'Give a reason.' : 'That reason is too long.');
    return null;
  }
  return v.replaceAll('\n', ' ');
}

Future<T?> _choose<T>(BuildContext c, String title, Map<T, String> all, {String? about}) => showModalBottomSheet<T>(
  context: c,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (s) => SafeArea(
    child: ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(s).height * .8),
      child: ListView(shrinkWrap: true, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text(title, style: smallTitle(s))),
        if (about != null) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text(about, style: softText(s, 15.5))),
        for (final e in all.entries) ListTile(title: Text(e.value), onTap: () => Navigator.pop(s, e.key)),
      ]),
    ),
  ),
);

Widget _words(BuildContext c, String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 12), child: Text(s, style: softText(c, 15.5)));
Widget _head(BuildContext c, String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 22, 16, 8), child: Text(s, style: smallTitle(c)));

/// How long until a vote ends, in words.
String timeLeft(DateTime ends, DateTime now) {
  final d = ends.difference(now);
  if (d.isNegative) return 'ending now';
  final (n, what) = d.inHours >= 48 ? (d.inDays, 'day') : d.inMinutes >= 120 ? (d.inHours, 'hour') : (d.inMinutes + 1, 'minute');
  return '$n $what${n == 1 ? '' : 's'} left';
}

/// One page of it. It reads the radio again when it opens.
class _NetPage extends StatefulWidget {
  final String title;
  final List<Widget> Function(BuildContext, NetReport) children;
  const _NetPage(this.title, this.children);
  @override
  State<_NetPage> createState() => _NetPageState();
}

class _NetPageState extends State<_NetPage> {
  bool _busy = false, _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_read()));
  }

  Future<void> _read() async {
    if (_busy || !_nets.works || !mounted) return;
    setState(() => _busy = true);
    var ok = false;
    try {
      ok = await _nets.read();
    } catch (_) {
      // It disconnected.
    }
    if (mounted) setState(() { _busy = false; _failed = !ok; });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_nets, everything()]),
    builder: (context, _) {
      final now = _nets.now;
      return Scaffold(
        appBar: AppBar(title: Text(widget.title), actions: [IconButton(tooltip: 'Look again', onPressed: _nets.works && !_busy ? () => unawaited(_read()) : null, icon: const Icon(Icons.refresh))]),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              if (_busy) const LinearProgressIndicator(),
              if (!_nets.works) _words(context, _radio.isOn && _link.status?.isTower == true ? 'You are connected to a tower. Connect to your own radio: it holds the key of your network.' : 'Connect your HopCell radio first. It needs firmware ${firmwareName(netFirmware)} or newer.')
              else if (now == null) _words(context, _failed ? 'The radio didn\'t answer. Try again.' : 'Asking the radio...')
              else ...widget.children(context, now),
            ],
          ),
        ),
      );
    },
  );
}

// --- The pages ---

class NetworksScreen extends StatelessWidget {
  const NetworksScreen({super.key});

  Future<void> _make(BuildContext c, NetReport r) async {
    if (_radio.myName.isEmpty) return say(c, 'Give your radio a name first, under Settings.');
    if (r.made && !await sure(c, 'Make your own network?', 'This radio leaves the network that it is on now. You can join the two later, if its owner agrees.', 'Make my own')) return;
    if (!c.mounted) return;
    final name = await askText(c, 'Name of your network', max: 24, button: 'Make it');
    if (name == null || name.isEmpty || !c.mounted) return;
    if (await _order(c, 'Make your own network', 'network new ${name.replaceAll('\n', ' ')}') && c.mounted && _nets.now?.owner == true) await _backup(c, first: true);
  }

  Future<void> _backup(BuildContext c, {bool first = false}) async {
    if (!await sure(c, first ? 'Keep a copy of its key' : 'Back up your network?', 'If this radio breaks or gets lost, only this file can bring your network back. Whoever has the file owns your network, so keep it where nobody else can read it.', 'Make the file') || !c.mounted) return;
    if (!await _isYou(c, 'Make a copy of your network\'s key')) return;
    final w = (await _link.ask('network backup', secret: true)).where((l) => l.startsWith('backup|')).firstOrNull?.split('|');
    if (w == null || w.length < 5) {
      if (c.mounted) say(c, 'The radio didn\'t give it. Try again.');
      return;
    }
    await SharePlus.instance.share(ShareParams(files: [XFile.fromData(utf8.encode('${w[1]}\n${w[2]}\n${w[3]}\n${w[4]}\n'), mimeType: 'text/plain')], fileNameOverrides: ['HopCell network key.txt']));
  }

  Future<void> _restore(BuildContext c, NetReport r) async {
    if (!await sure(c, 'Bring a network back?', 'Choose the file that you saved when you made it.${r.made ? ' This radio leaves the network that it is on now.' : ''}', 'Choose the file')) return;
    String line;
    try {
      final f = await openFile();
      if (f == null) return;
      if (await f.length() > 1000) throw const FormatException();
      line = restoreLine(await f.readAsString())!;
    } catch (_) {
      if (c.mounted) say(c, 'That is not a copy of a network\'s key.');
      return;
    }
    if (!c.mounted || !await _isYou(c, 'Bring your network back')) return;
    final said = await _link.ask(line, secret: true);
    await _nets.read();
    if (c.mounted) say(c, said.any((l) => l.startsWith('network|made|')) ? 'Your network is back on this radio.' : said.firstOrNull ?? 'The radio didn\'t answer.');
  }

  /// The public key: what others type to choose this network. An admin still has to let them in.
  Future<void> _invite(BuildContext c) async {
    final line = (await _link.ask('owner')).where((l) => RegExp(r'^owner [0-9a-f]{64}$').hasMatch(l.trim())).firstOrNull?.trim();
    if (!c.mounted) return;
    if (line == null) return say(c, 'The radio didn\'t answer. Try again.');
    final copy = await showDialog<bool>(
      context: c,
      builder: (d) => AlertDialog(
        title: const Text('Let someone join'),
        content: SingleChildScrollView(child: Text('Send them this. They paste it under Settings > Network access > Choose the network, and go near a tower. Then you see them here and let them in.\n\nIt isn\'t secret.\n\n$line')),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Close')), FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Copy'))],
      ),
    );
    if (copy != true) return;
    await Clipboard.setData(ClipboardData(text: line));
    if (c.mounted) say(c, 'Copied.');
  }

  Future<void> _addTower(BuildContext c) async {
    final t = _nets.tower!;
    final name = await askText(c, 'Name of this tower', max: 24, button: 'Next');
    if (name == null || name.isEmpty || !c.mounted || !await _isYou(c, 'Put $name on your network')) return;
    final line = (await _link.ask('network tower ${t.key} ${t.hardware} ${name.replaceAll('\n', ' ')}', secret: true)).where((l) => l.startsWith('setup ')).firstOrNull;
    if (line != null) _nets.made(line);
    if (c.mounted) say(c, line == null ? 'The radio didn\'t make its key. Try again.' : 'Ready. Now connect to the tower again, and open Network access there.');
  }

  Future<void> _letIn(BuildContext c, NetReport r, (String, String, String) q) async {
    final level = await _choose<int>(c, 'Let ${q.$2} in?', {
      1: 'Yes, as a user',
      for (var i = 2; i <= (r.owner ? 5 : 4); i++) i: 'Yes, as ${levelNames[i].toLowerCase()}',
      0: 'No',
    }, about: 'Code: ${q.$1}\nAsk them to read you their code. If theirs is another one, it is not them.${q.$3.isEmpty ? '' : '\nThey wrote: ${q.$3}'}');
    if (level != null && c.mounted) await _order(c, level == 0 ? 'Refuse ${q.$2}' : 'Let ${q.$2} in', level == 0 ? 'network decline ${q.$1}' : 'network allow ${q.$1} $level');
  }

  Future<void> _asked(BuildContext c, NetReport r, (String, String, bool) a) async {
    if (a.$3) return say(c, 'They have to agree. You will be told.');
    if (r.together) {
      final v = r.mergeWith(a.$2);
      if (v != null) return goTo(c, VoteScreen(v.id));
      if (await sure(c, 'Vote about ${a.$2}?', 'Three or more networks are joined, so all admins decide together. This starts the vote, with your yes.', 'Start the vote') && c.mounted) await _order(c, 'Start a vote', 'net accept ${a.$1}');
      return;
    }
    if (!r.owner) return say(c, 'The owner of your network answers this one.');
    final yes = await _choose<bool>(c, 'Join with ${a.$2}?', {true: 'Yes, join our networks', false: 'No'}, about: 'Everyone on both networks can then write to each other, and your towers pass on each other\'s messages. You keep your own key, and you can end it at any time.');
    if (yes != null && c.mounted) await _order(c, yes ? 'Join with ${a.$2}' : 'Refuse ${a.$2}', 'net ${yes ? 'accept' : 'refuse'} ${a.$1}');
  }

  Future<void> _ask(BuildContext c, NetReport r, (String, String, bool, String) n) async {
    final size = n.$4.isEmpty ? '' : 'Theirs has ${n.$4}. ';
    if (r.together) {
      if (await sure(c, 'Vote about joining them?', '${size}Three or more networks are joined here, so all admins decide together. This starts the vote, with your yes. If it passes, your owner\'s radio asks them.', 'Start the vote') && c.mounted) await _order(c, 'Start a vote', 'net ask ${n.$1}');
      return;
    }
    if (await sure(c, 'Ask to join?', '${size}You ask the owner of ${n.$2} to join your networks. If three or more networks are joined there, all their admins vote. Nothing changes until they agree.', 'Ask') && c.mounted) await _order(c, 'Ask the owner of ${n.$2}', 'net ask ${n.$1}');
  }

  Future<void> _leave(BuildContext c) async {
    if (await sure(c, 'Leave the joined networks?', 'It ends every link of your own network at once, without a vote. Your towers and people stay yours. To join again, the others have to agree again.', 'Leave') && c.mounted) await _order(c, 'Leave the joined networks', 'net leave');
  }

  @override
  Widget build(BuildContext context) => _NetPage('Networks', (c, r) {
    final l = Look.of(c), admin = r.admin, open = r.votes.where((v) => v.open).toList(), over = r.votes.where((v) => !v.open).toList();
    final near = r.near.where((n) => !n.$3 && !r.asks.any((a) => a.$1 == n.$1)).toList();
    Widget row(IconData i, String t, String about, VoidCallback? f) => PanelRow(leading: Icon(i, color: l.ink), title: t, about: about, trailing: f == null ? null : Icon(Icons.chevron_right, color: l.soft), onTap: f);
    Widget member(NetVote v) => row(Icons.how_to_vote_outlined, v.about, voteWords(v), () => goTo(c, VoteScreen(v.id)));
    return [
      if (!r.made) _words(c, 'This radio isn\'t on a network. Make your own, or ask someone for the key of theirs under Network access.'),
      if (r.made)
        Panel(children: [
          row(Icons.hub_outlined, r.name, r.owner ? 'Your own network' : 'You are on it as ${r.level == 0 ? 'nobody yet' : levelNames[r.level.clamp(0, 5)].toLowerCase()}', () => goTo(c, NetworkScreen(r.id))),
          if (admin) row(Icons.person_add_alt, 'Let someone join', 'What to send them', () => unawaited(_invite(c))),
          if (r.owner) row(Icons.save_outlined, 'Back up its key', 'Without a copy, a lost radio is a lost network', () => unawaited(_backup(c))),
        ]),
      if (!r.owner) ...[
        const SizedBox(height: 14),
        Panel(children: [
          row(Icons.add_circle_outline, 'Make your own network', 'You choose who and which towers are on it', () => unawaited(_make(c, r))),
          row(Icons.settings_backup_restore, 'Bring my network back', 'From the file with its key', () => unawaited(_restore(c, r))),
        ]),
      ],
      if (r.owner && _nets.tower != null) ...[
        _head(c, 'New tower'),
        Panel(children: [row(Icons.cell_tower, _nets.setup == null ? 'Put it on your network' : 'Its key is ready', _nets.setup == null ? 'The tower you just looked at' : 'Connect to the tower, and open Network access', () => unawaited(_addTower(c)))]),
      ],
      if (r.owner && _nets.tower == null) _words(c, 'To add a tower: connect to it, open Network access, and choose "Put it on my network".'),
      if (admin && r.waiting.isNotEmpty) ...[
        _head(c, 'People who ask to join'),
        Panel(children: [for (final q in r.waiting) row(Icons.person_add_alt, q.$2, 'Code ${q.$1}', () => unawaited(_letIn(c, r, q)))]),
      ],
      if (r.asks.isNotEmpty) ...[
        _head(c, 'Networks that ask to join'),
        Panel(children: [for (final a in r.asks) row(a.$3 ? Icons.outgoing_mail : Icons.handshake_outlined, a.$3 ? 'You asked ${r.near.where((n) => n.$1 == a.$1).firstOrNull?.$2 ?? 'a network'}' : a.$2, a.$3 ? 'Waiting for them' : r.mergeWith(a.$2) != null ? 'The admins are voting. Tap to see it' : r.together ? 'All admins decide. Tap to start the vote' : r.owner ? 'Tap to answer' : 'Waiting for your owner', () => unawaited(_asked(c, r, a)))]),
      ],
      if (open.isNotEmpty) ...[_head(c, 'Votes'), Panel(children: [for (final v in open) member(v)])],
      if ((r.owner || admin && r.together) && near.isNotEmpty) ...[
        _head(c, 'Towers of others nearby'),
        Panel(children: [for (final n in near) row(Icons.cell_tower, n.$2, '${n.$4.isEmpty ? '' : '${n.$4}. '}${r.together ? 'Tap to start a vote' : 'Tap to ask its owner'}', () => unawaited(_ask(c, r, n)))]),
      ],
      if (r.joined.isNotEmpty) ...[
        _head(c, 'Joined with yours'),
        Panel(children: [for (final n in r.joined) row(Icons.hub_outlined, n.$2, n.$3 ? 'Agreed with you' : 'Through another network', () => goTo(c, NetworkScreen(n.$1)))]),
        _head(c, 'What everyone shares'),
        Panel(children: [
          row(Icons.graphic_eq, 'HaLow channel', r.channel == 0 ? 'No vote yet: every tower has its own' : '${halowChannels[r.channel] ?? r.channel}${r.channelFrom != null && r.channelFrom!.isAfter(DateTime.now()) ? ', from ${shortTime(c, r.channelFrom!)}' : ''}', admin ? () => unawaited(_newChannel(c)) : null),
          row(Icons.balance, 'Limits', 'Voice ${r.limits.$1} s, files ${r.limits.$2 == 0 ? 'off' : '${r.limits.$2} KB'}, kept ${r.limits.$3} h', admin ? () => unawaited(_newLimits(c, r)) : null),
          row(Icons.rule, 'Voting rules', '${r.rules.$1} ${r.rules.$1 == 1 ? 'day' : 'days'}, ${r.rules.$2}% to decide, ${r.rules.$3}% must vote', admin ? () => unawaited(_newRules(c, r)) : null),
        ]),
        if (admin) _words(c, 'Tap one to start a vote about it. Every admin has one vote.'),
        if (r.owner) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 0), child: OutlinedButton(onPressed: () => unawaited(_leave(c)), child: const Text('Leave the joined networks'))),
      ],
      if (over.isNotEmpty) ...[_head(c, 'Decided'), Panel(children: [for (final v in over) member(v)])],
      if (_nets.news.isNotEmpty) ...[_head(c, 'News'), Panel(children: [for (final (at, text) in _nets.news.take(10)) PanelRow(title: text, about: shortTime(c, at), onTap: () => unawaited(showDialog<void>(context: c, builder: (d) => AlertDialog(content: Text(text), actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Close'))]))))])],
    ];
  });

  Future<void> _start(BuildContext c, String what) async {
    if (!c.mounted) return;
    final why = await _reason(c, 'Why? Every admin sees it');
    if (why != null && c.mounted) await _order(c, 'Start a vote', 'net vote $what $why');
  }

  Future<void> _newChannel(BuildContext c) async {
    final n = await _choose(c, 'Vote for a HaLow channel', halowChannels, about: 'If most agree, all towers move together, an hour after the vote. An owner can keep their own channel, but then loses the HaLow links to the others.');
    if (n != null && c.mounted) await _start(c, 'channel $n');
  }

  Future<void> _newLimits(BuildContext c, NetReport r) async {
    final s = await _choose(c, 'Longest voice message', {for (final n in const [5, 10, 15, 20, 30]) n: '$n seconds${n == r.limits.$1 ? ' (now)' : ''}'});
    if (s == null || !c.mounted) return;
    final k = await _choose(c, 'Largest file', {for (final n in const [0, 10, 25, 50, 100]) n: '${n == 0 ? 'No files' : '$n KB'}${n == r.limits.$2 ? ' (now)' : ''}'});
    if (k == null || !c.mounted) return;
    final h = await _choose(c, 'How long towers keep messages', {for (final n in const [1, 3, 6, 12, 24]) n: '$n ${n == 1 ? 'hour' : 'hours'}${n == r.limits.$3 ? ' (now)' : ''}'});
    if (h != null && c.mounted) await _start(c, 'limits $s $k $h');
  }

  Future<void> _newRules(BuildContext c, NetReport r) async {
    final d = await _choose(c, 'How long a vote stays open', {for (final n in const [1, 2, 3, 5, 7, 14, 30]) n: '$n ${n == 1 ? 'day' : 'days'}${n == r.rules.$1 ? ' (now)' : ''}'});
    if (d == null || !c.mounted) return;
    final p = await _choose(c, 'How many must agree', {for (final n in const [51, 60, 67, 75, 80, 90, 100]) n: '$n%${n == r.rules.$2 ? ' (now)' : ''}'});
    if (p == null || !c.mounted) return;
    final m = await _choose(c, 'How many must vote', {for (final n in const [50, 60, 75, 100]) n: 'At least $n% of the admins${n == r.rules.$3 ? ' (now)' : ''}'});
    if (m != null && c.mounted) await _start(c, 'rules $d $p $m');
  }
}

/// The command that puts a saved key back on a radio, or null if the file is something else.
String? restoreLine(String file) {
  final w = file.trim().split(RegExp(r'\r?\n')).map((x) => x.trim()).toList();
  if (w.length < 3 || w[0] != 'winternet-owner-1' || !RegExp(r'^[0-9a-f]{128}$').hasMatch(w[1]) || !RegExp(r'^[0-9a-f]{64}$').hasMatch(w[2])) return null;
  // The file of the computer program has no name in it.
  final name = w.length > 3 ? w[3] : '';
  return 'network restore ${w[0]} ${w[1]} ${w[2]} ${name.isEmpty ? 'My network' : name}';
}

String voteWords(NetVote v) => switch (v.state) {
  1 => 'Decided: yes',
  2 => 'Decided: no',
  _ => '${v.yes} yes, ${v.no} no, ${timeLeft(v.ends, DateTime.now())}${v.mine == 'can' ? '. Your vote is missing' : ''}',
};

/// The towers and people of one network.
class NetworkScreen extends StatelessWidget {
  final String id;
  const NetworkScreen(this.id, {super.key});

  Future<void> _tap(BuildContext c, NetReport r, NetMember m) async {
    final own = m.network == r.id, others = r.joined.isNotEmpty;
    if (!r.admin) return;
    if (own && m.tower && !r.owner) return;
    if (own || !m.tower && !m.out) {
      final what = await _choose(c, m.name, {
        if (own) 'remove': m.tower ? 'Take it off my network' : 'Remove from my network',
        'ban': m.tower ? 'Ban: this device can\'t come back' : 'Ban from our own towers, now',
        if (!m.tower && others) 'everywhere': 'Ban from the whole network, by a vote',
        if (own && !m.tower) 'revoke': 'No more emergency voice',
        if (own && !m.tower) 'restore-voice': 'Allow emergency voice again',
      }, about: m.tower ? 'One of your own towers.' : own ? 'Someone on your own network.${others ? ' A ban from our own towers needs no vote. A ban from the towers of all joined networks does.' : ''}' : 'On ${r.nameOf(m.network)}. A ban from our own towers needs no vote. A ban from the towers of all joined networks does.');
      if (what == null || !c.mounted) return;
      if (what == 'everywhere') return _vote(c, 'ban', m);
      final why = await _reason(c, 'Why?');
      if (why != null && c.mounted) await _order(c, '${what == 'ban' ? 'Ban' : what == 'remove' ? 'Remove' : 'Change'} ${m.name}', 'network $what ${m.id} $why');
      return;
    }
    final what = await _choose(c, m.name, {
      if (m.out) 'back': 'Start a vote to let ${m.tower ? 'it' : 'them'} back in' else 'tower': 'Start a vote to remove this tower',
    }, about: 'On ${r.nameOf(m.network)}. ${m.tower ? 'Only the admins together can remove it. Its own owner is told, but has no vote.' : 'All admins together decide.'}');
    if (what != null && c.mounted) await _vote(c, what, m);
  }

  Future<void> _vote(BuildContext c, String what, NetMember m) => _voteAbout(c, what, m.id, m.name);

  Future<void> _backIn(BuildContext c) async {
    final said = await _link.ask('network banned'); // ends with "banned|end", also when there is nobody
    if (said.isEmpty) {
      if (c.mounted) say(c, 'The radio didn\'t answer. Try again.');
      return;
    }
    final out = {for (final l in said) if (l.trim().split('|') case ['banned', final id, final name]) id: name};
    if (!c.mounted) return;
    if (out.isEmpty) return say(c, 'This radio hasn\'t banned anyone.');
    final id = await _choose(c, 'Let someone back in', out);
    if (id != null && c.mounted) await _order(c, 'Let ${out[id]} back in', 'network unban $id Allowed back');
  }

  Future<void> _end(BuildContext c, String name) async {
    if (!await sure(c, 'End it with $name?', 'Your towers stop passing on each other\'s messages. Networks that you only reach through them are gone too.', 'End it') || !c.mounted) return;
    if (await _order(c, 'End it with $name', 'net end $id') && c.mounted && !(_nets.now?.joined.any((n) => n.$1 == id) ?? true)) Navigator.pop(c);
  }

  @override
  Widget build(BuildContext context) => _NetPage(_nets.now?.nameOf(id) ?? 'Network', (c, r) {
    final l = Look.of(c), own = id == r.id, direct = r.joined.any((n) => n.$1 == id && n.$3);
    final towers = r.members.where((m) => m.network == id && m.tower).toList(), people = r.members.where((m) => m.network == id && !m.tower).toList();
    bool may(NetMember m) => own && m.tower ? r.owner : r.admin;
    Widget row(NetMember m) => PanelRow(
      leading: Icon(m.tower ? Icons.cell_tower : Icons.person_outline, color: m.out ? l.red : l.ink),
      title: m.name,
      about: m.out ? 'Voted out' : m.code.isEmpty ? '' : 'Code ${m.code}',
      trailing: may(m) ? Icon(Icons.more_vert, color: l.soft) : null,
      onTap: may(m) ? () => unawaited(_tap(c, r, m)) : null,
    );
    return [
      _head(c, 'Towers'),
      towers.isEmpty ? _words(c, 'None heard yet.') : Panel(children: [for (final m in towers) row(m)]),
      _head(c, 'People'),
      people.isEmpty ? _words(c, 'Nobody heard yet.') : Panel(children: [for (final m in people) row(m)]),
      if (r.owner) Padding(padding: const EdgeInsets.fromLTRB(16, 20, 16, 0), child: OutlinedButton(onPressed: () => unawaited(_backIn(c)), child: const Text('Let someone back in'))),
      if (!own && direct && r.owner) Padding(padding: const EdgeInsets.fromLTRB(16, 20, 16, 0), child: OutlinedButton(onPressed: () => unawaited(_end(c, r.nameOf(id))), child: const Text('End our link'))),
    ];
  });
}

Future<void> _voteAbout(BuildContext c, String what, String id, String name) async {
  final why = await _reason(c, 'Why? Every admin sees it');
  if (why != null && c.mounted) await _order(c, 'Start a vote about $name', 'net vote $what $id $why');
}

/// One vote: what it is about, how it stands, and your own answer.
class VoteScreen extends StatelessWidget {
  final String id;
  const VoteScreen(this.id, {super.key});

  @override
  Widget build(BuildContext context) => _NetPage('Vote', (c, r) {
    final v = r.votes.where((v) => v.id == id).firstOrNull;
    if (v == null) return [_words(c, 'This vote is over.')];
    Future<void> vote(String s) => _order(c, 'Vote $s', 'net $s ${v.id}');
    return [
      Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 4), child: Text(v.about, style: smallTitle(c))),
      if (v.reason.isNotEmpty) _words(c, 'Why: ${v.reason}'),
      _words(c, 'Started by ${v.by}'),
      Panel(children: [
        PanelRow(title: '${v.yes} yes, ${v.no} no', about: 'Of ${v.voters} ${v.voters == 1 ? 'admin who may' : 'admins who may'} vote'),
        PanelRow(title: v.open ? timeLeft(v.ends, DateTime.now()) : voteWords(v), about: v.open ? 'At least ${v.needed} must vote, or nothing changes' : ''),
      ]),
      if (v.open && v.mine == 'can')
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
          child: Row(children: [
            Expanded(child: FilledButton(onPressed: () => unawaited(vote('yes')), child: const Text('Yes'))),
            const SizedBox(width: 12),
            Expanded(child: OutlinedButton(onPressed: () => unawaited(vote('no')), child: const Text('No'))),
          ]),
        ),
      if (v.state == 1 && (v.matter == 1 || v.matter == 2) && r.admin)
        Padding(padding: const EdgeInsets.fromLTRB(16, 20, 16, 0), child: OutlinedButton(onPressed: () => unawaited(_voteAbout(c, 'back', v.subject, 'letting back in')), child: const Text('Start a vote to undo it'))),
      if (v.mine == 'yes' || v.mine == 'no') _words(c, 'You voted ${v.mine}.'),
      if (v.open && v.mine == 'none') _words(c, r.admin ? 'You have no vote on this one. It is about you or your own tower, or you became an admin after it started.' : 'Only admins vote.'),
    ];
  });
}
