// Small networks that join together, and their votes: the papers on their own, then whole networks
// made only with the commands that the app uses.
#include <random>
#include "pretend.h"
#include "hopcell/scout.h"

struct Owners {
  std::vector<SigningKey> k;
  explicit Owners(size_t n) { for (size_t i = 0; i < n; i++) k.push_back(SigningKey::generate()); }
  Id id(size_t i) const { return network_id(k[i].pub); }
  Bytes join(size_t a, size_t b, Time at) const {
    Pact p;
    p.start(k[b].pub, k[b].pub);
    p.take(p.ask(k[a], "net" + std::to_string(a), k[b].pub, at), at);
    return p.accept(k[b], "net" + std::to_string(b), k[a].pub);
  }
  // A line of networks, each joined to the next, as the owner of `who` sees it.
  Pact all(size_t who, Time at) const {
    Pact p;
    p.start(k[who].pub, k[who].pub);
    for (int again = 0; again < int(k.size()); again++) for (size_t i = 0; i + 1 < k.size(); i++) p.take(join(i, i + 1, at), at);
    return p;
  }
  Credential card(size_t n, Role role, const std::string& name, Time at, SigningKey* key = nullptr) const {
    const SigningKey s = SigningKey::generate();
    if (key) *key = s;
    Id tag{};
    random_bytes(tag.data(), tag.size());
    return *issue(Issuer{k[n], k[n].pub, std::nullopt}, s.pub, tag, Grant{role, role == Role::tower ? Level::none : Level::user, name, 0, 365}, at);
  }
};
static constexpr Time day = 86400, hour = 3600;

static Proposal about(Matter m, const Credential& c, const std::string& why = "test") {
  Proposal p;
  p.matter = m;
  p.subject = c;
  p.reason = why;
  return p;
}
static Proposal numbers(Matter m, uint8_t a, uint8_t b = 0, uint8_t c = 0) {
  Proposal p;
  p.matter = m;
  p.a = a; p.b = b; p.c = c;
  return p;
}
static Verdict state(const Pact& p, const Id& id) { const auto c = p.cases().find(id); return c == p.cases().end() ? Verdict::counting : c->second.outcome; }

static void both_must_agree() {
  Owners o(3);
  Pact a, b;
  a.start(o.k[0].pub, o.k[0].pub);
  b.start(o.k[1].pub, o.k[1].pub);
  const Bytes ask = a.ask(o.k[0], "Ana", o.k[1].pub, today);
  CHECK(a.take(ask, today) && b.take(ask, today));
  CHECK(!a.joined() && !b.joined());                       // asking is not enough
  CHECK(a.accept(o.k[0], "Ana", o.k[0].pub).empty());      // nobody accepts their own request
  // Somebody else signs as if they were the other owner.
  auto forged = *Pact::agreement_of(ask);
  forged.whole = true;
  forged.other_name = "Bob";
  forged.second = sign(o.k[2], "HopCell join yes v1", forged.join_body());
  CHECK(!a.take(forged.encode(), today));
  const Bytes yes = b.accept(o.k[1], "Bob", o.k[0].pub);
  Bytes changed = yes;
  changed[70] ^= 1;                                        // another date
  CHECK(!a.take(changed, today) && !a.joined());
  CHECK(a.take(yes, today) && b.take(yes, today));
  CHECK(a.joined() && b.joined() && a.asks().empty() && b.asks().empty());
  CHECK(a.network_name(o.id(1)) == "Bob" && b.network_name(o.id(0)) == "Ana");
  CHECK(!a.take(yes, today));                              // a copy changes nothing
  // Either one ends it alone, and the old agreement can't bring it back.
  const Bytes end = b.finish(o.k[1], o.k[0].pub, today + 5);
  CHECK(a.take(end, today + 5) && !a.joined() && !a.take(yes, today + 6) && !a.joined());
  CHECK(b.take(end, today + 5) && !b.joined());
  // They can join again.
  const Bytes again = a.ask(o.k[0], "Ana", o.k[1].pub, today + 5);
  CHECK(b.take(again, today + 6) && b.take(b.accept(o.k[1], "Bob", o.k[0].pub), today + 6) && b.joined());
  // A third network can't end it for them.
  Ending e{o.k[2].pub, o.k[0].pub, today + 9, {}};
  e.sig = sign(o.k[2], "HopCell join end v1", e.body());
  Ending f{o.k[1].pub, o.k[0].pub, today + 9, {}};
  f.sig = sign(o.k[2], "HopCell join end v1", f.body());
  b.take(e.encode(), today + 9);
  CHECK(!b.take(f.encode(), today + 9) && b.joined());
  // Refused: it doesn't come back from another tower.
  Pact c;
  c.start(o.k[2].pub, o.k[2].pub);
  const Bytes q = a.ask(o.k[0], "Ana", o.k[2].pub, today);
  CHECK(c.take(q, today) && c.take(c.finish(o.k[2], o.k[0].pub, today + 1), today + 1) && c.asks().empty() && !c.take(q, today + 2));
  // Dates from the future, strangers' requests, old requests.
  CHECK(!c.take(a.ask(o.k[0], "Ana", o.k[2].pub, today + 700), today));
  CHECK(!c.take(a.ask(o.k[0], "Ana", o.k[1].pub, today), today));
  Pact d;
  d.start(o.k[2].pub, o.k[2].pub);
  CHECK(!d.take(a.ask(o.k[0], "Ana", o.k[2].pub, today), today + 31 * day));
}

