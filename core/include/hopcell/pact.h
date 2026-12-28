// Small networks that joined together, and what their admins vote on (specification 5.11).
//
// Everything here is a signed paper: a request, an agreement, the end of one, a network's list of
// admins, a proposal, a vote, or the key of a tower. Every tower and radio keeps the papers and works out the result by itself,
// so no tower is in charge and none can lie about it. A paper may arrive twice, late, or in any order.
#pragma once
#include <functional>
#include <map>
#include <set>
#include <vector>
#include "hopcell/notice.h"

namespace hopcell {

struct Storage;

enum class Paper : uint8_t { ask = 1, join = 2, end = 3, proposal_7 = 4, vote = 5, tower = 6, admins_8 = 7, proposal_8 = 8, size = 9, advert = 10, admins = 11, proposal = 12 };
// proposal_7: of firmware 7, where only owners voted. admins_8, proposal_8: of firmware 8, which named an admin by
// only 4 bytes. Somebody could make a key with the same 4 bytes and vote with it. These three are only read from
// memory, to keep what was decided, and never taken from others.
// size: how big a tower's joined networks are, for one that comes to visit. Nobody signs it.
// advert: see advert.h. The tower signs it.

// The first part of a network's ID, and of the ID of an admin's radio.
using Short = Arr<8>;
using Seat = Arr<12>;                   // so long that nobody can find another key with the same one
Short short_of(const Id& network);
Seat seat_of(const PublicKey& admin);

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

// Who the admins of a network are, signed by its owner. Those of before stay on it, so that a vote of
// back then can still be checked.
struct Admins {
  // There is no limit on how many admins a network has. This is how many of those who no longer are one stay on it.
  static constexpr size_t former = 100;
  struct Entry { Seat seat{}; Time since = 0, until = 0; };  // until 0: still is. since == until: the owner's own radio
  PublicKey owner{};
  Time at = 0;
  std::vector<Entry> all;
  Signature sig{};
  size_t active() const;
  Bytes body() const;
  Bytes encode() const;
};

enum class Matter : uint8_t { remove_tower = 1, ban_person = 2, let_back = 3, channel = 4, limits = 5, rules = 6, merge = 7 };

struct Rules {
  uint8_t days = 5, percent = 80, least = 50;
  bool operator==(const Rules& o) const { return days == o.days && percent == o.percent && least == o.least; }
  bool good() const { return days >= 1 && days <= 30 && percent > 50 && percent <= 100 && least >= 50 && least <= 100; }
};
struct Limits { uint8_t voice_seconds = 30, file_kb = 100, hours = 24; };

struct Proposal {
  static constexpr size_t max_reason = 60, max_members = 32, max_name = 48;
  Matter matter = Matter::rules;
  PublicKey by{};                     // an admin's radio, or an owner's key
  Short home{};                       // the network they are of
  Time at = 0;
  uint8_t a = 0, b = 0, c = 0;        // the new values, if it is about any. A merge: their networks, towers and people
  Rules rules;                        // those in force when it started
  std::string reason;
  std::optional<Credential> subject;  // the tower or person
  PublicKey other{};                  // a merge: the owner of the network to join with
  std::string name;                   // and what it is called
  // Every network that was joined when it started, in order, and its admins. The owner is one more.
  struct Member { Short network{}; std::vector<Seat> admins; };
  std::vector<Member> members;
  Signature sig{};
  Bytes body() const;
  Bytes encode() const;
  Id id() const;
  Time ends() const { return at + rules.days * 86400u; }
  const Member* member(const Short& network) const;
  // The owner of the tower is told, and counts for the half, but has no vote. Nor has the person it
  // is about.
  // Somebody who is an admin of two networks counts once, because they can only vote once.
  size_t everyone() const;
  size_t voters() const;
  size_t least() const { return (everyone() * rules.least + 99) / 100; }
};
struct Vote {
  PublicKey by{};
  Id proposal{};
  bool yes = false;
  Time at = 0;
  Signature sig{};
  Short network{};                    // worked out here, not sent
  Arr<8> name{};                      // name_of() the paper, kept because there can be thousands
  static constexpr size_t size = 118;  // of the paper
  Bytes body() const;
  Bytes encode() const;
};

enum class Verdict : uint8_t { counting = 0, passed = 1, failed = 2 };
// Works out how a vote stands. `closed` is when it was settled.
Verdict count_votes(const Proposal& p, const std::vector<Vote>& votes, Time now, Time* closed = nullptr);

class Pact {
 public:
  static constexpr size_t max_networks = Proposal::max_members;
  static constexpr size_t max_agreements = 80, max_endings = 60, max_asks = 10, max_proposals = 64, max_towers = 96;
  static constexpr size_t big = 3;                     // from this many networks on, joining others needs a vote
  static constexpr size_t open_each = 3;               // proposals the admins of one network may have open
  static constexpr Time slack = 600, ask_lasts = 30 * 86400, settle = 3600, late = 86400;
  // A paper up to this size goes over HaLow in one message, a bigger one in parts. See Node::paper_packets.
  static constexpr size_t one_message = 1200;
  // No paper is bigger, so that its size fits in two bytes.
  static constexpr size_t max_paper = 48 * 1024;
  // What may be saved. Boards keep 256 KB for everything, bans, messages and the signal map included, and need room
  // for the old and the new copy. The lists of admins and the vote papers must fit in it, and votes as far as they do.
  static constexpr size_t max_saved = 48 * 1024;
  static constexpr Time arriving = 7 * 86400;          // how long a group that joined has to tell who else is in it

