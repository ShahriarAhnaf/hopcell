// HopCell's own look: colours, shapes and the small parts every screen shares.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Barlow, by Jeremy Tribby, is free to share as long as its licence comes with it.
void addFontLicence() => LicenseRegistry.addLicense(() async* {
  yield LicenseEntryWithLineBreaks(['Barlow'], await rootBundle.loadString('fonts/OFL-Barlow.txt'));
  yield const LicenseEntryWithLineBreaks(['libsodium'], _sodium);
});

/// The locks in libhopcell.so.
const _sodium = '''
ISC License

Copyright (c) 2013-2024
Frank Denis <j at pureftpd dot org>

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
''';

/// Hexagons are towers and groups. Circles are people.
class Look {
  final Color bg, card, ink, soft, line, pine, onPine, mist, blaze, onBlaze, ok, red;
  const Look._({
    required this.bg, required this.card, required this.ink, required this.soft, required this.line, required this.pine,
    required this.onPine, required this.mist, required this.blaze, required this.onBlaze, required this.ok, required this.red,
  });

  /// Plain white, or plain black at night, with nothing behind the text.
  static const day = Look._(
    bg: Color(0xFFFFFFFF), card: Color(0xFFFFFFFF), ink: Color(0xFF0F2A27), soft: Color(0xFF50655F), line: Color(0xFFDDE2E0), pine: Color(0xFF12564B),
    onPine: Color(0xFFF4FAF7), mist: Color(0xFFD3E3DD), blaze: Color(0xFFC9410B), onBlaze: Color(0xFFFFFFFF), ok: Color(0xFF1E7F45), red: Color(0xFFB3231B),
  );
  static const night = Look._(
    bg: Color(0xFF121212), card: Color(0xFF121212), ink: Color(0xFFE6F0EC), soft: Color(0xFF9DB3AC), line: Color(0xFF333837), pine: Color(0xFF7CCBB4),
    onPine: Color(0xFF08231D), mist: Color(0xFF1D3A34), blaze: Color(0xFFFF8A4C), onBlaze: Color(0xFF2B0F00), ok: Color(0xFF6BD492), red: Color(0xFFFF8379),
  );
  static Look of(BuildContext c) => Theme.of(c).brightness == Brightness.dark ? night : day;

  ColorScheme get scheme => ColorScheme(
    brightness: this == night ? Brightness.dark : Brightness.light,
    primary: pine, onPrimary: onPine, primaryContainer: mist, onPrimaryContainer: ink,
    secondary: blaze, onSecondary: onBlaze, secondaryContainer: mist, onSecondaryContainer: ink,
    tertiary: blaze, onTertiary: onBlaze, tertiaryContainer: mist, onTertiaryContainer: ink,
    error: red, onError: card, errorContainer: Color.alphaBlend(red.withValues(alpha: .16), card), onErrorContainer: ink,
    surface: bg, onSurface: ink, onSurfaceVariant: soft,
    surfaceContainerLowest: card, surfaceContainerLow: card, surfaceContainer: card, surfaceContainerHigh: card, surfaceContainerHighest: mist,
    outline: soft, outlineVariant: line, inverseSurface: ink, onInverseSurface: bg, inversePrimary: mist,
  );
}