static void through_others() {
  Owners o(4);
  const Pact p = o.all(0, today);
  CHECK(p.networks().size() == 4 && p.knows(o.id(3)) && p.may_link(o.id(3)));
  Pact q = p;
  // The middle link ends: the far two are gone.
  CHECK(q.take(q.finish(o.k[2], o.k[1].pub, today + 9), today + 9) && q.networks().size() == 2);
  // Ended with a neighbour that others still connect: on the same network, but no direct link.
  Pact r = p;
  CHECK(r.take(o.join(0, 3, today), today));
  CHECK(r.take(r.finish(o.k[0], o.k[1].pub, today + 9), today + 9) && r.networks().size() == 4 && !r.may_link(o.id(1)) && r.may_link(o.id(2)));
  // Networks that nobody here is joined to don't get in.
  Owners x(2);
  CHECK(!q.take(x.join(0, 1, today), today));
  // 16 at most.
  Owners many(18);
  CHECK(many.all(0, today).networks().size() == 16);
}

static void counting() {
  const auto run = [](size_t members, bool outsider, uint8_t percent, uint8_t least, int yes, int no, Time at) {
    Proposal p;
    p.at = today;
    p.rules = {5, percent, least};
    Id out{};
    for (size_t i = 0; i < members; i++) { Id m{}; m[0] = uint8_t(i + 1); p.members.push_back(m); out = m; }
    if (outsider) { Credential c; c.pass.network = out; p.subject = c; }
    std::vector<Vote> v;
    for (int i = 0; i < yes + no; i++) { Vote x; x.yes = i < yes; x.at = today + Time(i); x.sig[0] = uint8_t(i); v.push_back(x); }
    Time closed = 0;
    return count_votes(p, v, at, &closed);
  };
  using V = Verdict;
  const Time soon = today + day, end = today + 5 * day;
  // 80% of those who may vote ends it at once.
  CHECK(run(10, false, 80, 50, 7, 0, soon) == V::counting && run(10, false, 80, 50, 8, 0, soon) == V::passed);
  CHECK(run(10, false, 80, 50, 0, 7, soon) == V::counting && run(10, false, 80, 50, 0, 8, soon) == V::failed);
  // The tower's own owner has no vote: 8 of 9 is over 80%, 7 of 9 is not.
  CHECK(run(10, true, 80, 50, 8, 0, soon) == V::passed && run(10, true, 80, 50, 7, 0, soon) == V::counting);
  // After 5 days, 80% of the answers, if half of all owners voted.
  CHECK(run(10, false, 80, 50, 4, 1, end - 1) == V::counting && run(10, false, 80, 50, 4, 1, end) == V::passed);
  CHECK(run(10, false, 80, 50, 3, 2, end) == V::failed && run(10, false, 80, 50, 4, 0, end) == V::failed);
  CHECK(run(10, false, 80, 50, 0, 0, end) == V::failed);
  // Half is rounded up, and counts the tower's owner too.
  CHECK(run(5, true, 80, 50, 2, 0, end) == V::failed && run(5, true, 80, 50, 3, 0, end) == V::passed);
  CHECK(run(3, true, 80, 50, 1, 0, end) == V::failed && run(3, true, 80, 50, 2, 0, soon) == V::passed);
  CHECK(run(2, true, 80, 50, 1, 0, soon) == V::passed);
  CHECK(run(10, false, 51, 100, 9, 0, end) == V::failed && run(10, false, 51, 100, 10, 0, end) == V::passed);
}

static void voting() {
  Owners o(5);
  std::vector<Pact> seen;
  for (size_t i = 0; i < 5; i++) seen.push_back(o.all(i, today));
  const auto everyone = [&](const Bytes& b, Time t) { int n = 0; for (auto& p : seen) n += p.take(b, t); return n; };
  Time t = today + 2 * hour;
  const Credential tower = o.card(4, Role::tower, "Hill", today), other = o.card(4, Role::tower, "Lake", today);
  const Bytes paper = seen[0].propose(o.k[0], about(Matter::remove_tower, tower), t);
  const Id id = Pact::proposal_of(paper)->id();
  CHECK(everyone(paper, t) == 5);
  CHECK(seen[4].vote(o.k[4], id, false, t).empty());       // its owner has no vote
  Vote v{o.k[4].pub, id, false, t, {}};
  v.sig = sign(o.k[4], "HopCell vote v1", v.body());
  CHECK(everyone(v.encode(), t) == 0);
  CHECK(everyone(seen[0].vote(o.k[0], id, true, t), t) == 5);
  CHECK(seen[0].vote(o.k[0], id, false, t).empty());       // can't be changed
  Vote twice{o.k[0].pub, id, false, t + 1, {}};
  twice.sig = sign(o.k[0], "HopCell vote v1", twice.body());
  CHECK(everyone(twice.encode(), t + 1) == 0);
  Vote forged{o.k[1].pub, id, true, t, {}};
  forged.sig = sign(o.k[0], "HopCell vote v1", forged.body());
  CHECK(everyone(forged.encode(), t) == 0);
  CHECK(everyone(seen[1].vote(o.k[1], id, true, t), t) == 5 && everyone(seen[2].vote(o.k[2], id, true, t), t) == 5);
  CHECK(state(seen[0], id) == Verdict::counting && seen[0].check(tower, t) == Result::ok);
  CHECK(everyone(seen[3].vote(o.k[3], id, true, t), t) == 5);  // 4 of 4
  for (auto& p : seen) CHECK(state(p, id) == Verdict::passed && p.barred(tower.pass.key));
  CHECK(seen[0].check(tower, t) == Result::removed && seen[0].check(other, t) == Result::ok);
  // Its own network's people can still use it. Its own network's other towers refuse it too.
  CHECK(seen[4].check(tower, t) == Result::ok);
  NoticeStore none(o.k[4].pub);
  CHECK(seen[4].check(tower, t, &none) == Result::removed);
  // Let back in, by the same rules.
  t += day;
  const Bytes back = seen[1].propose(o.k[1], about(Matter::let_back, tower), t);
  const Id bid = Pact::proposal_of(back)->id();
  everyone(back, t);
  for (size_t i = 0; i < 4; i++) everyone(seen[i].vote(o.k[i], bid, true, t), t);
  for (auto& p : seen) CHECK(state(p, bid) == Verdict::passed && !p.barred(tower.pass.key));
  // A vote that runs its full time. Two of five didn't answer.
  t += day;
  const Bytes channel = seen[0].propose(o.k[0], numbers(Matter::channel, 37), t);
  const Id cid = Pact::proposal_of(channel)->id();
  everyone(channel, t);
  for (size_t i = 0; i < 3; i++) everyone(seen[i].vote(o.k[i], cid, true, t), t);
  for (Time x = t; x <= t + 6 * day; x += 300) for (auto& p : seen) p.tick(x);
  for (auto& p : seen) CHECK(state(p, cid) == Verdict::passed && p.channel() == 37 && p.channel_from() == t + 5 * day);
  // Whoever leaves isn't bound any more.
  t += 7 * day;
  Pact gone = seen[0];
  gone.take(gone.finish(o.k[0], o.k[1].pub, t), t);
  CHECK(!gone.joined() && gone.channel() == 0);
}

