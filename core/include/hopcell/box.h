// Who owns this box, and its three connections, each a relay or a sensor.
//
// A box is a tower or a radio. It is claimed by typing its owner's key over USB, so nobody can
// claim it from a distance. From then on only its owner changes its settings. Each relay has its own
// list of people who may use it, kept here and nowhere else. The network's owner and admins have no
// say in it.
//
// Every order from a distance needs a code that the box has just made up. The code works once, for
// one person, for a few seconds, so a copied, late or changed order does nothing.
#pragma once
#include "hopcell/node.h"

namespace hopcell {

enum class Use : uint8_t { off = 0, relay = 1, sensor = 2 };
enum class RelayMode : uint8_t { on_off = 0, pulse = 1, timed = 2 };

struct KeyHolder { PublicKey key{}; std::string name; };

struct Port {
  Use use = Use::off;
  std::string name;                    // empty: "Relay 1" or "Sensor 1"
  RelayMode mode = RelayMode::on_off;
  uint32_t seconds = 1;                // for pulse and timed
  bool low = false;                    // the relay board switches on when the pin goes low
  std::string closed = "closed", opened = "opened";  // what an alert says; empty: no alert
  uint32_t gap = 1;                    // minutes between alerts, at least
  bool tell = false;                   // tell the owner each time someone uses it
  std::vector<KeyHolder> may;          // who may use the relay, or gets the sensor's alerts

  // Not saved: a relay is always off after a restart.
  bool on = false, known = false, told = false;
  uint32_t off_at = 0, told_at = 0;
  bool told_once = false;
};

// What boxes and people's radios say to each other.
enum class BoxStep : uint8_t { find = 1, here = 2, ask = 3, code = 4, order = 5, result = 6, alert = 7, heard = 8, lost = 9, recover = 10 };

// A tower's recovery code, for an owner who lost their radio. The tower gives it once, to its owner,
// and keeps only the public half of the key that it makes, so nobody can read the code out of it. A
// new radio proves that it has the code by signing. The code itself is never sent to take a tower back.
struct RecoveryCode {
  static constexpr size_t size = 20;
  static std::string make();
  static std::optional<SigningKey> key(const std::string& code);
};

class Box {
 public:
  static constexpr size_t max_ports = 3, max_may = 8, max_owners = 2, max_name = 24, max_words = 60;
  static constexpr uint32_t code_lasts = 15;          // seconds
  static constexpr size_t codes_each = 4, max_codes = 16;
  static constexpr uint32_t max_pulse = 10, max_timed = 24 * 3600;
  static constexpr uint32_t alert_lasts = 24 * 3600;
  static constexpr size_t max_alerts = 40, max_uses = 40;
  static constexpr size_t part_size = 1000, max_parts = 16;

  Box(Storage& s, const SigningKey& key, Print print) : storage_(s), key_(key), print_(std::move(print)) {}
  bool load();                         // false if what was saved is damaged: then nobody can use anything
  void begin();                        // once the callbacks below are set: turns every relay off
  void tick(uint32_t seconds);
  void poll(uint32_t milliseconds);    // often, so that a pulse has the right length

  bool claimed() const { return damaged_ || !owners_.empty(); }
  bool owned_by(const PublicKey& who) const;
  bool may_use(const PublicKey& who, size_t port) const;
  // Only for lines typed over USB.
  bool usb_command(const std::string& line);
  // `who` is nobody for a phone that is only connected to a tower. True if it was one of the box's.
  bool command(const std::string& line, const PublicKey* who);
  // Whether this may be done to a claimed box by someone who isn't its owner.
  static bool open_to_all(const std::string& line);
  std::vector<std::string> order(const std::string& line, const PublicKey& who);  // and what it answered
  bool capture(const std::string& line);   // give it everything that is printed. True: it was part of an answer

  void receive(const Id& from, const Bytes& body);
  void sensor(size_t port, bool closed);   // after removing contact bounce
  // Its name, and how its relays and sensors are set, as the orders that set them again.
  std::vector<std::string> settings() const;
  void tell_owners(const std::string& text) { alert(owners_, text, nullptr); }
  const Port& port(size_t i) const { return ports_[i]; }
  size_t alerts_waiting() const { return alerts_.size(); }

