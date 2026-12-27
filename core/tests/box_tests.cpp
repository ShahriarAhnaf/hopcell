// Owner lock, relays and sensors. Most of these try to open a gate that isn't theirs.
#include <set>

#include "hopcell/handset.h"
#include "pretend.h"

struct Phone {
  std::unique_ptr<Handset> h;
  std::vector<Bytes> got;
  std::vector<std::string> lines;
  Phone(Town& t, const std::string& who) {
    h = std::make_unique<Handset>(t.people[who].flash, t[who], esp32s3_board, [this](const std::string& s) { if (!h || !h->box.capture(s)) lines.push_back(s); });
    h->to_app = [this](const Bytes& b) { CHECK(b.size() <= Handset::max_frame); got.push_back(b); };
    h->start();
    h->app_connected(true);
    h->from_app({0xC0});
    got.clear();
  }
};
static std::string hexed(const PublicKey& k) { return to_hex(k.data(), 32); }

// Ana owns the tower "Hill", which has a gate on relay 1. Ben may be let in. Cam is a stranger, and
// Dot is an admin of the network.
struct Gate {
  Town t{{"Ana", "Ben", "Cam"}};
  std::unique_ptr<TowerPanel> p;
  std::vector<std::string> said;
  std::vector<std::pair<size_t, bool>> moves;  // what the relays did
  std::map<std::string, std::unique_ptr<Phone>> phones;
  std::map<std::string, std::pair<BoxUser::State, std::string>> last;
  std::vector<Bytes> alerts;
  std::map<int, Use> uses;

  Gate(bool claim = true) {
    t.add("Dot", Level::admin);
    boot();
    for (const char* n : {"Ana", "Ben", "Cam", "Dot"}) {
      phones[n] = std::make_unique<Phone>(t, n);
      const std::string who = n;
      phones[n]->h->boxes.on_answer = [this, who](const PublicKey&, BoxUser::State s, const std::string& x) { last[who] = {s, x}; };
    }
    if (claim) {
      p->usb_command("claim " + key("Ana") + " Ana");
      p->usb_command("device relay1 21");
      CHECK(ask("Ana", "device relay1 21") == "Saved.");
      ask("Ana", "relay 1 use relay");
      ask("Ana", "relay 1 name Front gate");
    }
  }
  void boot() {
    p = std::make_unique<TowerPanel>(t.w.tower_flash, *t.w.tower, esp32s3_board, [this](const std::string& s) { if (!p || !p->box.capture(s)) said.push_back(s); });
    t.w.tower_says.taken = [this](const std::string& s) { return p && p->box.capture(s); };
    p->start();
    p->box.on_relay = [this](size_t i, bool on) { moves.push_back({i, on}); };
    p->box.on_port = [this](size_t i, Use u, bool) { uses[int(i)] = u; };
    p->box.pin = [this](size_t i) { const Device* d = p->devices.get(("relay" + std::to_string(i + 1)).c_str()); return d ? d->pins[0] : 0; };
    p->box.begin();
    t.w.air.each_second = [this] {
      p->tick(t.w.air.seconds);
      p->box.poll(t.w.air.seconds * 1000);
      for (auto& x : phones) x.second->h->tick(t.w.air.seconds);
    };
  }
  std::string key(const std::string& n) { return hexed(t[n].key()); }
  const PublicKey& box() { return t.w.tower->key(); }
  std::string ask(const std::string& who, const std::string& line, uint32_t wait = 14) {
    last.erase(who);
    phones[who]->h->boxes.order(box(), line);
    for (uint32_t i = 0; i < wait && !last.count(who); i++) t.w.air.run(1);
    return last.count(who) && last[who].first == BoxUser::State::done ? last[who].second : "(none)";
  }
  int opened() const { return int(std::count_if(moves.begin(), moves.end(), [](const auto& m) { return m.second; })); }
};

static void only_over_usb() {
  Gate g(false);
  // Nobody can claim it from a distance, and its relays don't work before somebody has.
  g.p->command("claim " + g.key("Cam") + " Cam");
  CHECK(!g.p->box.claimed() && g.said.back().find("Only over USB") != std::string::npos);
  CHECK(g.ask("Cam", "claim " + g.key("Cam") + " Cam") == "(none)");
  g.p->usb_command("relay 1 on");
  CHECK(g.moves.empty());
  for (const char* bad : {"claim", "claim me", "claim 1234 Ana", "claim zz"}) g.p->usb_command(bad);
  CHECK(!g.p->box.claimed());
  g.p->usb_command("claim " + g.key("Ana") + " Ana");
  CHECK(g.p->box.claimed() && g.p->box.owned_by(g.t["Ana"].key()));
  // Not twice.
  g.p->usb_command("claim " + g.key("Cam") + " Cam");
  CHECK(!g.p->box.owned_by(g.t["Cam"].key()) && g.p->box.owned_by(g.t["Ana"].key()));
  bool wiped = false;
  g.p->box.on_wipe = [&] { wiped = true; };
  g.p->command("wipe everything");
  CHECK(!wiped && g.ask("Ana", "wipe everything") == "Only over USB, at the box." && !wiped);
  g.p->usb_command("wipe");
  CHECK(!wiped);
  g.p->usb_command("wipe everything");
  CHECK(wiped);
}

static void owner_and_friends() {
  Gate g;
  CHECK(g.uses[0] == Use::relay);
  CHECK(g.ask("Ben", "relay 1 on") == "(none)" && !g.opened());
  CHECK(g.ask("Ana", "relay 1 allow " + g.key("Ben") + " Ben") == "Ben may use Front gate.");
  CHECK(g.ask("Ben", "relay 1 on") == "Front gate: on." && g.opened() == 1);
  CHECK(g.ask("Ben", "relay 1 off") == "Front gate: off.");
  // Ben can use it, and nothing more.
  for (const std::string line : {"relay 1 allow " + g.key("Cam") + " Cam", std::string("relay 1 name Mine"), std::string("own name Mine"), "own give " + g.key("Ben") + " Ben",
                                 std::string("own unlock"), std::string("pin"), std::string("device relay1 38"), std::string("restart"), std::string("history"), "own backup " + g.key("Ben") + " Ben"})
    CHECK(g.ask("Ben", line).find("nly the owner") != std::string::npos);
  CHECK(g.ask("Ben", "relay 2 on") == "You may not use that.");
  const std::string seen = g.ask("Ben", "box");
  CHECK(seen.find("port|1|relay|Front gate") != std::string::npos && seen.find("owner|") == std::string::npos && seen.find("may|") == std::string::npos && seen.find("used|") == std::string::npos);
  const std::string all = g.ask("Ana", "box");
  CHECK(all.find("may|1|" + g.key("Ben") + "|Ben") != std::string::npos && all.find("Front gate: on, by Ben") != std::string::npos);
  // Removed: from then on it stays shut.
  const int before = g.opened();
  CHECK(g.ask("Ana", "relay 1 remove " + g.key("Ben")).find("Removed.") == 0);
  CHECK(g.ask("Ben", "relay 1 on") == "(none)" && g.opened() == before);
}

