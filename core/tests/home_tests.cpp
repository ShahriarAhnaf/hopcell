// One radio for a whole household: the phones on it, the home radio and the tower. See home.h.
#ifdef _WIN32
#include <direct.h>
#else
#include <sys/stat.h>
#endif
#include "pretend.h"

#include "hopcell/home.h"

// As the app calls them: app/native/home.cpp.
extern "C" {
void* hopcell_home_open(const char* dir, uint32_t version);
void hopcell_home_close(void* home);
int hopcell_home_in(void* home, int what, const uint8_t* data, int size);
void hopcell_home_tick(void* home);
int hopcell_home_out(void* home, uint8_t* to, int* size);
int hopcell_home_state(void* home);
}

static bool find_text(const std::vector<Bytes>& frames, const std::string& part) {
  return std::any_of(frames.begin(), frames.end(), [&](const Bytes& f) { return std::search(f.begin(), f.end(), part.begin(), part.end()) != f.end(); });
}

// Ana's radio is the home radio. The phones are Bea, Cam and so on. Ben has a radio of his own.
struct House {
  struct Phone {
    Flash flash;
    Lines says;
    std::vector<Bytes> app;  // what its screen got
    std::unique_ptr<HomeGuest> guest;
    size_t number = 99;
  };
  Town t{{"Ana", "Ben"}};
  Handset own{t.people["Ana"].flash, t["Ana"], esp32s3_board, t.says("Ana").print()};
  Household house{t.people["Ana"].flash, t["Ana"], own, t.says("Ana").print()};
  std::map<std::string, Phone> phones;
  std::vector<Bytes> aired;
  bool lora = true;
  size_t biggest = 0;

  House() {
    own.start();
    own.lora_works = [this] { return lora; };
    house.lora_send = own.lora_send = [this](const Bytes& b) { if (lora) aired.push_back(b); return lora; };
    house.rssi = [] { return -71; };
    house.send = [this](size_t n, const Bytes& b) {
      // In two parts, as WiFi may do.
      for (auto& p : phones) if (p.second.number == n && p.second.guest) {
        const auto cut = b.begin() + std::ptrdiff_t(b.size() / 2);
        CHECK(p.second.guest->received(Bytes(b.begin(), cut)));
        CHECK(p.second.guest->received(Bytes(cut, b.end())));
        return;
      }
    };
    house.hang_up = [this](size_t n) { for (auto& p : phones) if (p.second.number == n) { p.second.number = 99; p.second.guest->closed(); } };
    t.w.air.lose = [this](const Air::Item& i) { biggest = std::max(biggest, i.data.size()); return false; };
    t.w.air.each_second = [this] {
      own.tick(t.w.air.seconds);
      house.tick(t.w.air.seconds);
      for (auto& p : phones) if (p.second.guest) p.second.guest->tick(t.w.air.seconds);
    };
  }
  void boot(const std::string& n) {
    Phone& p = phones[n];
    p.guest = std::make_unique<HomeGuest>(p.flash, 2026122701, p.says.print());
    p.guest->to_app = [&p](const Bytes& b) { CHECK(b.size() <= Handset::max_frame); p.app.push_back(b); };
    p.guest->to_radio = [this, &p](const Bytes& b) { if (p.number != 99) house.received(p.number, b); };
    CHECK(p.guest->start());
    p.guest->node().command("time " + std::to_string(t.w.time()));
  }
  bool open(const std::string& n) {
    for (size_t i = 0; i < Household::max_people; i++) {
      if (std::any_of(phones.begin(), phones.end(), [&](const auto& p) { return p.second.number == i; })) continue;
      phones[n].number = i;
      house.opened(i);
      phones[n].guest->opened();
      return phones[n].guest->welcome();
    }
    return false;
  }
  void close(const std::string& n) {
    house.closed(phones[n].number);
    phones[n].number = 99;
    phones[n].guest->closed();
  }
  void add(const std::string& n) {
    boot(n);
    say(n, "name " + n);
    CHECK(open(n));
  }
  void say(const std::string& n, const std::string& line) { phones[n].guest->node().command(line); }
  RadioNode& node(const std::string& n) { return phones[n].guest->node(); }
  void approve(const std::string& n) {
    const Id tag = hardware_tag(t.w.secret, *exactly_hw(phones[n].flash));
    const auto c = issue(t.w.owner, node(n).key(), tag, Grant{Role::client, Level::user, n, 2, 365}, t.w.time());
    t.w.tower->command("approve " + to_hex(c->encode()));
  }
  static std::optional<HardwareId> exactly_hw(Flash& f) {
    HardwareId h{};
    const Bytes b = f.data["hw"];
    std::copy(b.begin(), b.end(), h.begin());
    return h;
  }
  void join(const std::string& n) { add(n); t.w.air.run(5); approve(n); t.w.air.run(70); }
  bool has(const std::string& n, const std::string& part) { return phones[n].says.has(part); }
};

