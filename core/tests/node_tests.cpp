// Runs the tower and radio programs against each other, through a pretend network and flash.
#include "pretend.h"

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
  CHECK(!w.radio->connected());  // the radio has no clock
  w.radio->command("time " + std::to_string(w.time()));
  w.air.run(10);
  CHECK(w.radio->connected());
}

// A power cut with no GPS and nobody at the tower.
static void tower_finds_the_time_again() {
  World w;
  w.joined();
  w.air.run(4000);
  const Time last = w.tower->now();
  // Five days later, both start again from nothing.
  const Time later = w.time() + 5 * 86400;
  w.air.seconds = 0;
  const auto real = [&] { return later + w.air.seconds; };
  w.boot_radio();
  CHECK(w.boot_tower() && !w.tower->time_is_sure() && w.tower->now() >= last - 3600 && w.tower->now() <= last);
  w.radio->command("time " + std::to_string(real()));
  w.air.run(120);
  const auto off = [&] { return std::abs(int64_t(w.tower->now()) - int64_t(real())); };
  CHECK(w.radio->connected() && off() < 5 && !w.tower->time_is_sure());
  // A member can't move it far: that would make everyone's key look expired.
  w.radio->command("time " + std::to_string(real() + 200 * 86400));
  w.radio->ask_now();
  w.air.nodes.erase("radio");
  w.air.run(60);
  w.air.nodes["radio"] = w.radio.get();
  w.air.run(60);
  CHECK(off() < 5);
  // A person at the tower settles it, and then no member changes it.
  w.tower->command("time " + std::to_string(real()));
  CHECK(w.tower->time_is_sure());
  w.radio->command("time " + std::to_string(real() + 86400));
  w.air.nodes.erase("radio");
  w.air.run(60);
  w.air.nodes["radio"] = w.radio.get();
  w.air.run(60);
  CHECK(w.radio->connected() && off() < 5);
}

static void clock_cant_go_behind_a_ban() {
  World w;
  w.joined();
  w.notice(Action::ban);
  w.boot_tower();
  CHECK(w.tower->now() >= today);  // it carries on from the ban
  w.tower->command("time " + std::to_string(today - 100000));
  CHECK(w.tower->now() >= today);
  w.tower->command("time 12345");
  CHECK(w.tower->now() >= today);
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
  CHECK(t.count("Ana", "More than one has that name") == 1);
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
  auto take = [&] { Bytes b; for (auto& i : w.air.queue) if (i.to == "eve") { b = Bytes(i.data.begin() + 1, i.data.end()); break; } w.air.queue.clear(); return b; };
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
  say(Inside::message, e.encode());
  say(Inside::message, public_text(r.key, "old", w.time() - 25 * 3600)->encode());
  say(Inside::message, private_text(r.key, SigningKey::generate().pub, "who", w.time())->encode());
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
    say(Inside::message, private_text(r.key, t["Ben"].key(), "spam", w.time())->encode());
    if (i % 5 == 0) { w.air.seconds += 1; w.tower->tick(w.air.seconds); }
  }
  CHECK(w.tower->waiting() <= TowerNode::max_waiting);
  w.air.queue.clear();
  t.back("Ben");
  w.air.run(90);
  CHECK(t.count("Ben", "keep me") == 1);
}

struct Ear {
  std::vector<Incoming> heard;
  void listen(RadioNode& r) { r.on_incoming = [this](const Incoming& i) { heard.push_back(i); }; }
  int count(Kind k) const { return int(std::count_if(heard.begin(), heard.end(), [k](const Incoming& i) { return i.kind == k; })); }
};

static void voice_messages() {
  Town t({"Ana", "Ben", "Cam"});
  Ear ben, cam;
  ben.listen(t["Ben"]);
  cam.listen(t["Cam"]);
  std::vector<Progress> progress;
  t["Ana"].on_progress = [&](const MessageId&, Progress p) { progress.push_back(p); };
  const Id to_ben = permanent_id(t["Ben"].key());
  const Bytes sound = sound_of(30000, 1);
  t.w.air.seen.clear();
  CHECK(t["Ana"].send_voice(to_ben, Codec::opus, 30, sound));
  CHECK(!t["Ana"].send_voice(to_ben, Codec::opus, 30, sound));  // one at a time
  t.w.air.run(3);
  CHECK(ben.count(Kind::voice) == 1 && ben.heard[0].sound == sound && ben.heard[0].seconds == 30 && cam.heard.empty());
  CHECK((progress == std::vector<Progress>{Progress::sent, Progress::delivered}));
  for (const auto& i : t.w.air.seen) CHECK(i.data.size() <= 1400);
  t["Ben"].played(permanent_id(t["Ana"].key()), ben.heard[0].id);
  t.w.air.run(2);
  CHECK(progress.back() == Progress::played);
  // Too long, and to nobody.
  CHECK(!t["Ana"].send_voice(to_ben, Codec::opus, 60, sound_of(50000, 2)));
  CHECK(!t["Ana"].send_voice(Id{9}, Codec::opus, 1, sound_of(10, 2)));
}

static void voice_survives_losses_and_absence() {
  Town t({"Ana", "Ben"});
  Ear ben;
  ben.listen(t["Ben"]);
  const Id to_ben = permanent_id(t["Ben"].key());
  uint32_t n = 3;
  t.w.air.lose = [&n](const Air::Item&) { return ((n = n * 1103515245 + 12345) >> 16) % 4 == 0; };
  const Bytes a = sound_of(20000, 4), b = sound_of(9000, 5);
  CHECK(t["Ana"].send_voice(to_ben, Codec::opus, 20, a));
  t.w.air.run(300);
  CHECK(ben.count(Kind::voice) == 1 && ben.heard[0].sound == a);
  t.w.air.lose = [](const Air::Item&) { return false; };
  t.w.air.run(100);
  t.away("Ben");
  t.w.air.run(60);
  CHECK(t["Ana"].send_voice(to_ben, Codec::opus, 9, b));
  t.w.air.run(600);
  CHECK(t.w.tower->waiting() == 11);
  t.back("Ben");
  t.w.air.run(60);
  CHECK(ben.count(Kind::voice) == 2 && ben.heard.back().sound == b && t.w.tower->waiting() == 0);
}