static void removed_with_a_code_in_hand() {
  Gate g;
  g.ask("Ana", "relay 1 allow " + g.key("Ben") + " Ben");
  // Ben has asked for a code, but the order is held back until Ben has been removed.
  std::vector<Air::Item> held;
  bool hold = true;
  g.t.w.air.lose = [&](const Air::Item& i) {
    if (hold && i.from == "Ben" && i.data.size() > 150) { held.push_back(i); return true; }
    return false;
  };
  g.phones["Ben"]->h->boxes.order(g.box(), "relay 1 on");
  g.t.w.air.run(3);
  CHECK(!held.empty());
  g.ask("Ana", "relay 1 remove " + g.key("Ben"));
  hold = false;
  g.t.w.air.run(12);
  CHECK(!g.opened());
}

static void admins_and_strangers() {
  Gate g;
  for (const char* who : {"Cam", "Dot"})
    for (const char* line : {"relay 1 on", "box", "own unlock", "restart"}) CHECK(g.ask(who, line, 12) == "(none)");
  CHECK(!g.opened());
  // A phone that is connected to the tower itself, or a cable, is nobody.
  for (const char* line : {"relay 1 on", "relay 1 use off", "own unlock", "device relay1 off", "lora 910525 62500 8 5 22", "pin 123456", "restart", "setup x", "speed Far", "board remove 01020304", "low off"}) {
    g.p->command(line);
    CHECK(g.said.back().find("nly the owner") != std::string::npos || g.said.back().find("may not") != std::string::npos);
    g.p->usb_command(line);
  }
  CHECK(!g.opened() && g.p->box.claimed() && g.p->devices.get("relay1") && g.p->lora.spreading == 7 && g.p->pin_code != 123456);
  std::vector<Bytes> got;
  g.p->to_app = [&](const Bytes& b) { got.push_back(b); };
  bool restarted = false;
  g.p->on_restart = [&](const std::string&) { restarted = true; };
  g.p->app_connected(true);
  g.p->from_app({19});
  CHECK(!restarted && got.back() == (Bytes{1, 4}));
  // What the network needs still works.
  g.said.clear();
  g.t.w.tower_says.all.clear();
  g.p->command("status");
  CHECK(g.said.empty() && !g.t.w.tower_says.all.empty());
  CHECK(g.t["Cam"].send_text(permanent_id(g.t["Ben"].key()), "hello").has_value());
}

// Someone who hears everything sends it all again, changed or not.
static void copied_orders() {
  Gate g;
  g.ask("Ana", "relay 1 allow " + g.key("Ben") + " Ben");
  std::vector<Bytes> sent;  // what the box was given
  g.t.w.tower->on_box = [&](const Id& from, const Bytes& b) { if (from == permanent_id(g.t["Ben"].key())) sent.push_back(b); g.p->box.receive(from, b); };
  g.ask("Ben", "relay 1 on");
  g.ask("Ana", "relay 1 off");
  const int before = g.opened();
  CHECK(before == 1 && sent.size() >= 2);
  const Id ben = permanent_id(g.t["Ben"].key()), cam = permanent_id(g.t["Cam"].key()), ana = permanent_id(g.t["Ana"].key());
  auto again = [&] { for (const Bytes& b : sent) for (const Id& who : {ben, cam, ana}) g.p->box.receive(who, b); };
  again();                       // at once
  g.t.w.air.run(10);
  again();                       // while the code would still have been good
  g.t.w.air.run(120);
  again();                       // much later
  CHECK(g.opened() == before);
  // Every single bit of a real order, changed.
  Bytes order;
  g.t.w.tower->on_box = [&](const Id& from, const Bytes& b) {
    if (from == ben && b[0] == uint8_t(BoxStep::order)) {
      order = b;
      for (size_t i = 1; i < b.size(); i++) { Bytes x = b; x[i] ^= uint8_t(1 << i % 8); g.p->box.receive(from, x); }
      CHECK(g.opened() == before);
      g.p->box.receive(cam, b);  // the right order, from the wrong person
      CHECK(g.opened() == before);
    }
    g.p->box.receive(from, b);
  };
  CHECK(g.ask("Ben", "relay 1 on") == "Front gate: on.");
  CHECK(!order.empty() && g.opened() == before + 1);
  // The same order twice gets the same answer, and is done once.
  g.p->box.receive(ben, order);
  CHECK(g.opened() == before + 1);
  // It can't be used on another box of the same owner.
  Flash other_flash;
  const SigningKey other = SigningKey::generate();
  int others = 0;
  Box b(other_flash, other, [](const std::string&) {});
  b.on_relay = [&](size_t, bool on) { others += on; };
  b.send = [](const Id&, const Bytes&) {};
  b.usb_command("claim " + g.key("Ben") + " Ben");
  b.order("relay 1 use relay", g.t["Ben"].key());
  b.receive(ben, order);
  CHECK(!others);
  // After a restart too.
  g.boot();
  g.p->box.receive(ben, order);
  CHECK(g.opened() == before + 1);
}

static void late_orders() {
  Gate g;
  std::vector<Bytes> late;
  const Id ana = permanent_id(g.t["Ana"].key());
  g.t.w.tower->on_box = [&](const Id& from, const Bytes& b) { if (b[0] == uint8_t(BoxStep::order)) late.push_back(b); else g.p->box.receive(from, b); };
  CHECK(g.ask("Ana", "relay 1 on", 30) == "(none)" && g.last["Ana"].first == BoxUser::State::no_answer);
  g.t.w.air.run(Box::code_lasts);
  for (const Bytes& b : late) g.p->box.receive(ana, b);
  CHECK(!late.empty() && !g.opened());
}

static void lying_about_who() {
  Gate g;
  // Cam's radio says it is Ana. The tower knows the link belongs to Cam.
  g.t.w.tower->on_box = [&](const Id& from, const Bytes& b) { CHECK(from != permanent_id(g.t["Ana"].key())); g.p->box.receive(from, b); };
  // Someone with a changed radio signs with their own key.
  const SigningKey cam = SigningKey::generate();
  Flash f;
  BoxUser u(f, cam);
  std::vector<Bytes> out;
  u.send = [&](const Id&, const Bytes& b) { out.push_back(b); return true; };
  Bytes code;
  g.p->box.send = [&](const Id&, const Bytes& b) { code = b; };
  u.order(g.box(), "relay 1 on");
  const Id ana = permanent_id(g.t["Ana"].key());
  g.p->box.receive(ana, out.back());
  CHECK(!code.empty());
  u.receive(permanent_id(g.box()), code);
  CHECK(out.back()[0] == uint8_t(BoxStep::order));
  g.p->box.receive(ana, out.back());
  CHECK(!g.opened());
  for (int i = 0; i < 20000; i++) {
    uint8_t n;
    random_bytes(&n, 1);
    Bytes r(n);
    random_bytes(r.data(), r.size());
    if (!r.empty()) r[0] = uint8_t(r[0] % 10);
    g.p->box.receive(ana, r);
    g.phones["Ben"]->h->boxes.receive(permanent_id(g.box()), r);
  }
  CHECK(!g.opened());
}

