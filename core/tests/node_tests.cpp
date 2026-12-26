// Runs the tower and radio programs against each other, through a pretend network and flash.
#include <cstdio>
#include <deque>

#include "hopcell/node.h"

using namespace hopcell;

static int failures = 0, checks = 0;
#define CHECK(x) do { checks++; if (!(x)) { failures++; std::printf("  line %d: %s\n", __LINE__, #x); } } while (0)

static constexpr Time today = 1800000000;
static const std::string label = "IC: 10224A-026FGH100MH";

struct Flash : Storage {
  std::map<std::string, Bytes> data;
  bool broken = false;
  std::optional<Bytes> get(const char* n) override {
    auto i = data.find(n);
    return i == data.end() ? std::nullopt : std::optional<Bytes>(i->second);
  }
  bool put(const char* n, const Bytes& v) override {
    if (broken) return false;
    data[n] = v;
    return true;
  }
};

// Everyone's packets go through here. "all" reaches the tower, like the hello does over HaLow.
struct Air {
  struct Item { Peer from, to; Bytes data; };
  std::deque<Item> queue;
  std::vector<Item> seen;
  std::map<Peer, Node*> nodes;
  std::function<bool(const Item&)> lose = [](const Item&) { return false; };
  uint32_t seconds = 0;

  Send from(const Peer& me) {
    return [this, me](const Peer& to, const Bytes& d) { queue.push_back({me, to == "all" ? "tower" : to, d}); };
  }
  void run(uint32_t for_seconds) {
    for (uint32_t end = seconds + for_seconds; seconds < end;) {
      seconds++;
      for (auto& n : nodes) n.second->tick(seconds);
      while (!queue.empty()) {
        const Item i = queue.front();
        queue.pop_front();
        seen.push_back(i);
        if (lose(i)) continue;
        auto n = nodes.find(i.to);
        if (n != nodes.end()) n->second->receive(i.from, i.data);
      }
    }
  }
};

struct Lines {
  std::vector<std::string> all;
  Print print() { return [this](const std::string& s) { all.push_back(s); }; }
  bool has(const std::string& part) const {
    for (const auto& l : all) if (l.find(part) != std::string::npos) return true;
    return false;
  }
};

struct World {
  Air air;
  Issuer owner;
  HardwareSecret secret{};
  HardwareId tower_hw{1, 1, 1, 1, 1, 1}, radio_hw{2, 2, 2, 2, 2, 2};
  Flash tower_flash, radio_flash;
  Lines tower_says, radio_says;
  std::unique_ptr<TowerNode> tower;
  std::unique_ptr<RadioNode> radio;

  World() {
    owner.key = SigningKey::generate();
    owner.owner = owner.key.pub;
    random_bytes(secret.data(), secret.size());
    boot_tower();
    tower->command("label " + label);
    tower->command("time " + std::to_string(today));
    const auto c = issue(owner, tower->key(), hardware_tag(secret, tower_hw), Grant{Role::tower, Level::none, "Hill", 1, 365}, today);
    tower->command("setup " + to_hex(owner.owner.data(), 32) + " " + to_hex(secret.data(), 32) + " " + to_hex(c->encode()));
    boot_radio();
    set_up_radio();
  }
  bool boot_tower() {
    tower = std::make_unique<TowerNode>(tower_flash, tower_hw, canada::halow_radios[0], air.from("tower"), tower_says.print());
    air.nodes["tower"] = tower.get();
    return tower->start();
  }
  bool boot_radio() {
    radio = std::make_unique<RadioNode>(radio_flash, radio_hw, canada::halow_radios[0], "all", air.from("radio"), radio_says.print());
    air.nodes["radio"] = radio.get();
    return radio->start();
  }
  Time time() const { return today + air.seconds; }
  void clocks() {
    for (auto& n : air.nodes) n.second->command("time " + std::to_string(time()));
  }
  void set_up_radio() {
    radio->command("label " + label);
    radio->command("owner " + to_hex(owner.owner.data(), 32));
    radio->command("name Ana");
    radio->command("time " + std::to_string(time()));
  }
  Id tag() const { return hardware_tag(secret, radio_hw); }
  void approve() {
    const auto c = issue(owner, radio->key(), tag(), Grant{Role::client, Level::user, "Ana", 2, 365}, time());
    tower->command("approve " + to_hex(c->encode()));
  }
  void notice(Action a) {
    const auto n = make_notice(owner, a, permanent_id(radio->key()), tag(), "test", 1, time());
    tower->command("notice " + to_hex(n->encode()));
  }
  void joined() {
    air.run(3);
    approve();
    air.run(70);
  }
};

