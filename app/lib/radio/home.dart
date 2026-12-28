// A home radio: one radio that everyone in the house uses over the home's own WiFi, each with their own name and key.
//
// Here the phone is a radio itself. It runs the same program as one (libhopcell.so, from core/ and app/native/home.cpp),
// which locks everything before it leaves the phone. The home radio only passes it on. To the rest of the app this is
// one more Pipe, so every screen works the same as with a radio on Bluetooth.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'pipe.dart';

/// The same in firmware/halow/main/home_wifi.cpp.
const homePort = 5001;

/// What a home radio is called while the app only knows its address.
const noHomeName = 'Home radio';
const _question = 'HopCell home?', _answer = 'HopCell home|';

typedef _OpenC = Pointer<Void> Function(Pointer<Utf8>, Uint32);
typedef _Open = Pointer<Void> Function(Pointer<Utf8>, int);
typedef _InC = Int32 Function(Pointer<Void>, Int32, Pointer<Uint8>, Int32);
typedef _In = int Function(Pointer<Void>, int, Pointer<Uint8>, int);
typedef _OutC = Int32 Function(Pointer<Void>, Pointer<Uint8>, Pointer<Int32>);
typedef _Out = int Function(Pointer<Void>, Pointer<Uint8>, Pointer<Int32>);
typedef _TickC = Void Function(Pointer<Void>);
typedef _Tick = void Function(Pointer<Void>);
typedef _StateC = Int32 Function(Pointer<Void>);
typedef _State = int Function(Pointer<Void>);

/// What the phone's own radio program can be asked. Tests give their own.
abstract class HomeProgram {
  static const app = 0, radio = 1, opened = 2, closed = 3;

  /// False: the other side isn't a home radio.
  bool give(int what, [Uint8List? data]);
  void tick();

  /// What comes out next, for the [app] or for the [radio]. Null: nothing more.
  (int, Uint8List)? take();

  /// 0 nothing yet, 1 the home radio answered, 2 it has no room, 3 it was turned off.
  int get state;
}

class _Native implements HomeProgram {
  static final DynamicLibrary _lib = DynamicLibrary.open('libhopcell.so');
  static final _in = _lib.lookupFunction<_InC, _In>('hopcell_home_in');
  static final _out = _lib.lookupFunction<_OutC, _Out>('hopcell_home_out');
  static final _tick = _lib.lookupFunction<_TickC, _Tick>('hopcell_home_tick');
  static final _state = _lib.lookupFunction<_StateC, _State>('hopcell_home_state');
  static const _room = 4096;
  final Pointer<Void> _home;
  final Pointer<Uint8> _bytes = calloc<Uint8>(_room);
  final Pointer<Int32> _size = calloc<Int32>();
  _Native._(this._home);

  // It is opened once and kept, so that what waits to be sent isn't lost when the WiFi drops for a moment.
  static _Native? _one;
  static Future<_Native> open() async {
    if (_one case final had?) return had;
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/home');
    await dir.create(recursive: true);
    final version = int.tryParse((await PackageInfo.fromPlatform()).version.split(RegExp('[.-]')).map((x) => x.padLeft(2, '0')).join()) ?? 0;
    if (_one case final had?) return had;
    final path = dir.path.toNativeUtf8();
    final home = _lib.lookupFunction<_OpenC, _Open>('hopcell_home_open')(path, version);
    calloc.free(path);
    if (home == nullptr) throw PhoneRefused('homeSaved');
    return _one = _Native._(home);
  }

  @override
  bool give(int what, [Uint8List? data]) {
    final all = data ?? Uint8List(0);
    for (var at = 0; at == 0 || at < all.length; at += _room) {
      final part = Uint8List.sublistView(all, at, all.length < at + _room ? all.length : at + _room);
      _bytes.asTypedList(_room).setAll(0, part);
      if (_in(_home, what, _bytes, part.length) == 0) return false;
    }
    return true;
  }

  @override
  void tick() => _tick(_home);
  @override
  (int, Uint8List)? take() {
    _size.value = _room;
    final what = _out(_home, _bytes, _size);
    return what < 0 ? null : (what, Uint8List.fromList(_bytes.asTypedList(_size.value)));
  }

  @override
  int get state => _state(_home);
}

class HomePipe extends Pipe {
  final Socket _socket;
  final HomeProgram _program;
  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  final _ended = Completer<void>(), _welcome = Completer<void>();
  late final Timer _clock;

  // The program is shared: an older connection that ends late must not close the newer one.
  static HomePipe? _using;

