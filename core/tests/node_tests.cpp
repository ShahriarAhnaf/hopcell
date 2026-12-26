// Runs the tower and radio programs against each other, through a pretend network and flash.
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <iterator>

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

// A tower with several people, all joined.
struct Town {
  struct Member { Flash flash; Lines says; HardwareId hw{}; std::unique_ptr<RadioNode> radio; std::string name; };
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
  void add(const std::string& n) {
    Member& m = people[n];
    m.name = n.substr(0, n.find('#'));
    random_bytes(m.hw.data(), m.hw.size());
    auto& r = boot(n);
    r.command("label " + label);
    r.command("owner " + to_hex(w.owner.owner.data(), 32));
    r.command("name " + m.name);
    // Saves the key directly. asks_then_joins covers asking for one.
    m.flash.data["pass"] = issue(w.owner, r.key(), tag(n), Grant{Role::client, Level::user, m.name, 2, 365}, w.time())->encode();
    boot(n);
    w.air.run(2);
  }
  RadioNode& operator[](const std::string& n) { return *people[n].radio; }
  Lines& says(const std::string& n) { return people[n].says; }
  int count(const std::string& n, const std::string& part) {
    int c = 0;
    for (const auto& l : people[n].says.all) c += l.find(part) != std::string::npos;
    return c;
  }
  void away(const std::string& n) { w.air.nodes.erase(n); }
  void back(const std::string& n) { w.air.nodes[n] = people[n].radio.get(); }
};

static void private_texts() {
  Town t({"Ana", "Ben", "Cam"});
  CHECK(t.w.tower->connected() == 3);
  t.w.air.seen.clear();
  t["Ana"].command("text ben: Meet at noon: bridge");
  t.w.air.run(5);
  CHECK(t.count("Ben", "[Private] Ana: Meet at noon: bridge") == 1);
  CHECK(t.count("Ana", "Sent to Ben.") == 1 && t.count("Ana", "Delivered to Ben.") == 1);
  CHECK(!t.says("Cam").has("Meet") && !t.w.tower_says.has("Meet"));
  CHECK(t.w.tower->waiting() == 0);
  t.w.air.run(60);
  CHECK(t.count("Ben", "Meet") == 1);
}

static void public_texts() {
  Town t({"Ana", "Ben", "Cam"});
  t["Ana"].command("public Hello all");
  t.w.air.run(5);
  for (const char* n : {"Ben", "Cam"}) CHECK(t.count(n, "[Public - not private] Ana: Hello all") == 1);
  CHECK(t.count("Ana", "Hello") == 0 && t.count("Ana", "Sent to everyone") == 1);
  t.away("Cam");
  t.w.air.run(60);
  t["Ana"].command("public Second");
  t.w.air.run(60);
  t.back("Cam");
  t.w.air.run(60);
  CHECK(t.count("Ben", "Second") == 1 && t.count("Cam", "Second") == 0 && t.w.tower->waiting() == 0);
}

static void texts_are_held() {
  Town t({"Ana", "Ben"});
  t.away("Ben");
  t.w.air.run(60);
  for (int i = 0; i < 6; i++) t["Ana"].command("text Ben: number " + std::to_string(i));
  t.w.air.run(600);
  CHECK(t.count("Ana", "Ben is away") == 6 && t.w.tower->waiting() == 6 && t.count("Ana", "Delivered") == 0);
  t.back("Ben");
  t.w.air.run(60);
  CHECK(t.count("Ben", "[Private]") == 6 && t.count("Ana", "Delivered to Ben.") == 6 && t.w.tower->waiting() == 0);
  int last = -1;
  bool in_order = true;
  for (const auto& l : t.says("Ben").all)
    if (const auto at = l.find("number "); at != std::string::npos) { in_order = in_order && l[at + 7] - '0' == last + 1; last = l[at + 7] - '0'; }
  CHECK(in_order && last == 5);
  CHECK(t.says("Ben").has("minutes ago"));

  // Never collected: dropped after a day, and the sender is told.
  t.away("Ben");
  t.w.air.run(60);
  t["Ana"].command("text Ben: too late");
  t.w.air.run(24 * 3600 + 60);
  CHECK(t.w.tower->waiting() == 0 && t.count("Ana", "Not confirmed: your message to Ben") == 1);
}