static void votes_and_cheats() {
  Owners o(5);
  Pact honest = o.all(1, today);
  Time t = today + 2 * hour;
  const Credential tower = o.card(4, Role::tower, "Hill", today);
  Pact cheat = o.all(0, today);
  const auto with = [&](std::function<void(Proposal&)> change) {
    Proposal p = *Pact::proposal_of(cheat.propose(o.k[0], about(Matter::remove_tower, tower), t));
    change(p);
    p.sig = sign(o.k[0], "HopCell proposal v1", p.body());
    return p.encode();
  };
  Pact copy = honest;
  CHECK(copy.take(with([](Proposal&) {}), t));
  // Leaving out those who would say no.
  for (size_t gone = 1; gone < 5; gone++) CHECK(!honest.take(with([&](Proposal& p) { p.members.erase(std::find(p.members.begin(), p.members.end(), o.id(gone))); }), t));
  // Adding made-up networks that would say yes.
  CHECK(!honest.take(with([&](Proposal& p) { Owners fake(6); for (size_t i = 0; i < 6; i++) p.members.push_back(fake.id(i)); std::sort(p.members.begin(), p.members.end()); }), t));
  // Easier rules than those in force, a shorter time, nonsense.
  CHECK(!honest.take(with([](Proposal& p) { p.rules.percent = 51; }), t));
  CHECK(!honest.take(with([](Proposal& p) { p.rules.days = 1; }), t));
  CHECK(!honest.take(with([](Proposal& p) { p.rules.least = 1; }), t));
  CHECK(!honest.take(with([](Proposal& p) { p.matter = Matter::channel; p.subject.reset(); p.a = 200; }), t));
  CHECK(!honest.take(with([&](Proposal& p) { p.at = t + 3600; }), t));
  // Starting one about a tower of one's own, or with a key that nobody signed, or saying it is from another network.
  CHECK(cheat.propose(o.k[0], about(Matter::remove_tower, o.card(0, Role::tower, "Mine", today)), t).empty());
  CHECK(!honest.take(with([&](Proposal& p) { p.subject->pass.name = "Lake"; }), t));
  CHECK(!honest.take(with([&](Proposal& p) { p.subject->pass.network = o.id(3); }), t));
  // A person as a tower, a tower as a person.
  CHECK(cheat.propose(o.k[0], about(Matter::ban_person, tower), t).empty());
  CHECK(cheat.propose(o.k[0], about(Matter::remove_tower, o.card(3, Role::client, "Bob", today)), t).empty());
  // Signed by somebody who isn't an owner.
  Proposal p = *Pact::proposal_of(cheat.propose(o.k[0], about(Matter::remove_tower, tower), t));
  p.sig = sign(o.k[1], "HopCell proposal v1", p.body());
  CHECK(!honest.take(p.encode(), t));
  // Three open votes for each owner.
  int kept = 0;
  for (int i = 0; i < 6; i++) kept += honest.take(cheat.propose(o.k[0], numbers(Matter::channel, 37), t + Time(i)), t + 10);
  CHECK(kept == 3);
  // A vote with an old date, long after it ended.
  Pact late = o.all(1, today);
  const Bytes paper = cheat.propose(o.k[0], about(Matter::remove_tower, tower), t);
  const Id id = Pact::proposal_of(paper)->id();
  late.take(paper, t);
  cheat.take(paper, t);
  late.take(cheat.vote(o.k[0], id, true, t), t);
  const Bytes held = cheat.vote(o.k[1], id, true, t), held2 = cheat.vote(o.k[2], id, true, t);
  for (Time x = t; x <= t + 7 * day; x += 300) late.tick(x);
  CHECK(state(late, id) == Verdict::failed);
  CHECK(!late.take(held, t + 7 * day) && !late.take(held2, t + 7 * day) && state(late, id) == Verdict::failed);
  // Rubbish.
  for (int i = 0; i < 3000; i++) {
    Bytes b = paper;
    uint8_t r[3];
    random_bytes(r, 3);
    b[(r[0] * 256u + r[1]) % b.size()] ^= uint8_t(r[2] | 1);
    if (i % 3 == 0) b.resize(r[1] * 2u % b.size());
    if (honest.take(b, t)) { CHECK(false); break; }
  }
}