static int texts(const Ear& e) { return e.count(Kind::text); }
static const Incoming& last_file(const Ear& e) { return *std::find_if(e.heard.rbegin(), e.heard.rend(), [](const Incoming& i) { return i.kind == Kind::file; }); }

static void small_files() {
  Town t({"Ana", "Ben", "Cam"});
  Ear ben, cam;
  ben.listen(t["Ben"]);
  cam.listen(t["Cam"]);
  std::vector<Progress> progress;
  t["Ana"].on_progress = [&](const MessageId&, Progress p) { progress.push_back(p); };
  const Id to_ben = permanent_id(t["Ben"].key()), ana = permanent_id(t["Ana"].key());
  const Bytes big = sound_of(max_file, 1);
  t.w.air.seen.clear();
  CHECK(t["Ana"].send_file(to_ben, "trail map.pdf", big));
  t.w.air.run(5);
  CHECK(ben.count(Kind::file) == 1 && last_file(ben).sound == big && last_file(ben).text == "trail map.pdf" && cam.heard.empty());
  // Nobody is told that it arrived until the phone has it.
  CHECK(progress == std::vector<Progress>{Progress::sent});
  t["Ben"].received(ana, last_file(ben).id);
  t.w.air.run(2);
  CHECK((progress == std::vector<Progress>{Progress::sent, Progress::delivered}) && t.w.tower->waiting() == 0);
  for (const auto& i : t.w.air.seen) {
    CHECK(i.data.size() <= 1400);
    CHECK(std::search(i.data.begin(), i.data.end(), big.begin(), big.begin() + 40) == i.data.end());
  }
  // Too big, empty, to everyone, to nobody, or with a name that could fool someone.
  CHECK(!t["Ana"].send_file(to_ben, "a", sound_of(max_file + 1, 1)) && !t["Ana"].send_file(to_ben, "a", {}));
  CHECK(!t["Ana"].send_file(to_everyone, "a", {1}) && !t["Ana"].send_file(Id{9}, "a", {1}));
  for (const std::string& bad : {std::string(), std::string("../a"), std::string("a/b"), std::string("a\\b"), std::string(".hidden"), std::string("a\nb"), std::string("a\0b", 3), std::string(65, 'a')})
    CHECK(!t["Ana"].send_file(to_ben, bad, {1}) && !SmallFile::decode(SmallFile{bad, {1}}.encode()));
  // Two at a time. A third waits its turn in the app.
  CHECK(t["Ana"].send_file(to_ben, "one", big) && t["Ana"].send_file(to_ben, "two", {2}) && !t["Ana"].send_file(to_ben, "three", {3}));
  t.w.air.run(200);
  CHECK(ben.count(Kind::file) == 3 && last_file(ben).text == "two" && t.w.tower->waiting() == 0);
  // A board without the memory for it says no, and isn't harmed by one that comes.
  t["Cam"].allow_files(false);
  CHECK(!t["Cam"].send_file(to_ben, "a", {1}));
  CHECK(t["Ana"].send_file(permanent_id(t["Cam"].key()), "a", {1}));
  t.w.air.run(5);
  CHECK(cam.heard.empty() && t.w.tower->waiting() == 0);
}

static void files_survive_losses_and_absence() {
  Town t({"Ana", "Ben"});
  Ear ben;
  ben.listen(t["Ben"]);
  const Id to_ben = permanent_id(t["Ben"].key());
  uint32_t n = 3;
  t.w.air.lose = [&n](const Air::Item&) { return ((n = n * 1103515245 + 12345) >> 16) % 4 == 0; };
  const Bytes a = sound_of(60000, 4), b = sound_of(30000, 5);
  CHECK(t["Ana"].send_file(to_ben, "a", a));
  t.w.air.run(400);
  CHECK(ben.count(Kind::file) == 1 && last_file(ben).sound == a);
  t.w.air.lose = [](const Air::Item&) { return false; };
  t.w.air.run(60);
  t.away("Ben");
  t.w.air.run(60);
  CHECK(t["Ana"].send_file(to_ben, "b", b));
  t.w.air.run(600);
  CHECK(t.w.tower->waiting() == 36);
  t.back("Ben");
  t.w.air.run(60);
  CHECK(ben.count(Kind::file) == 2 && last_file(ben).sound == b && t.w.tower->waiting() == 0);
  // The sender loses the tower halfway, for longer than a silent tower is given.
  uint32_t passed = 0;
  t.w.air.lose = [&](const Air::Item& i) { return i.from == "Ana" && i.data.size() > 800 && ++passed > 20; };
  CHECK(t["Ana"].send_file(to_ben, "c", a));
  t.w.air.run(5);
  t.w.air.lose = [](const Air::Item&) { return false; };
  t.away("Ana");
  t.w.air.run(300);
  t.back("Ana");
  t.w.air.run(60);
  CHECK(ben.count(Kind::file) == 3 && last_file(ben).sound == a);
}

static void files_wait_their_turn() {
  Town t({"Ana", "Ben"});
  Ear ben;
  ben.listen(t["Ben"]);
  const Id to_ben = permanent_id(t["Ben"].key());
  // A slow network: only a few big packets a second in each direction.
  int budget = 0;
  t.w.air.each_second = [&] { budget = 12; };
  t.w.air.lose = [&](const Air::Item& i) { return i.data.size() > 800 && --budget < 0; };
  CHECK(t["Ana"].send_file(to_ben, "big", sound_of(max_file, 1)));
  t.w.air.run(3);
  CHECK(ben.heard.empty());
  t["Ana"].command("text Ben: first");
  CHECK(t["Ana"].send_voice(to_ben, Codec::opus, 5, sound_of(5000, 2)));
  t.w.air.run(20);
  CHECK(texts(ben) == 1 && ben.count(Kind::voice) == 1 && ben.count(Kind::file) == 0);
  CHECK(!ben.heard.empty() && ben.heard[0].kind == Kind::text);
  t.w.air.run(600);
  CHECK(ben.count(Kind::file) == 1);
  // An emergency message overtakes an ordinary one, and refusing it doesn't stop the other.
  t.w.air.lose = [](const Air::Item&) { return false; };
  t.w.air.run(70);
  CHECK(t["Ana"].send_file(to_ben, "again", sound_of(50000, 3)));
  t.w.notice(Action::ban);  // of someone who isn't here
  CHECK(t["Ana"].send_voice(to_everyone, Codec::opus, 1, sound_of(900, 1), Range::cluster));  // refused: only a user
  t.w.air.run(30);
  CHECK(t.says("Ana").has("Voice message not sent") && ben.count(Kind::file) == 2);
}

