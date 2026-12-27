#include "hopcell/pact.h"

#include "node_util.h"

namespace hopcell {
namespace {
constexpr const char* ask_mark = "HopCell join ask v1";
constexpr const char* join_mark = "HopCell join yes v1";
constexpr const char* end_mark = "HopCell join end v1";
constexpr const char* proposal_mark = "HopCell proposal v2";
constexpr const char* proposal_long_mark = "HopCell proposal v3";
constexpr const char* admins_mark = "HopCell admins v1";
constexpr const char* admins_long_mark = "HopCell admins v2";
constexpr const char* vote_mark = "HopCell vote v1";
constexpr uint8_t saved_version = 3;  // 2: fewer than 256 votes on each. 1: of firmware 7

bool in_future(Time t, Time now) { return uint64_t(t) > uint64_t(now) + Pact::slack; }

std::optional<Agreement> read_agreement(Reader& r, bool whole) {
  Agreement a;
  a.whole = whole;
  a.asker = r.arr<32>();
  a.other = r.arr<32>();
  a.at = r.u32();
  a.asker_name = r.text(Agreement::max_name);
  a.first = r.arr<64>();
  if (whole) { a.other_name = r.text(Agreement::max_name); a.second = r.arr<64>(); }
  if (!r.done() || a.asker == a.other) return std::nullopt;
  return a;
}
std::optional<Proposal> read_proposal(const Bytes& b) {
  Reader r(b);
  Proposal p;
  const auto kind = Paper(r.u8());
  const bool wide = kind == Paper::proposal_long;
  if (kind != Paper::proposal && kind != Paper::proposal_7 && !wide) return std::nullopt;
  const bool seven = kind == Paper::proposal_7;
  if (seven) p.of_7 = b;
  const uint8_t m = r.u8();
  if (m < 1 || m > uint8_t(seven ? Matter::rules : Matter::merge)) return std::nullopt;
  p.matter = Matter(m);
  p.by = r.arr<32>();
  p.home = seven ? short_of(network_id(p.by)) : r.arr<8>();
  p.at = r.u32();
  p.a = r.u8();
  p.b = r.u8();
  p.c = r.u8();
  p.rules = {r.u8(), r.u8(), r.u8()};
  p.reason = r.text(Proposal::max_reason);
  const Bytes s = r.blob(Credential::max_size);
  if (!s.empty()) { p.subject = Credential::decode(s); if (!p.subject) return std::nullopt; }
  const size_t n = r.u8();
  if (n > Proposal::max_members) return std::nullopt;
  if (p.matter == Matter::merge) { p.other = r.arr<32>(); p.name = r.text(Proposal::max_name); }
  for (size_t i = 0; i < n && r.ok(); i++) {
    Proposal::Member x;
    if (seven) x.network = short_of(r.arr<16>());
    else {
      x.network = r.arr<8>();
      for (int k = wide ? r.u16() : r.u8(); k > 0 && r.ok(); k--) x.admins.push_back(r.arr<4>());
    }
    p.members.push_back(x);
  }
  p.sig = r.arr<64>();
  if (!r.done() || (!seven && wide != p.is_long())) return std::nullopt;
  return p;
}
bool about_someone(Matter m) { return m == Matter::remove_tower || m == Matter::ban_person || m == Matter::let_back; }

// What has to be right about a proposal, whoever sends it.
bool sensible(const Proposal& p) {
  if (!p.rules.good() || p.members.size() < 2) return false;
  for (size_t i = 0; i < p.members.size(); i++) {
    if (i && !(p.members[i - 1].network < p.members[i].network)) return false;
    const auto& a = p.members[i].admins;
    for (size_t k = 1; k < a.size(); k++) if (!(a[k - 1] < a[k])) return false;
  }
  if (about_someone(p.matter) != p.subject.has_value()) return false;
  if (!p.member(p.home) || p.voters() < 1) return false;
  switch (p.matter) {
    case Matter::remove_tower: return p.subject->pass.role == Role::tower;
    case Matter::ban_person: return p.subject->pass.role == Role::client;
    case Matter::let_back: return true;
    case Matter::channel: return canada::allowed_channel(p.a);
    case Matter::limits: return p.a >= 5 && p.a <= 30 && p.b <= 100 && p.c >= 1 && p.c <= 24;
    case Matter::rules: return Rules{p.a, p.b, p.c}.good();
    case Matter::merge: return p.members.size() >= Pact::big && !p.name.empty() && !p.member(short_of(network_id(p.other)));
  }
  return false;
}
}  // namespace

Short short_of(const Id& network) {
  Short s;
  std::copy(network.begin(), network.begin() + long(s.size()), s.begin());
  return s;
}
Seat seat_of(const PublicKey& admin) {
  const Id id = permanent_id(admin);
  Seat s;
  std::copy(id.begin(), id.begin() + long(s.size()), s.begin());
  return s;
}

// --- The papers ---

size_t Admins::active() const { return size_t(std::count_if(all.begin(), all.end(), [](const Entry& e) { return !e.until; })); }
Bytes Admins::body() const {
  Writer w;
  w.arr(owner);
  w.u32(at);
  if (is_long()) w.u16(uint16_t(all.size())); else w.u8(uint8_t(all.size()));
  for (const Entry& e : all) { w.arr(e.seat); w.u32(e.since); w.u32(e.until); }
  return w.out;
}
Bytes Admins::encode() const {
  Writer w;
  w.u8(uint8_t(is_long() ? Paper::admins_long : Paper::admins));
  w.raw(body());
  w.arr(sig);
  return w.out;
}

Bytes Agreement::ask_body() const {
  Writer w;
  w.arr(asker);
  w.arr(other);
  w.u32(at);
  w.text(asker_name);
  return w.out;
}
Bytes Agreement::join_body() const {
  Writer w;
  w.raw(ask_body());
  w.arr(first);
  w.text(other_name);
  return w.out;
}
Bytes Agreement::encode() const {
  Writer w;
  w.u8(uint8_t(whole ? Paper::join : Paper::ask));
  w.raw(ask_body());
  w.arr(first);
  if (whole) { w.text(other_name); w.arr(second); }
  return w.out;
}
Bytes Ending::body() const {
  Writer w;
  w.arr(by);
  w.arr(other);
  w.u32(at);
  return w.out;
}
Bytes Ending::encode() const {
  Writer w;
  w.u8(uint8_t(Paper::end));
  w.raw(body());
  w.arr(sig);
  return w.out;
}
Bytes Proposal::body() const {
  if (!of_7.empty()) return Bytes(of_7.begin() + 1, of_7.end() - 64);
  return write(is_long());
}
bool Proposal::is_long() const {
  if (!of_7.empty()) return false;
  if (std::any_of(members.begin(), members.end(), [](const Member& m) { return m.admins.size() > Admins::short_active; })) return true;
  return write(false).size() + 1 + sig.size() > max_size;
}
Bytes Proposal::write(bool wide) const {
  Writer w;
  w.u8(uint8_t(matter));
  w.arr(by);
  w.arr(home);
  w.u32(at);
  for (uint8_t v : {a, b, c, rules.days, rules.percent, rules.least}) w.u8(v);
  w.text(reason);
  w.blob(subject ? subject->encode() : Bytes{});
  w.u8(uint8_t(members.size()));
  if (matter == Matter::merge) { w.arr(other); w.text(name); }
  for (const Member& m : members) {
    w.arr(m.network);
    if (wide) w.u16(uint16_t(m.admins.size())); else w.u8(uint8_t(m.admins.size()));
    for (const Seat& x : m.admins) w.arr(x);
  }
  return w.out;
}
Bytes Proposal::encode() const {
  if (!of_7.empty()) return of_7;
  Writer w;
  w.u8(uint8_t(is_long() ? Paper::proposal_long : Paper::proposal));
  w.raw(body());
  w.arr(sig);
  return w.out;
}
Id Proposal::id() const {
  const auto h = hash("HopCell proposal id", body());
  Id i;
  std::copy(h.begin(), h.begin() + 16, i.begin());
  return i;
}
const Proposal::Member* Proposal::member(const Short& network) const {
  const auto m = std::lower_bound(members.begin(), members.end(), network, [](const Member& x, const Short& n) { return x.network < n; });
  return m != members.end() && m->network == network ? &*m : nullptr;
}
size_t Proposal::everyone() const {
  size_t n = 0;
  for (const Member& m : members) n += 1 + m.admins.size();
  return n;
}
size_t Proposal::voters() const {
  const Member* theirs = subject ? member(short_of(subject->pass.network)) : nullptr;
  if (!theirs) return everyone();
  if (subject->pass.role == Role::tower) return everyone() - 1;
  return everyone() - (std::binary_search(theirs->admins.begin(), theirs->admins.end(), seat_of(subject->pass.key)) ? 1 : 0);
}
Bytes Vote::body() const {
  Writer w;
  w.arr(by);
  w.arr(proposal);
  w.u8(yes);
  w.u32(at);
  return w.out;
}
Bytes Vote::encode() const {
  Writer w;
  w.u8(uint8_t(Paper::vote));
  w.raw(body());
  w.arr(sig);
  return w.out;
}

// --- Counting ---

Verdict count_votes(const Proposal& p, const std::vector<Vote>& all, Time now, Time* closed) {
  std::vector<Vote> votes = all;
  std::sort(votes.begin(), votes.end(), [](const Vote& x, const Vote& y) { return std::tie(x.at, x.sig) < std::tie(y.at, y.sig); });
  const size_t may = p.voters(), least = p.least();
  size_t yes = 0, no = 0;
  for (const Vote& v : votes) {
    (v.yes ? yes : no)++;
    if (yes + no < least) continue;
    const bool in = yes * 100 >= may * p.rules.percent, out = no * 100 >= may * p.rules.percent;
    if (!in && !out) continue;
    if (closed) *closed = std::max(v.at, p.at);
    return in ? Verdict::passed : Verdict::failed;
  }
  if (now < p.ends()) return Verdict::counting;
  if (closed) *closed = p.ends();
  const size_t given = yes + no;
  return given && given >= least && yes * 100 >= given * p.rules.percent ? Verdict::passed : Verdict::failed;
}

// --- Who is joined ---

void Pact::start(const PublicKey& owner, const PublicKey& mine) {
  owner_ = owner;
  own_ = network_id(owner);
  mine_ = mine;
  work_out(0);
}

Pact::Pair Pact::pair_of(const PublicKey& a, const PublicKey& b) {
  const Id x = network_id(a), y = network_id(b);
  return x < y ? Pair{x, y} : Pair{y, x};
}
bool Pact::holds(const Agreement& a) const {
  const auto e = endings_.find(pair_of(a.asker, a.other));
  return a.whole && (e == endings_.end() || e->second.at < a.at);
}

// Every network that can be reached from one of them, by agreements made up to `before`.
std::map<Id, PublicKey> Pact::reach(const PublicKey& from, Time before) const {
  std::map<Id, PublicKey> found{{network_id(from), from}};
  for (bool more = true; more;) {
    more = false;
    for (const auto& x : agreements_) {
      const Agreement& a = x.second;
      const bool one = found.count(x.first.first) != 0, two = found.count(x.first.second) != 0;
      if (one == two || a.at > before || !holds(a)) continue;
      const PublicKey& next = found.count(network_id(a.asker)) ? a.other : a.asker;
      found.emplace(network_id(next), next);
      more = true;
    }
  }
  return found;
}

std::optional<PublicKey> Pact::owner_of(const Id& network) const {
  const auto n = networks_.find(network);
  return n == networks_.end() ? std::nullopt : std::optional<PublicKey>(n->second);
}
const Agreement* Pact::agreement(const PublicKey& other) const {
  if (!owner_) return nullptr;
  const auto a = agreements_.find(pair_of(*owner_, other));
  return a != agreements_.end() && holds(a->second) ? &a->second : nullptr;
}
bool Pact::may_link(const Id& network) const {
  const auto other = owner_of(network);
  if (!other) return false;
  if (network == own_) return true;
  if (alone_) return false;
  return !endings_.count(pair_of(*owner_, *other)) || agreement(*other);
}
std::string Pact::network_name(const Id& network) const {
  const Agreement* best = nullptr;
  bool asker = false;
  for (const auto& x : agreements_) {
    const Agreement& a = x.second;
    const bool is_asker = network_id(a.asker) == network;
    if (!is_asker && network_id(a.other) != network) continue;
    if (!best || a.at > best->at) { best = &a; asker = is_asker; }
  }
  return best ? asker ? best->asker_name : best->other_name : "";
}

// --- Taking papers ---

bool Pact::take(const Bytes& paper, Time now) {
  if (!owner_ || !now || paper.empty() || paper.size() > max_paper) return false;
  Reader r(paper);
  bool good = false;
  switch (Paper(r.u8())) {
    case Paper::ask: good = take_agreement(r, false, now); break;
    case Paper::join: good = take_agreement(r, true, now); break;
    case Paper::end: good = take_ending(paper, now); break;
    case Paper::proposal: case Paper::proposal_long: good = take_proposal(paper, now); break;
    case Paper::vote: good = take_vote(r, now); break;
    case Paper::admins: case Paper::admins_long: good = take_admins(paper, now); break;
    case Paper::tower: return take_tower(r, now);  // not saved: every tower tells again
    default: return false;
  }
  if (good) { touch(); work_out(now); }
  return good;
}

bool Pact::take_agreement(Reader& r, bool whole, Time now) {
  const auto a = read_agreement(r, whole);
  if (!a || in_future(a->at, now)) return false;
  const Pair pair = pair_of(a->asker, a->other);
  const auto e = endings_.find(pair);
  if (e != endings_.end() && e->second.at >= a->at) return false;
  const auto old = agreements_.find(pair);
  if (old != agreements_.end() && old->second.at >= a->at && (!whole || old->second.at > a->at || old->second.encode() <= a->encode())) return false;
  if (!whole) {
    // Only the two networks in it have to know.
    if (a->asker != *owner_ && a->other != *owner_) return false;
    if (now > a->at && now - a->at > ask_lasts) return false;
    const auto same = std::find_if(asks_.begin(), asks_.end(), [&](const Agreement& x) { return x.asker == a->asker && x.other == a->other; });
    if (same != asks_.end() && same->at >= a->at) return false;
    if (same == asks_.end() && asks_.size() >= max_asks) return false;
    if (!verify(a->asker, ask_mark, a->ask_body(), a->first)) return false;
    if (same != asks_.end()) *same = *a; else asks_.push_back(*a);
    return true;
  }
  // It has to be connected to this network, or anyone could fill the memory with networks they made up.
  const bool one = networks_.count(pair.first) != 0, two = networks_.count(pair.second) != 0;
  if (!one && !two) return false;
  if ((one != two && networks_.size() >= max_networks) || (old == agreements_.end() && agreements_.size() >= max_agreements)) return false;
  if (one != two && !may_attach(*a, now)) return false;
  if (!verify(a->asker, ask_mark, a->ask_body(), a->first) || !verify(a->other, join_mark, a->join_body(), a->second)) return false;
  agreements_[pair] = *a;
  if (networks_.size() == 1) arrived_[own_] = now;  // this network is the one that arrives
  if (one != two) {  // who came with a group that is still arriving, arrived with it
    const Id& known = one ? pair.first : pair.second;
    const auto with = arrived_.find(known);
    const Time when = with != arrived_.end() && now < with->second + arriving ? with->second : now;
    for (const auto& n : reach(*owner_, UINT32_MAX)) if (!networks_.count(n.first)) arrived_[n.first] = when;
  }
  asks_.erase(std::remove_if(asks_.begin(), asks_.end(), [&](const Agreement& x) { return pair_of(x.asker, x.other) == pair && x.at <= a->at; }), asks_.end());
  return true;
}

// Joining others is a decision of the whole group, once it is big enough. The other group counts its
// own votes: its owner signs only after that, and its own towers refuse the agreement otherwise.
bool Pact::may_attach(const Agreement& a, Time now) const {
  if (!needs_vote()) return true;
  const Case* c = merge(a.asker, a.other);
  if (c && c->outcome == Verdict::passed) return true;
  const Id x = network_id(a.asker), y = network_id(a.other);
  const auto with = arrived_.find(networks_.count(x) ? x : y);
  return with != arrived_.end() && now < with->second + arriving;
}

const Pact::Case* Pact::merge(const PublicKey& a, const PublicKey& b) const {
  const Short x = short_of(network_id(a)), y = short_of(network_id(b));
  const auto e = endings_.find(pair_of(a, b));
  const Case* best = nullptr;
  for (const auto& i : cases_) {
    const Case& c = i.second;
    const Proposal& p = c.proposal;
    if (p.matter != Matter::merge || !((p.home == x && p.other == b) || (p.home == y && p.other == a))) continue;
    if (e != endings_.end() && (c.outcome == Verdict::counting ? p.at : c.closed) <= e->second.at) continue;
    if (!best || p.at > best->proposal.at) best = &c;
  }
  return best;
}

bool Pact::take_ending(const Bytes& paper, Time now) {
  const auto read = ending_of(paper);
  if (!read || in_future(read->at, now)) return false;
  const Ending& e = *read;
  const Pair pair = pair_of(e.by, e.other);
  if (!networks_.count(pair.first) && !networks_.count(pair.second)) return false;
  const auto old = endings_.find(pair);
  if (old != endings_.end() && old->second.at >= e.at) return false;
  // Refusing a stranger is kept as well, or their request would come back from another tower.
  if (old == endings_.end() && endings_.size() >= max_endings) {
    const auto spare = std::find_if(endings_.begin(), endings_.end(), [&](const auto& x) { return !agreements_.count(x.first); });
    if (spare == endings_.end()) return false;
    endings_.erase(spare);
  }
  if (!verify(e.by, end_mark, e.body(), e.sig)) return false;
  endings_[pair] = e;
  asks_.erase(std::remove_if(asks_.begin(), asks_.end(), [&](const Agreement& x) { return pair_of(x.asker, x.other) == pair && x.at <= e.at; }), asks_.end());
  return true;
}

bool Pact::take_proposal(const Bytes& paper, Time now) {
  const auto p = read_proposal(paper);
  if (!p || !p->of_7.empty() || in_future(p->at, now) || !sensible(*p)) return false;
  const Id id = p->id();
  if (cases_.count(id)) return false;
  // It must name everyone who was joined by then, so nobody can leave out those who would say no.
  // An hour is allowed for an agreement to get around.
  const auto starter = ever(p->home);
  if (!starter) return false;
  for (const auto& n : reach(*starter, p->at > settle ? p->at - settle : 0))
    if (!p->member(short_of(n.first))) return false;
  // And those it names must be known, or somebody could bring votes from networks they made up. For
  // a vote of long ago, some may have left since. Their votes don't count here.
  const auto known = std::count_if(p->members.begin(), p->members.end(), [&](const auto& m) { return ever(m.network).has_value(); });
  if (size_t(known) * 2 < p->members.size() || (now < p->ends() && size_t(known) < p->members.size()) || !joined()) return false;
  if (!p->member(short_of(own_)) && now < p->ends()) return false;
  if (!(p->rules == rules_at(p->at)) && !(p->rules == rules_at(p->at > late ? p->at - late : 0))) return false;
  if (now < p->ends()) {
    const auto open = std::count_if(cases_.begin(), cases_.end(), [&](const auto& c) { return c.second.proposal.home == p->home && c.second.outcome == Verdict::counting; });
    if (size_t(open) >= open_each) return false;
  }
  if (!right_voters(*p) || votes_for(*p, p->by) != p->home) return false;
  if (!verify(p->by, p->is_long() ? proposal_long_mark : proposal_mark, p->body(), p->sig)) return false;
  if (p->subject) {  // the key it is about must be a real one, or it could name the wrong owner
    const auto owner = owner_of(p->subject->pass.network);
    if (!owner || check_credential(*owner, *p->subject, std::max(p->subject->pass.issued, Time(1))) != Result::ok) return false;
  }
  // Everybody's vote has to fit too. The oldest ones that were voted down make room.
  const size_t need = paper.size() + p->voters() * Vote::size;
  size_t spared = 0;
  for (const auto& c : cases_) if (c.second.outcome == Verdict::failed) spared += c.second.proposal.encode().size() + c.second.votes.size() * Vote::size;
  if (used() + need > room_ + spared) return false;
  while (cases_.size() >= max_proposals || used() + need > room_) {
    auto spare = cases_.end();
    for (auto c = cases_.begin(); c != cases_.end(); ++c)
      if (c->second.outcome == Verdict::failed && (spare == cases_.end() || c->second.closed < spare->second.closed)) spare = c;
    if (spare == cases_.end()) return false;
    cases_.erase(spare);
  }
  Case c;
  c.proposal = *p;
  c.learned = now;
  cases_.emplace(id, c);
  return true;
}

std::optional<PublicKey> Pact::ever(const Short& network) const {
  for (const auto& n : networks_) if (short_of(n.first) == network) return n.second;
  for (const auto& a : agreements_) {
    if (short_of(network_id(a.second.asker)) == network) return a.second.asker;
    if (short_of(network_id(a.second.other)) == network) return a.second.other;
  }
  return std::nullopt;
}
const Admins* Pact::admins(const PublicKey& owner) const {
  const auto a = admins_.find(owner);
  return a == admins_.end() ? nullptr : &a->second;
}

// Every admin of back then, and nobody else. Around the time that the list changed, both are fine.
bool Pact::right_voters(const Proposal& p) const {
  for (const auto& m : p.members) {
    const auto owner = ever(m.network);
    if (!owner) continue;
    const Admins* list = admins(*owner);
    if (!list) { if (!m.admins.empty()) return false; continue; }
    for (const auto& e : list->all)
      if (e.since != e.until && uint64_t(e.since) + late <= p.at && (!e.until || e.until > p.at) && !std::binary_search(m.admins.begin(), m.admins.end(), e.seat)) return false;
    for (const Seat& s : m.admins)
      if (std::none_of(list->all.begin(), list->all.end(), [&](const auto& e) { return e.seat == s && e.since != e.until && e.since <= uint64_t(p.at) + slack && (!e.until || uint64_t(e.until) + late > p.at); })) return false;
  }
  return true;
}

std::optional<Short> Pact::votes_for(const Proposal& p, const PublicKey& who) const {
  const Short theirs = p.subject ? short_of(p.subject->pass.network) : Short{};
  const Short own = short_of(network_id(who));
  if (p.member(own) && ever(own)) return p.subject && p.subject->pass.role == Role::tower && own == theirs ? std::nullopt : std::optional<Short>(own);
  if (p.subject && p.subject->pass.key == who) return std::nullopt;
  const Seat seat = seat_of(who);
  for (const auto& m : p.members) if (std::binary_search(m.admins.begin(), m.admins.end(), seat) && ever(m.network)) return m.network;
  return std::nullopt;
}

bool Pact::take_admins(const Bytes& paper, Time now) {
  const auto a = admins_of(paper);
  if (!a || in_future(a->at, now) || !ever(short_of(network_id(a->owner)))) return false;
  const auto old = admins_.find(a->owner);
  if (old != admins_.end() && old->second.at >= a->at) return false;
  // A list in the short form always fits. A long one may take half of the memory at most, together with the others.
  if (a->is_long()) {
    size_t lists = paper.size();
    for (const auto& x : admins_) if (x.first != a->owner) lists += x.second.encode().size();
    if (lists > room_ / 2) return false;
  }
  if (!verify(a->owner, a->is_long() ? admins_long_mark : admins_mark, a->body(), a->sig)) return false;
  admins_[a->owner] = *a;
  return true;
}

bool Pact::take_vote(Reader& r, Time now) {
  Vote v;
  v.by = r.arr<32>();
  v.proposal = r.arr<16>();
  const uint8_t yes = r.u8();
  v.yes = yes == 1;
  v.at = r.u32();
  v.sig = r.arr<64>();
  if (!r.done() || yes > 1 || in_future(v.at, now)) return false;
  const auto found = cases_.find(v.proposal);
  if (found == cases_.end()) return false;
  Case& c = found->second;
  const Proposal& p = c.proposal;
  const auto home = votes_for(p, v.by);
  if (!home) return false;
  v.network = *home;
  if (uint64_t(v.at) + slack < p.at || v.at >= p.ends()) return false;
  // Late votes count while they may still be on their way. After that, a vote with an old date on it
  // could change what was already settled.
  if (now >= std::max({p.ends() + late, c.learned + settle, woke_ + settle})) return false;
  for (const Vote& x : c.votes) if (x.by == v.by) return false;  // a vote can't be changed
  if (!verify(v.by, vote_mark, v.body(), v.sig)) return false;
  v.name = name_of(v.encode());
  c.votes.push_back(v);
  return true;
}

bool Pact::take_tower(Reader& r, Time now) {
  const auto c = Credential::decode(r.blob(Credential::max_size));
  if (!r.done() || !c || c->pass.role != Role::tower) return false;
  const auto old = towers_.find(c->pass.key);
  if (old != towers_.end() && old->second.pass.issued >= c->pass.issued) return false;
  if (old == towers_.end() && towers_.size() >= max_towers) return false;
  const auto owner = owner_of(c->pass.network);
  if (!owner || check_credential(*owner, *c, now) != Result::ok) return false;
  towers_[c->pass.key] = *c;
  return true;
}

// --- Working out the result ---

// A decision holds for as long as this network is still joined to one of the others that made it.
bool Pact::in_force(const Case& c) const {
  return c.outcome == Verdict::passed && std::any_of(c.proposal.members.begin(), c.proposal.members.end(), [&](const auto& m) {
    return std::any_of(networks_.begin(), networks_.end(), [&](const auto& n) { return n.first != own_ && short_of(n.first) == m.network; });
  });
}

Rules Pact::rules_at(Time t) const {
  Rules best;
  Time when = 0;
  for (const auto& x : cases_) {
    const Case& c = x.second;
    if (c.proposal.matter != Matter::rules || !in_force(c) || c.closed > t || c.closed < when) continue;
    when = c.closed;
    best = {c.proposal.a, c.proposal.b, c.proposal.c};
  }
  return best;
}

void Pact::settle_case(Case& c, Time now) {
  const Time ends = c.proposal.ends();
  // A vote that ran its full time can still change for a day, by votes that were on their way.
  if (c.outcome != Verdict::counting && (c.closed != ends || now >= std::max({ends + late, c.learned + settle, woke_ + settle}))) return;
  Time closed = 0;
  Verdict o = count_votes(c.proposal, c.votes, now, &closed);
  // Somebody could keep a vote to themselves, and show it when it is over. So whoever hears of one
  // only then wants to see a yes from more than one network, unless only one could vote.
  if (o == Verdict::passed && closed == ends && c.learned >= ends && c.proposal.member(short_of(own_))) {
    std::set<Short> yes;
    for (const Vote& v : c.votes) if (v.yes) yes.insert(v.network);
    if (yes.size() < 2 && c.proposal.members.size() > 2) o = Verdict::failed;
  }
  if (o == Verdict::counting || o == c.outcome) return;
  // Whoever hears of it late, or was switched off, gets the answers one by one.
  if (closed == ends && (now < woke_ + settle || (c.learned >= ends && now < c.learned + settle))) return;
  c.outcome = o;
  c.closed = closed;
  changed_ = true;
  if (on_settled) on_settled(c);
}

void Pact::work_out(Time now) {
  dirty_ = false;
  if (!owner_) return;
  const auto networks = networks_;
  const auto barred = barred_;
  networks_ = reach(*owner_, UINT32_MAX);
  for (auto a = arrived_.begin(); a != arrived_.end();) a = networks_.count(a->first) ? std::next(a) : arrived_.erase(a);
  if (now) for (auto& c : cases_) settle_case(c.second, now);
  limits_ = {};
  rules_ = rules_at(UINT32_MAX);
  channel_ = 0;
  channel_from_ = 0;
  barred_.clear();
  Time limits_from = 0;
  std::map<PublicKey, std::pair<Time, bool>> verdicts;
  for (const auto& x : cases_) {
    const Case& c = x.second;
    const Proposal& p = c.proposal;
    if (!in_force(c)) continue;
    if (p.matter == Matter::channel && c.closed >= channel_from_) { channel_ = p.a; channel_from_ = c.closed; }
    if (p.matter == Matter::limits && c.closed >= limits_from) { limits_ = {p.a, p.b, p.c}; limits_from = c.closed; }
    if (!p.subject) continue;
    auto& v = verdicts[p.subject->pass.key];
    if (c.closed >= v.first) v = {c.closed, p.matter != Matter::let_back};
  }
  for (const auto& v : verdicts) if (v.second.second) barred_.insert(v.first);
  if (networks != networks_ || barred != barred_) changes_++;
}

void Pact::tick(Time now) {
  if (!owner_ || !now) return;
  if (now > ticked_ + slack || now + slack < ticked_) woke_ = now;
  ticked_ = now;
  bool again = dirty_;
  for (const auto& x : cases_) if (x.second.outcome == Verdict::counting && now >= x.second.proposal.ends()) again = true;
  const auto before = asks_.size() + cases_.size();
  asks_.erase(std::remove_if(asks_.begin(), asks_.end(), [&](const Agreement& a) { return now > a.at && now - a.at > ask_lasts; }), asks_.end());
  for (auto c = cases_.begin(); c != cases_.end();)
    c = c->second.outcome == Verdict::failed && now > c->second.proposal.ends() + 14 * 86400 ? cases_.erase(c) : std::next(c);
  if (asks_.size() + cases_.size() != before) changed_ = again = true;
  // An old decision that a newer one replaced is no longer needed.
  for (auto c = cases_.begin(); c != cases_.end();) {
    const Case& old = c->second;
    const bool replaced = old.outcome == Verdict::passed && now > old.closed + 60 * 86400 && (old.proposal.matter == Matter::merge || std::any_of(cases_.begin(), cases_.end(), [&](const auto& x) {
      const Case& n = x.second;
      if (n.outcome != Verdict::passed || n.closed <= old.closed) return false;
      if (old.proposal.subject) return n.proposal.subject && n.proposal.subject->pass.key == old.proposal.subject->pass.key;
      return n.proposal.matter == old.proposal.matter;
    }));
    if (replaced) { c = cases_.erase(c); changed_ = again = true; } else ++c;
  }
  for (auto t = towers_.begin(); t != towers_.end();) t = now >= t->second.pass.expires || !knows(t->second.pass.network) ? towers_.erase(t) : std::next(t);
  if (again) work_out(now);
}

Result Pact::check(const Credential& c, Time now, const NoticeStore* own) const {
  if (!owner_) return Result::wrong_network;
  const Pass& p = c.pass;
  const bool here = p.network == own_;
  Result r;
  if (here) {
    r = own ? own->check(c, now) : check_credential(*owner_, c, now);
  } else {
    const auto owner = owner_of(p.network);
    if (!owner) return Result::wrong_network;
    r = check_credential(*owner, c, now);
    if (r == Result::ok && own) r = own->refuses(p);
  }
  if (r != Result::ok || p.key == mine_) return r;
  if (alone_ && !here) return Result::removed;
  // A tower that was voted out only serves its own network. Its own people may still use it.
  if (barred(mine_) && !here) return Result::removed;
  if (barred(p.key) && (own || !here || p.role == Role::client)) return p.role == Role::tower ? Result::removed : Result::banned;
  return Result::ok;
}

void Pact::met(const PublicKey& key, const Id& tag) {
  if (!barred(key) || met_.count(key) || met_.size() >= 64) return;
  met_[key] = tag;
  changed_ = true;
}
bool Pact::tag_barred(const Id& tag) const {
  for (const auto& m : met_) if (m.second == tag && barred(m.first)) return true;
  // The network that let them in made this one itself.
  for (const auto& x : cases_)
    if (const auto& s = x.second.proposal.subject; s && s->pass.network == own_ && s->pass.hardware == tag && barred(s->pass.key)) return true;
  return false;
}

// --- Passing on and saving ---

std::optional<Agreement> Pact::agreement_of(const Bytes& paper) {
  Reader r(paper);
  const auto k = Paper(r.u8());
  return k == Paper::ask || k == Paper::join ? read_agreement(r, k == Paper::join) : std::nullopt;
}
std::optional<Proposal> Pact::proposal_of(const Bytes& paper) { return read_proposal(paper); }
std::optional<Admins> Pact::admins_of(const Bytes& paper) {
  Reader r(paper);
  const auto kind = Paper(r.u8());
  if (kind != Paper::admins && kind != Paper::admins_long) return std::nullopt;
  Admins a;
  a.owner = r.arr<32>();
  a.at = r.u32();
  const size_t n = kind == Paper::admins_long ? r.u16() : r.u8();
  for (size_t i = 0; i < n && r.ok(); i++) {
    Admins::Entry e;
    e.seat = r.arr<4>();
    e.since = r.u32();
    e.until = r.u32();
    if (!e.since || (e.until && e.until < e.since) || e.since > a.at || e.until > a.at) return std::nullopt;
    a.all.push_back(e);
  }
  a.sig = r.arr<64>();
  return r.done() && a.is_long() == (kind == Paper::admins_long) ? std::optional<Admins>(a) : std::nullopt;
}
std::optional<Ending> Pact::ending_of(const Bytes& paper) {
  Reader r(paper);
  if (Paper(r.u8()) != Paper::end) return std::nullopt;
  Ending e;
  e.by = r.arr<32>();
  e.other = r.arr<32>();
  e.at = r.u32();
  e.sig = r.arr<64>();
  return r.done() ? std::optional<Ending>(e) : std::nullopt;
}

Pact::Name Pact::name_of(const Bytes& paper) {
  const auto h = hash("HopCell paper", paper);
  Name n;
  std::copy(h.begin(), h.begin() + long(n.size()), n.begin());
  return n;
}
std::map<Pact::Name, Bytes> Pact::papers(bool with_asks) const {
  std::map<Name, Bytes> out;
  const auto add = [&](const Bytes& b) { out.emplace(name_of(b), b); };
  for (const auto& a : agreements_) add(a.second.encode());
  for (const auto& e : endings_) add(e.second.encode());
  for (const auto& a : admins_) add(a.second.encode());
  for (const auto& c : cases_) {
    if (!c.second.proposal.of_7.empty()) continue;
    add(c.second.proposal.encode());
    for (const Vote& v : c.second.votes) out.emplace(v.name, v.encode());
  }
  for (const auto& t : towers_) {
    Writer w;
    w.u8(uint8_t(Paper::tower));
    w.blob(t.second.encode());
    add(w.out);
  }
  if (with_asks) for (const auto& a : asks_) add(a.encode());
  return out;
}
std::vector<Bytes> Pact::between(const PublicKey& other) const {
  std::vector<Bytes> out;
  if (!owner_) return out;
  const Pair pair = pair_of(*owner_, other);
  if (const auto a = agreements_.find(pair); a != agreements_.end()) out.push_back(a->second.encode());
  if (const auto e = endings_.find(pair); e != endings_.end()) out.push_back(e->second.encode());
  for (const auto& a : asks_) if (pair_of(a.asker, a.other) == pair) out.push_back(a.encode());
  return out;
}

size_t Pact::used() const {
  size_t n = 0;
  for (const auto& a : admins_) n += a.second.encode().size();
  // One that is still open gets as many votes as there are voters.
  for (const auto& c : cases_) n += c.second.proposal.encode().size() + (c.second.outcome == Verdict::counting ? c.second.proposal.voters() : c.second.votes.size()) * Vote::size;
  return n;
}

// The votes on what was decided longest ago are left out first, if they don't all fit. What was decided is always
// saved. The votes come back from the other towers and radios after a restart, to be passed on again.
bool Pact::save(Storage& s) {
  if (!changed_) return true;
  size_t left = max_saved;
  std::vector<const Case*> newest;
  for (const auto& a : admins_) left -= std::min(left, a.second.encode().size());
  for (const auto& c : cases_) { newest.push_back(&c.second); left -= std::min(left, c.second.proposal.encode().size()); }
  const auto open = [](const Case* c) { return c->outcome == Verdict::counting; };
  std::sort(newest.begin(), newest.end(), [&](const Case* a, const Case* b) { return open(a) != open(b) ? open(a) : a->proposal.at > b->proposal.at; });
  std::set<const Case*> whole;
  for (const Case* c : newest) {
    const size_t n = c->votes.size() * (Vote::size + 2);
    if (n > left) break;
    left -= n;
    whole.insert(c);
  }
  Writer w;
  w.u8(saved_version);
  w.u16(uint16_t(agreements_.size() + endings_.size() + asks_.size() + admins_.size()));
  for (const auto& e : endings_) w.blob(e.second.encode());
  for (const auto& a : agreements_) w.blob(a.second.encode());
  for (const auto& a : asks_) w.blob(a.encode());
  for (const auto& a : admins_) w.blob(a.second.encode());
  w.u16(uint16_t(cases_.size()));
  for (const auto& x : cases_) {
    const Case& c = x.second;
    w.blob(c.proposal.encode());
    w.u32(c.learned);
    w.u32(c.closed);
    w.u8(uint8_t(c.outcome));
    // An open vote is saved as far as it fits.
    const size_t n = whole.count(&c) ? c.votes.size() : open(&c) ? std::min(c.votes.size(), left / (Vote::size + 2)) : 0;
    if (!whole.count(&c)) left -= n * (Vote::size + 2);
    w.u16(uint16_t(n));
    for (size_t i = 0; i < n; i++) w.blob(c.votes[i].encode());
  }
  w.u8(uint8_t(met_.size()));
  for (const auto& m : met_) { w.arr(m.first); w.arr(m.second); }
  w.u8(uint8_t(arrived_.size()));
  for (const auto& a : arrived_) { w.arr(a.first); w.u32(a.second); }
  if (!s.put("pact", w.out)) return false;
  changed_ = false;
  return true;
}

// These were checked before they were saved.
bool Pact::load(Storage& s) {
  const auto raw = s.get("pact");
  if (!raw || raw->empty()) return true;
  Reader r(*raw);
  const uint8_t version = r.u8();
  if (version < 1 || version > saved_version) return false;
  for (int n = r.u16(); n > 0 && r.ok(); n--) {
    const Bytes b = r.blob(max_paper);
    if (b.empty()) return false;
    Reader p(b);
    const auto kind = Paper(p.u8());
    if (kind == Paper::end) {
      const auto e = ending_of(b);
      if (!e) return false;
      endings_[pair_of(e->by, e->other)] = *e;
    } else if (kind == Paper::admins || kind == Paper::admins_long) {
      const auto a = admins_of(b);
      if (!a) return false;
      admins_[a->owner] = *a;
    } else {
      const auto a = read_agreement(p, kind == Paper::join);
      if (!a) return false;
      if (a->whole) agreements_[pair_of(a->asker, a->other)] = *a; else asks_.push_back(*a);
    }
  }
  networks_ = reach(*owner_, UINT32_MAX);
  for (int n = r.u16(); n > 0 && r.ok(); n--) {
    const auto p = read_proposal(r.blob(max_paper));
    if (!p) return false;
    Case c;
    c.proposal = *p;
    c.learned = r.u32();
    c.closed = r.u32();
    c.outcome = Verdict(std::min<uint8_t>(r.u8(), 2));
    for (int v = version > 2 ? r.u16() : r.u8(); v > 0 && r.ok(); v--) {
      const Bytes b = r.blob(200);
      Reader x(b);
      Vote y;
      x.u8();
      y.by = x.arr<32>();
      y.proposal = x.arr<16>();
      y.yes = x.u8() == 1;
      y.at = x.u32();
      y.sig = x.arr<64>();
      if (!x.done()) return false;
      if (const auto home = votes_for(*p, y.by)) y.network = *home;
      y.name = name_of(b);
      c.votes.push_back(y);
    }
    cases_.emplace(p->id(), c);
  }
  for (int n = r.u8(); n > 0 && r.ok(); n--) { const auto k = r.arr<32>(); met_[k] = r.arr<16>(); }
  if (version > 1) for (int n = r.u8(); n > 0 && r.ok(); n--) { const auto k = r.arr<16>(); arrived_[k] = r.u32(); }
  work_out(0);
  return r.done();
}

// --- Making papers ---

Bytes Pact::ask(const SigningKey& owner, const std::string& name, const PublicKey& other, Time now) const {
  if (!now || name.empty() || name.size() > Agreement::max_name || other == owner.pub) return {};
  Agreement a;
  a.asker = owner.pub;
  a.other = other;
  a.at = now;
  if (const auto e = endings_.find(pair_of(owner.pub, other)); e != endings_.end()) a.at = std::max(now, e->second.at + 1);
  a.asker_name = name;
  a.first = sign(owner, ask_mark, a.ask_body());
  return a.encode();
}
Bytes Pact::accept(const SigningKey& owner, const std::string& name, const PublicKey& asker) const {
  if (name.empty() || name.size() > Agreement::max_name || networks_.size() >= max_networks) return {};
  for (Agreement a : asks_) {
    if (a.asker != asker || a.other != owner.pub) continue;
    a.other_name = name;
    a.whole = true;
    a.second = sign(owner, join_mark, a.join_body());
    return a.encode();
  }
  return {};
}
Bytes Pact::finish(const SigningKey& owner, const PublicKey& other, Time now) const {
  if (!now || other == owner.pub) return {};
  Ending e;
  e.by = owner.pub;
  e.other = other;
  e.at = now;
  // The other owner's clock may be ahead. It has to end what was signed.
  const Pair pair = pair_of(owner.pub, other);
  if (const auto a = agreements_.find(pair); a != agreements_.end()) e.at = std::max(e.at, a->second.at);
  for (const auto& a : asks_) if (pair_of(a.asker, a.other) == pair) e.at = std::max(e.at, a.at);
  e.sig = sign(owner, end_mark, e.body());
  return e.encode();
}
std::vector<Bytes> Pact::leave(const SigningKey& owner, Time now) const {
  std::vector<Bytes> out;
  for (const auto& n : networks_) if (n.second != owner.pub && agreement(n.second)) out.push_back(finish(owner, n.second, now));
  for (const auto& a : asks_) if (a.asker == owner.pub) out.push_back(finish(owner, a.other, now));
  return out;
}
Bytes Pact::list_admins(const SigningKey& owner, std::vector<Admins::Entry> all, Time now) const {
  // The oldest that ended make room. If the short form can hold all who are an admin now, it stays short.
  const auto many = [&] {
    const size_t now_one = size_t(std::count_if(all.begin(), all.end(), [](const auto& e) { return !e.until; }));
    return now_one <= Admins::short_active ? all.size() > Admins::short_entries : all.size() - now_one > Admins::former;
  };
  while (many()) {
    auto old = all.end();
    for (auto e = all.begin(); e != all.end(); ++e) if (e->until && e->since != e->until && (old == all.end() || e->until < old->until)) old = e;
    if (old == all.end()) break;
    all.erase(old);
  }
  Admins a;
  a.owner = owner.pub;
  a.at = now;
  if (const Admins* before = admins(owner.pub)) a.at = std::max(now, before->at + 1);
  for (const auto& e : all) a.at = std::max({a.at, e.since, e.until});
  a.all = all;
  if (all.size() > UINT16_MAX) return {};
  a.sig = sign(owner, a.is_long() ? admins_long_mark : admins_mark, a.body());
  const Bytes b = a.encode();
  return now && b.size() <= max_paper && admins_of(b) ? b : Bytes{};
}
Bytes Pact::vote(const SigningKey& who, const Id& proposal, bool yes, Time now) const {
  const auto c = cases_.find(proposal);
  if (c == cases_.end() || c->second.outcome != Verdict::counting || now >= c->second.proposal.ends()) return {};
  if (!votes_for(c->second.proposal, who.pub)) return {};
  for (const Vote& v : c->second.votes) if (v.by == who.pub) return {};
  Vote v;
  v.by = who.pub;
  v.proposal = proposal;
  v.yes = yes;
  v.at = std::max(now, c->second.proposal.at);
  v.sig = sign(who, vote_mark, v.body());
  return v.encode();
}
Bytes Pact::propose(const SigningKey& who, Proposal p, Time now) const {
  if (!now || !joined()) return {};
  p.by = who.pub;
  p.home = short_of(own_);
  p.at = now;
  p.rules = rules_;
  p.of_7.clear();
  p.members.clear();
  for (const auto& n : networks_) {
    Proposal::Member m;
    m.network = short_of(n.first);
    if (const Admins* list = admins(n.second)) for (const auto& e : list->all) if (!e.until) m.admins.push_back(e.seat);
    std::sort(m.admins.begin(), m.admins.end());
    m.admins.erase(std::unique(m.admins.begin(), m.admins.end()), m.admins.end());
    p.members.push_back(m);
  }
  if (p.reason.size() > Proposal::max_reason || p.name.size() > Proposal::max_name || !sensible(p) || votes_for(p, who.pub) != p.home) return {};
  if (p.matter == Matter::merge && networks_.size() + std::max<size_t>(p.a, 1) > max_networks) return {};
  if (std::any_of(p.members.begin(), p.members.end(), [](const auto& m) { return m.admins.size() > UINT16_MAX; })) return {};
  p.sig = sign(who, p.is_long() ? proposal_long_mark : proposal_mark, p.body());
  const Bytes b = p.encode();
  return b.size() <= max_paper ? b : Bytes{};
}

}  // namespace hopcell
