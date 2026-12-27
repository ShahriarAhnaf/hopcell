// The recovery code of a tower, in a file that only opens with its owner's password. The tower's part
// is in core/src/box.cpp: it gives the code once, and keeps nothing that the code can be read from.
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import 'radio/frames.dart';

/// A file that only opens with a password. The recovery code and the backup of a tower are both kept in one.
/// Without the password, not even the tower's name can be read in it.
class LockedFile {
  final String kind; // its first words. A file of another kind doesn't open, whatever its password
  final int most; // bytes that are locked in it
  const LockedFile(this.kind, this.most);

  static const leastPassword = 10;

  /// Slow on purpose, so that guessing passwords is slow too: 64 MB of memory and 3 rounds for each guess.
  static Future<Uint8List> _keyOf(String password, List<int> salt) async {
    Future<Uint8List> work() async {
      final k = await const DartArgon2id(parallelism: 1, memory: 65536, iterations: 3, hashLength: 32).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
      return Uint8List.fromList(await k.extractBytes());
    }
    return Isolate.run(work);
  }

  static final _cipher = DartAesGcm.with256bits();
  List<int> get _mark => utf8.encode('$kind 1');

  Future<String> lock(Map<String, dynamic> what, String password) async {
    final r = Random.secure(), salt = List.generate(16, (_) => r.nextInt(256)), nonce = List.generate(12, (_) => r.nextInt(256));
    final box = await _cipher.encrypt(utf8.encode(jsonEncode(what)), secretKey: SecretKey(await _keyOf(password, salt)), nonce: nonce, aad: _mark);
    return jsonEncode({kind: 1, 'salt': hex(salt), 'nonce': hex(nonce), 'locked': hex([...box.cipherText, ...box.mac.bytes])});
  }

  /// Whether a file is one at all.
  bool isOne(String file) => _parts(file) != null;

  (List<int>, List<int>, List<int>)? _parts(String file) {
    try {
      final j = jsonDecode(file) as Map<String, dynamic>;
      final salt = j['salt'] as String, nonce = j['nonce'] as String, locked = j['locked'] as String;
      if (j[kind] != 1 || !isHex(salt, 16) || !isHex(nonce, 12) || locked.length < 34 || locked.length > 2 * most || !isHex(locked, locked.length ~/ 2)) return null;
      return (unhex(salt), unhex(nonce), unhex(locked));
    } catch (_) {
      return null;
    }
  }

  /// Null: another password, or the file was changed.
  Future<Map<String, dynamic>?> open(String file, String password) async {
    final p = _parts(file);
    if (p == null) return null;
    final (salt, nonce, locked) = p;
    try {
      final plain = await _cipher.decrypt(SecretBox(locked.sublist(0, locked.length - 16), nonce: nonce, mac: Mac(locked.sublist(locked.length - 16))), secretKey: SecretKey(await _keyOf(password, salt)), aad: _mark);
      return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }
}

class RecoveryCode {
  final String key, code, name; // of the tower
  const RecoveryCode(this.key, this.code, this.name);

  static const _file = LockedFile('HopCell tower recovery', 1000);
  static bool _good(String key, String code) => RegExp(r'^[0-9a-f]{64}$').hasMatch(key) && RegExp(r'^[0-9a-f]{40}$').hasMatch(code);

  /// What the tower says to "own code".
  static RecoveryCode? read(List<String> lines) {
    for (final l in lines) {
      if (l.trim().split('|') case ['code', final k, final c, final n] when _good(k, c)) return RecoveryCode(k, c, n);
    }
    return null;
  }

  Future<String> lock(String password) => _file.lock({'key': key, 'code': code, 'name': name}, password);
  static bool isOne(String file) => _file.isOne(file);

  /// Null: another password, or the file was changed.
  static Future<RecoveryCode?> open(String file, String password) async => switch (await _file.open(file, password)) {
    {'key': final String key, 'code': final String code, 'name': final String name} when _good(key, code) => RecoveryCode(key, code, name),
    _ => null,
  };
}