static void texts_wait_for_a_tower() {
  Town t({"Ana", "Ben"});
  t.away("tower");
  t.w.air.run(60);
  t["Ana"].command("text Ben: later");
  t["Ana"].command("public nobody hears");
  CHECK(t.count("Ana", "NO TOWER") >= 2);
  t.w.air.run(100);
  t.w.air.nodes["tower"] = t.w.tower.get();
  t.w.air.run(200);
  CHECK(t.count("Ben", "later") == 1 && t.count("Ben", "nobody hears") == 0 && t.count("Ana", "Delivered to Ben.") == 1);
}

static void texts_survive_lost_packets() {
  Town t({"Ana", "Ben"});
  uint32_t n = 7;
  t.w.air.lose = [&n](const Air::Item&) { return ((n = n * 1103515245 + 12345) >> 16) % 3 == 0; };
  for (int i = 0; i < 8; i++) {
    t["Ana"].command("text Ben: a" + std::to_string(i));
    t["Ben"].command("text Ana: b" + std::to_string(i));
    t.w.air.run(20);
  }
  t.w.air.run(300);
  for (int i = 0; i < 8; i++) CHECK(t.count("Ben", ": a" + std::to_string(i)) == 1 && t.count("Ana", ": b" + std::to_string(i)) == 1);
  CHECK(t.count("Ana", "Delivered") == 8 && t.count("Ben", "Delivered") == 8 && t.w.tower->waiting() == 0);
}

static void banned_people_cant_text() {
  Town t({"Ana", "Ben", "Cam"});
  t.away("Cam");
  t.w.air.run(60);
  t["Ben"].command("text Cam: from Ben");
  t["Ana"].command("text Cam: from Ana");
  t.w.air.run(5);
  CHECK(t.w.tower->waiting() == 2);
  const auto n = make_notice(t.w.owner, Action::ban, permanent_id(t["Ben"].key()), t.tag("Ben"), "test", 1, t.w.time());
  t.w.tower->command("notice " + to_hex(n->encode()));
  CHECK(t.w.tower->waiting() == 1);
  t["Ben"].command("text Ana: still here");
  t.w.air.run(200);
  t["Ana"].command("text Ben: hello?");
  t.back("Cam");
  t.w.air.run(200);
  CHECK(!t.says("Ana").has("still here") && !t.says("Ben").has("hello?"));
  CHECK(t.count("Ana", "Not sent") == 1);
  CHECK(t.count("Cam", "from Ana") == 1 && t.count("Cam", "from Ben") == 0);
}

static void banned_tower_serves_nobody() {
  Town t({"Ana", "Ben"});
  t.away("Ben");
  t.w.air.run(60);
  t["Ana"].command("text Ben: hi");
  t.w.air.run(3);
  CHECK(t.w.tower->connected() == 1 && t.w.tower->waiting() == 1);
  const auto n = make_notice(t.w.owner, Action::ban, permanent_id(t.w.tower->key()), hardware_tag(t.w.secret, t.w.tower_hw), "stolen", 1, t.w.time());
  t.w.tower->command("notice " + to_hex(n->encode()));
  t.back("Ben");
  t.w.air.run(200);
  CHECK(t.w.tower->connected() == 0 && t.w.tower->waiting() == 0 && !t.says("Ben").has("hi"));
}