ThemeData hopTheme(Look l) {
  final s = l.scheme, square = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  const button = TextStyle(fontFamily: 'Barlow', fontSize: 16.5, fontWeight: FontWeight.w600);
  const padding = EdgeInsets.symmetric(horizontal: 20, vertical: 13);
  final base = ThemeData(colorScheme: s, fontFamily: 'Barlow', scaffoldBackgroundColor: l.bg);
  OutlineInputBorder edge(Color c, [double w = 1]) => OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: c, width: w));
  return base.copyWith(
    textTheme: base.textTheme.copyWith(bodyMedium: base.textTheme.bodyMedium!.copyWith(fontSize: 15.5), bodyLarge: base.textTheme.bodyLarge!.copyWith(fontSize: 16.5)),
    appBarTheme: AppBarTheme(backgroundColor: l.bg, foregroundColor: l.ink, elevation: 0, scrolledUnderElevation: 0, titleTextStyle: TextStyle(fontFamily: _titles, fontSize: 23, fontWeight: FontWeight.w700, color: l.ink)),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(shape: square, textStyle: button, padding: padding, minimumSize: const Size(48, 48))),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(shape: square, textStyle: button, padding: padding, minimumSize: const Size(48, 48), side: BorderSide(color: l.soft), foregroundColor: l.ink)),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(shape: square, textStyle: button)),
    floatingActionButtonTheme: FloatingActionButtonThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)), backgroundColor: l.pine, foregroundColor: l.onPine, extendedTextStyle: button),
    inputDecorationTheme: InputDecorationTheme(filled: true, fillColor: l.card, border: edge(l.line), enabledBorder: edge(l.line), focusedBorder: edge(l.pine, 1.5)),
    cardTheme: CardThemeData(color: l.card, elevation: 0, margin: const EdgeInsets.symmetric(vertical: 5), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
    chipTheme: base.chipTheme.copyWith(backgroundColor: l.card, side: BorderSide(color: l.line), shape: square),
    dialogTheme: DialogThemeData(backgroundColor: l.card),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: l.card),
    dividerTheme: DividerThemeData(color: l.line),
    snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, shape: square),
  );
}

const _titles = 'Barlow Semi Condensed';
TextStyle bigTitle(BuildContext c) => TextStyle(fontFamily: _titles, fontSize: 32, height: 1.1, fontWeight: FontWeight.w700, letterSpacing: -.5, color: Look.of(c).ink);
TextStyle smallTitle(BuildContext c) => TextStyle(fontFamily: _titles, fontSize: 20, fontWeight: FontWeight.w700, color: Look.of(c).ink);
TextStyle rowTitle(BuildContext c) => TextStyle(fontFamily: 'Barlow', fontSize: 17, fontWeight: FontWeight.w600, color: Look.of(c).ink);
TextStyle softText(BuildContext c, [double size = 14.5]) => TextStyle(fontFamily: 'Barlow', fontWeight: FontWeight.w400, letterSpacing: 0, fontSize: size, height: 1.3, color: Look.of(c).soft);

/// The person asked their phone for large text.
bool bigLetters(BuildContext c) => MediaQuery.textScalerOf(c).scale(10) > 13;

/// A hexagon with rounded corners, filling [s].
Path hexagon(Size s) {
  final w = s.width / 100, h = s.height / 100;
  return Path()
    ..moveTo(42 * w, 6.5 * h)
    ..quadraticBezierTo(50 * w, 2 * h, 58 * w, 6.5 * h)
    ..lineTo(86 * w, 22.5 * h)
    ..quadraticBezierTo(92 * w, 26 * h, 92 * w, 33 * h)
    ..lineTo(92 * w, 67 * h)
    ..quadraticBezierTo(92 * w, 74 * h, 86 * w, 77.5 * h)
    ..lineTo(58 * w, 93.5 * h)
    ..quadraticBezierTo(50 * w, 98 * h, 42 * w, 93.5 * h)
    ..lineTo(14 * w, 77.5 * h)
    ..quadraticBezierTo(8 * w, 74 * h, 8 * w, 67 * h)
    ..lineTo(8 * w, 33 * h)
    ..quadraticBezierTo(8 * w, 26 * h, 14 * w, 22.5 * h)
    ..close();
}

class HexPainter extends CustomPainter {
  final Color color;
  final Color? ring;
  const HexPainter(this.color, {this.ring});
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(hexagon(size), Paint()..color = color..isAntiAlias = true);
    if (ring == null) return;
    canvas.save();
    canvas.translate(size.width * .045, size.height * .045);
    canvas.drawPath(hexagon(size * .91), Paint()..color = ring!..style = PaintingStyle.stroke..strokeWidth = 2.5);
    canvas.restore();
  }

  @override
  bool shouldRepaint(HexPainter old) => old.color != color || old.ring != ring;
}

