// What a tower tells every tower in HaLow reach, without a connection: it goes along with the answer
// to a scan (specification 5.11). The same news goes over LoRa in MeshCore's own form, see mesh.h.
#pragma once
#include "hopcell/pass.h"

namespace hopcell {

struct TowerAdvert {
  PublicKey owner{};                               // of its network
  Credential card;                                 // of the tower itself
  Time at = 0;
  int32_t lat = 0, lon = 0;                        // millionths of a degree, 0 if its owner didn't give a place
  uint8_t networks = 0, towers = 0, people = 0;    // how big its joined networks are
  Bytes encode(const SigningKey& tower) const;
  // Nothing if it is damaged, too old, or not signed by a tower that its network's owner let in.
  static std::optional<TowerAdvert> read(const Bytes& b, Time now);
};

// WiFi carries it in "vendor specific" elements of at most 255 bytes, so in up to two parts.
constexpr size_t advert_parts = 2;
std::vector<Bytes> to_elements(const Bytes& advert);             // each without its number and length
Bytes from_elements(const uint8_t* elements, size_t size);       // all elements of an answer. Empty if it isn't in there

}  // namespace hopcell
