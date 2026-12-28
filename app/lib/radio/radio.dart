// The connected radio: its people, channels, messages and settings.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../places.dart';
import 'frames.dart';
import 'home.dart';
import 'pipe.dart';
import 'reactions.dart';
import 'saved.dart';

enum LinkState { off, connecting, on }

class RadioRefused implements Exception {
  final int code;
  RadioRefused(this.code);
  @override
  String toString() => switch (code) {
    1 => 'This radio can\'t do that.',
    2 => 'The radio doesn\'t know it.',
    3 => 'The radio is full.',
    4 => 'The radio can\'t do that right now.',
    6 => 'The radio refused that value.',
    _ => 'The radio refused it.',
  };
}

/// What a channel tells you about.
enum Alerts { all, mentions, muted }

/// Which radio to go back to.
class LastRadio {
  final String way, address, name; // way: bluetooth, usb, network or home
  const LastRadio(this.way, this.address, this.name);
}

class MeshRadio extends ChangeNotifier {
  MeshRadio._();
  static final MeshRadio instance = MeshRadio._();
  static const maxText = 133; // bytes, as MeshCore's protocol says

  final Saved saved = Saved();
  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  Stream<Uint8List> get frames => _frames.stream;

  LinkState state = LinkState.off;
  bool get isOn => state == LinkState.on;
  LastRadio? last;

  /// Through a home radio (home.dart): then the radio here is this phone itself, with no pins, battery or label.
  bool get atHome => isOn && last?.way == 'home';
  SelfInfo? self;
  AboutRadio? about;
  int? millivolts;
  final Map<String, Contact> _contacts = {};
  final Map<String, Contact> heard = {}; // heard, but not kept by the radio
  List<Channel> channels = [];
  bool loading = false; // still reading contacts and channels
  void Function(String what)? onEvent; // for bug reports: never names, keys or messages
  void Function(String conversation, String who, String text)? onMessage;
  void Function(String conversation)? onRead;
  void Function(Contact c)? onNew; // heard for the first time ever
  void Function(int percent)? onLowBattery;

  List<Contact> get contacts => _contacts.values.toList();
  Contact? contact(String id) => _contacts[id];
  Contact? withKey(List<int> start) {
    final s = hex(start);
    return _contacts.values.where((c) => c.id.startsWith(s)).firstOrNull;
  }

  Uint8List? get myKey => self?.key ?? _savedKey;
  Uint8List? _savedKey;
  String get myName => self?.name ?? (saved.app['myName'] as String? ?? '');
  bool get hasPlace => self != null && (self!.lat != 0 || self!.lon != 0);

  // --- Starting ---

  Future<void> load() async {
    saved.onProblem = (s) => onEvent?.call(s);
    await saved.load();
    final a = saved.app;
    try {
      if (a['way'] != null) last = LastRadio(a['way'] as String, a['address'] as String, a['name'] as String);
      if (a['myKey'] != null) _savedKey = unhex(a['myKey'] as String);
      for (final c in a['contacts'] as List? ?? const []) {
        final x = Contact.load(c as Map<String, dynamic>);
        _contacts[x.id] = x;
      }
      channels = [for (final c in a['channels'] as List? ?? const []) Channel((c as Map)['number'] as int, c['name'] as String, unhex(c['secret'] as String))];
    } catch (e) {
      onEvent?.call('Saved contacts are damaged');
    }
    saved.conversations.keys.toList().forEach(foldReactions);
    notifyListeners();
  }

  void _keep() {
    saved.app.addAll({
      if (last != null) ...{'way': last!.way, 'address': last!.address, 'name': last!.name},
      if (self != null) ...{'myKey': hex(self!.key), 'myName': self!.name},
      'contacts': [for (final c in _contacts.values) c.saved],
      'channels': [for (final c in channels) {'number': c.number, 'name': c.name, 'secret': hex(c.secret)}],
    });
    saved.changed('app');
  }

  bool choice(String name, {bool usually = true}) => saved.app[name] as bool? ?? usually;
  void choose(String name, bool v) {
    saved.app[name] = v;
    saved.changed('app');
    notifyListeners();
  }

  Alerts alerts(String channel) => Alerts.values.asNameMap()[(saved.app['alerts'] as Map?)?[channel]] ?? Alerts.all;
  /// Whether an SOS in this channel rings, apart from how the channel itself is set.
  bool sosRings(String id) => !(saved.app['quietSos'] as List? ?? const []).contains(id);
  void setSos(String id, bool rings) {
    saved.app['quietSos'] = [for (final x in saved.app['quietSos'] as List? ?? const []) if (x != id) x, if (!rings) id];
    saved.changed('app');
    notifyListeners();
  }