static void files_in_groups_and_a_full_tower() {
  Town t({"Ana", "Ben", "Cam", "Dee"});
  Ear ben, cam, dee;
  ben.listen(t["Ben"]);
  cam.listen(t["Cam"]);
  dee.listen(t["Dee"]);
  t["Ana"].command("group new Hikers");
  t["Ana"].command("group add Hikers: Ben");
  t["Ana"].command("group add Hikers: Cam");
  t.w.air.run(5);
  const Id hikers = t["Ana"].groups()[0].id();
  const Bytes f = sound_of(40000, 1), big = sound_of(max_file, 2);
  CHECK(t["Ana"].send_file(hikers, "route.gpx", f));
  t.w.air.run(10);
  for (Ear* e : {&ben, &cam}) CHECK(e->count(Kind::file) == 1 && last_file(*e).sound == f && last_file(*e).where == "Hikers");
  CHECK(dee.heard.empty());
  // Away members are held for while there is room. Then files wait, and never push out a text.
  t.away("Cam");
  t.away("Ben");
  t.w.air.run(60);
  t["Ana"].command("text Cam: keep me");
  const Id to_cam = permanent_id(t["Cam"].key()), to_ben = permanent_id(t["Ben"].key());
  int accepted = 0;
  for (int i = 0; i < 12; i++) {
    accepted += t["Ana"].send_file(i % 2 ? to_cam : to_ben, "f" + std::to_string(i), big).has_value();
    t.w.air.run(90);
    CHECK(t.w.tower->waiting() <= TowerNode::max_file_waiting + 1);
  }
  CHECK(accepted >= 4 && t.w.tower->waiting() > 400);
  t.w.air.run(700);
  CHECK(t.says("Ana").has("File not sent. The tower is full."));
  // Someone who is here still gets one straight away.
  CHECK(t["Dee"].send_file(permanent_id(t["Ana"].key()), "small", sound_of(5000, 3)));
  t.w.air.run(5);
  CHECK(t.count("Ana", "file, small, 5 kB") == 1);
  t.back("Cam");
  t.w.air.run(90);
  CHECK(texts(cam) == 1 && cam.count(Kind::file) >= 2 && last_file(cam).sound == big);
  // Texts need the room more than files do.
  t.w.tower->set_memory(160000);
  t.w.air.run(5);
  for (int i = 0; i < 20; i++) { t["Dee"].command("text Ben: note " + std::to_string(i)); t.w.air.run(8); }
  t.back("Ben");
  t.w.air.run(90);
  CHECK(texts(ben) == 20);
}

static void files_and_older_firmware() {
  Town t({"Ana", "Ben"});
  Ear ben;
  ben.listen(t["Ben"]);
  std::vector<Progress> progress;
  t["Ana"].on_progress = [&](const MessageId&, Progress p) { progress.push_back(p); };
  // An older tower drops what it doesn't know, without a word. Everything else goes on.
  t.w.air.lose = [](const Air::Item& i) { return i.from == "Ana" && i.data.size() > 800; };
  CHECK(t["Ana"].send_file(permanent_id(t["Ben"].key()), "a", sound_of(20000, 1)));
  t.w.air.run(30);
  t["Ana"].command("text Ben: still here");
  t.w.air.run(60);
  CHECK(texts(ben) == 1 && t.says("Ana").has("may need a firmware update") && t.count("Ana", "File not sent") == 1);
  CHECK(std::count(progress.begin(), progress.end(), Progress::failed) == 1);
  // An older radio never confirms. The tower asks it less and less often.
  t.w.air.lose = [](const Air::Item& i) { return i.to == "Ben" && i.data.size() > 800; };
  CHECK(t["Ana"].send_file(permanent_id(t["Ben"].key()), "b", sound_of(20000, 1)));
  t.w.air.run(200);
  t.w.air.seen.clear();
  t.w.air.run(300);
  CHECK(std::count_if(t.w.air.seen.begin(), t.w.air.seen.end(), [](const Air::Item& i) { return i.to == "Ben" && i.data.size() > 800; }) <= 36);
}

static void hostile_files() {
  const SigningKey k = SigningKey::generate();
  const Group g = Group::create("G");
  const Bytes piece = FilePiece{MessageId{1}, 0, 1, {1, 2}}.encode();
  CHECK(!to_all(Kind::file, k, piece, today));
  auto e = to_group(Kind::file, k, g, piece, today);
  CHECK(e && Envelope::decode(e->encode()));
  e->flags |= Envelope::is_emergency;  // can't jump the queue
  CHECK(!Envelope::decode(e->encode()));
  e->flags = 0;
  e->to = to_everyone;
  CHECK(!Envelope::decode(e->encode()));
  CHECK(!FilePiece::decode(FilePiece{MessageId{1}, 5, 5, {1}}.encode()) && !FilePiece::decode(FilePiece{MessageId{1}, 0, 255, {1}}.encode()) && !FilePiece::decode(FilePiece{MessageId{1}, 0, 1, {}}.encode()));
  CHECK(FilePiece::max_pieces == 121);
  for (int i = 0; i < 5000; i++) {
    uint8_t n;
    random_bytes(&n, 1);
    Bytes b(n);
    if (n) random_bytes(b.data(), n);
    FilePiece::decode(b);
    if (const auto f = SmallFile::decode(b)) CHECK(SmallFile::good_name(f->name));
  }
}

static void levels_limit_public_voice() {
  Town t({"Ana"});
  t.add("Ann", Level::announcer);
  t.add("Bro", Level::broadcaster);
  t.add("Far");
  t.w.air.run(5);
  Ear far;
  far.listen(t["Far"]);
  const Bytes s = sound_of(2000, 1);
  int expected = 0;
  for (const char* who : {"Ana", "Ann", "Bro"})
    for (Range r : {Range::local, Range::area, Range::cluster}) {
      const bool ok = r == Range::local || std::string(who) == "Bro" || (std::string(who) == "Ann" && r == Range::area);
      expected += ok;
      CHECK(t[who].send_voice(to_everyone, Codec::opus, 2, s, r));
      t.w.air.run(5);
      CHECK(far.count(Kind::voice) == expected);
    }
  CHECK(t.says("Ana").has("You don't have permission"));
}

