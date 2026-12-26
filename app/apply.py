"""Turns a copy of MeshCore Open into the HopCell app: python apply.py <folder>

Every change to their files is here. Each must match exactly once, so a new version of theirs that
no longer fits stops the build instead of making a broken app."""
import pathlib
import shutil
import sys

here = pathlib.Path(__file__).resolve().parent
app = pathlib.Path(sys.argv[1])


def edit(name, *changes):
    path = app / name
    text = path.read_text(encoding="utf-8")
    for old, new in changes:
        assert text.count(old) == 1, f"{name}: found {text.count(old)} times: {old[:60]!r}"
        text = text.replace(old, new)
    path.write_text(text, encoding="utf-8", newline="\n")


shutil.copytree(here / "lib/hopcell", app / "lib/hopcell", dirs_exist_ok=True)
shutil.copytree(here / "test/hopcell", app / "test/hopcell", dirs_exist_ok=True)
(app / "android/app/src/main/hopcell").mkdir(exist_ok=True)
shutil.copy(here / "android/CMakeLists.txt", app / "android/app/src/main/hopcell/CMakeLists.txt")

edit("pubspec.yaml", ("  chess_vectors_flutter: ^1.1.0\n", "  chess_vectors_flutter: ^1.1.0\n  record: ^7.2.0\n  flutter_pcm_sound: ^3.3.3\n"))
edit("lib/main.dart",
     ("import 'games/chess/chess_link.dart';\n", "import 'games/chess/chess_link.dart';\nimport 'hopcell/link.dart';\n"),
     ("  final networkMapUploadService = NetworkMapUploadService(\n", "  HopCellLink.instance.attach(connector);\n\n  final networkMapUploadService = NetworkMapUploadService(\n"))
edit("lib/widgets/quick_switch_bar.dart",
     ("import '../l10n/l10n.dart';\n", "import '../hopcell/screens.dart';\nimport '../l10n/l10n.dart';\n"),
     ("                onDestinationSelected: onDestinationSelected,\n", "                onDestinationSelected: (i) => i == 3 ? openHopCell(context) : onDestinationSelected(i),\n"),
     ("                    label: context.l10n.nav_map,\n                  ),\n", "                    label: context.l10n.nav_map,\n                  ),\n                  const NavigationDestination(icon: Icon(Icons.record_voice_over), label: 'HopCell'),\n"))
edit("lib/widgets/app_bar.dart",
     ("import '../l10n/l10n.dart';\n", "import '../hopcell/screens.dart';\nimport '../l10n/l10n.dart';\n"),
     ("                  if (showBattery) BatteryIndicator(connector: connector),\n", "                  const TowerSignal(),\n                  if (showBattery) BatteryIndicator(connector: connector),\n"))
edit("lib/screens/settings_screen.dart",
     ("import '../l10n/l10n.dart';\n", "import '../hopcell/screens.dart';\nimport '../l10n/l10n.dart';\n"),
     ("            // ABOUT\n", "            const SectionHeader('HopCell'),\n            MeshCard(\n              padding: EdgeInsets.zero,\n              child: MeshNavTile(\n                icon: Icons.record_voice_over,\n                title: 'Voice, pins, updates and reports',\n                onTap: () => openHopCell(context),\n              ),\n            ),\n\n            // ABOUT\n"))
edit("lib/screens/connect_screen.dart",
     ("  Widget build(BuildContext context) {\n    final l10n = context.l10n;\n    final state", "  Widget build(BuildContext context) {\n    // Once per start: is there a newer app?\n    WidgetsBinding.instance.addPostFrameCallback((_) => AppUpdate.tell(context));\n    final l10n = context.l10n;\n    final state"),
     ("import '../l10n/l10n.dart';\n", "import '../hopcell/screens.dart';\nimport '../l10n/l10n.dart';\n"),
     # No ads: theirs is a shop link, with its text looked up on the internet at every start.
     ("import '../widgets/get_node_banner.dart';\n", ""),
     ("      bottomNavigationBar: const GetNodeBanner(),\n", "      bottomNavigationBar: const SafeArea(top: false, child: SizedBox.shrink()),\n"))
for name in ("lib/widgets/get_node_banner.dart", "lib/services/node_banner_service.dart",
             "test/widgets/get_node_banner_test.dart", "test/services/node_banner_service_test.dart"):
    (app / name).unlink()
for path in (app / "lib").rglob("*.dart"):
    text = path.read_text(encoding="utf-8")
    assert not any(x in text for x in ("GetNodeBanner", "NodeBannerService", "_banner.meshcoreopen.org")), f"{path}: an ad"
edit("android/app/src/main/AndroidManifest.xml",
     ('android:label="MeshCore Open"', 'android:label="HopCell"'),
     ('    <uses-permission android:name="android.permission.CAMERA"/>\n', '    <uses-permission android:name="android.permission.CAMERA"/>\n    <uses-permission android:name="android.permission.RECORD_AUDIO"/>\n'))
edit("android/app/build.gradle.kts",
     ('applicationId = "com.meshcore.meshcore_open"', 'applicationId = "io.github.bclml.hopcell"'),
     ("    signingConfigs {\n        create", '    externalNativeBuild {\n        cmake {\n            path = file("src/main/hopcell/CMakeLists.txt")\n        }\n    }\n\n    signingConfigs {\n        create'))
print("HopCell added")
