// How the LoRa board gets a new program over its two wires. Also built into the tests of the core.
//
// Every message starts with "HC" and what it is. The answer starts with the same three bytes, then 0
// for good, then a number. All numbers have their lowest byte first.
//   0: which version?                                  answer: the version
//   1: start. Version, size, sha256                    answer: 0
//   2: a piece. Crc of the rest, place, the piece      answer: the place of the next piece
//   3: all sent                                        answer: 0, and it starts again
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include "layout.h"

constexpr uint8_t PROGRAM_COMMAND = 0x60;  // MeshCore's own modem doesn't know it, and says so

// Flash: read(at, to, n), write(at, from, n), flush(). Hash: a class with update(p, n) and done(to).
template <class Flash, class Hash>
class ProgramTaker {
 public:
  ProgramTaker(Flash& flash, uint32_t version) : flash_(flash), version_(version) {}

  // Returns the size of the answer, or 0 if it isn't for us. `out` holds 8 bytes.
  size_t take(const uint8_t* in, size_t n, uint8_t* out, bool& restart) {
    restart = false;
    if (n < 3 || in[0] != 'H' || in[1] != 'C') return 0;
    memcpy(out, in, 3);
    uint32_t number = 0;
    bool good = false;
    const uint8_t* p = in + 3;
    n -= 3;
    if (in[2] == 0 && n == 0) {
      good = true;
      number = version_;
    } else if (in[2] == 1 && n == 40) {
      size_ = u32(p + 4);
      good = size_ > 256 && size_ <= PROGRAM_MAX;
      if (!good) size_ = 0;
      memcpy(hash_, p + 8, 32);
      next_ = 0;
    } else if (in[2] == 2 && n > 8 && size_) {
      const uint32_t at = u32(p + 4);
      const uint32_t len = uint32_t(n - 8);
      if (crc_more(0, p + 4, unsigned(n - 4)) == u32(p) && at == next_ && len <= size_ - next_) {
        flash_.write(NEXT_AT + at, p + 8, len);
        next_ += len;
      }
      // Also after a piece that was damaged or came twice: this is where to go on.
      good = true;
      number = next_;
    } else if (in[2] == 3 && n == 0 && size_ && next_ == size_) {
      good = restart = finish();
      size_ = 0;
    }
    out[3] = good ? 0 : 1;
    for (int i = 0; i < 4; i++) out[4 + i] = uint8_t(number >> (8 * i));
    return 8;
  }

 private:
  static uint32_t u32(const uint8_t* p) { return uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24; }

  bool finish() {
    // The start program copies whole pages, so the end of the last one is empty.
    uint8_t b[256], hash[32];
    memset(b, 0xFF, sizeof(b));
    for (uint32_t at = size_; at % PAGE;) {
      const uint32_t k = sizeof(b) - at % sizeof(b);
      flash_.write(NEXT_AT + at, b, k);
      at += k;
    }
    flash_.flush();
    Hash h;
    unsigned crc = 0;
    for (uint32_t at = 0; at < size_;) {
      const uint32_t k = size_ - at < sizeof(b) ? size_ - at : uint32_t(sizeof(b));
      flash_.read(NEXT_AT + at, b, k);
      h.update(b, k);
      crc = crc_more(crc, b, k);
      at += k;
    }
    h.done(hash);
    if (memcmp(hash, hash_, 32) != 0) return false;
    struct mark m = {MARK_MAGIC, size_, crc, 0}, back;
    m.check = crc_more(0, reinterpret_cast<const uint8_t*>(&m), 12);
    flash_.write(MARK_AT, reinterpret_cast<const uint8_t*>(&m), sizeof(m));
    flash_.flush();
    flash_.read(MARK_AT, reinterpret_cast<uint8_t*>(&back), sizeof(back));
    return memcmp(&m, &back, sizeof(m)) == 0;
  }

  Flash& flash_;
  uint32_t version_, size_ = 0, next_ = 0;
  uint8_t hash_[32] = {};
};
