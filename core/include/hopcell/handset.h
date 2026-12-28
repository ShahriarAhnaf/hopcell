// Everything in the radio a person carries, above the HaLow part: ready-made messages, buttons,
// MeshCore, and the app over Bluetooth. The app side is MeshCore's companion protocol, so
// MeshCore's own apps work too. Commands from 0xC0 up are HopCell's additions.
#pragma once
#include "hopcell/box.h"
#include "hopcell/devices.h"
#include "hopcell/lora.h"
#include "hopcell/mesh.h"

namespace hopcell {

enum class Signal : uint8_t { message, sent, failed, emergency, selected };

// Where a ready-made message goes.
struct Place {
  enum Type : uint8_t { none = 0, everyone = 1, person = 2, group = 3, mesh_person = 4, mesh_channel = 5 };
  Type type = none;
  Arr<32> key{};     // a person's key, a group's ID in the first 16 bytes, or a MeshCore channel's key
  std::string name;  // to show
};
struct ReadyMessage { Place to; std::string text; };

// For choosing where to put a tower: how strongly it hears every other radio.
enum class Method : uint8_t { halow = 1, lora = 2, bluetooth = 3 };
struct Heard {
  std::string name;
  int rssi = 0;           // dBm; 0 if unknown
  int snr_times_4 = 127;  // how far above the noise; 127 if unknown
  uint32_t at = 0;
  bool tower = true;
  // 3 strong, 2 good, 1 weak, 0 may not work
  int quality(Method m) const;
};

// Pins, sensors, LoRa and the Bluetooth code: the same on a tower and a radio.
class DeviceSettings {
 public:
  DeviceSettings(Storage& s, const SigningKey& key, const Board& b, Print print) : devices(b), box(s, key, print), settings_storage_(s), settings_print_(std::move(print)) {}
  virtual ~DeviceSettings() = default;
  Devices devices;
  Box box;                                             // its owner, relays and sensors
  virtual void command(const std::string& line) = 0;   // from the app, or typed over USB
  void usb_command(const std::string& line);           // typed over USB, where a few more things are possible
  std::function<LoraStats()> lora_stats;
  // Which HaLow channel is the quietest: looks for every HaLow network, not only Winternet's.
  std::function<bool()> on_survey;
  void saw_network(const std::string& id, int khz, int width_mhz, int rssi) { if (networks_.size() < 60 || networks_.count(id)) networks_[id] = {khz, width_mhz, rssi}; }
  LoraSettings lora;
  uint32_t pin_code = 0;                               // Bluetooth pairing code
  void guessed(uint32_t new_code);                     // somebody was guessing the code, so it has a new one
  std::function<void()> on_devices;                    // the pins were changed
  std::function<void(const LoraSettings&)> on_lora;
  std::function<std::string()> lora_board;  // how its own program is
  std::function<int()> halow_channel;       // the one it uses if none was ever chosen
  std::function<bool()> lora_works;  // is the LoRa radio answering, with the right settings?
  std::function<void(const std::string&)> on_restart;  // the app asked for a restart
  void set_battery(int millivolts) { millivolts_ = millivolts; }
  void set_readings(const std::string& text);
  void load_settings();
  std::function<void()> on_listen;                     // look for other radios now
  void saw(Method m, const std::string& id, const std::string& name, int rssi, int snr_times_4, uint32_t now, bool tower = true);
  void saw_lora(const Bytes& packet, int rssi, int snr_times_4, uint32_t now);

 protected:
  // Someone who isn't the owner can't change anything on a box that is locked to one.
  bool changes(const PublicKey* who) const { return !box.claimed() || (who && box.owned_by(*who)); }
  bool box_command(const std::string& line, const PublicKey* who);  // true if that settled it
  bool settings_command(const std::string& word, std::string rest);  // false if it isn't one
  std::vector<Bytes> describe_devices() const;
  static std::vector<Bytes> line_frames(const std::string& line);
  void part_of_line(const Bytes& f);
  std::string whole_line(const Bytes& f);
  // The nearest tower, as 1 to 5 bars: the one it is connected to, or the strongest repeater of those
  // it heard lately, by the last time it heard each. 0 bars: none in half an hour.
  struct Meter { Method method = Method::halow; int bars = 0, rssi = 0; };
  Meter meter(bool halow_linked, uint32_t now) const;
  std::vector<Bytes> signals(uint32_t now);  // also asks for a new look
  bool tower_heard_ = false;  // since the app was last told
  int millivolts_ = 0, solar_volts_ = 0, solar_ma_ = 0;  // solar_volts_: tenths of a volt
  std::string readings_;

 private:
  void listen(uint32_t now);
  void save_pin(uint32_t code);
  struct Network { int khz, width_mhz, rssi; };
  std::map<std::string, Network> networks_;
  bool surveyed_ = false;
  std::string typed_;
  std::map<std::pair<Method, std::string>, Heard> heard_;
  uint32_t newest_ = 0, listened_ = 0;
  Storage& settings_storage_;
  Print settings_print_;
};

class Handset : public DeviceSettings {
 public:
  static constexpr size_t max_ready = 16;
  static constexpr size_t max_frame = 172;  // the same as MeshCore
  static constexpr uint8_t public_channel = Mesh::max_channels, first_group = public_channel + 1;
  static constexpr uint8_t channel_count = first_group + RadioNode::max_groups;

