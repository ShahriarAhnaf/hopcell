// Whether a board has the parts for a job. One firmware is both the radio in your pocket and the tower
// on a hill, so before the board changes from one to the other, it says what it lacks.
//
// The firmware fills in PartsSeen (firmware/halow/main/main.cpp), and the app reads the lines of
// change_role() (app/lib/screens.dart, RoleSheet). To ask for one more part, add it to PartsSeen, to
// parts_for(), and to the firmware.
#pragma once
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

namespace hopcell {

enum class Seen : uint8_t {
  works,       // it answered
  silent,      // its pins are chosen, but it doesn't answer
  not_set_up,  // its pins are not chosen, or it isn't there
  chosen,      // its pins are chosen, and this kind of part has no way to answer
  not_yet,     // too early to say, just after a start
  locked,      // the HaLow module, before its label number was typed
};

struct PartsSeen {
  Seen halow = Seen::not_set_up, lora = Seen::not_set_up, battery = Seen::not_set_up, memory = Seen::not_set_up,
       gps = Seen::not_set_up, mic = Seen::not_set_up, speaker = Seen::not_set_up, emergency = Seen::not_set_up;
};

struct Part {
  std::string name, about;  // about: what is wrong and what to do, or what it is good for
  bool needed;              // the job can't be done without it
  Seen seen;
  bool ok() const { return seen == Seen::works || seen == Seen::chosen; }
};

std::vector<Part> parts_for(bool tower, const PartsSeen& seen);

// Answers "role ...": tower or radio, then nothing, "check" (only looks) or "anyway" (even without a
// part it needs). `save` keeps the new job for the next start.
std::vector<std::string> change_role(const std::string& rest, bool is_tower, const PartsSeen& seen, const std::function<void(bool tower)>& save);

}  // namespace hopcell
