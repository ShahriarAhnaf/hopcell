// Small networks that joined together, and what their owners vote on (specification 5.11).
//
// Everything here is a signed paper: a request, an agreement, the end of one, a proposal, a vote,
// or the key of a tower. Every tower and radio keeps the papers and works out the result by itself,
// so no tower is in charge and none can lie about it. A paper may arrive twice, late, or in any order.
#pragma once
#include <functional>
#include <map>
#include <set>
#include <vector>
#include "hopcell/notice.h"

namespace hopcell {

struct Storage;

enum class Paper : uint8_t { ask = 1, join = 2, end = 3, proposal = 4, vote = 5, tower = 6 };

struct Agreement {
  static constexpr size_t max_name = 24;
  PublicKey asker{}, other{};
  Time at = 0;
  std::string asker_name, other_name;
  Signature first{}, second{};
  bool whole = false;                 // both have signed
  Bytes ask_body() const;
  Bytes join_body() const;
  Bytes encode() const;
};
// Ends an agreement, or refuses a request, made up to that moment.
struct Ending {
  PublicKey by{}, other{};
  Time at = 0;
  Signature sig{};
  Bytes body() const;
  Bytes encode() const;
};

enum class Matter : uint8_t { remove_tower = 1, ban_person = 2, let_back = 3, channel = 4, limits = 5, rules = 6 };

struct Rules {
  uint8_t days = 5, percent = 80, least = 50;
  bool operator==(const Rules& o) const { return days == o.days && percent == o.percent && least == o.least; }
  bool good() const { return days >= 1 && days <= 30 && percent > 50 && percent <= 100 && least >= 50 && least <= 100; }
};
struct Limits { uint8_t voice_seconds = 30, file_kb = 100, hours = 24; };

struct Proposal {
  static constexpr size_t max_reason = 60, max_members = 16;
  static constexpr size_t max_size = 1200;
  Matter matter = Matter::rules;
  PublicKey by{};
  Time at = 0;
  uint8_t a = 0, b = 0, c = 0;        // the new values, if it is about any
  Rules rules;                        // those in force when it started
  std::string reason;
  std::optional<Credential> subject;  // the tower or person
  std::vector<Id> members;            // every network that was joined when it started, in order
  Signature sig{};
  Bytes body() const;
  Bytes encode() const;
  Id id() const;
  Time ends() const { return at + rules.days * 86400u; }
  // Its owner is told, and counts for the half, but has no vote.
  std::optional<Id> outsider() const { return subject ? std::optional<Id>(subject->pass.network) : std::nullopt; }
  bool may_vote(const Id& network) const;
  size_t voters() const;
};
struct Vote {
  PublicKey by{};
  Id proposal{};
  bool yes = false;
  Time at = 0;
  Signature sig{};
  Bytes body() const;
  Bytes encode() const;
};

enum class Verdict : uint8_t { counting = 0, passed = 1, failed = 2 };
// Works out how a vote stands. `closed` is when it was settled.
Verdict count_votes(const Proposal& p, const std::vector<Vote>& votes, Time now, Time* closed = nullptr);

class Pact {
 public:
  static constexpr size_t max_networks = Proposal::max_members;
  static constexpr size_t max_agreements = 40, max_endings = 40, max_asks = 10, max_proposals = 16, max_towers = 64;
  static constexpr size_t open_each = 3;               // proposals one owner may have open
  static constexpr Time slack = 600, ask_lasts = 30 * 86400, settle = 3600, late = 86400;

  struct Case { Proposal proposal; std::vector<Vote> votes; Time learned = 0, closed = 0; Verdict outcome = Verdict::counting; };

  // `mine` is this device's own key.
  void start(const PublicKey& owner, const PublicKey& mine);
  bool load(Storage& s);
  bool save(Storage& s);                               // only if something changed
  bool started() const { return owner_.has_value(); }
  bool unsaved() const { return changed_; }

  // Takes a paper that somebody passed on. True if it was new and is kept.
  bool take(const Bytes& paper, Time now);
  void tick(Time now);                                 // settles votes and throws away what is old