static void lost_on_the_way() {
  Gate g;
  int n = 0;
  g.t.w.air.lose = [&](const Air::Item& i) { return (i.from == "Ana" || i.to == "Ana") && i.data.size() > 60 && ++n % 3 == 0; };
  CHECK(g.ask("Ana", "relay 1 on", 25) == "Front gate: on.");
  CHECK(g.opened() == 1);
  g.t.w.air.lose = [](const Air::Item&) { return false; };
  std::string big = g.ask("Ana", "device");  // in several parts
  CHECK(big.find("relay3") != std::string::npos);
}

static void pulses_and_restarts() {
  Gate g;
  g.ask("Ana", "relay 1 mode pulse 2");
  CHECK(g.ask("Ana", "relay 1 mode pulse 11").find("Use:") == 0 && g.ask("Ana", "relay 1 mode timed 0").find("Use:") == 0);
  g.moves.clear();
  CHECK(g.ask("Ana", "relay 1 on") == "Front gate: pressed.");
  g.t.w.air.run(4);
  CHECK(g.moves == (std::vector<std::pair<size_t, bool>>{{0, true}, {0, false}}) && !g.p->box.port(0).on);
  g.ask("Ana", "relay 1 mode switch");
  g.ask("Ana", "relay 1 on");
  g.t.w.air.run(100);
  CHECK(g.p->box.port(0).on);
  g.boot();
  CHECK(!g.p->box.port(0).on && g.p->box.port(0).name == "Front gate" && g.p->box.owned_by(g.t["Ana"].key()));
  // No pin, no relay.
  g.ask("Ana", "relay 2 use relay");
  CHECK(g.ask("Ana", "relay 2 on") == "Relay 2 has no pin yet.");
}

static void damaged() {
  Gate g;
  Bytes& saved = g.t.w.tower_flash.data["box"];
  saved.resize(saved.size() - 3);
  g.boot();
  // Not free for the next person to claim, and nobody gets in.
  CHECK(g.p->box.claimed() && !g.p->box.owned_by(g.t["Ana"].key()));
  g.p->usb_command("claim " + g.key("Cam") + " Cam");
  CHECK(!g.p->box.owned_by(g.t["Cam"].key()) && g.ask("Ana", "relay 1 on") == "(none)" && !g.opened());
}

static void handing_over() {
  Gate g;
  g.ask("Ana", "relay 1 allow " + g.key("Ben") + " Ben");
  CHECK(g.ask("Ana", "own backup " + g.key("Dot") + " Dot").find("Backup owner saved") == 0);
  CHECK(g.ask("Dot", "relay 1 on") == "Front gate: on.");
  CHECK(g.ask("Ana", "own remove " + g.key("Dot")).find("no longer") != std::string::npos);
  CHECK(g.ask("Dot", "relay 1 on") == "(none)");
  CHECK(g.ask("Ana", "own remove " + g.key("Ana")).find("needs an owner") != std::string::npos);
  CHECK(g.ask("Ana", "own give " + g.key("Cam") + " Cam") == "It now belongs to Cam.");
  const int n = g.opened();
  CHECK(g.ask("Ana", "relay 1 on") == "(none)" && g.ask("Ben", "relay 1 on") == "(none)" && g.opened() == n);
  CHECK(g.ask("Cam", "relay 1 on") == "Front gate: on.");
  CHECK(g.ask("Cam", "own unlock").find("Unlocked") == 0);
  CHECK(!g.p->box.port(0).on && !g.p->box.claimed());
  const int m = g.opened();
  g.p->usb_command("relay 1 on");
  CHECK(g.opened() == m && g.ask("Cam", "relay 1 on") == "(none)");
}

// Ana loses her radio. Cam plays the new one, and then somebody who found or copied things.
static void recovery_code() {
  Gate g;
  const auto code_in = [](const std::string& s) { return s.rfind("code|", 0) == 0 ? s.substr(70, 40) : std::string(); };
  g.ask("Ana", "relay 1 allow " + g.key("Ben") + " Ben");
  CHECK(g.ask("Ana", "own backup " + g.key("Dot") + " Dot").find("saved") != std::string::npos);
  // Only an owner gets it, and only once. The tower doesn't keep it.
  for (const char* who : {"Ben", "Cam"}) CHECK(code_in(g.ask(who, "own code")).empty());
  g.said.clear();
  g.p->command("own code");
  for (const auto& l : g.said) CHECK(l.find("code|") == std::string::npos);
  const std::string first = code_in(g.ask("Ana", "own code"));
  CHECK(first.size() == 40 && RecoveryCode::key(first));
  const std::string report = g.ask("Ana", "box");
  CHECK(report.find("recovery|1") != std::string::npos && report.find(first) == std::string::npos && g.ask("Ben", "box").find("recovery|") == std::string::npos);
  const Bytes raw = *from_hex(first);
  for (const auto& f : g.t.w.tower_flash.data) {
    CHECK(std::search(f.second.begin(), f.second.end(), raw.begin(), raw.end()) == f.second.end());
    CHECK(std::search(f.second.begin(), f.second.end(), first.begin(), first.end()) == f.second.end());
  }
  // A new one ends the one before. Wrong ones do nothing.
  const std::string code = code_in(g.ask("Ana", "own code"));
  CHECK(code != first && g.ask("Cam", "recover " + first + " Ana").find("not the newest") != std::string::npos);
  CHECK(g.ask("Cam", "recover " + RecoveryCode::make() + " Ana").find("not the newest") != std::string::npos);
  CHECK(g.ask("Cam", "recover 1234 Ana") == "That is not a recovery code.");
  CHECK(g.p->box.owned_by(g.t["Ana"].key()) && !g.p->box.owned_by(g.t["Cam"].key()));
  // The right one works, also after a restart. It never goes over the air.
  g.boot();
  g.t.w.air.run(5);
  g.t.w.air.seen.clear();
  const uint32_t before = g.t.w.air.seconds;
  CHECK(g.ask("Cam", "recover " + code + " Ana").find("It is yours again") == 0 && g.t.w.air.seconds - before < 14);
  for (const auto& i : g.t.w.air.seen) CHECK(std::search(i.data.begin(), i.data.end(), code.begin(), code.end()) == i.data.end());
  // The lost radio is out. The backup owner and the people on the lists stay.
  CHECK(g.p->box.owned_by(g.t["Cam"].key()) && !g.p->box.owned_by(g.t["Ana"].key()) && g.p->box.owned_by(g.t["Dot"].key()) && g.p->box.may_use(g.t["Ben"].key(), 0));
  CHECK(g.ask("Ana", "relay 1 on") == "(none)" && g.ask("Cam", "relay 1 on") == "Front gate: on.");
  // Used up.
  CHECK(g.ask("Ana", "recover " + code + " Ana") == "(none)" && !g.p->box.owned_by(g.t["Ana"].key()));
  // Whoever gives the tower away, or is removed, can't take it back.
  std::string old = code_in(g.ask("Dot", "own code"));
  CHECK(old.size() == 40 && g.ask("Cam", "own remove " + g.key("Dot")).find("no longer") != std::string::npos);
  CHECK(g.ask("Dot", "recover " + old + " Dot") == "(none)" && !g.p->box.owned_by(g.t["Dot"].key()));
  old = code_in(g.ask("Cam", "own code"));
  CHECK(old.size() == 40 && g.ask("Cam", "own give " + g.key("Ben") + " Ben") == "It now belongs to Ben.");
  CHECK(g.ask("Cam", "recover " + old + " Cam") == "(none)" && g.p->box.owned_by(g.t["Ben"].key()));
  // Over USB, for a tower that no radio reaches.
  const std::string usb = code_in(g.ask("Ben", "own code"));
  g.p->usb_command("recover " + old + " " + g.key("Ana") + " Ana");
  CHECK(!g.p->box.owned_by(g.t["Ana"].key()));
  g.p->usb_command("recover " + usb + " " + g.key("Ana") + " Ana");
  CHECK(g.p->box.owned_by(g.t["Ana"].key()) && !g.p->box.owned_by(g.t["Ben"].key()));
  // Copied from the air and sent again: nothing. Somebody who asks all day doesn't stop the owner.
  const std::string last = code_in(g.ask("Ana", "own code"));
  g.t.w.air.seen.clear();
  CHECK(g.ask("Cam", "recover " + last + " Cam").find("It is yours") == 0);
  const auto copied = g.t.w.air.seen;
  CHECK(g.ask("Cam", "own give " + g.key("Ana") + " Ana").find("belongs to Ana") != std::string::npos);
  g.t.w.air.run(70);
  for (const auto& i : copied) if (i.to == "tower") g.t.w.tower->receive(i.from, i.data);
  g.t.w.air.run(5);
  CHECK(g.p->box.owned_by(g.t["Ana"].key()) && !g.p->box.owned_by(g.t["Cam"].key()));
}