static void asks_then_joins() {
  World w;
  w.air.run(3);
  CHECK(!w.radio->connected());
  CHECK(w.radio_says.has("Your code is " + request_code(w.radio->key())));
  w.tower->command("requests");
  CHECK(w.tower_says.has(request_code(w.radio->key())) && w.tower_says.has("\"Ana\""));
  w.approve();
  w.air.run(70);
  CHECK(w.radio->connected() && w.tower->connected() == 1);
  w.air.run(300);
  CHECK(w.radio->connected() && w.tower->connected() == 1);
}

static void silent_until_label_confirmed() {
  World w;
  w.radio_flash.data.erase("label");
  w.tower_flash.data.erase("label");
  w.boot_radio();
  w.boot_tower();
  w.clocks();
  w.air.run(120);
  CHECK(w.air.seen.empty() && !w.radio->may_transmit());
  for (const char* wrong : {"label", "label 10224A-2023FGH100M", "label yes", "label 10224A-026FGH100MH9"}) w.radio->command(wrong);
  CHECK(!w.radio->may_transmit());
  w.radio->command("label ic 10224a-026fgh100mh");
  CHECK(w.radio->may_transmit());
  w.air.run(3);
  CHECK(!w.air.seen.empty());
  // The tower stays silent, even though a radio is calling it.
  for (const auto& i : w.air.seen) CHECK(i.from == "radio");
}

static void only_certified_parts() {
  CHECK(canada::radio_for_driver_file("bcf_fgh100mhaamd.bin"));
  for (const char* f : {"", "bcf_fgh100maamd.bin", "bcf_aw_hm593.bin", "bcf_fgh100mhaamd.bin2", "bcf_mf08651_us.bin"})
    CHECK(!canada::radio_for_driver_file(f));
  for (int n = 0; n < 256; n++)
    if (const auto* c = canada::channel(n)) CHECK(c->centre_khz - c->width_mhz * 500 >= 920000 && c->centre_khz + c->width_mhz * 500 <= 928000);
  CHECK(canada::channel(44) && canada::channel(49));
  CHECK(!canada::channel(28) && !canada::channel(0) && !canada::channel(51));
}

static void ban_disconnects_and_survives() {
  World w;
  w.joined();
  CHECK(w.radio->connected());
  w.notice(Action::ban);
  CHECK(w.tower->connected() == 0);
  w.air.run(120);
  CHECK(!w.radio->connected() && w.radio_says.has("banned"));

  // The tower loses power.
  CHECK(w.boot_tower());
  w.clocks();
  w.air.run(120);
  CHECK(!w.radio->connected() && w.tower->connected() == 0);

  // The radio is wiped.
  w.radio_flash.data.clear();
  w.boot_radio();
  w.set_up_radio();
  w.air.run(120);
  CHECK(!w.radio->connected());
  w.tower_says.all.clear();
  w.tower->command("requests");
  CHECK(w.tower_says.has("0 waiting"));
}

static void restart_keeps_the_network() {
  World w;
  w.joined();
  CHECK(w.boot_tower() && w.boot_radio());
  w.air.run(60);
  CHECK(!w.radio->connected());  // no clock: nobody gets in
  w.clocks();
  w.air.run(10);
  CHECK(w.radio->connected());
}

static void clock_cant_go_behind_a_ban() {
  World w;
  w.joined();
  w.notice(Action::ban);
  w.boot_tower();
  w.tower->command("time " + std::to_string(today - 100000));
  CHECK(w.tower->now() == 0);
  w.tower->command("time 12345");
  CHECK(w.tower->now() == 0);
}

static void damaged_memory_stops_the_tower() {
  World w;
  w.joined();
  w.notice(Action::ban);
  const Bytes good = w.tower_flash.data["notices"];
  CHECK(!good.empty());
  if (good.empty()) return;
  for (size_t cut : {size_t(1), good.size() / 2, good.size() - 1}) {
    w.tower_flash.data["notices"] = Bytes(good.begin(), good.begin() + long(cut));
    CHECK(!w.boot_tower());
    w.clocks();
    const size_t before = w.air.seen.size();
    w.air.run(70);
    for (size_t i = before; i < w.air.seen.size(); i++) CHECK(w.air.seen[i].from == "radio");
  }
  w.tower_flash.data["notices"] = good;
  w.tower_flash.data["pass"].pop_back();
  CHECK(!w.boot_tower());
}

static void a_ban_that_cant_be_saved_is_reported() {
  World w;
  w.joined();
  w.tower_flash.broken = true;
  w.tower_says.all.clear();
  w.notice(Action::ban);
  CHECK(w.tower_says.has("NOT SAVED") && !w.tower_says.has("ok"));
  CHECK(w.tower->connected() == 0);
}