static void several_people() {
  House h;
  h.add("Bea");
  h.t.w.air.run(5);
  // It found the network by itself, and the tower knows where the request came from.
  CHECK(h.node("Bea").owner() == h.t.w.owner.owner);
  h.t.w.tower_says.all.clear();
  h.t.w.tower->command("requests");
  CHECK(h.t.w.tower_says.has("Bea") && h.t.w.tower_says.has("Through the home radio of Ana"));
  CHECK(!h.node("Bea").connected());
  h.approve("Bea");
  h.t.w.air.run(70);
  CHECK(h.node("Bea").connected());
  h.join("Cam");
  CHECK(h.node("Cam").connected() && h.t["Ana"].connected() && h.house.people() == 2);
  CHECK((h.phones["Bea"].flash.data["hw"][0] & 3) == 2);

  // To somebody outside, back again, and to each other. Each has their own name.
  h.say("Bea", "text Ben: from the kitchen");
  h.t["Ben"].command("text Cam: hello upstairs");
  h.say("Cam", "text Bea: dinner?");
  h.t.w.air.run(5);
  CHECK(h.t.says("Ben").has("Bea: from the kitchen"));
  CHECK(h.has("Cam", "Ben: hello upstairs") && h.has("Bea", "Cam: dinner?"));
  CHECK(h.has("Bea", "Delivered to Ben") && h.has("Cam", "Delivered to Bea"));
  h.phones["Bea"].guest->from_app({10});  // MeshCore's "next message"
  CHECK(find_text(h.phones["Bea"].app, "dinner?"));  // on the screen too
  // The home radio's owner sees nothing of it.
  CHECK(!h.t.says("Ana").has("dinner") && !h.t.says("Ana").has("kitchen"));

  // The biggest things still fit in HaLow's packets.
  int voices = 0, files = 0;
  h.node("Cam").on_incoming = [&](const Incoming& i) { voices += i.kind == Kind::voice && i.sound == sound_of(30000, 3); };
  h.t["Ben"].on_incoming = [&](const Incoming& i) { files += i.kind == Kind::file && i.sound == sound_of(100 * 1024, 5); };
  CHECK(h.node("Bea").send_voice(permanent_id(h.node("Cam").key()), Codec::opus, 30, sound_of(30000, 3)));
  h.t.w.air.run(60);
  CHECK(voices == 1);
  CHECK(h.node("Bea").send_file(permanent_id(h.t["Ben"].key()), "a.bin", sound_of(100 * 1024, 5)));
  h.t.w.air.run(240);
  CHECK(files == 1);
  CHECK(h.biggest <= 1400);

  // A phone that restarts is still the same person.
  const PublicKey key = h.node("Bea").key();
  h.close("Bea");
  h.boot("Bea");
  h.open("Bea");
  h.t.w.air.run(5);
  CHECK(h.node("Bea").key() == key && h.node("Bea").connected());
}

static void bans() {
  House h;
  h.join("Bea");
  h.join("Cam");
  // Only the one who is banned goes.
  const Id tag = hardware_tag(h.t.w.secret, *House::exactly_hw(h.phones["Bea"].flash));
  const auto n = make_notice(h.t.w.owner, Action::ban, permanent_id(h.node("Bea").key()), tag, "test", 1, h.t.w.time());
  h.t.w.tower->command("notice " + to_hex(n->encode()));
  h.t.w.air.run(60);
  CHECK(!h.node("Bea").connected() && h.node("Cam").connected() && h.t["Ana"].connected());
  // A new key on the same phone doesn't help.
  h.phones["Bea"].flash.data.erase("key");
  h.phones["Bea"].flash.data.erase("pass");
  h.close("Bea");
  h.boot("Bea");
  h.say("Bea", "name Bea2");
  h.open("Bea");
  h.t.w.air.run(60);
  h.t.w.tower_says.all.clear();
  h.t.w.tower->command("requests");
  CHECK(!h.t.w.tower_says.has("Bea2"));
  // Without the home radio, nobody in the house is reached.
  const auto a = make_notice(h.t.w.owner, Action::ban, permanent_id(h.t["Ana"].key()), h.t.tag("Ana"), "test", 2, h.t.w.time());
  h.t.w.tower->command("notice " + to_hex(a->encode()));
  h.t.w.air.run(60);
  CHECK(!h.t["Ana"].connected() && !h.node("Cam").connected());
}

