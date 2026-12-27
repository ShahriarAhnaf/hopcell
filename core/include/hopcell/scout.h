// Which HaLow towers are around this one, which of them to visit, and which to join. The firmware
// does the looking and the driving; this decides (specification 5.11).
#pragma once
#include "hopcell/node.h"

namespace hopcell {

class Scout {
 public:
  using Address = Arr<6>;
  struct Place { Address address{}; uint8_t channel = 0; int8_t rssi = 0; bool known = false; Id network{}; uint32_t next = 0; uint8_t tries = 0; };
  static constexpr size_t max_places = 24;
  static constexpr uint32_t first_look = 90, look_every = 6 * 3600, visit_again = 1800;

  Scout(Storage& s, TowerNode& t) : storage_(s), tower_(t) {}
  void load();
  // One tower that a scan found.
  void found(const Address& a, uint8_t channel, int rssi, uint32_t seconds);
  bool should_look(uint32_t seconds) const { return tower_.may_visit() && seconds >= next_look_; }
  void looked(uint32_t seconds) { next_look_ = seconds + look_every; }
  // The next tower to visit, or nothing.
  std::optional<Place> to_visit(uint32_t seconds) const;
  // The visit is over. Without a network, it didn't answer.
  void visited(const Address& a, const std::optional<Id>& network, uint32_t seconds);
  // The tower of a joined network that this one should join, on this channel.
  std::optional<Address> uplink(uint8_t channel) const;
  void moved(uint8_t channel);                 // the joined networks changed channel together
  const std::vector<Place>& places() const { return places_; }

 private:
  void save();
  bool links_to(const Place& p, uint8_t channel) const;
  Storage& storage_;
  TowerNode& tower_;
  std::vector<Place> places_;
  mutable std::optional<Address> chosen_;
  uint32_t next_look_ = first_look;
};

}  // namespace hopcell
