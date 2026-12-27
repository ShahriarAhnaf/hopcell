// Every setting that a repeater, room, sensor or MeshCore radio has.
// The app asks the device for each one. Those it doesn't have are left out.
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'radio/frames.dart';
import 'radio/radio.dart';

/// Sends a line to the device and gives its answer. Null: no answer.
typedef Ask = Future<String?> Function(String line);

/// The device doesn't have this setting.
class NotHere implements Exception {
  const NotHere();
}

/// It has the setting, but doesn't take this value.
class NotTaken implements Exception {
  final String why;
  const NotTaken(this.why);
}

class NoAnswer implements Exception {
  const NoAnswer();
}

const onOff = {'on': 'On', 'off': 'Off'};

class Knob {
  final String id, title, about, unit;
  final Map<String, String>? choices; // what the device calls it, and in words
  final num? least, most; // a number
  final bool whole;
  final int bytes; // the longest text
  final bool secret, fixed, blind; // hidden while typed, only to look at, or can't be read back
  final bool empty; // may be left empty
  final String? warning, only; // [only]: shown if the device doesn't have this other one
  final String? get, set; // when they are not "get id" and "set id value"
  final Future<String> Function()? read;
  final Future<void> Function(String v)? write;

  const Knob(this.id, this.title, {this.about = '', this.unit = '', this.choices, this.least, this.most, this.whole = true, this.bytes = 31, this.secret = false, this.fixed = false, this.blind = false, this.empty = false, this.warning, this.only, this.get, this.set, this.read, this.write});
  const Knob.toggle(this.id, this.title, {this.about = '', this.warning, this.get, this.set, this.read, this.write, this.only})
    : choices = onOff, unit = '', least = null, most = null, whole = true, bytes = 3, secret = false, fixed = false, blind = false, empty = false;
  const Knob.see(this.id, this.title, {this.about = '', this.unit = '', this.get, this.read}) : choices = null, least = null, most = null, whole = true, bytes = 0, secret = false, fixed = true, blind = false, empty = false, warning = null, only = null, set = null, write = null;

  bool get isToggle => choices?.keys.join() == 'onoff';
  bool get isNumber => least != null;

  Future<String> load(Ask ask) async {
    if (read != null) return _fits(await read!());
    final said = await ask(get ?? 'get $id');
    if (said == null) throw const NoAnswer();
    var v = said.trim();
    if (v.startsWith('>')) {
      v = v.substring(1).trim();
    } else if (get == null || _isNo(v)) {
      throw const NotHere();
    }
    return _fits(v);
  }

  /// Older devices answer an unknown name with the value of another one.
  String _fits(String v) {
    if (choices != null) {
      final known = choices!.keys.where((k) => v.toLowerCase() == k.toLowerCase() || (isToggle && v.toLowerCase().startsWith('$k,'))).firstOrNull;
      if (known == null) throw const NotHere();
      return known;
    }
    if (!isNumber) return v;
    final n = RegExp(r'^-?\d+(\.\d+)?').firstMatch(v)?[0];
    if (n == null || v.contains(',')) throw const NotHere();
    return n.contains('.') ? n.replaceFirst(RegExp(r'\.?0+$'), '') : n;
  }

  Future<void> save(Ask ask, String v) async {
    if (write != null) return write!(v);
    if (id == 'bridge.source') v = v.substring(3).toLowerCase(); // it says logRx, but takes rx
    final said = await ask((set ?? 'set $id {}').replaceFirst('{}', v).trimRight());
    if (said == null) throw const NoAnswer();
    final t = said.trim();
    if (RegExp(r'^(unknown|\?\?)', caseSensitive: false).hasMatch(t) || t.toLowerCase().contains('unsupported')) throw const NotHere();
    if (_isNo(t)) throw NotTaken(t.replaceFirst(RegExp(r'^\(?err(or)?\s*[:,-]?\s*', caseSensitive: false), '').replaceAll(')', ''));
  }

  /// What is wrong with a typed value. Null: nothing.
  String? wrong(String v) {
    if (isNumber) {
      final n = num.tryParse(v);
      if (n == null || (whole && n is! int) || (n != 0 || !empty) && (n < least! || n > most!)) return empty ? 'Type 0, or $least to $most.' : 'Type a number from $least to $most.';
    } else {
      if (v.isEmpty && !empty) return 'Type something first.';
      if (utf8.encode(v).length > bytes) return 'That is too long.';
    }
    return null;
  }