static void private_groups() {
  Town t({"Ana", "Ben", "Cam"});
  Ear ben, cam;
  ben.listen(t["Ben"]);
  cam.listen(t["Cam"]);
  t["Ana"].command("group new Hikers");
  t["Ana"].command("group add Hikers: Ben");
  t.w.air.run(3);
  CHECK(t.says("Ben").has("added you to the group Hikers") && t["Ben"].groups().size() == 1);
  t["Ana"].command("text Hikers: Trail is open");
  CHECK(t["Ana"].send_voice(t["Ana"].groups()[0].id(), Codec::opus, 3, sound_of(3000, 1)));
  t.w.air.run(5);
  CHECK(t.count("Ben", "[Hikers] Ana: Trail is open") == 1 && ben.count(Kind::voice) == 1);
  CHECK(cam.heard.empty());
  // Held while away, and remembered after a restart.
  t.away("Ben");
  t.w.air.run(60);
  t["Ana"].command("text Hikers: Second");
  t.w.air.run(60);
  t.boot("Ben");
  t.w.air.run(60);
  CHECK(t.count("Ben", "[Hikers] Ana: Second") == 1);
  // Someone without the group's key can't write to it, even knowing its ID.
  Group fake = Group::create("Hikers");
  const auto e = to_group(Kind::text, t["Cam"].signing_key(), fake, Bytes{'x'}, t.w.time());
  Envelope moved = *e;
  moved.to = t["Ana"].groups()[0].id();
  Opened o;
  Pass cp;
  cp.key = t["Cam"].key();
  CHECK(open_message(moved, t["Ana"].signing_key(), cp, t.w.time(), o, &t["Ana"].groups()[0]) != Read::ok);
  t["Ben"].command("group leave Hikers");
  t["Ana"].command("text Hikers: Third");
  t.w.air.run(5);
  CHECK(!t.says("Ben").has("Third"));
}

static void emergencies() {
  Town t({"Ana", "Ben"});
  t.add("Adm", Level::admin);
  t.w.air.run(5);
  Ear adm, ben;
  adm.listen(t["Adm"]);
  ben.listen(t["Ben"]);
  t["Ana"].command("emergency 49.1, -123.2");
  CHECK(t.says("Ana").has("1 admin.") && t.says("Ana").has("does not call 911"));
  CHECK(t["Ana"].send_voice(to_everyone, Codec::opus, 5, sound_of(5000, 1), Range::cluster, true));
  t.w.air.run(35);
  CHECK(t.count("Adm", "At 49.1, -123.2") == 1 && t.count("Adm", "*** EMERGENCY: Ana") >= 3);
  CHECK(t.count("Ben", "EMERGENCY. Ana needs help.") == 1 && !t.says("Ben").has("49.1"));
  CHECK(adm.count(Kind::voice) == 1 && ben.count(Kind::voice) == 1);
  t["Adm"].command("helping");
  t.w.air.run(3);
  CHECK(t.says("Ana").has("Adm is helping you"));
  t.says("Adm").all.clear();
  t.w.air.run(40);
  CHECK(!t.says("Adm").has("*** EMERGENCY"));

  // Live voice: only an admin, and only while an emergency is open.
  const MessageId talk{1, 2, 3};
  auto talks = [&](const char* who) {
    for (int i = 0; i < 4; i++) t[who].send_live(to_everyone, talk, uint16_t(i), Codec::opus, sound_of(48, uint8_t(i)));
    t.w.air.run(1);
  };
  talks("Adm");
  CHECK(ben.count(Kind::live) == 0);
  t["Ben"].command("emergency open");
  t.w.air.run(3);
  CHECK(!t.w.tower->emergency_open());
  t["Adm"].command("emergency open");
  t.w.air.run(3);
  CHECK(t.w.tower->emergency_open() && t.says("Ana").has("EMERGENCY opened by Adm"));
  talks("Adm");
  CHECK(ben.count(Kind::live) == 4);
  talks("Ana");
  CHECK(ben.count(Kind::live) == 4);
  t["Adm"].command("emergency close");
  t.w.air.run(3);
  talks("Adm");
  CHECK(!t.w.tower->emergency_open() && ben.count(Kind::live) == 4);
  t["Adm"].command("emergency open");
  t.w.air.run(3700);
  CHECK(!t.w.tower->emergency_open());
}

static void live_voice_has_one_speaker() {
  Town t({"Ben"});
  t.add("Ada", Level::admin);
  t.add("Bob", Level::admin);
  t.w.air.run(5);
  Ear ben;
  ben.listen(t["Ben"]);
  t["Ada"].command("emergency open");
  t.w.air.run(3);
  uint16_t n = 0;
  std::map<std::string, int> heard;
  t.w.air.each_second = [&] {
    for (int i = 0; i < 4; i++, n++) {
      t["Ada"].send_live(to_everyone, MessageId{1}, n, Codec::opus, sound_of(48, 1));
      if (n > 8) t["Bob"].send_live(to_everyone, MessageId{2}, n, Codec::opus, sound_of(48, 1));
    }
  };
  t.w.air.run(30);
  for (const auto& i : ben.heard) heard[i.from.name]++;
  CHECK(heard["Ada"] >= 110 && heard["Bob"] == 0 && t.says("Bob").has("Someone else is talking"));
  t.w.air.run(45);
  heard.clear();
  for (const auto& i : ben.heard) heard[i.from.name]++;
  CHECK(heard["Ada"] <= 4 * 62 && heard["Bob"] > 0);  // a minute at most, then the next one
}

static void revoked_people_can_still_ask_for_help() {
  Town t({"Ana", "Ben"});
  t.add("Adm", Level::admin);
  t.w.air.run(5);
  const auto n = make_notice(t.w.owner, Action::revoke, permanent_id(t["Ana"].key()), t.tag("Ana"), "false alarms", 1, t.w.time());
  t.w.tower->command("notice " + to_hex(n->encode()));
  Ear ben;
  ben.listen(t["Ben"]);
  t["Ana"].command("emergency home");
  t["Ana"].send_voice(to_everyone, Codec::opus, 5, sound_of(5000, 1), Range::cluster, true);
  t.w.air.run(10);
  CHECK(t.says("Adm").has("Ana needs help") && ben.heard.empty());
  t["Ana"].command("text Ben: normal text");
  t.w.air.run(5);
  CHECK(ben.count(Kind::text) == 1);
}

