// What a radio and the app say to each other, as MeshCore's companion protocol describes it:
// https://github.com/meshcore-dev/MeshCore/blob/main/docs/companion_protocol.md
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
Uint8List unhex(String s) => Uint8List.fromList([for (var i = 0; i + 1 < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);
bool isHex(String s, int bytes) => s.length == bytes * 2 && RegExp(r'^[0-9a-fA-F]+$').hasMatch(s);

/// Reads a frame from front to back. Going past the end throws, and the frame is ignored.
class FrameReader {
  final Uint8List f;
  late final ByteData _d = ByteData.sublistView(f);
  int at;
  FrameReader(this.f, [this.at = 1]);
  int get left => f.length - at;
  int u8() => f[at++];
  int i8() => _d.getInt8(at++);
  int u16() => _d.getUint16((at += 2) - 2, Endian.little);
  int i16() => _d.getInt16((at += 2) - 2, Endian.little);
  int u32() => _d.getUint32((at += 4) - 4, Endian.little);
  int i32() => _d.getInt32((at += 4) - 4, Endian.little);
  Uint8List bytes(int n) => Uint8List.fromList(f.sublist(at, at += n));

  /// Text with a fixed size, filled up with zeros.
  String padded(int n) {
    final b = bytes(n), end = b.indexOf(0);
    return utf8.decode(end < 0 ? b : b.sublist(0, end), allowMalformed: true);
  }

  String rest() {
    final b = f.sublist(at), end = b.indexOf(0);
    at = f.length;
    return utf8.decode(end < 0 ? b : b.sublist(0, end), allowMalformed: true);
  }
}

List<int> le32(int v) => [v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255];

/// Text in a fixed size. Never cut in the middle of a letter.
List<int> fixedText(String s, int size) {
  final b = shortText(s, size - 1);
  return [...b, ...List.filled(size - b.length, 0)];
}

List<int> shortText(String s, int most) {
  final out = <int>[];
  for (final r in s.runes) {
    final b = utf8.encode(String.fromCharCode(r));
    if (out.length + b.length > most) break;
    out.addAll(b);
  }
  return out;
}

enum Kind {
  person('Person'),
  repeater('Repeater'),
  room('Room'),
  sensor('Sensor');

  final String words;
  const Kind(this.words);
  int get number => index + 1;
  static Kind of(int n) => n >= 1 && n <= 4 ? values[n - 1] : person;
}

class Contact {
  static const noRoute = 0xFF;
  final Uint8List key;
  final String name;
  final Kind kind;
  final int flags, routeLength;
  final Uint8List route;
  final int heard; // seconds since 1970, by the other radio's clock
  final int changed;
  final double? lat, lon;

  Contact({required this.key, required this.name, this.kind = Kind.person, this.flags = 0, this.routeLength = noRoute, Uint8List? route, this.heard = 0, this.changed = 0, this.lat, this.lon}) : route = route ?? Uint8List(64);

  static Contact read(Uint8List f) {
    final r = FrameReader(f);
    final key = r.bytes(32), kind = Kind.of(r.u8()), flags = r.u8(), length = r.u8(), route = r.bytes(64), name = r.padded(32), heard = r.u32();
    final lat = r.left >= 8 ? r.i32() / 1e6 : 0.0, lon = r.left >= 4 ? r.i32() / 1e6 : 0.0;
    final somewhere = (lat != 0 || lon != 0) && lat.abs() <= 90 && lon.abs() <= 180;
    return Contact(key: key, name: name, kind: kind, flags: flags, routeLength: length, route: route, heard: heard, changed: r.left >= 4 ? r.u32() : 0, lat: somewhere ? lat : null, lon: somewhere ? lon : null);
  }

  /// The same layout, to add or change a contact.
  List<int> get frame => [
    9, ...key, kind.number, flags, routeLength, ...route, ...fixedText(name, 32), ...le32(heard),
    ...le32(((lat ?? 0) * 1e6).round()), ...le32(((lon ?? 0) * 1e6).round()), ...le32(changed),
  ];

  late final String id = hex(key);
  bool get favourite => flags & 1 != 0;
  /// A HopCell tower, heard over LoRa. It can't be set, traced or pinged like a repeater.
  bool get tower => kind == Kind.repeater && flags & 0x80 != 0;
  bool get repeats => kind == Kind.repeater && !tower;
  bool get hasPlace => lat != null && lon != null;
  DateTime? get lastHeard => heard < 1600000000 ? null : DateTime.fromMillisecondsSinceEpoch(heard * 1000);
  int? get hops => routeLength == noRoute ? null : routeLength & 63;

  Contact but({String? name, int? flags, int? routeLength}) =>
      Contact(key: key, name: name ?? this.name, kind: kind, flags: flags ?? this.flags, routeLength: routeLength ?? this.routeLength, route: route, heard: heard, changed: changed, lat: lat, lon: lon);

  String get link => Uri(scheme: 'meshcore', host: 'contact', path: '/add', queryParameters: {'name': name, 'public_key': id, 'type': '${kind.number}'}).toString();

  Map<String, Object?> get saved => {'key': id, 'name': name, 'kind': kind.number, 'flags': flags, 'length': routeLength, 'route': hex(route), 'heard': heard, 'changed': changed, 'lat': lat, 'lon': lon};
  static Contact load(Map<String, dynamic> j) => Contact(
    key: unhex(j['key'] as String), name: j['name'] as String, kind: Kind.of(j['kind'] as int), flags: j['flags'] as int, routeLength: j['length'] as int, route: unhex(j['route'] as String),
    heard: j['heard'] as int, changed: j['changed'] as int, lat: (j['lat'] as num?)?.toDouble(), lon: (j['lon'] as num?)?.toDouble(),
  );
}

class Channel {
  static final everyone = unhex('8b3387e9c5cdea6ac9e5edbaa115cd72'); // MeshCore's Public: known to all
  final int number;
  final String name;
  final Uint8List secret;
  Channel(this.number, this.name, this.secret);

  static Channel read(Uint8List f) {
    final r = FrameReader(f);
    return Channel(r.u8(), r.padded(32), r.bytes(16));
  }

  List<int> get frame => [32, number, ...fixedText(name, 32), ...secret];

  /// Anyone who knows the name of a # channel can work out its secret.
  static Uint8List secretOf(String hashtag) => Uint8List.fromList(sha256.convert(utf8.encode(hashtag)).bytes.sublist(0, 16));

  late final String id = 'c${hex(secret)}';
  bool get isEmpty => name.isEmpty && secret.every((b) => b == 0);
  bool get isPublic => hex(secret) == hex(everyone);
  bool get isHashtag => name.startsWith('#') && hex(secretOf(name)) == hex(secret);
  String get link => Uri(scheme: 'meshcore', host: 'channel', path: '/add', queryParameters: {'name': name, 'secret': hex(secret)}).toString();
}

/// What a link, QR code or typed key turned out to be.
sealed class ShareCard {
  /// Null if it is none of these.
  static ShareCard? read(String s) {
    s = s.trim();
    if (isHex(s, 32)) return ContactCard(unhex(s), '', Kind.person);
    if (!s.toLowerCase().startsWith('meshcore://')) return null;
    final rest = s.substring(11);
    if (rest.length >= 200 && isHex(rest, rest.length ~/ 2)) return SignedCard(unhex(rest));
    final u = Uri.tryParse(s);
    if (u == null || u.path != '/add') return null;
    final Map<String, String> q;
    try {
      q = u.queryParameters;
    } catch (_) {
      return null;
    }
    final name = q['name'] ?? '', key = q['public_key'] ?? '', secret = q['secret'] ?? '';
    if (u.host == 'contact' && isHex(key, 32)) return ContactCard(unhex(key), name, Kind.of(int.tryParse(q['type'] ?? '') ?? 1));
    if (u.host == 'channel' && isHex(secret, 16) && name.isNotEmpty) return ChannelCard(name, unhex(secret));
    return null;
  }
}

class ContactCard extends ShareCard {
  final Uint8List key;
  final String name;
  final Kind kind;
  ContactCard(this.key, this.name, this.kind);
}

/// Made and signed by that person's radio, so the name in it is really theirs.
class SignedCard extends ShareCard {
  final Uint8List card;
  SignedCard(this.card);
}

class ChannelCard extends ShareCard {
  final String name;
  final Uint8List secret;
  ChannelCard(this.name, this.secret);
}

/// A radio describing itself.
class SelfInfo {
  final int power, maxPower, acks, sharePlace, telemetry, addByHand, khz, bandwidth, spreading, coding;
  final Uint8List key;
  final double lat, lon;
  final String name;
  SelfInfo._(this.power, this.maxPower, this.key, this.lat, this.lon, this.acks, this.sharePlace, this.telemetry, this.addByHand, this.khz, this.bandwidth, this.spreading, this.coding, this.name);
  static SelfInfo read(Uint8List f) {
    final r = FrameReader(f, 2);
    return SelfInfo._(r.i8(), r.i8(), r.bytes(32), r.i32() / 1e6, r.i32() / 1e6, r.u8(), r.u8(), r.u8(), r.u8(), r.u32(), r.u32(), r.u8(), r.u8(), r.rest());
  }
}

class AboutRadio {
  final int protocol, channels, pin;
  final String board, version;
  final bool repeats; // passes on what others send
  final int? idSize; // 0 to 2: one to three bytes in a route
  AboutRadio._(this.protocol, this.channels, this.board, this.version, {this.pin = 0, this.repeats = false, this.idSize});
  static AboutRadio read(Uint8List f) {
    final r = FrameReader(f);
    final protocol = r.u8();
    if (r.left < 78) return AboutRadio._(protocol, 8, '', ''); // very old firmware says no more than this
    r.u8();
    final channels = r.u8();
    final pin = r.u32();
    r.at += 12;
    final board = r.padded(40), version = r.padded(20);
    return AboutRadio._(protocol, channels, board, version, pin: pin, repeats: r.left > 0 && r.u8() != 0, idSize: r.left > 0 ? r.u8() : null);
  }
}

/// A radio that a repeater hears by itself.
class Neighbour {
  final Uint8List key; // the start of it
  final int ago; // seconds
  final double snr;
  Neighbour(this.key, this.ago, this.snr);
}

/// How a repeater, room or sensor is doing.
class NodeStatus {
  final int millivolts, waiting, noise, rssi, received, sent, airtime, uptime;
  NodeStatus._(this.millivolts, this.waiting, this.noise, this.rssi, this.received, this.sent, this.airtime, this.uptime);
  static NodeStatus read(Uint8List f) {
    final r = FrameReader(f, 8);
    return NodeStatus._(r.u16(), r.u16(), r.i16(), r.i16(), r.u32(), r.u32(), r.u32(), r.u32());
  }
}

/// A text that came from the air.
class AirText {
  final int? channel;
  final Uint8List from; // the first 6 bytes of a key, for a contact
  final int type, stamp;
  final int? hops; // null: it took a route that was already known, and that isn't counted
  final Uint8List author; // in a room: the first 4 bytes of the writer's key
  final String text;
  AirText._(this.channel, this.from, this.hops, this.type, this.stamp, this.author, this.text);

  static AirText read(Uint8List f) {
    final code = f[0], r = FrameReader(f, code == 16 || code == 17 ? 4 : 1);
    final toChannel = code == 8 || code == 17;
    final channel = toChannel ? r.u8() : null, from = toChannel ? Uint8List(0) : r.bytes(6);
    final path = r.u8();
    final type = r.u8(), stamp = r.u32();
    final author = type == 2 && !toChannel ? r.bytes(4) : Uint8List(0);
    return AirText._(channel, from, path == Contact.noRoute ? null : path & 63, type, stamp, author, r.rest());
  }
}