static void finding_and_alerts() {
  Gate g;
  g.ask("Ana", "own name Barn");
  g.ask("Ana", "relay 2 use sensor");
  g.ask("Ana", "relay 2 opened door open");
  g.ask("Ana", "relay 2 closed -");
  g.ask("Ana", "relay 2 gap 5");
  g.ask("Ana", "relay 2 allow " + g.key("Ben") + " Ben");
  for (const char* n : {"Ana", "Ben", "Cam"}) { g.phones[n]->got.clear(); g.phones[n]->h->from_app({0xE1}); }
  g.t.w.air.run(2);
  auto found = [&](const std::string& n) { for (const Bytes& b : g.phones[n]->got) if (b[0] == 0xE1) return b; return Bytes{}; };
  const Bytes a = found("Ana"), b = found("Ben");
  CHECK(a.size() == 43 && a[1] == 3 && a[2] == 3 && std::string(a.begin() + 39, a.end()) == "Barn");
  CHECK(b.size() == 43 && b[1] == 2 && b[2] == 2 && found("Cam").empty());
  auto alerts = [&](const std::string& n) { int c = 0; for (const Bytes& x : g.phones[n]->got) c += x[0] == 0xE5; return c; };
  g.p->box.sensor(1, true);   // how it is at the start
  g.p->box.sensor(1, false);
  g.t.w.air.run(3);
  // Only from a box that was kept.
  CHECK(!alerts("Ana") && !alerts("Ben"));
  for (const char* n : {"Ana", "Ben"}) { Bytes k{0xE4}; k.insert(k.end(), g.box().begin(), g.box().end()); k.push_back(1); g.phones[n]->h->from_app(k); }
  g.t.w.air.run(8);
  CHECK(alerts("Ana") == 1 && alerts("Ben") == 1 && !g.p->box.alerts_waiting());
  // Not again within 5 minutes, and closing has no words.
  for (int i = 0; i < 10; i++) { g.p->box.sensor(1, true); g.p->box.sensor(1, false); }
  g.t.w.air.run(60);
  CHECK(alerts("Ana") == 1);
  g.p->box.sensor(1, true);
  g.t.w.air.run(320);
  g.p->box.sensor(1, false);
  g.t.w.air.run(3);
  CHECK(alerts("Ana") == 2);
  // Waits for a person who is away.
  g.t.away("Ben");
  g.p->box.sensor(1, true);
  g.t.w.air.run(320);
  g.p->box.sensor(1, false);
  g.t.w.air.run(300);
  CHECK(g.p->box.alerts_waiting() == 1 && alerts("Ben") == 2);
  g.t.back("Ben");
  g.t.w.air.run(200);
  CHECK(alerts("Ben") == 3 && !g.p->box.alerts_waiting());
  // The phone gets it again until it says it has it.
  const Bytes last = [&] { Bytes x; for (const Bytes& y : g.phones["Ben"]->got) if (y[0] == 0xE5) x = y; return x; }();
  g.phones["Ben"]->got.clear();
  g.phones["Ben"]->h->from_app({0xC0});
  CHECK(alerts("Ben") == 3);
  Bytes have{0xE5};
  have.insert(have.end(), last.begin() + 7, last.begin() + 23);
  g.phones["Ben"]->h->from_app(have);
  g.phones["Ben"]->got.clear();
  g.phones["Ben"]->h->from_app({0xC0});
  CHECK(alerts("Ben") == 2);
}

static void across_towers() {
  Gate g;
  g.t.tower("Far");
  g.t.tower_at("Far").link_to("tower");
  g.t.w.air.run(5);
  g.t.away("Ana");
  g.t.w.air.run(100);
  g.t.move("Ana", "Far");
  g.t.back("Ana");
  g.t.boot("Ana");
  g.phones["Ana"] = std::make_unique<Phone>(g.t, "Ana");
  g.phones["Ana"]->h->boxes.on_answer = [&](const PublicKey&, BoxUser::State s, const std::string& x) { g.last["Ana"] = {s, x}; };
  g.t.w.air.run(10);
  CHECK(g.ask("Ana", "relay 1 on") == "Front gate: on.");
  const std::string s = g.ask("Ana", "speed");
  CHECK(s.find("beside|Far") != std::string::npos);
}

static void a_locked_radio() {
  Town t({"Ana", "Ben"});
  Phone a(t, "Ana");
  int moves = 0;
  a.h->box.on_relay = [&](size_t, bool on) { moves += on; };
  a.h->box.pin = [](size_t) { return 21; };
  a.h->usb_command("claim me");
  a.h->command("relay 1 use relay");
  a.h->command("relay 1 on");
  CHECK(moves == 1);
  // Its own phone is its owner.
  Bytes o{0xE2};
  o.insert(o.end(), t["Ana"].key().begin(), t["Ana"].key().end());
  for (char c : std::string("relay 1 off")) o.push_back(uint8_t(c));
  a.h->from_app(o);
  CHECK(a.got.back()[0] == 0xE3 && a.got.back()[7] == 2 && std::string(a.got.back().begin() + 8, a.got.back().end()) == "Relay 1: off.");
  // Locked to somebody else, it can be used but not changed.
  Phone b(t, "Ben");
  b.h->usb_command("claim " + hexed(t["Ana"].key()) + " Ana");
  b.got.clear();
  b.h->from_app({12, 10});
  CHECK(b.got.back() == (Bytes{1, 4}) && b.h->lora.power_dbm == 22);
  b.h->command("lora 910525 62500 8 5 22");
  b.h->command("leave");
  CHECK(b.h->lora.spreading == 7);
  t.w.air.run(3);
  CHECK(t["Ben"].connected() && t["Ben"].send_text(permanent_id(t["Ana"].key()), "hi").has_value());
}