  String inWords(String v) => choices != null ? choices![v] ?? v : v.isEmpty ? 'Not set' : unit.isEmpty ? v.replaceAll('|', ', ') : '$v $unit';
}

bool isNo(String v) => _isNo(v.trim());
bool _isNo(String v) => RegExp(r'^\(?(err|unknown|\?\?|null$|no custom var|can.t find|bridge not|board not)', caseSensitive: false).hasMatch(v);

/// One thing it can do. [sure]: asked first.
class Doing {
  final String title, about, line;
  final String? sure;
  final bool quiet; // it restarts or stops, so it doesn't answer
  const Doing(this.title, this.line, {this.about = '', this.sure, this.quiet = false});
}

class Section {
  final String title, about;
  final List<Knob> knobs;
  final List<Doing> doings;
  final bool lora, sensors; // the four LoRa values go together, and sensors name their own settings
  const Section(this.title, this.about, this.knobs, {this.doings = const [], this.lora = false, this.sensors = false});
}

const _radioKnobs = [
  Knob('tx', 'Transmit power', unit: 'dBm', least: -9, most: 30, warning: 'More than is legal, or more than the board can take, can do harm. Check the board\'s manual.'),
  Knob.toggle('radio.rxgain', 'Better reception', about: 'The radio chip listens harder and uses a little more power'),
  Knob.toggle('radio.fem.rxgain', 'Receive amplifier', about: 'The extra amplifier that some boards have'),
  Knob.toggle('radio.fem.txgain', 'Transmit amplifier', about: 'The extra amplifier that some boards have', warning: 'It sends with much more power. Make sure that is legal and safe for this board.'),
  Knob('dutycycle', 'Most time on the air', about: '100 is no limit', unit: '%', least: 1, most: 100, whole: false),
  Knob('af', 'Airtime factor', about: 'How long it stays quiet after sending, times the sending time', least: 0, most: 9, whole: false, only: 'dutycycle'),
  Knob.toggle('cad', 'Listen before sending', about: 'Waits while someone else is sending'),
  Knob('int.thresh', 'Interference threshold', about: '0 is off', unit: 'dB', least: 0, most: 255),
  Knob('agc.reset.interval', 'Reset the receiver every', about: '0 is off', unit: 'seconds', least: 0, most: 1020),
];

const _delays = [
  Knob('txdelay', 'Wait before passing on', about: 'A higher number makes repeaters less likely to talk over each other', least: 0, most: 2, whole: false),
  Knob('direct.txdelay', 'The same, with a known route', least: 0, most: 2, whole: false),
];

const _gps = Section('GPS', 'Position and time from satellites', [
  Knob.toggle('gps', 'GPS', get: 'gps', set: 'gps {}'),
  Knob('gps period', 'Look for its position every', about: '0 is all the time', unit: 'seconds', least: 0, most: 604800, get: 'gps period', set: 'gps period {}'),
  Knob('gps firstfix', 'Give up the first search after', about: '0 is never', unit: 'seconds', least: 0, most: 86400, get: 'gps firstfix', set: 'gps firstfix {}'),
  Knob('gps fence', 'Ignore positions farther away than', about: '0 is off', unit: 'metres', least: 0, most: 1000000, get: 'gps fence', set: 'gps fence {}'),
  Knob.see('gps fix', 'Last position', get: 'gps fix'),
  Knob.see('gps guard', 'Check against wrong positions', get: 'gps guard'),
], doings: [
  Doing('Look for its position now', 'gps once'),
  Doing('Set the clock from GPS', 'gps sync'),
]);