static void lost_and_back() {
  House h;
  h.join("Bea");
  h.t.w.air.nodes.erase("tower");
  h.t.w.air.run(90);
  CHECK(!h.t["Ana"].connected() && !h.node("Bea").connected());
  h.say("Bea", "text Ben: when you are back");
  h.t.w.air.nodes["tower"] = h.t.w.tower.get();
  h.t.w.air.run(60);
  CHECK(h.node("Bea").connected() && h.t.says("Ben").has("when you are back"));
  // The phone leaves the house. A message waits for it, like for any radio that is away.
  h.close("Bea");
  h.t.w.air.run(60);
  h.t["Ben"].command("text Bea: are you home");
  h.t.w.air.run(30);
  CHECK(!h.has("Bea", "are you home"));
  h.open("Bea");
  h.t.w.air.run(30);
  CHECK(h.has("Bea", "are you home"));
  // A phone that went quiet loses its place, and a phone that comes back takes it at once.
  const size_t old = h.phones["Bea"].number;
  h.phones["Bea"].number = 99;
  h.t.w.air.run(20);
  CHECK(h.house.people() == 1);
  h.house.opened(old + 1);
  h.phones["Bea"].number = old + 1;
  h.phones["Bea"].guest->opened();
  CHECK(h.house.people() == 1);
  h.phones["Bea"].number = 99;
  h.t.w.air.run(60);
  CHECK(h.house.people() == 0);
}

static void full_house() {
  House h;
  for (int i = 0; i < 8; i++) {
    const std::string n = "P" + std::to_string(i);
    h.add(n);
    h.close(n);
    // Saves the key directly: a tower takes only a few requests each hour.
    h.phones[n].flash.data["pass"] = issue(h.t.w.owner, h.node(n).key(), hardware_tag(h.t.w.secret, *House::exactly_hw(h.phones[n].flash)), Grant{Role::client, Level::user, n, 2, 365}, h.t.w.time())->encode();
    h.boot(n);
    CHECK(h.open(n));
  }
  h.boot("P8");
  CHECK(!h.open("P8") && h.house.people() == 8);
  h.t.w.air.run(30);
  for (int i = 0; i < 8; i++) CHECK(h.node("P" + std::to_string(i)).connected());
}

static void over_lora() {
  House h;
  h.join("Bea");
  h.join("Cam");
  // MeshCore's public channel: through the home radio's LoRa, and the others in the house get it too.
  const Bytes hello = h.phones["Bea"].guest->handset().mesh.advert("Bea", true, 0, 0);
  h.aired.clear();
  h.phones["Cam"].app.clear();
  CHECK(h.phones["Bea"].guest->handset().lora_send(hello));
  CHECK(h.aired.size() == 1 && h.aired[0] == hello);
  CHECK(find_text(h.phones["Cam"].app, "Bea"));
  // What it hears goes to everybody.
  h.phones["Bea"].app.clear();
  h.phones["Cam"].app.clear();
  Flash far;
  const SigningKey key = SigningKey::generate();
  h.house.heard_lora(Mesh(far, key, [](const Bytes&) {}, [] { return today; }).advert("Far", true, 0, 0), 20, -90);
  CHECK(find_text(h.phones["Bea"].app, "Far") && find_text(h.phones["Cam"].app, "Far"));
  // One phone can't fill the air.
  h.aired.clear();
  for (int i = 0; i < 100; i++) h.phones["Bea"].guest->handset().lora_send(hello);
  CHECK(h.aired.size() <= size_t(Household::lora_per_minute));
  h.lora = false;
  h.t.w.air.run(2);
  CHECK(!h.phones["Bea"].guest->handset().lora_send(hello));
}

static void settings() {
  House h;
  int changed = 0;
  h.house.on_wifi = [&] { changed++; };
  auto say = [&](const std::string& w) { h.t.says("Ana").all.clear(); return h.house.command("wifi", w); };
  CHECK(!h.house.command("text", "x"));
  CHECK(say("on") && !h.house.wifi().on && h.t.says("Ana").has("First give the name"));
  say("name \" Our house \"");
  say("password short");
  CHECK(h.house.wifi().password.empty());
  say("password correct horse");
  CHECK(!h.t.says("Ana").has("horse"));
  say("on");
  CHECK(changed == 3 && h.house.wifi().on && h.house.wifi().name == " Our house " && h.house.wifi().password == "correct horse");
  h.house.address = [] { return std::string("192.168.1.7"); };
  say("show");
  CHECK(h.t.says("Ana").has("wifi|1|192.168.1.7|0| Our house "));
  say("");
  CHECK(h.t.says("Ana").has("192.168.1.7") && !h.t.says("Ana").has("horse"));
  Household again(h.t.people["Ana"].flash, h.t["Ana"], h.own, [](const std::string&) {});
  again.load();
  CHECK(again.wifi().on && again.wifi().password == "correct horse");
}

