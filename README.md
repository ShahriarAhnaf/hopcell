# HopCell

**[Winternet](https://github.com/bclml/winternet)** links different kinds of wireless connection, such as HaLow, LoRa and ham radio, into one network that is separate from the regular internet. **HopCell** is a set of radios and an app that connect to it.

A design that adds long-range WiFi (HaLow) and recorded voice messages to an existing [MeshCore](https://github.com/meshcore-dev/MeshCore) LoRa text network. It needs no internet, cellular service or central server.

**This is a first test version.** The firmware and app are ready to try on real radios, but they have only been tested in simulation, and there has been no outside security review. Range, capacity and solar figures are estimates. **HopCell does not call 911.**

**[Download](https://github.com/bclml/hopcell/releases/latest)** · **[Guide with pictures](https://github.com/bclml/hopcell/wiki)** · **[Report a problem](https://github.com/bclml/hopcell/issues)**

![The four levels of the network and what each one carries](images/levels.png)

| Within reach | Radio | What works |
|---|---|---|
| Same HaLow tower | HaLow | Text, voice messages and small files |
| Linked HaLow towers | HaLow | Text, voice messages and small files |
| Across the region | LoRa, through MeshCore | Text |
| No tower at all | LoRa, radio to radio | Text, if close enough |

Live voice is kept for admins in emergencies.

Joining over HaLow needs a key from an admin, tied to one radio. A banned radio can't rejoin, even after it is wiped.

People can carry any of three companions, and all of them can text each other:

| Companion | HaLow tower in range | Only a LoRa tower in range | No tower in range |
|---|---|---|---|
| LoRa only (any MeshCore companion) | Text | Text | Text, direct only |
| HaLow only | Text and voice | Nothing | Nothing |
| LoRa and HaLow (recommended) | Text and voice | Text | Text, direct only |

- **[White paper](WHITEPAPER.md):** a short overview with diagrams
- **[Specification](SPEC.md):** the full design, test plan and open questions
- **[Core code](core/):** all the rules, with tests
- **[Firmware](firmware/halow/):** for towers and radios, only on hardware certified in Canada
- **[App](app/):** for Android, with its own design. Its radio code comes from MeshCore Open
- **[Simulations](sims/):** the scripts behind the reach and capacity estimates

HopCell and Winternet are not affiliated with the MeshCore project.

## Licence

[MIT](LICENSE)