List<Section> farSections(Kind kind) => [
  Section('Name and place', 'What others see', const [
    Knob('name', 'Name'),
    Knob('lat', 'Latitude', least: -90, most: 90, whole: false),
    Knob('lon', 'Longitude', least: -180, most: 180, whole: false),
    Knob('advert.loc', 'Position it tells others', choices: {'none': 'None', 'prefs': 'The one set here', 'share': 'From its GPS'}),
    Knob('gps advert', 'Position it tells others', choices: {'none': 'None', 'prefs': 'The one set here', 'share': 'From its GPS'}, get: 'gps advert', set: 'gps advert {}', only: 'advert.loc'),
    Knob('owner.info', 'About the owner', about: 'Everyone can ask for this. Use | for a new line', bytes: 119, empty: true),
  ], doings: const [Doing('Use the position from its GPS', 'gps setloc')]),
  const Section('LoRa radio', 'Frequency, power and airtime', _radioKnobs, lora: true),
  Section(kind == Kind.repeater ? 'Repeating' : 'Passing on', 'What it passes on, and how', const [
    Knob.toggle('repeat', 'Pass on messages', warning: 'When this is off, it no longer works as a repeater for anyone. You may need another way to reach it.'),
    Knob('flood.max', 'Most hops', about: 'Messages that came farther are not passed on', least: 0, most: 64),
    Knob('flood.max.unscoped', 'Most hops without a region', least: 0, most: 64),
    Knob('flood.max.advert', 'Most hops for announcements', least: 0, most: 64),
    Knob('loop.detect', 'Stop messages that go in circles', choices: {'off': 'Off', 'minimal': 'A little', 'moderate': 'More', 'strict': 'Strict'}),
    Knob('path.hash.mode', 'Size of its number in a route', about: 'Older devices only know 1 byte', choices: {'0': '1 byte', '1': '2 bytes', '2': '3 bytes'}),
    Knob('multi.acks', 'Confirm twice', choices: {'0': 'Off', '1': 'On'}),
    ..._delays,
    Knob('rxdelay', 'Let stronger copies go first', about: '0 is off', least: 0, most: 20, whole: false),
  ]),
  const Section('Announcements', 'How often it says it is there', [
    Knob('advert.interval', 'Nearby, every', about: '0 is off', unit: 'minutes', least: 60, most: 240, empty: true),
    Knob('flood.advert.interval', 'To everyone, every', about: '0 is off', unit: 'hours', least: 3, most: 168, empty: true),
  ], doings: [
    Doing('Announce to everyone now', 'advert'),
    Doing('Announce nearby now', 'advert.zerohop'),
  ]),
  const Section('Passwords', 'Who can sign in', [
    Knob('password', 'Admin password', blind: true, secret: true, bytes: 15, set: 'password {}'),
    Knob('guest.password', 'Guest password', secret: true, bytes: 15, empty: true),
    Knob('ro.password', 'Password for only looking', secret: true, bytes: 15, empty: true),
    Knob.toggle('allow.read.only', 'Anyone may look without a password'),
  ]),
  _gps,
  const Section('Sensors', 'What its sensors can be set to', [], sensors: true),
  const Section('Bridge', 'A link to another radio by cable or WiFi', [
    Knob.see('bridge.type', 'Kind of bridge'),
    Knob.toggle('bridge.enabled', 'Bridge'),
    Knob('bridge.source', 'Passes over', choices: {'logRx': 'What it receives', 'logTx': 'What it sends'}, set: 'set bridge.source {}'),
    Knob('bridge.delay', 'Wait first', unit: 'ms', least: 0, most: 10000),
    Knob('bridge.baud', 'Cable speed', least: 9600, most: 115200),
    Knob('bridge.channel', 'WiFi channel', least: 1, most: 14),
    Knob('bridge.secret', 'Bridge password', secret: true, bytes: 15),
  ]),
  Section('Device', 'Version, clock, battery and restart', [
    const Knob.see('board', 'Board', get: 'board'),
    const Knob.see('ver', 'Firmware', get: 'ver'),
    const Knob.see('role', 'Works as'),
    const Knob.see('clock', 'Clock', get: 'clock'),
    const Knob.toggle('powersaving', 'Save power', about: 'Sleeps between messages', get: 'powersaving', set: 'powersaving {}'),
    const Knob('adc.multiplier', 'Battery reading correction', about: '0 is the board\'s own', least: 0, most: 10, whole: false),
    const Knob.see('fan', 'Fan'),
    const Knob.see('power', 'Power', get: 'power'),
    const Knob.see('pwrmgt.source', 'Runs on'),
    const Knob.see('pwrmgt.bootreason', 'Why it last started'),
    const Knob.see('pwrmgt.bootmv', 'Battery when it started'),
    const Knob.see('bootloader.ver', 'Bootloader'),
    const Knob.see('eth.status', 'Network cable', get: 'eth.status'),
    const Knob.see('public.key', 'Public key'),
    const Knob('prv.key', 'Replace its identity key', about: 'It starts using it after a restart', blind: true, secret: true, bytes: 128, warning: 'Everyone will see it as a different device. The old key is gone unless you have a copy.'),
  ], doings: [
    const Doing('Set its clock from this phone', 'clock sync'),
    const Doing('Start counting from zero', 'clear stats', about: 'Packets and time on air'),
    if (kind == Kind.room) const Doing('Write in the room as the room', 'room.post {}'),
    const Doing('Start recording packets', 'log start', about: 'In its own memory'),
    const Doing('Stop recording packets', 'log stop'),
    const Doing('Delete the recorded packets', 'log erase', sure: 'The recording on the device is deleted.'),
    const Doing('Restart', 'reboot', sure: 'It is away for a few seconds.', quiet: true),
    const Doing('Get ready for a firmware update', 'start ota', about: 'For someone standing next to it', sure: 'It may stop repeating until someone next to it finishes the update.'),
    const Doing('Switch off', 'poweroff', sure: 'You can\'t switch it on again from here. Someone has to go there.', quiet: true),
  ]),
];

