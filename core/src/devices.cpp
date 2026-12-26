#include "hopcell/devices.h"

#include "node_util.h"

namespace hopcell {

const DeviceType device_types[] = {
    {"led", "Light (LED)", {"pin"}, nullptr, 0, 0, false},
    {"beeper", "Beeper", {"pin"}, nullptr, 0, 0, false},
    {"vibration", "Vibration motor", {"pin"}, nullptr, 0, 0, false},
    {"emergency", "Emergency button", {"pin"}, nullptr, 0, 0, false},
    {"talk", "Talk button", {"pin"}, nullptr, 0, 0, false},
    {"send", "Send button", {"pin"}, nullptr, 0, 0, false},
    {"switch", "Rotary switch", {"position 1", "position 2", "position 3", "position 4", "position 5", "position 6", "position 7", "position 8"}, nullptr, 0, 0, false},
    {"knob", "Turning knob (encoder)", {"A", "B", "press"}, nullptr, 0, 0, false},
    {"battery", "Battery voltage", {"pin"}, "divider", 200, 0, true},
    {"gps", "GPS", {"receive", "send"}, "speed", 9600, 0, false},
    {"lora", "LoRa radio (MeshCore KISS modem)", {"receive", "send"}, nullptr, 0, 0, false},
    {"bme280", "Temperature, humidity and pressure (BME280)", {"data", "clock"}, nullptr, 0, 'i', false},
    {"sht31", "Temperature and humidity (SHT31)", {"data", "clock"}, nullptr, 0, 'i', false},
    {"ina219", "Solar or battery current (INA219)", {"data", "clock"}, nullptr, 0, 'i', false},
    {"contact", "Door, motion or water sensor", {"pin"}, "message", 0, 0, false},
    {"mic", "Microphone (I2S)", {"bit clock", "word clock", "data in"}, nullptr, 0, 's', false},
    {"speaker", "Speaker amplifier (I2S)", {"bit clock", "word clock", "data out"}, nullptr, 0, 's', false},
};
const size_t device_type_count = std::size(device_types);

// Left out: 0, 3, 45, 46 (start-up), 4-6 and 10-14 (HaLow), 19, 20 (USB), 26-32 (flash),
// 33-37 (memory on some modules), 43, 44 (serial).
const Board esp32s3_board{{1, 2, 7, 8, 9, 15, 16, 17, 18, 21, 38, 39, 40, 41, 42, 47, 48}, {1, 2, 7, 8, 9}};

static const DeviceType* type_named(const std::string& name) {
  for (const auto& t : device_types) if (name == t.name) return &t;
  return nullptr;
}
static size_t wires(const DeviceType& t) {
  size_t n = 0;
  while (n < 8 && t.pins[n]) n++;
  return n;
}
static bool has(const std::vector<int>& v, int x) { return std::find(v.begin(), v.end(), x) != v.end(); }

const Device* Devices::get(const char* name) const {
  const auto d = devices_.find(name);
  return d == devices_.end() ? nullptr : &d->second;
}

std::string Devices::line(const Device& d) const {
  std::string s = d.type->name;
  for (int p : d.pins) s += " " + std::to_string(p);
  if (d.type->option) s += " " + std::to_string(d.option);
  return s;
}

std::string Devices::set(const std::string& given) {
  std::string rest = given;
  const std::string name = first_word(rest);
  const DeviceType* t = type_named(name);
  if (!t) return "There is no device called " + printable(name) + ".";
  if (rest == "off") { devices_.erase(name); return ""; }
  std::vector<int> n;
  while (!rest.empty()) {
    const auto v = number(first_word(rest));
    if (!v || *v > 1000000 || n.size() > 9) return "Pins are numbers.";
    n.push_back(int(*v));
  }
  const size_t most = wires(*t);
  const bool is_switch = name == "switch";
  Device d{t, {}, t->option_default};
  if (is_switch ? n.size() < 2 || n.size() > most : n.size() < most || n.size() > most + (t->option ? 1 : 0)) {
    std::string help = "Use: device " + name;
    for (size_t i = 0; i < most; i++) help += std::string(" <") + t->pins[i] + ">";
    return help + (t->option ? std::string(" [") + t->option + "]" : "");
  }
  if (n.size() > most) { d.option = n.back(); n.pop_back(); }
  d.pins = n;
  for (size_t i = 0; i < n.size(); i++) {
    if (!has(board_.pins, n[i])) return "Pin " + std::to_string(n[i]) + " can't be used. Free pins: " + [&] {
      std::string s;
      for (int p : board_.pins) s += (s.empty() ? "" : ", ") + std::to_string(p);
      return s;
    }() + ".";
    if (t->analog && !has(board_.analog, n[i])) return "Pin " + std::to_string(n[i]) + " can't measure a voltage. Use 1, 2, 7, 8 or 9.";
    for (size_t j = 0; j < i; j++) if (n[j] == n[i]) return "Each wire needs its own pin.";
    for (const auto& o : devices_) {
      if (o.first == name) continue;
      for (size_t j = 0; j < o.second.pins.size(); j++)
        if (o.second.pins[j] == n[i] && !(t->bus && t->bus == o.second.type->bus && std::string(t->pins[i]) == o.second.type->pins[j]))
          return "Pin " + std::to_string(n[i]) + " is already used by " + o.second.type->title + ".";
    }
    // There is one set of wires for I2C and one for sound.
    if (t->bus)
      for (const auto& o : devices_)
        if (o.first != name && o.second.type->bus == t->bus && std::string(t->pins[i]) == o.second.type->pins[i] && o.second.pins[i] != n[i])
          return std::string(o.second.type->title) + " already uses pin " + std::to_string(o.second.pins[i]) + " for " + t->pins[i] + ". They share it.";
  }
  devices_[name] = d;
  return "";
}

Bytes Devices::save() const {
  std::string s;
  for (const auto& d : devices_) s += line(d.second) + "\n";
  return Bytes(s.begin(), s.end());
}

void Devices::load(const Bytes& saved) {
  std::string s;
  for (uint8_t c : saved) {
    if (c == '\n') { set(s); s.clear(); }
    else s += char(c);
  }
}

}  // namespace hopcell