  void setAlerts(String channel, Alerts how) {
    saved.app['alerts'] = <String, dynamic>{...?(saved.app['alerts'] as Map?)?.cast<String, dynamic>(), channel: how.name}..removeWhere((_, v) => v == Alerts.all.name);
    saved.changed('app');
    notifyListeners();
  }

  // --- Connecting ---

  Pipe? _pipe;
  int _try = 0; // a newer try, or a disconnect, makes older ones stop
  Timer? _again, _batteryClock;
  int _failures = 0;

  static Future<Pipe> _pipeTo(LastRadio r) => switch (r.way) {
    'usb' => UsbPipe.open(r.address),
    'network' => NetworkPipe.open(r.address.substring(0, r.address.lastIndexOf(':')), int.parse(r.address.substring(r.address.lastIndexOf(':') + 1))),
    'home' => HomePipe.open(r.address, r.name),
    _ => BluetoothPipe.open(r.address),
  };

  /// Connects, and from then on comes back by itself when the connection drops.
  Future<void> connect(LastRadio r) async {
    await disconnect();
    await _connect(r);
  }

  Future<void> _connect(LastRadio r) async {
    final me = ++_try;
    state = LinkState.connecting;
    notifyListeners();
    Pipe? pipe;
    try {
      pipe = await _pipeTo(r).timeout(const Duration(seconds: 75));
      if (me != _try) return await pipe.close();
      await start(pipe, r);
    } catch (e) {
      onEvent?.call('Not connected over ${r.way}: ${e.runtimeType}${e is PhoneRefused ? ' ${e.code}' : ''}');
      if (_pipe == pipe) _pipe = null;
      try {
        await pipe?.close();
        if (pipe == null && r.way == 'bluetooth' && me == _try) await BluetoothPipe.giveUp();
      } catch (_) {}
      if (me == _try) {
        state = LinkState.off;
        notifyListeners();
      }
      rethrow;
    }
  }

  /// Goes back to the last radio, for as long as it takes.
  void reconnect() {
    final r = last;
    if (r == null || state != LinkState.off || saved.app['stay'] == true) return;
    _again?.cancel();
    unawaited(_connect(r).then((_) => _failures = 0, onError: (Object _) {
      _failures++;
      if (state == LinkState.off && saved.app['stay'] != true) _again = Timer(Duration(seconds: _failures < 6 ? 5 : 30), reconnect);
    }));
  }

  /// [stay]: the person asked for it, so don't connect again by itself.
  Future<void> disconnect({bool stay = false}) async {
    _again?.cancel();
    _batteryClock?.cancel();
    _try++;
    if (stay) choose('stay', true);
    final p = _pipe;
    _pipe = null;
    if (_question case (_, _, final answer) when !answer.isCompleted) answer.completeError(RadioRefused(0));
    _question = null;
    _asking = null;
    if (p == null && state == LinkState.connecting) unawaited(BluetoothPipe.giveUp().catchError((Object _) {}));
    if (state != LinkState.off) {
      state = LinkState.off;
      notifyListeners();
    }
    try {
      await p?.close();
    } catch (_) {}
  }

  /// Says hello over a new connection and reads everything the radio knows.
  Future<void> start(Pipe pipe, LastRadio r) async {
    final me = _try;
    _pipe = pipe;
    _turn = _sending = Future.value();
    _draining = _knowsAll = false;
    _heardAt.clear();
    pipe.frames.listen(_take);
    unawaited(pipe.ended.then((_) {
      if (_pipe != pipe) return;
      _pipe = null;
      _batteryClock?.cancel();
      state = LinkState.off;
      loading = false;
      onEvent?.call('The connection ended');
      notifyListeners();
      reconnect();
    }));
    about = AboutRadio.read(await ask([22, 3], {13}));
    self = SelfInfo.read(await ask([1, 0, 0, 0, 0, 0, 0, 0, ...utf8.encode('HopCell')], {5}));
    if (me != _try || _pipe != pipe) throw RadioRefused(0);
    if (_savedKey != null && !listEquals(_savedKey, self!.key)) {
      // Another radio: it has its own people and channels. The conversations stay on the phone.
      _contacts.clear();
      heard.clear();
      channels = [];
    }
    _savedKey = self!.key;
    last = r;
    saved.app['stay'] = false;
    state = LinkState.on;
    loading = true;
    _keep();
    notifyListeners();
    unawaited(_readAll(pipe));
  }

