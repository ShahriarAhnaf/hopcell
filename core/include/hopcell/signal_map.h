// The signal map: how well LoRa and HaLow work in each square of about 100 metres, as people's radios found it.
// A place has one square for each of the two, so that neither hides the other.
//
// The phone app records it, a radio brings it to its tower over HaLow, and towers copy it from each other.
// The squares, the kinds of result and which one wins are those that MeshMapper publishes for its own map
// (wiki.meshmapper.net, "Coverage API"), so the two can be connected later. No code of it is used.
// MeshMapper knows LoRa only: HaLow squares must be left out of whatever goes there.
//
// For whoever changes this:
// - Merging must not depend on the order, or on hearing the same thing twice. That is what lets towers copy
//   from each other without a leader, and still all end up with the same map. See Square::merge.
// - The app has the same squares, parts and check in app/lib/signal_map.dart. Change both together.
// - A square says nothing about who was there, and only the day, not the time.
#pragma once
#include <algorithm>
#include <cstdint>
#include <vector>

#include "hopcell/bytes.h"

namespace hopcell {

struct Square {
  // What happened there. The numbers are MeshMapper's own.
  enum Kind : uint8_t {
    two_way = 1,     // a message was sent, and a repeater was heard passing it on
    sent = 2,        // a message arrived somewhere, but wasn't heard back. HopCell itself doesn't record this yet
    heard = 4,       // a repeater was heard, without sending anything
    found = 8,       // a repeater answered a direct question
    dead = 16,       // a repeater was heard, but it had no route
    dropped = 32,    // a message was sent, and nothing came back
  };
  // Added to the kinds of a HaLow square, which has only two of them. It is no kind itself.
  //   two_way: the radio was connected to a tower.   dropped: it looked for a tower, and found none.
  static constexpr uint8_t over_halow = 64;
  static constexpr int32_t max_y = 100000, max_x = 140625;  // the poles, and half way around the earth
  static constexpr int8_t no_signal = -128;
  static constexpr size_t size = 14;       // bytes, saved and over the air
  static constexpr uint16_t season = 90;   // days: see merge
  static constexpr uint16_t max_age = 365;

  int32_t y = 0, x = 0;       // latitude / 0.0009 and longitude / 0.00128, rounded down. 3 by 3 make a 300 m square
  Arr<3> who{};               // the start of the key of the repeater, or tower, with the best signal
  uint8_t who_size = 0;       // how much of it is known, 0 to 3
  uint8_t kinds = 0;          // every Kind that happened there, added together
  int8_t snr = no_signal;     // the best signal. LoRa: above the noise, in quarters of a dB. HaLow: in dBm
  uint16_t day = 0;           // the latest, in days since 1970

  bool halow() const { return (kinds & over_halow) != 0; }
  bool good(uint16_t today) const;
  bool merge(const Square& o);  // true if this one changed
  void write(Writer& w) const;
  static Square read(Reader& r);
};

class SignalMap {
 public:
  // It travels and is saved in this many parts, so a change moves a small part only.
  static constexpr size_t parts = 16;
  static constexpr size_t max_squares = 3000;  // 42 kB of the board's 256 kB for saved things
  static constexpr size_t in_packet = 80;      // the most squares in one HaLow packet

  static size_t part_of(int32_t y, int32_t x) { return size_t(uint32_t(y) * 7 + uint32_t(x)) & (parts - 1); }

  // Returns whether anything changed. When full, the square seen longest ago makes room.
  bool add(const Square& s, uint16_t today);
  // Forgets squares nobody has been to for a year.
  void drop_old(uint16_t today);
  void clear();
  // A board without extra memory keeps fewer.
  void limit(size_t most) { most_ = std::min(most, max_squares); }

  size_t size() const { return all_.size(); }
  const std::vector<Square>& all() const { return all_; }
  std::vector<Square> part(size_t n) const;
  uint32_t check(size_t n) const;  // equal checks: both have the same squares in this part

  Bytes save(size_t n) const;
  // Doesn't look at the day: after a power cut the clock can be behind. drop_old does, later.
  void load(const Bytes& saved);
  // Parts that changed since they were saved.
  uint16_t unsaved = 0;

 private:
  std::vector<Square> all_;  // in order of y, then x, then LoRa before HaLow
  size_t most_ = max_squares;
};

}  // namespace hopcell
