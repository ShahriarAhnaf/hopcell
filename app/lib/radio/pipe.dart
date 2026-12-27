// The ways to reach a radio: Bluetooth, a USB cable, or the local network.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// Carries whole frames to and from one radio.
abstract class Pipe {
  Stream<Uint8List> get frames;

  /// Completes when the connection ends, whoever ended it.
  Future<void> get ended;
  Future<void> send(Uint8List frame);

  /// Quicker, but uses more of the phone's battery. For uploads.
  Future<void> hurry(bool yes) async {}
  Future<void> close();
}

class FoundRadio {
  final String address, name;
  final int rssi;
  FoundRadio(this.address, this.name, this.rssi);
}

class PhoneRefused implements Exception {
  final String code;
  PhoneRefused(this.code);
  @override
  String toString() => 'PhoneRefused($code)';
}

/// The phone's own Bluetooth and USB. The other half is in Bluetooth.kt and Usb.kt.
class Ports {
  Ports._();
  static final Ports instance = Ports._();
  static const _bluetooth = MethodChannel('hopcell/bluetooth'), _usb = MethodChannel('hopcell/usb');
  late final Stream<Map<Object?, Object?>> _news = const EventChannel('hopcell/news').receiveBroadcastStream().map((e) => e as Map<Object?, Object?>).asBroadcastStream();

  static Future<T?> _call<T>(MethodChannel c, String what, [Object? with_]) async {
    try {
      return await c.invokeMethod<T>(what, with_);
    } on PlatformException catch (e) {
      throw PhoneRefused(e.code);
    }
  }

  /// Whether Bluetooth is on, now and whenever it changes.
  Stream<bool> power() async* {
    yield await _call<bool>(_bluetooth, 'power') ?? false;
    yield* _news.where((e) => e['what'] == 'power').map((e) => e['on']! as bool);
  }

  Future<void> turnOn() => _call<void>(_bluetooth, 'turnOn');

  /// Radios nearby, until nobody listens. Asks for permission the first time.
  Stream<FoundRadio> look() {
    late final StreamController<FoundRadio> out;
    StreamSubscription<Map<Object?, Object?>>? sub;
    out = StreamController(
      onListen: () async {
        sub = _news.where((e) => e['what'] == 'found').listen((e) => out.add(FoundRadio(e['address']! as String, e['name']! as String, e['rssi']! as int)));
        try {
          await _call<void>(_bluetooth, 'look');
        } catch (e) {
          out.addError(e);
        }
      },
      onCancel: () async {
        await sub?.cancel();
        await _call<void>(_bluetooth, 'stopLooking');
      },
    );
    return out.stream;
  }

  Future<List<(String, String)>> usbDevices() async => [
    for (final d in await _call<List<Object?>>(_usb, 'list') ?? const []) ((d! as Map)['id'] as String, d['name'] as String),
  ];
}

/// Bluetooth: each frame is one message, so nothing has to be put together.
class BluetoothPipe extends Pipe {
  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  final _ended = Completer<void>();
  late final StreamSubscription<Map<Object?, Object?>> _sub;
  BluetoothPipe._() {
    _sub = Ports.instance._news.listen((e) {
      if (e['what'] == 'frame') _frames.add(e['bytes']! as Uint8List);
      if (e['what'] == 'lost') unawaited(_end());
    });
  }

  /// The phone may show its pairing question meanwhile, so this can take a while.
  static Future<BluetoothPipe> open(String address) async {
    final p = BluetoothPipe._();
    try {
      await Ports._call<void>(Ports._bluetooth, 'connect', address);
      return p;
    } catch (_) {
      await p._end();
      rethrow;
    }
  }

  /// Stops a connection that never finished.
  static Future<void> giveUp() => Ports._call<void>(Ports._bluetooth, 'disconnect');

  Future<void> _end() async {
    if (_ended.isCompleted) return;
    _ended.complete();
    await _sub.cancel();
    await _frames.close();
  }

  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  Future<void> get ended => _ended.future;
  @override
  Future<void> send(Uint8List frame) => Ports._call<void>(Ports._bluetooth, 'send', frame);
  @override
  Future<void> hurry(bool yes) => Ports._call<void>(Ports._bluetooth, 'hurry', yes);
  @override
  Future<void> close() async {
    await Ports._call<void>(Ports._bluetooth, 'disconnect');
    await _end();
  }
}

/// On a cable or network the bytes just flow, so each frame has a mark and its length in front.
class FrameSplitter {
  static const toRadio = 0x3C, fromRadio = 0x3E;
  final void Function(Uint8List frame) onFrame;
  final _have = <int>[];
  FrameSplitter(this.onFrame);

  static Uint8List wrap(Uint8List f) => Uint8List.fromList([toRadio, f.length & 255, f.length >> 8, ...f]);

  void add(List<int> bytes) {
    _have.addAll(bytes);
    while (true) {
      final start = _have.indexOf(fromRadio);
      if (start < 0) return _have.clear(); // a radio may print other things on the same cable
      if (start > 0) _have.removeRange(0, start);
      if (_have.length < 3) return;
      final n = _have[1] | _have[2] << 8;
      if (n == 0 || n > 512) {
        _have.removeAt(0);
        continue;
      }
      if (_have.length < 3 + n) return;
      final f = Uint8List.fromList(_have.sublist(3, 3 + n));
      _have.removeRange(0, 3 + n);
      onFrame(f);
    }
  }
}

class NetworkPipe extends Pipe {
  final Socket _socket;
  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  final _ended = Completer<void>();
  NetworkPipe._(this._socket) {
    final split = FrameSplitter(_frames.add);
    _socket.listen(split.add, onError: (Object _) => _end(), onDone: _end, cancelOnError: true);
    unawaited(_socket.done.then((_) => _end(), onError: (Object _) => _end()));
  }

  static Future<NetworkPipe> open(String host, int port) async => NetworkPipe._(await Socket.connect(host, port, timeout: const Duration(seconds: 10)));

  void _end() {
    if (_ended.isCompleted) return;
    _ended.complete();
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
    _socket.add(FrameSplitter.wrap(frame));
    await _socket.flush();
  }

  @override
  Future<void> close() async => _end();
}

class UsbPipe extends Pipe {
  final _frames = StreamController<Uint8List>.broadcast(sync: true);
  final _ended = Completer<void>();
  late final StreamSubscription<Map<Object?, Object?>> _sub;
  UsbPipe._() {
    final split = FrameSplitter(_frames.add);
    _sub = Ports.instance._news.listen((e) {
      if (e['what'] == 'usb') split.add(e['bytes']! as Uint8List);
      if (e['what'] == 'usbLost') unawaited(_end());
    });
  }

  static Future<UsbPipe> open(String id) async {
    final p = UsbPipe._();
    try {
      await Ports._call<void>(Ports._usb, 'open', id);
      return p;
    } catch (_) {
      await p._end();
      rethrow;
    }
  }

  Future<void> _end() async {
    if (_ended.isCompleted) return;
    _ended.complete();
    await _sub.cancel();
    await _frames.close();
  }

  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  Future<void> get ended => _ended.future;
  @override
  Future<void> send(Uint8List frame) => Ports._call<void>(Ports._usb, 'send', FrameSplitter.wrap(frame));
  @override
  Future<void> close() async {
    await Ports._call<void>(Ports._usb, 'close');
    await _end();
  }
}