/// The connected MeshCore radio. New ones also take commands, older ones only MeshCore's own frames.
List<Section> hereSections(MeshRadio r) {
  final s = r.self!, about = r.about!;
  Future<FrameReader> ask(List<int> f, int answer) async => FrameReader(await r.ask(f, {answer}));
  String yes(bool v) => v ? 'on' : 'off';

  Knob others(String title, int shift) => Knob('telemetry $shift', title,
    choices: const {'0': 'Nobody', '1': 'Contacts you allow', '2': 'All your contacts'},
    read: () async => '${r.self!.telemetry >> shift & 3}',
    write: (v) => r.setOther(telemetry: r.self!.telemetry & ~(3 << shift) | int.parse(v) << shift));

  Future<(int, int)> adding() async {
    final f = await ask([59], 25);
    return (f.u8(), f.left > 0 ? f.u8() : 0);
  }

  Knob kind(String title, int bit) => Knob.toggle('add $bit', title,
    read: () async => yes((await adding()).$1 & bit != 0),
    write: (v) async {
      final (on, far) = await adding();
      await r.order([58, v == 'on' ? on | bit : on & ~bit, far]);
    });

  Future<(int, int)> tuning() async {
    final f = await ask([43], 23);
    return (f.u32(), f.u32());
  }

  String thousandth(int v) => v % 1000 == 0 ? '${v ~/ 1000}' : (v / 1000).toString();
  int thousand(String v) => (double.parse(v) * 1000).round();

  Knob count(String title, int kind, String Function(FrameReader f) words) => Knob.see('stats $title', title, read: () async => words((await ask([56, kind], 24))..u8()));

  return [
    Section('New contacts', 'Who your radio adds by itself', [
      Knob('add all', 'Add by itself', choices: const {'0': 'Everyone it hears', '1': 'Only the kinds below'}, read: () async => '${r.self!.addByHand & 1}', write: (v) => r.setOther(addByHand: r.self!.addByHand & ~1 | int.parse(v))),
      kind('People', 2),
      kind('Repeaters', 4),
      kind('Rooms', 8),
      kind('Sensors', 16),
      kind('Replace the oldest when it is full', 1),
      Knob('add far', 'Most hops away', about: '0 is no limit. 1 is only those it hears directly', least: 0, most: 64, read: () async => '${(await adding()).$2}', write: (v) async => r.order([58, (await adding()).$1, int.parse(v)])),
    ]),
    Section('What others may ask', 'Battery, position and sensors', [others('Your battery', 0), others('Your position', 2), others('Your sensors', 4)]),
    Section('LoRa radio', 'Reception and airtime', [
      ..._radioKnobs.where((k) => !const {'tx', 'af'}.contains(k.id)),
      Knob('air', 'Airtime factor', about: 'How long it stays quiet after sending, times the sending time', least: 0, most: 9, whole: false, only: 'dutycycle', read: () async => thousandth((await tuning()).$2), write: (v) async => r.order([21, ...le32((await tuning()).$1), ...le32(thousand(v))])),
      Knob('wait', 'Let stronger copies go first', about: '0 is off', least: 0, most: 20, whole: false, read: () async => thousandth((await tuning()).$1), write: (v) async => r.order([21, ...le32(thousand(v)), ...le32((await tuning()).$2)])),
      ..._delays,
    ]),
    Section('Messages and routes', 'How your messages travel', [
      Knob('double', 'Confirm twice', choices: const {'0': 'Off', '1': 'On'}, read: () async => '${r.self!.acks}', write: (v) => r.setOther(acks: int.parse(v))),
      if (about.idSize != null)
        Knob('id size', 'Size of numbers in a route', about: 'Older devices only know 1 byte', choices: const {'0': '1 byte', '1': '2 bytes', '2': '3 bytes'}, read: () async => '${r.about!.idSize}', write: (v) async {
          await r.order([61, 0, int.parse(v)]);
          await r.readAbout();
        }),
      if (about.protocol >= 9)
        Knob.toggle('client repeat', 'Pass on what others send', about: 'Only on frequencies the radio allows it on', read: () async => yes(r.about!.repeats), write: (v) => r.setLora(r.self!.khz, r.self!.bandwidth, r.self!.spreading, r.self!.coding, repeat: v == 'on')),
      Knob('scope', 'Region', about: 'Only repeaters that allow it pass your messages on. Empty is no region', bytes: 29, empty: true, read: () async {
        final f = await ask([64], 28);
        return f.left < 31 ? '' : f.padded(31).replaceFirst('#', '');
      }, write: (v) async {
        final name = v.isEmpty ? '' : '#${v.replaceFirst('#', '')}';
        await r.order(name.isEmpty ? [63] : [63, ...fixedText(name, 31), ...sha256.convert(utf8.encode(name)).bytes.sublist(0, 16)]);
      }),
    ]),
    Section('Sensors and GPS', 'What this radio has', [
      ..._gps.knobs,
    ], sensors: true),
    Section('WiFi', 'For radios that connect over WiFi', const [
      Knob('wifi.enabled', 'WiFi', choices: {'1': 'On', '0': 'Off'}),
      Knob('wifi.ssid', 'Network', bytes: 32),
      Knob('wifi.pwd', 'Password', bytes: 63, secret: true),
      Knob.see('wifi.status', 'Connection'),
      Knob.see('wifi.ip', 'Address'),
    ]),
    Section('Device', 'Bluetooth, sound and numbers', [
      Knob('pin', 'Bluetooth code', about: '0 is the radio\'s own', least: 100000, most: 999999, empty: true, read: () async => '${r.about!.pin}', write: (v) async {
        await r.order([37, ...le32(int.parse(v))]);
        await r.readAbout();
      }),
      const Knob('ble.name', 'Bluetooth name', about: 'Changes after a restart', bytes: 31, empty: true),
      const Knob.toggle('buzzer', 'Beeper'),
      Knob.see('board', 'Board', read: () async => about.board.isEmpty ? throw const NotHere() : about.board),
      Knob.see('firmware', 'Firmware', read: () async => about.version.isEmpty ? throw const NotHere() : about.version),
      count('Running for', 0, (f) {
        f.u16();
        return long(f.u32());
      }),
      count('Signal of the last packet', 1, (f) {
        final noise = f.i16(), rssi = f.i8(), snr = f.i8() / 4;
        return '$rssi dBm, $snr dB. Background noise: $noise dBm';
      }),
      count('Time on air', 1, (f) {
        f.u32();
        return long(f.u32());
      }),
      count('Packets', 2, (f) => '${f.u32()} received, ${f.u32()} sent'),
      Knob.see('room', 'Memory', unit: 'KB used', read: () async {
        final f = await ask([20], 12);
        f.u16();
        if (f.left < 8) throw const NotHere();
        return '${f.u32()} of ${f.u32()}';
      }),
      Knob.see('key', 'Public key', read: () async => hex(s.key)),
    ]),
  ];
}