static void junk() {
  House h;
  h.add("Bea");
  int hung = 0;
  h.house.hang_up = [&](size_t) { hung++; };
  // Straight to the packets, without saying who it is.
  h.house.opened(3);
  h.house.received(3, HomeFrames::wrap(HomeStep::packet, {1, 2, 3}));
  CHECK(hung == 1);
  h.house.opened(3);
  h.house.received(3, {0xFF, 0xFF, 1});
  h.house.opened(3);
  h.house.received(3, {0, 0});
  CHECK(hung == 3);
  h.house.opened(3);
  h.house.received(3, HomeFrames::wrap(HomeStep::hello, {1}));
  CHECK(hung == 4);
  h.house.opened(3);
  h.t.w.air.run(15);  // says nothing
  CHECK(hung == 5);
  // Damaged and random packets, both ways, change nothing for the others.
  h.house.opened(3);
  Bytes hello{1};
  hello.resize(33, 7);
  h.house.received(3, HomeFrames::wrap(HomeStep::hello, hello));
  for (int i = 0; i < 3000; i++) {
    uint8_t n[2];
    random_bytes(n, 2);
    Bytes b(size_t(1 + (n[0] | n[1] << 8) % 1400));
    random_bytes(b.data(), b.size());
    b[0] = uint8_t(b[0] % 8);
    if (i % 2) h.house.received(3, HomeFrames::wrap(HomeStep(1 + i % 5), b));
    else h.phones["Bea"].guest->received(HomeFrames::wrap(HomeStep(1 + i % 5), b));
    if (i % 100 == 0) h.t.w.air.run(1);
  }
  h.t.w.air.run(60);
  CHECK(h.t["Ana"].connected() && h.t["Ben"].connected());
  h.t["Ben"].command("text Ana: still fine");
  h.t.w.air.run(5);
  CHECK(h.t.says("Ana").has("still fine"));
  // Nothing from a home radio inside a home radio's connection, and no numbers past the last.
  CHECK(!h.t["Ana"].send_home(1, {}) && !h.t["Ana"].send_home(1, Bytes(RadioNode::max_home + 1)));
  CHECK(h.t["Ana"].send_home(200, {1, 2, 3}));
  h.t.w.air.run(5);
}

static void as_the_app_calls_it() {
  const std::string dir = "home_test_files";
#ifdef _WIN32
  (void)_mkdir(dir.c_str());
#else
  (void)mkdir(dir.c_str(), 0700);
#endif
  House h;
  auto run = [&](Bytes* key) {
    void* p = hopcell_home_open(dir.c_str(), 2026122701);
    CHECK(p && hopcell_home_state(p) == 0);
    if (!p) return;
    int frames = 0;
    auto drain = [&] {
      uint8_t b[2048];
      for (;;) {
        int n = sizeof(b);
        const int what = hopcell_home_out(p, b, &n);
        if (what < 0) return;
        if (what == 0) frames++;
        else h.house.received(5, Bytes(b, b + n));
      }
    };
    h.house.send = [&](size_t n, const Bytes& b) { if (n == 5) CHECK(hopcell_home_in(p, 1, b.data(), int(b.size())) == 1); };
    h.house.opened(5);
    hopcell_home_in(p, 2, nullptr, 0);
    drain();
    CHECK(hopcell_home_state(p) == 1);
    const Bytes hello{0xC0};
    hopcell_home_in(p, 0, hello.data(), 1);
    hopcell_home_tick(p);
    drain();
    CHECK(frames > 0);
    const uint8_t bad[] = {0xFF, 0xFF, 0};
    CHECK(hopcell_home_in(p, 1, bad, 3) == 0);
    h.house.closed(5);
    hopcell_home_in(p, 3, nullptr, 0);
    hopcell_home_close(p);
    std::FILE* f = std::fopen((dir + "/key").c_str(), "rb");
    CHECK(f != nullptr);
    if (!f) return;
    key->resize(200);
    key->resize(std::fread(key->data(), 1, 200, f));
    std::fclose(f);
  };
  Bytes one, two;
  run(&one);
  run(&two);
  CHECK(!one.empty() && one == two);  // the same person the next time
  CHECK(!hopcell_home_open("no/such/folder", 1));
  for (const char* f : {"key", "hw", "clock", "owner", "mesh"}) std::remove((dir + "/" + f).c_str());
}

int main() {
  if (!crypto_init()) return 1;
  const std::pair<const char*, void (*)()> tests[] = {{"several people", several_people}, {"bans", bans}, {"lost and back", lost_and_back}, {"a full house", full_house},
                                                      {"over LoRa", over_lora}, {"settings", settings}, {"junk", junk}, {"as the app calls it", as_the_app_calls_it}};
  for (const auto& t : tests) {
    const int before = failures;
    t.second();
    std::printf("%s  %s\n", failures == before ? "ok  " : "FAIL", t.first);
    std::fflush(stdout);
  }
  std::printf("%d checks, %d failed\n", checks, failures);
  return failures ? 1 : 0;
}