  using Name = Arr<8>;
  struct Tally { size_t yes = 0, no = 0, may = 0, least = 0; };  // may: how many have a vote
  // `result_only`: when memory runs short, an old decision keeps only what was decided, and `kept` says how the votes
  // were. It can't be proved to others any more, so a device that comes later has to get it from another one.
  struct Case {
    Proposal proposal;
    std::vector<Vote> votes;
    Time learned = 0, closed = 0;
    Verdict outcome = Verdict::counting;
    Name name{};                      // of the proposal's paper
    bool result_only = false;
    Tally kept;
    std::vector<Name> dropped;        // votes that aren't kept, so that nobody sends them again and again
    Tally tally() const;
  };

  // `mine` is this device's own key.
  void start(const PublicKey& owner, const PublicKey& mine);
  bool load(Storage& s);
  bool save(Storage& s);                               // only if something changed
  bool started() const { return owner_.has_value(); }
  bool unsaved() const { return changed_; }
  // The memory, not a rule, decides how many admins and votes a device can hold. A new vote is only taken
  // if everybody's answer to it fits as well, so that no vote gets stuck halfway.
  void set_room(size_t bytes) { room_ = bytes; }
  size_t room() const { return room_; }
  size_t used() const;

  // Takes a paper that somebody passed on. True if it was new and is kept.
  bool take(const Bytes& paper, Time now);
  void tick(Time now);                                 // settles votes and throws away what is old

  // For passing on. An ask only concerns the two networks in it. `papers` can leave out those that somebody has, and
  // those outside of a stretch of names, because a copy of everything may be hundreds of kilobytes.
  std::set<Name> names(bool with_asks) const;
  std::map<Name, Bytes> papers(bool with_asks, const std::set<Name>* theirs = nullptr, const Name* after = nullptr, const Name* to = nullptr) const;
  std::vector<Bytes> between(const PublicKey& other) const;  // what a tower of `other` should have
  static Name name_of(const Bytes& paper);
  static std::optional<Agreement> agreement_of(const Bytes& paper);  // an ask or a join
  static std::optional<Ending> ending_of(const Bytes& paper);
  static std::optional<Proposal> proposal_of(const Bytes& paper);
  static std::optional<Admins> admins_of(const Bytes& paper);
  static bool is_ask(const Bytes& paper) { return !paper.empty() && paper[0] == uint8_t(Paper::ask); }

  // Whether this key is good here: signed by a joined network, in date, and not voted out. `own` is
  // this network's list of bans, on a tower.
  Result check(const Credential& c, Time now, const NoticeStore* own = nullptr) const;
  // The same for a key that was checked before and is kept without its signatures. Dates are up to the caller.
  bool still_good(const Id& network, const PublicKey& key) const;
  bool home(const Pass& p) const { return owner_ && p.network == own_; }
  bool joined() const { return networks_.size() > 1; }
  bool knows(const Id& network) const { return networks_.count(network) != 0; }
  std::optional<PublicKey> owner_of(const Id& network) const;
  // False if the two owners ended their own link, even if others still connect them.
  bool may_link(const Id& network) const;
  // Whoever owns a tower can take it out. It then serves its own network only.
  void alone(bool yes) { if (yes != alone_) { alone_ = yes; changes_++; } }
  bool alone() const { return alone_; }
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

  const Admins* admins(const PublicKey& owner) const;
  // The network that this key votes for: an owner's key, or that of one of the admins of back then.
  std::optional<Short> votes_for(const Proposal& p, const PublicKey& who) const;
  bool needs_vote() const { return networks_.size() >= big; }
  // The last vote of this group on joining these two, unless they ended it since.
  const Case* merge(const PublicKey& a, const PublicKey& b) const;

  // Making papers, on the radio that holds the owner's key. Empty if it can't be done now.
  Bytes ask(const SigningKey& owner, const std::string& name, const PublicKey& other, Time now) const;
  Bytes accept(const SigningKey& owner, const std::string& name, const PublicKey& asker) const;
  Bytes finish(const SigningKey& owner, const PublicKey& other, Time now) const;  // refuse or end
  std::vector<Bytes> leave(const SigningKey& owner, Time now) const;              // ends every link of this network
  Bytes list_admins(const SigningKey& owner, std::vector<Admins::Entry> all, Time now) const;
  // By any admin of this network, with their radio's key, or by the owner with theirs.
  Bytes vote(const SigningKey& who, const Id& proposal, bool yes, Time now) const;
  Bytes propose(const SigningKey& who, Proposal p, Time now) const;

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
  bool take_admins(const Bytes& paper, Time now);
  bool may_attach(const Agreement& a, Time now) const;
  bool right_voters(const Proposal& p) const;
  std::optional<PublicKey> ever(const Short& network) const;  // whoever was joined at any time
  bool take_tower(Reader& r, Time now);
  template <class F> void each(bool with_asks, F f) const;
  size_t fixed() const;                                // the size of all lists and proposals, which are always saved
  bool over(const Case& c) const;                      // nothing about it can change any more
  bool make_room(const Bytes& paper, size_t votes);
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
  std::map<PublicKey, Admins> admins_;
  std::map<Id, Time> arrived_;                         // when each network joined, as seen here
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
  bool changed_ = false, dirty_ = true, alone_ = false;
  size_t room_ = 400 * 1024;
};

}  // namespace hopcell
