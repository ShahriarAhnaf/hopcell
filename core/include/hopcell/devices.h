// What is wired to which pin. People choose this themselves, in the app or over USB.
#pragma once
#include <functional>
#include <map>
#include "hopcell/bytes.h"

namespace hopcell {

struct DeviceType {
  const char* name;      // typed in commands
  const char* title;
  const char* pins[8];   // one name for each wire, in order
  const char* option;    // an extra number, or nullptr
  int option_default;
  char bus;              // devices with the same letter can share pins that have the same name
  bool analog;
};
extern const DeviceType device_types[];
extern const size_t device_type_count;

struct Device {
  const DeviceType* type = nullptr;
  std::vector<int> pins;
  int option = 0;
};

struct Board {
  std::vector<int> pins;    // free for people to use
  std::vector<int> analog;  // the ones that can measure a voltage
};
extern const Board esp32s3_board;

class Devices {
 public:
  explicit Devices(const Board& b) : board_(b) {}
  void load(const Bytes& saved);  // anything that no longer fits is left out
  Bytes save() const;
  // "led 21", "switch 15 16 17", "battery 1 200" or "led off". Returns what is wrong, or "".
  std::string set(const std::string& line);
  const std::map<std::string, Device>& all() const { return devices_; }
  const Device* get(const char* name) const;
  std::string line(const Device& d) const;  // the same form as set() takes
  const Board& board() const { return board_; }

 private:
  Board board_;
  std::map<std::string, Device> devices_;
};

// Charge in percent, from the voltage of one cell.
int battery_percent(int millivolts, bool lithium_iron);

// Reads what a GPS prints. Gives a place, and the time, once it knows them.
struct Gps {
  bool have_place = false;
  int32_t lat = 0, lon = 0;  // millionths of a degree
  uint32_t time = 0;
  bool read(char c);         // true when something new came in
 private:
  std::string line_;
};

}  // namespace hopcell
