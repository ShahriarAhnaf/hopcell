# HopCell app

What HopCell adds to [MeshCore Open](https://github.com/zjs81/meshcore-open), an open-source MeshCore app. It isn't a copy of that app: `apply.py` adds these files to one exact version of it, set in the [build file](../.github/workflows/build.yml).

Get it from the [latest release](https://github.com/bclml/hopcell/releases/latest). How to use it is in the [wiki](https://github.com/bclml/hopcell/wiki/The-phone-app). It is for Android phones with a 64-bit ARM processor.

| File | What it does |
|---|---|
| `lib/hopcell/link.dart` | Talks to HopCell radios, records and plays voice |
| `lib/hopcell/screens.dart` | Every HopCell screen |
| `lib/hopcell/opus.dart` | The Opus voice library |
| `test/hopcell/` | Opens every screen with a pretend radio |
| `apply.py` | Adds all this to MeshCore Open |

## Build it

With Flutter 3.47.9 and Java 17:

```
git clone https://github.com/zjs81/meshcore-open
git -C meshcore-open checkout 57c07f5c3ea315882a41f05419d0b6f121810cff
python app/apply.py meshcore-open
cd meshcore-open
flutter pub get
flutter build apk --release --split-per-abi --target-platform android-arm64
```

## Licences

MeshCore Open is under the MIT licence, and its notice is in [LICENSE-meshcore-open](LICENSE-meshcore-open). Opus is under the BSD licence. HopCell's own files are MIT.