// The app's side of the signal map, and how it gets from tower to tower.
static Square square_at(int32_t y, int32_t x, uint8_t kinds, int8_t snr, uint8_t who, uint16_t day = uint16_t(today / 86400)) {
  Square s;
  s.y = y; s.x = x; s.kinds = kinds; s.snr = snr; s.day = day;
  s.who = {who, 0, 0}; s.who_size = 1;
  return s;
}
static Bytes give_of(uint8_t number, const std::vector<Square>& all) {
  Writer w;
  w.u8(0xE7); w.u8(uint8_t(MapStep::give)); w.u8(number);
  for (const Square& s : all) s.write(w);
  return w.out;
}
static Bytes ask_of(uint8_t part, uint32_t check) {
  Writer w;
  w.u8(0xE7); w.u8(uint8_t(MapStep::ask)); w.u8(part); w.u32(check);
  return w.out;
}

static void signal_map_through_a_radio() {
  Town t({"Ana", "Ben"});
  Phone a(t, "Ana"), b(t, "Ben");
  const auto say = [&](Phone& p, const Bytes& f) { p.got.clear(); p.h->from_app(f); t.w.air.run(1); };
  // Every square of one part, and enough of them that Bluetooth needs several frames.
  std::vector<Square> all;
  for (int32_t x = -80000; all.size() < 100; x++)
    if (SignalMap::part_of(56700, x) == 3) all.push_back(square_at(56700, x, Square::heard, 20, 0x11));
  for (size_t i = 0; i < all.size(); i += 12) {
    say(a, give_of(uint8_t(i / 12 + 1), {all.begin() + std::ptrdiff_t(i), all.begin() + std::ptrdiff_t(std::min(all.size(), i + 12))}));
    CHECK(a.got.back() == (Bytes{0xE7, uint8_t(MapStep::taken), uint8_t(i / 12 + 1), 0}));
  }
  CHECK(t.w.tower->signal_map().size() == 100);
  say(b, ask_of(3, 0));
  SignalMap copy;
  for (const Bytes& f : b.got) {
    CHECK(f.size() <= Handset::max_frame);
    if (f[0] == 0xE7 && f[1] == uint8_t(MapStep::here)) copy.load(Bytes(f.begin() + 3, f.end()));
  }
  CHECK(b.got.back() == (Bytes{0xE7, uint8_t(MapStep::end), 3, 0, 100, 0}));
  CHECK(copy.size() == 100 && copy.check(3) == t.w.tower->signal_map().check(3));
  // It has it all now, so nothing more comes.
  say(b, ask_of(3, copy.check(3)));
  CHECK(b.got.back() == (Bytes{0xE7, uint8_t(MapStep::end), 3, 0xFF, 0xFF, 0}));
  // Squares that can't exist, half a square, and steps that only towers may send.
  const size_t had = t.w.tower->signal_map().size();
  say(a, give_of(9, {square_at(200000, 0, 1, 0, 1), square_at(5, 5, 0, 0, 1), square_at(5, 6, 1, 0, 1, uint16_t(today / 86400 + 9))}));
  Bytes half = give_of(9, {square_at(1, 1, 1, 0, 1)});
  half.pop_back();
  say(a, half);
  CHECK(a.got.back() == (Bytes{0xE7, uint8_t(MapStep::taken), 9, uint8_t(MapAnswer::bad)}));
  Bytes here = give_of(9, {square_at(1, 1, 1, 0, 1)});
  here[1] = uint8_t(MapStep::here);
  say(a, here);
  CHECK(t.w.tower->signal_map().size() == had);
  // The owner of the tower doesn't want it.
  t.w.tower->command("map off");
  say(b, ask_of(3, 0));
  CHECK(b.got.back() == (Bytes{0xE7, uint8_t(MapStep::end), 3, 0, 0, uint8_t(MapAnswer::off)}));
  say(a, give_of(7, {all[0]}));
  CHECK(a.got.back() == (Bytes{0xE7, uint8_t(MapStep::taken), 7, uint8_t(MapAnswer::off)}) && t.w.tower->signal_map().size() == 0);
}

static void bulletin_board() {
  Town t({"Ana", "Ben"});
  Phone a(t, "Ana"), b(t, "Ben");
  auto notes = [&](Phone& p) { std::vector<Bytes> v; for (const Bytes& x : p.got) if (x[0] == 0xE6 && x[1] == 4) v.push_back(x); return v; };
  auto post = [&](Phone& p, const std::string& s, uint8_t days = 7) { Bytes f{0xE6, 2, days}; f.insert(f.end(), s.begin(), s.end()); p.got.clear(); p.h->from_app(f); t.w.air.run(1); return p.got.back(); };
  CHECK(post(a, "Water at the spring") == (Bytes{0xE6, 5, 0}));
  b.h->from_app({0xE6, 1});
  t.w.air.run(1);
  const auto n = notes(b);
  CHECK(n.size() == 1 && !n[0][14] && std::string(n[0].end() - 19, n[0].end()) == "Water at the spring");
  // Only its writer, or the tower's owner, takes it away.
  Bytes gone{0xE6, 3};
  gone.insert(gone.end(), n[0].begin() + 2, n[0].begin() + 6);
  b.got.clear();
  b.h->from_app(gone);
  t.w.air.run(1);
  CHECK(b.got.back() == (Bytes{0xE6, 5, 3}) && notes(b).size() == 1);
  for (int i = 0; i < 4; i++) post(a, "note", 1);
  CHECK(post(a, "one too many") == (Bytes{0xE6, 5, 1}));
  CHECK(post(b, "too long", 31) == (Bytes{0xE6, 5, 4}));
  t.w.boot_tower();
  t.w.tower->command("time " + std::to_string(t.w.time()));
  t.w.air.run(100);
  b.got.clear();
  b.h->from_app({0xE6, 1});
  t.w.air.run(1);
  CHECK(notes(b).size() == 5);
  t.w.air.run(86400);
  b.got.clear();
  b.h->from_app({0xE6, 1});
  t.w.air.run(1);
  CHECK(notes(b).size() == 1);
  a.h->from_app(gone);
  t.w.air.run(1);
  CHECK(notes(a).empty() || a.got.back() == (Bytes{0xE6, 5, 0}));
}

static void link_speed() {
  std::map<std::string, SpeedTest> s;
  std::deque<std::tuple<std::string, std::string, Bytes>> q;
  std::vector<std::string> said;
  int n = 0;
  for (const char* me : {"a", "b"}) {
    const std::string from = me;
    s[from].send = [&, from](const std::string& to, const Bytes& b) { if (b.size() < 100 || ++n % 10) q.push_back({from, to, b}); };
    s[from].done = [&, from](const std::string& l) { said.push_back(from + ":" + l); };
  }
  CHECK(s["a"].start("b", "Hill") && !s["a"].start("b", "Hill"));
  uint32_t ms = 1000;
  for (; ms < 30000 && said.empty(); ms++) {
    for (auto& x : s) x.second.poll(ms);
    for (int i = 0; i < 1 && !q.empty(); i++) { const auto x = q.front(); q.pop_front(); s[std::get<1>(x)].receive(std::get<0>(x), std::get<2>(x)); }
  }
  CHECK(said.size() == 1 && said[0].find("a:Hill|") == 0 && said[0].find("|10|") != std::string::npos);
  CHECK(!s["a"].running() && !s["b"].running());
  // Nobody there.
  said.clear();
  CHECK(s["a"].start("nobody", "Far"));
  for (const uint32_t end = ms + 30000; ms < end; ms++) s["a"].poll(ms);
  CHECK(said.size() == 1 && said[0].find("No answer from Far") != std::string::npos && !s["a"].running());
}

