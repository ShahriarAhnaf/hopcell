// How a radio joins a tower (specification 5.4 and 5.8).
//
//   radio                                   tower
//   hello: one-time key            ------>
//                                  <------  reply: one-time key, {tower's key, signature}
//   proof: {network key, hardware  ------>
//           ID, signature}
//     or   {access request}
//                                  <------  answer: {result, and a new network key if approved}
//
// Everything in { } is encrypted. The radio checks the tower first, so a fake tower never learns
// who is there. Both signatures cover everything sent so far, so nothing can be replayed or swapped.
#pragma once
#include "hopcell/pact.h"

namespace hopcell {

struct Session {
  Arr<32> send{};
  Arr<32> receive{};
  Arr<32> context{};
  Credential peer;
  Id tag{};  // on a tower: their hardware ID, scrambled with this network's own secret
};

struct AccessRequest {
  static constexpr size_t max_note = 80;
  PublicKey key{};
  Id hardware{};
  std::string name;
  std::string note;
  Time received = 0;
};

class RequestDesk {
 public:
  static constexpr size_t per_hour = 5;
  static constexpr size_t max_open = 64;
  static constexpr Time keep_for = 7 * 86400;

  Result submit(const AccessRequest& r, const NoticeStore& notices, Time now);
  std::vector<AccessRequest> open(Time now);
  // An admin's answer. The new key must be for the same radio that asked.
  Result approve(const Credential& c, const NoticeStore& notices, Time now);
  bool decline(const PublicKey& key);
  // Gives a waiting radio its new key, if one is ready.
  std::optional<Credential> collect(const PublicKey& key, const Id& hardware, const NoticeStore& notices, Time now);

 private:
  void expire(Time now);
  struct Ready { Credential credential; Time since; };
  std::vector<AccessRequest> open_;
  std::vector<Ready> ready_;
  std::vector<Time> recent_;
};

struct Tower {
  SigningKey key;
  Credential credential;
  HardwareSecret secret{};
  NoticeStore notices;
  RequestDesk requests;
  const Pact* pact = nullptr;  // the networks that joined this one
  Result check(const Credential& c, Time now) const { return pact ? pact->check(c, now, &notices) : notices.check(c, now); }
};

// One join attempt. Each object handles exactly one, and is then finished.
class TowerJoin {
 public:
  explicit TowerJoin(Tower& t) : tower_(t) {}
  ~TowerJoin();
  TowerJoin(const TowerJoin&) = delete;
  TowerJoin& operator=(const TowerJoin&) = delete;

  std::optional<Bytes> on_hello(const Bytes& hello);
  void through(const std::string& radio) { through_ = radio; }  // the home radio it comes through, for whoever approves it
  // `answer` is what to send back; empty if the radio proved nothing and should be ignored.
  Result on_proof(const Bytes& proof, Time now, Bytes& answer);
  const std::optional<Session>& session() const { return session_; }
  // Set if the other side's signed key was made later than `now`, so `now` must be wrong.
  std::optional<Time> made_later() const { return made_later_; }
  // The key and scrambled hardware ID of somebody whose key was refused.
  const std::optional<std::pair<PublicKey, Id>>& refused() const { return refused_; }

 private:
  Result handle(const Bytes& plain, const Arr<32>& signed_hash, Time now, bool& proven, Bytes& new_key);
  Tower& tower_;
  std::string through_;
  int step_ = 0;
  bool home_ = true;  // it says it belongs to this network
  Arr<32> transcript_{}, base_{};
  std::optional<Session> session_;
  std::optional<Time> made_later_;
  std::optional<std::pair<PublicKey, Id>> refused_;
};

struct Radio {
  PublicKey owner{};
  SigningKey key;
  HardwareId hardware{};
  std::optional<Credential> credential;  // empty until an admin approves
  std::string name;
  std::string note;
};

class RadioJoin {
 public:
  RadioJoin(const Radio& r, const NoticeStore* known = nullptr, const Pact* pact = nullptr) : radio_(r), known_(known), pact_(pact) {}
  ~RadioJoin();
  RadioJoin(const RadioJoin&) = delete;
  RadioJoin& operator=(const RadioJoin&) = delete;

  Bytes hello();
  Result on_reply(const Bytes& reply, Time now, Bytes& proof);
  Result on_answer(const Bytes& answer, Time now);
  const std::optional<Session>& session() const { return session_; }
  const std::optional<Credential>& new_key() const { return new_key_; }  // save it, then join again
  std::optional<Time> made_later() const { return made_later_; }

 private:
  const Radio& radio_;
  const NoticeStore* known_;
  const Pact* pact_;
  int step_ = 0;
  ExchangeKey once_;
  Bytes hello_;
  Arr<32> transcript_{}, base_{};
  Credential tower_;
  std::optional<Session> session_;
  std::optional<Credential> new_key_;
  std::optional<Time> made_later_;
};

}  // namespace hopcell