  @visibleForTesting
  HomePipe(this._socket, this._program) {
    _using?._end();
    _using = this;
    _socket.setOption(SocketOption.tcpNoDelay, true);
    _program.give(HomeProgram.opened);
    _socket.listen((b) {
      if (_ended.isCompleted) return;
      final good = _program.give(HomeProgram.radio, b);
      _drain();
      if (!good) _end();
    }, onError: (Object _) => _end(), onDone: _end, cancelOnError: true);
    unawaited(_socket.done.then((_) => _end(), onError: (Object _) => _end()));
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      _program.tick();
      _drain();
    });
    _drain();
  }

  /// [address] with a port. A router can give the radio another address, so if nobody is there, the radio that has
  /// [name] is looked for.
  static Future<HomePipe> open(String address, String name) async {
    final program = await _Native.open();
    try {
      return await _to(address, program);
    } on PhoneRefused catch (e) {
      if (e.code == 'homeFull' || e.code == 'homeOff') rethrow;
    } on SocketException catch (_) {}
    final again = (await findHomes(wait: const Duration(seconds: 3)).toList()).where((h) => (h.name.isEmpty ? noHomeName : h.name) == name && h.address != address).firstOrNull;
    if (again == null) throw PhoneRefused('homeGone');
    return _to(again.address, program);
  }

  static Future<HomePipe> _to(String address, HomeProgram program) async {
    final at = address.lastIndexOf(':');
    final p = HomePipe(await Socket.connect(address.substring(0, at), int.parse(address.substring(at + 1)), timeout: const Duration(seconds: 6)), program);
    await p.welcomed();
    return p;
  }

  /// Waits until the home radio has answered, and ends if it doesn't.
  Future<void> welcomed({Duration wait = const Duration(seconds: 8)}) async {
    await Future.any([_welcome.future, ended]).timeout(wait, onTimeout: () {});
    final s = _program.state;
    if (s == 1 && !_ended.isCompleted) return;
    _end();
    throw PhoneRefused(s == 2 ? 'homeFull' : s == 3 ? 'homeOff' : 'homeGone');
  }

  void _drain() {
    for (var next = _program.take(); next != null; next = _program.take()) {
      final (what, bytes) = next;
      if (_ended.isCompleted) continue;
      if (what == HomeProgram.app) {
        _frames.add(bytes);
      } else {
        _socket.add(bytes);
      }
    }
    if (_program.state != 0 && !_welcome.isCompleted) _welcome.complete();
  }

  void _end() {
    if (_ended.isCompleted) return;
    _ended.complete();
    _clock.cancel();
    final s = _program.state; // closing doesn't change why the radio said no
    if (s != 0 && !_welcome.isCompleted) _welcome.complete();
    if (_using == this) {
      _using = null;
      _program.give(HomeProgram.closed);
      _drain();
    }
    _socket.destroy();
    unawaited(_frames.close());
  }

  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  Future<void> get ended => _ended.future;
  @override
  Future<void> send(Uint8List frame) async {
    if (_ended.isCompleted) throw const SocketException.closed();
    _program.give(HomeProgram.app, frame);
    _drain();
  }

  @override
  Future<void> close() async => _end();
}

class FoundHome {
  final String address, name;
  const FoundHome(this.address, this.name);
}

/// Asks everyone on this WiFi whether they are a home radio.
Stream<FoundHome> findHomes({Duration wait = const Duration(seconds: 5), int port = homePort, List<String> also = const []}) async* {
  final RawDatagramSocket s;
  try {
    s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  } on SocketException catch (_) {
    return;
  }
  s.broadcastEnabled = true;
  // To everyone, and to everyone on each network this phone is on. Some phones only send one of the two.
  final to = {'255.255.255.255', ...also};
  try {
    for (final n in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in n.addresses) {
        final p = a.rawAddress;
        if (p[0] == 10 || (p[0] == 172 && p[1] >= 16 && p[1] < 32) || (p[0] == 192 && p[1] == 168)) to.add('${p[0]}.${p[1]}.${p[2]}.255');
      }
    }
  } on SocketException catch (_) {}
  void ask() {
    for (final a in to) {
      try {
        s.send(utf8.encode(_question), InternetAddress(a), port);
      } on SocketException catch (_) {}
    }
  }

  ask();
  final again = Timer.periodic(const Duration(seconds: 1), (_) => ask()), enough = Timer(wait, s.close), seen = <String>{};
  try {
    await for (final e in s.handleError((Object _) {})) {
      if (e != RawSocketEvent.read) continue;
      final d = s.receive();
      if (d == null) continue;
      final words = utf8.decode(d.data, allowMalformed: true), at = '${d.address.address}:${d.port}';
      if (words.startsWith(_answer) && seen.add(at)) yield FoundHome(at, words.substring(_answer.length));
    }
  } finally {
    again.cancel();
    enough.cancel();
    s.close();
  }
}