// However the papers arrive, everyone ends up with the same result.
static void any_order() {
  Owners o(5);
  Time t = today + 2 * hour;
  Pact p = o.all(0, today);
  std::vector<Bytes> papers;
  for (size_t i = 0; i < 4; i++) papers.push_back(o.join(i, i + 1, today));
  const auto put = [&](const Bytes& b, Time at) { CHECK(p.take(b, at)); papers.push_back(b); };
  const Credential bob = o.card(4, Role::client, "Bob", today);
  for (int round = 0; round < 3; round++) {
    const Bytes b = p.propose(o.k[0], round == 1 ? numbers(Matter::limits, 10, 20, 6) : about(round ? Matter::let_back : Matter::ban_person, bob), t);
    put(b, t);
    for (size_t i = 0; i < 4; i++) put(p.vote(o.k[i], Pact::proposal_of(b)->id(), true, t + Time(i)), t + 10);
    t += hour;
  }
  CHECK(!p.barred(bob.pass.key) && p.limits().voice_seconds == 10 && p.limits().file_kb == 20 && p.limits().hours == 6);
  for (int i = 0; i < 20; i++) {
    Pact q;
    q.start(o.k[3].pub, o.k[3].pub);
    for (size_t n = papers.size(); n > 1; n--) { uint8_t r; random_bytes(&r, 1); std::swap(papers[n - 1], papers[r % n]); }
    for (int again = 0; again < 8; again++) for (const Bytes& b : papers) q.take(b, t);
    CHECK(q.papers(false) == p.papers(false) && !q.barred(bob.pass.key) && q.limits().hours == 6);
    // And it is all still there after a restart.
    Flash f;
    Pact r;
    r.start(o.k[3].pub, o.k[3].pub);
    CHECK(q.save(f) && r.load(f) && r.papers(false) == q.papers(false) && r.limits().hours == 6 && r.networks() == q.networks());
  }
}

// --- Whole networks ---

struct Net {
  struct Box { Flash flash; Lines says; std::vector<std::string> news; HardwareId hw{}; std::unique_ptr<TowerNode> tower; std::unique_ptr<RadioNode> radio; };
  Air air;
  std::map<std::string, Box> all;
  Time time() const { return today + air.seconds; }

  Node& node(const std::string& n) { Box& b = all[n]; return b.tower ? static_cast<Node&>(*b.tower) : *b.radio; }
  // The last line that starts like this, after giving a command.
  std::string say(const std::string& n, const std::string& line, const std::string& start = "") {
    all[n].says.all.clear();
    node(n).command(line);
    for (const auto& l : all[n].says.all) if (l.rfind(start, 0) == 0) return l;
    return "";
  }
  bool shows(const std::string& n, const std::string& part) { say(n, "net"); return all[n].says.has(part); }
  std::string id(const std::string& n, const char* what) { const std::string l = say(n, "id", what); return l.substr(13); }

  void boot(const std::string& n, bool tower) {
    Box& b = all[n];
    if (b.hw == HardwareId{}) random_bytes(b.hw.data(), b.hw.size());
    if (tower) {
      b.tower = std::make_unique<TowerNode>(b.flash, b.hw, canada::halow_radios[0], air.from(n), b.says.print());
      b.tower->on_news = [&b](const std::string& s) { b.news.push_back(s); };
    } else {
      b.radio = std::make_unique<RadioNode>(b.flash, b.hw, canada::halow_radios[0], "all", air.from(n), b.says.print());
    }
    Node& x = node(n);
    air.nodes[n] = &x;
    CHECK(x.start());
    x.command("label " + label);
    x.command("time " + std::to_string(time()));
  }
  // An owner with a radio and one tower, as the app does it.
  void owner(const std::string& n) {
    boot(n, false);
    node(n).command("name " + n);
    CHECK(say(n, "network new " + n + "net", "network|made|") == "network|made|" + n + "net");
    tower(n, n + "tower");
    air.home[n] = n + "tower";
  }
  void tower(const std::string& of, const std::string& n) {
    boot(n, true);
    const std::string setup = say(of, "network tower " + id(n, "signing key") + " " + id(n, "hardware ID") + " " + n, "setup ");
    CHECK(say(n, setup, "Tower is ready") != "");
  }
  void person(const std::string& of, const std::string& n) {
    boot(n, false);
    node(n).command("name " + n);
    node(n).command("owner " + id_of_owner(of));
    air.home[n] = of + "tower";
    air.run(3);
    const std::string q = say(of + "tower", "requests", request_code(node(n).key()));
    const std::string key = q.substr(q.find("key ") + 4, 64), tag = q.substr(q.find("tag ") + 4, 32);
    say(of + "tower", say(of, "network key " + key + " " + tag + " 1 " + n, "approve "));
    air.run(70);
    CHECK(all[n].radio->connected());
  }
  std::string id_of_owner(const std::string& of) { return to_hex(all[of].radio->owner()->data(), 32); }
  std::string network(const std::string& of) { return to_hex(network_id(*all[of].radio->owner()).data(), 16); }
  std::string box(const std::string& n) { return to_hex(permanent_id(node(n).key()).data(), 16); }
  // One tower comes near another and visits it, as the firmware does.
  void meet(const std::string& a, const std::string& b) {
    all[a].tower->visit(b);
    air.run(4);
    CHECK(!all[a].tower->visiting());
  }
  void join(const std::string& a, const std::string& b) {
    meet(a + "tower", b + "tower");
    CHECK(say(a, "net ask " + network(b), "Asked") != "");
    air.run(2);
    CHECK(all[a + "tower"].tower->wants_to_meet(network_id(*all[b].radio->owner())) == 2);
    meet(a + "tower", b + "tower");
    air.run(2);
    CHECK(shows(b, "net|ask|" + network(a) + "|" + a + "net|in|"));
    CHECK(say(b, "net accept " + network(a), "Your networks are joined") != "");
    air.run(2);
    meet(b + "tower", a + "tower");
    CHECK(all[a + "tower"].tower->should_link(network_id(*all[b].radio->owner())));
    all[a + "tower"].tower->link_to(b + "tower");
    air.run(80);
  }
  int count(const std::string& n, const std::string& part) { int c = 0; for (const auto& l : all[n].says.all) c += l.find(part) != std::string::npos; return c; }
};

