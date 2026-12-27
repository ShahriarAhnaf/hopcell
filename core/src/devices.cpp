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
    // The divider is how many times lower the pin is than one cell, times 100. For 4 cells in a row
    // behind a 1:5 divider, that is 500 / 4 = 125.
    {"battery", "Battery voltage (lithium-ion)", {"pin"}, "divider", 200, 0, true},
    {"battery-iron", "Battery voltage (lithium iron, LiFePO4)", {"pin"}, "divider", 200, 0, true},
    {"gps", "GPS", {"receive", "send"}, "speed", 9600, 0, false},
    {"lora", "LoRa radio (MeshCore KISS modem)", {"receive", "send"}, nullptr, 0, 0, false},
    {"bme280", "Temperature, humidity and pressure (BME280)", {"data", "clock"}, nullptr, 0, 'i', false},
    {"sht31", "Temperature and humidity (SHT31)", {"data", "clock"}, nullptr, 0, 'i', false},
    {"ina219", "Solar or battery current (INA219)", {"data", "clock"}, nullptr, 0, 'i', false},
    {"contact", "Door, motion or water sensor", {"pin"}, "message", 0, 0, false},
    {"relay1", "Relay or sensor 1", {"pin"}, nullptr, 0, 0, false},
    {"relay2", "Relay or sensor 2", {"pin"}, nullptr, 0, 0, false},
    {"relay3", "Relay or sensor 3", {"pin"}, nullptr, 0, 0, false},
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

int battery_percent(int mv, bool iron) {
  static const int ion[][2] = {{3000, 0}, {3300, 5}, {3500, 10}, {3600, 18}, {3680, 25}, {3740, 35}, {3790, 45}, {3870, 60}, {3980, 75}, {4080, 90}, {4180, 100}};
  static const int fe[][2] = {{2500, 0}, {3000, 8}, {3100, 12}, {3200, 20}, {3230, 28}, {3270, 40}, {3300, 60}, {3320, 75}, {3340, 90}, {3400, 100}};
  const auto* t = iron ? fe : ion;
  const size_t n = iron ? std::size(fe) : std::size(ion);
  if (mv <= t[0][0]) return 0;
  for (size_t i = 1; i < n; i++)
    if (mv < t[i][0]) return t[i - 1][1] + (mv - t[i - 1][0]) * (t[i][1] - t[i - 1][1]) / (t[i][0] - t[i - 1][0]);
  return 100;
}

bool Gps::read(char c) {
  if (c != '\n') {
    if (line_.size() < 100) line_ += c;
    return false;
  }
  const std::string s = line_;
  line_.clear();
  // $GPRMC or $GNRMC: time, status, latitude, N/S, longitude, E/W, speed, course, date
  const size_t star = s.find('*');
  if (s.size() < 10 || s[0] != '$' || s.substr(3, 4) != "RMC," || star == std::string::npos || star + 3 > s.size()) return false;
  uint8_t sum = 0;
  for (size_t i = 1; i < star; i++) sum = uint8_t(sum ^ s[i]);
  const auto want = from_hex(s.substr(star + 1, 2));
  if (!want || want->size() != 1 || (*want)[0] != sum) return false;
  std::vector<std::string> f{""};
  for (size_t i = 7; i < star; i++) { if (s[i] == ',') f.push_back(""); else f.back() += s[i]; }
  if (f.size() < 9 || f[1] != "A" || f[0].size() < 6 || f[8].size() != 6) return false;
  auto digits = [](const std::string& x, size_t at, size_t n) { return x.size() >= at + n ? number(x.substr(at, n)) : std::nullopt; };
  const auto h = digits(f[0], 0, 2), mi = digits(f[0], 2, 2), se = digits(f[0], 4, 2), d = digits(f[8], 0, 2), mo = digits(f[8], 2, 2), y = digits(f[8], 4, 2);
  if (!h || !mi || !se || !d || !mo || !y || *mo < 1 || *mo > 12 || *d < 1 || *d > 31) return false;
  // Days since 1970, counting years from March so that a leap day comes last.
  const int yy = int(*y) + 2000 - (*mo <= 2), mm = int(*mo) + (*mo <= 2 ? 9 : -3);
  const int days = yy * 365 + yy / 4 - yy / 100 + yy / 400 + (153 * mm + 2) / 5 + int(*d) - 1 - 719468;
  time = uint32_t(days) * 86400 + *h * 3600 + *mi * 60 + *se;
  auto place = [&](const std::string& v, size_t whole, char side, int32_t& out) {
    const size_t dot = v.find('.');
    const auto deg = digits(v, 0, whole), min = digits(v, whole, 2);
    if (dot != whole + 2 || !deg || !min) return false;
    std::string part = v.substr(dot + 1, 5);
    part.resize(5, '0');
    const auto p = number(part);
    if (!p) return false;
    const int64_t millionths = int64_t(*deg) * 1000000 + (int64_t(*min) * 100000 + *p) / 6;
    if (millionths > (whole == 2 ? 90000000 : 180000000)) return false;
    out = int32_t(side == 'S' || side == 'W' ? -millionths : millionths);
    return true;
  };
  int32_t a = 0, o = 0;
  have_place = false;  // an old place is never passed off as a new one
  if (place(f[2], 2, f[3].empty() ? ' ' : f[3][0], a) && place(f[4], 3, f[5].empty() ? ' ' : f[5][0], o)) { lat = a; lon = o; have_place = true; }
  return true;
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
