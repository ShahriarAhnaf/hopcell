#include "hopcell/node.h"

#include <algorithm>
#include <cctype>

namespace hopcell {

namespace canada {
static std::string plain(const std::string& s) {
  std::string out;
  for (char ch : s) {
    const auto u = static_cast<unsigned char>(ch);
    if (std::isalnum(u)) out += char(std::toupper(u));
  }
  return out;
}

bool label_matches(const CertifiedRadio& r, const std::string& typed) {
  const std::string want = plain(r.certification), got = plain(typed);
  return got == want || got == "IC" + want;
}
}  // namespace canada

std::string to_hex(const uint8_t* p, size_t n) {
  static const char digits[] = "0123456789abcdef";
  std::string s;
  for (size_t i = 0; i < n; i++) { s += digits[p[i] >> 4]; s += digits[p[i] & 15]; }
  return s;
}
std::string to_hex(const Bytes& b) { return to_hex(b.data(), b.size()); }

std::optional<Bytes> from_hex(const std::string& s) {
  auto digit = [](char c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1; };
  if (s.size() % 2) return std::nullopt;
  Bytes b;
  for (size_t i = 0; i < s.size(); i += 2) {
    const int hi = digit(s[i]), lo = digit(s[i + 1]);
    if (hi < 0 || lo < 0) return std::nullopt;
    b.push_back(uint8_t(hi * 16 + lo));
  }
  return b;
}

template <size_t N> static std::optional<Arr<N>> exactly(const std::optional<Bytes>& b) {
  if (!b || b->size() != N) return std::nullopt;
  Arr<N> a;
  std::copy(b->begin(), b->end(), a.begin());
  return a;
}
template <size_t N> static Bytes bytes_of(const Arr<N>& a) { return Bytes(a.begin(), a.end()); }

static Bytes packet(Packet type, const Bytes& body) {
  Bytes b{uint8_t(type)};
  b.insert(b.end(), body.begin(), body.end());
  return b;
}

static std::string first_word(std::string& s) {
  const size_t a = s.find_first_not_of(" \t\r\n");
  if (a == std::string::npos) { s.clear(); return {}; }
  const size_t b = s.find_first_of(" \t\r\n", a);
  std::string w = s.substr(a, b == std::string::npos ? b : b - a);
  s = b == std::string::npos ? "" : s.substr(b);
  const size_t c = s.find_first_not_of(" \t\r\n"), d = s.find_last_not_of(" \t\r\n");
  s = c == std::string::npos ? "" : s.substr(c, d - c + 1);
  return w;
}

static std::optional<uint32_t> number(const std::string& s) {
  if (s.empty() || s.size() > 10) return std::nullopt;
  uint64_t v = 0;
  for (char c : s) {
    if (c < '0' || c > '9') return std::nullopt;
    v = v * 10 + uint64_t(c - '0');
  }
  if (v > UINT32_MAX) return std::nullopt;
  return uint32_t(v);
}

// Names come from strangers. Keep them from sending control characters to a terminal.
static std::string printable(const std::string& s) {
  std::string out;
  for (char c : s) out += static_cast<unsigned char>(c) < 32 || c == 127 ? '?' : c;
  return out;
}

static bool same_name(const std::string& a, const std::string& b) {
  return a.size() == b.size() && std::equal(a.begin(), a.end(), b.begin(), [](char x, char y) {
    return std::toupper(static_cast<unsigned char>(x)) == std::toupper(static_cast<unsigned char>(y));
  });
}

// True if it is new. Remembers the last `keep`.
static bool first_time(std::deque<std::pair<Id, MessageId>>& seen, const Envelope& e, size_t keep) {
  const std::pair<Id, MessageId> key{e.from, e.id};
  if (std::find(seen.begin(), seen.end(), key) != seen.end()) return false;
  seen.push_back(key);
  if (seen.size() > keep) seen.pop_front();
  return true;
}

Bytes Link::pack(const Bytes& plain) {
  if (sent_ == UINT32_MAX) return {};
  Writer w;
  w.u8(uint8_t(Packet::data));
  w.u32(++sent_);
  w.raw(seal(session_.send, sent_, session_.context, plain));
  return w.out;
}

std::optional<Bytes> Link::unpack(const Bytes& p) {
  Reader r(p);
  if (r.u8() != uint8_t(Packet::data)) return std::nullopt;
  const uint32_t n = r.u32();
  const Bytes sealed = r.rest();
  if (!r.ok() || n <= received_) return std::nullopt;
  auto plain = open(session_.receive, n, session_.context, sealed);
  if (plain) received_ = n;
  return plain;
}

// --- Both ---

Node::Node(Storage& s, const HardwareId& hw, const canada::CertifiedRadio& r, Send send, Print print)
    : storage_(s), hardware_(hw), send_(std::move(send)), print_(std::move(print)), radio_(r) {}

bool Node::save(const char* name, const Bytes& value) {
  if (storage_.put(name, value)) return true;
  print_(std::string("NOT SAVED: ") + name + ". The memory may be full or damaged.");
  return false;
}

bool Node::start() {
  if (auto saved = storage_.get("key")) {
    auto secret = exactly<64>(saved);
    if (!secret) { print_("The saved key is damaged. The radio stays off."); return false; }
    key_.secret = *secret;
    std::copy(secret->begin() + 32, secret->end(), key_.pub.begin());
    wipe(saved->data(), saved->size());
  } else {
    key_ = SigningKey::generate();
    if (!save("key", bytes_of(key_.secret))) return false;
  }
  if (auto o = storage_.get("owner")) {
    owner_ = exactly<32>(o);
    if (!owner_) { print_("The saved owner key is damaged. The radio stays off."); return false; }
  }
  if (auto l = storage_.get("label")) label_ok_ = canada::label_matches(radio_, std::string(l->begin(), l->end()));
  started_ = true;
  return true;
}

void Node::command(const std::string& line) {
  std::string rest = line;
  const std::string word = first_word(rest);
  if (word.empty()) return;
  if (!started_) { print_("Not running: the saved data could not be read."); return; }
  if (word == "label") {
    if (!canada::label_matches(radio_, rest)) {
      print_(std::string("That is not the certified radio. This firmware is only for ") + radio_.model + ", IC: " +
             radio_.certification + ". The radio stays off.");
      return;
    }
    if (!save("label", Bytes(rest.begin(), rest.end()))) return;
    label_ok_ = true;
    print_("Label confirmed. Restart to turn the radio on.");
  } else if (word == "time") {
    const auto t = number(rest);
    // 2026-01-01. An earlier date is a mistake, and going back in time could bring back old keys.
    if (!t || *t < 1767225600) { print_("Give the time as seconds since 1970."); return; }
    if (uint64_t(*t) + 600 < earliest_time()) { print_("That is earlier than a notice already saved. Check the date."); return; }
    clock_ = *t;
    clock_at_ = seconds_;
    print_("Time set.");
  } else if (word == "id") {
    print_("signing key  " + to_hex(key_.pub.data(), key_.pub.size()));
    print_("hardware ID  " + to_hex(hardware_.data(), hardware_.size()));
    print_("request code " + request_code(key_.pub));
  } else if (word == "status") {
    print_(std::string("radio        ") + radio_.model + ", IC: " + radio_.certification + (label_ok_ ? "" : " (label not confirmed, radio off)"));
    print_(std::string("time         ") + (now() ? std::to_string(now()) : "not set"));
    status();
  } else if (!run(word, rest)) {
    print_("Unknown command: " + printable(word) + ". Try: id, status, time, label");
  }
}

// --- Tower ---

bool TowerNode::load_network() {
  const auto secret = exactly<32>(storage_.get("hwsecret"));
  const auto raw = storage_.get("pass");
  if (!owner_ || !secret || !raw) return false;
  const auto c = Credential::decode(*raw);
  if (!c) return false;
  tower_.reset(new Tower{key_, *c, *secret, NoticeStore(*owner_, max_notices), {}});
  return true;
}

bool TowerNode::load_notices() {
  const auto raw = storage_.get("notices");
  if (!raw) return true;
  Reader r(*raw);
  while (r.ok() && !r.done()) {
    const auto n = Notice::decode(r.blob(Notice::max_size));
    // Each was checked against the clock before it was saved, so check it as of its own date.
    if (!n || tower_->notices.apply(*n, n->issued) != Result::ok) return false;
    newest_notice_ = std::max(newest_notice_, n->issued);
  }
  return r.ok();
}

bool TowerNode::save_notices() {
  Writer w;
  for (const Bytes& n : tower_->notices.current()) w.blob(n);
  return save("notices", w.out);
}

bool TowerNode::start() {
  if (!Node::start()) return false;
  if (!load_network()) {
    if (storage_.get("pass")) { print_("The saved network is damaged. The radio stays off."); return started_ = false; }
    print_("No network yet. Use: setup <owner key> <hardware secret> <tower key>");
    return true;
  }
  // Losing a ban must never go unnoticed.
  if (!load_notices()) {
    tower_.reset();
    print_("The saved bans are damaged. The radio stays off.");
    return started_ = false;
  }
  return true;
}

void TowerNode::receive(const Peer& from, const Bytes& p) {
  if (!started_ || !may_transmit() || !tower_ || now() == 0 || p.empty()) return;
  const Bytes body(p.begin() + 1, p.end());
  switch (Packet(p[0])) {
    case Packet::hello: {
      // The tower's own key is checked too, so a removed or expired tower goes quiet.
      if (tower_->notices.check(tower_->credential, now()) != Result::ok) return;
      auto j = std::make_unique<TowerJoin>(*tower_);
      const auto reply = j->on_hello(body);
      if (!reply) return;
      joining_.erase(from);
      if (joining_.size() >= max_joining) {
        auto oldest = std::min_element(joining_.begin(), joining_.end(), [](const auto& a, const auto& b) { return a.second.since < b.second.since; });
        joining_.erase(oldest);
      }
      joining_.emplace(from, Joining{std::move(j), seconds_});
      send_(from, packet(Packet::reply, *reply));
      return;
    }
    case Packet::proof: {
      const auto it = joining_.find(from);
      if (it == joining_.end()) return;
      const auto j = std::move(it->second.join);
      joining_.erase(it);
      Bytes answer;
      const Result r = j->on_proof(body, now(), answer);
      if (answer.empty()) return;
      if (j->session()) {
        const Pass& who = j->session()->peer.pass;
        // One place per radio: a new join replaces its old one.
        for (auto l = links_.begin(); l != links_.end();)
          l = l->first == from || l->second.link.session().peer.pass.key == who.key ? links_.erase(l) : std::next(l);
        if (links_.size() >= max_connected) { print_("Tower is full."); return; }
        links_.emplace(from, Connected{Link(*j->session()), seconds_});
        remember(j->session()->peer);
        print_("joined: " + printable(who.name));
      } else if (r == Result::request_pending) {
        print_("A radio is asking for access. Type: requests");
      }
      send_(from, packet(Packet::answer, answer));
      return;
    }
    case Packet::data: {
      const auto it = links_.find(from);
      if (it == links_.end()) return;
      const auto plain = it->second.link.unpack(p);
      if (!plain) return;
      it->second.heard = seconds_;
      if (plain->empty()) send_inside(it, {});
      else on_inside(it, *plain);
      return;
    }
    default: return;
  }
}

void TowerNode::tick(uint32_t seconds) {
  seconds_ = seconds;
  for (auto i = joining_.begin(); i != joining_.end();) i = seconds - i->second.since > join_timeout ? joining_.erase(i) : std::next(i);
  for (auto i = links_.begin(); i != links_.end();) i = seconds - i->second.heard > silent_timeout ? links_.erase(i) : std::next(i);
  if (tower_ && !people_.empty() && own_key_works()) {
    auto next = people_.upper_bound(checked_);
    if (next == people_.end()) next = people_.begin();
    checked_ = next->first;
    if (!still_allowed(checked_)) forget(checked_);
  }
  deliver();
}

// Checking a key means checking signatures, which is slow on a small chip. So everyone is checked
// when a notice arrives, and otherwise one person a second, in turn, to catch keys that expire.
void TowerNode::drop_disallowed() {
  if (!own_key_works()) return;
  std::vector<Id> all;
  for (const auto& p : people_) all.push_back(p.first);
  for (const Id& p : all)
    if (!still_allowed(p)) forget(p);
}

// A tower whose own key was removed or has expired serves nobody.
bool TowerNode::own_key_works() {
  if (tower_->notices.check(tower_->credential, now()) == Result::ok) return true;
  if (!links_.empty()) print_("This tower's own key no longer works. Disconnected everyone.");
  links_.clear();
  waiting_.clear();
  people_.clear();
  return false;
}

bool TowerNode::still_allowed(const Id& person) {
  return tower_->notices.check(people_.at(person).credential, now()) == Result::ok;
}

void TowerNode::forget(const Id& gone) {
  for (auto i = links_.begin(); i != links_.end();) {
    const Pass& p = i->second.link.session().peer.pass;
    if (p.id() != gone) { ++i; continue; }
    print_("Disconnected " + printable(p.name) + ". Their key no longer works.");
    i = links_.erase(i);
  }
  waiting_.erase(std::remove_if(waiting_.begin(), waiting_.end(), [&](const Waiting& w) { return w.from == gone || w.to == gone; }), waiting_.end());
  people_.erase(gone);
}

// --- Tower: texts ---

TowerNode::Links::iterator TowerNode::link_of(const Id& person) {
  return std::find_if(links_.begin(), links_.end(), [&](const auto& l) { return l.second.link.session().peer.pass.id() == person; });
}

void TowerNode::send_inside(Links::iterator to, const Bytes& plain) {
  const Bytes p = to->second.link.pack(plain);
  if (!p.empty()) send_(to->first, p);
}

void TowerNode::remember(const Credential& c) {
  const Id id = c.pass.id();
  auto i = people_.find(id);
  if (i == people_.end()) {
    if (people_.size() >= max_people) {
      // Forget whoever has been gone the longest. Fewer can be connected than remembered.
      auto oldest = people_.end();
      for (auto p = people_.begin(); p != people_.end(); ++p)
        if (link_of(p->first) == links_.end() && (oldest == people_.end() || p->second.seen < oldest->second.seen)) oldest = p;
      const Id gone = oldest->first;
      waiting_.erase(std::remove_if(waiting_.begin(), waiting_.end(), [&](const Waiting& w) { return w.to == gone; }), waiting_.end());
      people_.erase(oldest);
    }
    i = people_.emplace(id, Person{}).first;
  }
  const bool news = i->second.credential.pass.key != c.pass.key;
  i->second.credential = c;
  i->second.seen = seconds_;
  // Tell everyone who is here. A radio that has just joined asks for the whole list itself.
  if (news)
    for (auto l = links_.begin(); l != links_.end(); ++l)
      if (l->second.link.session().peer.pass.key != c.pass.key) send_person(l, id);
}

void TowerNode::send_person(Links::iterator to, const Id& person) {
  Writer w;
  w.u8(uint8_t(Inside::person));
  w.u8(link_of(person) != links_.end());
  w.blob(people_.at(person).credential.encode());
  send_inside(to, w.out);
}

std::optional<TextAnswer> TowerNode::take_text(const Credential& from, const Bytes& raw, MessageId& id) {
  auto e = Envelope::decode(raw);
  if (!e) return std::nullopt;
  id = e->id;
  if (e->from != from.pass.id() || e->to == e->from) return TextAnswer::refused;
  const Time left = e->time_left(now());
  if (!left || !e->relays_left) return TextAnswer::refused;
  const auto to = people_.find(e->to);
  if (!e->is_public() && to == people_.end()) return TextAnswer::refused;
  const TextAnswer good = e->is_public() || link_of(e->to) != links_.end() ? TextAnswer::sent : TextAnswer::holding;
  // The answer may have been lost, so the same message can come again.
  if (std::find(recent_.begin(), recent_.end(), std::make_pair(e->from, e->id)) != recent_.end()) return good;

  Person& who = people_.at(e->from);
  who.seen = seconds_;
  if (seconds_ - who.minute >= 60) { who.minute = seconds_; who.texts = who.receipts = 0; }
  int& used = e->kind == Kind::receipt ? who.receipts : who.texts;
  if (used >= (e->kind == Kind::receipt ? receipts_per_minute : texts_per_minute)) return TextAnswer::slow_down;

  std::vector<Id> receivers;
  if (e->is_public()) {
    std::vector<const Bytes*> live;
    for (const auto& w : waiting_)
      if (w.is_public && std::find(live.begin(), live.end(), w.packet.get()) == live.end()) live.push_back(w.packet.get());
    if (live.size() >= max_public) return TextAnswer::slow_down;
    for (const auto& l : links_) {
      const Id person = l.second.link.session().peer.pass.id();
      if (person != e->from) receivers.push_back(person);
    }
  } else {
    size_t all = 0, mine = 0;
    for (const auto& w : waiting_)
      if (!w.is_public) { all++; mine += w.from == e->from; }
    if (mine >= max_waiting_each) return TextAnswer::slow_down;
    if (all >= max_waiting)
      waiting_.erase(std::find_if(waiting_.begin(), waiting_.end(), [](const Waiting& w) { return !w.is_public; }));
    receivers.push_back(e->to);
  }
  used++;
  first_time(recent_, *e, 512);
  e->relays_left--;
  Writer w;
  w.u8(uint8_t(Inside::deliver));
  w.blob(from.encode());
  w.raw(e->encode());
  const auto shared = std::make_shared<const Bytes>(std::move(w.out));
  const uint32_t until = seconds_ + (e->is_public() ? std::min<uint32_t>(left, public_for) : left);
  for (const Id& r : receivers) waiting_.push_back({e->id, e->from, r, shared, e->is_public(), until, seconds_});
  return good;
}

void TowerNode::on_inside(Links::iterator from, const Bytes& plain) {
  const Credential peer = from->second.link.session().peer;
  const Id me = peer.pass.id();
  Reader r(plain);
  switch (Inside(r.u8())) {
    case Inside::text: {
      MessageId id{};
      const auto answer = take_text(peer, r.rest(), id);
      if (!answer) return;
      Writer w;
      w.u8(uint8_t(Inside::answer));
      w.arr(id);
      w.u8(uint8_t(*answer));
      send_inside(from, w.out);
      deliver();
      return;
    }
    case Inside::received: {
      const Id sender = r.arr<16>();
      const MessageId id = r.arr<8>();
      if (!r.done()) return;
      waiting_.erase(std::remove_if(waiting_.begin(), waiting_.end(), [&](const Waiting& w) { return w.to == me && w.from == sender && w.id == id; }), waiting_.end());
      deliver();
      return;
    }
    case Inside::people:
      if (!r.done()) return;
      for (const auto& p : people_)
        if (p.first != me) send_person(from, p.first);
      return;
    default: return;
  }
}

void TowerNode::deliver() {
  waiting_.erase(std::remove_if(waiting_.begin(), waiting_.end(), [&](const Waiting& w) { return seconds_ >= w.until; }), waiting_.end());
  // A few at a time for each person, oldest first. Repeated until their radio says it has them.
  std::map<Id, int> sent;
  for (auto& w : waiting_) {
    if (sent[w.to] >= 4) continue;
    const auto l = link_of(w.to);
    if (l == links_.end()) continue;
    sent[w.to]++;
    if (seconds_ < w.next) continue;
    w.next = seconds_ + 3;
    send_inside(l, *w.packet);
  }
}

bool TowerNode::run(const std::string& word, const std::string& given) {
  std::string rest = given;
  if (word == "setup") {
    if (tower_) { print_("This tower already has a network. Erase it first."); return true; }
    if (!now()) { print_("Set the time first."); return true; }
    const auto owner = exactly<32>(from_hex(first_word(rest)));
    const auto secret = exactly<32>(from_hex(first_word(rest)));
    const auto raw = from_hex(first_word(rest));
    const auto c = raw ? Credential::decode(*raw) : std::nullopt;
    if (!owner || !secret || !c) { print_("Use: setup <owner key> <hardware secret> <tower key>"); return true; }
    const Result r = check_credential(*owner, *c, now());
    if (r != Result::ok || c->pass.role != Role::tower || c->pass.key != key_.pub || c->pass.hardware != hardware_tag(*secret, hardware_)) {
      print_("That key is not for this tower.");
      return true;
    }
    // "pass" goes last: without it, the tower counts as not set up.
    if (!save("owner", bytes_of(*owner)) || !save("hwsecret", bytes_of(*secret)) || !save("pass", *raw)) return true;
    owner_ = owner;
    print_(load_network() ? "Tower is ready." : "Setup failed.");
  } else if (!tower_) {
    print_("Set up the network first.");
    return word == "requests" || word == "approve" || word == "notice" || word == "decline";
  } else if (word == "requests") {
    const auto open = tower_->requests.open(now());
    for (const auto& q : open)
      print_(request_code(q.key) + "  key " + to_hex(q.key.data(), q.key.size()) + "  tag " + to_hex(q.hardware.data(), q.hardware.size()) +
             "  \"" + printable(q.name) + "\"  \"" + printable(q.note) + "\"");
    print_(std::to_string(open.size()) + " waiting");
  } else if (word == "approve") {
    const auto raw = from_hex(rest);
    const auto c = raw ? Credential::decode(*raw) : std::nullopt;
    print_(c ? name_of(tower_->requests.approve(*c, tower_->notices, now())) : "Use: approve <key>");
  } else if (word == "decline") {
    bool done = false;
    for (const auto& q : tower_->requests.open(now()))
      if (request_code(q.key) == rest) done = tower_->requests.decline(q.key);
    print_(done ? "declined" : "No request with that code.");
  } else if (word == "notice") {
    const auto raw = from_hex(rest);
    const auto n = raw ? Notice::decode(*raw) : std::nullopt;
    if (!n) { print_("Use: notice <signed notice>"); return true; }
    const Result r = tower_->notices.apply(*n, now());
    // A full store may still have taken half of a ban, so save and act on it either way.
    if (r == Result::ok || r == Result::store_full) {
      newest_notice_ = std::max(newest_notice_, n->issued);
      drop_disallowed();
      if (!save_notices()) return true;
    }
    print_(name_of(r));
  } else {
    return false;
  }
  return true;
}

void TowerNode::status() {
  print_(std::string("network      ") + (tower_ ? to_hex(network_id(*owner_).data(), 16) : "not set up"));
  if (!tower_) return;
  print_("tower        " + printable(tower_->credential.pass.name) + ", " + name_of(tower_->notices.check(tower_->credential, now())));
  print_("connected    " + std::to_string(links_.size()));
  print_("waiting      " + std::to_string(waiting_.size()) + " messages");
}

// --- Radio ---

RadioNode::RadioNode(Storage& s, const HardwareId& hw, const canada::CertifiedRadio& r, Peer everyone, Send send, Print print)
    : Node(s, hw, r, std::move(send), std::move(print)), everyone_(std::move(everyone)) {}

bool RadioNode::start() {
  if (!Node::start()) return false;
  radio_.key = key_;
  radio_.hardware = hardware_;
  if (owner_) radio_.owner = *owner_;
  if (auto n = storage_.get("name")) radio_.name.assign(n->begin(), n->end());
  // A damaged network key isn't dangerous: the radio just asks again.
  if (auto c = storage_.get("pass")) radio_.credential = Credential::decode(*c);
  return true;
}

void RadioNode::stop(uint32_t wait) {
  join_.reset();
  link_.reset();
  next_ = seconds_ + wait;
}

void RadioNode::begin() {
  join_ = std::make_unique<RadioJoin>(radio_);
  tower_.clear();
  next_ = seconds_ + retry_every;
  send_(everyone_, packet(Packet::hello, join_->hello()));
}

void RadioNode::tick(uint32_t seconds) {
  seconds_ = seconds;
  if (!started_ || !may_transmit() || !owner_ || radio_.name.empty() || now() == 0) return;
  if (link_) {
    if (seconds_ - heard_ > silent_timeout) { print_("Tower lost. NO TOWER."); stop(0); }
    else if (seconds_ - last_check_ >= check_every) {
      last_check_ = seconds_;
      send_inside({});
    }
  }
  if (link_) ask_people();
  if (link_) send_waiting();
  unconfirmed_.erase(std::remove_if(unconfirmed_.begin(), unconfirmed_.end(), [&](const Unconfirmed& u) {
    if (now() < u.until) return false;
    print_("Not confirmed: your message to " + printable(u.name) + ".");
    return true;
  }), unconfirmed_.end());
  if (!link_ && seconds_ >= next_) begin();
}

void RadioNode::receive(const Peer& from, const Bytes& p) {
  if (!started_ || p.empty()) return;
  const Bytes body(p.begin() + 1, p.end());
  switch (Packet(p[0])) {
    case Packet::reply: {
      if (!join_ || !tower_.empty()) return;
      // Someone else could answer first with rubbish. Keep the attempt alive for the real tower by
      // starting a fresh one straight away instead of waiting.
      Bytes proof;
      const Result r = join_->on_reply(body, now(), proof);
      if (r != Result::ok) { join_.reset(); next_ = seconds_ + 1; return; }
      tower_ = from;
      send_(tower_, packet(Packet::proof, proof));
      return;
    }
    case Packet::answer: {
      if (!join_ || from != tower_) return;
      const Result r = join_->on_answer(body, now());
      if (r == Result::approved && join_->new_key()) {
        radio_.credential = join_->new_key();
        save("pass", radio_.credential->encode());
        print_("Approved. Connecting.");
        stop(0);
      } else if (r == Result::ok && join_->session()) {
        link_ = std::make_unique<Link>(*join_->session());
        join_.reset();
        heard_ = last_check_ = seconds_;
        print_("Connected to " + printable(link_->session().peer.pass.name) + ".");
        next_people_ = seconds_;
        ask_people();
        if (link_) send_waiting();
      } else {
        if (r == Result::request_pending) print_("Waiting for an admin. Your code is " + request_code(key_.pub));
        else print_(std::string("Not connected: ") + name_of(r));
        // These can only be fixed with a new network key, so ask for one next time.
        if (r == Result::expired || r == Result::removed || r == Result::issuer_removed || r == Result::wrong_hardware) radio_.credential.reset();
        stop(r == Result::malformed ? retry_every : ask_again_every);
      }
      return;
    }
    case Packet::data: {
      if (!link_ || from != tower_) return;
      const auto plain = link_->unpack(p);
      if (!plain) return;
      heard_ = seconds_;
      if (!plain->empty()) on_inside(*plain);
      return;
    }
    default: return;
  }
}

// --- Radio: texts ---

// Now and then, in case an announcement was lost.
void RadioNode::ask_people() {
  if (seconds_ < next_people_) return;
  next_people_ = seconds_ + people_every;
  send_inside({uint8_t(Inside::people)});
}

void RadioNode::send_inside(const Bytes& plain) {
  const Bytes p = link_->pack(plain);
  if (p.empty()) stop(0);
  else send_(tower_, p);
}

bool RadioNode::queue(const Envelope& e) {
  if (e.content.empty() || outgoing_.size() >= max_outgoing) return false;
  outgoing_.push_back({e, seconds_});
  if (link_) send_waiting();
  return true;
}

void RadioNode::send_waiting() {
  outgoing_.erase(std::remove_if(outgoing_.begin(), outgoing_.end(), [&](const Outgoing& o) { return o.message.time_left(now()) == 0; }), outgoing_.end());
  int sent = 0;
  for (auto& o : outgoing_) {
    if (++sent > 4 || !link_) return;
    if (seconds_ < o.next) continue;
    o.next = seconds_ + 3;
    Writer w;
    w.u8(uint8_t(Inside::text));
    w.raw(o.message.encode());
    send_inside(w.out);
  }
}

void RadioNode::on_inside(const Bytes& plain) {
  Reader r(plain);
  switch (Inside(r.u8())) {
    case Inside::answer: {
      const MessageId id = r.arr<8>();
      const uint8_t answer = r.u8();
      if (!r.done()) return;
      const auto o = std::find_if(outgoing_.begin(), outgoing_.end(), [&](const Outgoing& x) { return x.message.id == id; });
      if (o == outgoing_.end()) return;
      const bool mine = o->message.kind == Kind::text, everyone_gets_it = o->message.is_public();
      if (answer == uint8_t(TextAnswer::slow_down)) {
        if (mine) print_("The tower is busy. Trying again in 15 seconds.");
        o->next = seconds_ + 15;
        return;
      }
      outgoing_.erase(o);
      const auto u = std::find_if(unconfirmed_.begin(), unconfirmed_.end(), [&](const Unconfirmed& x) { return x.id == id; });
      if (answer == uint8_t(TextAnswer::refused)) {
        if (u != unconfirmed_.end()) unconfirmed_.erase(u);
        if (mine) print_("Not sent. The tower doesn't know that person, or the message is too old.");
      } else if (mine && everyone_gets_it) {
        print_("Sent to everyone on this tower.");
      } else if (u != unconfirmed_.end()) {
        print_(answer == uint8_t(TextAnswer::holding) ? printable(u->name) + " is away. The tower will hold it for up to 24 hours." : "Sent to " + printable(u->name) + ".");
      }
      return;
    }
    case Inside::deliver: {
      const auto c = Credential::decode(r.blob(Credential::max_size));
      const auto e = Envelope::decode(r.rest());
      if (!c || !e) return;
      Writer w;
      w.u8(uint8_t(Inside::received));
      w.arr(e->from);
      w.arr(e->id);
      // Confirm it even if it turns out to be no good. Otherwise it would keep coming.
      send_inside(w.out);
      if (link_) on_message(*c, *e);
      return;
    }
    case Inside::person: {
      const bool online = r.u8() == 1;
      const auto c = Credential::decode(r.blob(Credential::max_size));
      // The tower can't invent people: each key is signed by the owner or an admin.
      if (!r.done() || !c || c->pass.role != Role::client || c->pass.key == key_.pub || check_credential(*owner_, *c, now()) != Result::ok) return;
      const Id id = c->pass.id();
      const bool known = people_.count(id);
      if (people_.size() >= max_people && !known) return;
      people_[id] = *c;
      if (!known || seconds_ < show_people_until_) print_("  " + printable(c->pass.name) + "  " + request_code(c->pass.key) + (online ? "  here" : "  away"));
      return;
    }
    default: return;
  }
}

void RadioNode::on_message(const Credential& from, const Envelope& e) {
  if (from.pass.role != Role::client || check_credential(*owner_, from, now()) != Result::ok) return;
  Opened m;
  if (open_message(e, key_, from.pass, now(), m) != Read::ok) return;
  if (!first_time(recent_, e, 256)) return;
  if (e.kind == Kind::receipt) {
    const auto u = std::find_if(unconfirmed_.begin(), unconfirmed_.end(), [&](const Unconfirmed& x) { return x.id == m.receipt_for && x.to == e.from; });
    if (u == unconfirmed_.end()) return;
    print_("Delivered to " + printable(u->name) + ".");
    unconfirmed_.erase(u);
    return;
  }
  if (people_.size() < max_people || people_.count(e.from)) people_[e.from] = from;
  const Time age = now() > e.created ? (now() - e.created) / 60 : 0;
  print_((e.is_public() ? "[Public - not private] " : "[Private] ") + printable(from.pass.name) + ": " + printable(m.text) +
         (age >= 5 ? "  (sent " + std::to_string(age) + " minutes ago)" : ""));
  if (!e.is_public()) queue(receipt_for(e, key_, from.pass.key, now()));
}

void RadioNode::write_to(const std::string& who, const std::string& text) {
  const Credential* to = nullptr;
  for (const auto& p : people_) {
    if (request_code(p.second.pass.key) == who) { to = &p.second; break; }
    if (!same_name(p.second.pass.name, who)) continue;
    if (to) { print_("More than one person has that name. Use the code instead. Type: people"); return; }
    to = &p.second;
  }
  if (!to) { print_("Nobody by that name. Type: people"); return; }
  const auto e = private_text(key_, to->pass.key, text, now());
  if (!e) { print_("A message is 1 to 133 characters. Accents and emoji count as more than one."); return; }
  if (unconfirmed_.size() >= 64) {
    print_("Not confirmed: your message to " + printable(unconfirmed_.front().name) + ".");
    unconfirmed_.pop_front();
  }
  unconfirmed_.push_back({e->id, e->to, to->pass.name, now() + 24 * 3600});
  if (!queue(*e)) {
    unconfirmed_.pop_back();
    print_("Not sent. Too many messages are waiting.");
  } else if (!link_) {
    print_("NO TOWER. It will be sent when one is in range.");
  }
}

bool RadioNode::run(const std::string& word, const std::string& rest) {
  if (word == "owner") {
    const auto o = exactly<32>(from_hex(rest));
    if (!o) { print_("Use: owner <the network owner's public key>"); return true; }
    if (!save("owner", bytes_of(*o))) return true;
    if (owner_ != o) radio_.credential.reset();
    owner_ = o;
    radio_.owner = *o;
    stop(0);
    print_("Network set.");
  } else if (word == "name") {
    if (rest.empty() || rest.size() > Pass::max_name) { print_("A name is 1 to 24 characters."); return true; }
    if (!save("name", Bytes(rest.begin(), rest.end()))) return true;
    radio_.name = rest;
    print_("Name saved.");
  } else if (word == "people") {
    if (!link_) { print_("NO TOWER"); return true; }
    print_("People on this tower:");
    show_people_until_ = seconds_ + 10;
    next_people_ = seconds_;
    ask_people();
  } else if (word == "text" || word == "public") {
    if (!now()) { print_("Set the time first."); return true; }
    if (!radio_.credential) { print_("You need a network key first."); return true; }
    if (word == "text") {
      const size_t colon = rest.find(':');
      const size_t start = colon == std::string::npos ? colon : rest.find_first_not_of(' ', colon + 1);
      if (start == std::string::npos) { print_("Use: text <name>: <message>"); return true; }
      write_to(rest.substr(0, colon), rest.substr(start));
      return true;
    }
    const auto e = public_text(key_, rest, now());
    if (!e) print_("A message is 1 to 133 characters. Accents and emoji count as more than one.");
    else if (!link_) print_("NO TOWER. Public messages are not kept, so it was not sent.");
    else if (!queue(*e)) print_("Not sent. Too many messages are waiting.");
  } else {
    return false;
  }
  return true;
}

void RadioNode::status() {
  print_("name         " + (radio_.name.empty() ? "not set" : printable(radio_.name)));
  print_(std::string("network      ") + (owner_ ? to_hex(network_id(*owner_).data(), 16) : "not set"));
  print_(std::string("network key  ") + (radio_.credential ? "saved" : "none yet"));
  print_("unconfirmed  " + std::to_string(unconfirmed_.size()) + " messages");
  print_(link_ ? "tower        " + printable(link_->session().peer.pass.name) : std::string("tower        NO TOWER"));
}

}  // namespace hopcell
