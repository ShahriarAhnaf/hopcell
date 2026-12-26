# Simulations

Rough models of radio reach and channel capacity, written while the design was changing. They use no real terrain, so treat the results as comparisons, not coverage promises.

- `sim6.py`: HaLow reach and clusters (specification section 9.2). `sim.py` holds the shared radio model.
- `cap7.py`: live voice capacity on one HaLow channel (section 9.3).
- `sim2.py` to `sim5b.py`, `diam.py`: earlier designs, plus helpers that `sim6.py` uses.

They need Python with NumPy, and a folder holding `nodes.db` and `gui_settings.json` from mcIRC, named in the `HOPCELL_NODES` environment variable. `cap7.py` needs neither.

**No node data is included.** It contains people's home locations, so never commit it. Results shift as that data changes.