// Three towers in a line: tower - B - C. Only neighbours are linked.
struct Line : Town {
  Line() : Town({"Ana"}) {
    tower("B").link_to("all");
    tower("C").link_to("all");
    move("C", "B");
    move("Bea", "B");
    move("Cat", "C");
    w.air.run(5);
    add("Bea");
    add("Cat");
    add("Bro", Level::broadcaster);
    w.air.run(30);
  }
};

static Square a_square(int32_t y, int32_t x, uint8_t kinds, int8_t snr, uint8_t who, uint16_t day) {
  Square s;
  s.y = y; s.x = x; s.kinds = kinds; s.snr = snr; s.day = day;
  s.who = {who, 0, 0}; s.who_size = 1;
  return s;
}

static void signal_map_merges_the_same_everywhere() {
  const uint16_t now = 20833;
  std::vector<Square> some;
  for (int i = 0; i < 400; i++)
    some.push_back(a_square(-20 + i % 9, -7 + i % 11, uint8_t(1u << i % 6 | (i % 5 == 2 ? Square::over_halow : 0)), int8_t(i * 37 % 100 - 50), uint8_t(i % 5), uint16_t(now - i * 7 % 200)));
  // Another order, and some twice: the same map.
  SignalMap a, b;
  for (const Square& s : some) a.add(s, now);
  for (size_t i = some.size(); i-- > 0;) { b.add(some[i], now); b.add(some[i * 7 % some.size()], now); }
  CHECK(a.size() == b.size() && a.size() > 99);
  for (size_t p = 0; p < SignalMap::parts; p++) CHECK(a.check(p) == b.check(p));
  // The best signal of a season stays, with whose it was. A new season starts again.
  SignalMap m;
  const uint16_t spring = uint16_t(now / 90 * 90);
  m.add(a_square(1, 1, Square::two_way, 40, 7, spring), now);
  m.add(a_square(1, 1, Square::dropped, Square::no_signal, 0, uint16_t(spring + 3)), now);
  CHECK(m.all()[0].kinds == (Square::two_way | Square::dropped) && m.all()[0].snr == 40 && m.all()[0].who[0] == 7 && m.all()[0].day == spring + 3);
  CHECK(m.add(a_square(1, 1, Square::dropped, Square::no_signal, 0, uint16_t(spring + 90)), uint16_t(spring + 90)) && m.all()[0].kinds == Square::dropped);
  CHECK(!m.add(a_square(1, 1, Square::two_way, 40, 7, spring), now) && m.all()[0].kinds == Square::dropped);
  // The numbers the app checks itself against, see app/test/app_test.dart.
  SignalMap x;
  x.add(a_square(56700, -81273, Square::two_way | Square::heard, -14, 0xAB, 20833), 20833);
  const size_t part = SignalMap::part_of(56700, -81273);
  CHECK(part == 11 && to_hex(x.save(part)) == "00dd7cfec287ab00000105f25161" && x.check(part) == 0x54E2D4BE);
  // HaLow has its own square in the same place, and neither touches the other.
  x.add(a_square(56700, -81273, Square::over_halow | Square::two_way, -71, 0xCD, 20833), 20833);
  x.add(a_square(56700, -81273, Square::over_halow | Square::dropped, Square::no_signal, 0, 20833), 20833);
  CHECK(x.size() == 2 && !x.all()[0].halow() && x.all()[0].snr == -14 && x.all()[1].halow() && x.all()[1].snr == -71 && x.all()[1].kinds == 97);
  CHECK(to_hex(x.save(part)) == "00dd7cfec287ab00000105f2516100dd7cfec287cd00000161b95161" && x.check(part) == 0xA31052DE);
  CHECK(!x.add(a_square(1, 1, Square::over_halow, 0, 1, 20833), 20833) && !x.add(a_square(1, 1, 128 | 1, 0, 1, 20833), 20833));
  // Full: the oldest goes, and it stays full of the same ones everywhere.
  SignalMap full, other;
  full.limit(50);
  other.limit(50);
  for (int i = 0; i < 80; i++) { full.add(a_square(i, 0, 1, 0, 1, uint16_t(now - i)), now); other.add(a_square(79 - i, 0, 1, 0, 1, uint16_t(now - 79 + i)), now); }
  CHECK(full.size() == 50 && other.size() == 50);
  for (size_t p = 0; p < SignalMap::parts; p++) CHECK(full.check(p) == other.check(p));
  full.drop_old(uint16_t(now + 340));
  CHECK(full.size() == 26);
}

static void signal_map_reaches_every_tower() {
  Line t;
  const auto now = uint16_t(t.w.time() / 86400);
  const auto give = [&](const std::string& who, const std::vector<Square>& all) {
    Writer w;
    w.u8(uint8_t(MapStep::give)); w.u8(1);
    for (const Square& s : all) s.write(w);
    CHECK(t[who].send_map(w.out));
    t.w.air.run(2);
  };
  // New squares go on at once, over every hop.
  give("Ana", {a_square(1, 1, Square::found, 8, 3, now), a_square(1, 2, Square::heard, 4, 3, now)});
  CHECK(t.tower_at("C").signal_map().size() == 2);
  // One that is off misses some, and catches up.
  t.away("C");
  give("Ana", {a_square(2, 1, Square::two_way, 8, 3, now)});
  t.back("C");
  CHECK(t.tower_at("C").signal_map().size() == 2);
  t.w.air.run(17 * TowerNode::map_every);
  CHECK(t.tower_at("C").signal_map().size() == 3);
  for (size_t p = 0; p < SignalMap::parts; p++) CHECK(t.tower_at("C").signal_map().check(p) == t.w.tower->signal_map().check(p));
  // It is still there after a power cut.
  std::vector<Square> more;
  for (int i = 0; i < 40; i++) more.push_back(a_square(3, i, Square::heard, 8, 3, now));
  give("Ana", more);
  t.w.air.run(TowerNode::save_map_every);
  t.w.boot_tower();
  CHECK(t.w.tower->signal_map().size() == 43);
  // A full memory gives up the saved map before it loses a ban.
  const auto saved_squares = [&] {
    size_t n = 0;
    for (const auto& d : t.w.tower_flash.data) if (d.first.rfind("map", 0) == 0 && d.first != "mapoff") n += d.second.size() / Square::size;
    return n;
  };
  CHECK(saved_squares() == 43);
  t.w.tower->command("time " + std::to_string(t.w.time()));
  t.w.tower_flash.room = 0;
  for (const auto& d : t.w.tower_flash.data) t.w.tower_flash.room += d.second.size();
  t.w.tower_flash.room += 20;  // enough for the clock and such, not for a ban
  const auto ban = make_notice(t.w.owner, Action::ban, permanent_id(t["Bea"].key()), t.tag("Bea"), "test", 1, t.w.time());
  t.w.tower->command("notice " + to_hex(ban->encode()));
  CHECK(!t.w.tower_says.has("NOT SAVED"));
  CHECK(saved_squares() == 0 && t.w.tower->signal_map().size() == 43);
}