  Future<void> _readAll(Pipe pipe) async {
    try {
      await _try2(() => ask([6, ...le32(DateTime.now().millisecondsSinceEpoch ~/ 1000)], {0}));
      await readContacts();
      await readChannels();
      _knowsAll = true;
      await _drain();
      await _readBattery();
    } catch (e) {
      onEvent?.call('Reading the radio stopped: ${e.runtimeType}');
    } finally {
      if (_pipe == pipe) {
        _batteryClock?.cancel();
        _batteryClock = Timer.periodic(const Duration(minutes: 2), (_) => unawaited(_readBattery().catchError((Object _) {})));
        loading = false;
        _knowsAll = true;
        notifyListeners();
      }
    }
  }

  static Future<void> _try2(Future<void> Function() f) async {
    try {
      await f();
    } on RadioRefused catch (_) {}
  }

  Future<void> _readBattery() => _try2(() async {
    millivolts = FrameReader(await ask([20], {12})).u16();
    _checkBattery(millivolts!);
    notifyListeners();
  });

  final Set<int> _warned = {};
  int _lowReadings = 0;

  /// Tells once at 25% and once at 10%, after two low readings: sending makes the voltage dip.
  void _checkBattery(int mv) {
    if (mv < 2000) return; // this radio has no battery to measure
    final percent = ((mv - 3000) / 12).round().clamp(0, 100); // one lithium cell, 3.0 to 4.2 V
    _warned.removeWhere((at) => percent > at + 5);
    final now = [25, 10].where((at) => percent <= at && !_warned.contains(at)).toList();
    if (now.isEmpty) {
      _lowReadings = 0;
    } else if (++_lowReadings >= 2) {
      _lowReadings = 0;
      _warned.addAll(now);
      onLowBattery?.call(percent);
    }
  }

  /// Someone new is told about once, even if the radio forgets them.
  void _meet(Contact c) {
    if (loading) return;
    final met = (saved.app['met'] as List? ?? const []).cast<String>();
    if (met.contains(c.id)) return;
    saved.app['met'] = [...met.skip(met.length > 5000 ? 1000 : 0), c.id];
    saved.changed('app');
    onNew?.call(c);
  }

  Future<void> readContacts() async {
    final found = <String, Contact>{};
    final sub = frames.listen((f) {
      if (f[0] == 3) {
        final c = Contact.read(f);
        found[c.id] = c;
      }
    });
    try {
      await ask([4], {4}, wait: const Duration(seconds: 60));
    } finally {
      unawaited(sub.cancel());
    }
    _contacts
      ..clear()
      ..addAll(found);
    heard.removeWhere((id, _) => found.containsKey(id));
    saved.app['met'] = {...(saved.app['met'] as List? ?? const []).cast<String>(), ...found.keys}.toList();
    _keep();
    notifyListeners();
  }

  /// Reads the channels again, after a command changed them.
  Future<void> readChannels() async {
    final found = <Channel>[];
    for (var i = 0; i < (about?.channels ?? 0); i++) {
      try {
        final c = Channel.read(await ask([31, i], {18}));
        if (!c.isEmpty) found.add(c);
      } on RadioRefused catch (_) {
        break; // it has no more
      }
    }
    channels = found;
    _keep();
    notifyListeners();
  }

  // --- Asking ---

  Future<void> _sending = Future.value(), _turn = Future.value();

  Future<void> send(List<int> frame) {
    final p = _pipe;
    if (p == null) return Future.error(RadioRefused(0));
    final sent = _sending.then((_) => p.send(Uint8List.fromList(frame)));
    _sending = sent.catchError((Object _) {});
    return sent;
  }

  Future<void> hurry(bool yes) async {
    try {
      await _pipe?.hurry(yes);
    } catch (_) {}
  }

  /// Sends a command and waits for one of the answers it can have. One at a time, as the protocol asks.
  Future<Uint8List> ask(List<int> frame, Set<int> answers, {Duration wait = const Duration(seconds: 8)}) {
    final pipe = _pipe;
    final turn = _turn.then((_) async {
      if (pipe == null || _pipe != pipe) throw RadioRefused(0);
      final answer = Completer<Uint8List>();
      final sub = _frames.stream.listen((f) {
        if (!answer.isCompleted && (f[0] == 1 || answers.contains(f[0]))) answer.complete(f);
      });
      try {
        await send(frame);
        final f = await answer.future.timeout(wait);
        if (f[0] == 1 && !answers.contains(1)) throw RadioRefused(f.length > 1 ? f[1] : 0);
        return f;
      } finally {
        unawaited(sub.cancel());
      }
    });
    _turn = turn.then((_) {}, onError: (Object _) {});
    return turn;
  }

  Future<void> order(List<int> frame) => ask(frame, {0});