static void two_networks() {
  Net n;
  n.owner("Ana");
  n.owner("Bob");
  n.person("Bob", "Cat");
  n.air.run(20);
  CHECK(n.all["Ana"].radio->connected() && n.all["Ana"].radio->level() == Level::admin);
  CHECK(!n.shows("Ana", "net|person|" + n.box("Bob")));
  // Somebody from the other network can't use a tower before they join.
  n.air.home["Cat"] = "Anatower";
  n.all["Cat"].radio->command("join");
  n.air.nodes.erase("Bobtower");
  n.air.run(50);
  CHECK(!n.all["Cat"].radio->connected());
  n.air.nodes["Bobtower"] = &n.node("Bobtower");
  n.air.home["Cat"] = "Bobtower";
  n.air.run(70);

  n.meet("Anatower", "Bobtower");
  CHECK(n.all["Anatower"].news.size() == 1 && n.all["Bobtower"].news.size() == 1);
  CHECK(n.shows("Ana", "net|near|" + n.network("Bob") + "|Bobtower|"));
  n.meet("Anatower", "Bobtower");
  CHECK(n.all["Anatower"].news.size() == 1);               // told once
  CHECK(!n.shows("Cat", "net|near|"));
  n.join("Ana", "Bob");
  for (const char* who : {"Ana", "Bob"}) CHECK(n.shows(who, "|1|2|5|"));
  CHECK(n.shows("Cat", "net|with|" + n.network("Ana") + "|Ananet"));
  CHECK(n.all["Anatower"].tower->pact().towers().size() == 2);
  // People of both see each other, and texts and voice go across.
  n.air.run(20);
  CHECK(n.shows("Ana", "net|person|" + n.box("Cat")));
  n.all["Cat"].says.all.clear();
  n.node("Ana").command("text Cat: hello across");
  n.air.run(15);
  CHECK(n.all["Cat"].says.has("Ana: hello across"));
  // Cat walks over to Ana's tower.
  n.air.home["Cat"] = "Anatower";
  n.air.nodes.erase("Bobtower");
  n.air.run(60);
  CHECK(n.all["Cat"].radio->connected() && n.all["Cat"].radio->tower_name() == "Anatower");
  n.air.nodes["Bobtower"] = &n.node("Bobtower");
  n.air.run(60);

  // Ana's tower refuses Cat. Bob is warned, and Bob's tower still takes Cat.
  n.all["Bobtower"].news.clear();
  CHECK(n.say("Ana", "network ban " + n.box("Cat") + " rude", "Banned") != "");
  n.air.run(50);
  CHECK(!n.all["Cat"].radio->connected());
  n.air.home["Cat"] = "Bobtower";
  n.air.run(100);
  CHECK(n.all["Cat"].radio->connected());
  CHECK(n.all["Bobtower"].news.size() == 1 && n.all["Bobtower"].news[0].find("Ananet banned Cat") == 0);  // warned, and Bob decides
  // Bob bans Cat at home: Ana's tower tells Ana.
  n.all["Anatower"].news.clear();
  CHECK(n.say("Bob", "network ban " + n.box("Cat") + " spam", "Banned") != "");
  n.air.run(50);
  CHECK(!n.all["Cat"].radio->connected() && n.all["Anatower"].news.size() == 1 && n.all["Anatower"].news[0].find("Bobnet banned") == 0);
  n.air.run(600);
  CHECK(n.all["Anatower"].news.size() == 1);
  CHECK(n.say("Bob", "network banned", "banned|" + n.box("Cat")) != "");
  CHECK(n.say("Bob", "network unban " + n.box("Cat"), "Allowed back") != "");
  n.air.run(100);
  CHECK(n.all["Cat"].radio->connected());

  // Bob ends it alone.
  CHECK(n.say("Bob", "net end " + n.network("Ana"), "Ended") != "");
  n.air.run(30);
  CHECK(!n.all["Bobtower"].tower->pact().joined());
  CHECK(!n.all["Anatower"].tower->pact().joined());
  n.air.run(60);
  CHECK(!n.shows("Ana", "net|with|") && !n.shows("Ana", "net|person|" + n.box("Bob")));
}

