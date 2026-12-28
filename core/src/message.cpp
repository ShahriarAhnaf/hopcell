// The forms of messages on the air, and what is signed and sealed in them. The fields are in message.h
// and in SPEC.md. A changed form needs a new version number, or old radios refuse it.
#include "hopcell/message.h"

#include <algorithm>

namespace hopcell {
namespace {
constexpr uint8_t version = 1;
constexpr uint16_t day = 24 * 60;
constexpr Time clock_slack = 600;
constexpr const char* domain = "Winternet message";

// Each message has a one-time key pair, so no two messages share a key. This mixes in both public keys.
Arr<32> key_for(const Arr<32>& shared, const PublicKey& once, const PublicKey& to) {
  Writer w;
  w.arr(once);
  w.arr(to);
  return keyed_hash(shared, "Winternet message key", w.out);
}

// The signature covers the outside of the envelope too, so nobody can put these words in another one.
Bytes to_sign(const Envelope& e, const Bytes& plain) {
  Writer w;
  w.raw(e.signed_part());
  w.raw(plain);
  return w.out;
}

Envelope start(Kind kind, const SigningKey& from, Time now) {
  Envelope e;
  e.kind = kind;
  random_bytes(e.id.data(), e.id.size());
  e.from = permanent_id(from.pub);
  e.created = now;
  e.minutes = kind == Kind::live ? 1 : kind == Kind::emergency ? EmergencyNews::lasts_minutes : day;
  return e;
}

bool allowed_size(Kind kind, const Bytes& plain, Time now) {
  return now != 0 && !plain.empty() && plain.size() <= (kind == Kind::text ? max_text : VoicePiece::max_data + 16);
}

// Signed first, then locked, so the network can't see a signature or swap it.
void lock(Envelope& e, const SigningKey& from, const PublicKey& once, const Arr<32>& key, const Bytes& plain) {
  Writer inside;
  inside.raw(plain);
  inside.arr(sign(from, domain, to_sign(e, plain)));
  Writer w;
  w.arr(once);
  w.raw(seal(key, 0, hash(domain, e.signed_part()), inside.out));
  e.content = w.out;
}

Arr<32> group_message_key(const Group& g, const PublicKey& once) {
  return keyed_hash(g.key, "Winternet group message", Bytes(once.begin(), once.end()));
}
}  // namespace

Id Group::id() const {
  const Arr<32> h = hash("Winternet group", Bytes(key.begin(), key.end()));
  Id i{};
  std::copy(h.begin(), h.begin() + 16, i.begin());
  return i;
}
Group Group::create(const std::string& name) {
  Group g;
  g.name = name;
  random_bytes(g.key.data(), g.key.size());
  return g;
}

// In seconds. 0 also when this device has no clock yet, or the message comes from the future.
Time Envelope::time_left(Time now) const {
  if (now == 0 || uint64_t(created) > uint64_t(now) + clock_slack) return 0;
  const uint64_t end = uint64_t(created) + uint64_t(std::min(minutes, day)) * 60;
  return end > now ? Time(end - now) : 0;
}

// Everything on the outside except relays_left, which every tower lowers by one.
Bytes Envelope::signed_part() const {
  Writer w;
  w.u8(version);
  w.u8(uint8_t(kind));
  w.u8(flags);
  w.arr(id);
  w.arr(from);
  w.arr(to);
  w.u32(created);
  w.u16(minutes);
  return w.out;
}

uint8_t Envelope::first_relays() const {
  if (!is_public() || kind != Kind::voice || emergency()) return max_relays;
  return range() == Range::local ? 1 : range() == Range::area ? 3 : max_relays;
}

uint8_t Envelope::hops() const {
  return uint8_t(first_relays() + 1 - std::min(relays_left, first_relays()));
}

Bytes Envelope::encode() const {
  Bytes b = signed_part();
  b.insert(b.begin() + 3, relays_left);
  b.insert(b.end(), content.begin(), content.end());
  return b;
}

std::optional<Envelope> Envelope::decode(const Bytes& b) {
  Reader r(b);
  Envelope e;
  const uint8_t v = r.u8(), kind = r.u8();
  e.flags = r.u8();
  e.relays_left = r.u8();
  e.id = r.arr<8>();
  e.from = r.arr<16>();
  e.to = r.arr<16>();
  e.created = r.u32();
  e.minutes = r.u16();
  e.content = r.rest();
  if (!r.ok() || v != version || e.content.empty() || e.content.size() > max_content) return std::nullopt;
  if (kind < uint8_t(Kind::text) || kind > uint8_t(Kind::file)) return std::nullopt;
  e.kind = Kind(kind);
  const uint8_t shape = e.flags & uint8_t(~is_emergency);
  const bool anyone = e.kind == Kind::text || e.kind == Kind::voice || e.kind == Kind::live;
  if (e.kind == Kind::file && e.emergency()) return std::nullopt;  // a file can't jump the queue
  if (e.is_public()) {
    if ((shape & 7) != 0 || shape >> range_shift > uint8_t(Range::cluster) || !(anyone || e.kind == Kind::emergency)) return std::nullopt;
  } else if (shape == (is_private | for_group)) {
    if (!anyone && e.kind != Kind::file) return std::nullopt;
  } else if (shape != is_private || e.kind == Kind::emergency) {
    return std::nullopt;
  }
  return e;
}

std::optional<Envelope> to_person(Kind kind, const SigningKey& from, const PublicKey& to, const Bytes& plain, Time now, bool emergency) {
  if (!allowed_size(kind, plain, now)) return std::nullopt;
  const auto theirs = exchange_key_of(to);
  if (!theirs) return std::nullopt;
  Envelope e = start(kind, from, now);
  e.flags = uint8_t(Envelope::is_private | (emergency ? Envelope::is_emergency : 0));
  e.to = permanent_id(to);
  ExchangeKey once = ExchangeKey::generate();
  auto shared = shared_secret(once, *theirs);
  wipe(once.secret.data(), once.secret.size());
  if (!shared) return std::nullopt;
  hopcell::lock(e, from, once.pub, key_for(*shared, once.pub, to), plain);
  wipe(shared->data(), shared->size());
  return e;
}

std::optional<Envelope> to_group(Kind kind, const SigningKey& from, const Group& to, const Bytes& plain, Time now, bool emergency) {
  if (!allowed_size(kind, plain, now)) return std::nullopt;
  Envelope e = start(kind, from, now);
  e.flags = uint8_t(Envelope::is_private | Envelope::for_group | (emergency ? Envelope::is_emergency : 0));
  e.to = to.id();
  PublicKey once{};
  random_bytes(once.data(), once.size());
  hopcell::lock(e, from, once, group_message_key(to, once), plain);
  return e;
}

std::optional<Envelope> to_all(Kind kind, const SigningKey& from, const Bytes& plain, Time now, Range range, bool emergency) {
  if (kind == Kind::file || !allowed_size(kind, plain, now)) return std::nullopt;
  Envelope e = start(kind, from, now);
  e.flags = uint8_t(uint8_t(range) << Envelope::range_shift | (emergency ? Envelope::is_emergency : 0));
  Writer w;
  w.raw(plain);
  w.arr(sign(from, domain, to_sign(e, plain)));
  e.content = w.out;
  return e;
}

std::optional<Envelope> private_text(const SigningKey& from, const PublicKey& to, const std::string& text, Time now) {
  return to_person(Kind::text, from, to, Bytes(text.begin(), text.end()), now);
}
std::optional<Envelope> public_text(const SigningKey& from, const std::string& text, Time now) {
  return to_all(Kind::text, from, Bytes(text.begin(), text.end()), now);
}

// Opens a message and checks it. `sender` is a network key that was checked before. The order matters:
// first whether it is for me, then the seal, then the signature inside, and only then what it says.
Read open_message(const Envelope& e, const SigningKey& me, const Pass& sender, Time now, Opened& out, const Group* group) {
  if (e.from != sender.id()) return Read::wrong_sender;
  if (e.time_left(now) == 0) return Read::expired;
  if (e.to_group() ? !group || e.to != group->id() : !e.is_public() && e.to != permanent_id(me.pub)) return Read::not_for_me;
  Bytes inside = e.content;
  if (!e.is_public()) {
    if (e.content.size() <= 32) return Read::malformed;
    PublicKey once{};
    std::copy(e.content.begin(), e.content.begin() + 32, once.begin());
    Arr<32> key{};
    if (e.to_group()) {
      key = group_message_key(*group, once);
    } else {
      ExchangeKey mine = exchange_key_of(me);
      const auto shared = shared_secret(mine, once);
      wipe(mine.secret.data(), mine.secret.size());
      if (!shared) return Read::damaged;
      key = key_for(*shared, once, me.pub);
    }
    auto opened = open(key, 0, hash(domain, e.signed_part()), Bytes(e.content.begin() + 32, e.content.end()));
    wipe(key.data(), key.size());
    if (!opened) return Read::damaged;
    inside = std::move(*opened);
  }
  if (inside.size() <= 64) return Read::malformed;
  Bytes plain(inside.begin(), inside.end() - 64);
  Signature sig{};
  std::copy(inside.end() - 64, inside.end(), sig.begin());
  if (!verify(sender.key, domain, to_sign(e, plain), sig)) return Read::damaged;
  if (e.kind == Kind::text) {
    if (plain.size() > max_text) return Read::malformed;
    out.text.assign(plain.begin(), plain.end());
  }
  out.plain = std::move(plain);
  return Read::ok;
}

Bytes VoicePiece::encode() const {
  Writer w;
  w.arr(recording);
  w.u8(index);
  w.u8(count);
  w.u8(uint8_t(codec));
  w.u8(seconds);
  w.raw(data);
  return w.out;
}
std::optional<VoicePiece> VoicePiece::decode(const Bytes& b) {
  Reader r(b);
  VoicePiece p;
  p.recording = r.arr<8>();
  p.index = r.u8();
  p.count = r.u8();
  p.codec = Codec(r.u8());
  p.seconds = r.u8();
  p.data = r.rest();
  if (!r.ok() || p.index >= p.count || p.count > max_pieces || p.data.empty() || p.data.size() > max_data) return std::nullopt;
  if (p.codec != Codec::opus && p.codec != Codec::codec2_1600) return std::nullopt;
  return p;
}

Bytes FilePiece::encode() const {
  Writer w;
  w.arr(file);
  w.u8(index);
  w.u8(count);
  w.raw(data);
  return w.out;
}
std::optional<FilePiece> FilePiece::decode(const Bytes& b) {
  Reader r(b);
  FilePiece p;
  p.file = r.arr<8>();
  p.index = r.u8();
  p.count = r.u8();
  p.data = r.rest();
  if (!r.ok() || p.index >= p.count || p.count > max_pieces || p.data.empty() || p.data.size() > max_data) return std::nullopt;
  return p;
}

bool SmallFile::good_name(const std::string& name) {
  if (name.empty() || name.size() > max_file_name || name[0] == '.') return false;
  return std::none_of(name.begin(), name.end(), [](char c) { return uint8_t(c) < 32 || c == 127 || std::string("/\\:*?\"<>|").find(c) != std::string::npos; });
}
Bytes SmallFile::encode() const {
  Writer w;
  w.text(name);
  w.raw(content);
  return w.out;
}
std::optional<SmallFile> SmallFile::decode(const Bytes& b) {
  Reader r(b);
  SmallFile f;
  f.name = r.text(max_file_name);
  f.content = r.rest();
  if (!r.ok() || !good_name(f.name) || f.content.empty() || f.content.size() > max_file) return std::nullopt;
  return f;
}

Bytes LiveFrame::encode() const {
  Writer w;
  w.arr(talk);
  w.u16(number);
  w.u8(uint8_t(codec));
  w.raw(data);
  return w.out;
}
std::optional<LiveFrame> LiveFrame::decode(const Bytes& b) {
  Reader r(b);
  LiveFrame f;
  f.talk = r.arr<8>();
  f.number = r.u16();
  f.codec = Codec(r.u8());
  f.data = r.rest();
  if (!r.ok() || f.data.empty() || f.data.size() > max_data) return std::nullopt;
  if (f.codec != Codec::opus && f.codec != Codec::codec2_1600) return std::nullopt;
  return f;
}

Bytes Receipt::encode() const {
  Writer w;
  w.arr(of);
  w.u8(played);
  return w.out;
}
std::optional<Receipt> Receipt::decode(const Bytes& b) {
  Reader r(b);
  Receipt x;
  x.of = r.arr<8>();
  x.played = r.u8() == 1;
  if (!r.done()) return std::nullopt;
  return x;
}

Bytes EmergencyNews::encode() const {
  Writer w;
  w.u8(uint8_t(step));
  w.arr(person);
  return w.out;
}
std::optional<EmergencyNews> EmergencyNews::decode(const Bytes& b) {
  Reader r(b);
  EmergencyNews n;
  const uint8_t s = r.u8();
  n.person = r.arr<16>();
  if (!r.done() || s > uint8_t(EmergencyStep::answer)) return std::nullopt;
  n.step = EmergencyStep(s);
  return n;
}

}  // namespace hopcell