  // --- What comes in ---

  void _take(Uint8List f) {
    if (f.isEmpty) return;
    try {
      switch (f[0]) {
        case 0x80 || 0x81: // heard again, or a new route to it
          unawaited(_refresh(f.sublist(1, 33)));
        case 0x8A:
          final c = Contact.read(f);
          if (!_contacts.containsKey(c.id)) {
            heard[c.id] = c;
            _meet(c);
          }
          unawaited(_refresh(c.key)); // the radio may have kept it already
          notifyListeners();
        case 0x8F:
          _contacts.remove(hex(f.sublist(1, 33)));
          _keep();
          notifyListeners();
        case 0x88 when f.length > 2: // a packet it heard, and how well
          final r = FrameReader(f);
          final snr = r.i8() / 4, rssi = r.i8(), tower = towerHeard(f.sublist(3));
          if (tower != null) _hear(tower, snr, rssi);
        case 0x82:
          _delivered(FrameReader(f).u32());
        case 0x83 when _knowsAll: // before that, they wait: [_readAll] takes them
          unawaited(_drain().catchError((Object _) {}));
      }
    } catch (e) {
      onEvent?.call('Bad frame ${f[0]}: ${e.runtimeType}');
    }
    _frames.add(f);
  }

  /// Each LoRa repeater it heard itself, as it was the last time.
  final Map<int, (DateTime at, double snr, int rssi)> _heardAt = {};

  void _hear(int tower, double snr, int rssi) {
    _heardAt[tower] = (DateTime.now(), snr, rssi);
    notifyListeners();
  }

  /// Five bars for the nearest LoRa repeater, on the same scale as HopCell's own: the strongest of
  /// those it heard within two minutes of the latest one. 0: it heard none in half an hour.
  (int bars, int rssi) get signal {
    final now = DateTime.now();
    _heardAt.removeWhere((_, x) => now.difference(x.$1) > const Duration(minutes: 30));
    if (_heardAt.isEmpty) return (0, 0);
    final last = _heardAt.values.map((x) => x.$1).reduce((a, b) => b.isAfter(a) ? b : a);
    final best = _heardAt.values.where((x) => last.difference(x.$1) <= const Duration(minutes: 2)).reduce((a, b) => b.$2 > a.$2 ? b : a), snr = best.$2;
    return (snr >= 8 ? 5 : snr >= 4 ? 4 : snr >= 0 ? 3 : snr >= -4 ? 2 : 1, best.$3);
  }

  Future<void> _refresh(Uint8List key) async {
    try {
      final c = Contact.read(await ask([30, ...key], {3}));
      if (!_contacts.containsKey(c.id)) _meet(c);
      _contacts[c.id] = c;
      heard.remove(c.id);
      _keep();
      notifyListeners();
    } catch (_) {} // not one of the radio's contacts
  }

  bool _draining = false, _more = false;

  /// Its contacts and channels were read. A message that is taken earlier can't be put where it belongs, and
  /// the radio gives each one only once.
  bool _knowsAll = false;

  /// Takes every message that waits in the radio.
  Future<void> _drain() async {
    _more = true;
    if (_draining) return;
    _draining = true;
    try {
      while (_more) {
        _more = false;
        while (true) {
          final f = await ask([10], {7, 8, 10, 16, 17, 27});
          if (f[0] == 10) break;
          if (f[0] == 27) continue; // data for another kind of app
          try {
            _arrived(AirText.read(f));
          } catch (e) {
            onEvent?.call('Bad message: ${e.runtimeType}');
          }
        }
      }
    } finally {
      _draining = false;
    }
  }

