// A pretend network, flash and people, shared by the tests.
#pragma once
#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <iterator>

#include "hopcell/node.h"

using namespace hopcell;

static int failures = 0, checks = 0;
#define CHECK(x) do { checks++; if (!(x)) { failures++; std::printf("  line %d: %s\n", __LINE__, #x); } } while (0)

#ifdef PRETEND_TODAY  // to work together with something that has the real time
static const Time today = PRETEND_TODAY;
#else
static constexpr Time today = 1800000000;
#endif
static const std::string label = "IC: 10224A-026FGH100MH";

// Any bytes: a recording, or a program.
inline Bytes sound_of(size_t n, uint8_t seed) {
  Bytes b(n);
  for (size_t i = 0; i < n; i++) b[i] = uint8_t(i * 7 + i / 251 + seed);
  return b;
}

struct Flash : Storage {
  std::map<std::string, Bytes> data;
  std::map<std::string, int> writes;
  bool broken = false;
  size_t room = SIZE_MAX;  // bytes for everything together
  std::optional<Bytes> get(const char* n) override {
    auto i = data.find(n);
    return i == data.end() ? std::nullopt : std::optional<Bytes>(i->second);
  }
  bool put(const char* n, const Bytes& v) override {
    if (broken) return false;
    size_t used = v.size();
    for (const auto& d : data) if (d.first != n) used += d.second.size();
    if (used > room) return false;
    data[n] = v.empty() ? Bytes{0} : v;  // the board can't save nothing, so it saves one zero
    writes[n]++;
    return true;
  }
};

// Everyone's packets go through here. "all" reaches the tower, like the hello does over HaLow.
struct Air {
  struct Item { Peer from, to; Bytes data; };
  std::deque<Item> queue;
  std::vector<Item> seen;
  std::map<Peer, Node*> nodes;
  std::map<Peer, Peer> home;  // which tower hears a radio's first call; "tower" if not listed
  std::function<bool(const Item&)> lose = [](const Item&) { return false; };
  std::function<void()> each_second;
  uint32_t seconds = 0;

  Send from(const Peer& me) {
    return [this, me](const Peer& to, const Bytes& d) { queue.push_back({me, to != "all" ? to : home.count(me) ? home[me] : "tower", d}); };
  }
  void run(uint32_t for_seconds) {
    for (uint32_t end = seconds + for_seconds; seconds < end;) {
      seconds++;
      if (each_second) each_second();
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
  std::function<bool(const std::string&)> taken;  // true: it was part of an answer to somebody else
  Print print() { return [this](const std::string& s) { if (!taken || !taken(s)) all.push_back(s); }; }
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


// A tower with several people, all joined.
struct Town {
  struct Member { Flash flash; Lines says; HardwareId hw{}; std::unique_ptr<RadioNode> radio; std::unique_ptr<TowerNode> tower; std::string name; };
  World w;
  std::map<std::string, Member> people;

  explicit Town(std::vector<std::string> names) {
    w.air.nodes.erase("radio");
    for (const auto& n : names) add(n);
    w.air.run(5);
    for (auto& p : people) p.second.says.all.clear();
  }
  RadioNode& boot(const std::string& n) {
    Member& m = people[n];
    m.radio = std::make_unique<RadioNode>(m.flash, m.hw, canada::halow_radios[0], "all", w.air.from(n), m.says.print());
    w.air.nodes[n] = m.radio.get();
    m.radio->start();
    m.radio->command("time " + std::to_string(w.time()));
    return *m.radio;
  }
  Id tag(const std::string& n) { return hardware_tag(w.secret, people[n].hw); }
  void add(const std::string& n, Level level = Level::user) {
    Member& m = people[n];
    m.name = n.substr(0, n.find('#'));
    random_bytes(m.hw.data(), m.hw.size());
    auto& r = boot(n);
    r.command("label " + label);
    r.command("owner " + to_hex(w.owner.owner.data(), 32));
    r.command("name " + m.name);
    // Saves the key directly. asks_then_joins covers asking for one.
    m.flash.data["pass"] = issue(w.owner, r.key(), tag(n), Grant{Role::client, level, m.name, 2, 365}, w.time())->encode();
    boot(n);
    w.air.run(2);
  }
  // Another tower. Radios given to it reach only that one.
  TowerNode& tower(const std::string& n) {
    Member& m = people[n];
    m.name = n;
    random_bytes(m.hw.data(), m.hw.size());
    m.tower = std::make_unique<TowerNode>(m.flash, m.hw, canada::halow_radios[0], w.air.from(n), m.says.print());
    w.air.nodes[n] = m.tower.get();
    m.tower->start();
    m.tower->command("time " + std::to_string(w.time()));
    m.tower->command("label " + label);
    const auto c = issue(w.owner, m.tower->key(), tag(n), Grant{Role::tower, Level::none, n, 3, 365}, w.time());
    m.tower->command("setup " + to_hex(w.owner.owner.data(), 32) + " " + to_hex(w.secret.data(), 32) + " " + to_hex(c->encode()));
    return *m.tower;
  }
  TowerNode& tower_at(const std::string& n) { return *people[n].tower; }
  void move(const std::string& radio, const std::string& to) { w.air.home[radio] = to; }
  RadioNode& operator[](const std::string& n) { return *people[n].radio; }
  Lines& says(const std::string& n) { return people[n].says; }
  int count(const std::string& n, const std::string& part) {
    int c = 0;
    for (const auto& l : people[n].says.all) c += l.find(part) != std::string::npos;
    return c;
  }
  void away(const std::string& n) { w.air.nodes.erase(n); }
  void back(const std::string& n) { w.air.nodes[n] = people[n].radio ? static_cast<Node*>(people[n].radio.get()) : people[n].tower.get(); }
};
