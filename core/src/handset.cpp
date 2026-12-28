// The layer between the network part (radio.cpp, tower.cpp) and the person: settings, buttons, ready-made
// messages, MeshCore over LoRa, and the phone app's frames. In order: DeviceSettings, what both kinds have;
// Handset, a person's radio; TowerPanel, a tower.
//
// To add a typed command: put it in settings_command, and if anybody may use it on a tower that belongs to
// someone, also in Box::open_to_all. The app sends the same commands, so it needs no frame of its own.
#include "hopcell/handset.h"

#include <cstdlib>

#include "node_util.h"

namespace hopcell {

static void le16(Bytes& b, uint32_t v) { b.push_back(uint8_t(v)); b.push_back(uint8_t(v >> 8)); }
static void le32(Bytes& b, uint32_t v) { le16(b, v); le16(b, v >> 16); }
static uint32_t le16(const uint8_t* p) { return uint32_t(p[0]) | uint32_t(p[1]) << 8; }
static uint32_t le32(const uint8_t* p) { return le16(p) | le16(p + 2) << 16; }
static void add(Bytes& b, const std::string& s) { b.insert(b.end(), s.begin(), s.end()); }
template <size_t N> static void add(Bytes& b, const Arr<N>& a) { b.insert(b.end(), a.begin(), a.end()); }
static void padded(Bytes& b, const std::string& s, size_t n) {
  for (size_t i = 0; i < n; i++) b.push_back(i < s.size() && i + 1 < n ? uint8_t(s[i]) : 0);
}
static std::string text_from(const Bytes& b, size_t at) { return at < b.size() ? std::string(b.begin() + long(at), b.end()) : ""; }
static std::string until_zero(const Bytes& b, size_t at, size_t most) {
  const auto end = b.begin() + long(std::min(b.size(), at + most));
  return std::string(b.begin() + long(at), std::find(b.begin() + long(at), end, 0));
}
static Arr<32> wide(const Id& id) {
  Arr<32> a{};
  std::copy(id.begin(), id.end(), a.begin());
  return a;
}
static Id narrow(const Arr<32>& a) {
  Id id;
  std::copy(a.begin(), a.begin() + 16, id.begin());
  return id;
}

// --- Settings that towers and radios both have ---

void DeviceSettings::set_readings(const std::string& text) {
  readings_ = text;
  const std::string before = "Solar or battery ";
  const size_t at = text.find(before);
  if (at == std::string::npos) return;
  const size_t volts = at + before.size(), comma = text.find(", ", volts);
  if (comma == std::string::npos) return;
  solar_volts_ = int(std::strtod(text.c_str() + volts, nullptr) * 10 + 0.5);
  solar_ma_ = int(std::strtod(text.c_str() + comma + 2, nullptr));
}

void DeviceSettings::usb_command(const std::string& line) {
  std::string rest = line;
  const std::string word = first_word(rest);
  if (box.usb_command(line)) return;
  if (word == "pin" && rest.empty()) settings_command(word, rest);  // whoever reads this is holding it
  else command(line);
}

bool DeviceSettings::box_command(const std::string& line, const PublicKey* who) {
  std::string rest = line;
  const std::string word = first_word(rest);
  if (word == "claim" || word == "wipe") { settings_print_("Only over USB, so nobody can do it from a distance."); return true; }
  if (box.command(line, who)) return true;
  if (changes(who) || Box::open_to_all(line)) return false;
  settings_print_("This is locked to its owner. Only the owner can change it.");
  return true;
}

void DeviceSettings::load_settings() {
  if (const auto d = settings_storage_.get("devices")) devices.load(*d);
  if (const auto l = settings_storage_.get("lora")) lora = LoraSettings::decode(*l);
  if (const auto p = settings_storage_.get("pin"); p && p->size() == 4) pin_code = le32(p->data());
  if (pin_code < 100000 || pin_code > 999999) {
    uint32_t r = 0;
    random_bytes(reinterpret_cast<uint8_t*>(&r), 4);
    save_pin(100000 + r % 900000);
  }
}

void DeviceSettings::save_pin(uint32_t code) {
  pin_code = code;
  Bytes b;
  le32(b, code);
  settings_storage_.put("pin", b);
}

void DeviceSettings::guessed(uint32_t new_code) {
  save_pin(new_code);
  const std::string said = "Somebody tried 3 wrong Bluetooth pairing codes, so it has a new code. Phones that were paired still work.";
  settings_print_(said);  // without the code: on a tower, anybody's phone may read this
  box.tell_owners(said);
}

bool DeviceSettings::settings_command(const std::string& word, std::string rest) {
  if (word == "device" || word == "devices") {
    if (rest.empty()) {
      settings_print_("Connected devices:");
      for (const auto& d : devices.all()) settings_print_("  " + devices.line(d.second));
      std::string names;
      for (size_t i = 0; i < device_type_count; i++) names += std::string(names.empty() ? "" : ", ") + device_types[i].name;
      settings_print_("Use: device <name> <pins>, or device <name> off. Names: " + names);
      return true;
    }
    const std::string wrong = devices.set(rest);
    if (!wrong.empty()) { settings_print_(wrong); return true; }
    settings_storage_.put("devices", devices.save());
    settings_print_("Saved.");
    if (on_devices) on_devices();
  } else if (word == "lora") {
    LoraSettings s = lora;
    if (!rest.empty()) {
      uint32_t v[5];
      bool good = true;
      for (auto& x : v) { const auto a = number(first_word(rest)); good = good && a; x = a.value_or(0); }
      if (!good || v[2] > 12 || v[3] > 8 || v[4] > 22) { settings_print_("Use: lora <kHz> <bandwidth in Hz> <spreading> <coding> <dBm>"); return true; }
      s = {v[0], v[1], uint8_t(v[2]), uint8_t(v[3]), uint8_t(v[4])};
      if (!s.allowed()) { settings_print_("Those settings are not allowed in Canada. Use 902 to 928 MHz."); return true; }
      lora = s;
      settings_storage_.put("lora", s.encode());
      if (on_lora) on_lora(s);
    }
    settings_print_("LoRa: " + std::to_string(s.khz) + " kHz, " + std::to_string(s.bandwidth_hz) + " Hz, spreading " + std::to_string(s.spreading) + ", coding " + std::to_string(s.coding) + ", " + std::to_string(s.power_dbm) + " dBm");
  } else if (word == "pin") {
    const auto p = number(rest);
    if (p && *p >= 100000 && *p <= 999999) {
      save_pin(*p);
      settings_print_("Saved. Restart to use it.");
    } else {
      // Typed in the app this would be pointless; over USB it is how people find it.
      settings_print_("Bluetooth pairing code: " + std::to_string(pin_code) + ". To change it: pin <6 digits>");
    }
  } else if (word == "code") {
    // The short code of anyone's key, to compare with what a box shows.
    const auto k = exactly<32>(from_hex(rest));
    settings_print_(k ? request_code(*k) : "Use: code <a key>");
  } else if (word == "sensors") {
    settings_print_(readings_.empty() ? "No sensors." : readings_);
  } else if (word == "quiet") {
    if (rest == "scan") {
      networks_.clear();
      surveyed_ = on_survey && on_survey();
      settings_print_(surveyed_ ? "Looking. Ask again in 15 seconds. The HaLow link may drop for a moment." : "The HaLow radio is off.");
      return true;
    }
    if (!surveyed_) { settings_print_("Use: quiet scan"); return true; }
    for (const auto& c : canada::channels) {
      int count = 0, strongest = -127;
      for (const auto& n : networks_) {
        // Half of both widths, in kHz: closer than that, they overlap.
        if (std::abs(n.second.khz - c.centre_khz) * 2 >= (n.second.width_mhz + c.width_mhz) * 1000) continue;
        count++;
        strongest = std::max(strongest, n.second.rssi);
      }
      settings_print_("quiet|" + std::to_string(c.number) + "|" + std::to_string(c.width_mhz) + "|" + std::to_string(c.centre_khz) + "|" + std::to_string(count) + "|" + (count ? std::to_string(strongest) : ""));
    }
  } else if (word == "signals") {
    static const char* const methods[] = {"", "HaLow", "LoRa", "Bluetooth"};
    static const char* const words[] = {"may not work", "weak", "good", "strong"};
    listen(newest_);
    if (heard_.empty()) settings_print_("Nothing heard yet. Try again in 15 seconds.");
    for (const auto& h : heard_)
      settings_print_(std::string("  ") + methods[int(h.first.first)] + "  " + h.first.second + (h.second.name.empty() ? "" : " " + h.second.name) + "  " + std::to_string(h.second.rssi) + " dBm" +
                      (h.second.snr_times_4 == 127 ? "" : ", " + std::to_string(h.second.snr_times_4 / 4) + " dB above noise") + "  " + words[h.second.quality(h.first.first)]);
  } else {
    return false;
  }
  return true;
}

int Heard::quality(Method m) const {
  // Rules of thumb, to be corrected by tests with real radios. LoRa works below the noise, down to
  // about -7.5 dB at MeshCore's usual speed.
  if (m == Method::lora && snr_times_4 != 127) return snr_times_4 >= 20 ? 3 : snr_times_4 >= 0 ? 2 : snr_times_4 >= -20 ? 1 : 0;
  if (!rssi) return 0;
  return rssi >= -70 ? 3 : rssi >= -85 ? 2 : rssi >= -95 ? 1 : 0;
}

void DeviceSettings::saw(Method m, const std::string& id, const std::string& name, int rssi, int snr, uint32_t now, bool tower) {
  newest_ = now;
  if (heard_.size() >= 40 && !heard_.count({m, id})) {
    const auto oldest = std::min_element(heard_.begin(), heard_.end(), [](const auto& a, const auto& b) { return a.second.at < b.second.at; });
    heard_.erase(oldest);
  }
  Heard& h = heard_[{m, id}];
  if (!name.empty()) h.name = name;
  h.rssi = std::max(-127, std::min(0, rssi));
  h.snr_times_4 = std::max(-127, std::min(127, snr));
  h.at = now;
  h.tower = tower;
  if (m == Method::lora && tower) tower_heard_ = true;
}

void DeviceSettings::saw_lora(const Bytes& packet, int rssi, int snr, uint32_t now) {
  const auto s = Mesh::sender_of(packet);
  if (s) saw(Method::lora, to_hex(&s->id, 1), printable(s->name), rssi, snr, now, s->tower);
}

DeviceSettings::Meter DeviceSettings::meter(bool linked, uint32_t now) const {
  Meter best;
  if (linked) {
    best.bars = 1;  // connected, even if the strength isn't known
    const auto h = heard_.find({Method::halow, "linked"});
    if (h != heard_.end() && h->second.rssi && now - h->second.at < 30) {
      best.rssi = h->second.rssi;
      best.bars = best.rssi >= -65 ? 5 : best.rssi >= -75 ? 4 : best.rssi >= -85 ? 3 : best.rssi >= -92 ? 2 : 1;
    }
    return best;
  }
  now = std::max(now, newest_);  // it can hear one just before the clock's next tick
  auto counts = [&](const auto& h) { return h.first.first == Method::lora && h.second.tower && h.second.snr_times_4 != 127 && now - h.second.at <= 1800; };
  uint32_t last = 1800;  // how long ago it last heard any
  for (const auto& h : heard_) if (counts(h)) last = std::min(last, now - h.second.at);
  for (const auto& h : heard_) {
    if (!counts(h) || now - h.second.at > last + 120) continue;
    const int snr = h.second.snr_times_4 / 4, bars = snr >= 8 ? 5 : snr >= 4 ? 4 : snr >= 0 ? 3 : snr >= -4 ? 2 : 1;
    if (bars > best.bars) best = {Method::lora, bars, h.second.rssi};
  }
  return best;
}

void DeviceSettings::listen(uint32_t now) {
  // Not more often: it takes airtime, and repeaters limit how often they answer.
  if (listened_ && now - listened_ < 20) return;
  listened_ = now ? now : 1;
  if (on_listen) on_listen();
}

std::vector<Bytes> DeviceSettings::signals(uint32_t now) {
  listen(now);
  std::vector<Bytes> out;
  for (auto h = heard_.begin(); h != heard_.end();) {
    if (now - h->second.at > 1800) { h = heard_.erase(h); continue; }
    if (now - h->second.at > 600) { ++h; continue; }
    Bytes b{0xDA, uint8_t(h->first.first), uint8_t(h->second.quality(h->first.first)), uint8_t(int8_t(h->second.rssi)), uint8_t(int8_t(h->second.snr_times_4))};
    le16(b, now - h->second.at);
    add(b, h->first.second);
    b.push_back(0);
    add(b, h->second.name.substr(0, 40));
    out.push_back(b);
    ++h;
  }
  return out;
}

// A long line goes in parts: 0xDC for each one that has more after it, and 0xD1 for the last.
std::vector<Bytes> DeviceSettings::line_frames(const std::string& line) {
  std::vector<Bytes> out;
  size_t at = 0;
  do {
    const size_t n = std::min(line.size() - at, Handset::max_frame - 1);
    Bytes b{uint8_t(at + n < line.size() ? 0xDC : 0xD1)};
    add(b, line.substr(at, n));
    out.push_back(b);
    at += n;
  } while (at < line.size());
  return out;
}

// The same in the other direction: 0xCB for a part, then 0xC1.
void DeviceSettings::part_of_line(const Bytes& f) {
  if (typed_.size() < 4096) typed_ += text_from(f, 1);
}
std::string DeviceSettings::whole_line(const Bytes& f) {
  std::string s;
  s.swap(typed_);
  return s + text_from(f, 1);
}

std::vector<Bytes> DeviceSettings::describe_devices() const {
  std::vector<Bytes> out;
  for (size_t i = 0; i < device_type_count; i++) {
    const auto& t = device_types[i];
    const Device* d = devices.get(t.name);
    std::string s = std::string(t.name) + "|" + t.title + "|";
    for (size_t p = 0; p < 8 && t.pins[p]; p++) s += (p ? "," : "") + std::string(t.pins[p]);
    s += std::string("|") + (t.option ? t.option : "") + "|" + (d ? devices.line(*d) : "");
    Bytes b{0xD8, 0};
    add(b, s);
    out.push_back(b);
  }
  std::string s;
  for (int p : devices.board().pins) s += (s.empty() ? "" : ",") + std::to_string(p);
  Bytes b{0xD8, 0xFF};
  add(b, s);
  out.push_back(b);
  return out;
}

Handset::Handset(Storage& s, RadioNode& node, const Board& board, Print print)
    : DeviceSettings(s, node.signing_key(), board, print),
      mesh(s, node.signing_key(), [this](const Bytes& b) { if (!lora_send || !lora_send(b)) node_.send_mesh(b); }, [&node] { return node.now(); }),
      boxes(s, node.signing_key()),
      storage_(s), node_(node), print_(std::move(print)) {}

void Handset::start() {
  mesh.load();
  load_settings();
  box.load();
  boxes.load();
  box.version = node_.updater().version();
  box.now = [this] { return node_.now(); };
  box.own_name = [this] { return node_.name(); };
  box.health = [this] { return std::to_string(millivolts_) + "|0"; };
  box.run = [this](const std::string& line) { do_command(line); };
  box.send = [this](const Id& to, const Bytes& b) { node_.send_box(to, b); };
  boxes.send = [this](const Id& to, const Bytes& b) { return node_.send_box(to, b); };
  node_.on_box = [this](const Id& from, const Bytes& b) { box.receive(from, b); boxes.receive(from, b); };
  boxes.on_found = [this](const BoxUser::Known& k, bool kept) { known_box(k, kept); };
  boxes.on_answer = [this](const PublicKey& b, BoxUser::State s, const std::string& text) { answer_from_box(b, s, text); };
  boxes.on_alert = [this](const PublicKey& b, const std::string& name, const Arr<16>& id, Time at, const std::string& text) {
    print_("[" + name + "] " + text);
    if (on_signal) on_signal(Signal::message, 0);
    Bytes f{0xE5};
    f.insert(f.end(), b.begin(), b.begin() + 6);
    add(f, id);
    le32(f, at);
    f.push_back(uint8_t(name.size()));
    add(f, name);
    add(f, text.substr(0, max_frame - f.size()));
    if (box_alerts_.size() >= 40) box_alerts_.pop_front();
    box_alerts_.push_back({id, f});
    if (hopcell_app_) frame(f);
  };
  node_.on_note = [this](const BoardNote& x) {
    Bytes f{0xE6, 4};
    add(f, x.id);
    le32(f, x.at);
    le32(f, x.until);
    f.push_back(x.mine);
    f.push_back(uint8_t(x.name.size()));
    add(f, x.name);
    add(f, x.text);
    if (f.size() <= max_frame) frame(f);
  };
  node_.on_board = [this](BoardAnswer a) { frame({0xE6, 5, uint8_t(a)}); };
  // The signal map goes through as it is. Only the squares have to be cut smaller for Bluetooth.
  node_.on_map = [this](const Bytes& step) {
    constexpr size_t most = (max_frame - 3) / Square::size * Square::size;
    if (step[0] != uint8_t(MapStep::here)) {
      Bytes f{0xE7};
      f.insert(f.end(), step.begin(), step.end());
      if (f.size() <= max_frame) frame(f);
      return;
    }
    for (size_t i = 2; i < step.size(); i += most) {
      Bytes f{0xE7, step[0], step[1]};
      f.insert(f.end(), step.begin() + std::ptrdiff_t(i), step.begin() + std::ptrdiff_t(std::min(step.size(), i + most)));
      frame(f);
    }
  };
  mesh.on_trace = [this](const Bytes& b, const Bytes& snrs, int snr) {
    Bytes f{0x89, 0, uint8_t(b.size() - 9), b[8]};
    f.insert(f.end(), b.begin(), b.begin() + 8);
    f.insert(f.end(), b.begin() + 9, b.end());
    f.insert(f.end(), snrs.begin(), snrs.end());
    f.push_back(uint8_t(int8_t(snr)));
    if (f.size() <= max_frame) frame(f);
  };
  mesh.on_control = [this](const Bytes& b, uint8_t path_len, int snr) {
    Bytes f{0x8E, uint8_t(int8_t(snr)), uint8_t(int8_t(lora_stats ? lora_stats().rssi : 0)), path_len};
    f.insert(f.end(), b.begin(), b.end());
    if (f.size() <= max_frame) frame(f);
  };
  mesh.on_answer = [this](uint32_t tag, const Bytes& b) {
    Bytes f{0x8C, 0};
    le32(f, tag);
    f.insert(f.end(), b.begin(), b.begin() + long(std::min(b.size(), max_frame - f.size())));
    frame(f);
  };
  mesh.on_ways = [this](const PublicKey& to, uint8_t out_len, const Bytes& out, uint8_t in_len, const Bytes& in) {
    Bytes f{0x8D, 0};
    f.insert(f.end(), to.begin(), to.begin() + 6);
    f.push_back(out_len);
    f.insert(f.end(), out.begin(), out.end());
    f.push_back(in_len);
    f.insert(f.end(), in.begin(), in.end());
    if (f.size() <= max_frame) frame(f);
  };
  if (const auto g = storage_.get("slots"); g && g->size() == sizeof(slots_)) {
    Reader r(*g);
    for (auto& s : slots_) s = r.arr<16>();
  }
  ready_.resize(max_ready);
  if (const auto m = storage_.get("ready")) {
    Reader r(*m);
    for (auto& x : ready_) {
      ReadyMessage y;
      y.to.type = Place::Type(std::min<uint8_t>(r.u8(), 5));
      y.to.key = r.arr<32>();
      y.to.name = r.text(32);
      y.text = r.text(hopcell::max_text);
      if (r.ok()) x = y;
    }
  }
  if (const auto s = storage_.get("share")) share_ = s->size() == 1 && (*s)[0];
  if (const auto t = storage_.get("talk")) {
    Reader r(*t);
    Place p;
    p.type = Place::Type(r.u8());
    p.key = r.arr<32>();
    p.name = r.text(32);
    if (r.done() && p.type >= Place::everyone && p.type <= Place::group) talk_ = p;
  }
  load_admins();
  node_.hold_voice(true);
  mesh.on_contact = [this](const MeshContact& c, bool is_new) {
    if (is_new) contact_frame(0x8A, c);
    else { Bytes b{0x80}; add(b, c.key); frame(b); }
  };
  mesh.on_text = [this](const MeshContact& c, uint32_t stamp, const std::string& text, Mesh::Heard h) {
    print_("[MeshCore] " + printable(c.name) + ": " + printable(text));
    // The same words that an admin's call for help gets over HaLow.
    const bool emergency = node_.level() == Level::admin && text.rfind("EMERGENCY. ", 0) == 0;
    if (on_signal) on_signal(emergency ? Signal::emergency : Signal::message, 0);
    text_for_app(c.key, stamp, (emergency ? "*** " : "") + text, h);
  };
  mesh.on_channel = [this](size_t i, uint32_t stamp, const std::string& text, Mesh::Heard h) {
    print_("[MeshCore " + printable(mesh.channel(i).name) + "] " + printable(text));
    if (on_signal) on_signal(Signal::message, 0);
    channel_for_app(uint8_t(i), stamp, text, h);
  };
  mesh.others = [this](uint8_t first) {
    std::vector<MeshContact> all;
    for (const Admin& a : admins_) {
      if (a.key[0] != first || !node_.pact().still_good(a.network, a.key)) continue;
      MeshContact c;
      c.key = a.key;
      c.name = a.name;
      all.push_back(c);
    }
    return all;
  };
  mesh.on_ack = [this](uint32_t ack) {
    const auto call = std::find_if(calls_.begin(), calls_.end(), [&](const Call& c) { return std::count(c.acks.begin(), c.acks.end(), ack) > 0; });
    if (call != calls_.end()) {
      print_("Your call for help reached " + printable(call->name) + " over LoRa.");
      calls_.erase(call);
      if (on_signal) on_signal(Signal::sent, 0);
      return;
    }
    const auto e = std::find_if(expected_.begin(), expected_.end(), [&](const Expected& x) { return x.ack == ack; });
    if (e == expected_.end()) return;
    Bytes b{0x82};
    le32(b, ack);
    le32(b, (seconds_ - e->since) * 1000);
    expected_.erase(e);
    print_("Delivered over MeshCore.");
    frame(b);
  };
  node_.on_mesh = [this](const Bytes& b) {
    if (packets_) print_("packet " + to_hex(b));
    mesh.receive(b);
  };
  node_.on_app_update = [this](const Bytes& b) {
    Bytes f{0xCA};
    f.insert(f.end(), b.begin(), b.end());
    frame(f);
  };
  node_.on_key = [this](const Credential& c) { remember_admin(c); };
  node_.on_person = [this](const Id& id) {
    if (!met_.count(id)) met_[id] = node_.now();
    const auto p = node_.people().find(id);
    if (p == node_.people().end()) return;
    Bytes b{0x80};
    add(b, p->second.pass.key);
    frame(b);
  };
  node_.on_progress = [this](const MessageId& id, Progress p) {
    if (on_signal && (p == Progress::sent || p == Progress::held)) on_signal(Signal::sent, 0);
    if (on_signal && p == Progress::failed) on_signal(Signal::failed, 0);
    Bytes b{0xD4};
    add(b, id);
    b.push_back(uint8_t(p));
    if (hopcell_app_) frame(b);
    if (p != Progress::delivered) return;
    const auto e = std::find_if(expected_.begin(), expected_.end(), [&](const Expected& x) { return x.id == id; });
    if (e == expected_.end()) return;
    Bytes c{0x82};
    le32(c, e->ack);
    le32(c, (seconds_ - e->since) * 1000);
    expected_.erase(e);
    frame(c);
  };
  node_.on_incoming = [this](const Incoming& i) {
    const Mesh::Heard through{0, i.hops};
    const bool heard = on_sound && (i.kind == Kind::voice || i.kind == Kind::live) && on_sound(i);
    if (on_signal && i.kind != Kind::live) on_signal(i.emergency ? Signal::emergency : Signal::message, 0);
    if (i.kind == Kind::text) {
      const std::string say = (i.emergency ? "*** " : "") + i.text;
      if (i.where.empty()) text_for_app(i.from.key, i.sent, say, through);
      else {
        const int slot = i.to == to_everyone ? public_channel : slot_of(i.to);
        if (slot >= 0) channel_for_app(uint8_t(slot), i.sent, i.from.name + ": " + say, through);
      }
    } else if (i.kind == Kind::file) {
      if (files_.size() >= max_held) files_.pop_front();  // its sender is never told that it arrived
      files_.push_back({i.id, i.from.id(), i.from.key, i.where.empty(), i.to, i.sent, i.text, i.sound, i.hops});
      if (hopcell_app_) offer(files_.back());
      else text_for_app(i.from.key, i.sent, "File: " + i.text + ". Use the HopCell app to get it.", through);
    } else if (i.kind == Kind::voice) {
      keep_voice(i, heard);
    } else if (hopcell_app_) {
      voice_for_app(i);
    }
  };
}

static constexpr uint32_t announce_every = 12 * 3600;

void Handset::tick(uint32_t seconds) {
  seconds_ = seconds;
  mesh.tick(seconds);
  while (!expected_.empty() && seconds_ - expected_.front().since > 24 * 3600) expected_.pop_front();
  if (hopcell_app_ && (tower_heard_ || seconds_ - last_status_ >= 5)) status_for_app();
  next_voice();
  if (save_admins_at_ && seconds_ >= save_admins_at_) save_admins();
  call_again_over_lora();
  announce();
  box.tick(seconds);
  boxes.tick(seconds);
}

// Tells MeshCore this radio's name, never its place, so that it shows up in people's contacts.
void Handset::announce() {
  if (node_.name().empty() || (!node_.connected() && !lora_ready())) return;
  if (!announce_at_) {  // not all at once when a tower comes back
    uint8_t wait;
    random_bytes(&wait, 1);
    announce_at_ = seconds_ + 10 + wait % 60;
  }
  if (seconds_ < announce_at_) return;
  const Bytes a = advert(true);
  if (!lora_send || !lora_send(a)) node_.send_mesh(a);
  announce_at_ = seconds_ + announce_every;
}

Bytes Handset::advert(bool flood) const { return mesh.advert(node_.name(), flood, share_ ? lat_ : 0, share_ ? lon_ : 0); }

// --- Ready-made messages and buttons ---

std::optional<Place> Handset::find(const std::string& name) {
  std::vector<Place> found;
  if (same_name(name, "public")) return Place{Place::everyone, {}, "Public"};
  for (const auto& p : node_.people()) if (same_name(p.second.pass.name, name)) found.push_back({Place::person, p.second.pass.key, p.second.pass.name});
  for (const auto& g : node_.groups()) if (same_name(g.name, name)) found.push_back({Place::group, wide(g.id()), g.name});
  if (found.empty()) {
    const bool marked = name.size() > 5 && same_name(name.substr(0, 5), "mesh ");  // "mesh Public"
    const std::string n = marked ? name.substr(5) : name;
    for (size_t i = 0; i < Mesh::max_channels; i++) {
      const auto& c = mesh.channel(i);
      if (!c.name.empty() && same_name(c.name, n)) found.push_back({Place::mesh_channel, wide(c.secret), c.name});
    }
    for (const auto& c : mesh.contacts()) if (same_name(c.name, n)) found.push_back({Place::mesh_person, c.key, c.name});
  }
  if (found.size() == 1) return found[0];
  print_(found.empty() ? "Nobody and no channel has that name." : "More than one has that name.");
  return std::nullopt;
}

void Handset::save_ready() {
  Writer w;
  for (const auto& m : ready_) {
    w.u8(m.to.type);
    w.arr(m.to.key);
    w.text(m.to.name.substr(0, 32));
    w.text(m.text);
  }
  storage_.put("ready", w.out);
}

bool Handset::send_to(const Place& to, const std::string& text) {
  switch (to.type) {
    case Place::everyone: return node_.send_text(to_everyone, text).has_value();
    case Place::person: return node_.send_text(permanent_id(to.key), text).has_value();
    case Place::group: return node_.send_text(narrow(to.key), text).has_value();
    case Place::mesh_person: {
      const auto s = mesh.send_text(to.key, text, node_.now());
      if (s) expected_.push_back({s->ack, {}, seconds_});
      return s.has_value();
    }
    case Place::mesh_channel:
      for (size_t i = 0; i < Mesh::max_channels; i++)
        if (!mesh.channel(i).name.empty() && wide(mesh.channel(i).secret) == to.key) return mesh.send_channel(i, node_.name(), text, node_.now());
      return false;
    default: return false;
  }
}

void Handset::turned_to(size_t position) {
  if (position >= max_ready || position == selected_) return;
  selected_ = position;
  if (on_signal) on_signal(Signal::selected, int(position) + 1);
}

void Handset::turned_by(int steps) {
  // Goes round the messages that have something in them.
  for (int n = std::abs(steps); n > 0; n--)
    for (size_t i = 0; i < max_ready; i++) {
      selected_ = (selected_ + (steps > 0 ? 1 : max_ready - 1)) % max_ready;
      if (ready_[selected_].to.type != Place::none) break;
    }
  if (on_signal) on_signal(Signal::selected, int(selected_) + 1);
}

void Handset::send_selected() {
  const auto& m = ready_[selected_];
  const bool good = m.to.type != Place::none && send_to(m.to, m.text);
  print_(good ? "Message " + std::to_string(selected_ + 1) + " is going to " + printable(m.to.name) + "." : "Message " + std::to_string(selected_ + 1) + " was not sent.");
  if (!good && on_signal) on_signal(Signal::failed, 0);
}

void Handset::recorded(const Bytes& sound, uint8_t seconds, bool emergency) {
  const Id to = emergency || talk_.type == Place::everyone ? to_everyone : talk_.type == Place::person ? permanent_id(talk_.key) : narrow(talk_.key);
  const bool good = node_.send_voice(to, Codec::opus, seconds, sound, emergency ? Range::cluster : Range::local, emergency).has_value();
  if (!good) {
    const int most = node_.pact().limits().voice_seconds;
    print_("Not sent. " + std::string(!emergency && seconds > most ? "The joined networks agreed on " + std::to_string(most) + " seconds at most." : node_.connected() ? "Wait for the last one to finish." : "NO TOWER."));
    if (on_signal) on_signal(Signal::failed, 0);
  }
}

void Handset::contact_closed() {
  const Device* d = devices.get("contact");
  if (!d || d->option < 1 || d->option > int(max_ready)) return;
  const auto& m = ready_[size_t(d->option) - 1];
  if (m.to.type != Place::none) send_to(m.to, m.text);
}

static std::string degrees(int32_t v) {
  char b[24];
  std::snprintf(b, sizeof b, "%s%d.%05d", v < 0 ? "-" : "", int(std::abs(v) / 1000000), int(std::abs(v) % 1000000 / 10));
  return b;
}

// The place for an emergency, and how old it is. Empty: GPS has never found one.
std::string Handset::last_fix() const {
  if (!fix_.known) return "";
  const uint32_t age = seconds_ - fix_.at, m = age / 60;
  const std::string ago = m < 1 ? "under 1 min" : m < 120 ? std::to_string(m) + " min" : m < 48 * 60 ? std::to_string(m / 60) + " h" : std::to_string(m / 1440) + " days";
  const std::string exact = fix_.metres ? ", within " + std::to_string(fix_.metres) + " m" : "";
  return (age < fix_lasts ? degrees(fix_.lat) + ", " + degrees(fix_.lon) + exact : std::string(RadioNode::no_place)) + ". Last GPS lock: " + ago + " ago";
}

void Handset::measured_by_phone(int32_t lat, int32_t lon, uint32_t metres, uint32_t seconds_ago) {
  if (devices.get("gps")) return;  // its own is better: it is where the radio is
  fix_ = {lat, lon, seconds_ - seconds_ago, true, std::max<uint32_t>(1, std::min<uint32_t>(metres, 9999))};
  phone_fix_ = true;
}

void Handset::emergency_held() {
  command("emergency");
  if (on_signal) on_signal(Signal::sent, 0);
}

// --- Calling for help over LoRa ---
//
// The network's own message needs a tower. This one also goes over LoRa, as an ordinary private
// MeshCore message to each admin, so it can get through where there is none.
//
// It goes to every admin of the network and of those joined with it, however many. What that asks for:
// - MeshCore has no message to a group of keys. A channel would do, but anyone with its secret could read where
//   somebody in trouble is. So it is one message each, in rounds: everyone gets a first one before anyone
//   gets a second. The admins of the person's own network come first in each round.
// - The radio must know their keys. Towers tell about everyone they have met, and the radio saves the admins.
//   The signed list of admins (Pact) can't be used for that: it has only a part of each key.

void Handset::remember_admin(const Credential& c) {
  const auto old = std::find_if(admins_.begin(), admins_.end(), [&](const Admin& x) { return x.key == c.pass.key; });
  const bool admin = c.pass.level == Level::admin;
  if (old == admins_.end() ? !admin : c.pass.issued < old->issued) return;  // nothing to do with it, or older news
  if (admin) {
    const Admin a{c.pass.key, c.pass.name, c.pass.network, c.pass.issued, c.pass.expires};
    if (old == admins_.end()) admins_.push_back(a);
    else if (old->issued == a.issued && old->expires == a.expires && old->name == a.name && old->network == a.network) return;
    else *old = a;
  } else {
    admins_.erase(old);
  }
  // The first one is saved at once, as the radio may be switched off any moment. Those that come right after it are
  // written together: the flash wears out if it's written for each of hundreds.
  if (save_admins_at_) return;
  if (!admins_saved_ || seconds_ - *admins_saved_ >= save_admins_after) save_admins();
  else save_admins_at_ = seconds_ + save_admins_after;
}

// Starts with 0xFFFF. Up to 2026.12.27-1 there were at most 8 whole keys instead, each with its length in front,
// which is never that long. They are still read.
void Handset::load_admins() {
  const auto b = storage_.get("admins");
  if (!b) return;
  Reader r(*b);
  if (b->size() >= 2 && (*b)[0] == 0xFF && (*b)[1] == 0xFF) {
    r.u16();
    while (r.ok() && !r.done()) {
      Admin a;
      a.key = r.arr<32>();
      a.name = r.text(Pass::max_name);
      a.network = r.arr<16>();
      a.issued = r.u32();
      a.expires = r.u32();
      if (r.ok()) admins_.push_back(a);
    }
  } else {
    while (r.ok() && !r.done())
      if (const auto c = Credential::decode(r.blob(Credential::max_size)); r.ok() && c) remember_admin(*c);
  }
}

void Handset::save_admins() {
  save_admins_at_ = 0;
  admins_saved_ = seconds_;
  // Those whose key ran out long ago only take up room.
  const Time now = node_.now();
  if (now) admins_.erase(std::remove_if(admins_.begin(), admins_.end(), [&](const Admin& a) { return a.expires < now && now - a.expires > 30 * 86400; }), admins_.end());
  Writer w;
  w.u16(0xFFFF);
  for (const Admin& a : admins_) {
    w.arr(a.key);
    w.text(a.name);
    w.arr(a.network);
    w.u32(a.issued);
    w.u32(a.expires);
  }
  if (!storage_.put("admins", w.out)) print_("NOT SAVED: whom to call for help over LoRa. The memory may be full or damaged.");
}

void Handset::call_over_lora(const std::string& place) {
  if (!node_.owner()) return;
  // Pressed again before everyone was called: those who weren't yet come first, or they never would be.
  std::set<PublicKey> left;
  for (const Call& c : calls_) if (!c.tries) left.insert(c.key);
  calls_.clear();
  for (const Admin& a : admins_) {
    // Without a clock, its own dates are the best guess, as everywhere on the radio.
    if (a.key == node_.key() || std::max(node_.now(), a.issued) >= a.expires || !node_.pact().still_good(a.network, a.key)) continue;
    Call c;
    c.key = a.key;
    c.name = a.name;
    calls_.push_back(c);
  }
  const Id home = network_id(*node_.owner());
  std::set<PublicKey> own;
  for (const Admin& a : admins_) if (a.network == home) own.insert(a.key);
  std::stable_sort(calls_.begin(), calls_.end(), [&](const Call& a, const Call& b) {
    return std::make_pair(left.count(a.key), own.count(a.key)) > std::make_pair(left.count(b.key), own.count(b.key));
  });
  help_ = RadioNode::help_text(node_.name(), place);
  // Each gets its own stamp. A MeshCore receipt is worked out from the words, the stamp and the sender, not from who
  // got it: with the same stamp, the first answer would count for somebody else, who then isn't called any more.
  help_stamp_ = std::max(help_stamp_, node_.now() ? node_.now() : seconds_ + 1);
  for (Call& c : calls_) c.stamp = help_stamp_++;
  help_since_ = seconds_;
  calls_made_ = 0;
  hello_ = 0xFF;
  if (lora_ready() && !calls_.empty()) print_("Calling for help over LoRa too: " + std::to_string(calls_.size()) + (calls_.size() == 1 ? " admin." : " admins."));
}

void Handset::call_again_over_lora() {
  if (calls_.empty() || (last_call_ && seconds_ - last_call_ < (calls_made_ < first_calls ? call_gap : call_gap_many))) return;
  if (!lora_ready() && !node_.connected()) {  // nothing to send it with. The tries are kept for later
    if (seconds_ - help_since_ > 24 * 3600) calls_.clear();
    return;
  }
  // The one with the fewest tries, of those whose turn it is.
  auto c = calls_.end();
  for (auto x = calls_.begin(); x != calls_.end(); ++x)
    if (seconds_ >= x->next && (c == calls_.end() || x->tries < c->tries)) c = x;
  if (c == calls_.end()) return;
  last_call_ = seconds_;
  if (c->tries >= call_tries) {
    print_("No answer over LoRa from " + printable(c->name) + ".");
    calls_.erase(c);
    return;
  }
  // Their radio can only read it if it knows who we are. The place isn't in this: anyone can read it.
  if ((c->tries == 0 || c->tries == 2) && c->tries != hello_) {
    hello_ = c->tries;
    mesh.advert_now(node_.name());
    announce_at_ = seconds_ + announce_every;
  }
  MeshContact to;
  MeshContact* known = mesh.find(c->key.data(), 32);
  // The way there may have changed: from the third try on, it goes every way.
  if (known && c->tries >= 2) { known->path_len = MeshContact::no_path; known->path.clear(); }
  if (known) to = *known;
  to.key = c->key;
  if (const auto s = mesh.send_text(to, help_, c->stamp, c->tries)) c->acks.push_back(s->ack);
  c->tries++;
  calls_made_++;
  c->next = seconds_ + call_again;
}

// --- Commands ---

// Whoever is paired with this radio, or holds it, speaks for it.
void Handset::command(const std::string& line) {
  if (!box_command(line, &node_.key())) do_command(line);
}

void Handset::do_command(const std::string& line) {
  std::string rest = line;
  const std::string word = first_word(rest);
  if (word == "emergency" && rest.empty() && fix_.known) return do_command("emergency " + last_fix());
  if (word == "emergency" && rest != "open" && rest != "close") call_over_lora(rest);
  if (settings_command(word, rest)) {
    return;
  } else if (word == "message" || word == "messages") {
    const std::string n = first_word(rest);
    if (n.empty()) {
      for (size_t i = 0; i < max_ready; i++)
        if (ready_[i].to.type != Place::none) print_("  " + std::to_string(i + 1) + "  " + printable(ready_[i].to.name) + ": " + printable(ready_[i].text) + (i == selected_ ? "  (selected)" : ""));
      print_("Use: message <1-16> <person, group or channel>: <text>, message <number> off, message <number> send");
      return;
    }
    const auto i = number(n);
    if (!i || *i < 1 || *i > max_ready) { print_("Messages are numbered 1 to 16."); return; }
    if (rest == "off") { ready_[*i - 1] = {}; save_ready(); print_("Message removed."); return; }
    if (rest == "send") { selected_ = *i - 1; send_selected(); return; }
    const size_t colon = rest.find(':'), start = colon == std::string::npos ? colon : rest.find_first_not_of(' ', colon + 1);
    if (start == std::string::npos) { print_("Use: message " + n + " <person, group or channel>: <text>"); return; }
    const std::string text = rest.substr(start);
    if (text.size() > hopcell::max_text) { print_("A message is 1 to 133 characters."); return; }
    const auto to = find(rest.substr(0, colon));
    if (!to) return;
    ready_[*i - 1] = {*to, text};
    save_ready();
    print_("Message " + n + " saved for " + printable(to->name) + ".");
  } else if (word == "talk") {
    if (!rest.empty()) {
      const auto to = find(rest);
      if (!to) return;
      if (to->type > Place::group) { print_("There is no voice on MeshCore."); return; }
      talk_ = *to;
      Writer w;
      w.u8(to->type);
      w.arr(to->key);
      w.text(to->name.substr(0, 32));
      storage_.put("talk", w.out);
    }
    print_("The talk button sends to " + printable(talk_.name) + ".");
  } else if (word == "packets") {  // for a hub on the USB cable: whole MeshCore packets, still locked
    if (rest != "on" && rest != "off") { print_("Use: packets on, or packets off."); return; }
    packets_ = rest == "on";
    print_("Packets are " + rest + ".");
  } else if (word == "packet") {
    const auto p = from_hex(rest);
    if (!p || p->empty() || p->size() > 255) print_("Not a packet.");
    else print_(node_.send_mesh(*p) ? "Packet sent." : "Packet not sent.");
  } else {
    node_.command(line);
  }
}

void Handset::on_print(const std::string& line) {
  if (box.capture(line)) return;
  if (hopcell_app_) for (const Bytes& b : line_frames(line)) frame(b);
}

// --- The app ---

void Handset::app_connected(bool yes) {
  app_ = yes;
  hopcell_app_ = false;
  upload_ = file_upload_ = {};
  sounds_.clear();
  voice_going_.reset();
  for (HeldVoice& v : voices_) v.tries = 0;
}

void Handset::message_for_app(const Bytes& b) {
  if (for_app_.size() >= 128) for_app_.pop_front();
  for_app_.push_back(b);
  frame({0x83});
}

Bytes Handset::text_for_app(const PublicKey& from, uint32_t stamp, const std::string& text, Mesh::Heard h) {
  Bytes b;
  if (app_version_ >= 3) b = {16, uint8_t(h.snr), 0, 0};
  else b = {7};
  b.insert(b.end(), from.begin(), from.begin() + 6);
  b.push_back(h.path_len);
  b.push_back(0);
  le32(b, stamp);
  add(b, text.substr(0, max_frame - b.size()));
  message_for_app(b);
  return b;
}

void Handset::channel_for_app(uint8_t index, uint32_t stamp, const std::string& text, Mesh::Heard h) {
  Bytes b;
  if (app_version_ >= 3) b = {17, uint8_t(h.snr), 0, 0};
  else b = {8};
  b.push_back(index);
  b.push_back(h.path_len);
  b.push_back(0);
  le32(b, stamp);
  add(b, text.substr(0, max_frame - b.size()));
  message_for_app(b);
}

void Handset::voice_for_app(const Incoming& i) {
  if (i.kind == Kind::live) {
    // Sent whole: frames are small.
    Bytes b{0xD5};
    b.insert(b.end(), i.id.begin(), i.id.end());
    le16(b, i.number);
    b.push_back(uint8_t(i.codec));
    b.push_back(uint8_t(i.from.name.size()));
    add(b, i.from.name);
    b.insert(b.end(), i.sound.begin(), i.sound.end());
    if (b.size() <= max_frame) frame(b);
    return;
  }
  if (i.kind == Kind::emergency) {
    Bytes b{0xD6, uint8_t(i.news.step), uint8_t(i.news.person == permanent_id(node_.key()))};
    add(b, i.from.name);
    frame(b);
    return;
  }
}

std::optional<uint8_t> Handset::place_of(const HeldVoice& v) {
  if (v.person) return 0xFF;
  if (v.message.to == to_everyone) return public_channel;
  const auto& g = node_.groups();
  if (std::none_of(g.begin(), g.end(), [&](const Group& x) { return x.id() == v.message.to; })) return std::nullopt;  // the group was left
  const int slot = slot_of(v.message.to);
  return slot < 0 ? std::nullopt : std::optional<uint8_t>(uint8_t(slot));
}

void Handset::keep_voice(const Incoming& i, bool heard) {
  HeldVoice v{i, i.where.empty(), heard, 0, {}};
  if (heard && v.person) node_.received(i.from.id(), i.id);
  // An ordinary MeshCore app can't play it, but should say that it came.
  if (!hopcell_app_) v.note = text_for_app(i.from.key, i.sent, "Voice message, " + std::to_string(i.seconds) + " seconds. Use the HopCell app to hear it.", {0, i.hops});
  voices_.push_back(std::move(v));
  // When memory is short, the oldest goes first, and private and emergency ones last. The sender of
  // one that goes is never told that it arrived.
  size_t total = 0;
  for (const HeldVoice& x : voices_) total += x.message.sound.size();
  while (total > voice_memory_ && voices_.size() > 1) {
    const auto least = std::min_element(voices_.begin(), voices_.end(), [](const HeldVoice& a, const HeldVoice& b) {
      return a.person * 2 + a.message.emergency < b.person * 2 + b.message.emergency;
    });
    total -= least->message.sound.size();
    voices_.erase(least);
  }
  next_voice();
}

void Handset::next_voice() {
  if (!hopcell_app_ || (voice_going_ && seconds_ - voice_since_ < voice_again)) return;
  voice_going_.reset();
  voices_.erase(std::remove_if(voices_.begin(), voices_.end(), [&](const HeldVoice& v) { return !place_of(v); }), voices_.end());
  const auto v = std::find_if(voices_.begin(), voices_.end(), [](const HeldVoice& x) { return x.tries < voice_tries; });
  if (v == voices_.end()) return;
  v->tries++;
  voice_going_ = v->message.id;
  voice_since_ = seconds_;
  const Incoming& i = v->message;
  hops_for_app(i.id, i.hops);
  Bytes b{0xD2};
  add(b, i.id);
  add(b, i.from.key);
  b.push_back(*place_of(*v));
  b.push_back(uint8_t(i.codec));
  b.push_back(i.seconds);
  b.push_back(i.emergency);
  le32(b, i.sent);
  le32(b, uint32_t(i.sound.size()));
  frame(b);
  for (size_t at = 0; at < i.sound.size(); at += 150) {
    Bytes d{0xD3};
    add(d, i.id);
    le32(d, uint32_t(at));
    d.insert(d.end(), i.sound.begin() + long(at), i.sound.begin() + long(std::min(i.sound.size(), at + 150)));
    frame(d);
  }
}

// Only the name and size. The app asks for the rest a little at a time.
void Handset::hops_for_app(const MessageId& id, uint8_t hops) {
  Bytes b{0xE0};
  add(b, id);
  b.push_back(hops);
  frame(b);
}

void Handset::offer(const Held& h) {
  const int place = h.person ? 0xFF : slot_of(h.to);
  if (place < 0) return;  // the group was left
  hops_for_app(h.id, h.hops);
  Bytes b{0xDD};
  add(b, h.id);
  add(b, h.key);
  b.push_back(uint8_t(place));
  le32(b, h.sent);
  le32(b, uint32_t(h.content.size()));
  add(b, h.name);
  frame(b);
}

std::optional<Id> Handset::app_place(const uint8_t* p) {
  if (p[0] == 0xFF) return person_with(p + 1, 32);
  if (p[0] == public_channel) return to_everyone;
  if (p[0] < first_group || p[0] >= channel_count || slots_[p[0] - first_group] == Id{}) return std::nullopt;  // there is no voice on MeshCore
  return slots_[p[0] - first_group];
}

void Handset::contact_frame(uint8_t code, const MeshContact& c) {
  Bytes b{code};
  add(b, c.key);
  b.push_back(c.type);
  b.push_back(c.flags);
  b.push_back(c.path_len);
  for (size_t i = 0; i < 64; i++) b.push_back(i < c.path.size() ? c.path[i] : 0);
  padded(b, c.name, 32);
  le32(b, c.advert);
  le32(b, uint32_t(c.lat));
  le32(b, uint32_t(c.lon));
  le32(b, c.changed);
  frame(b);
}

// HopCell people and MeshCore contacts in one list. Someone on both has the same key, so they are
// one contact.
std::vector<MeshContact> Handset::everyone() {
  std::vector<MeshContact> all = mesh.contacts();
  for (const auto& p : node_.people()) {
    const Pass& who = p.second.pass;
    const auto known = std::find_if(all.begin(), all.end(), [&](const MeshContact& c) { return c.key == who.key; });
    if (!met_.count(p.first)) met_[p.first] = node_.now();
    if (known != all.end()) { known->name = who.name; continue; }
    MeshContact c;
    c.key = who.key;
    c.name = who.name;
    if (node_.here(p.first)) c.path_len = 0;
    c.advert = c.changed = met_[p.first];
    all.push_back(c);
  }
  return all;
}

std::optional<Id> Handset::person_with(const uint8_t* key, size_t n) const {
  for (const auto& p : node_.people()) if (std::equal(key, key + n, p.second.pass.key.begin())) return p.first;
  return std::nullopt;
}

// A group keeps its number in the app, whatever happens to the others.
int Handset::slot_of(const Id& group) {
  for (size_t i = 0; i < slots_.size(); i++) if (slots_[i] == group) return int(first_group + i);
  auto in_use = [&](const Id& id) { return std::any_of(node_.groups().begin(), node_.groups().end(), [&](const Group& g) { return g.id() == id; }); };
  for (size_t i = 0; i < slots_.size(); i++)
    if (!in_use(slots_[i])) {
      slots_[i] = group;
      Writer w;
      for (const auto& s : slots_) w.arr(s);
      storage_.put("slots", w.out);
      return int(first_group + i);
    }
  return -1;
}

void Handset::sent(uint32_t ack, bool flood, uint32_t wait_ms) {
  Bytes b{6, uint8_t(flood)};
  le32(b, ack);
  le32(b, wait_ms);
  frame(b);
}

void Handset::send_app_text(const Bytes& f) {
  const uint8_t attempt = f[2];
  const uint32_t stamp = le32(&f[3]);
  const uint8_t* key = &f[7];
  const std::string text = text_from(f, 13);
  if (f[1] != 0) { error(1); return; }
  const auto person = person_with(key, 6);
  const MeshContact* contact = mesh.find(key, 6);
  if (!person && !contact) { error(2); return; }
  // HopCell first. MeshCore if that person is only there, or if there is no tower but LoRa works.
  if (person && (node_.connected() || !contact || !lora_send)) {
    // The app tries again by itself, but HopCell already keeps trying. Don't send it twice.
    Bytes same(f.begin() + 3, f.end());
    const auto r = std::find_if(repeats_.begin(), repeats_.end(), [&](const Repeat& x) { return x.key == same; });
    if (r != repeats_.end()) { sent(r->ack, false, 60000); return; }
    const auto id = node_.send_text(*person, text);
    if (!id) { error(text.size() > hopcell::max_text ? 6 : 3); return; }
    const uint32_t ack = le32(id->data()) | 1;
    repeats_.push_back({same, ack});
    if (repeats_.size() > 16) repeats_.pop_front();
    expected_.push_back({ack, *id, seconds_});
    sent(ack, false, 60000);
    return;
  }
  const auto s = mesh.send_text(contact->key, text, stamp, attempt);
  if (!s) { error(6); return; }
  expected_.push_back({s->ack, {}, seconds_});
  sent(s->ack, s->flood, s->flood ? 30000 : 15000);
}

void Handset::from_app(const Bytes& f) {
  if (f.empty() || f.size() > 512) return;
  const size_t n = f.size();
  // On a radio that is locked to somebody else, the phone can use it but not change it.
  if (!changes(&node_.key()))
    for (const int c : {8, 11, 12, 14, 19, 32, 38, 0xCA}) if (f[0] == c) return error(4);
  if (f[0] >= 0xC0) { hopcell_command(f); return; }
  switch (f[0]) {
    case 22: {  // about this radio
      if (n < 2) return error(6);
      app_version_ = f[1];
      Bytes b{13, 9, uint8_t(std::min<size_t>(255, (Mesh::max_contacts + RadioNode::max_people) / 2)), channel_count};
      le32(b, 0);  // the pairing code stays private
      padded(b, "HopCell", 12);
      padded(b, "HopCell radio", 40);
      padded(b, "v" + version_name(node_.updater().version()), 20);
      b.push_back(0);
      return frame(b);
    }
    case 1: {  // the app has started
      if (n < 8) return error(6);
      Bytes b{5, 1, lora.power_dbm, 22};
      add(b, node_.key());
      le32(b, uint32_t(lat_));
      le32(b, uint32_t(lon_));
      b.insert(b.end(), {0, uint8_t(share_), 0, 0});
      le32(b, lora.khz);
      le32(b, lora.bandwidth_hz);
      b.push_back(lora.spreading);
      b.push_back(lora.coding);
      add(b, node_.name());
      return frame(b);
    }
    case 2: return n >= 14 ? send_app_text(f) : error(6);
    case 3: {  // to a channel
      if (n < 8 || f[1]) return error(6);
      const uint8_t c = f[2];
      const std::string text = text_from(f, 7);
      if (c < Mesh::max_channels) return mesh.send_channel(c, node_.name(), text, le32(&f[3])) ? ok() : error(2);
      const Id to = c == public_channel ? to_everyone : c < channel_count ? slots_[c - first_group] : Id{};
      if (c != public_channel && to == Id{}) return error(2);
      return node_.send_text(to, text) ? ok() : error(text.size() > hopcell::max_text ? 6 : 4);
    }
    case 4: {  // contacts, or those changed since a time
      const uint32_t since = n >= 5 ? le32(&f[1]) : 0;
      const auto all = everyone();
      Bytes b{2};
      le32(b, uint32_t(all.size()));
      frame(b);
      uint32_t last = 0;
      for (const auto& c : all) {
        last = std::max(last, c.changed);
        if (c.changed > since || !since) contact_frame(3, c);
      }
      Bytes e{4};
      le32(e, last);
      return frame(e);
    }
    case 5: { Bytes b{9}; le32(b, node_.now()); return frame(b); }
    case 6: {
      if (n < 5) return error(6);
      const uint32_t t = le32(&f[1]);
      if (t + 5 < node_.now()) return error(6);
      node_.command("time " + std::to_string(t));
      return ok();
    }
    case 7: {
      const Bytes a = advert(n >= 2 && f[1] == 1);
      if (!lora_send || !lora_send(a)) node_.send_mesh(a);
      return ok();
    }
    case 8: node_.command("name " + text_from(f, 1).substr(0, 24)); return ok();
    case 9: {  // add or change a contact
      if (n < 136) return error(6);
      MeshContact c;
      std::copy(f.begin() + 1, f.begin() + 33, c.key.begin());
      if (person_with(c.key.data(), 32) && !mesh.find(c.key.data(), 32)) return ok();  // comes from the tower
      c.type = f[33];
      c.flags = f[34];
      c.path_len = f[35];
      const size_t len = c.path_len == MeshContact::no_path ? 0 : size_t(c.path_len & 63) * size_t((c.path_len >> 6) + 1);
      if (len > 64) return error(6);
      c.path.assign(f.begin() + 36, f.begin() + 36 + long(len));
      c.name = until_zero(f, 100, 31);
      c.advert = le32(&f[132]);
      if (n >= 144) { c.lat = int32_t(le32(&f[136])); c.lon = int32_t(le32(&f[140])); }
      c.changed = n >= 148 ? le32(&f[144]) : node_.now();
      return mesh.put(c) ? ok() : error(3);
    }
    case 10: {  // the next message
      if (for_app_.empty()) return frame({10});
      const Bytes b = for_app_.front();
      for_app_.pop_front();
      return frame(b);
    }
    case 11: {  // LoRa settings
      if (n < 11) return error(6);
      LoraSettings s{le32(&f[1]), le32(&f[5]), f[9], f[10], lora.power_dbm};
      if (!s.allowed()) return error(6);
      lora = s;
      storage_.put("lora", s.encode());
      if (on_lora) on_lora(s);
      return ok();
    }
    case 12: {
      if (n < 2 || f[1] > 22) return error(6);
      lora.power_dbm = f[1];
      storage_.put("lora", lora.encode());
      if (on_lora) on_lora(lora);
      return ok();
    }
    case 13: case 15: case 30: {  // forget the path, remove, or show one contact
      if (n < 33) return error(6);
      if (f[0] == 30) {
        for (const auto& c : everyone()) if (std::equal(c.key.begin(), c.key.end(), f.begin() + 1)) return contact_frame(3, c);
        return error(2);
      }
      MeshContact* c = mesh.find(&f[1], 32);
      if (!c) return person_with(&f[1], 32) ? ok() : error(2);
      if (f[0] == 15) { const PublicKey k = c->key; mesh.remove(k); return ok(); }
      c->path_len = MeshContact::no_path;
      c->path.clear();
      mesh.changed();
      return ok();
    }
    case 14: {
      if (n < 9) return error(6);
      const int32_t lat = int32_t(le32(&f[1])), lon = int32_t(le32(&f[5]));
      if (std::abs(int64_t(lat)) > 90000000 || std::abs(int64_t(lon)) > 180000000) return error(6);
      set_place(lat, lon);
      return ok();
    }
    case 17: {  // this radio's contact card
      if (n >= 33) return error(1);
      Bytes b{11};
      const Bytes a = advert(true);
      b.insert(b.end(), a.begin(), a.end());
      return frame(b);
    }
    case 18: return mesh.learn(Bytes(f.begin() + 1, f.end())) ? ok() : error(6);
    case 19: if (on_restart) on_restart("The app asked."); return;
    case 20: {
      Bytes b{12};
      le16(b, uint32_t(millivolts_));
      le32(b, 0);
      le32(b, 0);
      return frame(b);
    }
    case 31: {  // a channel
      if (n < 2 || f[1] >= channel_count) return error(2);
      Bytes b{18, f[1]};
      if (f[1] < Mesh::max_channels) {
        padded(b, mesh.channel(f[1]).name, 32);
        add(b, mesh.channel(f[1]).secret);
      } else {
        for (const auto& g : node_.groups()) slot_of(g.id());
        std::string name = f[1] == public_channel ? "Winternet Public" : "";
        Id shown{};
        if (f[1] == public_channel) shown.fill(0x57);
        for (const auto& g : node_.groups())
          if (f[1] >= first_group && g.id() == slots_[f[1] - first_group]) { name = g.name; shown = g.id(); }
        padded(b, name, 32);
        add(b, shown);  // not the group's key: that never leaves the radio this way
      }
      return frame(b);
    }
    case 32: {
      if (n < 50) return error(6);
      const std::string name = until_zero(f, 2, 31);
      if (f[1] < Mesh::max_channels) {
        MeshChannel c{name, {}};
        if (!name.empty()) std::copy(f.begin() + 34, f.begin() + 50, c.secret.begin());
        return mesh.set_channel(f[1], c) ? ok() : error(2);
      }
      if (f[1] >= first_group && f[1] < channel_count && name.empty()) return node_.leave_group(slots_[f[1] - first_group]) ? ok() : error(2);
      return error(3);
    }
    case 38:  // of these, only whether adverts say where it is makes a difference here
      if (n >= 4 && share_ != (f[3] != 0)) {
        share_ = f[3] != 0;
        storage_.put("share", {uint8_t(share_)});
      }
      return ok();
    case 36: {  // along a way chosen in the app: tag 4, code 4, flags, then the start of each key
      if (n < 11) return error(6);
      return asked(mesh.trace(le32(&f[1]), le32(&f[5]), f[9], Bytes(f.begin() + 10, f.end())));
    }
    case 52: case 57: {  // the ways to a contact, or a question to a repeater
      const size_t at = f[0] == 52 ? 2 : 1;
      if (n < at + 32 || (f[0] == 57 && n == at + 32)) return error(6);
      PublicKey k;
      std::copy(f.begin() + long(at), f.begin() + long(at + 32), k.begin());
      return asked(f[0] == 52 ? mesh.find_ways(k) : mesh.ask(k, Bytes(f.begin() + 33, f.end())));
    }
    case 55: return mesh.control(Bytes(f.begin() + 1, f.end())) ? ok() : error(6);
    case 56: return n >= 2 && f[1] <= 2 ? stats_for_app(f[1]) : error(6);
    case 58: return ok();
    case 40: return frame({21});
    case 59: return frame({25, 0, 0});
    default: return error(1);
  }
}

// How long to wait is worked out the way MeshCore does.
void Handset::asked(const std::optional<Mesh::Asked>& a) {
  if (!a) return error(2);
  const uint32_t air = lora.airtime_ms(a->size);
  sent(a->tag, a->flood, a->flood ? 500 + 16 * air : 500 + (air * 6 + 250) * uint32_t(a->hops + 1));
}

void Handset::stats_for_app(uint8_t type) {
  const LoraStats s = lora_stats ? lora_stats() : LoraStats{};
  Bytes b{24, type};
  if (type == 0) {
    le16(b, uint32_t(millivolts_));
    le32(b, seconds_);
    le16(b, 0);
    b.push_back(uint8_t(s.waiting));
  } else if (type == 1) {
    le16(b, uint32_t(s.noise));
    b.push_back(uint8_t(int8_t(s.rssi)));
    b.push_back(uint8_t(int8_t(s.snr_times_4)));
    le32(b, s.sent_ms / 1000);
    le32(b, s.heard_ms / 1000);
  } else {  // only the totals are counted here
    le32(b, s.heard);
    le32(b, s.sent);
    for (int i = 0; i < 5; i++) le32(b, 0);
  }
  frame(b);
}

void Handset::heard_lora(const Bytes& packet, int snr, int rssi) {
  if (packet.size() + 3 <= max_frame) {
    Bytes b{0x88, uint8_t(int8_t(snr)), uint8_t(int8_t(rssi))};
    b.insert(b.end(), packet.begin(), packet.end());
    frame(b);
  }
  mesh.receive(packet, snr);
}

// --- Boxes ---

void Handset::known_box(const BoxUser::Known& k, bool kept) {
  Bytes b{0xE1, uint8_t((k.owner ? 1 : 0) | (k.tower ? 2 : 0) | (kept ? 4 : 0)), k.ports};
  le32(b, k.version);
  add(b, k.key);
  add(b, k.name);
  frame(b);
}
// Parts of the answer have state 1. The last frame has another one.
void Handset::answer_from_box(const PublicKey& from, BoxUser::State s, const std::string& text) {
  size_t at = 0;
  do {
    const size_t part = std::min(text.size() - at, max_frame - 8);
    Bytes b{0xE3};
    b.insert(b.end(), from.begin(), from.begin() + 6);
    b.push_back(uint8_t(at + part < text.size() ? BoxUser::State::text : s));
    add(b, text.substr(at, part));
    frame(b);
    at += part;
  } while (at < text.size());
}

// --- HopCell's own commands ---

void Handset::status_for_app() {
  last_status_ = seconds_;
  tower_heard_ = false;
  Bytes b{0xD0, 1};
  b.push_back(uint8_t((node_.connected() ? 1 : 0) | (node_.may_transmit() ? 2 : 0) | (node_.owner() ? 4 : 0) | (node_.level() != Level::none ? 8 : 0) |
                      (lora_works && lora_works() ? 16 : 0) | (node_.updater().ready() ? 32 : 0) | (node_.updater().automatic() ? 64 : 0) | (node_.updater().available() ? 128 : 0)));
  b.push_back(uint8_t(node_.level()));
  b.push_back(uint8_t(node_.updater().percent()));
  le32(b, node_.updater().version());
  le16(b, uint32_t(millivolts_));
  b.push_back(uint8_t(selected_));
  add(b, node_.tower_name().substr(0, 32));
  b.push_back(0);
  add(b, readings_.substr(0, max_frame - b.size()));
  frame(b);
  const Meter m = meter(node_.connected(), seconds_);
  const PublicKey tower = node_.tower_key();  // its start is for the app's signal map
  frame({0xDB, uint8_t(node_.registration()), node_.has_key(), uint8_t(m.method), uint8_t(m.bars), uint8_t(int8_t(m.rssi)), tower[0], tower[1], tower[2]});
}

void Handset::hopcell_command(const Bytes& f) {
  const size_t n = f.size();
  auto done = [this](uint8_t what, bool good) { frame({0xDF, what, uint8_t(good)}); };
  switch (f[0]) {
    case 0xC0:  // the HopCell app says hello
      hopcell_app_ = true;
      status_for_app();
      for (const Held& h : files_) offer(h);
      for (const BoxAlert& a : box_alerts_) frame(a.frame);
      for (HeldVoice& v : voices_) {  // it gets the sound itself, so not the note about it
        if (!v.note.empty()) for_app_.erase(std::remove(for_app_.begin(), for_app_.end(), v.note), for_app_.end());
        v.note.clear();
        v.tries = 0;
      }
      next_voice();
      return;
    case 0xCE: {  // a voice message is saved on the phone: ID 8
      if (n != 9) return;
      const auto v = std::find_if(voices_.begin(), voices_.end(), [&](const HeldVoice& x) { return std::equal(x.message.id.begin(), x.message.id.end(), f.begin() + 1); });
      if (v == voices_.end()) return done(0xCE, false);
      if (v->person && !v->told) node_.received(v->message.from.id(), v->message.id);
      if (voice_going_ == v->message.id) voice_going_.reset();
      voices_.erase(v);
      done(0xCE, true);
      return next_voice();
    }
    case 0xC1: command(whole_line(f)); return done(0xC1, true);
    case 0xCB: return part_of_line(f);
    case 0xCF: {  // where the phone is: latitude 4, longitude 4, metres 2, seconds ago 2. Without those, forget it
      if (n == 1) {
        if (phone_fix_) fix_ = {};
        phone_fix_ = false;
        return;
      }
      if (n != 13) return;
      const int32_t lat = int32_t(le32(&f[1])), lon = int32_t(le32(&f[5]));
      if (std::abs(int64_t(lat)) > 90000000 || std::abs(int64_t(lon)) > 180000000) return;
      return measured_by_phone(lat, lon, f[9] | f[10] << 8, f[11] | f[12] << 8);
    }
    case 0xC2: {  // start of a recording: token 8, place 1 + key 32, codec, seconds, range, emergency, size 3
      if (n != 49) return done(0xC2, false);
      Upload u;
      std::copy(f.begin() + 1, f.begin() + 9, u.token.begin());
      const auto to = app_place(&f[9]);
      if (!to) return done(0xC2, false);
      u.to = *to;
      u.codec = f[42];
      u.seconds = f[43];
      u.range = f[44];
      u.emergency = f[45] != 0;
      u.size = le16(&f[46]) | uint32_t(f[48]) << 16;
      if (u.codec != uint8_t(Codec::opus) || u.seconds < 1 || u.seconds > 30 || u.range > 2 || !u.size || u.size > VoicePiece::max_data * VoicePiece::max_pieces)
        return done(0xC2, false);
      upload_ = u;
      return done(0xC2, true);
    }
    case 0xC3: {  // the next part: offset 4, then sound
      if (n < 6 || le32(&f[1]) != upload_.sound.size() || upload_.sound.size() + n - 5 > upload_.size) return done(0xC3, false);
      upload_.sound.insert(upload_.sound.end(), f.begin() + 5, f.end());
      if (upload_.sound.size() < upload_.size) return;
      const auto id = node_.send_voice(upload_.to, Codec(upload_.codec), upload_.seconds, upload_.sound, Range(upload_.range), upload_.emergency);
      Bytes b{0xD7};
      add(b, upload_.token);
      add(b, id.value_or(MessageId{}));  // zeros: not sent
      upload_ = {};
      return frame(b);
    }
    case 0xCC: {  // start of a file: token 8, place 1 + key 32, size 3, name
      if (n < 46) return done(0xCC, false);
      Upload u;
      std::copy(f.begin() + 1, f.begin() + 9, u.token.begin());
      const auto to = app_place(&f[9]);
      u.size = le16(&f[42]) | uint32_t(f[44]) << 16;
      const std::string name(f.begin() + 45, f.end());
      if (!to || *to == to_everyone || !u.size || u.size > max_file || !SmallFile::good_name(name) || !node_.connected()) return done(0xCC, false);
      u.to = *to;
      file_upload_ = u;
      file_name_ = name;
      return done(0xCC, true);
    }
    case 0xCD: {  // the next part: offset 4, then content
      Upload& u = file_upload_;
      if (n < 6 || le32(&f[1]) != u.sound.size() || u.sound.size() + n - 5 > u.size) return done(0xCD, false);
      u.sound.insert(u.sound.end(), f.begin() + 5, f.end());
      if (u.sound.size() < u.size) return;
      const auto id = node_.send_file(u.to, file_name_, u.sound);
      Bytes b{0xD7};
      add(b, u.token);
      add(b, id.value_or(MessageId{}));  // zeros: not sent
      file_upload_ = {};
      return frame(b);
    }
    case 0xC9: {  // a file that came: ID 8, then offset 4 and how many parts. Without those, the app has it all
      if (n != 9 && n != 14) return;
      const auto h = std::find_if(files_.begin(), files_.end(), [&](const Held& x) { return std::equal(x.id.begin(), x.id.end(), f.begin() + 1); });
      if (h == files_.end()) return done(0xC9, false);
      if (n == 9) {
        if (h->person) node_.received(h->from, h->id);
        files_.erase(h);
        return done(0xC9, true);
      }
      size_t at = le32(&f[9]);
      for (int i = 0; i < std::min<int>(f[13], 32) && at < h->content.size(); i++, at += 150) {
        Bytes d{0xDE};
        add(d, h->id);
        le32(d, uint32_t(at));
        d.insert(d.end(), h->content.begin() + long(at), h->content.begin() + long(std::min(h->content.size(), at + 150)));
        frame(d);
      }
      return;
    }
    case 0xC4: for (const Bytes& b : signals(seconds_)) frame(b); return done(0xC4, true);
    case 0xC5: {  // live voice: talk 8, number 2, then sound
      if (n < 12) return;
      MessageId talk;
      std::copy(f.begin() + 1, f.begin() + 9, talk.begin());
      node_.send_live(to_everyone, talk, uint16_t(le16(&f[9])), Codec::opus, Bytes(f.begin() + 11, f.end()));
      return;
    }
    case 0xC6: {  // played: recording 8, sender's key 32
      if (n != 41) return;
      MessageId id;
      std::copy(f.begin() + 1, f.begin() + 9, id.begin());
      if (const auto p = person_with(&f[9], 32)) node_.played(*p, id);
      return;
    }
    case 0xC7:  // the pins and ready-made messages
      for (const Bytes& b : describe_devices()) frame(b);
      for (size_t i = 0; i < max_ready; i++) {
        Bytes b{0xD8, uint8_t(i + 1), uint8_t(ready_[i].to.type)};
        add(b, ready_[i].to.name);
        b.push_back(0);
        add(b, ready_[i].text.substr(0, max_frame - b.size()));
        frame(b);
      }
      return done(0xC7, true);
    case 0xC8:  // who is here, and their level
      for (const auto& p : node_.people()) {
        Bytes b{0xD9};
        add(b, p.second.pass.key);
        b.push_back(node_.here(p.first));
        b.push_back(uint8_t(p.second.pass.level));
        frame(b);
      }
      return done(0xC8, true);
    case 0xE1:  // the boxes it knows, then every other one that knows this radio
      for (const auto& k : boxes.kept()) known_box(k, true);
      return done(0xE1, boxes.find());
    case 0xE2: {  // an order to a box: its key 32, then the line
      if (n < 34) return done(0xE2, false);
      PublicKey k;
      std::copy(f.begin() + 1, f.begin() + 33, k.begin());
      const std::string line = text_from(f, 33);
      if (k != node_.key()) return boxes.order(k, line);
      std::string said;
      for (const auto& l : box.order(line, k)) said += (said.empty() ? "" : "\n") + l;
      return answer_from_box(k, BoxUser::State::done, said);
    }
    case 0xE4: {  // keep or forget a box: its key 32, then 1 or 0
      if (n != 34) return done(0xE4, false);
      PublicKey k;
      std::copy(f.begin() + 1, f.begin() + 33, k.begin());
      return done(0xE4, boxes.keep(k, f[33] != 0));
    }
    case 0xE5:  // the phone has this alert
      if (n == 17) box_alerts_.erase(std::remove_if(box_alerts_.begin(), box_alerts_.end(), [&](const BoxAlert& a) { return std::equal(a.id.begin(), a.id.end(), f.begin() + 1); }), box_alerts_.end());
      return;
    case 0xE6: {  // the bulletin board: 1 read, 2 write (days, text), 3 remove (number 4)
      bool good = false;
      if (n == 2 && f[1] == 1) good = node_.read_board();
      else if (n >= 4 && f[1] == 2) good = node_.post_note(text_from(f, 3), f[2]);
      else if (n == 6 && f[1] == 3) good = node_.remove_note({f[2], f[3], f[4], f[5]});
      return done(0xE6, good);
    }
    case 0xE7:  // the signal map: a MapStep for the tower, see node.h
      return done(0xE7, n > 1 && node_.send_map(Bytes(f.begin() + 1, f.end())));
    case 0xCA:  // an update from the app: the same steps as between towers
      if (n >= 2 && f[1] >= uint8_t(Step::offer) && f[1] <= uint8_t(Step::data))
        node_.updater().receive(node_.owner().value_or(PublicKey{}), "app", Step(f[1]), Bytes(f.begin() + 2, f.end()));
      return;
    default: return done(f[0], false);
  }
}

// --- A tower's app side ---

TowerPanel::TowerPanel(Storage& s, TowerNode& t, const Board& board, Print print) : DeviceSettings(s, t.signing_key(), board, print), storage_(s), print_(std::move(print)), tower_(t) {
  box.tower = true;
  box.now = [this] { return tower_.now(); };
  box.own_name = [this] { return tower_.name(); };
  box.health = [this] { return std::to_string(tower_.battery()) + "|" + std::to_string(tower_.connected()); };
  box.run = [this](const std::string& line) { do_command(line); };
  box.send = [this](const Id& to, const Bytes& b) { tower_.send_box(to, b); };
  tower_.on_box = [this](const Id& from, const Bytes& b) { box.receive(from, b); };
  // Once it belongs to someone, nothing new runs on it without their yes. They can switch that off.
  Updater& u = tower_.updater();
  u.owned = [this] { return box.claimed(); };
  u.asks_owner = [this] { return box.claimed() && !tower_.updater().chosen_automatic(); };
  box.more = [this] {
    std::vector<std::string> out;
    if (const auto& h = tower_.updater().held()) out.push_back("update|" + std::to_string(h->version) + "|" + to_hex(h->hash.data(), 8) + "|" + (h->unsigned_copy() ? "0" : "1"));
    if (const std::string b = lora_board ? lora_board() : ""; !b.empty()) out.push_back("lora|" + b);
    return out;
  };
  tower_.on_app_update = [this](const Bytes& b) {
    Bytes f{0xCA};
    f.insert(f.end(), b.begin(), b.end());
    frame(f);
  };
}

void TowerPanel::start() {
  load_settings();
  box.load();
  box.version = tower_.updater().version();
  if (const auto l = storage_.get("low"); l && l->size() == 1) low_ = (*l)[0];
  if (const auto p = storage_.get("past")) {
    Reader r(*p);
    while (r.ok() && !r.done() && past_.size() < max_past) {
      Past x;
      x.at = r.u32();
      x.millivolts = r.u16();
      x.solar_volts = r.u16();
      x.solar_ma = int16_t(r.u16());
      x.battery = r.u8();
      x.connected = r.u8();
      x.rssi = int8_t(r.u8());
      if (r.ok()) past_.push_back(x);
    }
  }
}

// A phone that is connected to a tower could be anybody's.
void TowerPanel::command(const std::string& line) {
  if (!box_command(line, nullptr)) do_command(line);
}

void TowerPanel::do_command(const std::string& line) {
  std::string rest = line;
  const std::string word = first_word(rest);
  if (word == "history") {
    if (past_.empty()) print_("Nothing yet. It writes down one line an hour.");
    for (const Past& p : past_)
      print_("past|" + std::to_string(p.at) + "|" + std::to_string(p.millivolts) + "|" + std::to_string(p.battery) + "|" + std::to_string(p.solar_volts) + "|" + std::to_string(p.solar_ma) + "|" + std::to_string(p.connected) + "|" + std::to_string(p.rssi));
  } else if (word == "backup") {
    backup();
  } else if (word == "low") {
    const auto n = number(rest);
    if (rest == "off" || (n && *n >= 10 && *n <= 90)) {
      low_ = uint8_t(rest == "off" ? 0 : *n);
      told_low_ = false;
      storage_.put("low", {low_});
    } else if (!rest.empty()) { print_("Use: low <10 to 90 percent>, or low off"); return; }
    print_("low|" + std::to_string(low_));
  } else if (!settings_command(word, rest)) {
    tower_.command(line);
  }
}

// Everything its owner can set, each as the command that sets it, after "keep|". The app saves the lines, and
// sends back those that are different (app/lib/tower_backup.dart, which also has a list of what may be in one).
//
// A new setting needs a line here and in that list, or it is lost with the tower. What is left out on purpose:
// the tower's own key, the network's keys, owners and the recovery code. A file must never give a tower away.
// It has the Bluetooth code and people's keys, so it is for the owner only: "backup" isn't in Box::open_to_all.
void TowerPanel::backup() {
  std::vector<std::string> all = box.settings();
  for (const auto& d : devices.all()) all.push_back("device " + devices.line(d.second));
  all.push_back("pin " + std::to_string(pin_code));
  all.push_back("low " + (low_ ? std::to_string(low_) : "off"));
  all.push_back("lora " + std::to_string(lora.khz) + " " + std::to_string(lora.bandwidth_hz) + " " + std::to_string(lora.spreading) + " " + std::to_string(lora.coding) + " " + std::to_string(lora.power_dbm));
  const auto c = storage_.get("channel");
  if (const int n = c && c->size() == 1 ? (*c)[0] : halow_channel ? halow_channel() : 0) all.push_back("channel " + std::to_string(n));
  const auto up = storage_.get("uplink");
  all.push_back("uplink " + (up && up->size() == 6 ? to_hex(up->data(), 6) : "off"));
  for (const auto& l : tower_.settings()) all.push_back(l);
  for (const auto& l : all) print_("keep|" + l);
  print_("keep|end");  // without this line, some of it was lost
}

void TowerPanel::remember() {
  const Meter m = meter(false, clock_);
  Past p;
  p.at = tower_.now();
  p.millivolts = uint16_t(millivolts_);
  p.solar_volts = uint16_t(solar_volts_);
  p.solar_ma = int16_t(solar_ma_);
  p.battery = uint8_t(tower_.battery());
  p.connected = uint8_t(std::min<size_t>(255, size_t(tower_.connected())));
  p.rssi = int8_t(m.rssi);
  past_.push_back(p);
  if (past_.size() > max_past) past_.pop_front();
  if (past_.size() % 6 == 0 || past_.size() == max_past) save_past();
}
void TowerPanel::save_past() {
  Writer w;
  for (const Past& p : past_) { w.u32(p.at); w.u16(p.millivolts); w.u16(p.solar_volts); w.u16(uint16_t(p.solar_ma)); w.u8(p.battery); w.u8(p.connected); w.u8(uint8_t(p.rssi)); }
  storage_.put("past", w.out);
}

void TowerPanel::check_battery() {
  if (!millivolts_ || !low_) return;
  const int now = tower_.battery();
  if (now >= low_ + 10) told_low_ = false;
  if (told_low_ || now >= low_) return;
  told_low_ = true;
  box.tell_owners("Low battery: " + std::to_string(now) + "%");
}

void TowerPanel::status() {
  const Updater& u = tower_.updater();
  Bytes b{0xD0, 1};
  b.push_back(uint8_t((tower_.connected() ? 1 : 0) | (tower_.may_transmit() ? 2 : 0) | (tower_.owner() ? 4 : 0) | (lora_works && lora_works() ? 16 : 0) |
                      (u.ready() ? 32 : 0) | (u.automatic() && !(u.asks_owner && u.asks_owner()) ? 64 : 0)));
  b[2] |= 0x80;  // on a tower this bit is always set and means "this is a tower"; the version below says if an update waits
  b.push_back(0xFF);  // no level: it isn't a person
  b.push_back(uint8_t(u.percent()));
  le32(b, u.version());
  le16(b, uint32_t(millivolts_));
  b.push_back(0);
  add(b, tower_.name());
  b.push_back(0);
  add(b, std::to_string(tower_.connected()) + " connected, " + std::to_string(tower_.waiting()) + " messages waiting" + (u.available() ? ", update " + std::to_string(u.available()) + " available" : ""));
  frame(b);
}

void TowerPanel::tick(uint32_t seconds) {
  clock_ = seconds;
  box.tick(seconds);
  if (seconds >= 60) check_battery();
  // Asked once a week, and after a restart, for as long as it waits.
  if (const auto& h = tower_.updater().held(); h && box.claimed() && (h->hash != asked_ || seconds >= asked_at_ + 7 * 86400)) {
    asked_ = h->hash;
    asked_at_ = seconds;
    box.tell_owners("Update " + version_name(h->version) + " is here. Open this tower to install it.");
  }
  if (seconds >= past_at_ + (past_at_ ? 3600 : 60)) { past_at_ = seconds; remember(); }
  if (hopcell_app_ && seconds - seconds_ >= 5) { seconds_ = seconds; status(); }
}

void TowerPanel::on_print(const std::string& line) {
  if (box.capture(line)) return;
  if (hopcell_app_) for (const Bytes& b : line_frames(line)) frame(b);
}

void TowerPanel::from_app(const Bytes& f) {
  if (f.empty() || f.size() > 512) return;
  if (!changes(nullptr) && (f[0] == 19 || f[0] == 0xCA || (f[0] == 6 && tower_.time_is_sure()))) return frame({1, 4});
  switch (f[0]) {
    case 22: {
      Bytes b{13, 9, 0, 0};
      le32(b, 0);
      padded(b, "HopCell", 12);
      padded(b, "HopCell tower", 40);
      padded(b, "v" + version_name(tower_.updater().version()), 20);
      b.push_back(0);
      return frame(b);
    }
    case 1: {
      Bytes b{5, 2, 22, 22};
      add(b, tower_.key());
      b.resize(48);
      le32(b, lora.khz);
      le32(b, lora.bandwidth_hz);
      b.push_back(lora.spreading);
      b.push_back(lora.coding);
      add(b, tower_.name());
      return frame(b);
    }
    case 4: frame({2, 0, 0, 0, 0}); return frame({4, 0, 0, 0, 0});
    case 5: { Bytes b{9}; le32(b, tower_.now()); return frame(b); }
    case 6: if (f.size() >= 5) tower_.command("time " + std::to_string(le32(&f[1]))); return frame({0});
    case 10: return frame({10});
    case 19: if (on_restart) on_restart("The app asked."); return;
    case 20: { Bytes b{12}; le16(b, uint32_t(millivolts_)); b.resize(11); return frame(b); }
    case 0xC0: hopcell_app_ = true; return status();
    case 0xC1: command(whole_line(f)); return frame({0xDF, 0xC1, 1});
    case 0xCB: return part_of_line(f);
    case 0xC4: for (const Bytes& b : signals(clock_)) frame(b); return frame({0xDF, 0xC4, 1});
    case 0xC7: for (const Bytes& b : describe_devices()) frame(b); return frame({0xDF, 0xC7, 1});
    case 0xCA:
      if (f.size() >= 2 && f[1] >= uint8_t(Step::offer) && f[1] <= uint8_t(Step::data))
        tower_.updater().receive(tower_.owner().value_or(PublicKey{}), "app", Step(f[1]), Bytes(f.begin() + 2, f.end()));
      return;
    default: return frame({1, 1});
  }
}

}  // namespace hopcell