  Handset(Storage& s, RadioNode& node, const Board& board, Print print);
  void start();
  void tick(uint32_t seconds);
  void command(const std::string& line) override;
  void on_print(const std::string& line);    // the node's own output, to copy to the app
  void heard_lora(const Bytes& packet, int snr_times_4, int rssi);  // by this radio's own LoRa

  // The app. One call for each Bluetooth write, and one frame for each notification.
  std::function<void(const Bytes&)> to_app;
  void app_connected(bool yes);
  void from_app(const Bytes& frame);

  // Buttons. The firmware calls these after removing contact bounce.
  void turned_to(size_t position);           // rotary switch, from 0
  void turned_by(int steps);                 // knob
  void send_selected();
  // A recording made on the radio itself. It goes where the talk button is set to.
  void recorded(const Bytes& sound, uint8_t seconds, bool emergency);
  // Live voice instead of a recording: an admin, in an open emergency, talking to everyone.
  bool talks_live() const { return node_.level() == Level::admin && node_.emergency_open() && talk_.type == Place::everyone; }
  void emergency_held();                     // after 3 seconds
  void contact_closed();
  size_t selected() const { return selected_; }
  void set_place(int32_t lat, int32_t lon) { lat_ = lat; lon_ = lon; }  // chosen by its owner
  void measured(int32_t lat, int32_t lon) { set_place(lat, lon); fix_ = {lat, lon, seconds_, true}; phone_fix_ = false; }  // from GPS
  // The phone's GPS, for a radio that has none. It is only used in an emergency.
  void measured_by_phone(int32_t lat, int32_t lon, uint32_t metres, uint32_t seconds_ago);
  bool shares_place() const { return share_; }

  std::function<void(Signal, int)> on_signal;
  std::function<bool(const Incoming&)> on_sound;       // for a speaker on the radio itself. True if it plays
  void set_memory(size_t bytes) { voice_memory_ = bytes; }  // for voice messages that wait for the phone
  std::function<bool(const Bytes&)> lora_send;         // the radio's own LoRa, if it has one
  Mesh mesh;
  BoxUser boxes;                                       // the boxes this person owns or may use

  // False if there is nowhere to send it now.
  bool send_to(const Place& to, const std::string& text);
  const std::vector<ReadyMessage>& ready() const { return ready_; }

 private:
  void do_command(const std::string& line);
  void asked(const std::optional<Mesh::Asked>& a);
  void stats_for_app(uint8_t type);
  void known_box(const BoxUser::Known& k, bool kept);
  void answer_from_box(const PublicKey& box, BoxUser::State s, const std::string& text);
  struct BoxAlert { Arr<16> id; Bytes frame; };
  std::deque<BoxAlert> box_alerts_;                    // until the phone has them
  bool packets_ = false;  // print MeshCore packets for a hub
  struct Expected { uint32_t ack; MessageId id; uint32_t since; };
  struct Repeat { Bytes key; uint32_t ack; };
  struct Upload { MessageId token{}; Id to{}; uint8_t codec = 1, seconds = 0, range = 0; bool emergency = false; uint32_t size = 0; Bytes sound; };

  // Kept here until the phone has taken it.
  struct Held { MessageId id{}; Id from{}; PublicKey key{}; bool person = false; Id to{}; Time sent = 0; std::string name; Bytes content; uint8_t hops = 0; };
  static constexpr size_t max_held = 3;

  // A voice message waits here until the phone has saved it. Only then is its sender told, unless
  // the radio's own speaker played it.
  struct HeldVoice { Incoming message; bool person = false, told = false; int tries = 0; Bytes note; };
  static constexpr uint32_t voice_again = 60;
  static constexpr int voice_tries = 3;                // each time the app opens
  void keep_voice(const Incoming& i, bool heard);
  void next_voice();
  std::optional<uint8_t> place_of(const HeldVoice& v);

  // An admin this radio can call over LoRa with no tower in reach. There is no limit on how many. This is only what
  // a call needs, about 90 bytes each when saved. A whole key is more than twice that, and there can be hundreds.
  struct Admin { PublicKey key{}; std::string name; Id network{}; Time issued = 0, expires = 0; };
  // A call for help over LoRa, to one admin. The words are the same for everyone: help_ below.
  struct Call { PublicKey key{}; std::string name; uint32_t stamp = 0, next = 0; uint8_t tries = 0; std::vector<uint32_t> acks; };
  static constexpr uint8_t call_tries = 5;
  static constexpr uint32_t call_again = 30;
  // Seconds between two calls. After the first ones there is more room, or a network with many admins would fill
  // the channel for minutes: every repeater passes each call on, and nobody else could get through, answers included.
  static constexpr uint32_t call_gap = 2, call_gap_many = 5;
  static constexpr size_t first_calls = 8;
  static constexpr uint32_t save_admins_after = 30;    // many can come at once: one write for all of them
  bool lora_ready() const { return lora_send && (!lora_works || lora_works()); }
  void remember_admin(const Credential& c);
  void load_admins();
  void save_admins();
  void call_over_lora(const std::string& place);
  void call_again_over_lora();

