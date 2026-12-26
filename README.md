# HopCell

A design for solar-powered towers that add long-range WiFi (HaLow) and recorded voice messages to an existing [MeshCore](https://github.com/meshcore-dev/MeshCore) LoRa text network. It needs no internet, cellular service or central server.

**This is a design on paper.** Nothing has been built or radio-tested yet. Range, capacity and solar figures are estimates. HopCell does not call 911.

![The four levels of the network and what each one carries](images/levels.png)

| Within reach | Radio | What works |
|---|---|---|
| Same HaLow tower | HaLow | Text and voice messages |
| Linked HaLow towers | HaLow | Text and voice messages |
| Across the region | LoRa, through MeshCore | Text |
| No tower at all | LoRa, radio to radio | Text, if close enough |

Live voice is kept for admins in emergencies.

- **[White paper](WHITEPAPER.md):** a short overview with diagrams
- **[Specification](SPEC.md):** the full design, test plan and open questions
- **[Simulations](sims/):** the scripts behind the reach and capacity estimates

HopCell is not affiliated with the MeshCore project.

## Licence

[MIT](LICENSE)