static void four_networks_vote() {
  Net n;
  const std::vector<std::string> names{"Ana", "Bob", "Cat", "Dan"};
  for (const auto& x : names) n.owner(x);
  n.tower("Dan", "Dantwo");
  n.person("Dan", "Eve");
  n.join("Ana", "Bob");
  n.join("Bob", "Cat");
  n.join("Cat", "Dan");
  n.all["Dantwo"].tower->link_to("Dantower");
  n.air.run(2 * hour);
  for (const auto& x : names) CHECK(n.shows(x, "|1|4|5|"));
  CHECK(n.shows("Ana", "net|tower|" + n.box("Dantwo") + "|Dantwo|"));
  // Everyone can reach everyone, three towers away.
  n.all["Eve"].says.all.clear();
  n.node("Ana").command("text Eve: far");
  n.air.run(20);
  CHECK(n.all["Eve"].says.has("Ana: far"));

  // Remove one of Dan's towers. Dan hears of it but can't vote.
  for (auto& b : n.all) { b.second.says.all.clear(); b.second.news.clear(); }
  CHECK(n.say("Ana", "net vote tower " + n.box("Dantwo") + " blocks messages", "The vote has started") != "");
  n.air.run(20);
  CHECK(n.all["Dan"].says.has("news|Vote started by Ananet: Remove the tower Dantwo. blocks messages") && n.all["Dantwo"].news.size() == 1);
  std::string vote = n.say("Dan", "net", "net|vote|").substr(9, 32);
  CHECK(n.say("Dan", "net no " + vote, "Not counted") != "");
  CHECK(n.say("Eve", "net yes " + vote, "Only the network's owner") != "");
  n.node("Bob").command("net yes " + vote);
  n.air.run(20);
  CHECK(n.all["Dantower"].tower->pact().cases().begin()->second.votes.size() == 2);
  CHECK(!n.all["Dantower"].tower->pact().barred(n.node("Dantwo").key()));
  n.node("Cat").command("net yes " + vote);
  n.air.run(20);
  for (const char* t : {"Anatower", "Bobtower", "Cattower", "Dantower", "Dantwo"}) CHECK(n.all[t].tower->pact().barred(n.node("Dantwo").key()));
  CHECK(n.all["Dantwo"].news.size() == 2);
  // Every tower refuses it, Dan's as well. Dan's own people can still use it.
  n.all["Dantwo"].tower->link_to("Cattower");
  n.air.run(100);
  CHECK(n.all["Dantwo"].tower->connected() == 0);
  n.air.home["Eve"] = "Dantwo";
  n.air.nodes.erase("Dantower");
  n.air.run(100);
  CHECK(n.all["Eve"].radio->tower_name() == "Dantwo");
  n.air.nodes["Dantower"] = &n.node("Dantower");
  n.air.home["Eve"] = "Dantower";
  n.air.nodes.erase("Dantwo");
  n.air.run(100);

  // Ban Eve everywhere. Erasing the radio doesn't help on a tower that has met it.
  CHECK(n.say("Bob", "net vote ban " + n.box("Eve") + " spam", "The vote has started") != "");
  n.air.run(10);
  const auto open = [&] { for (const auto& c : n.all["Ana"].radio->pact().cases()) if (c.second.outcome == Verdict::counting) return to_hex(c.first.data(), 16); return std::string(); };
  vote = open();
  n.node("Ana").command("net yes " + vote);
  n.node("Cat").command("net yes " + vote);
  n.air.run(60);
  CHECK(!n.all["Eve"].radio->connected());
  n.all["Eve"].flash.data.clear();
  n.boot("Eve", false);
  n.node("Eve").command("name Eva");
  n.node("Eve").command("owner " + n.id_of_owner("Dan"));
  n.air.run(100);
  CHECK(n.say("Dantower", "requests", "0 waiting") != "" && n.all["Eve"].radio->registration() == Registration::banned);

  // Limits and a channel, with the towers restarted in between.
  CHECK(n.say("Ana", "net vote limits 10 20 6", "The vote has started") != "");
  n.air.run(10);
  vote = open();
  for (const char* x : {"Bob", "Cat", "Dan"}) n.node(x).command("net yes " + vote);
  n.air.run(10);
  CHECK(n.all["Dan"].radio->pact().limits().voice_seconds == 10);
  CHECK(!n.all["Dan"].radio->send_voice(to_everyone, Codec::opus, 11, Bytes(500)));
  CHECK(n.all["Dan"].radio->send_voice(to_everyone, Codec::opus, 10, Bytes(500)).has_value());
  CHECK(n.all["Dan"].radio->send_voice(to_everyone, Codec::opus, 30, Bytes(500), Range::cluster, true).has_value());  // SOS has no limit
  const Id bob = permanent_id(n.node("Bob").key());
  CHECK(!n.all["Dan"].radio->send_file(bob, "a.txt", Bytes(21 * 1024)) && n.all["Dan"].radio->send_file(bob, "a.txt", Bytes(20 * 1024)));
  CHECK(n.say("Ana", "net vote channel 37", "The vote has started") != "");
  n.air.run(10);
  vote = open();
  for (const char* x : {"Bob", "Cat", "Dan"}) n.node(x).command("net yes " + vote);
  n.air.run(20);
  n.all["Bobtower"].tower->command("follow off");
  for (const char* t : {"Anatower", "Bobtower"}) n.boot(t, true);
  CHECK(n.all["Anatower"].tower->voted_channel() == 0);     // an hour's notice
  n.air.run(hour);
  CHECK(n.all["Anatower"].tower->voted_channel() == 37 && n.all["Bobtower"].tower->voted_channel() == 0);
}

