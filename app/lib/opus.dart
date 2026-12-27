// The voice codec, a C library that Android's build adds (libopus.so), called directly.
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _CreateEncC = Pointer<Void> Function(Int32, Int32, Int32, Pointer<Int32>);
typedef _CreateEnc = Pointer<Void> Function(int, int, int, Pointer<Int32>);
typedef _CreateDecC = Pointer<Void> Function(Int32, Int32, Pointer<Int32>);
typedef _CreateDec = Pointer<Void> Function(int, int, Pointer<Int32>);
typedef _EncodeC = Int32 Function(Pointer<Void>, Pointer<Int16>, Int32, Pointer<Uint8>, Int32);
typedef _Encode = int Function(Pointer<Void>, Pointer<Int16>, int, Pointer<Uint8>, int);
typedef _DecodeC = Int32 Function(Pointer<Void>, Pointer<Uint8>, Int32, Pointer<Int16>, Int32, Int32);
typedef _Decode = int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<Int16>, int, int);
typedef _CtlC = Int32 Function(Pointer<Void>, Int32, VarArgs<(Int32,)>);
typedef _Ctl = int Function(Pointer<Void>, int, int);

/// Opus voice, 16 kHz, 60 ms a piece: the same form as in the radio. A
/// recording is a row of pieces, each with one byte in front for its length.
class Opus {
  static const int rate = 16000;
  static const int piece = rate * 60 ~/ 1000;
  static const int maxBytes = 40800;

  static final DynamicLibrary _lib = DynamicLibrary.open('libopus.so');
  static final _encode = _lib.lookupFunction<_EncodeC, _Encode>('opus_encode');
  static final _decode = _lib.lookupFunction<_DecodeC, _Decode>('opus_decode');

  final Pointer<Void> _enc;
  final Pointer<Void> _dec;
  final Pointer<Int16> _pcm = calloc<Int16>(piece * 2);
  final Pointer<Uint8> _out = calloc<Uint8>(256);

  Opus._(this._enc, this._dec);

  static Opus? _one;
  static Opus get instance => _one ??= _open();

  static Opus _open() {
    final error = calloc<Int32>();
    try {
      const voice = 2048;
      final enc = _lib.lookupFunction<_CreateEncC, _CreateEnc>('opus_encoder_create')(rate, 1, voice, error);
      if (error.value != 0) throw StateError('Opus encoder: ${error.value}');
      final dec = _lib.lookupFunction<_CreateDecC, _CreateDec>('opus_decoder_create')(rate, 1, error);
      if (error.value != 0) throw StateError('Opus decoder: ${error.value}');
      final ctl = _lib.lookupFunction<_CtlC, _Ctl>('opus_encoder_ctl');
      ctl(enc, 4002, 8000); // bits per second
      ctl(enc, 4024, 3001); // it is a voice
      return Opus._(enc, dec);
    } finally {
      calloc.free(error);
    }
  }

  /// One piece of 960 samples, with its length in front.
  Uint8List encode(Int16List samples) {
    _pcm.asTypedList(piece).setAll(0, samples);
    final n = _encode(_enc, _pcm, piece, _out, 255);
    if (n <= 0) return Uint8List(0);
    return Uint8List.fromList([n, ..._out.asTypedList(n)]);
  }

  Int16List decode(Uint8List sound) {
    final all = <int>[];
    for (var at = 0; at < sound.length;) {
      final n = sound[at++];
      if (n == 0 || at + n > sound.length) break;
      _out.asTypedList(256).setRange(0, n, sound, at);
      at += n;
      final got = _decode(_dec, _out, n, _pcm, piece * 2, 0);
      if (got > 0) all.addAll(_pcm.asTypedList(got));
    }
    return Int16List.fromList(all);
  }
}