static void lost_packets() {
  World w;
  // Loses about a third, the same ones each time the test runs.
  uint32_t n = 1;
  w.air.lose = [&n](const Air::Item&) { return ((n = n * 1103515245 + 12345) >> 16) % 3 == 0; };
  w.air.run(300);
  w.approve();
  w.air.run(900);
  CHECK(w.radio->connected());
  w.air.lose = [](const Air::Item&) { return true; };
  w.air.run(60);
  CHECK(!w.radio->connected() && w.radio_says.has("NO TOWER") && w.tower->connected() == 0);
  w.air.lose = [](const Air::Item&) { return false; };
  w.air.run(10);
  CHECK(w.radio->connected());
}

static void strangers_cant_disturb() {
  World w;
  w.joined();
  // Every packet so far, sent again from the same and from another address, and rubbish.
  const auto old = w.air.seen;
  for (const auto& i : old)
    for (const Peer& p : {i.from, Peer("stranger")}) w.air.nodes[i.to]->receive(p, i.data);
  for (int i = 0; i < 2000; i++) {
    Bytes b(size_t(i % 300));
    random_bytes(b.data(), b.size());
    if (!b.empty()) b[0] = uint8_t(i % 7);
    w.tower->receive(i % 2 ? "radio" : "stranger" + std::to_string(i), b);
    w.radio->receive(i % 2 ? "tower" : "stranger", b);
  }
  w.air.queue.clear();
  CHECK(w.radio->connected() && w.tower->connected() == 1);
  w.air.run(120);
  CHECK(w.radio->connected() && w.tower->connected() == 1);
}

static void repeated_packets_are_dropped() {
  Session a, b;
  random_bytes(a.send.data(), a.send.size());
  random_bytes(a.receive.data(), a.receive.size());
  b.send = a.receive;
  b.receive = a.send;
  Link from(a), to(b);
  const Bytes one = from.pack({1}), two = from.pack({2}), three = from.pack({3});
  CHECK(to.unpack(one) == Bytes{1});
  CHECK(!to.unpack(one));
  CHECK(to.unpack(three) == Bytes{3});  // two was lost
  CHECK(!to.unpack(two) && !to.unpack(three) && !to.unpack(one));
  Bytes changed = from.pack({4});
  changed[4] ^= 1;  // the number
  CHECK(!to.unpack(changed));
  CHECK(!from.unpack(from.pack({5})));  // sent back to its sender
  CHECK(to.unpack(from.pack({6})) == Bytes{6});
}

static void expired_key_is_dropped() {
  World w;
  w.air.run(3);
  const auto c = issue(w.owner, w.radio->key(), w.tag(), Grant{Role::client, Level::user, "Ana", 2, 1}, w.time());
  w.tower->command("approve " + to_hex(c->encode()));
  w.air.run(70);
  CHECK(w.radio->connected());
  w.tower->command("time " + std::to_string(w.time() + 2 * 86400));
  w.air.run(2);
  CHECK(w.tower->connected() == 0);
}

static void setup_is_for_this_tower_only() {
  World w;
  Flash f;
  Lines says;
  TowerNode t(f, HardwareId{9, 9, 9, 9, 9, 9}, canada::halow_radios[0], w.air.from("other"), says.print());
  CHECK(t.start());
  t.command("time " + std::to_string(today));
  const auto stolen = w.tower_flash.data["pass"];
  t.command("setup " + to_hex(w.owner.owner.data(), 32) + " " + to_hex(w.secret.data(), 32) + " " + to_hex(stolen));
  CHECK(says.has("not for this tower") && !f.data.count("pass"));
  for (const char* junk : {"", " ", "setup", "setup zz zz zz", "approve", "notice 00", "decline x", "requests", "what", "time -1", "time 99999999999"}) t.command(junk);
  CHECK(!f.data.count("pass"));
}

int main() {
  if (!crypto_init()) return 1;
  struct { const char* name; void (*run)(); } tests[] = {
      {"asks for access, then joins and stays", asks_then_joins},
      {"radio stays silent until its label is confirmed", silent_until_label_confirmed},
      {"only certified parts and allowed channels", only_certified_parts},
      {"a ban disconnects, and survives a power cut and a wipe", ban_disconnects_and_survives},
      {"a restart keeps the network", restart_keeps_the_network},
      {"the clock can't go behind a ban", clock_cant_go_behind_a_ban},
      {"damaged memory stops the tower", damaged_memory_stops_the_tower},
      {"a ban that can't be saved is reported", a_ban_that_cant_be_saved_is_reported},
      {"lost packets", lost_packets},
      {"strangers can't disturb a connection", strangers_cant_disturb},
      {"repeated packets are dropped", repeated_packets_are_dropped},
      {"an expired key is dropped", expired_key_is_dropped},
      {"setup is for this tower only", setup_is_for_this_tower_only}};
  for (auto& t : tests) {
    const int before = failures;
    t.run();
    std::printf("%s  %s\n", failures == before ? "ok  " : "FAIL", t.name);
  }
  std::printf("%d checks, %d failed\n", checks, failures);
  return failures ? 1 : 0;
}