  // What it needs from the program around it.
  std::function<void(const Id& to, const Bytes& body)> send;
  std::function<void(const std::string& line)> run;          // any other command, for its owner
  std::function<void(size_t port, Use use, bool low)> on_port;
  std::function<void(size_t port, bool on)> on_relay;
  std::function<int(size_t port)> pin;                       // 0: none chosen
  std::function<void()> on_wipe;
  std::function<Time()> now;
  std::function<std::string()> own_name, health;             // health: "battery|people connected"
  std::function<std::vector<std::string>()> more;            // other lines for its owner
  uint32_t version = 0;
  bool tower = false;

 private:
  struct Code { Id who; Arr<16> code; uint32_t at; };
  struct Answered { Id who; Arr<32> order; std::vector<Bytes> parts; uint32_t at; };
  struct Alert { Id to; PublicKey key; Arr<16> salt; Bytes body; uint32_t next, until; int tries; };
  struct Used { Time at; std::string text; };
  struct Recovery { PublicKey key{}, made_by{}; };

  void say(const std::string& s) { print_(s); }
  bool save();
  void save_uses();
  void use(const std::string& text);
  std::string name_of(size_t i) const;
  std::string box_name() const;
  std::string holder(const PublicKey& who) const;
  std::optional<PublicKey> someone(const Id& id) const;
  void all_off();
  void set_relay(size_t i, bool on);
  void press(size_t i, bool on, const PublicKey& who);
  void own(std::string rest, const PublicKey& who);
  bool take_back(const KeyHolder& now_owner);
  void forget_code();
  void lost(const Id& from, Reader& r);
  void recover(const Id& from, Reader& r, const Bytes& body);
  void answer(const Id& to, const PublicKey& who, const Arr<16>& code, const Arr<32>& order, const std::string& said);
  void port_command(size_t i, std::string rest);
  void describe(const PublicKey* who);
  void alert(const std::vector<KeyHolder>& to, const std::string& text, const PublicKey* except);
  void sensor_alert(size_t i);

  Storage& storage_;
  const SigningKey& key_;
  Print print_;
  bool damaged_ = false;
  std::vector<KeyHolder> owners_;
  std::string name_;
  std::array<Port, max_ports> ports_;
  std::deque<Code> codes_, lost_;                      // lost_: for whoever says they have the recovery code
  std::optional<Recovery> recovery_;
  uint32_t lost_at_ = 0;
  std::deque<Answered> answered_;
  std::deque<Alert> alerts_;
  std::deque<Used> uses_;
  std::vector<std::string>* taking_ = nullptr;
  std::map<Id, uint32_t> found_at_;
  uint32_t seconds_ = 0, ms_ = 0, uses_saved_ = 0;
  bool uses_changed_ = false;
};

// The other side: a person's radio, giving orders to the boxes it owns or may use.
class BoxUser {
 public:
  static constexpr size_t max_kept = 16;
  enum class State : uint8_t { text = 1, done = 2, no_answer = 3, no_tower = 4, busy = 5 };
  struct Known { PublicKey key{}; std::string name; bool owner = false, tower = false; uint8_t ports = 0; uint32_t version = 0; };

  BoxUser(Storage& s, const SigningKey& key) : storage_(s), key_(key) {}
  void load();
  void tick(uint32_t seconds);
  bool find();                                    // ask every box that knows this radio to answer
  void order(const PublicKey& box, const std::string& line);
  // Only boxes that were kept may send alerts. Keep one after comparing its code with the box.
  bool keep(const PublicKey& box, bool yes);
  const std::vector<Known>& kept() const { return kept_; }
  void receive(const Id& from, const Bytes& body);

  std::function<bool(const Id& to, const Bytes& body)> send;   // false: no tower
  std::function<void(const Known&, bool kept)> on_found;
  std::function<void(const PublicKey& box, State, const std::string& text)> on_answer;
  std::function<void(const PublicKey& box, const std::string& name, const Arr<16>& id, Time at, const std::string& text)> on_alert;

 private:
  struct Order { PublicKey box; Id id; Arr<8> tag; std::string line; Arr<16> code{}; Bytes sent; std::map<uint8_t, std::string> parts; int last = -1; int tries = 0; uint32_t next = 0; bool has_code = false; std::optional<SigningKey> recovery{}; };
  void finish(size_t i, State s, const std::string& text);
  bool save();
  void push(Order& o);
  Storage& storage_;
  const SigningKey& key_;
  std::vector<Known> kept_, found_;
  std::vector<Order> orders_;
  std::deque<Arr<16>> heard_;
  Arr<8> finding_{};
  uint32_t seconds_ = 0;
};

}  // namespace hopcell
