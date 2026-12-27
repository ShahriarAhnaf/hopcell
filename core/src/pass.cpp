#include "hopcell/pass.h"

namespace hopcell {
namespace {
constexpr const char* pass_domain = "Winternet pass v1";
constexpr uint8_t version = 1;
constexpr Time clock_slack = 600;

bool may_grant(bool by_owner, const Pass& p) {
  if (p.role == Role::tower) return p.level == Level::none;
  if (p.level == Level::none) return false;
  return by_owner || p.level != Level::admin;  // only the owner appoints admins
}
}  // namespace

bool may_send_public(Level l, Range r) {
  if (l == Level::none) return false;
  if (r == Range::local) return true;
  if (r == Range::area) return l != Level::user;
  return l == Level::broadcaster || l == Level::admin;
}

bool may_talk_live(Level l, bool emergency_open) { return emergency_open && l == Level::admin; }

const char* name_of(Result r) {
  switch (r) {
    case Result::ok: return "ok";
    case Result::malformed: return "malformed";
    case Result::no_clock: return "clock not set";
    case Result::wrong_network: return "wrong network";
    case Result::bad_signature: return "bad signature";
    case Result::not_allowed: return "not allowed";
    case Result::not_yet_valid: return "not valid yet";
    case Result::expired: return "expired";
    case Result::removed: return "removed";
    case Result::issuer_removed: return "the admin who approved this was removed";
    case Result::store_full: return "store full";
    case Result::banned: return "banned";
    case Result::wrong_hardware: return "wrong radio";
    case Result::wrong_role: return "wrong role";
    case Result::request_pending: return "request pending";
    case Result::request_limit: return "too many requests";
    case Result::approved: return "approved";
  }
  return "unknown";
}

Id hardware_tag(const HardwareSecret& secret, const HardwareId& hw) {
  Arr<32> h = keyed_hash(secret, "Winternet hardware", Bytes(hw.begin(), hw.end()));
  Id t{};
  std::memcpy(t.data(), h.data(), t.size());
  return t;
}

Id network_id(const PublicKey& owner) {
  Arr<32> h = hash("Winternet network", Bytes(owner.begin(), owner.end()));
  Id t{};
  std::memcpy(t.data(), h.data(), t.size());
  return t;
}

Bytes Pass::body() const {
  Writer w;
  w.u8(version);
  w.u8(uint8_t(role));
  w.u8(uint8_t(level));
  w.arr(network);
  w.arr(key);
  w.arr(hardware);
  w.u16(number);
  w.u32(issued);
  w.u32(expires);
  w.arr(issuer);
  w.text(name);
  return w.out;
}

Bytes Pass::encode() const {
  Writer w;
  w.raw(body());
  w.arr(sig);
  return w.out;
}

std::optional<Pass> Pass::decode(const Bytes& b) {
  Reader r(b);
  Pass p;
  if (r.u8() != version) return std::nullopt;
  uint8_t role = r.u8(), level = r.u8();
  if (role < 1 || role > 2 || level > uint8_t(Level::admin)) return std::nullopt;
  p.role = Role(role);
  p.level = Level(level);
  p.network = r.arr<16>();
  p.key = r.arr<32>();
  p.hardware = r.arr<16>();
  p.number = r.u16();
  p.issued = r.u32();
  p.expires = r.u32();
  p.issuer = r.arr<16>();
  p.name = r.text(max_name);
  p.sig = r.arr<64>();
  if (!r.done()) return std::nullopt;
  return p;
}

Bytes Credential::encode() const {
  Writer w;
  w.blob(pass.encode());
  w.blob(issuer ? issuer->encode() : Bytes{});
  return w.out;
}

std::optional<Credential> Credential::decode(const Bytes& b) {
  Reader r(b);
  Bytes p = r.blob(Pass::max_size), i = r.blob(Pass::max_size);
  if (!r.done()) return std::nullopt;
  Credential c;
  auto pass = Pass::decode(p);
  if (!pass) return std::nullopt;
  c.pass = *pass;
  if (!i.empty()) {
    c.issuer = Pass::decode(i);
    if (!c.issuer) return std::nullopt;
  }
  return c;
}

// A network key is signed by the owner, or by an admin whose own key is signed by the owner. That is the
// whole chain: an admin can't make other admins. Bans are not checked here, but in notice.cpp.
Result check_credential(const PublicKey& owner, const Credential& c, Time now) {
  if (now == 0) return Result::no_clock;
  const Pass& p = c.pass;
  const Id net = network_id(owner);
  if (p.network != net) return Result::wrong_network;

  if (c.issuer) {
    const Pass& a = *c.issuer;
    if (a.network != net) return Result::wrong_network;
    if (a.role != Role::client || a.level != Level::admin) return Result::not_allowed;
    if (a.issuer != permanent_id(owner)) return Result::not_allowed;
    if (!verify(owner, pass_domain, a.body(), a.sig)) return Result::bad_signature;
    if (p.issuer != a.id()) return Result::bad_signature;
    if (!verify(a.key, pass_domain, p.body(), p.sig)) return Result::bad_signature;
    // The admin must have been an admin when signing, not necessarily now.
    if (p.issued < a.issued || p.issued > a.expires) return Result::not_allowed;
  } else {
    if (p.issuer != permanent_id(owner)) return Result::not_allowed;
    if (!verify(owner, pass_domain, p.body(), p.sig)) return Result::bad_signature;
  }
  if (!may_grant(!c.issuer, p)) return Result::not_allowed;
  if (uint64_t(p.issued) > uint64_t(now) + clock_slack) return Result::not_yet_valid;
  if (now >= p.expires) return Result::expired;
  return Result::ok;
}

std::optional<Credential> issue(const Issuer& by, const PublicKey& to, const Id& hardware, const Grant& g, Time now) {
  if (now == 0 || g.days == 0 || g.days > 366 || g.name.size() > Pass::max_name) return std::nullopt;
  if (!by.is_owner() && !by.own_pass) return std::nullopt;
  Credential c;
  Pass& p = c.pass;
  p.role = g.role;
  p.level = g.role == Role::tower ? Level::none : g.level;
  p.network = network_id(by.owner);
  p.key = to;
  p.hardware = hardware;
  p.number = g.number;
  p.issued = now;
  p.expires = now + g.days * 86400;
  p.name = g.name;
  p.issuer = by.id();
  p.sig = sign(by.key, pass_domain, p.body());
  if (!by.is_owner()) c.issuer = by.own_pass;
  if (check_credential(by.owner, c, now) != Result::ok) return std::nullopt;
  return c;
}

}  // namespace hopcell
