// Signed notices: remove, ban, unban, revoke and restore (specification 5.5, 5.9 and 7).
#pragma once
#include <map>
#include "hopcell/pass.h"

namespace hopcell {

enum class Action : uint8_t {
  remove = 1,   // this key stops working; a newer key is accepted
  ban = 2,      // the radio can't come back
  unban = 3,    // owner only
  revoke = 4,   // no emergency voice or channel messages
  restore = 5,
};

struct Notice {
  static constexpr size_t max_reason = 60;
  static constexpr size_t max_size = 256 + Pass::max_size;
  Action action = Action::remove;
  Id network{};
  Id person{};    // permanent ID
  Id hardware{};  // scrambled hardware ID
  Time issued = 0;
  uint32_t number = 0;  // counts up for each signer; orders notices made in the same second
  Time until = 0;       // revoke only; 0 means until restored
  std::string reason;
  Id signer{};
  Signature sig{};
  std::optional<Pass> signer_pass;  // empty when the owner signed

  Bytes body() const;
  Bytes encode() const;
  static std::optional<Notice> decode(const Bytes& b);
};

std::optional<Notice> make_notice(const Issuer& by, Action action, const Id& person, const Id& hardware,
                                  const std::string& reason, uint32_t number, Time now, Time until = 0);

// What a tower remembers. Notices can arrive in any order, more than once, and the result is the
// same: for each radio, the newest decision wins. Replaying an old notice therefore does nothing.
// Decisions by the owner and by admins are kept apart, because an admin can't act on another admin
// or undo an owner's ban.
class NoticeStore {
 public:
  explicit NoticeStore(const PublicKey& owner, size_t max_entries = 4096) : owner_(owner), max_(max_entries) {}

  Result apply(const Notice& n, Time now);

  // Is this key good right now? Signature, dates, bans, removals, and the admin who signed it.
  Result check(const Credential& c, Time now) const;
  bool banned(const Id& id, bool is_admin = false) const;
  // For someone whose key was signed by a joined network. Here they are never an admin.
  Result refuses(const Pass& p) const;
  bool may_use_emergency_voice(const Pass& p, Time now) const;

  const PublicKey& owner() const { return owner_; }
  size_t size() const { return bans_.size() + removals_.size() + revokes_.size(); }

  // The notices still in force, for saving to flash and for sharing with other towers.
  std::vector<Bytes> current() const;

 private:
  struct Decision {
    bool set = false;
    bool on = false;
    Time issued = 0;
    uint32_t number = 0;
    Time until = 0;
    Bytes signed_form;
    bool newer_than(const Decision& o) const;
  };
  struct Entry { Decision owner, admin; };
  using Table = std::map<Id, Entry>;

  Result put(Table& t, const Id& key, bool by_owner, const Decision& d);
  bool is_removed(const Pass& p) const;
  static bool in_force(const Table& t, const Id& key, bool is_admin, Time now);

  PublicKey owner_;
  size_t max_;
  Table bans_, removals_, revokes_;
};

}  // namespace hopcell