static void linked_towers() {
  Line t;
  Ear bea, cat;
  bea.listen(t["Bea"]);
  cat.listen(t["Cat"]);
  CHECK(t.w.tower->connected() == 3 && t.tower_at("B").connected() == 3 && t.tower_at("C").connected() == 2);
  t["Ana"].command("text Cat: across three towers");
  t["Cat"].command("text Ana: and back");
  t.w.air.run(10);
  CHECK(t.count("Cat", "[Private] Ana: across three towers") == 1 && t.count("Ana", "Delivered to Cat.") == 1);
  CHECK(t.count("Ana", "[Private] Cat: and back") == 1 && t.count("Cat", "Delivered to Ana.") == 1);
  const Bytes s = sound_of(12000, 3);
  CHECK(t["Ana"].send_voice(permanent_id(t["Cat"].key()), Codec::opus, 12, s));
  t.w.air.run(10);
  CHECK(cat.count(Kind::voice) == 1 && cat.heard.back().sound == s);
  t["Ana"].command("public to all");
  t.w.air.run(10);
  CHECK(t.count("Bea", "to all") == 1 && t.count("Cat", "to all") == 1);
  // Local reaches only the next tower. Cluster reaches all.
  bea.heard.clear();
  cat.heard.clear();
  t["Bro"].send_voice(to_everyone, Codec::opus, 2, sound_of(2000, 1), Range::local);
  t.w.air.run(10);
  CHECK(bea.count(Kind::voice) == 1 && cat.count(Kind::voice) == 0);
  t["Bro"].send_voice(to_everyone, Codec::opus, 2, sound_of(2000, 1), Range::cluster);
  t.w.air.run(10);
  CHECK(bea.count(Kind::voice) == 2 && cat.count(Kind::voice) == 1);
  const Bytes f = sound_of(max_file, 7);
  CHECK(t["Ana"].send_file(permanent_id(t["Cat"].key()), "map", f));
  t.w.air.run(10);
  CHECK(cat.count(Kind::file) == 1 && last_file(cat).sound == f && bea.count(Kind::file) == 0);
  for (const char* x : {"B", "C"}) CHECK(t.tower_at(x).waiting() == 0);
  CHECK(t.w.tower->waiting() == 0);

  t["Ana"].command("group new Trio");
  t["Ana"].command("group add Trio: Cat");
  t.w.air.run(10);
  t["Cat"].command("text Trio: group works");
  t.w.air.run(10);
  CHECK(t.count("Ana", "[Trio] Cat: group works") == 1 && !t.says("Bea").has("group works"));
}

static void bans_spread_between_towers() {
  Line t;
  const auto n = make_notice(t.w.owner, Action::ban, permanent_id(t["Cat"].key()), t.tag("Cat"), "test", 1, t.w.time());
  t.w.tower->command("notice " + to_hex(n->encode()));
  t.w.air.run(5);
  CHECK(!t["Cat"].connected() || t.tower_at("C").connected() == 1);
  t.w.air.run(100);
  CHECK(!t["Cat"].connected() && t.says("Cat").has("banned"));

  // Two separate networks of towers: a person walking between them carries the ban.
  Town u({"Ana", "Eve"});
  u.tower("Lone");
  const auto m = make_notice(u.w.owner, Action::ban, permanent_id(u["Eve"].key()), u.tag("Eve"), "test", 1, u.w.time());
  u.w.tower->command("notice " + to_hex(m->encode()));
  u.w.air.run(5);
  u.move("Eve", "Lone");
  u.w.air.run(100);
  CHECK(u["Eve"].connected());  // it hasn't heard yet
  u.move("Ana", "Lone");
  u.away("tower");
  u.w.air.run(100);
  CHECK(u["Ana"].connected() && !u["Eve"].connected());
}

static void messages_follow_people() {
  Line t;
  t.away("Cat");
  t.w.air.run(90);
  t["Ana"].command("text Cat: catch up");
  t.w.air.run(30);
  CHECK(t.count("Ana", "Cat is away") == 1);
  t.move("Cat", "B");  // she comes back at another tower
  t.back("Cat");
  t.w.air.run(120);
  CHECK(t.count("Cat", "catch up") == 1 && t.count("Ana", "Delivered to Cat.") == 1);
  // A tower in the middle goes down. Text waits, then arrives.
  t.away("B");
  t.w.air.run(60);
  t["Ana"].command("text Cat: after the gap");
  t.w.air.run(60);
  t.back("B");
  t.w.air.run(200);
  CHECK(t.count("Cat", "after the gap") == 1);
}

static void emergency_crosses_towers() {
  Line t;
  t.move("Adm", "C");
  t.add("Adm", Level::admin);
  t.w.air.run(30);
  Ear ana;
  ana.listen(t["Ana"]);
  t["Ana"].command("emergency bridge");
  t.w.air.run(10);
  CHECK(t.says("Adm").has("At bridge"));
  t["Adm"].command("emergency open");
  t.w.air.run(10);
  CHECK(t.w.tower->emergency_open() && t.tower_at("B").emergency_open());
  for (int i = 0; i < 10; i++) t["Adm"].send_live(to_everyone, MessageId{5}, uint16_t(i), Codec::opus, sound_of(48, 1));
  t.w.air.run(1);
  CHECK(ana.count(Kind::live) == 10);
}

