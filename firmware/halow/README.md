# HaLow firmware for towers and radios

**Not yet run on real hardware.** It compiles, and the same program passes its tests in simulation.

What it does now:
- A radio finds the tower, asks for access, and joins once an admin approves it.
- A ban disconnects a radio and keeps it out, even after the radio is wiped or the tower loses power.

What it doesn't do yet: text, voice, linking towers, battery rules, or the phone app.

## Hardware

Only parts found in [Canada's Radio Equipment List](https://sms-sgs.ic.gc.ca/equipmentSearch/searchRadioEquipments), checked on 2026-12-26:

| Part | Model | Certification number |
|---|---|---|
| HaLow | Quectel FGH100M-H, as on Seeed's Wio-WM6108 board | IC: 10224A-026FGH100MH |
| Processor | Espressif ESP32-S3-WROOM-1, as on the ESP32-S3-DevKitC-1 | IC: 21098-ESPS3WROOM1 |
| LoRa | RAK4630, as on the RAK4631 | IC: 25908-RAK4630 |

The LoRa part needs no HopCell firmware: use [MeshCore](https://github.com/meshcore-dev/MeshCore)'s own RAK4631 firmware.

**Not supported, because we did not find them in the list:** the Seeed XIAO ESP32-S3, which Seeed's own HaLow guide uses, and Heltec's LoRa boards. A maker may have certified one under another name. If its label has an "IC:" number, look it up.

### What keeps it legal

- The build stops for any HaLow module, processor type or channel that isn't in [canada.h](../../core/include/hopcell/canada.h).
- The driver is given only the certified channels between 920 and 928 MHz.
- Power is capped at 27 dBm.
- The radio stays off until you read the "IC:" number on the HaLow module and type it in.

The firmware can't check these. They are up to you:
- **Antenna:** 2.5 dBi or less, of a type covered by Quectel's certificate. We have not seen the certificate's antenna list, so ask Quectel or the seller before transmitting.
- **Processor board:** the program can't tell a WROOM-1 module from another ESP32-S3 board. Read its label.
- **Selling or giving away finished radios:** certified modules don't make the finished product certified. That needs its own check with a test lab or ISED.

## Wiring

Between the ESP32-S3-DevKitC-1 and the HaLow board. This wiring has not been tried yet.

| HaLow board | ESP32-S3 pin |
|---|---|
| RESET_N | 4 |
| WAKE | 5 |
| BUSY | 6 |
| SPI CS | 10 |
| SPI MOSI | 11 |
| SPI SCK | 12 |
| SPI MISO | 13 |
| SPI IRQ | 14 |
| 3.3 V, 5 V, GND | 3V3, 5V, GND (Seeed says all three are needed) |

**Always connect the antenna before turning it on.** Transmitting without one can damage the module.

## Get the firmware

Download `hopcell-tower` and `hopcell-radio` from the latest successful [build](https://github.com/bclml/hopcell/actions), then:

```
esptool.py --chip esp32s3 write_flash 0x0 hopcell-tower.bin
```

This file starts at address 0 and **erases saved keys and bans**. It is for a new board only. To update a working tower, build it and use `idf.py app-flash`.

To build it yourself, with ESP-IDF 5.4.4 and in this folder:

```
idf.py -D SDKCONFIG_DEFAULTS="sdkconfig.defaults;sdkconfig.tower" build
```

## Set up a network

Type commands into the board's UART port at 115200 baud. `hopcell_admin` is built with the [core](../../core/) and runs on the owner's computer.

1. **Owner's computer:** `hopcell_admin new owner.txt`. Keep that file private, offline and backed up. It can't be replaced.
2. **Every board:** `label <IC number>`, then restart it. Then `time <seconds since 1970>`, which is needed after every restart.
3. **Tower:** type `id`. On the computer, run `hopcell_admin tower owner.txt <signing key> <hardware ID> <name>`, then type the line it prints into the tower. That line holds a network secret, so don't send it over the internet.
4. **Radio:** type the `owner ...` line from step 1, then `name <your name>`. It shows a code.
5. **Tower:** type `requests`. Check the code with the person. On the computer, run `hopcell_admin key owner.txt <key> <tag> user <name>`, then type the line it prints into the tower. The radio connects within about a minute.

To ban someone: `hopcell_admin notice owner.txt ban <key> <tag> <reason>`, then type the line it prints into every tower. Towers don't pass bans to each other yet.

Other commands: `status`, and `decline <code>` on a tower.

## Known limits

- Keys are not encrypted in the board's memory. Someone who takes a tower can read its secrets.
- The HaLow password is public. It only turns on HaLow's own encryption. The network key decides who may join.
- The driver calls its access point mode, which towers use, an early version that may change.
- No independent security review has been done.
