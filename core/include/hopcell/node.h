// A tower and a radio, without the hardware: they take packets and typed commands in, and give
// packets and text out. The firmware connects them to HaLow, flash and USB. Tests connect them to
// each other.
#pragma once
#include <functional>
#include <map>
#include <memory>
#include "hopcell/canada.h"
#include "hopcell/join.h"

namespace hopcell {

// Must survive a power cut. put() returns false if the value was not saved.
struct Storage {
  virtual ~Storage() = default;
  virtual std::optional<Bytes> get(const char* name) = 0;
  virtual bool put(const char* name, const Bytes& value) = 0;
};

using Peer = std::string;  // whatever the network uses as an address
using Send = std::function<void(const Peer& to, const Bytes& packet)>;
using Print = std::function<void(const std::string& line)>;

enum class Packet : uint8_t { hello = 1, reply = 2, proof = 3, answer = 4, data = 5 };

// Numbers every packet, so a packet sent twice or replayed is dropped.
class Link {
 public:
  explicit Link(const Session& s) : session_(s) {}
  const Session& session() const { return session_; }
  Bytes pack(const Bytes& plain);  // empty when the numbers have run out: join again
  std::optional<Bytes> unpack(const Bytes& packet);

 private:
  Session session_;
  uint32_t sent_ = 0, received_ = 0;
};

class Node {
 public:
  Node(Storage& s, const HardwareId& hw, const canada::CertifiedRadio& r, Send send, Print print);
  virtual ~Node() = default;
  Node(const Node&) = delete;
  Node& operator=(const Node&) = delete;

  virtual bool start();  // false if saved data can't be read or written; the radio must stay off
  void command(const std::string& line);
  virtual void receive(const Peer& from, const Bytes& packet) = 0;
  virtual void tick(uint32_t seconds) = 0;  // call about once a second with seconds since start

  // True only after a person has confirmed the certification number on the radio's label.
  bool may_transmit() const { return label_ok_; }
  Time now() const { return clock_ ? clock_ + (seconds_ - clock_at_) : 0; }
  const PublicKey& key() const { return key_.pub; }

 protected:
  virtual bool run(const std::string& word, const std::string& rest) = 0;
  virtual void status() = 0;
  virtual Time earliest_time() const { return 0; }
  bool save(const char* name, const Bytes& value);
  bool started_ = false;
  Storage& storage_;
  HardwareId hardware_;
  Send send_;
  Print print_;
  SigningKey key_;
  std::optional<PublicKey> owner_;
  uint32_t seconds_ = 0;

 private:
  const canada::CertifiedRadio& radio_;
  bool label_ok_ = false;
  Time clock_ = 0;
  uint32_t clock_at_ = 0;
};

class TowerNode : public Node {
 public:
  static constexpr size_t max_joining = 8;
  static constexpr size_t max_connected = 32;
  static constexpr size_t max_notices = 256;
  static constexpr uint32_t join_timeout = 10;
  static constexpr uint32_t silent_timeout = 45;

  using Node::Node;
  bool start() override;
  void receive(const Peer& from, const Bytes& packet) override;
  void tick(uint32_t seconds) override;
  size_t connected() const { return links_.size(); }

 protected:
  bool run(const std::string& word, const std::string& rest) override;
  void status() override;
  Time earliest_time() const override { return newest_notice_; }

 private:
  struct Joining { std::unique_ptr<TowerJoin> join; uint32_t since; };
  struct Connected { Link link; uint32_t heard; };
  bool load_network();
  bool load_notices();
  bool save_notices();
  void drop_disallowed();
  std::unique_ptr<Tower> tower_;
  std::map<Peer, Joining> joining_;
  std::map<Peer, Connected> links_;
  Time newest_notice_ = 0;
};

class RadioNode : public Node {
 public:
  static constexpr uint32_t retry_every = 5;
  static constexpr uint32_t ask_again_every = 60;
  static constexpr uint32_t check_every = 10;
  static constexpr uint32_t silent_timeout = 35;

  RadioNode(Storage& s, const HardwareId& hw, const canada::CertifiedRadio& r, Peer everyone, Send send, Print print);
  bool start() override;
  void receive(const Peer& from, const Bytes& packet) override;
  void tick(uint32_t seconds) override;
  bool connected() const { return link_ != nullptr; }

 protected:
  bool run(const std::string& word, const std::string& rest) override;
  void status() override;

 private:
  void begin();
  void stop(uint32_t wait);
  Peer everyone_, tower_;
  Radio radio_;
  std::unique_ptr<RadioJoin> join_;
  std::unique_ptr<Link> link_;
  uint32_t next_ = 0, heard_ = 0, last_check_ = 0;
};

std::string to_hex(const uint8_t* p, size_t n);
std::string to_hex(const Bytes& b);
std::optional<Bytes> from_hex(const std::string& s);

}  // namespace hopcell
