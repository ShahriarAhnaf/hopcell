// Goes into MeshCore's modem, so that a tower can give it a new version. See program.h.
#include <Arduino.h>
#include <SHA256.h>
#include <InternalFileSystem.h>
#include "flash/flash_nrf5x.h"
#include "program.h"

struct BoardFlash {
  void read(uint32_t at, uint8_t* to, uint32_t n) { flash_nrf5x_read(to, at, n); }
  void write(uint32_t at, const uint8_t* from, uint32_t n) { flash_nrf5x_write(at, from, n); }
  void flush() { flash_nrf5x_flush(); }
};
struct BoardHash {
  SHA256 sha;
  void update(const uint8_t* p, size_t n) { sha.update(p, n); }
  void done(uint8_t* to) { sha.finalize(to, 32); }
};
static BoardFlash flash;
static ProgramTaker<BoardFlash, BoardHash> taker(flash, HOPCELL_LORA_VERSION);

// Put on it another way than the USB drive, its boot program checks a sum that would no longer fit.
static bool sum_is_checked() {
  const uint16_t* settings = (const uint16_t*)0xFF000;
  return settings[0] == 1 && settings[1] != 0;
}

size_t hopcell_program(const uint8_t* in, size_t n, uint8_t* out, bool& restart) {
  if (n >= 3 && in[2] == 1 && sum_is_checked()) n = 3;  // refused, for its size
  return taker.take(in, n, out, restart);
}
