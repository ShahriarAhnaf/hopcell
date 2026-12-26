// Small helpers shared by the tower and radio programs. Not part of the public interface.
#pragma once
#include <algorithm>
#include <cctype>

#include "hopcell/node.h"

namespace hopcell {

template <size_t N> std::optional<Arr<N>> exactly(const std::optional<Bytes>& b) {
  if (!b || b->size() != N) return std::nullopt;
  Arr<N> a;
  std::copy(b->begin(), b->end(), a.begin());
  return a;
}

template <size_t N> Bytes bytes_of(const Arr<N>& a) { return Bytes(a.begin(), a.end()); }

inline Bytes packet(Packet type, const Bytes& body) {
  Bytes b{uint8_t(type)};
  b.insert(b.end(), body.begin(), body.end());
  return b;
}

inline std::string first_word(std::string& s) {
  const size_t a = s.find_first_not_of(" \t\r\n");
  if (a == std::string::npos) { s.clear(); return {}; }
  const size_t b = s.find_first_of(" \t\r\n", a);
  std::string w = s.substr(a, b == std::string::npos ? b : b - a);
  s = b == std::string::npos ? "" : s.substr(b);
  const size_t c = s.find_first_not_of(" \t\r\n"), d = s.find_last_not_of(" \t\r\n");
  s = c == std::string::npos ? "" : s.substr(c, d - c + 1);
  return w;
}

inline std::optional<uint32_t> number(const std::string& s) {
  if (s.empty() || s.size() > 10) return std::nullopt;
  uint64_t v = 0;
  for (char c : s) {
    if (c < '0' || c > '9') return std::nullopt;
    v = v * 10 + uint64_t(c - '0');
  }
  if (v > UINT32_MAX) return std::nullopt;
  return uint32_t(v);
}

inline std::string printable(const std::string& s) {
  std::string out;
  for (char c : s) out += static_cast<unsigned char>(c) < 32 || c == 127 ? '?' : c;
  return out;
}

inline bool same_name(const std::string& a, const std::string& b) {
  return a.size() == b.size() && std::equal(a.begin(), a.end(), b.begin(), [](char x, char y) {
    return std::toupper(static_cast<unsigned char>(x)) == std::toupper(static_cast<unsigned char>(y));
  });
}

// True if it is new. Remembers the last `keep`.
template <class T> bool first_time(std::deque<T>& seen, const T& key, size_t keep) {
  if (std::find(seen.begin(), seen.end(), key) != seen.end()) return false;
  seen.push_back(key);
  if (seen.size() > keep) seen.pop_front();
  return true;
}

}  // namespace hopcell
