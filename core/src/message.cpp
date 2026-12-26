#include "hopcell/message.h"

#include <algorithm>

namespace hopcell {
namespace {
constexpr uint8_t version = 1;
constexpr uint16_t day = 24 * 60;
constexpr Time clock_slack = 600;
constexpr const char* domain = "Winternet message";

Arr<32> key_for(const Arr<32>& shared, const PublicKey& once, const PublicKey& to) {
  Writer w;
  w.arr(once);
  w.arr(to);
  return keyed_hash(shared, "Winternet message key", w.out);
}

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
  e.minutes = day;
  return e;
}

// Signed first, then locked, so the network can't see who a signature belongs to or swap it.
bool lock(Envelope& e, const SigningKey& from, const PublicKey& to, const Bytes& plain) {
  e.flags = Envelope::is_private;
  e.to = permanent_id(to);
  const auto theirs = exchange_key_of(to);
  if (!theirs) return false;
  ExchangeKey once = ExchangeKey::generate();
  auto shared = shared_secret(once, *theirs);
  wipe(once.secret.data(), once.secret.size());
  if (!shared) return false;
  Writer inside;
  inside.raw(plain);
  inside.arr(sign(from, domain, to_sign(e, plain)));
  Arr<32> key = key_for(*shared, once.pub, to);
  Writer w;
  w.arr(once.pub);
  w.raw(seal(key, 0, hash(domain, e.signed_part()), inside.out));
  e.content = w.out;
  wipe(shared->data(), shared->size());
  wipe(key.data(), key.size());
  return true;
}
}  // namespace

Time Envelope::time_left(Time now) const {
  if (now == 0 || uint64_t(created) > uint64_t(now) + clock_slack) return 0;
  const uint64_t end = uint64_t(created) + uint64_t(std::min(minutes, day)) * 60;
  return end > now ? Time(end - now) : 0;
}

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
  if (kind != uint8_t(Kind::text) && kind != uint8_t(Kind::receipt)) return std::nullopt;
  e.kind = Kind(kind);
  // Public texts are readable. Everything to one person is private.
  if (e.flags != (e.is_public() ? 0 : is_private) || (e.is_public() && e.kind != Kind::text)) return std::nullopt;
  return e;
}

std::optional<Envelope> private_text(const SigningKey& from, const PublicKey& to, const std::string& text, Time now) {
  if (text.empty() || text.size() > max_text || now == 0) return std::nullopt;
  Envelope e = start(Kind::text, from, now);
  if (!lock(e, from, to, Bytes(text.begin(), text.end()))) return std::nullopt;
  return e;
}

std::optional<Envelope> public_text(const SigningKey& from, const std::string& text, Time now) {
  if (text.empty() || text.size() > max_text || now == 0) return std::nullopt;
  Envelope e = start(Kind::text, from, now);
  const Bytes plain(text.begin(), text.end());
  Writer w;
  w.raw(plain);
  w.arr(sign(from, domain, to_sign(e, plain)));
  e.content = w.out;
  return e;
}

Envelope receipt_for(const Envelope& received, const SigningKey& from, const PublicKey& to, Time now) {
  Envelope e = start(Kind::receipt, from, now);
  if (!lock(e, from, to, Bytes(received.id.begin(), received.id.end()))) e.content.clear();
  return e;
}

Read open_message(const Envelope& e, const SigningKey& me, const Pass& sender, Time now, Opened& out) {
  if (e.from != sender.id()) return Read::wrong_sender;
  if (!e.is_public() && e.to != permanent_id(me.pub)) return Read::not_for_me;
  if (e.time_left(now) == 0) return Read::expired;
  Bytes inside = e.content;
  if (!e.is_public()) {
    if (e.content.size() <= 32) return Read::malformed;
    ExchangeKey mine = exchange_key_of(me);
    PublicKey once{};
    std::copy(e.content.begin(), e.content.begin() + 32, once.begin());
    const auto shared = shared_secret(mine, once);
    wipe(mine.secret.data(), mine.secret.size());
    if (!shared) return Read::damaged;
    auto opened = open(key_for(*shared, once, me.pub), 0, hash(domain, e.signed_part()), Bytes(e.content.begin() + 32, e.content.end()));
    if (!opened) return Read::damaged;
    inside = std::move(*opened);
  }
  if (inside.size() <= 64) return Read::malformed;
  const Bytes plain(inside.begin(), inside.end() - 64);
  Signature sig{};
  std::copy(inside.end() - 64, inside.end(), sig.begin());
  if (!verify(sender.key, domain, to_sign(e, plain), sig)) return Read::damaged;
  if (e.kind == Kind::receipt) {
    if (plain.size() != out.receipt_for.size()) return Read::malformed;
    std::copy(plain.begin(), plain.end(), out.receipt_for.begin());
  } else {
    if (plain.size() > max_text) return Read::malformed;
    out.text.assign(plain.begin(), plain.end());
  }
  return Read::ok;
}

}  // namespace hopcell