/// A tower, a radio or a group.
class HexIcon extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final double size;
  const HexIcon(this.icon, {super.key, this.color, this.size = 50});
  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(painter: HexPainter(color ?? l.pine), child: Icon(icon, size: size * .46, color: color == l.red ? l.card : l.onPine)),
    );
  }
}

/// A person.
class PersonIcon extends StatelessWidget {
  final String name;
  final double size;
  final Color? color, ring;
  const PersonIcon(this.name, {super.key, this.size = 48, this.color, this.ring});

  static String initials(String name) {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return '?';
    final a = words.first.characters;
    if (words.length > 1) return (a.first + words[1].characters.first).toUpperCase();
    return a.take(2).toString().toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color ?? l.mist, border: ring == null ? null : Border.all(color: ring!, width: 2.5)),
      child: ExcludeSemantics(
        child: Text(initials(name), maxLines: 1, textScaler: TextScaler.noScaling, style: TextStyle(fontSize: size * .34, fontWeight: FontWeight.w700, color: l.pine)),
      ),
    );
  }
}

/// Five bars, like a phone.
class Bars extends StatelessWidget {
  final int bars;
  final double height;
  final Color? color;
  const Bars(this.bars, {super.key, this.height = 20, this.color});
  @override
  Widget build(BuildContext context) {
    final c = color ?? Look.of(context).ok;
    return SizedBox(
      height: height,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 1; i <= 5; i++)
            Container(
              width: height / 4.4,
              height: height * (.2 + i * .16),
              margin: EdgeInsets.only(right: i == 5 ? 0 : height * .11),
              decoration: BoxDecoration(color: i <= bars ? c : c.withValues(alpha: .25), borderRadius: BorderRadius.circular(1 + height / 40)),
            ),
        ],
      ),
    );
  }
}

class CountBadge extends StatelessWidget {
  final int count;
  const CountBadge(this.count, {super.key});
  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Container(
      constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: l.blaze, borderRadius: BorderRadius.circular(11)),
      child: Text(count > 99 ? '99+' : '$count', semanticsLabel: '$count new', style: TextStyle(fontSize: 13, height: 1.2, fontWeight: FontWeight.w700, color: l.onBlaze)),
    );
  }
}

/// Rows that belong together.
class Panel extends StatelessWidget {
  final List<Widget> children;
  final EdgeInsets? margin; // without one it goes from edge to edge
  const Panel({super.key, required this.children, this.margin});
  @override
  Widget build(BuildContext context) => Padding(
    padding: margin ?? EdgeInsets.zero,
    child: Material(
      color: Look.of(context).card,
      borderRadius: margin == null ? null : BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[if (i > 0) Divider(height: 1, thickness: 1, color: Look.of(context).line), children[i]],
        ],
      ),
    ),
  );
}

class PanelRow extends StatelessWidget {
  final Widget? leading, trailing;
  final String title;
  final String? about;
  final VoidCallback? onTap, onLongPress;
  final bool strong;
  /// Explains something, so its text may take a second line. A list of names and messages keeps to one.
  final bool explains;
  const PanelRow({super.key, this.leading, required this.title, this.about, this.trailing, this.onTap, this.onLongPress, this.strong = false, this.explains = false});
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    onLongPress: onLongPress,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          if (leading != null) ...[leading!, const SizedBox(width: 14)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, maxLines: explains || bigLetters(context) ? 2 : 1, overflow: TextOverflow.ellipsis, style: rowTitle(context)),
                if (about != null && about!.isNotEmpty)
                  Text(
                    about!,
                    maxLines: explains || leading is Icon || bigLetters(context) ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: strong ? softText(context).copyWith(color: Look.of(context).ink, fontWeight: FontWeight.w600) : softText(context),
                  ),
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 12), trailing!],
        ],
      ),
    ),
  );
}

/// "4:02" today, "Fri" this week, then the date.
String shortTime(BuildContext c, DateTime t) {
  final now = DateTime.now(), m = MaterialLocalizations.of(c);
  if (now.year == t.year && now.month == t.month && now.day == t.day) return m.formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(c));
  if (t.isBefore(now) && now.difference(t).inDays < 6) return const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][t.weekday - 1];
  return m.formatShortMonthDay(t);
}
