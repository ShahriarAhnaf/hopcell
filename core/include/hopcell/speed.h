// Measures a HaLow link: how fast it really is, and how much gets lost. First one way, then back.
#pragma once
#include <functional>
#include <map>
#include "hopcell/bytes.h"

namespace hopcell {

class SpeedTest {
 public:
  static constexpr int packets = 200;
  static constexpr size_t size = 1000;
  static constexpr uint32_t longest = 5000;  // milliseconds of sending
  static constexpr uint32_t rest = 30;       // seconds between tests that others start with this one
  static constexpr uint32_t give_up = 20;

  std::function<void(const std::string& to, const Bytes& body)> send;
  std::function<void(const std::string& line)> done;
  std::function<bool()> allowed;             // not in an emergency, or on a low battery

  bool start(const std::string& to, const std::string& name);
  bool running() const { return step_ != Step::idle; }
  void receive(const std::string& from, const Bytes& body);
  void poll(uint32_t milliseconds);          // often: it sends a few packets each time
  static std::string words(const std::string& name, uint32_t kbit_out, int lost_out, uint32_t kbit_back, int lost_back);

 private:
  enum class Step : uint8_t { idle, sending, waiting, listening, answering };
  enum Kind : uint8_t { data = 1, end = 2, report = 3, go = 4 };
  struct Count { uint32_t run = 0; int got = 0; uint32_t first = 0, last = 0; };
  void begin_sending(uint32_t run);
  static uint32_t speed(const Count& c);
  static int lost(int got, int sent) { return sent <= 0 ? 100 : got >= sent ? 0 : (sent - got) * 100 / sent; }

  Step step_ = Step::idle;
  std::string to_, name_;
  uint32_t run_ = 0, ms_ = 0, since_ = 0, out_speed_ = 0;
  int sent_ = 0, out_lost_ = 0;
  Count in_;
  std::map<std::string, uint32_t> last_;     // when each neighbour last started one
};

}  // namespace hopcell
