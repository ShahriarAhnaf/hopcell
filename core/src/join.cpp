// How a radio and a tower prove who they are to each other. Four messages:
//
//   radio  hello    a one-time public key, and which network it wants
//   tower  reply    its own one-time key, then sealed: its network key and a signature
//   radio  proof    sealed: its network key, or a request to be let in, its hardware ID, and a signature
//   tower  answer   sealed: yes or no, and a new network key if a request was approved
//
// Each side signs the transcript, a hash of everything said so far, so a message copied from another
// conversation doesn't fit. The keys for what follows come from the one-time keys, which are wiped, so
// a radio that is stolen later can't open what was recorded today.
#include "hopcell/join.h"

#include <algorithm>

namespace hopcell {
namespace {
constexpr uint8_t version = 1;
constexpr uint8_t kind_join = 1, kind_request = 2;
constexpr const char* tower_domain = "Winternet join tower v1";
constexpr const char* radio_domain = "Winternet join radio v1";

// Adds a message to the transcript.
Arr<32> mix(const Arr<32>& before, const Bytes& message) {
  Writer w;
  w.arr(before);
  w.raw(message);
  return hash("Winternet join transcript", w.out);
}
Bytes as_bytes(const Arr<32>& a) { return Bytes(a.begin(), a.end()); }

Arr<32> base_key(Arr<32>& shared, const Arr<32>& transcript) {
  Arr<32> k = keyed_hash(shared, "Winternet join base", as_bytes(transcript));
  wipe(shared.data(), shared.size());
  return k;
}
// A separate key for each use, so that a message can't be sent back to where it came from.
Arr<32> derive(const Arr<32>& base, const char* use, const Arr<32>& transcript) {
  return keyed_hash(base, use, as_bytes(transcript));
}
Id tag_of(const Credential& c) { return c.pass.hardware; }
}  // namespace

// --- access requests ---
// People without a key who asked to be let in. They wait here until an admin approves or declines.

void RequestDesk::expire(Time now) {
  auto old = [now](Time t, Time keep) { return now > t && now - t >= keep; };
  open_.erase(std::remove_if(open_.begin(), open_.end(), [&](auto& r) { return old(r.received, keep_for); }), open_.end());
  ready_.erase(std::remove_if(ready_.begin(), ready_.end(), [&](auto& r) { return old(r.since, keep_for); }), ready_.end());
  recent_.erase(std::remove_if(recent_.begin(), recent_.end(), [&](Time t) { return old(t, 3600); }), recent_.end());
}

Result RequestDesk::submit(const AccessRequest& r, const NoticeStore& notices, Time now) {
  if (now == 0) return Result::no_clock;
  if (notices.banned(permanent_id(r.key)) || notices.banned(r.hardware)) return Result::banned;
  expire(now);
  for (const auto& o : open_)
    if (o.key == r.key || o.hardware == r.hardware) return Result::request_pending;
  if (recent_.size() >= per_hour || open_.size() >= max_open) return Result::request_limit;
  recent_.push_back(now);
  open_.push_back(r);
  open_.back().received = now;
  return Result::ok;
}

std::vector<AccessRequest> RequestDesk::open(Time now) {
  expire(now);
  return open_;
}

Result RequestDesk::approve(const Credential& c, const NoticeStore& notices, Time now) {
  Result r = notices.check(c, now);
  if (r != Result::ok) return r;
  if (c.pass.role != Role::client) return Result::wrong_role;
  auto it = std::find_if(open_.begin(), open_.end(), [&](auto& o) { return o.key == c.pass.key; });
  if (it == open_.end()) return Result::not_allowed;
  if (it->hardware != c.pass.hardware) return Result::wrong_hardware;
  open_.erase(it);
  ready_.push_back({c, now});
  return Result::ok;
}

bool RequestDesk::decline(const PublicKey& key) {
  auto it = std::find_if(open_.begin(), open_.end(), [&](auto& o) { return o.key == key; });
  if (it == open_.end()) return false;
  open_.erase(it);
  return true;
}

std::optional<Credential> RequestDesk::collect(const PublicKey& key, const Id& hardware, const NoticeStore& notices,
                                               Time now) {
  expire(now);
  for (const auto& r : ready_)
    if (r.credential.pass.key == key && r.credential.pass.hardware == hardware &&
        notices.check(r.credential, now) == Result::ok)
      return r.credential;
  return std::nullopt;
}

// --- tower ---

TowerJoin::~TowerJoin() { wipe(base_.data(), base_.size()); }

std::optional<Bytes> TowerJoin::on_hello(const Bytes& hello) {
  if (step_ != 0) return std::nullopt;
  step_ = 2;  // finished, unless everything below works
  Reader r(hello);
  uint8_t v = r.u8();
  Id network = r.arr<16>();
  PublicKey theirs = r.arr<32>();
  if (!r.done() || v != version || (network != network_id(tower_.notices.owner()) && !(tower_.pact && tower_.pact->knows(network)))) return std::nullopt;
  home_ = network == network_id(tower_.notices.owner());

  ExchangeKey once = ExchangeKey::generate();
  auto shared = shared_secret(once, theirs);
  wipe(once.secret.data(), once.secret.size());
  if (!shared) return std::nullopt;

  transcript_ = mix(mix(Arr<32>{}, hello), Bytes(once.pub.begin(), once.pub.end()));
  base_ = base_key(*shared, transcript_);

  Bytes mine = tower_.credential.encode();
  Writer plain;
  plain.blob(mine);
  plain.arr(sign(tower_.key, tower_domain, as_bytes(mix(transcript_, mine))));
  Bytes sealed = seal(derive(base_, "reply", transcript_), 0, transcript_, plain.out);

  Writer w;
  w.arr(once.pub);
  w.raw(sealed);
  transcript_ = mix(transcript_, sealed);
  step_ = 1;
  return w.out;
}

// What the radio proves. `proven` becomes true once its signature is good. Until then the tower says
// nothing back, so a stranger learns nothing about who is banned.
Result TowerJoin::handle(const Bytes& plain, const Arr<32>& before, Time now, bool& proven, Bytes& new_key) {
  if (plain.size() < 64) return Result::malformed;
  const Bytes body(plain.begin(), plain.end() - 64);
  Signature sig{};
  std::copy(plain.end() - 64, plain.end(), sig.begin());
  const Bytes signed_part = as_bytes(mix(before, body));

  Reader r(body);
  const uint8_t kind = r.u8();
  const Id tag = hardware_tag(tower_.secret, r.arr<6>());

  if (kind == kind_join) {
    Bytes b = r.blob(Credential::max_size);
    if (!r.done()) return Result::malformed;
    auto c = Credential::decode(b);
    if (!c) return Result::malformed;
    // Prove the radio holds the secret key before telling it anything.
    if (!verify(c->pass.key, radio_domain, signed_part, sig)) return Result::bad_signature;
    proven = true;
    const bool ours = c->pass.network == network_id(tower_.notices.owner());
    if (tower_.notices.banned(tag, ours && c->pass.level == Level::admin)) return Result::banned;
    if (tower_.pact && tower_.pact->tag_barred(tag)) return Result::banned;
    Result res = tower_.check(*c, now);
    if (res == Result::banned) refused_ = {c->pass.key, tag};
    if (ours && res == Result::not_yet_valid) made_later_ = c->pass.issued;  // its signature was checked first
    if (res != Result::ok) return res;
    // Another network scrambles hardware IDs with its own secret. The secret key was proven above.
    if (ours && tag_of(*c) != tag) return Result::wrong_hardware;
    if (c->pass.role == Role::tower && tower_.pact && !tower_.pact->may_link(c->pass.network)) return Result::not_allowed;
    session_ = Session{};
    session_->peer = *c;
    session_->tag = tag;
    return Result::ok;
  }
  if (kind == kind_request && home_) {
    AccessRequest q;
    q.key = r.arr<32>();
    q.name = r.text(Pass::max_name);
    q.note = r.text(AccessRequest::max_note);
    q.hardware = tag;
    if (!r.done()) return Result::malformed;
    // The tower says this itself: it can't be left out or made up.
    if (!through_.empty()) q.note = ("Through the home radio of " + through_ + (q.note.empty() ? "" : ". " + q.note)).substr(0, AccessRequest::max_note);
    if (!verify(q.key, radio_domain, signed_part, sig)) return Result::bad_signature;
    proven = true;
    if (tower_.pact && tower_.pact->tag_barred(tag)) return Result::banned;
    if (auto c = tower_.requests.collect(q.key, tag, tower_.notices, now)) {
      new_key = c->encode();
      return Result::approved;
    }
    Result res = tower_.requests.submit(q, tower_.notices, now);
    return res == Result::ok ? Result::request_pending : res;
  }
  return Result::malformed;
}

Result TowerJoin::on_proof(const Bytes& proof, Time now, Bytes& answer) {
  answer.clear();
  if (step_ != 1) return Result::malformed;
  step_ = 2;
  auto plain = open(derive(base_, "proof", transcript_), 0, transcript_, proof);
  if (!plain) return Result::malformed;

  bool proven = false;
  Bytes new_key;
  const Arr<32> before = transcript_;
  Result res = handle(*plain, before, now, proven, new_key);
  if (!proven) return res;

  transcript_ = mix(transcript_, proof);
  Writer w;
  w.u8(uint8_t(res));
  w.blob(new_key);
  answer = seal(derive(base_, "answer", transcript_), 0, transcript_, w.out);
  if (session_) {
    session_->send = derive(base_, "tower to radio", transcript_);
    session_->receive = derive(base_, "radio to tower", transcript_);
    session_->context = transcript_;
  }
  return res;
}

// --- radio ---

RadioJoin::~RadioJoin() {
  wipe(base_.data(), base_.size());
  wipe(once_.secret.data(), once_.secret.size());
}

Bytes RadioJoin::hello() {
  if (step_ != 0) return {};
  once_ = ExchangeKey::generate();
  Writer w;
  w.u8(version);
  w.arr(network_id(radio_.owner));
  w.arr(once_.pub);
  hello_ = w.out;
  step_ = 1;
  return hello_;
}

Result RadioJoin::on_reply(const Bytes& reply, Time now, Bytes& proof) {
  proof.clear();
  if (step_ != 1) return Result::malformed;
  step_ = 3;
  if (reply.size() <= 32) return Result::malformed;
  PublicKey theirs{};
  std::copy(reply.begin(), reply.begin() + 32, theirs.begin());
  const Bytes sealed(reply.begin() + 32, reply.end());

  auto shared = shared_secret(once_, theirs);
  wipe(once_.secret.data(), once_.secret.size());
  if (!shared) return Result::malformed;
  transcript_ = mix(mix(Arr<32>{}, hello_), Bytes(theirs.begin(), theirs.end()));
  base_ = base_key(*shared, transcript_);

  auto plain = open(derive(base_, "reply", transcript_), 0, transcript_, sealed);
  if (!plain) return Result::malformed;
  Reader r(*plain);
  Bytes cred = r.blob(Credential::max_size);
  Signature sig = r.arr<64>();
  if (!r.done()) return Result::malformed;
  auto c = Credential::decode(cred);
  if (!c) return Result::malformed;
  Result res = pact_ && pact_->started() ? pact_->check(*c, now, known_) : known_ ? known_->check(*c, now) : check_credential(radio_.owner, *c, now);
  if (res == Result::not_yet_valid) made_later_ = c->pass.issued;
  if (res != Result::ok) return res;
  if (c->pass.role != Role::tower) return Result::wrong_role;
  if (!verify(c->pass.key, tower_domain, as_bytes(mix(transcript_, cred)), sig)) return Result::bad_signature;
  tower_ = *c;
  transcript_ = mix(transcript_, sealed);

  Writer w;
  w.u8(radio_.credential ? kind_join : kind_request);
  w.arr(radio_.hardware);
  if (radio_.credential) {
    w.blob(radio_.credential->encode());
  } else {
    if (radio_.name.size() > Pass::max_name || radio_.note.size() > AccessRequest::max_note) return Result::malformed;
    w.arr(radio_.key.pub);
    w.text(radio_.name);
    w.text(radio_.note);
  }
  Signature mine = sign(radio_.key, radio_domain, as_bytes(mix(transcript_, w.out)));
  w.arr(mine);
  proof = seal(derive(base_, "proof", transcript_), 0, transcript_, w.out);
  transcript_ = mix(transcript_, proof);
  step_ = 2;
  return Result::ok;
}

Result RadioJoin::on_answer(const Bytes& answer, Time now) {
  if (step_ != 2) return Result::malformed;
  step_ = 3;
  auto plain = open(derive(base_, "answer", transcript_), 0, transcript_, answer);
  if (!plain) return Result::malformed;
  Reader r(*plain);
  const uint8_t code = r.u8();
  Bytes key = r.blob(Credential::max_size);
  if (!r.done() || code > uint8_t(Result::approved)) return Result::malformed;
  const Result res = Result(code);
  if (res == Result::ok) {
    if (!radio_.credential) return Result::malformed;
    session_ = Session{};
    session_->send = derive(base_, "radio to tower", transcript_);
    session_->receive = derive(base_, "tower to radio", transcript_);
    session_->context = transcript_;
    session_->peer = tower_;
  } else if (res == Result::approved) {
    auto c = Credential::decode(key);
    if (!c || c->pass.key != radio_.key.pub) return Result::malformed;
    Result ok = check_credential(radio_.owner, *c, now);
    if (ok != Result::ok) return ok;
    new_key_ = *c;
  }
  return res;
}

}  // namespace hopcell