  std::optional<Place> find(const std::string& name);
  void save_ready();
  std::optional<Id> app_place(const uint8_t* p);  // 1 byte, then a person's key
  void offer(const Held& h);
  void hops_for_app(const MessageId& id, uint8_t hops);  // of a recording or a file
  void frame(const Bytes& b) { if (to_app && app_) to_app(b); }
  void ok() { frame({0}); }
  void error(uint8_t code) { frame({1, code}); }
  void message_for_app(const Bytes& b);
  Bytes text_for_app(const PublicKey& from, uint32_t stamp, const std::string& text, Mesh::Heard heard);
  void channel_for_app(uint8_t index, uint32_t stamp, const std::string& text, Mesh::Heard heard);
  void voice_for_app(const Incoming& i);
  void contact_frame(uint8_t code, const MeshContact& c);
  std::vector<MeshContact> everyone();
  std::optional<Id> person_with(const uint8_t* key, size_t n) const;
  int slot_of(const Id& group);
  void send_app_text(const Bytes& f);
  void hopcell_command(const Bytes& f);
  void status_for_app();
  void sent(uint32_t ack, bool flood, uint32_t wait_ms);

  Storage& storage_;
  RadioNode& node_;
  Print print_;
  std::vector<ReadyMessage> ready_;
  size_t selected_ = 0;
  Place talk_{Place::everyone, {}, "Public"};
  std::array<Id, RadioNode::max_groups> slots_{};
  std::map<Id, uint32_t> met_;
  std::deque<Bytes> for_app_, sounds_;
  std::deque<Expected> expected_;
  std::deque<Repeat> repeats_;
  Upload upload_, file_upload_;
  std::string file_name_;
  std::deque<Held> files_;
  std::deque<HeldVoice> voices_;
  size_t voice_memory_ = 1 << 20;
  std::optional<MessageId> voice_going_;               // one at a time: Bluetooth is slow
  uint32_t voice_since_ = 0;
  std::vector<Admin> admins_;                          // kept, so an emergency works with no tower
  uint32_t save_admins_at_ = 0;                        // 0: nothing to save
  std::optional<uint32_t> admins_saved_;
  std::vector<Call> calls_;
  std::string help_;                                   // what the calls say
  uint32_t help_stamp_ = 0, help_since_ = 0;           // the last stamp that was used, and when the calls started
  size_t calls_made_ = 0;
  uint8_t hello_ = 0xFF;                               // the round in which this radio last said who it is
  void announce();
  uint32_t announce_at_ = 0;  // 0: not chosen yet
  uint32_t last_call_ = 0;
  bool app_ = false, hopcell_app_ = false, from_app_ = false;
  uint8_t app_version_ = 0;
  uint32_t seconds_ = 0, last_status_ = 0;
  int32_t lat_ = 0, lon_ = 0;
  bool share_ = false;  // whether adverts say where this radio is. Its owner's choice
  Bytes advert(bool flood) const;
  // An emergency only ever says a place that GPS measured in the last 15 minutes.
  static constexpr uint32_t fix_lasts = 15 * 60;
  struct Fix { int32_t lat = 0, lon = 0; uint32_t at = 0; bool known = false; uint32_t metres = 0; } fix_;  // metres: how exact, or 0
  bool phone_fix_ = false;
  std::string last_fix() const;
};

// The app's side of a tower: commands, status and updates. A tower has no messages of its own.
class TowerPanel : public DeviceSettings {
 public:
  TowerPanel(Storage& s, TowerNode& t, const Board& board, Print print);
  void start();
  void command(const std::string& line) override;
  std::function<void(const Bytes&)> to_app;
  void app_connected(bool yes) { app_ = yes; hopcell_app_ = false; }
  void from_app(const Bytes& frame);
  void on_print(const std::string& line);
  void tick(uint32_t seconds);

 private:
  void frame(const Bytes& b) { if (to_app && app_) to_app(b); }
  void status();
  void do_command(const std::string& line);
  // One line an hour, for a week.
  struct Past { uint32_t at = 0; uint16_t millivolts = 0, solar_volts = 0; int16_t solar_ma = 0; uint8_t battery = 0, connected = 0; int8_t rssi = 0; };
  static constexpr size_t max_past = 7 * 24;
  void remember();
  void check_battery();
  void save_past();
  std::deque<Past> past_;
  uint32_t past_at_ = 0, asked_at_ = 0;
  Arr<32> asked_{};  // the update that the owner was asked about
  void backup();
  uint8_t low_ = 30;  // percent. 0: no alert
  bool told_low_ = false;
  Storage& storage_;
  Print print_;
  TowerNode& tower_;
  bool app_ = false, hopcell_app_ = false;
  uint32_t seconds_ = 0, clock_ = 0;
};

}  // namespace hopcell
