// A new version goes: greet, offer, ask and data for each piece, then install or, on a tower that belongs
// to someone, held until its owner approves. held_ is saved, so it waits through a restart.
#include "hopcell/update.h"

#include <algorithm>
#include <cstdio>

#include "node_util.h"

namespace hopcell {

constexpr uint32_t first_date = 1000000000;  // below this it is a plain number, as the first releases had

std::string version_name(uint32_t n) {
  if (n < first_date) return std::to_string(n);
  char s[48];
  std::snprintf(s, sizeof(s), "%04u.%02u.%02u-%u", unsigned(n / 1000000), unsigned(n / 10000 % 100), unsigned(n / 100 % 100), unsigned(n % 100));
  return s;
}
uint32_t version_number(const std::string& s) {
  const auto digits = [&](size_t at, size_t n) {
    uint32_t v = 0;
    for (size_t i = at; i < at + n; i++) {
      if (i >= s.size() || s[i] < '0' || s[i] > '9') return uint32_t(0);
      v = v * 10 + uint32_t(s[i] - '0');
    }
    return v;
  };
  if (s.empty()) return 0;
  if (s.find('.') == std::string::npos) return s.size() < 10 ? digits(0, s.size()) : 0;
  if (s.size() < 12 || s.size() > 13 || s[4] != '.' || s[7] != '.' || s[10] != '-') return 0;
  const uint32_t year = digits(0, 4), month = digits(5, 2), day = digits(8, 2), release = digits(11, s.size() - 11);
  if (year < 2026 || year > 4000 || month < 1 || month > 12 || day < 1 || day > 31 || release < 1) return 0;
  return ((year * 100 + month) * 100 + day) * 100 + release;
}

// Where the version that waits for its owner is saved. Not "held": a tower keeps its messages there, and in
// firmware 8 the two wrote over each other. Every name in the flash is shared by the whole program.
static constexpr const char* held_name = "newprogram";

static Bytes signed_part(const Release& r) {
  Writer w;
  w.u8(1);  // format
  w.u8(r.board);
  w.u32(r.version);
  w.u32(r.size);
  w.arr(r.hash);
  return w.out;
}
Bytes Release::encode() const {
  Bytes b = signed_part(*this);
  b.insert(b.end(), signature.begin(), signature.end());
  return b;
}
std::optional<Release> Release::decode(const Bytes& b) {
  Reader r(b);
  Release x;
  if (r.u8() != 1) return std::nullopt;
  x.board = r.u8();
  x.version = r.u32();
  x.size = r.u32();
  x.hash = r.arr<32>();
  x.signature = r.arr<64>();
  if (!r.done() || x.size == 0) return std::nullopt;
  return x;
}
bool Release::signed_by(const PublicKey& owner) const { return verify(owner, "winternet-update-1", signed_part(*this), signature); }
Release Release::make(const SigningKey& owner, uint32_t version, const Bytes& program) {
  Release r;
  r.version = version;
  r.size = uint32_t(program.size());
  r.hash = sha256(program);
  r.signature = sign(owner, "winternet-update-1", signed_part(r));
  return r;
}

void Updater::start(Storage& storage, Programs& programs, uint32_t version, SendTo send, std::function<void(const std::string&)> print) {
  storage_ = &storage;
  programs_ = &programs;
  version_ = version;
  send_ = std::move(send);
  print_ = std::move(print);
  if (const auto a = storage.get("autoupdate"); a && !a->empty()) { automatic_ = (*a)[0] != 0; chosen_ = true; }
  if (const auto saved = storage.get("update")) {
    const auto r = Release::decode(*saved);
    if (r && r->version == version) mine_ = r;  // checked when it arrived
  }
  if (const auto saved = storage.get(held_name)) {
    const auto r = Release::decode(*saved);
    if (r && (r->version > version || r->unsigned_copy()) && programs.hash_written(r->size) == r->hash) held_ = r;
  }
}

void Updater::greet(const Peer& p) {
  if (std::find(met_.begin(), met_.end(), p) == met_.end()) {
    if (met_.size() >= 64) met_.erase(met_.begin());
    met_.push_back(p);
  }
  offer_to(p);
}

void Updater::offer_to(const Peer& p) {
  if (!programs_) return;
  if (held_ && !held_->unsigned_copy()) send_(p, Step::offer, held_->encode());
  else if (mine_) send_(p, Step::offer, mine_->encode());
}

void Updater::take_offer(const PublicKey& owner, const Peer& from, const Bytes& body) {
  const auto r = Release::decode(body);
  if (!r || r->board != Release::this_board) return;
  if (from == "app" && r->unsigned_copy()) {
    // Anybody can connect a phone to a tower. Theirs doesn't take the place of a signed one.
    if (owned && owned() && (ready_ || (held_ && !held_->unsigned_copy()))) return;
    ready_ = false;
    bad_until_ = 0;
    coming_.reset();
    fetch(*r, from);
    return;
  }
  if (r->version < version_ || !r->signed_by(owner)) return;
  if (r->version == version_) {
    // The same program, put on by USB. With the owner's signature it can be passed on.
    if (!mine_ && programs_->hash_running(r->size) == r->hash) {
      mine_ = r;
      storage_->put("update", r->encode());
    }
    return;
  }
  if (held_ && !held_->unsigned_copy() && held_->version >= r->version) return;
  // One that the person sends with the app is one they want.
  const bool wanted = automatic_ || (asks_owner && asks_owner()) || from == "app" || (coming_ && coming_->version == r->version);
  if (!wanted) {
    if (waiting_ && waiting_->version > r->version) return;
    if (!waiting_ || waiting_->version < r->version) print_("Update " + version_name(r->version) + " is available. Type: update");
    waiting_ = r;
    waiting_from_ = from;
    return;
  }
  fetch(*r, from);
}

void Updater::set_automatic(bool a) {
  automatic_ = a;
  chosen_ = true;
  storage_->put("autoupdate", {uint8_t(a)});
  if (a && held_ && !held_->unsigned_copy()) approve("");
  else if (a) accept();
}

bool Updater::accept() {
  if (!waiting_) return false;
  const Release r = *waiting_;
  waiting_.reset();
  fetch(r, waiting_from_);
  return true;
}

void Updater::fetch(const Release& r, const Peer& from) {
  if (ready_ || seconds_ < bad_until_) return;
  if (coming_ && coming_->version > r.version) return;
  if (coming_ && coming_->version == r.version && coming_->hash == r.hash) {
    if (from == source_ || seconds_ - heard_ < quiet) return;
    source_ = from;  // carry on where the other one stopped
  } else {
    if (!programs_->begin(r.size)) { print_("An update is too big for this board."); bad_until_ = seconds_ + 3600; return; }
    if (held_) { held_.reset(); storage_->put(held_name, {}); }  // its place is needed
    coming_ = r;
    source_ = from;
    got_ = 0;
    print_("Getting update " + version_name(r.version) + ".");
  }
  heard_ = seconds_;
  ask();
}

void Updater::ask() {
  if (!coming_ || paused_) return;
  asked_ = seconds_;
  Writer w;
  w.u32(coming_->version);
  w.u32(got_);
  w.u16(uint16_t(piece_));
  send_(source_, Step::ask, w.out);
}

void Updater::receive(const PublicKey& owner, const Peer& from, Step step, const Bytes& body) {
  if (!programs_) return;
  if (step == Step::offer) { take_offer(owner, from, body); return; }
  Reader r(body);
  const uint32_t version = r.u32(), at = r.u32();
  if (step == Step::ask) {
    const size_t want = std::min<size_t>(r.u16(), piece);
    const bool newer = held_ && !held_->unsigned_copy() && version == held_->version;
    const auto& from_here = newer ? held_ : mine_;
    if (!r.done() || paused_ || !from_here || version != from_here->version || at >= from_here->size) return;
    served_.erase(std::remove_if(served_.begin(), served_.end(), [&](const auto& s) { return seconds_ - s.second > 5; }), served_.end());
    const auto s = std::find_if(served_.begin(), served_.end(), [&](const auto& x) { return x.first == from; });
    if (s != served_.end()) s->second = seconds_;
    else if (served_.size() < max_served) served_.push_back({from, seconds_});
    else return;  // it will ask again
    Writer w;
    w.u32(version);
    w.u32(at);
    const size_t n = std::min<size_t>(want, from_here->size - at);
    w.raw(newer ? programs_->read_written(at, n) : programs_->read_running(at, n));
    send_(from, Step::data, w.out);
    return;
  }
  const Bytes data = r.rest();
  if (!r.ok() || !coming_ || from != source_ || version != coming_->version || at != got_ || data.empty() || data.size() > coming_->size - got_) return;
  heard_ = seconds_;
  bool good = programs_->write(got_, data);
  got_ += uint32_t(data.size());
  if (good && got_ < coming_->size) { ask(); return; }
  good = good && programs_->hash_written(coming_->size) == coming_->hash;
  // One without the network owner's signature always waits for the tower's owner.
  if (good && asks_owner && (asks_owner() || (coming_->unsigned_copy() && owned && owned()))) {
    held_ = coming_;
    coming_.reset();
    storage_->put(held_name, held_->encode());
    print_("Update " + version_name(held_->version) + " is here. It waits for this tower's owner.");
    if (!held_->unsigned_copy()) for (const Peer& p : met_) if (p != source_) send_(p, Step::offer, held_->encode());
    return;
  }
  if (!good || !install(*coming_)) {
    bad_until_ = seconds_ + 600;
    print_("The update was damaged and was thrown away. Trying again in 10 minutes.");
  }
  coming_.reset();
}

bool Updater::install(const Release& r) {
  if (!storage_->put("update", r.unsigned_copy() ? Bytes{} : r.encode()) || !programs_->use_written()) return false;
  ready_ = true;
  print_("Update " + version_name(r.version) + " is ready. It starts at the next restart.");
  return true;
}

bool Updater::approve(const std::string& hash) {
  if (!held_ || ready_ || to_hex(held_->hash.data(), 32).rfind(hash, 0) != 0) return false;
  const Release r = *held_;
  // Read again: it may have waited for weeks.
  const bool good = programs_->hash_written(r.size) == r.hash && install(r);
  held_.reset();
  storage_->put(held_name, {});
  if (!good) print_("The update was damaged and was thrown away. It comes again by itself.");
  return good;
}

void Updater::tick(uint32_t seconds) {
  seconds_ = seconds;
  if (coming_ && seconds_ - asked_ >= 3) ask();
  // Towers stay linked for weeks. If the offer were made only once, one lost packet would keep the other
  // on its old program for as long.
  if (seconds_ - offered_ >= offer_every && !paused_) {
    offered_ = seconds_;
    for (const Peer& p : met_) offer_to(p);
  }
}

}  // namespace hopcell