static void battery_steps() {
  Town t({"Ana", "Ben"});
  t.add("Adm", Level::admin);
  t.w.air.run(5);
  Ear ben;
  ben.listen(t["Ben"]);
  const Bytes s = sound_of(1000, 1);
  t.w.tower->set_battery(39);
  t["Ana"].send_voice(to_everyone, Codec::opus, 1, s);
  t.w.air.run(5);
  CHECK(ben.count(Kind::voice) == 0 && t.says("Ana").has("saving its battery"));
  CHECK(t["Ana"].send_voice(permanent_id(t["Ben"].key()), Codec::opus, 1, s));
  t.w.air.run(5);
  CHECK(ben.count(Kind::voice) == 1);
  t.w.tower->set_battery(28);
  t.w.air.run(2);
  CHECK(t.says("Ana").has("may switch off soon") && t.w.tower->wants_radio());
  t.w.tower->set_battery(24);
  CHECK(!t.w.tower->wants_radio());
  t.w.tower->set_battery(30);
  CHECK(!t.w.tower->wants_radio());
  t.w.tower->set_battery(35);
  CHECK(t.w.tower->wants_radio() && !t.w.tower->should_shut_down());
  t.w.air.run(100);
  t["Adm"].command("emergency open");
  t.w.air.run(3);
  t.w.tower->set_battery(20);
  CHECK(t.w.tower->wants_radio());  // stays on for the emergency
  t.w.tower->set_battery(10);
  CHECK(!t.w.tower->wants_radio() && t.w.tower->should_shut_down());
}

static void held_texts_survive_a_power_cut() {
  Town t({"Ana", "Ben"});
  t.away("Ben");
  t.w.air.run(60);
  t["Ana"].command("text Ben: do not lose me");
  t.w.air.run(400);
  t.w.boot_tower();
  t.w.tower->command("time " + std::to_string(t.w.time()));
  t.w.air.run(5);
  CHECK(t.w.tower->waiting() == 1);
  t.back("Ben");
  t.w.air.run(100);
  CHECK(t.count("Ben", "do not lose me") == 1 && t.count("Ana", "Delivered to Ben.") == 1);
  // Damaged, it must not stop the tower.
  t.w.tower_flash.data["held"] = sound_of(500, 1);
  t.w.tower_flash.data["held"][0] = 1;
  CHECK(t.w.boot_tower());
  t.w.tower->command("time " + std::to_string(t.w.time()));
  t.w.air.run(100);
  CHECK(t.w.tower->connected() == 2);
}

// Other towers repeat a ban every few seconds. One that comes while this tower's clock is still behind must count
// as soon as the clock is right.
static void a_ban_waits_for_the_clock() {
  World w;
  w.joined();
  CHECK(w.tower->connected() == 1);
  const auto n = make_notice(w.owner, Action::ban, permanent_id(w.radio->key()), w.tag(), "test", 1, w.time() + 5000);
  const std::string line = "notice " + to_hex(n->encode());
  w.tower->command(line);
  CHECK(w.tower->connected() == 1 && w.tower_says.has("not valid yet"));
  w.tower->command("time " + std::to_string(w.time() + 5000));
  w.tower->command(line);
  CHECK(w.tower->connected() == 0);
}

static void one_person_cant_fill_the_tower() {
  Town t({"Ana", "Ben", "Eve"});
  t.w.tower->set_memory(60 * 1024);
  t.away("Ben");
  t.w.air.run(60);
  t["Ana"].command("text Ben: small");
  t.w.air.run(5);
  for (int i = 0; i < 8; i++) {
    t["Eve"].send_voice(permanent_id(t["Ben"].key()), Codec::opus, 30, sound_of(30000, uint8_t(i)));
    t.w.air.run(90);
  }
  t.back("Ben");
  t.w.air.run(100);
  CHECK(t.count("Ben", "small") == 1);
}

static void mesh_packets_pass_through() {
  Town t({"Ana", "Ben"});
  std::vector<Bytes> out, in;
  t.w.tower->on_mesh_out = [&](const Bytes& b) { out.push_back(b); };
  t["Ben"].on_mesh = [&](const Bytes& b) { in.push_back(b); };
  const Bytes p = sound_of(200, 3);
  CHECK(t["Ana"].send_mesh(p) && !t["Ana"].send_mesh(sound_of(256, 1)));
  t.w.tower->mesh_in(p);
  t.w.air.run(2);
  CHECK(out.size() == 1 && out[0] == p && in.size() == 2 && in[0] == p && in[1] == p);
}

struct Slots : Programs {
  Bytes run, next;
  bool used = false;
  Bytes read_running(uint32_t at, size_t n) override { return Bytes(run.begin() + long(at), run.begin() + long(at + n)); }
  Arr<32> hash_running(uint32_t size) override { return size <= run.size() ? sha256(Bytes(run.begin(), run.begin() + long(size))) : Arr<32>{}; }
  bool begin(uint32_t size) override { next.assign(size, 0); return size < 100000; }
  bool write(uint32_t at, const Bytes& d) override { std::copy(d.begin(), d.end(), next.begin() + long(at)); return true; }
  Bytes read_written(uint32_t at, size_t n) override { return Bytes(next.begin() + long(at), next.begin() + long(at + n)); }
  Arr<32> hash_written(uint32_t) override { return sha256(next); }
  bool use_written() override { used = true; return true; }
};