String long(int seconds) => seconds >= 172800 ? '${seconds ~/ 86400} days' : seconds >= 7200 ? '${seconds ~/ 3600} hours' : '${seconds ~/ 60} minutes';

/// A region and whether its messages are passed on.
class Region {
  final String name, parent;
  final bool allowed, home;
  final int depth;
  Region(this.name, this.parent, this.depth, this.allowed, this.home);

  /// One on each line, with a space more for each step down: "name^ F".
  static List<Region> read(String said) {
    final all = <Region>[], above = <String>[];
    for (final line in said.split('\n')) {
      final m = RegExp(r'^( *)(\S+?)(\^)?( F)?\s*$').firstMatch(line);
      if (m == null) continue;
      final depth = m[1]!.length.clamp(0, above.length);
      above
        ..length = depth
        ..add(m[2]!);
      all.add(Region(m[2]!, depth == 0 ? '' : above[depth - 1], depth, m[4] != null, m[3] != null));
    }
    return all;
  }
}

/// "name=value" on each line, and maybe where the next page starts.
(Map<String, String>, int?) readSensors(String said) {
  final all = <String, String>{};
  for (final line in said.split('\n')) {
    final at = line.indexOf('=');
    if (at > 0) all[line.substring(0, at)] = line.substring(at + 1);
  }
  return (all, int.tryParse(RegExp(r'\.\.\. next:(\d+)').firstMatch(said)?[1] ?? ''));
}
