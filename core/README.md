# HopCell core

The part of HopCell that decides who gets on the network, Winternet. It is plain C++17 with no radio code, so the same files run on a PC and on an ESP32-S3. All cryptography comes from [libsodium](https://libsodium.org).

| File | What it does |
|---|---|
| `pass` | Network keys: signed by the owner or an admin, tied to one radio's hardware ID |
| `notice` | Remove, ban, unban, revoke and restore, as signed notices that can arrive in any order |
| `join` | The encrypted join between a radio and a tower, access requests and their limits |
| `crypto` | A thin wrapper over libsodium |

## Build and test

Linux:

```sh
sudo apt install cmake g++ pkg-config libsodium-dev
cmake -S core -B build && cmake --build build && ctest --test-dir build --output-on-failure
```

Windows, with Visual Studio 2022 Build Tools and libsodium's `msvc` release unpacked:

```sh
cmake -S core -B build -A x64 -DSODIUM_DIR=<folder with include and x64>
cmake --build build --config Release
build\Release\hopcell_tests.exe
```

ESP32-S3: `pio run -d firmware/selftest -t upload -t monitor` runs the same tests on the board.

## Not done yet

- Saving keys and notices to flash
- HaLow, LoRa and MeshCore
- Voice, private groups and emergency messages
- An independent security review. Don't rely on this code yet.