static void held_meshcore() {
  Town t({"Ana", "Ben"});
  Phone a(t, "Ana"), b(t, "Ben");
  std::vector<std::string> texts;
  b.h->mesh.on_text = [&](const MeshContact&, uint32_t, const std::string& s, Mesh::Heard) { texts.push_back(s); };
  a.h->mesh.learn(b.h->mesh.advert("Ben", true));
  b.h->mesh.learn(a.h->mesh.advert("Ana", true));
  t.away("Ben");
  t.w.air.run(100);
  a.h->mesh.send_text(t["Ben"].key(), "while you were away", today + 5);
  t.w.air.run(5);
  CHECK(texts.empty());
  t.back("Ben");
  t.w.air.run(100);
  CHECK(texts == std::vector<std::string>{"while you were away"});
}

static void quietest_channel() {
  Gate g;
  bool looked = false;
  g.p->on_survey = [&] { return looked = true; };
  CHECK(g.ask("Ana", "code 12") == "Use: code <a key>" && g.ask("Ana", "code " + std::string(64, 'a')).size() == 11);
  CHECK(g.ask("Ana", "quiet") == "Use: quiet scan" && g.ask("Ana", "quiet scan").find("Looking") == 0 && looked);
  g.p->saw_network("a", 924000, 8, -80);
  g.p->saw_network("b", 921500, 1, -60);
  g.p->saw_network("c", 921000, 2, -90);
  const std::string q = g.ask("Ana", "quiet");
  CHECK(q.find("quiet|44|8|924000|3|-60") != std::string::npos && q.find("quiet|39|1|921500|3|-60") != std::string::npos);
  CHECK(q.find("quiet|37|1|920500|2|-80") != std::string::npos && q.find("quiet|49|1|926500|1|-80") != std::string::npos);
}

static void battery_and_history() {
  Gate g;
  Bytes k{0xE4};
  k.insert(k.end(), g.box().begin(), g.box().end());
  k.push_back(1);
  g.phones["Ana"]->h->from_app({0xE1});
  g.t.w.air.run(2);
  g.phones["Ana"]->h->from_app(k);
  g.phones["Ana"]->got.clear();
  g.p->set_battery(3650);
  g.p->set_readings("Solar or battery 13.2 V, 250.5 mA");
  g.t.w.tower->set_battery(28);
  g.t.w.air.run(70);
  int low = 0;
  for (const Bytes& b : g.phones["Ana"]->got) low += b[0] == 0xE5 && std::string(b.begin(), b.end()).find("Low battery: 28%") != std::string::npos;
  CHECK(low == 1);
  g.t.w.air.run(3700);
  const std::string h = g.ask("Ana", "history");
  CHECK(h.find("past|") == 0 && h.find("|3650|28|132|250|") != std::string::npos);
  CHECK(g.ask("Ana", "low 5").find("Use:") == 0 && g.ask("Ana", "low 40") == "low|40" && g.ask("Ana", "low off") == "low|0");
}

// The app's tools, with a pretend repeater that follows MeshCore's rules.
static void questions_for_repeaters() {
  Town t({"Ana"});
  Phone a(t, "Ana");
  std::vector<Bytes> air;
  a.h->lora_send = [&](const Bytes& b) { air.push_back(b); return true; };
  a.h->lora_works = [] { return true; };
  a.h->lora_stats = [] { LoraStats s; s.noise = -112; s.rssi = -80; s.snr_times_4 = 26; s.sent = 5; s.heard = 9; return s; };
  auto ask = [&](const Bytes& f) { a.got.clear(); air.clear(); a.h->from_app(f); return a.got.empty() ? Bytes{} : a.got[0]; };
  CHECK(ask({56, 1}) == (Bytes{24, 1, 0x90, 0xFF, 0xB0, 26, 0, 0, 0, 0, 0, 0, 0, 0}));
  CHECK(ask({56, 0}).size() == 11 && ask({56, 2}).size() == 30 && ask({56, 3}) == (Bytes{1, 6}));
  // Trace: out over 7 and 9, and home when both have added how well they heard it.
  const Bytes sent = ask({36, 1, 2, 3, 4, 0, 0, 0, 0, 0, 7, 9});
  CHECK(sent[0] == 6 && Bytes(sent.begin() + 2, sent.begin() + 6) == (Bytes{1, 2, 3, 4}) && air.size() == 1);
  Bytes tr = air[0];
  CHECK(tr == (Bytes{9 << 2 | 2, 0, 1, 2, 3, 4, 0, 0, 0, 0, 0, 7, 9}));
  auto along = [&](std::vector<uint8_t> snrs) { Bytes x{tr[0], uint8_t(snrs.size())}; x.insert(x.end(), snrs.begin(), snrs.end()); x.insert(x.end(), tr.begin() + 2, tr.end()); return x; };
  a.got.clear();
  a.h->heard_lora(along({40}), 30, -70);  // on its way
  CHECK(a.got.size() == 1 && a.got[0][0] == 0x88 && a.got[0][1] == 30 && int8_t(a.got[0][2]) == -70);
  a.h->heard_lora(along({40, 20}), 12, -90);
  CHECK(a.got.back() == (Bytes{0x89, 0, 2, 0, 1, 2, 3, 4, 0, 0, 0, 0, 7, 9, 40, 20, 12}));
  CHECK(ask({36, 1, 2, 3, 4, 0, 0, 0, 0, 1, 7, 9, 3})[0] == 1);
  // Who is near.
  CHECK(ask({55, 0x80, 4, 1, 2, 3, 4}) == Bytes{0} && air[0] == (Bytes{11 << 2 | 2, 0, 0x80, 4, 1, 2, 3, 4}));
  CHECK(ask({55, 0x10, 4}) == (Bytes{1, 6}));
  Bytes here{11 << 2 | 2, 0, 0x92, 20, 1, 2, 3, 4};
  here.resize(8 + 32, 7);
  a.h->heard_lora(here, 16, -88);
  CHECK(a.got.back()[0] == 0x8E && a.got.back()[1] == 16 && a.got.back()[3] == 0 && a.got.back()[4] == 0x92);
  // Regions of a repeater that isn't a contact: asked directly, and it answers.
  const SigningKey rep = SigningKey::generate();
  Bytes q{57};
  q.insert(q.end(), rep.pub.begin(), rep.pub.end());
  q.insert(q.end(), {1, 0});
  const Bytes s = ask(q);
  CHECK(s[0] == 6 && s[1] == 0 && air.size() == 1 && air[0][0] == (7 << 2 | 2) && air[0][1] == 0 && air[0][2] == rep.pub[0]);
  PublicKey who;
  std::copy(air[0].begin() + 3, air[0].begin() + 35, who.begin());
  CHECK(who == t["Ana"].key());
  const auto secret = shared_secret(exchange_key_of(rep), *exchange_key_of(who));
  const auto plain = mesh_crypto::unlock(*secret, air[0].data() + 35, air[0].size() - 35);
  CHECK(plain && Bytes(plain->begin(), plain->begin() + 4) == Bytes(s.begin() + 2, s.begin() + 6) && (*plain)[4] == 1);
  auto reply = [&](uint8_t type, Bytes inside) {
    Bytes b{uint8_t(type << 2 | 1), 0, who[0], rep.pub[0]};
    const Bytes l = mesh_crypto::lock(*secret, inside);
    b.insert(b.end(), l.begin(), l.end());
    return b;
  };
  Bytes in(s.begin() + 2, s.begin() + 6);
  for (char c : std::string("CLCK*,lakes")) in.push_back(uint8_t(c));
  const size_t contacts = a.h->mesh.contacts().size();
  a.got.clear();
  Bytes wrong = in;
  wrong[0] ^= 1;
  a.h->heard_lora(reply(1, wrong), 10, -90);
  CHECK(a.got.back()[0] == 0x88);
  a.h->heard_lora(reply(1, in), 10, -90);
  CHECK(a.got.back()[0] == 0x8C && std::string(a.got.back().begin() + 6, a.got.back().begin() + 17) == "CLCK*,lakes");
  CHECK(a.h->mesh.contacts().size() == contacts);
  // The ways to a contact and back.
  Bytes w{52, 0};
  w.insert(w.end(), rep.pub.begin(), rep.pub.end());
  CHECK(ask(w) == (Bytes{1, 2}));
  MeshContact c;
  c.key = rep.pub;
  c.name = "Hilltop";
  c.type = 2;
  a.h->mesh.put(c);
  const Bytes f = ask(w);
  CHECK(f[0] == 6 && f[1] == 1 && air[0][0] == 1);
  Bytes way{2, 5, 6, 1};
  way.insert(way.end(), f.begin() + 2, f.begin() + 6);
  way.insert(way.end(), {1, 2, 3});
  Bytes back = reply(8, way);
  back[1] = 1;
  back.insert(back.begin() + 2, 6);
  air.clear();
  a.h->heard_lora(back, 10, -90);
  Bytes want{0x8D, 0};
  want.insert(want.end(), rep.pub.begin(), rep.pub.begin() + 6);
  want.insert(want.end(), {2, 5, 6, 1, 6});
  CHECK(a.got.back() == want && air.empty() && a.h->mesh.find(rep.pub.data(), 32)->path_len == MeshContact::no_path);
}