  void _arrived(AirText t) {
    final String id, who;
    var text = t.text;
    if (t.channel != null) {
      final c = channels.where((c) => c.number == t.channel).firstOrNull;
      if (c == null) return;
      id = c.id;
      final colon = text.indexOf(': ');
      who = colon > 0 ? text.substring(0, colon) : '';
      if (colon > 0) text = text.substring(colon + 2);
    } else {
      final c = withKey(t.from);
      id = c?.id ?? hex(t.from);
      who = t.author.isNotEmpty ? withKey(t.author)?.name ?? 'Someone' : c?.name ?? 'Someone';
    }
    final here = saved.of(id), command = t.type == 1;
    if (command && RegExp(r'^\d\d\|').hasMatch(text)) {
      final q = _question;
      if (q != null && q.$1 == id && text.startsWith(q.$2) && !q.$3.isCompleted) q.$3.complete(text.substring(3));
      return; // an answer to the app, not to something the person typed
    }
    if (here.messages.reversed.take(60).any((m) => !m.mine && m.stamp == t.stamp && m.text == text && m.who == who)) return;
    final now = DateTime.now(), sent = DateTime.fromMillisecondsSinceEpoch(t.stamp * 1000);
    // The other radio's clock can be wrong. A held message can really be a day old.
    final right = sent.isBefore(now) && now.difference(sent) < const Duration(hours: 48);
    // Along a known route nobody counts the hops, so it is the length of the route to them.
    final route = t.channel == null ? withKey(t.from)?.hops : null;
    final hops = t.hops != null ? hopsInWords(t.hops!) : route != null ? 'About ${hopsInWords(route)}' : 'Hops not known';
    final message = Message(mine: false, who: who, text: text, at: right ? sent : now, stamp: t.stamp, command: command, hops: hops);
    if (_react(id, message)) {
      saved.changed(id);
      return notifyListeners();
    }
    final before = _liveBefore(here, message);
    if (before != null) {
      // Where they are now takes the place of where they were, without another notification.
      if (before.stamp >= t.stamp) return;
      here.messages
        ..remove(before)
        ..add(message);
      saved.changed(id);
      return notifyListeners();
    }
    here.messages.add(message);
    if (!command && _open != id) {
      here.unread++;
      onMessage?.call(id, who, text);
    }
    saved.changed(id);
    notifyListeners();
  }

  /// The last place the same person shared here, if that is still going on.
  static Message? _liveBefore(Conversation here, Message m) {
    if (m.command) return null;
    if (m.text.startsWith(sosUpdate)) return here.messages.reversed.take(200).where((x) => x.mine == m.mine && x.who == m.who && x.text.startsWith(sosUpdate)).firstOrNull;
    if (!isLive(m.text)) return null;
    for (final x in here.messages.reversed.take(200)) {
      final l = x.mine == m.mine && x.who == m.who && !x.command ? readLive(x.text) : null;
      if (l != null) return x.at.add(l.$3 + const Duration(minutes: 5)).isAfter(m.at) ? x : null;
    }
    return null;
  }

  /// Puts a reaction on the message it is about. False: it isn't one, or that message isn't here.
  bool _react(String id, Message r) {
    final reaction = r.command ? null : Reaction.read(r.text);
    if (reaction == null) return false;
    final two = !(id.startsWith('c') && id.length == 33) && contact(id)?.kind != Kind.room; // only two people: theirs are about mine
    for (final m in saved.of(id).messages.reversed.take(500)) {
      if (m.command || identical(m, r) || (two && m.mine == r.mine) || !reaction.isFor(m.stamp, two ? null : m.who, m.text)) continue;
      final who = m.reactions[reaction.emoji] ??= [];
      if (!who.contains(r.who)) who.add(r.who);
      return true;
    }
    return false;
  }

  /// Puts an emoji on someone's message, and tells the others.
  Future<void> react(String id, Message m, String emoji) async {
    final who = m.reactions[emoji] ?? const <String>[];
    if (who.contains(myName)) return;
    final c = contact(id), group = channels.where((x) => x.id == id).firstOrNull;
    final text = Reaction.write(emoji, m.stamp, group != null || c?.kind == Kind.room ? m.who : null, m.text);
    if (group != null) {
      await ask([3, 0, group.number, ...le32(_stamp()), ...utf8.encode(text)], {0, 6});
    } else if (c != null) {
      await ask([2, 0, 0, ...le32(_stamp()), ...c.key.sublist(0, 6), ...utf8.encode(text)], {6});
    } else {
      throw RadioRefused(2);
    }
    m.reactions[emoji] = [...who, myName];
    saved.changed(id);
    notifyListeners();
  }

  /// The same for reactions that were kept as messages.
  void foldReactions(String id) {
    final here = saved.of(id), done = [for (final m in here.messages) if (_react(id, m)) m];
    if (done.isEmpty) return;
    here.messages.removeWhere(done.contains);
    saved.changed(id);
  }

  // --- Conversations ---

  String? _open;

  /// The conversation on screen. Its messages count as read, and make no notification.
  String? get open => _open;
  set open(String? id) {
    _open = id;
    if (id != null) read(id);
  }

  void read(String id) {
    final c = saved.conversations[id];
    if (c == null || c.unread == 0) return;
    c.unread = 0;
    onRead?.call(id);
    saved.changed(id);
    notifyListeners();
  }

  int unread(String id) => saved.conversations[id]?.unread ?? 0;

  void delete(String id, Message m) {
    saved.of(id).messages.remove(m);
    saved.changed(id);
    notifyListeners();
  }