static void owner_key() {
  Net n;
  n.owner("Ana");
  const std::string b = n.say("Ana", "network backup", "backup|");
  CHECK(b.size() > 200 && b.rfind("backup|winternet-owner-1|", 0) == 0);
  CHECK(n.say("Ana", "network new Other", "This radio already holds") != "");  // it can't be lost by mistake
  std::string line = b.substr(7);
  std::replace(line.begin(), line.end(), '|', ' ');
  // On another radio.
  n.boot("New", false);
  n.node("New").command("name New");
  std::string wrong = line;
  wrong[30] = wrong[30] == '0' ? '1' : '0';
  CHECK(n.say("New", "network restore " + wrong, "network|made|").empty());
  CHECK(n.say("New", "network restore " + line, "network|made|Ananet") != "");
  n.air.home["New"] = "Anatower";
  n.air.run(20);
  CHECK(n.all["New"].radio->connected() && n.all["New"].radio->is_owner() && n.id_of_owner("New") == n.id_of_owner("Ana"));
  // It is still there after a restart, and a person's radio never has it.
  n.boot("Ana", false);
  CHECK(n.all["Ana"].radio->is_owner());
  n.person("Ana", "Bob");
  CHECK(n.say("Bob", "network backup", "This radio doesn't hold") != "");
  CHECK(n.say("Bob", "network ban " + n.box("Ana"), "Only an admin") != "");
  // Moved to a network that isn't its own, it stops being the owner until it comes back.
  n.boot("Cat", false);
  n.node("Cat").command("name Cat");
  n.node("Cat").command("network new Catnet");
  const std::string home = n.id_of_owner("Cat");
  n.node("Cat").command("owner " + n.id_of_owner("Ana"));
  CHECK(!n.all["Cat"].radio->is_owner() && n.say("Cat", "network backup", "This radio doesn't hold") != "");
  n.node("Cat").command("owner " + home);
  CHECK(n.all["Cat"].radio->is_owner());
}

// An admin lets somebody in, from their own radio.
static void letting_people_in() {
  Net n;
  n.owner("Ana");
  n.air.run(20);
  for (const char* who : {"Bob", "Cat"}) {
    n.boot(who, false);
    n.node(who).command(std::string("name ") + who);
    n.node(who).command("owner " + n.id_of_owner("Ana"));
    n.air.home[who] = "Anatower";
  }
  n.all["Ana"].says.all.clear();
  n.air.run(5);
  CHECK(n.all["Ana"].says.has("news|Bob asks to join your network"));
  const std::string bob = request_code(n.node("Bob").key()), cat = request_code(n.node("Cat").key());
  CHECK(n.shows("Ana", "net|wait|" + bob + "|Bob|"));
  CHECK(n.say("Ana", "owner", "owner " + n.id_of_owner("Ana")) != "");
  CHECK(n.say("Ana", "network allow " + bob + " 5", "Allowed in") != "" && n.say("Ana", "network decline " + cat, "Declined") != "");
  n.air.run(70);
  CHECK(n.all["Bob"].radio->connected() && n.all["Bob"].radio->level() == Level::admin && !n.all["Cat"].radio->connected());
  // Bob is an admin now, but doesn't own the network: no votes, no joining, no new admins.
  n.air.run(60);
  CHECK(n.shows("Bob", "net|wait|" + cat));
  CHECK(n.say("Bob", "network allow " + cat + " 5", "Not allowed in") != "");
  CHECK(n.say("Bob", "net ask 00", "Only the network's owner") != "" && n.say("Bob", "network backup", "This radio doesn't") != "");
  CHECK(n.say("Bob", "network allow " + cat, "Allowed in") != "");
  n.air.run(70);
  CHECK(n.all["Cat"].radio->connected() && n.all["Cat"].radio->level() == Level::user);
  CHECK(n.say("Cat", "network allow " + bob, "Only an admin") != "" && !n.shows("Cat", "net|wait|"));
}

// Which towers to visit and join, as the firmware asks once a second.
static void scouting() {
  Net n;
  n.owner("Ana");
  n.owner("Bob");
  n.air.run(5);
  auto& a = *n.all["Anatower"].tower;
  auto& b = *n.all["Bobtower"].tower;
  Scout sa(n.all["Anatower"].flash, a), sb(n.all["Bobtower"].flash, b);
  const Scout::Address at_a{1}, at_b{2}, silent{3};
  CHECK(!sa.should_look(10) && sa.should_look(100));
  sa.looked(100);
  CHECK(!sa.should_look(5000) && sa.should_look(100 + 6 * hour));
  sa.found(at_b, 44, -60, 100);
  sa.found(silent, 44, -50, 100);
  sb.found(at_a, 44, -60, 100);
  const auto go = [&](Scout& s, const std::string& from, const std::string& to, uint32_t t) {
    const auto p = s.to_visit(t);
    if (!p) return false;
    if (p->address == silent) { s.visited(silent, std::nullopt, t); return true; }
    n.meet(from, to);
    s.visited(p->address, n.all[from].tower->visited(), t);
    return true;
  };
  CHECK(go(sa, "Anatower", "Bobtower", 100) && go(sa, "Anatower", "Bobtower", 100) && !sa.to_visit(101));
  CHECK(sa.to_visit(100 + 1800)->address == silent);        // tries again later
  for (uint32_t t = 2000; t < 20000; t += 1800) go(sa, "Anatower", "Bobtower", t);
  CHECK(!sa.to_visit(20000) && !sa.uplink(44));
  go(sb, "Bobtower", "Anatower", 100);
  n.air.run(5);
  n.node("Ana").command("net ask " + n.network("Bob"));
  n.air.run(3);
  CHECK(go(sa, "Anatower", "Bobtower", 20001) && !sa.to_visit(20002) && sa.to_visit(20001 + 1800));  // hands it over at once, then waits for the answer
  n.air.run(3);
  CHECK(!sb.to_visit(200));
  n.node("Bob").command("net accept " + n.network("Ana"));
  n.air.run(3);
  CHECK(sb.to_visit(300) && !sa.uplink(44));
  CHECK(go(sb, "Bobtower", "Anatower", 300) && !sb.to_visit(301));
  // Only the one that asked joins the other, and only on the same channel.
  CHECK(sa.uplink(44) == at_b && !sb.uplink(44) && !sa.uplink(37));
  Scout again(n.all["Anatower"].flash, a);
  again.load();
  CHECK(again.uplink(44) == at_b);
  sa.moved(37);
  CHECK(sa.uplink(37) == at_b && !sa.uplink(44));
  n.node("Ana").command("net end " + n.network("Bob"));
  n.air.run(3);
  CHECK(!sa.uplink(37));
}

