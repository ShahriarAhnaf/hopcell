// Talks to a LoRa radio running MeshCore's own "KISS modem" firmware, over two wires.
#pragma once
#include <array>
#include <deque>
#include <functional>
#include <string>
#include "hopcell/bytes.h"

namespace hopcell {

struct LoraSettings {
  // MeshCore's settings for Canada and the United States.
  uint32_t khz = 910525, bandwidth_hz = 62500;
  uint8_t spreading = 7, coding = 5, power_dbm = 22;
  bool allowed() const;  // the 902 to 928 MHz band, and no more than the radio's certified power
  Bytes encode() const;
  static LoraSettings decode(const Bytes& b);  // the defaults if damaged
  uint32_t airtime_ms(size_t bytes) const;
};

// What the radio has done since it started.
struct LoraStats {
  int noise = 0, rssi = 0, snr_times_4 = 0;  // dBm; the last two are of the last packet
  uint32_t sent = 0, heard = 0, sent_ms = 0, heard_ms = 0;
  size_t waiting = 0;
};

// The LoRa board's own program, which comes inside this one. See firmware/lora/program.h.
struct BoardProgram {
  uint32_t version = 0, size = 0;
  const uint8_t* data = nullptr;
  std::array<uint8_t, 32> hash{};
};

class LoraModem {
 public:
  static constexpr size_t max_waiting = 16;
  using Write = std::function<void(const Bytes&)>;
  using Heard = std::function<void(const Bytes& packet, int snr_times_4)>;
  LoraModem(Write write, Heard heard) : write_(std::move(write)), heard_(std::move(heard)) {}
  void use(const LoraSettings& s) { settings_ = s; told_ = false; }
  void send(const Bytes& packet);
  void read(const uint8_t* data, size_t n);
  void tick(uint32_t seconds);
  int rssi() const { return rssi_; }  // of the packet being passed on, in dBm; 0 if unknown
  bool working() const { return answered_; }
  // Asking also keeps the noise measured for a minute.
  LoraStats stats() { wanted_ = true; wanted_at_ = seconds_; stats_.waiting = waiting_.size(); return stats_; }
  // Gives the board this program if it has an older one. Packets go first, so it takes a few minutes.
  void keep_updated(const BoardProgram& p) { program_ = p; }
  void hold(bool h) { held_ = h; }   // an emergency, or a low battery
  std::string board() const;         // in words; empty: nothing to say
  std::function<void(const std::string&)> on_board;
  static Bytes frame(uint8_t type, const Bytes& body);

 private:
  enum class Step : uint8_t { ask, sending, finishing, restarting, done, by_usb, failed };
  void give();
  void answer(const Bytes& f);
  void failed();
  void say(uint8_t what, const Bytes& body);
  BoardProgram program_;
  Step step_ = Step::ask;
  uint32_t board_version_ = 0, given_ = 0, given_at_ = 0, wait_until_ = 0;
  int tries_ = 0, silent_ = 0;
  bool giving_ = false, held_ = false;
  void take(const Bytes& f);
  void next();
  Write write_;
  Heard heard_;
  LoraSettings settings_;
  std::deque<Bytes> waiting_;
  Bytes in_, last_;
  bool escaped_ = false, too_long_ = false, told_ = false, answered_ = false, busy_ = false, checked_ = false;
  int rssi_ = 0;
  LoraStats stats_;
  void count(int snr);
  bool wanted_ = false;
  uint32_t wanted_at_ = 0;
  uint32_t seconds_ = 0, busy_since_ = 0, asked_ = 0, answer_at_ = 0, check_at_ = 0;
};

}  // namespace hopcell
