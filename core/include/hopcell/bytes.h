// Small helpers for reading and writing wire formats. Reads never go out of bounds:
// after any failed read, ok() is false and every later read returns zeros.
#pragma once
#include <array>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace hopcell {

using Bytes = std::vector<uint8_t>;
template <size_t N> using Arr = std::array<uint8_t, N>;
using Id = Arr<16>;
using PublicKey = Arr<32>;
using Signature = Arr<64>;
using HardwareId = Arr<6>;  // the chip's factory MAC address

class Writer {
 public:
  Bytes out;
  void u8(uint8_t v) { out.push_back(v); }
  void u16(uint16_t v) { u8(uint8_t(v >> 8)); u8(uint8_t(v)); }
  void u32(uint32_t v) { u16(uint16_t(v >> 16)); u16(uint16_t(v)); }
  void raw(const uint8_t* p, size_t n) { if (n) out.insert(out.end(), p, p + n); }
  void raw(const Bytes& b) { raw(b.data(), b.size()); }
  template <size_t N> void arr(const Arr<N>& a) { raw(a.data(), N); }
  void text(const std::string& s) { u8(uint8_t(s.size())); raw(reinterpret_cast<const uint8_t*>(s.data()), s.size()); }
  void blob(const Bytes& b) { u16(uint16_t(b.size())); raw(b); }
};

class Reader {
 public:
  Reader(const uint8_t* p, size_t n) : p_(p), left_(n) {}
  explicit Reader(const Bytes& b) : Reader(b.data(), b.size()) {}
  uint8_t u8() { uint8_t v = 0; take(&v, 1); return v; }
  uint16_t u16() { uint8_t b[2] = {}; take(b, 2); return uint16_t(b[0] << 8 | b[1]); }
  uint32_t u32() { uint32_t hi = u16(); return hi << 16 | u16(); }
  template <size_t N> Arr<N> arr() { Arr<N> a{}; take(a.data(), N); return a; }
  std::string text(size_t max) {
    size_t n = u8();
    if (n > max || n > left_) { ok_ = false; return {}; }
    std::string s(reinterpret_cast<const char*>(p_), n);
    p_ += n; left_ -= n;
    return s;
  }
  Bytes blob(size_t max) {
    size_t n = u16();
    if (n > max || n > left_) { ok_ = false; return {}; }
    Bytes b(p_, p_ + n);
    p_ += n; left_ -= n;
    return b;
  }
  Bytes rest() { Bytes b(p_, p_ + left_); p_ += left_; left_ = 0; return b; }
  bool ok() const { return ok_; }
  bool done() const { return ok_ && left_ == 0; }

 private:
  void take(uint8_t* to, size_t n) {
    if (!ok_ || n > left_) { ok_ = false; std::memset(to, 0, n); return; }
    std::memcpy(to, p_, n);
    p_ += n; left_ -= n;
  }
  const uint8_t* p_;
  size_t left_;
  bool ok_ = true;
};

}  // namespace hopcell
