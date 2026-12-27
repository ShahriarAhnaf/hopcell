// Small files over HaLow, to a person or a group. Nothing that arrives is opened or shown by itself.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'link.dart';

const int maxFile = 100 * 1024;
const int maxFileName = 64;

class SmallFile {
  final String id, name;
  final Uint8List idBytes, from;
  final int place; // 255 for a person
  final bool mine;
  final DateTime sent;
  final Uint8List content;
  int have;
  int state; // mine: as the radio reports it, or 5 until it does
  bool seen;
  final int? hops; // towers it came through
  SmallFile({
    this.hops,
    required this.id,
    required this.idBytes,
    required this.from,
    required this.place,
    required this.name,
    required this.mine,
    required this.sent,
    required this.content,
    this.have = 0,
    this.state = 5,
    this.seen = false,
  });
  bool get complete => have == content.length;
  String get size => fileSize(content.length);
}

String fileSize(int n) => n < 1024 ? '$n bytes' : n < 1024 * 1024 ? '${(n / 1024).ceil()} KB' : '${(n / 1024 / 1024).toStringAsFixed(1)} MB';

/// The same rule as in the radio: one plain name, not a path.
bool goodFileName(String s) => s.isNotEmpty && utf8.encode(s).length <= maxFileName && !s.startsWith('.') && !RegExp(r'[\x00-\x1f\x7f/\\:*?"<>|]').hasMatch(s);

/// Makes a name fit that rule, and keeps its ending.
String cleanFileName(String s) {
  // Letters that turn text around could make "gpj.exe" look like "exe.jpg".
  var n = s.split(RegExp(r'[/\\]')).last.replaceAll(RegExp('[\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '').replaceAll(RegExp(r'[\x00-\x1f\x7f:*?"<>|]'), '_').replaceFirst(RegExp(r'^[.\s]+'), '').trim();
  if (n.isEmpty) n = 'file';
  final dot = n.lastIndexOf('.');
  final end = dot > 0 && utf8.encode(n.substring(dot)).length <= 12 ? n.substring(dot) : '';
  var start = n.substring(0, n.length - end.length);
  while (utf8.encode(start + end).length > maxFileName) {
    start = String.fromCharCodes(start.runes.toList()..removeLast());
  }
  return start + end;
}

/// A photo small enough to send. Where and when it was taken is left out.
Uint8List? shrinkPhoto(Uint8List photo) {
  final decoded = img.decodeImage(photo);
  if (decoded == null) return null;
  final whole = img.bakeOrientation(decoded)..exif = img.ExifData();
  for (final side in [1280, 960, 720, 480]) {
    final long = whole.width > whole.height ? whole.width : whole.height;
    final small = long <= side ? whole : img.copyResize(whole, width: whole.width >= whole.height ? side : null, height: whole.width >= whole.height ? null : side, interpolation: img.Interpolation.average);
    for (final quality in [75, 55]) {
      final jpg = img.encodeJpg(small, quality: quality);
      if (jpg.length <= maxFile) return jpg;
    }
  }
  return null;
}

/// Lets the person choose. Returns the file, or what went wrong, or neither if they changed their mind.
Future<((String, Uint8List)?, String?)> pickFile({required bool photo}) async {
  final most = HopCellLink.instance.fileMost;
  try {
    if (photo) {
      final p = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1280, maxHeight: 1280, imageQuality: 85, requestFullMetadata: false);
      if (p == null) return (null, null);
      final small = await compute(shrinkPhoto, await p.readAsBytes());
      if (small != null && small.length > most) return (null, most == 0 ? 'The joined networks voted for no files.' : 'That photo is ${fileSize(small.length)}. The joined networks agreed on ${most ~/ 1024} KB.');
      return small == null ? (null, 'That photo can\'t be made small enough.') : (('photo.jpg', small), null);
    }
    final f = await openFile();
    if (f == null) return (null, null);
    final size = await f.length();
    if (size > most) return (null, most == 0 ? 'The joined networks voted for no files.' : 'That file is ${fileSize(size)}. The limit is ${most ~/ 1024} KB.');
    if (size == 0) return (null, 'That file is empty.');
    return ((cleanFileName(f.name), await f.readAsBytes()), null);
  } catch (_) {
    return (null, 'That file can\'t be read.');
  }
}

/// Saves a copy without replacing anything. Returns its name, or null if the phone doesn't allow it.
Future<String?> saveCopy(SmallFile f, {Directory? into}) async {
  final folder = into ?? Directory('/storage/emulated/0/Download');
  final name = cleanFileName(f.name), dot = name.lastIndexOf('.');
  for (var n = 1; n < 100; n++) {
    final as = n == 1 ? name : dot > 0 ? '${name.substring(0, dot)} ($n)${name.substring(dot)}' : '$name ($n)';
    final to = File('${folder.path}/$as');
    try {
      if (await to.exists()) continue;
      await to.create(exclusive: true);
      await to.writeAsBytes(f.content, flush: true);
      return as;
    } catch (_) {
      return null;
    }
  }
  return null;
}

Future<void> shareFile(SmallFile f) async {
  final name = cleanFileName(f.name);
  await SharePlus.instance.share(ShareParams(files: [XFile.fromData(f.content, name: name, mimeType: 'application/octet-stream')], fileNameOverrides: [name]));
}

/// What can be done with a file: only ever after a tap.
void fileSheet(BuildContext context, SmallFile f, void Function(String) say) => unawaited(showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  builder: (sheet) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(title: Text(cleanFileName(f.name)), subtitle: Text(f.mine ? f.size : '${f.size}. Only open files from people you trust.')),
        ListTile(
          leading: const Icon(Icons.download_outlined),
          title: const Text('Save to Downloads'),
          onTap: () async {
            Navigator.pop(sheet);
            final as = await saveCopy(f);
            as == null ? say('This phone doesn\'t allow that. Use "Share" instead.') : say('Saved to Downloads as $as.');
          },
        ),
        ListTile(
          leading: const Icon(Icons.share_outlined),
          title: const Text('Share'),
          onTap: () {
            Navigator.pop(sheet);
            unawaited(shareFile(f).catchError((Object _) => say('That didn\'t work.')));
          },
        ),
      ],
    ),
  ),
));
