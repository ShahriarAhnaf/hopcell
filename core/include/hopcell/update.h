// Firmware updates that spread by themselves: tower to tower, and tower to radio. The network's
// owner signs each update, so nobody else can put a program on anyone's radio.
#pragma once
#include <functional>
#include <string>
#include "hopcell/crypto.h"

namespace hopcell {

struct Storage;

// A version is the date and that day's release number: 2026.12.27-1 is the first release of 27 December 2026.
// Devices send and compare it as one whole number, 2026122701, which is higher than the 1 to 8 of the first
// releases, so those still take it as an update. These two turn one into the other, and so do
// firmware/halow/CMakeLists.txt and firmwareName() in the app (link.dart).
std::string version_name(uint32_t number);          // for people to read
uint32_t version_number(const std::string& name);  // also takes a plain number. 0: not a version

// Goes at the front of an update file, and is what towers and radios offer each other.
struct Release {
  static constexpr size_t size_bytes = 106;
  static constexpr uint8_t this_board = 1;  // ESP32-S3 with a Quectel FGH100M-H
  uint8_t board = this_board;
  uint32_t version = 0, size = 0;
  Arr<32> hash{};
  Signature signature{};
  Bytes encode() const;
  static std::optional<Release> decode(const Bytes& b);
  // Not signed: for one's own device, by the person who paired with it over Bluetooth. They could
  // do the same over USB. It is never passed on.
  bool unsigned_copy() const { return signature == Signature{}; }
  bool signed_by(const PublicKey& owner) const;
  static Release make(const SigningKey& owner, uint32_t version, const Bytes& program);
};

// The part of flash that holds programs.
struct Programs {
  virtual ~Programs() = default;
  virtual Bytes read_running(uint32_t at, size_t n) = 0;
  virtual Arr<32> hash_running(uint32_t size) = 0;
  virtual bool begin(uint32_t size) = 0;  // false if it doesn't fit
  virtual bool write(uint32_t at, const Bytes& data) = 0;
  virtual Bytes read_written(uint32_t at, size_t n) = 0;
  virtual Arr<32> hash_written(uint32_t size) = 0;
  virtual bool use_written() = 0;         // run it from the next restart
};

enum class Step : uint8_t { offer = 13, ask = 14, data = 15 };  // the same numbers as in Inside

class Updater {
 public:
  using Peer = std::string;
  using SendTo = std::function<void(const Peer&, Step, const Bytes&)>;
  static constexpr size_t piece = 1024;
  static constexpr size_t max_served = 2;       // at the same time, so messages still get through
  static constexpr uint32_t quiet = 20;         // seconds before asking someone else
  static constexpr uint32_t offer_every = 300;  // seconds before offering it again to whoever is still there

  void start(Storage& storage, Programs& programs, uint32_t version, SendTo send, std::function<void(const std::string&)> print);
  bool running() const { return programs_ != nullptr; }
  uint32_t version() const { return version_; }
  void is_version(uint32_t v) { version_ = v; }  // of a program that isn't updated this way: the one in the phone app
  void greet(const Peer& p);                     // call when connected to someone
  void receive(const PublicKey& owner, const Peer& from, Step step, const Bytes& body);
  void tick(uint32_t seconds);
  // Off: a newer version is only mentioned, and accept() starts it. On is the default.
  void set_automatic(bool a);
  bool automatic() const { return automatic_; }
  bool chosen_automatic() const { return automatic_ && chosen_; }
  uint32_t available() const { return held_ ? held_->version : waiting_ ? waiting_->version : 0; }
  bool accept();
  // Of a tower that belongs to someone: it gets a new version by itself and passes it on, but runs it
  // only after its owner said yes. True while that is so.
  std::function<bool()> asks_owner;
  std::function<bool()> owned;                    // the tower belongs to someone, whether it asks or not
  const std::optional<Release>& held() const { return held_; }
  // `hash` is the start of its hash, so that the owner says yes to this one and no other.
  bool approve(const std::string& hash);
  void pause(bool p) { paused_ = p; }            // during emergencies and on a low battery
  bool ready() const { return ready_; }          // restart to finish
  int percent() const { return coming_ ? int(uint64_t(got_) * 100 / coming_->size) : 0; }

 private:
  void ask();
  void offer_to(const Peer& p);
  void fetch(const Release& r, const Peer& from);
  bool install(const Release& r);
  void take_offer(const PublicKey& owner, const Peer& from, const Bytes& body);

  Storage* storage_ = nullptr;
  Programs* programs_ = nullptr;
  uint32_t version_ = 0, seconds_ = 0;
  SendTo send_;
  std::function<void(const std::string&)> print_;
  std::optional<Release> mine_, coming_, held_;
  std::vector<Peer> met_;
  Peer source_;
  uint32_t got_ = 0, asked_ = 0, heard_ = 0, bad_until_ = 0, offered_ = 0;
  std::vector<std::pair<Peer, uint32_t>> served_;
  std::optional<Release> waiting_;                // offered, but updates aren't automatic
  Peer waiting_from_;
  bool paused_ = false, ready_ = false, automatic_ = true, chosen_ = false;
  size_t piece_ = piece;

 public:
  void set_piece(size_t n) { piece_ = n; }       // smaller over Bluetooth
};

}  // namespace hopcell
