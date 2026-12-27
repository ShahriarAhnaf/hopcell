// Which parts a tower and a radio need, and what to say about the ones that are missing.
#include "hopcell/parts.h"

#include "node_util.h"

namespace hopcell {
namespace {
// What is wrong with a part, and what to do about it.
std::string trouble(Seen s, const std::string& command) {
  switch (s) {
    case Seen::silent: return "It doesn't answer. Check its wires, its power and its pins";
    case Seen::not_set_up: return "Not set up. Choose its pins under Pins and sensors, or type: device " + command;
    case Seen::not_yet: return "Not checked yet. Try again in half a minute";
    case Seen::locked: return "Not confirmed yet. Type the IC number on its label first, under Network access";
    case Seen::chosen: return "Its pins are chosen. The board can't feel whether it is really connected";
    case Seen::works: break;
  }
  return "It works";
}
}  // namespace

std::vector<Part> parts_for(bool tower, const PartsSeen& s) {
  std::vector<Part> v;
  const auto need = [&](const char* name, Seen seen, const char* command) { v.push_back({name, trouble(seen, command), true, seen}); };
  // For a part that is only good to have, what it is for comes along.
  const auto extra = [&](const char* name, Seen seen, const char* command, const char* without) {
    const bool ok = seen == Seen::works || seen == Seen::chosen;
    v.push_back({name, ok ? trouble(seen, command) : trouble(seen, command) + ". " + without, false, seen});
  };
  need("HaLow module", s.halow, "");
  need("LoRa board", s.lora, "lora <receive> <send>");
  if (tower) {
    extra("Battery meter", s.battery, "battery <pin>", "Without it, a tower on a battery can't save power when it runs low. On wall power you don't need it");
  } else {
    const char* phone = "Without it, use your phone's";
    extra("Microphone", s.mic, "mic <bit clock> <word clock> <data in>", phone);
    extra("Speaker", s.speaker, "speaker <bit clock> <word clock> <data out>", phone);
    extra("GPS", s.gps, "gps <receive> <send>", phone);
    extra("Emergency button", s.emergency, "emergency <pin>", "Without it, use the button in the app");
    extra("Battery meter", s.battery, "battery <pin>", "Without it, the app can't show how full the battery is");
  }
  // It is inside the ESP32 module, so it has no pins.
  const bool memory = s.memory == Seen::works;
  v.push_back({"Extra memory", memory ? "It works" : tower ? "This ESP32 module has none. The tower then keeps fewer messages for people who are away"
                                                         : "This ESP32 module has none. The radio then can't send or receive files", false, memory ? Seen::works : Seen::not_set_up});
  return v;
}

std::vector<std::string> change_role(const std::string& rest, bool is_tower, const PartsSeen& seen, const std::function<void(bool)>& save) {
  std::string how = rest;
  const std::string job = first_word(how);
  if ((job != "tower" && job != "radio") || (!how.empty() && how != "check" && how != "anyway"))
    return {std::string("This is a ") + (is_tower ? "tower" : "radio") + ". Use: role tower, or role radio. To only look at its parts: role tower check"};
  const bool tower = job == "tower";
  bool complete = true;
  std::vector<std::string> said;
  // The app looks for these three words, so don't change them.
  for (const Part& p : parts_for(tower, seen)) {
    if (p.needed && !p.ok()) complete = false;
    said.push_back(std::string(p.ok() ? "OK" : p.needed ? "MISSING" : "OPTIONAL") + ": " + p.name + ". " + p.about + ".");
  }
  if (how == "check") return said;
  if (!complete && how != "anyway") {
    said.push_back("Nothing changed. Add what is missing, or type: role " + job + " anyway");
    return said;
  }
  save(tower);
  return said;
}

}  // namespace hopcell