static void updates_spread_with(uint32_t loss) {
  Line t;
  std::map<std::string, Slots> slots;
  const Bytes old = sound_of(30000, 1), fresh = sound_of(40000, 9);
  auto node = [&](const std::string& n) { return t.w.air.nodes[n]; };
  const std::vector<std::string> all{"Ana", "tower", "B", "C", "Cat"};
  for (const auto& n : all) { slots[n].run = old; node(n)->use_updates(slots[n], 1); }
  const Bytes good = Release::make(t.w.owner.key, 2, fresh).encode();
  // Not signed by the owner, changed, or older: refused.
  auto app = [&](Step s, const Bytes& b) { t["Ana"].updater().receive(*t["Ana"].owner(), "app", s, b); };
  std::vector<Bytes> asked;
  t["Ana"].on_app_update = [&](const Bytes& b) { asked.push_back(b); };
  app(Step::offer, Release::make(SigningKey::generate(), 2, fresh).encode());
  Bytes changed = good;
  changed[5] ^= 4;
  app(Step::offer, changed);
  app(Step::offer, Release::make(t.w.owner.key, 0, fresh).encode());
  CHECK(asked.empty());
  auto feed = [&](const Bytes& program) {
    for (int i = 0; i < 100 && !asked.empty(); i++) {
      const Bytes ask = asked.back();
      Reader r(ask);
      asked.clear();
      r.u8();
      const uint32_t v = r.u32(), at = r.u32(), n = r.u16();
      Writer w;
      w.u32(v);
      w.u32(at);
      w.raw(Bytes(program.begin() + long(at), program.begin() + long(std::min<size_t>(program.size(), at + n))));
      app(Step::data, w.out);
    }
  };
  // Pushed by hand to one's own radio, unsigned: works from the app only, and stays there.
  Release own = Release::make(t.w.owner.key, 1, fresh);
  own.signature = {};
  t["Cat"].updater().receive(*t["Cat"].owner(), "tower", Step::offer, own.encode());
  CHECK(t["Cat"].updater().percent() == 0 && slots["Cat"].next.empty());
  app(Step::offer, own.encode());
  CHECK(asked.size() == 1);
  feed(fresh);
  CHECK(slots["Ana"].used && slots["Ana"].next == fresh && t["Ana"].updater().ready());
  slots["Ana"].used = false;
  t.boot("Ana");
  t["Ana"].use_updates(slots["Ana"], 1);
  t["Ana"].on_app_update = [&](const Bytes& b) { asked.push_back(b); };
  asked.clear();
  t.w.air.run(60);
  CHECK(t.w.tower->updater().percent() == 0 && slots["tower"].next.empty());
  // Not automatic: it only says so, until the person agrees.
  t["Cat"].command("updates off");
  // The app sends it to one radio.
  app(Step::offer, good);
  Bytes damaged = fresh;
  damaged[20000] ^= 1;
  feed(damaged);
  CHECK(!slots["Ana"].used && !t["Ana"].updater().ready());
  t.w.air.run(700);
  asked.clear();
  app(Step::offer, good);
  feed(fresh);
  CHECK(slots["Ana"].used && slots["Ana"].next == fresh);
  t.w.air.run(5);
  CHECK(t["Ana"].should_restart());
  // Each one restarts into it, then passes it on. A quarter of the packets are lost.
  uint32_t n = loss;
  t.w.air.lose = [&n](const Air::Item&) { return ((n = n * 1103515245 + 12345) >> 16) % 4 == 0; };
  auto restart = [&](const std::string& who, Node& now) {
    Slots& s = slots[who];
    CHECK(s.used && s.next == fresh);
    s.run = s.next;
    now.use_updates(s, 2);
  };
  const uint32_t hour = 12 * Updater::offer_every;  // enough offers that one gets through
  t.boot("Ana");
  restart("Ana", t["Ana"]);
  t.w.air.run(hour);
  t.w.boot_tower();
  t.w.tower->command("time " + std::to_string(t.w.time()));
  restart("tower", *t.w.tower);
  t.w.air.run(hour);
  for (const char* x : {"B", "C"}) {
    auto& m = t.people[x];
    m.tower = std::make_unique<TowerNode>(m.flash, m.hw, canada::halow_radios[0], t.w.air.from(x), m.says.print());
    t.w.air.nodes[x] = m.tower.get();
    m.tower->start();
    m.tower->command("time " + std::to_string(t.w.time()));
    m.tower->link_to("all");
    restart(x, *m.tower);
    t.w.air.run(hour);
  }
  CHECK(!slots["Cat"].used && t.says("Cat").has("Update 2 is available"));
  t["Cat"].command("update");
  t.w.air.run(hour);
  CHECK(slots["Cat"].used && slots["Cat"].next == fresh);
  // A bug report says what happened, but not who or what was said.
  t["Cat"].command("text Ana: a secret");
  t.w.air.run(5);
  t.says("Cat").all.clear();
  t["Cat"].command("report");
  CHECK(t.says("Cat").has("Getting update 2") && !t.says("Cat").has("Ana") && !t.says("Cat").has("secret") && !t.says("Cat").has("C."));
}
// Other packets are lost each time. With only one pattern, a lost offer went unnoticed for months.
static void updates_spread() {
  for (uint32_t loss : {5u, 7919u, 15838u, 23757u, 39595u, 63352u}) updates_spread_with(loss);
}

int main(int argc, char** argv) {
  if (!crypto_init()) return 1;
  struct { const char* name; void (*run)(); } tests[] = {
      {"asks for access, then joins and stays", asks_then_joins},
      {"radio stays silent until its label is confirmed", silent_until_label_confirmed},
      {"only certified parts and allowed channels", only_certified_parts},
      {"a ban disconnects, and survives a power cut and a wipe", ban_disconnects_and_survives},
      {"a restart keeps the network", restart_keeps_the_network},
      {"a tower finds the time again", tower_finds_the_time_again},
      {"the clock can't go behind a ban", clock_cant_go_behind_a_ban},
      {"the signal map merges the same everywhere", signal_map_merges_the_same_everywhere},
      {"the signal map reaches every tower", signal_map_reaches_every_tower},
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
      {"voice messages", voice_messages},
      {"voice survives losses and absence", voice_survives_losses_and_absence},
      {"small files", small_files},
      {"files survive losses and absence", files_survive_losses_and_absence},
      {"files wait their turn", files_wait_their_turn},
      {"files in groups, and a full tower", files_in_groups_and_a_full_tower},
      {"files and older firmware", files_and_older_firmware},
      {"hostile files", hostile_files},
      {"levels limit public voice", levels_limit_public_voice},
      {"private groups", private_groups},
      {"emergencies", emergencies},
      {"live voice has one speaker", live_voice_has_one_speaker},
      {"revoked people can still ask for help", revoked_people_can_still_ask_for_help},
      {"linked towers", linked_towers},
      {"bans spread between towers", bans_spread_between_towers},
      {"messages follow people", messages_follow_people},
      {"an emergency crosses towers", emergency_crosses_towers},
      {"battery steps", battery_steps},
      {"held texts survive a power cut", held_texts_survive_a_power_cut},
      {"a ban waits for the clock", a_ban_waits_for_the_clock},
      {"one person can't fill the tower", one_person_cant_fill_the_tower},
      {"updates spread", updates_spread},
      {"MeshCore packets pass through unchanged", mesh_packets_pass_through},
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