static void modem_numbers() {
  std::vector<Bytes> out;
  int heard = 0;
  LoraModem m([&](const Bytes& b) { out.push_back(b); }, [&](const Bytes&, int) { heard++; });
  // From Semtech's calculator: SF7, 62.5 kHz, 4/5, 16 symbols of preamble, 50 bytes: about 230 ms.
  const uint32_t air = LoraSettings{}.airtime_ms(50);
  CHECK(air > 210 && air < 250);
  m.tick(1);
  const Bytes on = [] { Bytes b{0x8B}; for (uint32_t v : {910525000u, 62500u}) for (int i = 0; i < 4; i++) b.push_back(uint8_t(v >> 8 * i)); b.push_back(7); b.push_back(5); return b; }();
  auto say = [&](const Bytes& b, uint8_t type = 6) { const Bytes f = LoraModem::frame(type, b); m.read(f.data(), f.size()); };
  say(on);
  out.clear();
  m.tick(2);
  CHECK(out.empty());  // nobody asked
  m.stats();
  m.tick(3);
  CHECK(!out.empty() && out.back() == LoraModem::frame(6, {0x10}));
  say({0x90, 0x90, 0xFF});
  say(Bytes(50, 1), 0);
  say({0xF9, 26, 0xB0});
  const LoraStats s = m.stats();
  CHECK(s.noise == -112 && s.heard == 1 && heard == 1 && s.heard_ms == air && s.rssi == -80 && s.snr_times_4 == 26);
}

// A new version comes over HaLow. The tower keeps it, passes it on, and runs it once its owner says yes.
struct TwoSlots : Programs {
  Bytes run, next;
  int used = 0;
  Bytes read_running(uint32_t at, size_t n) override { return Bytes(run.begin() + long(at), run.begin() + long(at + n)); }
  Arr<32> hash_running(uint32_t size) override { return size <= run.size() ? sha256(Bytes(run.begin(), run.begin() + long(size))) : Arr<32>{}; }
  bool begin(uint32_t size) override { next.assign(size, 0); return size < 100000; }
  bool write(uint32_t at, const Bytes& d) override { std::copy(d.begin(), d.end(), next.begin() + long(at)); return true; }
  Bytes read_written(uint32_t at, size_t n) override { return Bytes(next.begin() + long(at), next.begin() + long(at + n)); }
  Arr<32> hash_written(uint32_t size) override { return size == next.size() ? sha256(next) : Arr<32>{}; }
  bool use_written() override { used++; return true; }
};

