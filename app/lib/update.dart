// Updates the app: gets the new version from GitHub, checks it, and opens Android's installer.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'link.dart';

const _repo = 'bclml/hopcell';

class AppUpdate extends ChangeNotifier {
  AppUpdate._();
  static final AppUpdate instance = AppUpdate._();
  static const _installer = MethodChannel('hopcell/update');
  static http.Client Function() client = http.Client.new;

  String? newer, wrong;
  double? progress; // while it is being downloaded
  bool busy = false;
  int size = 0;
  Uri? _from;
  String _sha256 = '';

  /// Looks for a newer version, over the phone's own internet.
  Future<void> check() async {
    if (busy) return;
    final c = client();
    try {
      final r = await c.get(Uri.parse('https://api.github.com/repos/$_repo/releases/latest'), headers: {'Accept': 'application/vnd.github+json'}).timeout(const Duration(seconds: 10));
      if (r.statusCode != 200) return;
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final tag = (j['tag_name'] as String).replaceFirst('v', '');
      if (!isNewer(tag, (await PackageInfo.fromPlatform()).version)) {
        newer = null;
        await _clean();
        return;
      }
      final app = (j['assets'] as List).cast<Map<String, dynamic>>().firstWhere((a) => a['name'] == 'hopcell.apk');
      final from = app['browser_download_url'] as String, digest = app['digest'] as String;
      if (!from.startsWith('https://github.com/$_repo/releases/download/') || !RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(digest)) return;
      _from = Uri.parse(from);
      _sha256 = digest.substring(7);
      size = app['size'] as int;
      newer = tag;
    } catch (e) {
      HopCellLink.instance.event('App update check failed: ${e.runtimeType}');
    } finally {
      c.close();
      notifyListeners();
    }
  }

  /// A version is the date and that day's release number, such as 2026.12.27-1. The first ones were 1.0.1 to 1.0.9.
  static bool isNewer(String a, String b) {
    List<int> n(String s) => s.split(RegExp('[.-]')).map((x) => int.tryParse(x) ?? 0).toList();
    final x = n(a), y = n(b);
    for (var i = 0; i < 4; i++) {
      final p = i < x.length ? x[i] : 0, q = i < y.length ? y[i] : 0;
      if (p != q) return p > q;
    }
    return false;
  }

  Future<Directory> _folder() async => Directory('${(await getTemporaryDirectory()).path}/update');
  Future<void> _clean() async {
    final d = await _folder();
    if (await d.exists()) await d.delete(recursive: true);
  }

  /// Downloads the new version and opens the installer. What was already downloaded is kept.
  Future<void> install() async {
    if (busy || newer == null) return;
    busy = true;
    wrong = null;
    progress = 0;
    notifyListeners();
    try {
      final file = File('${(await _folder()).path}/hopcell-$newer.apk');
      await file.parent.create(recursive: true);
      if (!await file.exists() || await file.length() != size) await _download(file);
      progress = null;
      notifyListeners();
      if ((await sha256.bind(file.openRead()).first).toString() != _sha256) {
        await file.delete();
        wrong = 'The download was damaged. Try again.';
        return;
      }
      await _installer.invokeMethod<void>('install', file.path);
    } on PlatformException catch (e) {
      HopCellLink.instance.event('Installer did not open: ${e.code}');
      wrong = 'The installer didn\'t open. Try again.';
    } catch (e) {
      HopCellLink.instance.event('App update failed: ${e.runtimeType}');
      wrong = 'The download stopped. Try again and it goes on from there.';
    } finally {
      busy = false;
      progress = null;
      notifyListeners();
    }
  }

  static Duration pause = const Duration(seconds: 3);

  /// A phone's internet comes and goes. Goes on by itself as long as something still arrives now and then.
  Future<void> _download(File file) async {
    for (var failures = 0; ; ) {
      final before = await file.exists() ? await file.length() : 0;
      try {
        return await _part(file);
      } catch (e) {
        failures = await file.exists() && await file.length() > before ? 1 : failures + 1;
        if (failures >= 10) rethrow;
        HopCellLink.instance.event('Download goes on after: ${e.runtimeType}');
        await Future<void>.delayed(pause * failures);
      }
    }
  }

  Future<void> _part(File file) async {
    var have = await file.exists() ? await file.length() : 0;
    if (have >= size) have = 0;
    final c = client();
    IOSink? out;
    try {
      final ask = http.Request('GET', _from!);
      if (have > 0) ask.headers['Range'] = 'bytes=$have-';
      final r = await c.send(ask).timeout(const Duration(seconds: 30));
      if (r.statusCode != 200 && r.statusCode != 206) throw HttpException('${r.statusCode}');
      if (r.statusCode == 200) have = 0;
      out = file.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
      var shown = 0;
      await for (final part in r.stream.timeout(const Duration(seconds: 30))) {
        out.add(part);
        have += part.length;
        if (have > size) throw const HttpException('too long');
        final percent = have * 100 ~/ size;
        if (percent == shown) continue;
        shown = percent;
        progress = have / size;
        await out.flush();
        notifyListeners();
      }
      if (have != size) throw const HttpException('too short');
    } finally {
      await out?.close();
      c.close();
    }
  }
}