  int _lastStamp = 0;
  int _stamp() {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return _lastStamp = now > _lastStamp ? now : _lastStamp + 1;
  }

  final Map<int, Completer<void>> _acks = {};

  void _delivered(int ack) {
    _acks[ack]?.complete();
    _acks.remove(ack);
    for (final e in saved.conversations.entries) {
      for (final m in e.value.messages.reversed.take(200)) {
        if (!m.mine || m.ack != ack || ack == 0) continue;
        m.state = Sent.delivered;
        saved.changed(e.key);
        notifyListeners();
        return;
      }
    }
  }

  void _mark(String id, Message m, Sent s) {
    m.state = s;
    saved.changed(id);
    notifyListeners();
  }

  Message _mine(String id, String text, {bool command = false}) {
    final m = Message(mine: true, who: myName, text: text, at: DateTime.now(), stamp: _stamp(), command: command, state: Sent.waiting);
    final here = saved.of(id);
    here.messages
      ..remove(_liveBefore(here, m))
      ..add(m);
    saved.changed(id);
    notifyListeners();
    return m;
  }

  /// Sends a text and keeps trying until the other radio has it. Returns once the radio took it.
  Future<void> write(Contact c, String text) async {
    final m = _mine(c.id, text), done = Completer<void>();
    unawaited(_deliver(c, m, done));
    await done.future;
  }

  Future<void> _deliver(Contact c, Message m, Completer<void> taken) async {
    try {
      for (var attempt = 0; attempt < 3; attempt++) {
        if (attempt == 2 && c.routeLength != Contact.noRoute) await _try2(() => order([13, ...c.key])); // the known way doesn't work: look for another
        final f = FrameReader(await ask([2, 0, attempt, ...le32(m.stamp), ...c.key.sublist(0, 6), ...utf8.encode(m.text)], {6}));
        f.u8();
        final ack = f.u32(), wait = f.u32();
        m.ack = ack;
        final here = _acks[ack] ??= Completer<void>();
        if (m.state != Sent.delivered) _mark(c.id, m, Sent.sent);
        if (!taken.isCompleted) taken.complete();
        if (wait >= 60000) return; // HopCell keeps trying by itself, for a day if it must
        try {
          await here.future.timeout(Duration(milliseconds: wait + wait ~/ 4 + 1500));
          return;
        } on TimeoutException catch (_) {
          _acks.remove(ack);
        }
      }
      if (m.state != Sent.delivered) _mark(c.id, m, Sent.failed);
    } catch (e) {
      onEvent?.call('Text not sent: ${e.runtimeType}');
      if (m.state != Sent.delivered) _mark(c.id, m, Sent.failed);
      if (!taken.isCompleted) taken.completeError(e);
    }
  }

  Future<void> writeTo(Channel c, String text) async {
    final m = _mine(c.id, text);
    try {
      await ask([3, 0, c.number, ...le32(m.stamp), ...utf8.encode(text)], {0, 6});
      _mark(c.id, m, Sent.sent);
    } catch (e) {
      onEvent?.call('Text not sent: ${e.runtimeType}');
      _mark(c.id, m, Sent.failed);
      rethrow;
    }
  }

  // --- Repeaters, rooms and sensors ---

  /// Whether the password was right, and if it was the admin's. Null: no answer.
  Future<(bool ok, bool admin)?> signIn(Contact c, String password) async {
    final f = await _farAnswer(c, [26, ...c.key, ...utf8.encode(password)], const {0x85, 0x86});
    if (f == null) return null;
    final ok = f[0] == 0x85, admin = ok && f[1] & 1 != 0;
    ok ? signedIn[c.id] = admin : signedIn.remove(c.id);
    return (ok, admin);
  }

  Future<NodeStatus?> askStatus(Contact c) async {
    final f = await _farAnswer(c, [27, ...c.key], const {0x87});
    return f == null ? null : NodeStatus.read(f);
  }

  /// First the radio says how long to wait, then the answer comes over the air.
  Future<Uint8List?> _farAnswer(Contact c, List<int> frame, Set<int> answers) async {
    final answer = Completer<Uint8List>();
    final sub = frames.listen((f) {
      if (answers.contains(f[0]) && f.length >= 8 && listEquals(f.sublist(2, 8), c.key.sublist(0, 6)) && !answer.isCompleted) answer.complete(f);
    });
    try {
      final wait = FrameReader(await ask(frame, {6}), 6).u32();
      return await answer.future.timeout(Duration(milliseconds: wait + wait ~/ 2 + 3000));
    } on TimeoutException catch (_) {
      return null;
    } finally {
      unawaited(sub.cancel());
    }
  }