static void names_and_limits() {
  Town t({"Ana", "Ben", "Ben#2"});
  t["Ana"].command("text Ben: which one");
  CHECK(t.count("Ana", "More than one person") == 1);
  t["Ana"].command("text " + request_code(t["Ben#2"].key()) + ": you");
  t.w.air.run(5);
  CHECK(t.count("Ben#2", ": you") == 1 && t.count("Ben", ": you") == 0);
  for (const char* bad : {"text", "text Ben", "text Ben:", "text Ben:   ", "text Zed: hi", "public"}) t["Ana"].command(bad);
  t["Ana"].command("public " + std::string(134, 'x'));
  CHECK(t.count("Ana", "1 to 133") == 2 && t.count("Ana", "Nobody by that name") == 1);
  t["Ana"].command("public " + std::string(133, 'y'));
  t["Ana"].command("public bad\x1b[2Jend");
  t.w.air.run(5);
  CHECK(t.count("Ben", std::string(133, 'y')) == 1 && t.count("Ben", "bad?[2Jend") == 1);

  // Too many at once are slowed down, not lost.
  t.w.air.run(60);
  for (int i = 0; i < 20; i++) t["Ana"].command("public n" + std::to_string(i) + ".");
  t.w.air.run(20);
  CHECK(t.count("Ben", ".") <= 12 && t.says("Ana").has("tower is busy"));
  t.w.air.run(200);
  int got = 0;
  for (int i = 0; i < 20; i++) got += t.count("Ben", ": n" + std::to_string(i) + ".") == 1;
  CHECK(got == 20);
}

static void messages_cant_be_changed_or_faked() {
  const SigningKey a = SigningKey::generate(), b = SigningKey::generate(), c = SigningKey::generate();
  Pass pa, pc;
  pa.key = a.pub;
  pc.key = c.pub;
  const Envelope sent = *private_text(a, b.pub, "secret words", today);
  const Bytes wire = sent.encode();
  CHECK(wire.size() == Envelope::header_size + 32 + 16 + 64 + 12);
  Opened o;
  CHECK(open_message(*Envelope::decode(wire), b, pa, today, o) == Read::ok && o.text == "secret words");
  CHECK(std::search(wire.begin(), wire.end(), o.text.begin(), o.text.end()) == wire.end());
  CHECK(open_message(sent, c, pa, today, o) == Read::not_for_me);
  CHECK(open_message(sent, b, pc, today, o) == Read::wrong_sender);
  CHECK(open_message(sent, b, pa, today + 24 * 3600, o) == Read::expired);
  CHECK(open_message(sent, b, pa, today - 601, o) == Read::expired);
  const Bytes open_wire = public_text(a, "hello", today)->encode();
  for (const Bytes* w : {&wire, &open_wire})
    for (size_t i = 0; i < w->size(); i++)
      for (int bit = 0; bit < 8; bit++) {
        Bytes x = *w;
        x[i] ^= uint8_t(1 << bit);
        const auto e = Envelope::decode(x);
        const bool ok = e && open_message(*e, b, pa, today, o) == Read::ok;
        CHECK(ok == (i == 3));  // only the relay count may change
      }
  // Ben can't pass Ana's text on to someone else as if she had written to them.
  Envelope moved = sent;
  moved.to = permanent_id(c.pub);
  CHECK(open_message(moved, c, pa, today, o) != Read::ok);
  // Cam can't write as Ana.
  Envelope fake = *private_text(c, b.pub, "I am Ana", today);
  fake.from = permanent_id(a.pub);
  CHECK(open_message(fake, b, pa, today, o) != Read::ok);
  Envelope fake_public = *public_text(c, "I am Ana", today);
  fake_public.from = permanent_id(a.pub);
  CHECK(open_message(fake_public, b, pa, today, o) != Read::ok);
  for (int i = 0; i < 3000; i++) {
    Bytes junk(size_t(i % 400));
    random_bytes(junk.data(), junk.size());
    if (junk.size() > 3) { junk[0] = 1; junk[1] = i % 2 ? 1 : 4; junk[2] = i % 3 ? 1 : 0; }
    if (const auto e = Envelope::decode(junk)) open_message(*e, b, pa, today, o);
  }
}

