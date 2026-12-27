#include "hopcell/scout.h"

#include "node_util.h"

namespace hopcell {

void Scout::load() {
  const auto raw = storage_.get("scout");
  if (!raw) return;
  Reader r(*raw);
  while (r.ok() && !r.done() && places_.size() < max_places) {
    Place p;
    p.address = r.arr<6>();
    p.channel = r.u8();
    p.rssi = int8_t(r.u8());
    p.network = r.arr<16>();
    p.known = true;
    if (r.ok()) places_.push_back(p);
  }
}
void Scout::save() {
  Writer w;
  for (const Place& p : places_) if (p.known) { w.arr(p.address); w.u8(p.channel); w.u8(uint8_t(p.rssi)); w.arr(p.network); }
  storage_.put("scout", w.out);
}

void Scout::found(const Address& a, uint8_t channel, int rssi, uint32_t seconds) {
  auto p = std::find_if(places_.begin(), places_.end(), [&](const Place& x) { return x.address == a; });
  if (p == places_.end()) {
    if (places_.size() >= max_places) {
      // Whoever never answered goes first, then the weakest.
      const auto worst = std::min_element(places_.begin(), places_.end(), [](const Place& x, const Place& y) { return std::tie(x.known, x.rssi) < std::tie(y.known, y.rssi); });
      if (worst->known && worst->rssi >= rssi) return;
      places_.erase(worst);
    }
    places_.push_back({});
    p = places_.end() - 1;
    p->address = a;
    p->next = seconds;
  }
  const bool change = p->known && p->channel != channel;
  p->channel = channel;
  p->rssi = int8_t(std::max(-127, std::min(0, rssi)));
  if (change) save();
}

std::optional<Scout::Place> Scout::to_visit(uint32_t seconds) const {
  if (!tower_.may_visit()) return std::nullopt;
  for (const Place& p : places_) {
    const int wants = p.known ? tower_.wants_to_meet(p.network) : 1;
    if (wants && seconds >= p.next) return p;
    // Something new to hand over, but not again and again to a tower that isn't answering.
    if (wants == 2 && p.tries == 0) return p;
  }
  return std::nullopt;
}

void Scout::visited(const Address& a, const std::optional<Id>& network, uint32_t seconds) {
  const auto p = std::find_if(places_.begin(), places_.end(), [&](const Place& x) { return x.address == a; });
  if (p == places_.end()) return;
  if (!network) {
    // Out of reach, or older firmware. After a few tries, once a day is enough.
    p->tries = uint8_t(std::min(p->tries + 1, 10));
    p->next = seconds + (p->tries < 4 ? visit_again : 86400);
    return;
  }
  const bool news = !p->known || p->network != *network;
  p->tries = 0;
  p->known = true;
  p->network = *network;
  p->next = seconds + visit_again;
  if (news) save();
}

// Only one of the two joins the other, or they would go round in a circle: the network that asked.
bool Scout::links_to(const Place& p, uint8_t channel) const {
  if (!p.known || p.channel != channel || !tower_.should_link(p.network)) return false;
  const auto other = tower_.pact().owner_of(p.network);
  if (!other) return false;
  if (const Agreement* a = tower_.pact().agreement(*other)) return a->asker == *tower_.owner();
  return network_id(*tower_.owner()) < p.network;
}

std::optional<Scout::Address> Scout::uplink(uint8_t channel) const {
  // Stays with the one it has: changing takes this tower off the air for a moment.
  const Place* best = nullptr;
  for (const Place& p : places_) {
    if (!links_to(p, channel)) continue;
    if (chosen_ == p.address) return chosen_;
    if (!best || p.rssi > best->rssi) best = &p;
  }
  chosen_ = best ? std::optional<Address>(best->address) : std::nullopt;
  return chosen_;
}

void Scout::moved(uint8_t channel) {
  for (Place& p : places_) if (p.known && tower_.pact().knows(p.network)) p.channel = channel;
  save();
}

}  // namespace hopcell
