# HopCell app

The HopCell app has its own design. The code that talks to radios comes from [MeshCore Open](https://github.com/zjs81/meshcore-open), an open-source MeshCore app: `apply.py` adds these files to one exact version of it, set in the [build file](../.github/workflows/build.yml). Less-used screens, such as repeater settings, are MeshCore Open's own, in HopCell's colours.

Get it from the [latest release](https://github.com/bclml/hopcell/releases/latest). How to use it is in the [wiki](https://github.com/bclml/hopcell/wiki/The-phone-app).

| File | What it does |
|---|---|
| `lib/hopcell/link.dart` | Talks to HopCell radios, records and plays voice |
| `lib/hopcell/look.dart` | Colours, lettering and shapes |
| `lib/hopcell/home.dart` | The four tabs: Chats, Talk, Map and Radio |
| `lib/hopcell/connect.dart`, `chat.dart`, `map.dart` | Find your radio, a conversation, the map |
| `lib/hopcell/voice.dart` | Hold to talk |
| `lib/hopcell/files.dart` | Choosing, shrinking and saving small files |
| `lib/hopcell/update.dart` | Updates the app |
| `lib/hopcell/data_dot.dart` | The dot that flashes when data arrives |
| `lib/hopcell/screens.dart` | Signal, access, pins, updates and the other radio screens |
| `lib/hopcell/opus.dart` | The Opus voice library |
| `test/hopcell/` | Opens every screen with a pretend radio |
| `fonts/get.sh` | Fetches the Barlow font |
| `icon/make.py` | Draws the app's icon |
| `apply.py` | Adds all this to MeshCore Open |

## Build it

With Flutter 3.47.9, Java 17, and Python with Pillow:

```
git clone https://github.com/zjs81/meshcore-open
git -C meshcore-open checkout 57c07f5c3ea315882a41f05419d0b6f121810cff
bash app/fonts/get.sh
python app/apply.py meshcore-open
cd meshcore-open
flutter pub get
flutter build apk --release
```

## Licences

MeshCore Open is under the MIT licence, and its notice is in [LICENSE-meshcore-open](LICENSE-meshcore-open). Opus is under the BSD licence. The Barlow font is under the SIL Open Font Licence, which is included in the app. HopCell's own files are MIT.