  Future<void> command(Contact c, String line) async {
    final m = _mine(c.id, line, command: true);
    try {
      await ask([2, 1, 0, ...le32(m.stamp), ...c.key.sublist(0, 6), ...utf8.encode(line)], {6});
      _mark(c.id, m, Sent.sent);
    } catch (_) {
      _mark(c.id, m, Sent.failed);
      rethrow;
    }
  }

  /// Whom you are signed in to, and whether as admin. For as long as the app runs.
  final Map<String, bool> signedIn = {};

  (String id, String tag, Completer<String> answer)? _question;
  Completer<void>? _asking;
  int _tag = 0;

  /// Asks a repeater, room or sensor something and waits for the answer. One at a time. Null: no answer.
  Future<String?> askCommand(Contact c, String line, {int tries = 2}) async {
    while (_asking != null) {
      await _asking!.future;
    }
    final asking = _asking = Completer<void>();
    try {
      for (var i = 0; i < tries; i++) {
        final tag = '${(_tag = (_tag + 1) % 100).toString().padLeft(2, '0')}|', answer = Completer<String>(); // it puts this before its answer
        _question = (c.id, tag, answer);
        try {
          final wait = FrameReader(await ask([2, 1, 0, ...le32(_stamp()), ...c.key.sublist(0, 6), ...utf8.encode('$tag$line')], {6}), 6).u32();
          return await answer.future.timeout(Duration(milliseconds: wait.clamp(1000, 30000) * 3 ~/ 2 + 5000));
        } on TimeoutException catch (_) {
        } finally {
          _question = null;
        }
      }
      return null;
    } finally {
      if (_asking == asking) _asking = null;
      if (!asking.isCompleted) asking.complete();
    }
  }

  /// The same for the connected radio itself, from MeshCore's protocol 14 on.
  Future<String?> askHere(String line) async => utf8.decode((await ask([66, ...utf8.encode(line)], {29})).sublist(1), allowMalformed: true);

