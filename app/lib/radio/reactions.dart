// Emoji reactions. MeshCore has none of its own, so apps send them as a short text that points at a message.
// Two ways are in use:  r:HASH:NUMBER  from MeshCore Open, and  EMOJI, a new line, HASH  from MeshCore One.
import 'dart:convert';

import 'package:characters/characters.dart';
import 'package:crypto/crypto.dart';

import '../places.dart';
import 'frames.dart';

/// NUMBER is a place in this list, so its order can never change.
final _emoji = (
  '👍 ❤️ 😂 🎉 👏 🔥 😀 😃 😄 😁 😅 😂 🤣 😊 😇 🙂 🙃 😉 😌 😍 '
  '🥰 😘 😗 😙 😚 😋 😛 😝 😜 🤪 🤨 🧐 🤓 😎 🥸 🤩 🥳 😏 😒 😞 '
  '😔 😟 😕 🙁 😣 😖 😫 😩 🥺 😢 😭 😤 😠 😡 🤬 🤯 😳 🥵 🥶 😱 '
  '😨 😰 😥 😓 🤗 🤔 🤭 🤫 🤥 😶 👍 👎 👊 ✊ 🤛 🤜 🤞 ✌️ 🤟 🤘 '
  '👌 🤌 🤏 👈 👉 👆 👇 ☝️ 👋 🤚 🖐️ ✋ 🖖 👏 🙌 👐 🤲 🤝 🙏 ✍️ '
  '💅 🤳 💪 ❤️ 🧡 💛 💚 💙 💜 🖤 🤍 🤎 💔 ❤️‍🔥 ❤️‍🩹 💕 💞 💓 💗 💖 '
  '💘 💝 💟 💌 💢 💥 💫 💦 💨 🕳️ 💬 👁️‍🗨️ 🗨️ 🗯️ 💭 🎉 🎊 🎈 🎁 🎀 '
  '🪅 🪆 🏆 🥇 🥈 🥉 ⚽ ⚾ 🥎 🏀 🏐 🏈 🏉 🎾 🥏 🎳 🏏 🏑 🏒 🥍 '
  '🏓 🏸 🥊 🥋 🥅 ⛳ 🔥 ⭐ 🌟 ✨ ⚡ 💡 🔦 🏮 🪔 📱 💻 ⌚ 📷 📺 '
  '📻 🎵 🎶 🚀'
).split(' ');

/// What can be picked. A few are in the list twice.
final List<String> reactionChoices = _emoji.toSet().toList();

class Reaction {
  final String emoji, hash;
  final bool _short; // the r: kind
  final String? to; // some say whose message it is about
  Reaction._(this.emoji, this.hash, this._short, [this.to]);

  /// Null: an ordinary text.
  static Reaction? read(String text) {
    final a = RegExp(r'^r:([0-9a-f]{4}):([0-9a-f]{2})$').firstMatch(text);
    if (a != null) {
      final n = int.parse(a[2]!, radix: 16);
      return n < _emoji.length ? Reaction._(_emoji[n], a[1]!, true) : null;
    }
    final lines = text.split('\n');
    if (lines.length != 2 || !RegExp(r'^[0-9a-tv-zA-TV-Z]{8}$').hasMatch(lines[1])) return null;
    final name = RegExp(r'@\[(.*)\]').firstMatch(lines[0]);
    final emoji = name == null ? lines[0] : lines[0].replaceFirst(name[0]!, '');
    if (emoji.characters.length != 1 || !(emoji.runes.first >= 0x2000 || emoji.runes.any((r) => r == 0xFE0F || r == 0x20E3))) return null;
    return Reaction._(emoji, lines[1].toLowerCase(), false, name?[1]);
  }

  /// The text that puts [emoji] on a message, in the form most apps read. [who] as in [isFor].
  static String write(String emoji, int stamp, String? who, String text) =>
      'r:${_shortHash('$stamp${who ?? ''}${text.length > 5 ? text.substring(0, 5) : text}')}:${_emoji.indexOf(emoji).toRadixString(16).padLeft(2, '0')}';

  /// Whether it is about this message. [who] wrote it, or null in a conversation between two people.
  bool isFor(int stamp, String? who, String text) {
    if (to != null && who != null && to != who) return false;
    final bare = text.replaceFirst(RegExp(r'^@\[[^\]]*\] '), ''); // some leave out whom it answers
    return {text, bare}.any((t) => hash == (_short ? _shortHash('$stamp${who ?? ''}${t.length > 5 ? t.substring(0, 5) : t}') : _longHash(t, stamp)));
  }

  /// The last 16 bits of the number that Dart gives a text on a phone.
  static String _shortHash(String s) {
    var h = 0;
    for (final c in s.codeUnits) {
      h = (h + c) & 0xFFFFFFFF;
      h = (h + (h << 10)) & 0xFFFFFFFF;
      h ^= h >> 6;
    }
    h = (h + (h << 3)) & 0xFFFFFFFF;
    h ^= h >> 11;
    h = (h + (h << 15)) & 0xFFFFFFFF;
    return (h & 0xFFFF).toRadixString(16).padLeft(4, '0');
  }

  /// The first 40 bits of a SHA-256, five for each letter.
  static String _longHash(String text, int stamp) {
    final b = sha256.convert([...utf8.encode(text), ...le32(stamp)]).bytes;
    var n = 0;
    for (var i = 0; i < 5; i++) {
      n = n << 8 | b[i];
    }
    return [for (var i = 7; i >= 0; i--) '0123456789abcdefghjkmnpqrstvwxyz'[n >> (i * 5) & 31]].join();
  }
}

/// What to show for a text: a reaction to a message that isn't here is put in words.
String shown(String text) {
  final r = Reaction.read(text), l = readLive(text);
  if (r != null) return 'Reacted ${r.emoji}';
  if (text == liveEnd) return 'Stopped sharing where they are';
  if (l != null) return 'Live location: ${inNumbers(l.$1)}, within ${l.$2} m. Shared for ${l.$3.inMinutes} more min';
  return readLine(text) != null ? 'A line on the map' : text;
}
