// Network keys. The specification calls the signed network key a "pass" (section 5.4).
#pragma once
#include "hopcell/crypto.h"

namespace hopcell {

using Time = uint32_t;  // seconds since 1970, UTC. 0 means the clock isn't set.

enum class Role : uint8_t { client = 1, tower = 2 };
enum class Level : uint8_t { none = 0, user = 1, announcer = 2, broadcaster = 3, op = 4, admin = 5 };
enum class Range : uint8_t { local, area, cluster };

bool may_send_public(Level level, Range range);
bool may_talk_live(Level level, bool emergency_open);

enum class Result : uint8_t {
  ok = 0,
  malformed,
  no_clock,
  wrong_network,
  bad_signature,
  not_allowed,     // signed by someone without the right to grant it
  not_yet_valid,
  expired,
  removed,
  issuer_removed,  // the admin who signed this key was removed or banned
  banned,
  wrong_hardware,  // the key belongs to another radio
  wrong_role,
  request_pending,
  request_limit,
  store_full,
  approved,        // an access request was answered with a new key
};
const char* name_of(Result r);

// Known to towers and admins, never to ordinary clients. Used to scramble hardware IDs.
using HardwareSecret = Arr<32>;
Id hardware_tag(const HardwareSecret& secret, const HardwareId& hw);
Id network_id(const PublicKey& owner);

struct Pass {
  static constexpr size_t max_name = 24;
  static constexpr size_t max_size = 256;
  Role role = Role::client;
  Level level = Level::none;
  Id network{};
  PublicKey key{};
  Id hardware{};  // scrambled hardware ID
  uint16_t number = 0;
  Time issued = 0;
  Time expires = 0;
  std::string name;
  Id issuer{};
  Signature sig{};

  Id id() const { return permanent_id(key); }
  Bytes body() const;
  Bytes encode() const;
  static std::optional<Pass> decode(const Bytes& b);
};

// A pass, with the signing admin's own pass when the owner didn't sign it directly.
struct Credential {
  static constexpr size_t max_size = 2 * Pass::max_size + 8;
  Pass pass;
  std::optional<Pass> issuer;
  Bytes encode() const;
  static std::optional<Credential> decode(const Bytes& b);
};

// Checks who signed the key, what they may grant, and the dates. Bans are checked by NoticeStore.
Result check_credential(const PublicKey& owner, const Credential& c, Time now);

// Signs passes and notices, for the owner or for an admin.
struct Issuer {
  SigningKey key;
  PublicKey owner{};
  std::optional<Pass> own_pass;  // empty for the owner
  bool is_owner() const { return key.pub == owner; }
  Id id() const { return permanent_id(key.pub); }
};

struct Grant {
  Role role = Role::client;
  Level level = Level::user;
  std::string name;
  uint16_t number = 0;
  Time days = 365;
};
std::optional<Credential> issue(const Issuer& by, const PublicKey& to, const Id& hardware, const Grant& g, Time now);

}  // namespace hopcell
