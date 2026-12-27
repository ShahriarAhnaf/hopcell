#include "hopcell/advert.h"

#include <sodium.h>

#include <algorithm>
#include <cstdlib>

namespace hopcell {
namespace {
constexpr uint8_t version = 1, vendor_element = 221;
constexpr uint8_t mark[] = {0xFA, 0x48, 0x43};  // of the range that anyone may use without asking for a number
constexpr size_t head = sizeof(mark) + 1, most = 255 - head;
constexpr Time lasts = 2 * 86400, ahead = 3600;
}  // namespace

Bytes TowerAdvert::encode(const SigningKey& tower) const {
  Writer w;
  w.u8(version);
  w.arr(owner);
  w.blob(card.encode());
  w.u32(at);
  w.u32(uint32_t(lat));
  w.u32(uint32_t(lon));
  w.u8(networks);
  w.u8(towers);
  w.u8(people);
  Signature s;
  crypto_sign_detached(s.data(), nullptr, w.out.data(), w.out.size(), tower.secret.data());
  w.arr(s);
  return w.out;
}

std::optional<TowerAdvert> TowerAdvert::read(const Bytes& b, Time now) {
  Reader r(b);
  TowerAdvert a;
  if (r.u8() != version) return std::nullopt;
  a.owner = r.arr<32>();
  const auto card = Credential::decode(r.blob(Credential::max_size));
  a.at = r.u32();
  a.lat = int32_t(r.u32());
  a.lon = int32_t(r.u32());
  a.networks = r.u8();
  a.towers = r.u8();
  a.people = r.u8();
  const auto s = r.arr<64>();
  if (!r.done() || !card || card->pass.role != Role::tower) return std::nullopt;
  if (a.at > now + ahead || a.at + lasts < now) return std::nullopt;
  if (std::abs(int64_t(a.lat)) > 90000000 || std::abs(int64_t(a.lon)) > 180000000) return std::nullopt;
  if (crypto_sign_verify_detached(s.data(), b.data(), b.size() - s.size(), card->pass.key.data()) != 0) return std::nullopt;
  if (check_credential(a.owner, *card, now) != Result::ok) return std::nullopt;
  a.card = *card;
  return a;
}

std::vector<Bytes> to_elements(const Bytes& advert) {
  std::vector<Bytes> out;
  if (advert.empty() || advert.size() > advert_parts * most) return out;
  for (size_t at = 0; at < advert.size(); at += most) {
    Bytes b(mark, mark + sizeof(mark));
    b.push_back(uint8_t(out.size() | (at + most >= advert.size() ? 0x80 : 0)));  // which part, and whether it is the last
    b.insert(b.end(), advert.begin() + long(at), advert.begin() + long(std::min(advert.size(), at + most)));
    out.push_back(b);
  }
  return out;
}

Bytes from_elements(const uint8_t* p, size_t size) {
  Bytes parts[advert_parts];
  size_t count = 0;
  for (size_t at = 0; p && at + 2 <= size && at + 2 + p[at + 1] <= size; at += 2 + size_t(p[at + 1])) {
    const uint8_t* e = p + at + 2;
    const size_t n = p[at + 1];
    if (p[at] != vendor_element || n <= head || !std::equal(mark, mark + sizeof(mark), e)) continue;
    const size_t part = e[sizeof(mark)] & 0x7F;
    if (part >= advert_parts) return {};
    parts[part].assign(e + head, e + n);
    if (e[sizeof(mark)] & 0x80) count = part + 1;
  }
  Bytes out;
  for (size_t i = 0; i < count; i++) {
    if (parts[i].empty()) return {};
    out.insert(out.end(), parts[i].begin(), parts[i].end());
  }
  return out;
}

}  // namespace hopcell