  /// Asks for a list that has no command. Null: no answer.
  Future<FrameReader?> askList(Contact c, List<int> what) async {
    final came = <Uint8List>[];
    final sub = frames.listen((f) {
      if (f[0] == 0x8C && f.length >= 6) came.add(f);
    });
    try {
      final f = await ask([50, ...c.key, ...what], {6}), wait = FrameReader(f, 6).u32().clamp(1000, 30000) * 3 ~/ 2 + 5000;
      for (var t = 0; t < wait; t += 100) {
        final right = came.where((x) => listEquals(x.sublist(2, 6), f.sublist(2, 6))).firstOrNull;
        if (right != null) return FrameReader(right, 6);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return null;
    } finally {
      unawaited(sub.cancel());
    }
  }

  /// Which radios a repeater hears by itself, newest first. Null: no answer.
  Future<List<Neighbour>?> askNeighbours(Contact c) async {
    final all = <Neighbour>[];
    while (true) {
      final r = await askList(c, [6, 0, 11, all.length & 255, all.length >> 8, 0, 6, ...le32(_stamp())]);
      if (r == null) return all.isEmpty ? null : all;
      final total = r.u16(), here = r.u16();
      for (var i = 0; i < here; i++) {
        all.add(Neighbour(r.bytes(6), r.u32(), r.i8() / 4));
      }
      if (here == 0 || all.length >= total) return all;
    }
  }

  /// Who has more than a guest's access: the start of each key, and the level. Null: no answer.
  Future<List<(Uint8List key, int level)>?> askAccess(Contact c) async {
    final r = await askList(c, [5, 0, 0]);
    if (r == null) return null;
    final all = <(Uint8List, int)>[];
    while (r.left >= 7) {
      all.add((r.bytes(6), r.u8() & 3));
    }
    return all;
  }

  // --- Changing contacts and channels ---

  Future<void> put(Contact c) async {
    await order(c.frame);
    _contacts[c.id] = c;
    heard.remove(c.id);
    _keep();
    notifyListeners();
  }

  Future<void> favourite(Contact c, bool yes) => put(c.but(flags: yes ? c.flags | 1 : c.flags & ~1));

  Future<void> forgetRoute(Contact c) async {
    await order([13, ...c.key]);
    _contacts[c.id] = c.but(routeLength: Contact.noRoute);
    _keep();
    notifyListeners();
  }

  /// Takes it off the radio, and its messages off the phone.
  Future<void> remove(Contact c) async {
    await order([15, ...c.key]);
    _contacts.remove(c.id);
    await saved.remove(c.id);
    _keep();
    notifyListeners();
  }

  Future<void> add(ShareCard card) async {
    switch (card) {
      case ContactCard():
        final known = contact(hex(card.key));
        await put(known?.but(name: card.name) ?? Contact(key: card.key, name: card.name, kind: card.kind, changed: _stamp()));
      case SignedCard():
        await order([18, ...card.card]);
        await readContacts();
      case ChannelCard():
        await addChannel(card.name, card.secret);
    }
  }

  /// This radio's own signed card, as a link.
  Future<String> myCard() async => 'meshcore://${hex((await ask([17], {11})).sublist(1))}';

  Future<Channel> addChannel(String name, Uint8List secret) async {
    final same = channels.where((c) => listEquals(c.secret, secret)).firstOrNull;
    if (same != null) return same;
    // On a HopCell radio, 8 and up are its own Public and groups.
    final room = (about?.board ?? '').contains('HopCell') ? 8 : about?.channels ?? 0;
    for (var i = 0; i < room; i++) {
      if (channels.any((c) => c.number == i)) continue;
      final c = Channel(i, utf8.decode(shortText(name, 31)), secret);
      await order(c.frame);
      channels = [...channels, c]..sort((a, b) => a.number - b.number);
      _keep();
      notifyListeners();
      return c;
    }
    throw RadioRefused(3);
  }

  Future<void> leaveChannel(Channel c) async {
    await order(Channel(c.number, '', Uint8List(16)).frame);
    channels = [for (final x in channels) if (x.number != c.number) x];
    await saved.remove(c.id);
    setAlerts(c.id, Alerts.all);
    setSos(c.id, true);
    _keep();
    notifyListeners();
  }

  // --- Settings kept in the radio ---

  Future<void> _change(List<int> frame) async {
    await order(frame);
    self = SelfInfo.read(await ask([1, 0, 0, 0, 0, 0, 0, 0, ...utf8.encode('HopCell')], {5}));
    _keep();
    notifyListeners();
  }

  Future<void> rename(String name) => _change([8, ...shortText(name, 31)]);
  Future<void> setLora(int khz, int hz, int spreading, int coding, {bool? repeat}) async {
    final on = repeat ?? about?.repeats ?? false; // left out, the radio would turn it off
    await _change([11, ...le32(khz), ...le32(hz), spreading, coding, if ((about?.protocol ?? 0) >= 9) on ? 1 : 0]);
    await readAbout();
  }

  Future<void> readAbout() async => about = AboutRadio.read(await ask([22, 3], {13}));

  /// Who is added by itself, what others may read, and double confirmations.
  Future<void> setOther({int? addByHand, int? telemetry, int? acks}) {
    final s = self!;
    return _change([38, addByHand ?? s.addByHand, telemetry ?? s.telemetry, s.sharePlace, acks ?? s.acks]);
  }

  Future<void> setPower(int dbm) => _change([12, dbm & 255]);

  /// [share]: whether adverts say where this radio is. Without a place there is nothing to share.
  Future<void> setPlace(double lat, double lon, {required bool share}) async {
    final s = self!;
    await order([14, ...le32((lat * 1e6).round()), ...le32((lon * 1e6).round())]);
    await _change([38, s.addByHand, s.telemetry, share ? 1 : 0, s.acks]);
  }

  /// The same place setting, without touching who may see it.
  Future<void> movePlace(double lat, double lon) => _change([14, ...le32((lat * 1e6).round()), ...le32((lon * 1e6).round())]);

  Future<void> sharePlace({required bool on}) {
    final s = self!;
    return _change([38, s.addByHand, s.telemetry, on ? 1 : 0, s.acks]);
  }

  /// [far]: repeaters pass it on.
  Future<void> advertise({required bool far}) => order([7, far ? 1 : 0]);
  Future<void> restart() => send([19, ...utf8.encode('reboot')]);
}

/// Which repeater this packet came straight from: the start of its key. Null: it came from someone's
/// own radio, or it doesn't say.
int? towerHeard(Uint8List p) {
  if (p.isEmpty) return null;
  final route = p[0] & 3, type = p[0] >> 2 & 15;
  final at = route == 0 || route == 3 ? 5 : 1;
  if (p.length <= at) return null;
  final size = (p[at] >> 6) + 1, hops = p[at] & 63, body = at + 1 + size * hops;
  if (p.length < body) return null;
  final flood = route < 2;
  if (flood && hops > 0) return p[body - size]; // each repeater adds itself at the end
  if (flood && type == 4 && p.length > body + 100 && p[body + 100] & 15 == 2) return p[body];
  if (type == 11 && hops == 0 && p.length > body + 6 && p[body] == 0x92) return p[body + 6];
  return null;
}