  // For passing on. An ask only concerns the two networks in it.
  using Name = Arr<8>;
  std::map<Name, Bytes> papers(bool with_asks) const;
  std::vector<Bytes> between(const PublicKey& other) const;  // what a tower of `other` should have
  static Name name_of(const Bytes& paper);
  static std::optional<Agreement> agreement_of(const Bytes& paper);  // an ask or a join
  static std::optional<Ending> ending_of(const Bytes& paper);
  static std::optional<Proposal> proposal_of(const Bytes& paper);
  static bool is_ask(const Bytes& paper) { return !paper.empty() && paper[0] == uint8_t(Paper::ask); }

  // Whether this key is good here: signed by a joined network, in date, and not voted out. `own` is
  // this network's list of bans, on a tower.
  Result check(const Credential& c, Time now, const NoticeStore* own = nullptr) const;
  bool home(const Pass& p) const { return owner_ && p.network == own_; }
  bool joined() const { return networks_.size() > 1; }
  bool knows(const Id& network) const { return networks_.count(network) != 0; }
  std::optional<PublicKey> owner_of(const Id& network) const;
  // False if the two owners ended their own link, even if others still connect them.
  bool may_link(const Id& network) const;
  bool barred(const PublicKey& key) const { return barred_.count(key) != 0; }
  // For a barred radio that was erased since, on a tower that has met it before.
  uint32_t changes() const { return changes_; }        // counts up when who is joined or voted out changes
  void met(const PublicKey& key, const Id& tag);
  bool tag_barred(const Id& tag) const;

  const Limits& limits() const { return limits_; }
  const Rules& rules() const { return rules_; }
  int channel() const { return channel_; }             // 0: none was voted
  Time channel_from() const { return channel_from_; }

  const std::map<Id, PublicKey>& networks() const { return networks_; }
  std::string network_name(const Id& network) const;
  const std::map<Id, Case>& cases() const { return cases_; }
  const std::vector<Agreement>& asks() const { return asks_; }
  const std::map<PublicKey, Credential>& towers() const { return towers_; }
  const Agreement* agreement(const PublicKey& other) const;   // of this network with that one, if it holds

  // Making papers, on the radio that holds the owner's key. Empty if it can't be done now.
  Bytes ask(const SigningKey& owner, const std::string& name, const PublicKey& other, Time now) const;
  Bytes accept(const SigningKey& owner, const std::string& name, const PublicKey& asker) const;
  Bytes finish(const SigningKey& owner, const PublicKey& other, Time now) const;  // refuse or end
  Bytes vote(const SigningKey& owner, const Id& proposal, bool yes, Time now) const;
  Bytes propose(const SigningKey& owner, Proposal p, Time now) const;

  std::function<void(const Case&)> on_settled;

 private:
  using Pair = std::pair<Id, Id>;
  static Pair pair_of(const PublicKey& a, const PublicKey& b);
  bool holds(const Agreement& a) const;
  std::map<Id, PublicKey> reach(const PublicKey& from, Time before) const;
  bool take_agreement(Reader& r, bool whole, Time now);
  bool take_ending(const Bytes& paper, Time now);
  bool take_proposal(const Bytes& paper, Time now);
  bool take_vote(Reader& r, Time now);
  bool take_tower(Reader& r, Time now);
  bool in_force(const Case& c) const;
  Rules rules_at(Time t) const;
  void settle_case(Case& c, Time now);
  void work_out(Time now);
  void touch() { changed_ = dirty_ = true; }

  std::optional<PublicKey> owner_;
  Id own_{};
  PublicKey mine_{};
  std::map<Pair, Agreement> agreements_;
  std::map<Pair, Ending> endings_;
  std::vector<Agreement> asks_;
  std::map<Id, Case> cases_;
  std::map<PublicKey, Credential> towers_;
  std::map<PublicKey, Id> met_;                        // kept for barred radios only

  // Worked out from the papers.
  std::map<Id, PublicKey> networks_;
  std::set<PublicKey> barred_;
  Limits limits_;
  Rules rules_;
  int channel_ = 0;
  Time channel_from_ = 0;
  Time woke_ = 0, ticked_ = 0;                         // votes may have been missed before this
  uint32_t changes_ = 0;
  bool changed_ = false, dirty_ = true;
};

}  // namespace hopcell
