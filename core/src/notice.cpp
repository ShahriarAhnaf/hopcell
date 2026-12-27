#include "hopcell/notice.h"

#include <set>
#include <tuple>

namespace hopcell {
namespace {
constexpr const char* notice_domain = "Winternet notice v1";
constexpr uint8_t version = 1;
constexpr Time clock_slack = 600;
bool is_zero(const Id& id) { return id == Id{}; }
bool is_admin_pass(const Pass& p) { return p.level == Level::admin; }
}  // namespace

Bytes Notice::body() const {
  Writer w;
  w.u8(version);
  w.u8(uint8_t(action));
  w.arr(network);
  w.arr(person);
  w.arr(hardware);
  w.u32(issued);
  w.u32(number);
  w.u32(until);
  w.arr(signer);
  w.text(reason);
  return w.out;
}

Bytes Notice::encode() const {
  Writer w;
  w.raw(body());
  w.arr(sig);
  w.blob(signer_pass ? signer_pass->encode() : Bytes{});
  return w.out;
}

std::optional<Notice> Notice::decode(const Bytes& b) {
  Reader r(b);
  Notice n;
  if (r.u8() != version) return std::nullopt;
  uint8_t a = r.u8();
  if (a < 1 || a > 5) return std::nullopt;
  n.action = Action(a);
  n.network = r.arr<16>();
  n.person = r.arr<16>();
  n.hardware = r.arr<16>();
  n.issued = r.u32();
  n.number = r.u32();
  n.until = r.u32();
  n.signer = r.arr<16>();
  n.reason = r.text(max_reason);
  n.sig = r.arr<64>();
  Bytes p = r.blob(Pass::max_size);
  if (!r.done()) return std::nullopt;
  if (!p.empty()) {
    n.signer_pass = Pass::decode(p);
    if (!n.signer_pass) return std::nullopt;
  }
  return n;
}

std::optional<Notice> make_notice(const Issuer& by, Action action, const Id& person, const Id& hardware,
                                  const std::string& reason, uint32_t number, Time now, Time until) {
  if (now == 0 || reason.size() > Notice::max_reason) return std::nullopt;
  if (action == Action::unban && !by.is_owner()) return std::nullopt;
  if (!by.is_owner() && !by.own_pass) return std::nullopt;
  Notice n;
  n.action = action;
  n.network = network_id(by.owner);
  n.person = person;
  n.hardware = hardware;
  n.issued = now;
  n.number = number;
  n.until = action == Action::revoke ? until : 0;
  n.reason = reason;
  n.signer = by.id();
  if (!by.is_owner()) n.signer_pass = by.own_pass;
  n.sig = sign(by.key, notice_domain, n.body());
  return n;
}

bool NoticeStore::Decision::newer_than(const Decision& o) const {
  if (!o.set) return true;
  // On an exact tie the stricter decision wins, so every tower settles on the same one.
  return std::tie(issued, number, on, signed_form) > std::tie(o.issued, o.number, o.on, o.signed_form);
}

Result NoticeStore::put(Table& t, const Id& key, bool by_owner, const Decision& d) {
  if (is_zero(key)) return Result::ok;
  auto it = t.find(key);
  if (it == t.end()) {
    // The owner can always act, even if someone has filled the store.
    if (size() >= max_ && !by_owner) return Result::store_full;
    it = t.emplace(key, Entry{}).first;
  }
  Decision& slot = by_owner ? it->second.owner : it->second.admin;
  if (d.newer_than(slot)) slot = d;
  return Result::ok;
}

Result NoticeStore::apply(const Notice& n, Time now) {
  if (now == 0) return Result::no_clock;
  if (n.network != network_id(owner_)) return Result::wrong_network;
  if (is_zero(n.person)) return Result::malformed;
  if (uint64_t(n.issued) > uint64_t(now) + clock_slack) return Result::not_yet_valid;

  const bool by_owner = !n.signer_pass;
  if (by_owner) {
    if (n.signer != permanent_id(owner_)) return Result::not_allowed;
    if (!verify(owner_, notice_domain, n.body(), n.sig)) return Result::bad_signature;
  } else {
    const Pass& a = *n.signer_pass;
    // The signer must have been an admin when signing. Checking the pass at that time also checks
    // that the owner signed it.
    Result r = check_credential(owner_, Credential{a, std::nullopt}, n.issued);
    if (r != Result::ok) return r;
    if (a.role != Role::client || a.level != Level::admin || n.issued < a.issued) return Result::not_allowed;
    if (n.signer != a.id()) return Result::bad_signature;
    if (!verify(a.key, notice_domain, n.body(), n.sig)) return Result::bad_signature;
    if (n.action == Action::unban) return Result::not_allowed;
    // A removed or banned admin's earlier restrictions stand, but nothing they sign can loosen
    // one, and nothing dated after they were removed counts.
    if (banned(a.id(), true) || banned(a.hardware, true) || is_removed(a)) {
      if (n.action == Action::restore) return Result::issuer_removed;
      for (const auto* t : {&removals_, &bans_})
        for (const Id& key : {a.id(), a.hardware}) {
          auto it = t->find(key);
          if (it != t->end() && it->second.owner.set && it->second.owner.on && n.issued >= it->second.owner.issued)
            return Result::issuer_removed;
        }
    }
  }

  Decision d;
  d.set = true;
  d.issued = n.issued;
  d.number = n.number;
  d.until = n.until;
  d.signed_form = n.encode();
  d.on = n.action != Action::unban && n.action != Action::restore;
  switch (n.action) {
    case Action::remove: return put(removals_, n.person, by_owner, d);
    case Action::ban:
    case Action::unban: {
      Result r = put(bans_, n.person, by_owner, d);
      return r == Result::ok ? put(bans_, n.hardware, by_owner, d) : r;
    }
    case Action::revoke:
    case Action::restore: {
      Result r = put(revokes_, n.person, by_owner, d);
      return r == Result::ok ? put(revokes_, n.hardware, by_owner, d) : r;
    }
  }
  return Result::malformed;
}

bool NoticeStore::banned(const Id& id, bool is_admin) const {
  auto it = bans_.find(id);
  if (it == bans_.end()) return false;
  const Entry& e = it->second;
  if (e.owner.set && e.owner.on) return true;
  return !is_admin && e.admin.set && e.admin.on && e.admin.newer_than(e.owner);
}

bool NoticeStore::is_removed(const Pass& p) const {
  auto it = removals_.find(p.id());
  if (it == removals_.end()) return false;
  const Entry& e = it->second;
  if (e.owner.set && p.issued <= e.owner.issued) return true;
  return !is_admin_pass(p) && e.admin.set && p.issued <= e.admin.issued;
}

Result NoticeStore::refuses(const Pass& p) const {
  if (banned(p.id())) return Result::banned;
  const auto it = removals_.find(p.id());
  if (it == removals_.end()) return Result::ok;
  const Entry& e = it->second;
  return (e.owner.set && p.issued <= e.owner.issued) || (e.admin.set && p.issued <= e.admin.issued) ? Result::removed : Result::ok;
}

bool NoticeStore::in_force(const Table& t, const Id& key, bool is_admin, Time now) {
  auto it = t.find(key);
  if (it == t.end()) return false;
  const Entry& e = it->second;
  const Decision* d = nullptr;
  if (e.owner.set) d = &e.owner;
  if (!is_admin && e.admin.set && (!d || e.admin.newer_than(*d))) d = &e.admin;
  // With no clock, a timed revoke stays in force.
  return d && d->on && (d->until == 0 || now < d->until);
}

bool NoticeStore::may_use_emergency_voice(const Pass& p, Time now) const {
  const bool admin = is_admin_pass(p);
  return p.role == Role::client && p.level != Level::none && !in_force(revokes_, p.id(), admin, now) &&
         !in_force(revokes_, p.hardware, admin, now);
}

Result NoticeStore::check(const Credential& c, Time now) const {
  Result r = check_credential(owner_, c, now);
  if (r != Result::ok) return r;
  const Pass& p = c.pass;
  if (banned(p.id(), is_admin_pass(p)) || banned(p.hardware, is_admin_pass(p))) return Result::banned;
  if (is_removed(p)) return Result::removed;
  // A removed admin could keep signing backdated keys, so none of their keys are accepted. The
  // people they approved need a new key from another admin.
  if (c.issuer && (banned(c.issuer->id(), true) || banned(c.issuer->hardware, true) || is_removed(*c.issuer)))
    return Result::issuer_removed;
  return Result::ok;
}

std::vector<Bytes> NoticeStore::current() const {
  std::set<Bytes> all;
  for (const Table* t : {&bans_, &removals_, &revokes_})
    for (const auto& kv : *t)
      for (const Decision* d : {&kv.second.owner, &kv.second.admin})
        if (d->set) all.insert(d->signed_form);
  return std::vector<Bytes>(all.begin(), all.end());
}

}  // namespace hopcell