static void update_asks_owner() {
  Gate g;
  TwoSlots tower, ben;
  const Bytes old = sound_of(20000, 1), fresh = sound_of(30000, 9), newer = sound_of(31000, 4);
  tower.run = ben.run = old;
  auto& air = g.t.w.air;
  auto start = [&] { g.t.w.tower->use_updates(tower, 1); };
  start();
  g.t["Ben"].use_updates(ben, 1);
  Updater& u = g.t.w.tower->updater();
  // What another tower does: offer it, and give the pieces that are asked for.
  Bytes giving;
  std::deque<Bytes> pieces;
  g.boot();
  g.t.w.tower->on_app_update = [&](const Bytes& ask) {
    Reader r(ask);
    if (Step(r.u8()) != Step::ask) return;
    const uint32_t v = r.u32(), at = r.u32(), n = r.u16();
    Writer w;
    w.u32(v);
    w.u32(at);
    w.raw(Bytes(giving.begin() + long(at), giving.begin() + long(std::min<size_t>(giving.size(), at + n))));
    pieces.push_back(w.out);
  };
  auto push = [&](const Release& r, const Bytes& program) {
    giving = program;
    pieces.clear();
    u.receive(g.t.w.owner.key.pub, "app", Step::offer, r.encode());
    for (int i = 0; i < 100 && !pieces.empty(); i++) { const Bytes b = pieces.front(); pieces.pop_front(); u.receive(g.t.w.owner.key.pub, "app", Step::data, b); }
  };
  auto line = [&](const std::string& who) { const std::string a = g.ask(who, "box"); const size_t i = a.find("update|"); return i == std::string::npos ? "" : a.substr(i, a.find('\n', i) - i); };
  Bytes keep{0xE4};
  keep.insert(keep.end(), g.box().begin(), g.box().end());
  keep.push_back(1);
  g.phones["Ana"]->h->from_app({0xE1});
  air.run(3);
  g.phones["Ana"]->h->from_app(keep);
  // The radio tells the phone again until it confirms, so each one counts once.
  auto alerts = [&](const std::string& n) { std::set<Bytes> ids; for (const Bytes& x : g.phones[n]->got) if (x[0] == 0xE5) ids.insert(Bytes(x.begin() + 1, x.begin() + 17)); return ids.size(); };
  push(Release::make(g.t.w.owner.key, 2, fresh), fresh);
  CHECK(u.held() && !u.ready() && !tower.used && !g.t.w.tower->should_restart());
  air.run(10);
  CHECK(alerts("Ana") == 1 && alerts("Ben") == 0 && alerts("Dot") == 0);
  const std::string said = line("Ana");
  CHECK(said.rfind("update|2|", 0) == 0 && said.back() == '1' && line("Dot").empty() && line("Ben").empty());
  const std::string hash = said.substr(9, 16);
  // It goes on to others in the meantime: Ben's own radio takes it and uses it.
  g.t.w.air.run(300);
  CHECK(ben.used == 1 && ben.next == fresh);
  // Nobody else can say yes: not a stranger, not an admin, and not a phone that is connected to the tower.
  for (const char* n : {"Ben", "Cam", "Dot"}) g.ask(n, "update " + hash);
  for (const std::string& x : {"update " + hash, std::string("update"), std::string("updates on")}) { Bytes f{0xC1}; f.insert(f.end(), x.begin(), x.end()); g.p->from_app(f); }
  // Nor can a phone nearby put its own in this one's place.
  Release own = Release::make(g.t.w.owner.key, 9, newer);
  own.signature = {};
  push(own, newer);
  CHECK(!tower.used && u.held() && u.held()->version == 2 && line("Ana") == said);
  // A message that waits for somebody is saved too. The two must not get in each other's way.
  g.t.away("Dot");
  air.run(60);
  g.t["Ben"].command("text Dot: keep this");
  air.run(400);
  // It still waits after a restart, and asks again.
  g.phones["Ana"]->got.clear();
  g.t.w.boot_tower();
  g.t.w.tower->command("time " + std::to_string(g.t.w.time()));
  g.t.w.tower->use_updates(tower, 1);
  g.boot();
  air.run(60);
  CHECK(g.t.w.tower->updater().held() && !tower.used && line("Ana") == said);
  CHECK(g.t.w.tower->waiting() == 1);
  air.run(90);  // her radio had to find the tower again first
  CHECK(alerts("Ana") == 1);
  // A yes to another one than is there does nothing. The owner's yes to this one does.
  g.ask("Ana", "update 0011223344556677");
  CHECK(!tower.used);
  g.ask("Ana", "update " + hash);
  CHECK(tower.used == 1 && tower.next == fresh && g.t.w.tower->updater().ready() && !g.t.w.tower->updater().held());
  air.run(5);
  CHECK(g.t.w.tower->should_restart() && line("Ana").empty());
  g.t.w.boot_tower();
  g.t.w.tower->command("time " + std::to_string(g.t.w.time()));
  g.boot();  // the panel holds on to its tower, so it starts again with it
  air.run(5);
  CHECK(g.t.w.tower->waiting() == 1);
}

// The owner's radio reads every setting, and the same lines make another tower like it.
static void backup_and_back() {
  Gate g;
  const auto lines = [&](Gate& x, const std::string& who) {
    std::vector<std::string> out;
    std::string rest = x.ask(who, "backup");
    while (!rest.empty()) {
      const size_t n = std::min(rest.find('\n'), rest.size());
      const std::string l = rest.substr(0, n);
      rest.erase(0, n + 1);
      if (l.rfind("keep|", 0) == 0) out.push_back(l.substr(5));
    }
    return out;
  };
  for (const std::string& x : {std::string("own name Hill top"), "relay 1 allow " + g.key("Ben") + " Ben", std::string("relay 1 mode pulse 3"), std::string("relay 1 level low"), std::string("relay 1 tell on"),
                               std::string("device relay2 38"), std::string("relay 2 use sensor"), std::string("relay 2 closed The gate is shut"), std::string("relay 2 opened -"), std::string("relay 2 gap 45"), "relay 2 allow " + g.key("Cam") + " Cam",
                               std::string("place 51.02 -104.03"), std::string("low 45"), std::string("pin 482913"), std::string("lora 910525 62500 8 5 17"), std::string("map off"), std::string("follow off")})
    CHECK(g.ask("Ana", x) != "(none)");
  // Nobody else gets it: not who may use a relay, not an admin of the network, not a phone at the tower.
  for (const char* n : {"Ben", "Cam", "Dot"}) CHECK(lines(g, n).empty());
  g.said.clear();
  g.p->command("backup");
  g.p->usb_command("backup");
  for (const auto& l : g.said) CHECK(l.find("keep|") == std::string::npos);
  const auto kept = lines(g, "Ana");
  CHECK(kept.size() > 30 && kept.back() == "end");
  // It can't give the tower away, and it opens nothing.
  for (const auto& l : kept) {
    CHECK(l.size() < 600 && l.rfind("own ", 0) == (l.rfind("own name", 0) == 0 ? 0 : std::string::npos) && l != "relay 1 on");
    CHECK(l.find(g.key("Ana")) == std::string::npos);
  }
  Gate other;
  CHECK(lines(other, "Ana") != kept);
  // The people are the same ones: their keys differ in this second town, so nobody may be let in by accident.
  for (const auto& l : kept) if (l != "end") CHECK(other.ask("Ana", l) != "(none)");
  auto again = lines(other, "Ana");
  CHECK(again == kept);
  CHECK(other.p->box.port(0).mode == RelayMode::pulse && other.p->box.port(0).low && other.p->box.port(1).use == Use::sensor && other.p->box.port(1).opened.empty() && other.p->box.port(1).gap == 45);
  CHECK(other.p->box.owned_by(other.t["Ana"].key()) && !other.p->box.owned_by(g.t["Ana"].key()));
  CHECK(other.p->pin_code == 482913 && other.p->lora.power_dbm == 17 && !other.t.w.tower->keeps_map());
  // Still there after a restart.
  other.boot();
  other.t.w.air.run(5);
  again = lines(other, "Ana");
  CHECK(again == kept);
}

int main() {
  if (!crypto_init()) return 1;
  struct { const char* name; void (*run)(); } tests[] = {
      {"claimed only over USB", only_over_usb}, {"the owner and people who are let in", owner_and_friends}, {"removed with a code in hand", removed_with_a_code_in_hand},
      {"admins and strangers", admins_and_strangers}, {"copied and changed orders", copied_orders}, {"late orders", late_orders}, {"lying about who it is", lying_about_who},
      {"orders lost on the way", lost_on_the_way}, {"pulses and restarts", pulses_and_restarts}, {"a damaged owner", damaged}, {"handing over", handing_over}, {"recovery code", recovery_code}, {"a backup, and putting it back", backup_and_back},
      {"finding boxes, and alerts", finding_and_alerts}, {"across towers", across_towers}, {"a locked radio", a_locked_radio}, {"bulletin board", bulletin_board}, {"the signal map through a radio", signal_map_through_a_radio},
      {"link speed", link_speed}, {"MeshCore texts wait", held_meshcore}, {"the quietest channel", quietest_channel}, {"battery and history", battery_and_history}, {"questions for repeaters", questions_for_repeaters}, {"modem numbers", modem_numbers}, {"an update asks the owner", update_asks_owner}};
  for (auto& t : tests) {
    const int before = failures;
    t.run();
    std::printf("%s  %s\n", failures == before ? "ok  " : "FAIL", t.name);
    std::fflush(stdout);
  }
  std::printf("%d checks, %d failed\n", checks, failures);
  return failures ? 1 : 0;
}
