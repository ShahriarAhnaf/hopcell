// Text messages, kept on the phone: one file for each conversation.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

enum Sent { no, waiting, sent, delivered, failed }

/// How far a message came: through how many repeaters or towers.
String hopsInWords(int n) => n == 1 ? '1 hop' : '$n hops';

class Message {
  final bool mine;
  final String who, text;
  final DateTime at;
  final int stamp; // the time that went over the air, so the same text isn't kept twice
  final bool command; // to or from a repeater's command line
  final String hops; // empty: mine, or from before the app kept it
  Sent state;
  int ack;
  final Map<String, List<String>> reactions; // an emoji, and who sent it
  Message({required this.mine, required this.who, required this.text, required this.at, required this.stamp, this.command = false, this.hops = '', this.state = Sent.no, this.ack = 0, Map<String, List<String>>? reactions}) : reactions = reactions ?? {};

  Map<String, Object?> get saved => {'mine': mine, 'who': who, 'text': text, 'at': at.millisecondsSinceEpoch, 'stamp': stamp, if (command) 'command': true, if (hops.isNotEmpty) 'hops': hops, 'state': state.index, if (ack != 0) 'ack': ack, if (reactions.isNotEmpty) 'reactions': reactions};
  static Message load(Map<String, dynamic> j) {
    final state = Sent.values[j['state'] as int];
    return Message(
      mine: j['mine'] as bool, who: j['who'] as String, text: j['text'] as String, at: DateTime.fromMillisecondsSinceEpoch(j['at'] as int), stamp: j['stamp'] as int,
      command: j['command'] == true, hops: j['hops'] as String? ?? '', state: state == Sent.waiting ? Sent.failed : state, // the app stopped before the radio took it
      ack: j['ack'] as int? ?? 0,
      reactions: {for (final e in (j['reactions'] as Map? ?? const {}).entries) e.key as String: (e.value as List).cast<String>().toList()},
    );
  }
}

class Conversation {
  final List<Message> messages = [];
  int unread = 0;
  Message? get last => messages.where((m) => !m.command).lastOrNull;
}

class Saved {
  static const most = 2000; // messages in one conversation
  final Map<String, Conversation> conversations = {};
  Map<String, dynamic> app = {}; // the last radio, its contacts and channels, and choices
  void Function(String what)? onProblem;

  Conversation of(String id) => conversations[id] ??= Conversation();

  Future<Directory> _folder() async => Directory('${(await getApplicationSupportDirectory()).path}/hopcell_messages').create(recursive: true);

  Future<void> load() async {
    try {
      await for (final f in (await _folder()).list()) {
        if (f is! File || !f.path.endsWith('.json')) continue;
        final name = f.uri.pathSegments.last.replaceFirst('.json', '');
        try {
          final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
          if (name == 'app') {
            app = j;
            continue;
          }
          of(name)
            ..unread = j['unread'] as int
            ..messages.insertAll(0, [for (final m in j['messages'] as List) Message.load(m as Map<String, dynamic>)]);
        } catch (e) {
          onProblem?.call('A saved conversation is damaged'); // it stays on the phone, under another name
          await f.rename('${f.path}.damaged');
        }
      }
    } catch (e) {
      onProblem?.call('Messages not loaded: ${e.runtimeType}');
    }
  }

  final Set<String> _changed = {};
  Timer? _soon;
  Future<void> _writing = Future.value();

  /// Written a moment later, so many changes at once are one write.
  void changed(String id) {
    _changed.add(id);
    _soon ??= Timer(const Duration(milliseconds: 300), () => unawaited(write()));
  }

  Future<void> write() {
    _soon?.cancel();
    _soon = null;
    final now = _changed.toList();
    _changed.clear();
    return _writing = _writing.then((_) async {
      for (final id in now) {
        final c = conversations[id];
        if (c != null && c.messages.length > most) c.messages.removeRange(0, c.messages.length - most);
        final text = jsonEncode(id == 'app' ? app : {'unread': c?.unread ?? 0, 'messages': [for (final m in c?.messages ?? <Message>[]) m.saved]});
        try {
          // A new file first, so a phone that dies halfway still has the old one.
          final path = '${(await _folder()).path}/$id.json';
          await File('$path.new').writeAsString(text, flush: true);
          await File('$path.new').rename(path);
        } catch (e) {
          onProblem?.call('Messages not saved: ${e.runtimeType}');
        }
      }
    });
  }

  Future<void> remove(String id) async {
    conversations.remove(id);
    _changed.remove(id);
    await _writing;
    final f = File('${(await _folder()).path}/$id.json');
    if (await f.exists()) await f.delete();
  }
}
