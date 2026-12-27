#include "hopcell/signal_map.h"

#include <tuple>

namespace hopcell {

namespace {
// 24 bits are enough for a square's number, and it can be below zero.
void write24(Writer& w, int32_t v) { w.u8(uint8_t(uint32_t(v) >> 16)); w.u16(uint16_t(uint32_t(v))); }
int32_t read24(Reader& r) {
  uint32_t v = uint32_t(r.u8()) << 16;
  v |= r.u16();
  return v & 0x800000 ? int32_t(v) - 0x1000000 : int32_t(v);
}
bool before(const Square& a, const Square& b) { return std::make_tuple(a.y, a.x, a.halow()) < std::make_tuple(b.y, b.x, b.halow()); }
// Which one goes first when it is full. Every tower must choose the same.
bool older(const Square& a, const Square& b) { return std::make_tuple(a.day, a.y, a.x, a.halow()) < std::make_tuple(b.day, b.y, b.x, b.halow()); }
}  // namespace

bool Square::good(uint16_t today) const {
  return y >= -max_y && y < max_y && x >= -max_x && x < max_x && (kinds & 63) != 0 && kinds < 128 && who_size <= 3 &&
         day <= today + 1 &&  // clocks differ a little around midnight
         day + max_age >= today;
}

// Within one season everything adds up: every kind, the best signal, the latest day. A result from a newer
// season replaces an older one, so a tower that was taken down doesn't stay on the map as good forever.
bool Square::merge(const Square& o) {
  if (o.day / season < day / season) return false;
  if (o.day / season > day / season) { *this = o; return true; }
  bool changed = false;
  if ((kinds | o.kinds) != kinds) { kinds |= o.kinds; changed = true; }
  // Equal signals are settled by the ID, so the order still doesn't matter.
  if (std::tie(o.snr, o.who_size, o.who) > std::tie(snr, who_size, who)) { snr = o.snr; who_size = o.who_size; who = o.who; changed = true; }
  if (o.day > day) { day = o.day; changed = true; }
  return changed;
}

void Square::write(Writer& w) const {
  write24(w, y);
  write24(w, x);
  w.arr(who);
  w.u8(who_size);
  w.u8(kinds);
  w.u8(uint8_t(snr));
  w.u16(day);
}

Square Square::read(Reader& r) {
  Square s;
  s.y = read24(r);
  s.x = read24(r);
  s.who = r.arr<3>();
  s.who_size = r.u8();
  s.kinds = r.u8();
  s.snr = int8_t(r.u8());
  s.day = r.u16();
  // Bytes that mean nothing would make two equal squares look different.
  for (size_t i = s.who_size; i < 3; i++) s.who[i] = 0;
  return s;
}

bool SignalMap::add(const Square& s, uint16_t today) {
  if (!s.good(today)) return false;
  const auto at = std::lower_bound(all_.begin(), all_.end(), s, before);
  const uint16_t bit = uint16_t(1u << part_of(s.y, s.x));
  if (at != all_.end() && at->y == s.y && at->x == s.x && at->halow() == s.halow()) {
    if (!at->merge(s)) return false;
    unsaved |= bit;
    return true;
  }
  if (all_.size() >= most_) {
    const auto oldest = std::min_element(all_.begin(), all_.end(), older);
    if (oldest == all_.end() || !older(*oldest, s)) return false;
    unsaved |= uint16_t(1u << part_of(oldest->y, oldest->x));
    all_.erase(oldest);
  }
  all_.insert(std::lower_bound(all_.begin(), all_.end(), s, before), s);
  unsaved |= bit;
  return true;
}

void SignalMap::drop_old(uint16_t today) {
  all_.erase(std::remove_if(all_.begin(), all_.end(), [&](const Square& s) {
    if (s.good(today)) return false;
    unsaved |= uint16_t(1u << part_of(s.y, s.x));
    return true;
  }), all_.end());
}

void SignalMap::clear() {
  all_.clear();
  unsaved = 0xFFFF;
}

std::vector<Square> SignalMap::part(size_t n) const {
  std::vector<Square> out;
  for (const Square& s : all_) if (part_of(s.y, s.x) == n) out.push_back(s);
  return out;
}

Bytes SignalMap::save(size_t n) const {
  Writer w;
  for (const Square& s : part(n)) s.write(w);
  return w.out;
}

// FNV-1a. It only finds differences, it protects nothing: everything here already came through a locked link.
uint32_t SignalMap::check(size_t n) const {
  uint32_t h = 0x811C9DC5;
  for (const uint8_t b : save(n)) h = (h ^ b) * 0x01000193;
  return h;
}

void SignalMap::load(const Bytes& saved) {
  Reader r(saved);
  while (r.ok() && !r.done()) {
    const Square s = Square::read(r);
    if (r.ok()) add(s, s.day);
  }
}

}  // namespace hopcell
