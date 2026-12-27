"""Changes MeshCore's modem in the folder that is given, so that a tower can update it."""
import pathlib
import shutil
import sys

here, there = pathlib.Path(__file__).parent, pathlib.Path(sys.argv[1])
modem = there / "examples/kiss_modem"
for f in ("layout.h", "program.h", "hopcell_program.cpp"):
    shutil.copy(here / f, modem / f)


def change(path, *pairs):
    s = path.read_text()
    for old, new in pairs:
        assert s.count(old) == 1, (path, old)
        s = s.replace(old, new)
    path.write_text(s)


change(modem / "KissModem.cpp",
       ('#include "KissModem.h"\n', '#include "KissModem.h"\n\nsize_t hopcell_program(const uint8_t* in, size_t n, uint8_t* out, bool& restart);\n'),
       ("  switch (sub_cmd) {\n    case HW_CMD_GET_IDENTITY:", """  if (sub_cmd == 0x60) {
    uint8_t out[8];
    bool restart = false;
    const size_t n = hopcell_program(data, len, out, restart);
    if (n) {
      writeHardwareFrame(HW_RESP(sub_cmd), out, n);
      if (restart) {
        _serial.flush();
        delay(50);
        _board.reboot();
      }
      return;
    }
  }
  switch (sub_cmd) {
    case HW_CMD_GET_IDENTITY:"""))
ld = (there / "boards/nrf52840_s140_v6.ld").read_text()
old = "ORIGIN = 0x26000, LENGTH = 0xED000 - 0x26000"
assert ld.count(old) == 1
(there / "boards/hopcell.ld").write_text(ld.replace(old, "ORIGIN = 0x27000, LENGTH = 0x62000"))
change(there / "variants/rak4631/platformio.ini",
       ("[env:RAK_4631_kiss_modem]\nextends = rak4631\n", "[env:RAK_4631_kiss_modem]\nextends = rak4631\nboard_build.ldscript = boards/hopcell.ld\n"))
# MeshCore's settings for Canada and the United States, instead of Europe's.
change(there / "platformio.ini", ("LORA_FREQ=869.618", "LORA_FREQ=910.525"), ("LORA_SF=8", "LORA_SF=7"))