// A member with changed firmware, sending whatever it likes over a real connection.
static void hostile_member() {
  Town t({"Ana", "Ben"});
  World& w = t.w;
  Radio r;
  r.owner = w.owner.owner;
  r.key = SigningKey::generate();
  r.hardware = {7, 7, 7, 7, 7, 7};
  r.credential = issue(w.owner, r.key.pub, hardware_tag(w.secret, r.hardware), Grant{Role::client, Level::user, "Eve", 9, 365}, w.time());
  std::vector<Bytes> back;
  RadioJoin j(r);
  auto put = [&](Packet type, const Bytes& body) { Bytes b{uint8_t(type)}; b.insert(b.end(), body.begin(), body.end()); w.tower->receive("eve", b); };
  auto take = [&] { Bytes b; for (auto& i : w.air.queue) if (i.to == "eve") b = Bytes(i.data.begin() + 1, i.data.end()); w.air.queue.clear(); return b; };
  put(Packet::hello, j.hello());
  Bytes proof;
  CHECK(j.on_reply(take(), w.time(), proof) == Result::ok);
  put(Packet::proof, proof);
  CHECK(j.on_answer(take(), w.time()) == Result::ok);
  Link link(*j.session());
  auto say = [&](Inside kind, const Bytes& body) { Bytes b{uint8_t(kind)}; b.insert(b.end(), body.begin(), body.end()); w.tower->receive("eve", link.pack(b)); };

  // Writing as Ana, an old message, and one to a stranger.
  Envelope e = *public_text(r.key, "I am Ana", w.time());
  e.from = permanent_id(t["Ana"].key());
  say(Inside::text, e.encode());
  say(Inside::text, public_text(r.key, "old", w.time() - 25 * 3600)->encode());
  say(Inside::text, private_text(r.key, SigningKey::generate().pub, "who", w.time())->encode());
  CHECK(w.tower->waiting() == 0);
  // Making Ben's messages disappear.
  t.away("Ben");
  w.air.run(46);
  t["Ana"].command("text Ben: keep me");
  w.air.run(1);
  const size_t held = w.tower->waiting();
  CHECK(held == 1);
  for (const auto& i : w.air.seen) say(Inside::received, i.data);
  for (int i = 0; i < 3000; i++) {
    Bytes junk(size_t(i % 600));
    random_bytes(junk.data(), junk.size());
    say(Inside(i % 8), junk);
  }
  CHECK(w.tower->waiting() == held);
  // Filling the tower: Ana's message must stay.
  for (int i = 0; i < 500; i++) {
    say(Inside::text, private_text(r.key, t["Ben"].key(), "spam", w.time())->encode());
    if (i % 5 == 0) { w.air.seconds += 1; w.tower->tick(w.air.seconds); }
  }
  CHECK(w.tower->waiting() <= held + TowerNode::max_waiting_each);
  w.air.queue.clear();
  t.back("Ben");
  w.air.run(90);
  CHECK(t.count("Ben", "keep me") == 1);
}

int main(int argc, char** argv) {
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
      {"private texts", private_texts},
      {"public texts", public_texts},
      {"texts are held for someone who is away", texts_are_held},
      {"texts wait for a tower", texts_wait_for_a_tower},
      {"texts survive lost packets", texts_survive_lost_packets},
      {"banned people can't text", banned_people_cant_text},
      {"a banned tower serves nobody", banned_tower_serves_nobody},
      {"names and limits", names_and_limits},
      {"messages can't be changed or faked", messages_cant_be_changed_or_faked},
      {"a hostile member", hostile_member},
      {"setup is for this tower only", setup_is_for_this_tower_only}};
  // "hopcell_node_tests 0 4" runs a quarter of them, so they can be run side by side.
  const size_t part = argc > 2 ? size_t(std::atoi(argv[1])) : 0, parts = argc > 2 ? size_t(std::atoi(argv[2])) : 1;
  for (size_t i = part; i < std::size(tests); i += parts) {
    auto& t = tests[i];
    const int before = failures;
    const auto began = std::chrono::steady_clock::now();
    t.run();
    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - began).count();
    std::printf("%s  %s (%lld ms)\n", failures == before ? "ok  " : "FAIL", t.name, static_cast<long long>(ms));
    std::fflush(stdout);
  }
  std::printf("%d checks, %d failed\n", checks, failures);
  return failures ? 1 : 0;
}
