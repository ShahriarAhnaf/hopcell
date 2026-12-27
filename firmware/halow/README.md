# HopCell firmware for towers and radios

**Not yet run on real hardware.** It builds, and the same program passes its tests in simulation. The step-by-step guide is in the [wiki](https://github.com/bclml/hopcell/wiki/Install-the-firmware).

One program does both jobs. A new board is a radio; `role tower` makes it a tower, after a check of its parts (`core/src/parts.cpp`).

It has text, recorded voice, small files, live voice for admins in an emergency, groups, held messages, linked towers, battery rules, updates over the air, Bluetooth for the app, MeshCore over a LoRa board, a placement test, and parts you can wire to pins you choose.

## Hardware

Only parts found in [Canada's Radio Equipment List](https://sms-sgs.ic.gc.ca/equipmentSearch/searchRadioEquipments), checked on 2026-12-26:

| Part | Model | Certification number |
|---|---|---|
| HaLow | Quectel FGH100M-H, as on Seeed's Wio-WM6108 board | IC: 10224A-026FGH100MH |
| Processor, 8 MB of flash or more | Espressif ESP32-S3-WROOM-1 or 1U, as on the ESP32-S3-DevKitC-1 | IC: 21098-ESPS3WROOM1 or 21098-ESPS3WROOMU |
| LoRa (optional) | RAK4630, as on the RAK4631 | IC: 25908-RAK4630 |

**Not supported, because we did not find them in the list:** the Seeed XIAO ESP32-S3 and Heltec's LoRa boards. A maker may have certified one under another name. If its label has an "IC:" number, look it up.

### What keeps it legal

- The build stops for any HaLow module, processor type or channel that isn't in [canada.h](../../core/include/hopcell/canada.h).
- The driver is given only the certified channels between 920 and 928 MHz, and at most 27 dBm.
- The HaLow radio stays off until you read the "IC:" number on the module and type it in.

The firmware can't check these. They are up to you:
- **Antenna:** 2.5 dBi or less, of a type covered by Quectel's certificate. We have not seen the certificate's antenna list, so ask Quectel or the seller.
- **Processor board:** the program can't tell a WROOM-1 module from another ESP32-S3 board. Read its label.
- **Selling or giving away finished radios:** certified modules don't make the finished product certified. That needs its own check with a test lab or ISED.

## Wiring

See the [wiki](https://github.com/bclml/hopcell/wiki/Hardware-and-wiring). **Always connect the antennas before turning it on.**

## LoRa board

It runs MeshCore's own [KISS modem](https://github.com/meshcore-dev/MeshCore) firmware. MeshCore's RAK4631 build talks over USB, so the release has the same program built to use the TX1 and RX1 wires (pins 16 and 15) at 115200 baud.

## Build it

With ESP-IDF 5.4.4, in this folder:

```
idf.py build
```

The [build file](../../.github/workflows/build.yml) shows how the two download files are made. `version.txt` holds the version: the date and that day's release number, such as `2026.12.27-1`. It must go up for an update to spread.

## Limits

- 20 HaLow connections for each tower, set by the driver. Linked towers count.
- Each tower can join one other tower. Many can join the same one.
- Someone holding the board can copy its key, unless its **key lock** is on. Type `lock` over USB to read about it. It is permanent, and hasn't been tried on a real board. Even with it, someone who loads their own program can get the key: secure boot is off.