// Anyone can send a tower anything. Real packets with something changed get further than plain noise.
static void junk() {
  Net n;
  n.owner("Ana");
  n.owner("Bob");
  n.air.run(5);
  n.join("Ana", "Bob");
  auto& a = *n.all["Anatower"].tower;
  const auto before = a.pact().networks();
  std::mt19937 dice(7);
  Bytes real{uint8_t(Packet::meet), 1, 0};
  const auto put = [&](const Bytes& b) { real.insert(real.end(), b.begin(), b.end()); };
  const PublicKey bob = *n.all["Bob"].radio->owner();
  put(Bytes(bob.begin(), bob.end()));
  std::vector<Bytes> papers;
  for (const auto& p : a.pact().papers(true)) papers.push_back(p.second);
  CHECK(!papers.empty());
  for (int i = 0; i < 20000; i++) {
    Bytes b;
    if (i % 2) { b = real; for (const Bytes& p : papers) { b.push_back(uint8_t(p.size())); b.push_back(uint8_t(p.size() >> 8)); b.insert(b.end(), p.begin(), p.end()); } }
    else { b.resize(dice() % 200); for (auto& x : b) x = uint8_t(dice()); if (!b.empty()) b[0] = uint8_t(Packet::meet); }
    for (unsigned k = 0; k <= dice() % 4 && b.size() > 1; k++) b[1 + dice() % (b.size() - 1)] = uint8_t(dice());
    if (dice() % 3 == 0) b.resize(dice() % (b.size() + 1));
    a.receive("stranger" + std::to_string(i % 5), b);
  }
  // The signed papers themselves, with one byte changed.
  Pact copy = a.pact();
  for (const Bytes& p : papers)
    for (size_t at = 0; at < p.size(); at++) { Bytes b = p; b[at] ^= uint8_t(1 + dice() % 255); CHECK(!copy.take(b, a.now())); }
  CHECK(a.pact().networks() == before);
  n.air.run(40);
  CHECK(n.all["Ana"].radio->connected());
}

// A fake tower and a pushy stranger.
static void strangers() {
  Net n;
  n.owner("Ana");
  n.owner("Bob");
  n.air.run(20);
  // Mallory's tower says it is Bob's network.
  Owners o(2);
  const auto packet = [&](const PublicKey& says, const Credential& card, const std::vector<Bytes>& papers) {
    Writer w;
    w.u8(uint8_t(Packet::meet));
    w.u8(1);
    w.u8(0);
    w.arr(says);
    w.blob(card.encode());
    w.u8(uint8_t(papers.size()));
    for (const Bytes& p : papers) w.blob(p);
    return w.out;
  };
  const Credential card = o.card(0, Role::tower, "Fake", n.time());
  n.node("Anatower").receive("x", packet(*n.all["Bob"].radio->owner(), card, {}));
  CHECK(n.all["Anatower"].tower->near().empty());
  // An agreement that Ana never signed.
  n.node("Anatower").receive("x", packet(o.k[0].pub, card, {o.join(0, 1, n.time())}));
  CHECK(n.all["Anatower"].tower->near().size() == 1 && !n.all["Anatower"].tower->pact().joined());
  // Hundreds of made-up networks: only a few are heard, and few are kept.
  for (int i = 0; i < 300; i++) {
    Owners f(1);
    Pact p;
    p.start(f.k[0].pub, f.k[0].pub);
    n.node("Anatower").receive("x", packet(f.k[0].pub, f.card(0, Role::tower, "F", n.time()), {p.ask(f.k[0], "F", *n.all["Ana"].radio->owner(), n.time())}));
    if (i % 50 == 0) n.air.run(61);
  }
  CHECK(n.all["Anatower"].tower->near().size() <= TowerNode::max_near && n.all["Anatower"].tower->pact().asks().size() <= Pact::max_asks);
  CHECK(!n.all["Anatower"].tower->pact().joined());
  CHECK(n.all["Ana"].radio->connected());
  // Not in an emergency, and not on a low battery.
  CHECK(n.all["Anatower"].tower->may_visit());
  n.node("Anatower").command("battery 40");
  CHECK(!n.all["Anatower"].tower->may_visit());
  n.node("Anatower").command("battery 90");
  n.node("Ana").command("emergency open");
  n.air.run(5);
  CHECK(!n.all["Anatower"].tower->may_visit());
}

int main(int argc, char** argv) {
  if (!crypto_init()) return 1;
  const std::pair<const char*, void (*)()> tests[] = {
      {"both owners must agree", both_must_agree}, {"joined through others", through_others}, {"counting votes", counting}, {"voting", voting},
      {"votes and cheats", votes_and_cheats}, {"papers in any order", any_order}, {"two networks", two_networks}, {"four networks vote", four_networks_vote},
      {"the owner's key", owner_key}, {"strangers", strangers}, {"letting people in", letting_people_in}, {"scouting", scouting}, {"junk", junk}};
  for (const auto& t : tests) {
    if (argc > 1 && std::string(t.first).find(argv[1]) == std::string::npos) continue;
    const int before = failures;
    const auto start = std::chrono::steady_clock::now();
    t.second();
    std::printf("%s  %s (%lld ms)\n", failures == before ? "ok  " : "FAIL", t.first, (long long)std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start).count());
    std::fflush(stdout);
  }
  std::printf("%d checks, %d failed\n", checks, failures);
  return failures ? 1 : 0;
}
