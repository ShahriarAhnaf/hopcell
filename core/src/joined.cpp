// How towers and radios use the papers in pact.h: passing them on, meeting other networks, and the
// commands of a network's owner.
#include "hopcell/advert.h"
#include "hopcell/mesh.h"
#include "node_util.h"

namespace hopcell {
namespace {
constexpr uint8_t meet_version = 1;
constexpr Time warn_about = 30 * 86400;

std::string hex_of(const Id& id) { return to_hex(id.data(), id.size()); }
// For a line that is split at every "|".
std::string field(const std::string& s) {
  std::string out = printable(s);
  std::replace(out.begin(), out.end(), '|', '/');
  return out;
}
// Endings and agreements first: the rest needs them.
int order_of(const Bytes& p) {
  switch (Paper(p[0])) {
    case Paper::end: return 0;
    case Paper::join: return 1;
    case Paper::admins: return 2;
    case Paper::proposal: return 3;
    case Paper::vote: return 4;
    case Paper::ask: return 5;
    default: return 6;
  }
}
// "5 networks, 9 towers and 40 people"
std::string size_words(int networks, int towers, int people) {
  const auto part = [](int n, const char* one, const char* many) { return std::to_string(n) + (n == 255 ? "+ " : " ") + (n == 1 ? one : many); };
  return networks ? part(networks, "network", "networks") + ", " + part(towers, "tower", "towers") + " and " + part(people, "person", "people") : "";
}
}  // namespace

// --- Both ---

bool Node::start_pact() {
  if (!owner_) return true;
  const auto fresh = [&] { pact_ = Pact(); pact_.set_room(pact_room_); pact_.start(*owner_, key_.pub); };
  fresh();
  if (pact_.load(storage_)) return true;
  fresh();
  return false;
}

void Node::save_pact() {
  if (!pact_.unsaved()) return;
  pact_saved_ = seconds_;
  if (pact_.save(storage_)) return;
  spare_room();
  if (!pact_.save(storage_)) print_("NOT SAVED: the joined networks. The memory may be full or damaged.");
}

std::vector<Bytes> Node::paper_packets(const Bytes& paper) {
  if (paper.size() <= Pact::one_message) {
    Bytes b{uint8_t(Inside::pact), uint8_t(PactStep::paper)};
    b.insert(b.end(), paper.begin(), paper.end());
    return {b};
  }
  const auto name = Pact::name_of(paper);
  const size_t count = (paper.size() + part_size - 1) / part_size;
  std::vector<Bytes> out;
  for (size_t i = 0; i < count; i++) {
    Writer w;
    w.u8(uint8_t(Inside::pact));
    w.u8(uint8_t(PactStep::part));
    w.arr(name);
    w.u8(uint8_t(i));
    w.u8(uint8_t(count));
    w.raw(paper.data() + i * part_size, std::min(part_size, paper.size() - i * part_size));
    out.push_back(w.out);
  }
  for (size_t i = 0; i < out.size(); i++) {
    uint16_t n;
    random_bytes(reinterpret_cast<uint8_t*>(&n), 2);
    std::swap(out[i], out[i + n % (out.size() - i)]);
  }
  if (out.size() > parts_at_once) out.resize(parts_at_once);
  return out;
}
static_assert(Pact::max_paper / 1200 < 255);

std::optional<Bytes> Node::take_part(Reader& r, const Id& from) {
  const auto name = r.arr<8>();
  const size_t i = r.u8(), count = r.u8();
  const Bytes data = r.rest();
  // Every part but the last is full. More than this device can hold is not worth starting on.
  const size_t most = std::min(Pact::max_paper + part_size, pact_.room() / 2);
  if (!r.ok() || count < 2 || i >= count || count * part_size > most || data.empty() || data.size() > part_size || (i + 1 < count && data.size() != part_size)) return std::nullopt;
  auto u = std::find_if(unfinished_.begin(), unfinished_.end(), [&](const Unfinished& x) { return x.from == from && x.name == name && x.parts.size() == count; });
  if (u == unfinished_.end()) {
    if (pact_.names(false).count(name)) return std::nullopt;  // it came another way meanwhile
    // Room for it. Whoever has two already loses their own older one first, so that nobody can push out the others.
    const auto older = [](const Unfinished& a, const Unfinished& b) { return a.seen < b.seen; };
    const auto theirs = [&](const Unfinished& x) { return x.from == from; };
    if (std::count_if(unfinished_.begin(), unfinished_.end(), theirs) > 1) unfinished_.erase(std::find_if(unfinished_.begin(), unfinished_.end(), theirs));
    const auto size = [&] { size_t n = count; for (const auto& x : unfinished_) n += x.parts.size(); return n * part_size; };
    while (!unfinished_.empty() && (unfinished_.size() >= max_unfinished || size() > most)) unfinished_.erase(std::min_element(unfinished_.begin(), unfinished_.end(), older));
    unfinished_.push_back({from, name, std::vector<Bytes>(count), seconds_});
    u = unfinished_.end() - 1;
  }
  u->seen = seconds_;
  u->parts[i] = data;
  if (std::any_of(u->parts.begin(), u->parts.end(), [](const Bytes& b) { return b.empty(); })) {
    papers_at_ = std::min(papers_at_, seconds_ + papers_again);  // ask for the rest soon
    return std::nullopt;
  }
  Bytes paper;
  for (const Bytes& b : u->parts) paper.insert(paper.end(), b.begin(), b.end());
  unfinished_.erase(u);
  return Pact::name_of(paper) == name ? std::optional<Bytes>(paper) : std::nullopt;
}

// The other side went away, or changed what it had.
void Node::drop_unfinished() {
  unfinished_.erase(std::remove_if(unfinished_.begin(), unfinished_.end(), [&](const Unfinished& u) { return seconds_ - u.seen > 10 * papers_every; }), unfinished_.end());
}

// Each list says which stretch of names it covers, so the other side can tell what is missing in it.
std::vector<Bytes> Node::paper_lists(const Id& network) const {
  constexpr size_t each = 120;
  if (!owner_) return {};
  const bool ours = network == network_id(*owner_);
  auto all = pact_.names(ours);
  if (const auto other = pact_.owner_of(network); other && !ours) for (const Bytes& p : pact_.between(*other)) all.insert(Pact::name_of(p));
  std::vector<Bytes> out;
  Pact::Name from{}, last;
  last.fill(0xff);
  auto p = all.begin();
  do {
    Bytes names;
    Pact::Name to = last;
    for (size_t n = 0; n < each && p != all.end(); n++, ++p) { names.insert(names.end(), p->begin(), p->end()); to = *p; }
    if (p == all.end()) to = last;
    Writer w;
    w.u8(uint8_t(Inside::pact));
    w.u8(uint8_t(PactStep::list));
    w.arr(from);
    w.arr(to);
    w.raw(names);
    out.push_back(w.out);
    from = to;
  } while (p != all.end());
  return out;
}

std::vector<Bytes> Node::missing(Reader& r, const Id& network) {
  const auto from = r.arr<8>(), to = r.arr<8>();
  std::set<Pact::Name> theirs;
  while (r.ok() && !r.done()) theirs.insert(r.arr<8>());
  std::vector<Bytes> out;
  // Not too many at once: what doesn't fit in the other side's queue is lost. It asks again soon.
  if (given_at_ != seconds_) { given_at_ = seconds_; given_ = 0; }
  if (!r.ok() || !owner_ || given_ >= papers_a_second) return out;
  const bool ours = network == network_id(*owner_);
  auto all = pact_.papers(ours, &theirs, &from, &to);
  if (const auto other = pact_.owner_of(network); other && !ours)
    for (const Bytes& p : pact_.between(*other)) if (const auto n = Pact::name_of(p); n > from && n <= to && !theirs.count(n)) all.emplace(n, p);
  for (auto& p : all) out.push_back(std::move(p.second));
  std::stable_sort(out.begin(), out.end(), [](const Bytes& a, const Bytes& b) { return order_of(a) < order_of(b); });
  // One long paper at a time, and any of them, so that one which the other side won't take holds up nobody.
  const auto is_long = [](const Bytes& p) { return p.size() > Pact::one_message; };
  if (const auto n = std::count_if(out.begin(), out.end(), is_long); n > 1) {
    uint16_t k;
    random_bytes(reinterpret_cast<uint8_t*>(&k), 2);
    auto pick = k % n;
    out.erase(std::remove_if(out.begin(), out.end(), [&](const Bytes& p) { return is_long(p) && pick-- != 0; }), out.end());
  }
  // Half in order and half at random, so papers that the other side won't take can't hold up the rest.
  for (size_t i = papers_at_once / 2; out.size() > papers_at_once && i < papers_at_once; i++) {
    uint16_t n;
    random_bytes(reinterpret_cast<uint8_t*>(&n), 2);
    std::swap(out[i], out[i + n % (out.size() - i)]);
  }
  if (out.size() > papers_at_once) out.resize(papers_at_once);
  for (const Bytes& p : out) given_ += is_long(p) ? parts_at_once : 1;
  return out;
}

bool Node::take_paper(const Bytes& paper) {
  if (!pact_.take(paper, now())) return false;
  papers_at_ = std::min(papers_at_, seconds_ + papers_again);  // there may be more
  return true;
}

std::string Node::network_name(const Id& network) const {
  const std::string n = pact_.network_name(network);
  return n.empty() ? "network " + hex_of(network).substr(0, 8) : printable(n);
}

std::string Node::describe(const Proposal& p) const {
  const std::string who = p.subject ? printable(p.subject->pass.name) : "";
  switch (p.matter) {
    case Matter::remove_tower: return "Remove the tower " + who;
    case Matter::ban_person: return "Ban " + who + " from every tower";
    case Matter::let_back: return "Let " + who + " back in";
    case Matter::channel: {
      for (const auto& c : canada::channels) if (c.number == p.a) return "Use HaLow channel " + std::to_string(p.a) + ", " + std::to_string(c.width_mhz) + " MHz wide";
      return "Use another HaLow channel";
    }
    case Matter::limits:
      return "Voice messages up to " + std::to_string(p.a) + " seconds, " + (p.b ? "files up to " + std::to_string(p.b) + " kB" : std::string("no files")) + ", messages kept for " + std::to_string(p.c) + (p.c == 1 ? " hour" : " hours");
    case Matter::rules:
      return "Votes last " + std::to_string(p.a) + (p.a == 1 ? " day" : " days") + ", " + std::to_string(p.b) + "% must agree and " + std::to_string(p.c) + "% must vote";
    case Matter::merge: {
      const std::string size = size_words(p.a, p.b, p.c);
      return "Join with " + printable(p.name) + (size.empty() ? "" : " (" + size + ")");
    }
  }
  return "";
}

// --- Towers: meeting other networks ---

bool TowerNode::may_visit() const { return started_ && tower_ && may_transmit() && now() && !emergency_open() && battery_ > 40 && !pact_.alone(); }

void TowerNode::visit(const Peer& everyone) {
  visiting_ = true;
  visit_since_ = seconds_;
  visit_to_ = everyone;
  visited_.reset();
  if (may_visit()) send_(everyone, meet_packet(false, nullptr));
}

// Nothing here is secret, and each part is signed by an owner, so it needs no encryption.
Bytes TowerNode::meet_packet(bool answer, const PublicKey* to) const {
  Writer w;
  w.u8(uint8_t(Packet::meet));
  w.u8(meet_version);
  w.u8(answer);
  w.arr(*owner_);
  w.blob(tower_->credential.encode());
  auto papers = to ? pact_.between(*to) : std::vector<Bytes>{};
  const auto most = [](size_t n) { return uint8_t(std::min<size_t>(n, 255)); };
  papers.push_back({uint8_t(Paper::size), most(pact_.networks().size()), most(std::max<size_t>(pact_.towers().size(), 1)), most(people_.size())});
  if (const Bytes mine = make_shout(); !mine.empty()) {
    papers.push_back({uint8_t(Paper::advert)});
    papers.back().insert(papers.back().end(), mine.begin(), mine.end());
  }
  w.u8(uint8_t(papers.size()));
  for (const Bytes& p : papers) w.blob(p);
  return w.out;
}

// --- Towers: telling others that they are here ---

Bytes TowerNode::make_shout() const {
  if (!started_ || !tower_ || !now() || pact_.alone() || !allowed(tower_->credential)) return {};
  const auto most = [](size_t n) { return uint8_t(std::min<size_t>(n, 255)); };
  TowerAdvert a;
  a.owner = *owner_;
  a.card = tower_->credential;
  a.at = now();
  a.lat = lat_;
  a.lon = lon_;
  a.networks = most(pact_.networks().size());
  a.towers = most(std::max<size_t>(pact_.towers().size(), 1));
  a.people = most(people_.size());
  return a.encode(key_);
}

bool TowerNode::put_at(int32_t lat, int32_t lon) {
  if (std::abs(int64_t(lat)) > 90000000 || std::abs(int64_t(lon)) > 180000000) return false;
  Writer w;
  w.u32(uint32_t(lat));
  w.u32(uint32_t(lon));
  if (!save("place", w.out)) return false;
  lat_ = lat;
  lon_ = lon;
  shout_at_ = seconds_;
  mesh_shout_.clear();
  return true;
}

void TowerNode::announce() {
  if (seconds_ >= shout_at_) { shout_at_ = seconds_ + 3600; shout_ = make_shout(); }
  if (mesh_shout_.empty()) {
    mesh_shout_ = Mesh::tower_advert(key_, name(), now(), lat_, lon_);
    for (auto l = links_.begin(); l != links_.end(); ++l) if (!is_tower(*l)) send_own_card(l);
  }
  if (aired_ > now()) aired_ = now();  // the clock was wrong. Rather too late than twice
  // A new tower waits a little, so that its owner can say where it is first.
  if (!on_mesh_out || pact_.alone() || battery_ <= 40 || emergency_open() || seconds_ < (lat_ || lon_ ? 600u : 86400u) || now() < aired_ + 86400 || seconds_ < air_next_ || !allowed(tower_->credential)) return;
  aired_ = now();
  air_next_ = seconds_ + 86400;
  Writer w;
  w.u32(aired_);
  save("aired", w.out);
  mesh_shout_ = Mesh::tower_advert(key_, name(), now(), lat_, lon_);
  on_mesh_out(mesh_shout_);
}

// So that people on this tower have it on their map, too.
void TowerNode::send_own_card(Links::iterator to) {
  Bytes b{uint8_t(Inside::mesh)};
  b.insert(b.end(), mesh_shout_.begin(), mesh_shout_.end());
  send_inside(to, b);
}

void TowerNode::heard(const Bytes& raw) {
  if (!started_ || !tower_ || !now() || pact_.alone()) return;
  const auto a = TowerAdvert::read(raw, now());
  if (!a || a->owner == *owner_ || pact_.barred(a->card.pass.key)) return;
  const Pass& p = a->card.pass;
  spots_.erase(std::remove_if(spots_.begin(), spots_.end(), [&](const Spot& s) { return s.at + spot_lasts < now(); }), spots_.end());
  auto s = std::find_if(spots_.begin(), spots_.end(), [&](const Spot& x) { return x.key == p.key; });
  if (s != spots_.end() && s->at >= a->at) return;
  if (s == spots_.end()) {
    if (spots_.size() >= max_spots) spots_.erase(std::min_element(spots_.begin(), spots_.end(), [](const Spot& x, const Spot& y) { return x.at < y.at; }));
    spots_.push_back({});
    s = spots_.end() - 1;
  }
  *s = {p.key, p.network, p.name, a->lat, a->lon, a->at};
  save_spots();
  met(a->owner, p).size = {a->networks, a->towers, a->people};
  save_near();
  for (auto l = links_.begin(); l != links_.end(); ++l) send_near(l);
}

void TowerNode::save_spots() {
  Writer w;
  for (const Spot& s : spots_) { w.arr(s.key); w.arr(s.network); w.text(s.name); w.u32(uint32_t(s.lat)); w.u32(uint32_t(s.lon)); w.u32(s.at); }
  save("spots", w.out);
}

// Another network's tower was heard, or came to visit.
TowerNode::Near& TowerNode::met(const PublicKey& owner, const Pass& tower) {
  auto n = std::find_if(near_.begin(), near_.end(), [&](const Near& x) { return x.owner == owner; });
  if (n == near_.end()) {
    if (near_.size() >= max_near) near_.erase(std::min_element(near_.begin(), near_.end(), [](const Near& a, const Near& b) { return a.seen < b.seen; }));
    near_.push_back({owner, {}, "", 0, {}, {}});
    n = near_.end() - 1;
    if (!pact_.knows(network_id(owner)) && on_news) on_news("A tower of another network is in reach: " + printable(tower.name) + ". You can ask its owner to join your networks.");
  }
  n->tower = tower.id();
  n->name = tower.name;
  n->seen = now();
  return *n;
}

Pact::Name TowerNode::given_to(const PublicKey& other) const {
  Writer w;
  for (const Bytes& p : pact_.between(other)) w.blob(p);
  return w.out.empty() ? Pact::Name{} : Pact::name_of(w.out);
}

void TowerNode::on_meet(const Peer& from, const Bytes& body) {
  if (seconds_ - meet_minute_ >= 60) { meet_minute_ = seconds_; meets_ = 0; }
  if (++meets_ > 30 || !allowed(tower_->credential)) return;
  Reader r(body);
  if (r.u8() != meet_version) return;
  const bool answer = r.u8() != 0;
  const auto owner = r.arr<32>();
  const auto card = Credential::decode(r.blob(Credential::max_size));
  std::vector<Bytes> papers;
  for (int n = r.u8(); n > 0 && r.ok(); n--) papers.push_back(r.blob(Pact::one_message));
  if (!r.done() || !card || card->pass.role != Role::tower || card->pass.key == key_.pub) return;
  if (answer && !visiting()) return;
  const Id network = network_id(owner);
  if (owner == *owner_) {
    if (answer) { visited_ = network; visiting_ = false; }
    return;
  }
  if (pact_.alone() || check_credential(owner, *card, now()) != Result::ok) return;

  for (const Bytes& p : papers) if (!p.empty() && p[0] == uint8_t(Paper::advert)) heard(Bytes(p.begin() + 1, p.end()));
  Near* const n = &met(owner, card->pass);
  for (const Bytes& p : papers) {
    if (p.size() == 4 && p[0] == uint8_t(Paper::size)) n->size = {p[1], p[2], p[3]};
    else if (take_paper(p)) spread_paper(p, from);
  }
  if (!answer) {
    send_(from, meet_packet(true, &owner));
  } else if (!visited_) {  // now it is known who this is, so give them what they should have
    visited_ = network;
    visit_to_ = from;
    send_(from, meet_packet(false, &owner));
    return;
  } else {
    visiting_ = false;
  }
  n->given = given_to(owner);
  save_near();
  for (auto l = links_.begin(); l != links_.end(); ++l) send_near(l);
}

int TowerNode::wants_to_meet(const Id& network) const {
  const auto n = std::find_if(near_.begin(), near_.end(), [&](const Near& x) { return network_id(x.owner) == network; });
  if (n == near_.end() || std::any_of(links_.begin(), links_.end(), [&](const auto& l) { return pass_of(l).network == network && is_tower(l); })) return 0;
  if (n->given != given_to(n->owner)) return 2;
  return std::any_of(pact_.asks().begin(), pact_.asks().end(), [&](const Agreement& a) { return a.asker == *owner_ && a.other == n->owner; });
}

void TowerNode::save_near() {
  Writer w;
  for (const Near& n : near_) { w.arr(n.owner); w.arr(n.tower); w.text(n.name); w.u32(n.seen); w.arr(n.given); for (uint8_t v : {n.size.networks, n.size.towers, n.size.people}) w.u8(v); }
  save("near8", w.out);
}
void TowerNode::load_near() {
  near_.clear();
  if (const auto raw = storage_.get("near8")) {
    Reader r(*raw);
    while (r.ok() && !r.done() && near_.size() < max_near) {
      Near n;
      n.owner = r.arr<32>();
      n.tower = r.arr<16>();
      n.name = r.text(Pass::max_name);
      n.seen = r.u32();
      n.given = r.arr<8>();
      n.size.networks = r.u8();
      n.size.towers = r.u8();
      n.size.people = r.u8();
      if (r.ok()) near_.push_back(n);
    }
  }
  if (const auto raw = storage_.get("spots")) {
    Reader r(*raw);
    while (r.ok() && !r.done() && spots_.size() < max_spots) {
      Spot s;
      s.key = r.arr<32>();
      s.network = r.arr<16>();
      s.name = r.text(Pass::max_name);
      s.lat = int32_t(r.u32());
      s.lon = int32_t(r.u32());
      s.at = r.u32();
      if (r.ok()) spots_.push_back(s);
    }
  }
  if (const auto raw = storage_.get("place"); raw && raw->size() == 8) {
    Reader r(*raw);
    lat_ = int32_t(r.u32());
    lon_ = int32_t(r.u32());
  }
  if (const auto raw = storage_.get("aired"); raw && raw->size() == 4) { Reader r(*raw); aired_ = r.u32(); }
  if (const auto raw = storage_.get("warned")) {
    Reader r(*raw);
    while (r.ok() && !r.done()) { const auto n = r.arr<8>(); if (r.ok()) warned_.push_back(n); }
  }
  const auto f = storage_.get("follow");
  follows_ = !f || f->size() != 1 || (*f)[0];
  const auto a = storage_.get("alone");
  pact_.alone(a && a->size() == 1 && (*a)[0]);
}

// Whoever owns this tower can take it out of the joined networks, or back in, without asking anyone.
void TowerNode::alone(bool yes) {
  if (yes == pact_.alone() || !save("alone", {uint8_t(yes)})) return;
  pact_.alone(yes);
  shout_at_ = seconds_;
  if (yes) visiting_ = false;
  pact_tick();
}

// The admins' radios need to know whom they can ask.
void TowerNode::send_near(Links::iterator to) {
  if (is_tower(*to) || !ours(pass_of(*to)) || pass_of(*to).level != Level::admin) return;
  for (const Near& n : near_) {
    Writer w;
    w.u8(uint8_t(Inside::pact));
    w.u8(uint8_t(PactStep::near));
    w.arr(n.owner);
    w.text(n.name);
    w.u32(n.seen);
    send_inside(to, w.out);
    // On its own, because older radios expect nothing after the date.
    send_inside(to, {uint8_t(Inside::pact), uint8_t(PactStep::near_size), n.size.networks, n.size.towers, n.size.people});
  }
  for (const Spot& s : spots_) {
    Writer w;
    w.u8(uint8_t(Inside::pact));
    w.u8(uint8_t(PactStep::spot));
    w.arr(s.key);
    w.arr(s.network);
    w.text(s.name);
    w.u32(uint32_t(s.lat));
    w.u32(uint32_t(s.lon));
    w.u32(s.at);
    send_inside(to, w.out);
  }
}

// So that an admin sees who is waiting without going to the tower.
void TowerNode::send_requests(Links::iterator to) {
  if (is_tower(*to) || !ours(pass_of(*to)) || pass_of(*to).level != Level::admin) return;
  for (const auto& q : tower_->requests.open(now())) {
    Writer w;
    w.u8(uint8_t(Inside::pact));
    w.u8(uint8_t(PactStep::waiting));
    w.arr(q.key);
    w.arr(q.hardware);
    w.text(q.name);
    w.text(q.note);
    send_inside(to, w.out);
  }
}

// --- Towers: votes ---

void TowerNode::spread_paper(const Bytes& paper, const Peer& except) {
  const auto ask = Pact::is_ask(paper) ? Pact::agreement_of(paper) : std::nullopt;
  for (auto l = links_.begin(); l != links_.end(); ++l) {
    if (l->first == except) continue;
    const Pass& p = pass_of(*l);
    if (ask && !ours(p) && !(is_tower(*l) && (p.network == network_id(ask->asker) || p.network == network_id(ask->other)))) continue;
    for (const Bytes& b : paper_packets(paper)) send_inside(l, b);
  }
}

void TowerNode::on_pact(const Peer& from, Reader& r) {
  const auto l = links_.find(from);
  const Pass who = pass_of(*l);
  const bool tower = is_tower(*l);
  if (!tower) {
    Person& p = people_.at(who.id());
    p.new_minute(seconds_);
    if (++p.papers > 300) return;
  }
  const auto step = PactStep(r.u8());
  if (step == PactStep::list) {
    for (const Bytes& p : missing(r, who.network)) for (const Bytes& b : paper_packets(p)) send_inside(l, b);
  } else if (step == PactStep::paper || step == PactStep::part) {
    const auto whole = step == PactStep::part ? take_part(r, who.id()) : std::optional<Bytes>(r.rest());
    if (!r.ok() || !whole || !take_paper(*whole)) return;
    const Bytes& paper = *whole;
    spread_paper(paper, from);
    if (const auto p = Pact::proposal_of(paper); p && p->subject && p->subject->pass.key == key_.pub && p->matter == Matter::remove_tower && on_news)
      on_news("The joined networks are voting on removing this tower. The reason given: " + printable(p->reason));
    pact_tick();
  } else if (!tower && ours(who) && who.level == Level::admin && allowed(l->second.link.session().peer)) {
    if (step == PactStep::allow) {  // it checks the new key by itself
      if (const auto c = Credential::decode(r.rest())) tower_->requests.approve(*c, tower_->notices, now());
    } else if (step == PactStep::decline) {
      const auto key = r.arr<32>();
      if (r.done()) tower_->requests.decline(key);
    }
  }
}

void TowerNode::pact_tick() {
  pact_.tick(now());
  drop_unfinished();
  if (pact_.changes() != pact_changes_) {
    pact_changes_ = pact_.changes();
    const bool out = pact_.barred(key_.pub);
    if (out != out_ && on_news) on_news(out ? "The joined networks voted to remove this tower. It now serves only its own network." : "This tower is back in the joined networks.");
    out_ = out;
    drop_disallowed();
  }
  if (pact_.unsaved() && seconds_ - pact_saved_ >= pact_saves_every()) save_pact();
  if (visiting_) {
    if (!visiting()) visiting_ = false;
    else if ((seconds_ - visit_since_) % 3 == 2) {
      const auto n = std::find_if(near_.begin(), near_.end(), [&](const Near& x) { return visited_ && network_id(x.owner) == *visited_; });
      send_(visit_to_, meet_packet(false, n == near_.end() ? nullptr : &n->owner));
    }
  }
  if (seconds_ < papers_at_ || links_.empty()) return;
  papers_at_ = seconds_ + papers_every;
  Writer card;
  card.u8(uint8_t(Paper::tower));
  card.blob(tower_->credential.encode());
  pact_.take(card.out, now());
  for (auto l = links_.begin(); l != links_.end(); ++l)
    { for (const Bytes& b : paper_lists(pass_of(*l).network)) send_inside(l, b); send_requests(l); }
}

int TowerNode::voted_channel() const {
  if (!follows_ || !pact_.channel() || !canada::allowed_channel(pact_.channel()) || now() < pact_.channel_from() + 3600) return 0;
  return pact_.channel();
}
void TowerNode::follow(bool yes) {
  if (yes == follows_) return;
  if (save("follow", {uint8_t(yes)})) follows_ = yes;
}

// Somebody was banned or removed on another network's towers.
void TowerNode::warn(const Notice& n, const Bytes& raw) {
  const auto owner = pact_.owner_of(n.network);
  if (!owner) return;
  NoticeStore theirs(*owner, 8);
  if (theirs.apply(n, now()) != Result::ok) return;
  for (auto l = links_.begin(); l != links_.end(); ++l) {
    Bytes b{uint8_t(Inside::notice)};
    b.insert(b.end(), raw.begin(), raw.end());
    send_inside(l, b);
  }
  if ((n.action != Action::ban && n.action != Action::remove) || n.issued + warn_about < now()) return;
  if (!first_time(warned_, Pact::name_of(raw), 64)) return;
  Writer w;
  for (const auto& x : warned_) w.arr(x);
  save("warned", w.out);
  const auto p = people_.find(n.person);
  const std::string who = p == people_.end() ? "somebody" : printable(p->second.credential.pass.name);
  if (on_news)
    on_news(network_name(n.network) + (n.action == Action::ban ? " banned " : " removed ") + who + " from their towers." + (n.reason.empty() ? "" : " The reason given: " + printable(n.reason) + ".") + " They can still use yours, unless you ban them too.");
}

// --- Radios ---

bool RadioNode::load_owner_key() {
  issuer_.reset();
  const auto raw = storage_.get("netkey");
  if (!raw || raw->empty()) return true;
  Reader r(*raw);
  Issuer i;
  i.key.secret = r.arr<64>();
  net_secret_ = r.arr<32>();
  net_name_ = r.text(Agreement::max_name);
  if (!r.done()) return false;
  std::copy(i.key.secret.begin() + 32, i.key.secret.end(), i.key.pub.begin());
  i.owner = i.key.pub;
  if (owner_ == i.owner) issuer_ = i;
  return true;
}

void RadioNode::set_owner(const PublicKey& o) {
  if (owner_ != o) {
    radio_.credential.reset();
    people_.clear();
    near_.clear();
    spots_.clear();
    storage_.put("pact", {});
  }
  owner_ = o;
  radio_.owner = o;
  start_pact();
  load_owner_key();
  watch_votes();
  stop(0);
}

void RadioNode::watch_votes() {
  pact_.on_settled = [this](const Pact::Case& c) {
    const bool mine = c.proposal.subject && c.proposal.subject->pass.key == key_.pub;
    if (signer() || mine) say_news(std::string(c.outcome == Verdict::passed ? "Voted yes: " : "Voted no: ") + describe(c.proposal) + ".");
  };
}
void RadioNode::say_news(const std::string& text) { print_("news|" + field(text)); }

// The owner is an admin too, and signs that key without anybody's help.
bool RadioNode::renew_own_key() {
  const auto& c = radio_.credential;
  if (!issuer_ || radio_.name.empty() || !now()) return false;
  if (c && c->pass.network == network_id(issuer_->owner) && c->pass.level == Level::admin && !c->issuer && c->pass.name == radio_.name && c->pass.expires > now() + 60 * 86400) return false;
  const auto made = issue(*issuer_, key_.pub, hardware_tag(net_secret_, hardware_), Grant{Role::client, Level::admin, radio_.name, 0, 365}, now());
  if (!made || !save("pass", made->encode())) return false;
  radio_.credential = made;
  if (link_) stop(0);
  return true;
}

std::optional<Issuer> RadioNode::signer() const {
  if (issuer_) return issuer_;
  if (!owner_ || !radio_.credential || radio_.credential->issuer || radio_.credential->pass.level != Level::admin) return std::nullopt;
  return Issuer{key_, *owner_, radio_.credential->pass};
}

// The owner votes with the owner's key. Every other admin votes with their own radio's.
const SigningKey* RadioNode::voter() const { return issuer_ ? &issuer_->key : signer() ? &key_ : nullptr; }

// The owner's radio tells everyone who the admins are, so that each of them can vote.
void RadioNode::list_admins(const PublicKey* gone) {
  if (!issuer_ || !now()) return;
  using Entry = Admins::Entry;
  const Admins* before = pact_.admins(*owner_);
  auto all = before ? before->all : std::vector<Entry>{};
  bool changed = false;
  // Where each is on the list. This runs every few seconds, and there can be a thousand of them.
  struct Place { size_t now = SIZE_MAX; bool spare = false; Time ended = 0; };
  std::map<Seat, Place> places;
  for (size_t i = 0; i < all.size(); i++) {
    Place& p = places[all[i].seat];
    if (all[i].since == all[i].until) p.spare = true;
    else if (!all[i].until) p.now = i;
    p.ended = std::max(p.ended, all[i].until);
  }
  const auto ends = [&](const Seat& s) {
    const auto p = places.find(s);
    if (p == places.end() || p->second.now == SIZE_MAX) return;
    Entry& e = all[p->second.now];
    p->second.ended = e.until = std::max(now(), e.since + 1);
    p->second.now = SIZE_MAX;
    changed = true;
  };
  // This radio has the owner's vote, and no second one. The same goes for a spare radio with the owner's key.
  const Seat own = seat_of(key_.pub);
  if (!places[own].spare) { ends(own); all.push_back({own, now(), now()}); places[own].spare = changed = true; }
  if (gone) ends(seat_of(*gone));
  for (const auto& p : people_) {
    const Pass& x = p.second.pass;
    if (!pact_.home(x)) continue;
    const Seat s = seat_of(x.key);
    // The key itself was checked when it came. Checking all of them again each time would take seconds.
    if (x.level != Level::admin || now() >= x.expires || pact_.barred(x.key)) { ends(s); continue; }
    Place& at = places[s];
    // A key from before they were removed doesn't bring them back.
    if (at.spare || at.now != SIZE_MAX || at.ended >= x.issued) continue;
    at.now = all.size();
    all.push_back({s, now(), 0});
    changed = true;
  }
  if (!changed) return;
  const bool good = issue_paper(pact_.list_admins(issuer_->key, all, now()));
  if (!good && !list_full_) say_news("This radio's memory can't hold more admins. The last ones have no vote yet.");
  list_full_ = !good;
}

bool RadioNode::start_vote(const Proposal& p) {
  const SigningKey* k = voter();
  const Bytes paper = k ? pact_.propose(*k, p, now()) : Bytes{};
  if (!issue_paper(paper)) return false;
  issue_paper(pact_.vote(*k, Pact::proposal_of(paper)->id(), true, now()));
  return true;
}

Proposal RadioNode::merge_with(const PublicKey& other) const {
  Proposal p;
  p.matter = Matter::merge;
  p.other = other;
  for (const auto& n : near_) {
    if (n.owner != other) continue;
    p.name = "the network of " + n.tower;
    p.a = n.size.networks;
    p.b = n.size.towers;
    p.c = n.size.people;
  }
  for (const auto& a : pact_.asks()) if (a.asker == other) p.name = a.asker_name;
  if (p.name.empty()) p.name = network_name(network_id(other));
  return p;
}

// In a group of three networks or more, its admins decide on joining others. After that the owner's
// radio signs, because only it can.
void RadioNode::do_merges() {
  if (!issuer_ || !pact_.needs_vote() || seconds_ < merged_at_) return;
  merged_at_ = seconds_ + 30;
  const auto asks = pact_.asks();
  for (const Agreement& a : asks) {
    const bool out = a.asker == *owner_;
    const PublicKey& other = out ? a.other : a.asker;
    if (pact_.knows(network_id(other))) continue;  // a direct link inside the group: the two owners' own business
    const auto* c = pact_.merge(*owner_, other);
    if (!c) {
      // Not again within a week of a no.
      const bool lately = std::any_of(pact_.cases().begin(), pact_.cases().end(), [&](const auto& x) {
        const auto& p = x.second.proposal;
        return p.matter == Matter::merge && p.other == other && x.second.outcome == Verdict::failed && now() < x.second.closed + 7 * 86400;
      });
      if (lately) issue_paper(pact_.finish(issuer_->key, other, now()));
      else if (issue_paper(pact_.propose(issuer_->key, merge_with(other), now()))) say_news("Your admins now vote on joining with " + (out ? network_name(network_id(other)) : a.asker_name) + ".");
    } else if (c->outcome == Verdict::failed) {
      issue_paper(pact_.finish(issuer_->key, other, now()));
    } else if (c->outcome == Verdict::passed && !out) {
      if (issue_paper(pact_.accept(issuer_->key, net_name_, other))) say_news("Your admins agreed. You are joined with " + a.asker_name + " now.");
    }
  }
  std::vector<PublicKey> agreed;
  for (const auto& x : pact_.cases()) {
    const auto& p = x.second.proposal;
    if (p.matter != Matter::merge || p.home != short_of(network_id(*owner_)) || x.second.outcome != Verdict::passed || now() > x.second.closed + 30 * 86400) continue;
    if (pact_.agreement(p.other) || pact_.knows(network_id(p.other)) || pact_.merge(*owner_, p.other) != &x.second) continue;
    if (std::any_of(asks.begin(), asks.end(), [&](const Agreement& a) { return a.asker == p.other || a.other == p.other; })) continue;
    agreed.push_back(p.other);
  }
  for (const auto& other : agreed) if (issue_paper(pact_.ask(issuer_->key, net_name_, other, now()))) say_news("Your admins agreed. The other network is asked now.");
}

void RadioNode::pact_tick() {
  if (!owner_ || !now()) return;
  renew_own_key();
  pact_.tick(now());
  drop_unfinished();
  if (pact_.changes() != pact_changes_) {
    pact_changes_ = pact_.changes();
    for (auto p = people_.begin(); p != people_.end();) {
      if (pact_.home(p->second.pass) || trusted(p->second)) { ++p; continue; }
      here_.erase(p->first);
      p = people_.erase(p);
    }
    if (link_ && !trusted(link_->session().peer)) { print_("This tower is no longer joined to your network."); stop(0); }
  }
  asking_.erase(std::remove_if(asking_.begin(), asking_.end(), [&](const Asking& a) { return seconds_ - a.seen > 3 * papers_every; }), asking_.end());
  if (link_) { if (seconds_ % 5 == 0) list_admins(); do_merges(); }
  if (pact_.unsaved() && seconds_ - pact_saved_ >= pact_saves_every()) save_pact();
  if (!link_ || seconds_ < papers_at_) return;
  papers_at_ = seconds_ + papers_every;
  for (const Bytes& b : paper_lists(link_->session().peer.pass.network)) if (link_) send_inside(b);
}

void RadioNode::on_pact(Reader& r) {
  const auto step = PactStep(r.u8());
  if (step == PactStep::list) {
    for (const Bytes& p : missing(r, link_->session().peer.pass.network)) for (const Bytes& b : paper_packets(p)) if (link_) send_inside(b);
  } else if (step == PactStep::near) {
    NearNetwork n;
    n.owner = r.arr<32>();
    n.tower = r.text(Pass::max_name);
    n.seen = r.u32();
    if (!r.done() || !pact_.home(link_->session().peer.pass)) return;
    const auto old = std::find_if(near_.begin(), near_.end(), [&](const NearNetwork& x) { return x.owner == n.owner; });
    if (old != near_.end()) near_.erase(old);
    if (near_.size() >= TowerNode::max_near) near_.erase(near_.begin());
    near_.push_back(n);  // the last one, for its size
  } else if (step == PactStep::near_size) {
    TowerNode::Size s;
    s.networks = r.u8();
    s.towers = r.u8();
    s.people = r.u8();
    if (r.done() && !near_.empty() && pact_.home(link_->session().peer.pass)) near_.back().size = s;
  } else if (step == PactStep::spot) {
    TowerNode::Spot s;
    s.key = r.arr<32>();
    s.network = r.arr<16>();
    s.name = r.text(Pass::max_name);
    s.lat = int32_t(r.u32());
    s.lon = int32_t(r.u32());
    s.at = r.u32();
    if (!r.done() || !pact_.home(link_->session().peer.pass)) return;
    spots_.erase(std::remove_if(spots_.begin(), spots_.end(), [&](const TowerNode::Spot& x) { return x.key == s.key || x.at + TowerNode::spot_lasts < now(); }), spots_.end());
    if (spots_.size() >= TowerNode::max_spots) spots_.erase(spots_.begin());
    spots_.push_back(s);
  } else if (step == PactStep::waiting) {
    AccessRequest q;
    q.key = r.arr<32>();
    q.hardware = r.arr<16>();
    q.name = r.text(Pass::max_name);
    q.note = r.text(AccessRequest::max_note);
    if (!r.done() || !pact_.home(link_->session().peer.pass) || !signer()) return;
    const auto old = std::find_if(asking_.begin(), asking_.end(), [&](const Asking& x) { return x.request.key == q.key; });
    if (old != asking_.end()) { *old = {q, seconds_}; return; }
    if (asking_.size() >= 20) return;
    asking_.push_back({q, seconds_});
    say_news(q.name + " asks to join your network. Code " + request_code(q.key) + ".");
  } else if (step == PactStep::paper || step == PactStep::part) {
    const auto paper = step == PactStep::part ? take_part(r, link_->session().peer.pass.id()) : std::optional<Bytes>(r.rest());
    if (r.ok() && paper && take_paper(*paper)) paper_news(*paper);
  }
}

void RadioNode::paper_news(const Bytes& paper) {
  if (const auto p = Pact::proposal_of(paper)) {
    const bool about_me = p->subject && p->subject->pass.key == key_.pub;
    if (now() >= p->ends()) return;
    if (about_me) say_news("The joined networks are voting. " + describe(*p) + ". The reason given: " + p->reason);
    else if (signer()) say_news("Vote started by " + home_name(p->home) + ": " + describe(*p) + (p->reason.empty() ? "" : ". " + p->reason));
    return;
  }
  if (!issuer_) return;
  if (const auto a = Pact::agreement_of(paper)) {
    if (!a->whole && a->other == *owner_) say_news(a->asker_name + " asks to join your networks.");
    else if (a->whole && a->asker == *owner_) say_news(a->other_name + " agreed. Your networks are joined.");
    else if (a->whole && a->other != *owner_) say_news(a->asker_name + " and " + a->other_name + " joined their networks.");
  } else if (const auto e = Pact::ending_of(paper)) {
    if (e->other == *owner_) say_news(network_name(network_id(e->by)) + " refused, or ended the link with your network.");
  }
}

bool RadioNode::issue_paper(const Bytes& paper) {
  if (paper.empty() || !pact_.take(paper, now())) return false;
  save_pact();
  for (const Bytes& b : paper_packets(paper)) if (link_) send_inside(b);
  return true;
}

std::optional<Credential> RadioNode::person_or_tower(const std::string& who) const {
  const auto matches = [&](const Pass& p) { return hex_of(p.id()) == who || request_code(p.key) == who; };
  for (const auto& p : people_) if (matches(p.second.pass)) return p.second;
  for (const auto& t : pact_.towers()) if (matches(t.second.pass)) return t.second;
  for (const auto& c : pact_.cases()) if (c.second.proposal.subject && matches(c.second.proposal.subject->pass)) return c.second.proposal.subject;
  return std::nullopt;
}

std::string RadioNode::home_name(const Short& home) const {
  if (home == short_of(network_id(*owner_))) return issuer_ ? printable(net_name_) : "your own network";
  for (const auto& n : pact_.networks()) if (short_of(n.first) == home) return network_name(n.first);
  return "network " + to_hex(home.data(), 4);
}

// network remove|ban|unban|revoke|restore <code> <reason>
void RadioNode::give_notice(Action a, std::string rest) {
  const std::string who = first_word(rest);
  const auto by = signer();
  if (!by) { print_("Only an admin can do that."); return; }
  // Whoever was banned is on nobody's list any more, so this radio keeps its own.
  struct Out { Id id, tag; std::string name; };
  std::vector<Out> out;
  if (const auto raw = storage_.get("banned")) {
    Reader r(*raw);
    while (r.ok() && !r.done()) { Out o; o.id = r.arr<16>(); o.tag = r.arr<16>(); o.name = r.text(Pass::max_name); if (r.ok()) out.push_back(o); }
  }
  if (who.empty()) {
    for (const Out& o : out) print_("banned|" + hex_of(o.id) + "|" + field(o.name));
    print_("banned|end");
    return;
  }
  Out them;
  const auto old = std::find_if(out.begin(), out.end(), [&](const Out& o) { return hex_of(o.id) == who; });
  if (const auto c = person_or_tower(who); c && (c->pass.role == Role::client || pact_.home(c->pass)))
    // Another network's scrambled hardware ID means nothing here.
    them = {c->pass.id(), pact_.home(c->pass) ? c->pass.hardware : Id{}, c->pass.name};
  else if (old != out.end()) them = *old;
  else { print_("Nobody here has that code. Type: people"); return; }
  if (them.id == permanent_id(key_.pub)) { print_("That is this radio."); return; }
  const auto n = make_notice(*by, a, them.id, them.tag, rest, seconds_, now());
  if (!n) { print_(a == Action::unban ? "Only the network's owner can let someone back in." : "Not done. A reason is up to 60 characters."); return; }
  if (a == Action::ban || a == Action::unban) {
    out.erase(std::remove_if(out.begin(), out.end(), [&](const Out& o) { return o.id == them.id; }), out.end());
    if (a == Action::ban) out.push_back(them);
    if (out.size() > 100) out.erase(out.begin());
    Writer w;
    for (const Out& o : out) { w.arr(o.id); w.arr(o.tag); w.text(o.name); }
    save("banned", w.out);
  }
  if (issuer_ && (a == Action::remove || a == Action::ban))
    if (const auto p = people_.find(them.id); p != people_.end()) {
      const PublicKey key = p->second.pass.key;
      people_.erase(p);
      here_.erase(them.id);
      list_admins(&key);  // no vote any more
    }
  const Bytes raw = n->encode();
  notices_.push_back(raw);
  if (notices_.size() > max_carried_notices) notices_.pop_front();
  if (link_) {
    Bytes b{uint8_t(Inside::notice)};
    b.insert(b.end(), raw.begin(), raw.end());
    send_inside(b);
  }
  static const char* const done[] = {"", "Removed: ", "Banned: ", "Allowed back: ", "No emergency voice for: ", "Emergency voice is back for: "};
  print_(done[int(a)] + printable(them.name) + (link_ ? "." : ". NO TOWER: it takes effect once this radio is near one. Don't switch it off before."));
}

// network allow <code> <level 1 to 5>, network decline <code>
void RadioNode::answer_request(bool yes, std::string rest) {
  const std::string code = first_word(rest);
  const auto level = rest.empty() ? std::optional<uint32_t>(1) : number(rest);
  const auto by = signer();
  if (!by) { print_("Only an admin can do that."); return; }
  const auto q = std::find_if(asking_.begin(), asking_.end(), [&](const Asking& a) { return request_code(a.request.key) == code; });
  if (q == asking_.end() || !link_) { print_("Nobody with that code is waiting on this tower."); return; }
  Bytes b{uint8_t(Inside::pact), uint8_t(yes ? PactStep::allow : PactStep::decline)};
  Bytes body = bytes_of(q->request.key);
  if (yes) {
    const auto c = level && *level >= 1 && *level <= 5 ? issue(*by, q->request.key, q->request.hardware, Grant{Role::client, Level(*level), q->request.name, 0, 365}, now()) : std::nullopt;
    if (!c) { print_("Not allowed in. An admin can't make another admin."); return; }
    body = c->encode();
  }
  b.insert(b.end(), body.begin(), body.end());
  send_inside(b);
  print_((yes ? "Allowed in: " : "Declined: ") + printable(q->request.name) + ".");
  asking_.erase(q);
}

// Only for whoever holds this radio. The backup is the network: never send it anywhere.
void RadioNode::network_command(std::string rest) {
  const std::string what = first_word(rest);
  if (what == "new" || what == "restore") {
    const auto had = storage_.get("netkey");
    Issuer i;
    HardwareSecret secret{};
    if (what == "new") {
      i.key = SigningKey::generate();
      random_bytes(secret.data(), secret.size());
    } else {
      std::string first = first_word(rest);
      if (first == "winternet-owner-1") first = first_word(rest);
      const auto k = exactly<64>(from_hex(first));
      const auto s = exactly<32>(from_hex(first_word(rest)));
      if (k && s) {
        i.key.secret = *k;
        std::copy(k->begin() + 32, k->end(), i.key.pub.begin());
        secret = *s;
      }
      // A mistyped key must not be saved: check that it really signs.
      if (!k || !s || !verify(i.key.pub, "HopCell owner key check", *from_hex("00"), sign(i.key, "HopCell owner key check", *from_hex("00")))) { print_("That is not a network's backup."); return; }
    }
    if (rest.empty() || rest.size() > Agreement::max_name) { print_("Give the network a name of 1 to 24 characters."); return; }
    if (had && !had->empty() && (what == "new" || !std::equal(i.key.secret.begin(), i.key.secret.end(), had->begin()))) {
      print_("This radio already holds the key of a network, so nothing was changed.");
      return;
    }
    Writer w;
    w.arr(i.key.secret);
    w.arr(secret);
    w.text(rest);
    if (!save("netkey", w.out) || !save("owner", bytes_of(i.key.pub))) return;
    set_owner(i.key.pub);
    renew_own_key();
    print_("network|made|" + field(net_name_));
    return;
  }
  if (what == "allow" || what == "decline") return answer_request(what == "allow", rest);
  if (what == "banned") return give_notice(Action::ban, "");
  static const std::pair<const char*, Action> actions[] = {{"remove", Action::remove}, {"ban", Action::ban}, {"unban", Action::unban}, {"revoke", Action::revoke}, {"restore-voice", Action::restore}};
  for (const auto& a : actions) if (what == a.first) { if (rest.empty()) print_("Use: network " + what + " <code> <reason>"); else give_notice(a.second, rest); return; }
  if (what == "key") {
    const auto key = exactly<32>(from_hex(first_word(rest)));
    const auto tag = exactly<16>(from_hex(first_word(rest)));
    const auto level = number(first_word(rest));
    const auto by = signer();
    if (!by) { print_("Only an admin can do that."); return; }
    if (!key || !tag || !level || *level < 1 || *level > 5) { print_("Use: network key <signing key> <tag> <level 1 to 5> <name>"); return; }
    const auto c = issue(*by, *key, *tag, Grant{Role::client, Level(*level), rest, 0, 365}, now());
    print_(c ? "approve " + to_hex(c->encode()) : "Not made. An admin can't make another admin, and a name is 1 to 24 characters.");
    return;
  }
  if (!issuer_) { print_("This radio doesn't hold a network's key. Use: network new <name>"); return; }
  if (what == "backup") {
    print_("backup|winternet-owner-1|" + to_hex(issuer_->key.secret.data(), 64) + "|" + to_hex(net_secret_.data(), 32) + "|" + field(net_name_));
  } else if (what == "tower") {
    const auto key = exactly<32>(from_hex(first_word(rest)));
    const auto hw = exactly<6>(from_hex(first_word(rest)));
    const auto c = key && hw ? issue(*issuer_, *key, hardware_tag(net_secret_, *hw), Grant{Role::tower, Level::none, rest, 0, 365}, now()) : std::nullopt;
    print_(c ? "setup " + to_hex(owner_->data(), 32) + " " + to_hex(net_secret_.data(), 32) + " " + to_hex(c->encode()) : "Use: network tower <signing key> <hardware ID> <name>");
  } else {
    print_("Your network is " + printable(net_name_) + ". Use: network backup, tower, key, remove, ban, unban, banned");
  }
}

void RadioNode::show_networks() {
  if (!owner_) { print_("net|none"); return; }
  const Id own = network_id(*owner_);
  const auto line = [&](const std::string& s) { print_("net|" + s); };
  line("begin");
  line("me|" + hex_of(own) + "|" + field(net_name_) + "|" + (issuer_ ? "1" : "0") + "|" + std::to_string(pact_.networks().size()) + "|" + std::to_string(int(level())) + "|" + std::to_string(now()) + "|" + (pact_.needs_vote() ? "1" : "0"));
  for (const auto& n : pact_.networks()) if (n.first != own) line("with|" + hex_of(n.first) + "|" + field(network_name(n.first)) + "|" + (pact_.agreement(n.second) ? "1" : "0"));
  for (const auto& n : near_) line("near|" + hex_of(network_id(n.owner)) + "|" + field(n.tower) + "|" + std::to_string(n.seen) + "|" + (pact_.knows(network_id(n.owner)) ? "1" : "0") + "|" + size_words(n.size.networks, n.size.towers, n.size.people));
  for (const auto& s : spots_) line("spot|" + hex_of(s.network) + "|" + field(s.name) + "|" + to_hex(s.key.data(), s.key.size()) + "|" + std::to_string(s.lat) + "|" + std::to_string(s.lon) + "|" + std::to_string(s.at));
  if (signer())
    for (const auto& a : pact_.asks()) {
      const bool out = a.asker == *owner_;
      const Id other = network_id(out ? a.other : a.asker);
      line("ask|" + hex_of(other) + "|" + field(out ? "" : a.asker_name) + "|" + (out ? "out" : "in") + "|" + std::to_string(a.at));
    }
  for (const auto& a : asking_) line("wait|" + request_code(a.request.key) + "|" + field(a.request.name) + "|" + field(a.request.note));
  for (const auto& t : pact_.towers()) line("tower|" + hex_of(t.second.pass.id()) + "|" + field(t.second.pass.name) + "|" + hex_of(t.second.pass.network) + "|" + (pact_.barred(t.first) ? "1" : "0") + "|" + to_hex(t.second.pass.key.data(), t.second.pass.key.size()));
  for (const auto& p : people_) line("person|" + hex_of(p.first) + "|" + field(p.second.pass.name) + "|" + hex_of(p.second.pass.network) + "|" + request_code(p.second.pass.key));
  for (const auto& x : pact_.cases()) {
    const auto& c = x.second;
    const auto& p = c.proposal;
    const auto t = c.tally();
    const SigningKey* k = voter();
    std::string mine = k && !c.result_only && pact_.votes_for(p, k->pub) ? "can" : "none";
    for (const Vote& v : c.votes) if (k && v.by == k->pub) mine = v.yes ? "yes" : "no";
    line("vote|" + hex_of(x.first) + "|" + std::to_string(int(p.matter)) + "|" + field(describe(p)) + "|" + field(p.reason) + "|" + field(home_name(p.home)) + "|" +
         std::to_string(p.at) + "|" + std::to_string(p.ends()) + "|" + std::to_string(t.yes) + "|" + std::to_string(t.no) + "|" + std::to_string(t.may) + "|" +
         std::to_string(t.least) + "|" + std::to_string(int(c.outcome)) + "|" + mine + "|" + (p.subject ? hex_of(p.subject->pass.id()) : ""));
  }
  const auto& r = pact_.rules();
  const auto& m = pact_.limits();
  line("rules|" + std::to_string(r.days) + "|" + std::to_string(r.percent) + "|" + std::to_string(r.least));
  line("limits|" + std::to_string(m.voice_seconds) + "|" + std::to_string(m.file_kb) + "|" + std::to_string(m.hours));
  line("channel|" + std::to_string(pact_.channel()) + "|" + std::to_string(pact_.channel_from()));
  line("end");
}

void RadioNode::net_command(std::string rest) {
  const std::string what = first_word(rest);
  if (what.empty()) { show_networks(); return; }
  const bool joining = what == "ask" || what == "accept" || what == "refuse";
  if (!issuer_ && !(joining && pact_.needs_vote()) && what != "yes" && what != "no" && what != "vote") { print_("Only the network's owner can do that, with the radio that holds its key."); return; }
  if (!voter()) { print_("Only an admin can do that."); return; }
  if (!now()) { print_("Set the time first."); return; }
  const std::string waits = link_ ? "" : " NO TOWER: it goes out once this radio is near one.";
  bool good = false;
  if (what == "leave") {
    int n = 0;
    for (const Bytes& p : pact_.leave(issuer_->key, now())) n += issue_paper(p);
    print_(n ? "Your network is on its own again." + waits : "Your network isn't joined with any other.");
  } else if (joining || what == "end") {
    const std::string id = first_word(rest);
    std::optional<PublicKey> other;
    for (const auto& n : near_) if (hex_of(network_id(n.owner)) == id) other = n.owner;
    for (const auto& n : pact_.networks()) if (hex_of(n.first) == id) other = n.second;
    for (const auto& a : pact_.asks()) for (const auto& k : {a.asker, a.other}) if (hex_of(network_id(k)) == id && k != *owner_) other = k;
    if (!other || *other == *owner_) { print_("No network near here has that ID. Type: net"); return; }
    if (joining && pact_.agreement(*other)) { print_("You already joined that network."); return; }
    const bool together = joining && pact_.needs_vote() && !pact_.knows(network_id(*other));
    if (!together && !issuer_) { print_("Only the network's owner can do that, with the radio that holds its key."); return; }
    if (together) {
      const auto* c = pact_.merge(*owner_, *other);
      if (c && c->outcome != Verdict::failed) { print_(c->outcome == Verdict::counting ? "The admins are voting on that. Type: net" : "The admins agreed already. The owner's radio does the rest."); return; }
      if (what == "refuse") { print_("The admins decide that together. Vote no."); return; }
      good = start_vote(merge_with(*other));
      print_(good ? "The vote has started, with your yes." + waits : "That vote can't be started. There can be 3 open at a time for each network, and 32 networks together, and everyone's votes must fit in this radio's memory.");
    } else if (what == "ask") {
      good = issue_paper(pact_.ask(issuer_->key, net_name_, *other, now()));
      print_(good ? "Asked. The other owner decides." + waits : "Not asked. Too many requests are waiting.");
    } else if (what == "accept") {
      good = issue_paper(pact_.accept(issuer_->key, net_name_, *other));
      print_(good ? "Your networks are joined." + waits : "Not joined. There is no request from them, or 32 networks are joined already.");
    } else {
      good = issue_paper(pact_.finish(issuer_->key, *other, now()));
      print_(good ? (what == "end" ? "Ended." : "Refused.") + waits : "Not done.");
    }
  } else if (what == "yes" || what == "no") {
    const auto id = exactly<16>(from_hex(rest));
    good = id && issue_paper(pact_.vote(*voter(), *id, what == "yes", now()));
    print_(good ? "Voted " + what + "." + waits : "Not counted. It is over, or you already voted, or you have no vote on it.");
  } else if (what == "vote") {
    Proposal p;
    const std::string about = first_word(rest);
    if (about == "tower" || about == "ban" || about == "back") {
      p.matter = about == "tower" ? Matter::remove_tower : about == "ban" ? Matter::ban_person : Matter::let_back;
      p.subject = person_or_tower(first_word(rest));
      if (!p.subject) { print_("Nobody has that code. Type: net"); return; }
      if (about == "back" && !pact_.barred(p.subject->pass.key)) { print_("They weren't voted out."); return; }
      if (about != "back" && pact_.barred(p.subject->pass.key)) { print_("They were already voted out."); return; }
      p.reason = rest;
    } else if (about == "channel" || about == "limits" || about == "rules") {
      p.matter = about == "channel" ? Matter::channel : about == "limits" ? Matter::limits : Matter::rules;
      for (uint8_t* v : {&p.a, &p.b, &p.c}) {
        if (about == "channel" && v != &p.a) break;
        const auto n = number(first_word(rest));
        if (!n || *n > 255) { print_("Use: net vote channel <number>, net vote limits <seconds> <kB> <hours>, net vote rules <days> <percent> <least>"); return; }
        *v = uint8_t(*n);
      }
      p.reason = rest;
    } else {
      print_("Use: net vote tower|ban|back <code> <reason>, or net vote channel|limits|rules <numbers> <reason>");
      return;
    }
    if (!pact_.joined()) { print_("There is nobody to vote with yet. Join another network first."); return; }
    if (p.subject && p.subject->pass.role == Role::tower && pact_.home(p.subject->pass)) { print_("That is your own network's tower. No vote is needed for it."); return; }
    if (p.subject && p.subject->pass.key == key_.pub) { print_("That is this radio."); return; }
    good = start_vote(p);
    print_(good ? "The vote has started, with your yes." + waits : "That vote can't be started. Check the numbers. There can be 3 open at a time for each network, a reason is up to 60 characters, and everyone's votes must fit in this radio's memory.");
  } else {
    print_("Use: net, net ask|accept|refuse|end <network>, net leave, net yes|no <vote>, net vote");
  }
}

}  // namespace hopcell
