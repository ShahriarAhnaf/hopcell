#include "hopcell/update.h"

#include <algorithm>

#include "node_util.h"

namespace hopcell {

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
  if (const auto a = storage.get("autoupdate")) automatic_ = a->empty() || (*a)[0] != 0;
  if (const auto saved = storage.get("update")) {
    const auto r = Release::decode(*saved);
    if (r && r->version == version) mine_ = r;  // checked when it arrived
  }
}

void Updater::greet(const Peer& p) {
  if (programs_ && mine_) send_(p, Step::offer, mine_->encode());
}

void Updater::take_offer(const PublicKey& owner, const Peer& from, const Bytes& body) {
  const auto r = Release::decode(body);
  if (!r || r->board != Release::this_board) return;
  if (from == "app" && r->unsigned_copy()) {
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
  // One that the person sends with the app is one they want.
  const bool wanted = automatic_ || from == "app" || (coming_ && coming_->version == r->version);
  if (!wanted) {
    if (waiting_ && waiting_->version > r->version) return;
    if (!waiting_ || waiting_->version < r->version) print_("Update " + std::to_string(r->version) + " is available. Type: update");
    waiting_ = r;
    waiting_from_ = from;
    return;
  }
  fetch(*r, from);
}

void Updater::set_automatic(bool a) {
  automatic_ = a;
  storage_->put("autoupdate", {uint8_t(a)});
  if (a) accept();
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
    coming_ = r;
    source_ = from;
    got_ = 0;
    print_("Getting update " + std::to_string(r.version) + ".");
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
    if (!r.done() || paused_ || !mine_ || version != version_ || at >= mine_->size) return;
    served_.erase(std::remove_if(served_.begin(), served_.end(), [&](const auto& s) { return seconds_ - s.second > 5; }), served_.end());
    const auto s = std::find_if(served_.begin(), served_.end(), [&](const auto& x) { return x.first == from; });
    if (s != served_.end()) s->second = seconds_;
    else if (served_.size() < max_served) served_.push_back({from, seconds_});
    else return;  // it will ask again
    Writer w;
    w.u32(version);
    w.u32(at);
    w.raw(programs_->read_running(at, std::min<size_t>(want, mine_->size - at)));
    send_(from, Step::data, w.out);
    return;
  }
  const Bytes data = r.rest();
  if (!r.ok() || !coming_ || from != source_ || version != coming_->version || at != got_ || data.empty() || data.size() > coming_->size - got_) return;
  heard_ = seconds_;
  bool good = programs_->write(got_, data);
  got_ += uint32_t(data.size());
  if (good && got_ < coming_->size) { ask(); return; }
  good = good && programs_->hash_written(coming_->size) == coming_->hash && storage_->put("update", coming_->unsigned_copy() ? Bytes{} : coming_->encode()) && programs_->use_written();
  if (good) {
    ready_ = true;
    print_("Update " + std::to_string(coming_->version) + " is ready. It starts at the next restart.");
  } else {
    bad_until_ = seconds_ + 600;
    print_("The update was damaged and was thrown away. Trying again in 10 minutes.");
  }
  coming_.reset();
}

void Updater::tick(uint32_t seconds) {
  seconds_ = seconds;
  if (coming_ && seconds_ - asked_ >= 3) ask();
}

}  // namespace hopcell
