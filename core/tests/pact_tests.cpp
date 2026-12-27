// Small networks that join together, and their votes: the papers on their own, then whole networks
// made only with the commands that the app uses.
#include <random>
#include "pretend.h"
#include "hopcell/advert.h"
#include "hopcell/mesh.h"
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
  // 32 at most.
  Owners many(34);
  CHECK(many.all(0, today).networks().size() == 32);
}

static void counting() {
  Role subject = Role::tower;
  const auto run = [&](size_t members, bool outsider, uint8_t percent, uint8_t least, int yes, int no, Time at) {
    Proposal p;
    p.at = today;
    p.rules = {5, percent, least};
    Id out{};
    for (size_t i = 0; i < members; i++) { Id m{}; m[0] = uint8_t(i + 1); p.members.push_back({short_of(m), {}}); out = m; }
    if (outsider) { Credential c; c.pass.network = out; c.pass.role = subject; p.subject = c; }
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
  // About a person, all ten have one.
  subject = Role::client;
  CHECK(run(10, true, 80, 50, 7, 0, soon) == V::counting && run(10, true, 80, 50, 8, 0, soon) == V::passed);
  CHECK(run(2, true, 80, 50, 1, 0, soon) == V::counting && run(2, true, 80, 50, 2, 0, soon) == V::passed);
  subject = Role::tower;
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
    p.sig = sign(o.k[0], "HopCell proposal v3", p.body());
    return p.encode();
  };
  Pact copy = honest;
  CHECK(copy.take(with([](Proposal&) {}), t));
  // Leaving out those who would say no.
  for (size_t gone = 1; gone < 5; gone++) CHECK(!honest.take(with([&](Proposal& p) { p.members.erase(std::find_if(p.members.begin(), p.members.end(), [&](const auto& m) { return m.network == short_of(o.id(gone)); })); }), t));
  // Adding made-up networks that would say yes.
  CHECK(!honest.take(with([&](Proposal& p) { Owners fake(6); for (size_t i = 0; i < 6; i++) p.members.push_back({short_of(fake.id(i)), {}}); std::sort(p.members.begin(), p.members.end(), [](const auto& x, const auto& y) { return x.network < y.network; }); }), t));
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
  p.sig = sign(o.k[1], "HopCell proposal v3", p.body());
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

// The admins of a network, as its owner's radio lists them.
struct Crew {
  std::vector<SigningKey> k;
  std::vector<Admins::Entry> all;
  Crew(size_t n, Time since) { for (size_t i = 0; i < n; i++) { k.push_back(SigningKey::generate()); all.push_back({seat_of(k[i].pub), since, 0}); } }
};

static void every_admin_votes() {
  Owners o(3);
  std::vector<Pact> seen;
  for (size_t i = 0; i < 3; i++) seen.push_back(o.all(i, today));
  const auto everyone = [&](const Bytes& b, Time t) { int n = 0; for (auto& p : seen) n += p.take(b, t); return n; };
  // Network 0 has 4 more admins, network 1 has 2, and network 2 has only its owner: 9 votes.
  Crew a(4, today), b(2, today);
  Bytes list = seen[0].list_admins(o.k[0], a.all, today);
  CHECK(everyone(list, today) == 3 && everyone(seen[1].list_admins(o.k[1], b.all, today), today) == 3);
  CHECK(everyone(list, today + 9) == 0);
  // Only a network's owner says who its admins are.
  Admins forged = *Pact::admins_of(list);
  forged.at++;
  forged.sig = sign(o.k[1], "HopCell admins v2", forged.body());
  CHECK(everyone(forged.encode(), today + 9) == 0);
  Owners stranger(1);
  Pact alone;
  alone.start(stranger.k[0].pub, stranger.k[0].pub);
  CHECK(everyone(alone.list_admins(stranger.k[0], a.all, today), today) == 0);
  Time t = today + 2 * day;
  // Any admin starts one, and each has one vote.
  const Credential tower = o.card(2, Role::tower, "Hill", today);
  const Bytes paper = seen[0].propose(a.k[1], about(Matter::remove_tower, tower), t);
  const auto p = Pact::proposal_of(paper);
  const Id id = p->id();
  CHECK(everyone(paper, t) == 3 && p->everyone() == 9 && p->voters() == 8 && p->least() == 5);
  CHECK(seen[2].vote(o.k[2], id, false, t).empty());      // the owner of the tower has no vote
  CHECK(seen[0].vote(SigningKey::generate(), id, true, t).empty());
  const std::vector<SigningKey> yes{a.k[0], a.k[1], a.k[2], a.k[3], o.k[0], b.k[0]};
  for (const auto& k : yes) CHECK(everyone(seen[0].vote(k, id, true, t), t) == 3);
  CHECK(seen[0].vote(a.k[0], id, true, t).empty());
  for (auto& x : seen) CHECK(state(x, id) == Verdict::counting);
  CHECK(everyone(seen[1].vote(b.k[1], id, true, t), t) == 3);
  for (auto& x : seen) CHECK(state(x, id) == Verdict::passed);  // 7 of 8
  // An admin of the tower's own network votes: it is only its owner who doesn't.
  Crew c(1, t);
  CHECK(everyone(seen[2].list_admins(o.k[2], c.all, t), t) == 3);
  t += 2 * day;
  const Bytes again = seen[1].propose(b.k[0], about(Matter::remove_tower, o.card(2, Role::tower, "Two", today)), t);
  CHECK(everyone(again, t) == 3 && everyone(seen[2].vote(c.k[0], Pact::proposal_of(again)->id(), false, t), t) == 3);
  // Whoever becomes an admin later has no say in it, and one who is removed later keeps their vote.
  Crew d(1, t + 10);
  auto now = a.all;
  now[0].until = t + 10;
  now.push_back(d.all[0]);
  CHECK(everyone(seen[0].list_admins(o.k[0], now, t + 10), t + 10) == 3);
  CHECK(seen[0].vote(d.k[0], Pact::proposal_of(again)->id(), true, t + 20).empty());
  CHECK(everyone(seen[0].vote(a.k[0], Pact::proposal_of(again)->id(), true, t + 20), t + 20) == 3);
  // The next vote has the new one and not the old one.
  t += 2 * day;
  const Bytes next = seen[0].propose(d.k[0], numbers(Matter::limits, 10, 10, 10), t);
  CHECK(everyone(next, t) == 3 && Pact::proposal_of(next)->voters() == 10);
  CHECK(seen[0].propose(a.k[0], numbers(Matter::limits, 10, 10, 10), t).empty() && seen[0].vote(a.k[0], Pact::proposal_of(next)->id(), true, t).empty());

  // Leaving admins out, or making some up.
  const auto with = [&](std::function<void(Proposal&)> change) {
    Proposal q = *Pact::proposal_of(seen[0].propose(o.k[0], numbers(Matter::limits, 20, 10, 10), t));
    change(q);
    q.sig = sign(o.k[0], "HopCell proposal v3", q.body());
    return q.encode();
  };
  const auto of = [&](Proposal& q, size_t n) -> std::vector<Seat>& { for (auto& m : q.members) if (m.network == short_of(o.id(n))) return m.admins; return q.members[0].admins; };
  Pact honest = seen[1];
  CHECK(!honest.take(with([&](Proposal& q) { of(q, 1).pop_back(); }), t));
  CHECK(!honest.take(with([&](Proposal& q) { of(q, 0).push_back(seat_of(SigningKey::generate().pub)); std::sort(of(q, 0).begin(), of(q, 0).end()); }), t));
  CHECK(!honest.take(with([&](Proposal& q) { of(q, 0).push_back(of(q, 0).back()); }), t));
  CHECK(!honest.take(with([&](Proposal& q) { q.home = short_of(o.id(1)); }), t));
  CHECK(honest.take(with([](Proposal&) {}), t));
  // A vote that one network kept to itself until it was over.
  const Bytes secret = seen[0].propose(o.k[0], numbers(Matter::limits, 5, 0, 1), t);
  Pact plotter = seen[0];
  plotter.take(secret, t);
  std::vector<Bytes> votes;
  for (const auto& k : {o.k[0], a.k[1], a.k[2], a.k[3], d.k[0]}) { votes.push_back(plotter.vote(k, Pact::proposal_of(secret)->id(), true, t)); plotter.take(votes.back(), t); }
  Time x = t;
  for (; x <= t + 5 * day + hour; x += 300) honest.tick(x);
  CHECK(honest.take(secret, x));
  for (const Bytes& v : votes) CHECK(honest.take(v, x));
  for (const Time end = x + day; x <= end; x += 300) honest.tick(x);
  CHECK(state(honest, Pact::proposal_of(secret)->id()) == Verdict::failed);
  // All of it is still there after a restart.
  Flash f;
  Pact r;
  r.start(o.k[1].pub, o.k[1].pub);
  CHECK(honest.save(f) && r.load(f) && r.papers(false) == honest.papers(false) && r.networks() == honest.networks());
}

// There is no limit on how many admins a network has.
static void any_number_of_admins() {
  for (const size_t n : {size_t(16), size_t(17), size_t(300), size_t(1000)}) {
    Owners o(3);
    std::vector<Pact> seen;
    for (size_t i = 0; i < 3; i++) seen.push_back(o.all(i, today));
    const auto everyone = [&](const Bytes& b, Time t) { int k = 0; for (auto& p : seen) k += p.take(b, t); return k; };
    Crew a(n, today);
    const Bytes list = seen[0].list_admins(o.k[0], a.all, today);
    CHECK(everyone(list, today) == 3 && seen[1].admins(o.k[0].pub)->active() == n);
    Time t = today + 2 * day;
    const Bytes paper = seen[1].propose(o.k[1], numbers(Matter::limits, 12, 10, 10), t);
    CHECK(everyone(paper, t) == 3);
    const auto p = Pact::proposal_of(paper);
    CHECK(p->voters() == n + 3 && p->encode() == paper);
    // Each of them has a vote, up to the very last one that it takes.
    const size_t enough = (p->voters() * 80 + 99) / 100;
    Pact& one = seen[2];
    for (size_t i = 0; i < enough; i++) {
      CHECK(state(one, p->id()) == Verdict::counting);
      const Bytes v = one.vote(a.k[i], p->id(), true, t + Time(i));
      CHECK(!v.empty() && one.take(v, t + Time(i)));
    }
    CHECK(state(one, p->id()) == Verdict::passed && one.limits().voice_seconds == 12);
    // It is there after a restart. If the votes don't all fit, what was decided does.
    Flash f;
    Pact r;
    r.start(o.k[2].pub, o.k[2].pub);
    CHECK(one.save(f) && f.data["pact"].size() < Pact::max_saved + 2000 && r.load(f) && r.limits().voice_seconds == 12 && r.admins(o.k[0].pub)->active() == n);
    r.tick(t + 60);
    r.tick(t + 10 * day);
    CHECK(r.limits().voice_seconds == 12 && (n > 100 || r.papers(false) == one.papers(false)));
    // The votes come back from others. Later they aren't taken any more, but nobody goes on sending them either.
    for (const Time later : {Time(0), Time(day)}) {
      Pact q;
      q.start(o.k[2].pub, o.k[2].pub);
      CHECK(q.load(f));
      q.tick(t + 9 * day);
      if (later) for (Time x = t + 9 * day; x <= t + 10 * day; x += 300) q.tick(x);
      for (const auto& x : one.papers(false)) q.take(x.second, t + 9 * day + later);
      CHECK(q.names(false) == one.names(false) && state(q, p->id()) == Verdict::passed && q.limits().voice_seconds == 12);
      CHECK(later || q.papers(false) == one.papers(false));
    }
    // A device that hasn't the memory for everybody's votes doesn't begin on it, and loses nothing it had.
    if (n != 300) continue;
    Pact tight = o.all(1, today);
    tight.set_room(30000);
    CHECK(tight.take(list, today) && !tight.take(paper, t) && tight.cases().empty() && tight.joined());
    Crew few(3, today + 10);
    CHECK(tight.take(seen[0].list_admins(o.k[0], few.all, today + 10), today + 10) && tight.admins(o.k[0].pub)->active() == 3);
  }
}

// One vote after the other, in a memory that only holds a few. It must never be the last one that can be held.
static void votes_go_on() {
  for (const size_t room : {size_t(40 * 1024), size_t(400 * 1024)}) {
    const size_t n = room > 100000 ? 1000 : 100;
    Owners o(2);
    Pact p = o.all(0, today);
    p.set_room(room);
    Crew a(n, today);
    CHECK(p.take(p.list_admins(o.k[0], a.all, today), today));
    Time t = today + 2 * day;
    std::vector<PublicKey> banned;
    for (int i = 0; i < 12; i++) {
      for (Time x = t; x <= t + 7 * day; x += 550) p.tick(x);
      t += 7 * day;
      const Credential c = o.card(1, Role::client, "Bob" + std::to_string(i), t - 10);
      const Bytes paper = p.propose(o.k[0], about(Matter::ban_person, c), t);
      CHECK(p.take(paper, t));
      const Id id = Pact::proposal_of(paper)->id();
      for (size_t k = 0; k < n && state(p, id) == Verdict::counting; k++) p.take(p.vote(a.k[k], id, true, t), t);
      CHECK(state(p, id) == Verdict::passed && p.used() <= room);
      banned.push_back(c.pass.key);
      for (const auto& k : banned) CHECK(p.barred(k));
      Flash f;
      Pact r;
      r.start(o.k[0].pub, o.k[0].pub);
      CHECK(p.save(f) && f.data["pact"].size() < Pact::max_saved + 4000 && r.load(f));
      for (const auto& k : banned) CHECK(r.barred(k));
    }
    // Of the first one only the result is left, with how the votes were.
    const auto old = std::find_if(p.cases().begin(), p.cases().end(), [&](const auto& c) { return c.second.proposal.subject->pass.key == banned[0]; });
    CHECK(old->second.result_only && old->second.votes.empty() && old->second.tally().may == n + 2 && old->second.tally().yes * 100 >= (n + 2) * 80);
    CHECK(p.names(false).count(old->second.name) && !p.papers(false).count(old->second.name));
  }
}

// An admin is named by enough of their key that nobody can make another one that fits.
static void one_admin_one_vote() {
  static_assert(sizeof(Seat) >= 12);
  Owners o(3);
  std::vector<Pact> seen;
  for (size_t i = 0; i < 3; i++) seen.push_back(o.all(i, today));
  const auto everyone = [&](const Bytes& b, Time t) { int k = 0; for (auto& p : seen) k += p.take(b, t); return k; };
  // The same person is an admin of two networks: one vote, and counted once.
  Crew a(2, today), b(1, today);
  b.all.push_back(a.all[0]);
  CHECK(everyone(seen[0].list_admins(o.k[0], a.all, today), today) == 3 && everyone(seen[1].list_admins(o.k[1], b.all, today), today) == 3);
  const Time t = today + 2 * day;
  const Bytes paper = seen[0].propose(o.k[0], numbers(Matter::limits, 12, 10, 10), t);
  const auto p = Pact::proposal_of(paper);
  CHECK(everyone(paper, t) == 3 && p->everyone() == 6 && p->voters() == 6);
  CHECK(everyone(seen[0].vote(a.k[0], p->id(), true, t), t) == 3 && seen[1].vote(a.k[0], p->id(), true, t).empty());
  // The papers of firmware 8 could be cheated, so they aren't taken.
  for (const Bytes& x : {paper, seen[0].admins(o.k[0].pub)->encode()}) {
    Bytes old = x;
    old[0] = uint8_t(x[0] == uint8_t(Paper::proposal) ? Paper::proposal_8 : Paper::admins_8);
    CHECK(everyone(old, t) == 0);
  }
}

static Proposal joining(const PublicKey& other, uint8_t networks = 0) {
  Proposal p;
  p.matter = Matter::merge;
  p.other = other;
  p.name = "them";
  p.a = networks;
  return p;
}

// Two groups of three and four networks. Each decides by itself.
static void merging() {
  Owners g(3), h(4);
  std::vector<Pact> one, two;
  for (size_t i = 0; i < 3; i++) one.push_back(g.all(i, today));
  for (size_t i = 0; i < 4; i++) two.push_back(h.all(i, today));
  Time t = today + 9 * day;  // everyone arrived long ago
  const auto put = [](std::vector<Pact>& all, const Bytes& b, Time at) { int n = 0; for (auto& p : all) n += p.take(b, at); return n; };
  const auto agree = [&](std::vector<Pact>& all, const Owners& o, size_t yes, const Bytes& paper) {
    const Id id = Pact::proposal_of(paper)->id();
    put(all, paper, t);
    for (size_t i = 0; i < o.k.size(); i++) put(all, all[0].vote(o.k[i], id, i < yes, t), t);
    return state(all[0], id);
  };
  // Two owners alone can't join the groups any more.
  Pact ask;
  ask.start(h.k[0].pub, h.k[0].pub);
  const Bytes q = ask.ask(g.k[0], "One", h.k[0].pub, t);
  CHECK(ask.take(q, t));
  const Bytes both = ask.accept(h.k[0], "Two", g.k[0].pub);
  CHECK(put(one, both, t) == 0 && put(two, both, t) == 0);
  // Only one group agrees: its side takes it, the other doesn't.
  CHECK(agree(one, g, 3, one[0].propose(g.k[0], joining(h.k[0].pub, 4), t)) == Verdict::passed);
  auto early = one;
  CHECK(put(early, both, t) == 3 && put(two, both, t) == 0);
  // The other group says no. Nothing joins there, whatever its owner signs.
  auto refused = two;
  CHECK(agree(refused, h, 0, refused[0].propose(h.k[0], joining(g.k[0].pub, 3), t)) == Verdict::failed);
  CHECK(put(refused, both, t) == 0);
  // It says yes, and all seven are one group, however the papers arrive.
  t += hour;
  CHECK(agree(two, h, 4, two[0].propose(h.k[0], joining(g.k[0].pub, 3), t)) == Verdict::passed);
  CHECK(put(one, both, t) == 3 && put(two, both, t) == 4);
  for (int again = 0; again < 8; again++)
    for (auto* from : {&one, &two}) for (const auto& p : (*from)[0].papers(false)) { put(one, p.second, t); put(two, p.second, t); }
  for (auto& p : one) CHECK(p.networks().size() == 7);
  for (auto& p : two) CHECK(p.networks().size() == 7);
  // A vote about one network doesn't let in another, and once a group has arrived it brings nobody else.
  Owners x(1);
  Pact y;
  y.start(x.k[0].pub, x.k[0].pub);
  t += 8 * day;
  y.take(y.ask(h.k[0], "Two", x.k[0].pub, t), t);
  const Bytes more = y.accept(x.k[0], "X", h.k[0].pub);
  CHECK(put(one, more, t) == 0 && put(two, more, t) == 0);
  // Nor with a date from when the group was small.
  Pact z;
  z.start(x.k[0].pub, x.k[0].pub);
  z.take(z.ask(h.k[0], "Two", x.k[0].pub, today), today);
  CHECK(put(one, z.accept(x.k[0], "X", h.k[0].pub), t) == 0);
  // Any owner still ends their own link alone, and joining again needs a new vote.
  const Bytes end = one[0].finish(g.k[0], h.k[0].pub, t);
  CHECK(put(one, end, t) == 3 && put(two, end, t) == 4 && one[1].networks().size() == 3 && two[1].networks().size() == 4);
  y = Pact();
  y.start(h.k[0].pub, h.k[0].pub);
  y.take(y.ask(g.k[0], "One", h.k[0].pub, t + 5), t + 5);
  CHECK(put(one, y.accept(h.k[0], "Two", g.k[0].pub), t + 5) == 0 && one[0].merge(g.k[0].pub, h.k[0].pub) == nullptr);
  // Two together don't vote on it. More than 32 can't join.
  Pact small = Owners(2).all(0, today);
  CHECK(!small.needs_vote());
  CHECK(one[0].propose(g.k[0], joining(h.k[0].pub, 30), t).empty() && !one[0].propose(g.k[0], joining(h.k[0].pub, 29), t).empty());
  // Whoever leaves takes only their own network out.
  Pact q2 = one[1];
  const auto papers = one[1].leave(g.k[1], t + 9);
  CHECK(papers.size() == 2);
  for (const Bytes& b : papers) q2.take(b, t + 9);
  CHECK(!q2.joined());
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

  // Quiet days, in leaps of 50 minutes.
  void days(int n) {
    for (int h = 0; h < n * 24; h++) { air.seconds += 3000; air.run(25); }
    air.run(200);
  }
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
  void person(const std::string& of, const std::string& n, int level = 1) {
    boot(n, false);
    node(n).command("name " + n);
    node(n).command("owner " + id_of_owner(of));
    air.home[n] = of + "tower";
    air.run(3);
    const std::string q = say(of + "tower", "requests", request_code(node(n).key()));
    const std::string key = q.substr(q.find("key ") + 4, 64), tag = q.substr(q.find("tag ") + 4, 32);
    say(of + "tower", say(of, "network key " + key + " " + tag + " " + std::to_string(level) + " " + n, "approve "));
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
  n.join("Cat", "Dan");
  n.join("Bob", "Cat");  // two pairs: still no vote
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
  CHECK(n.say("Eve", "net yes " + vote, "Only an admin") != "");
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
  n.air.run(20);
  CHECK(n.all["Eve"].radio->connected());                  // 3 of 4: Dan, who let Eve in, has a vote too
  n.node("Dan").command("net yes " + vote);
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

// Three networks with more admins, one that wants to join, and a tower that its owner takes out.
static void groups_join() {
  Net n;
  for (const char* x : {"Ana", "Bob", "Cat", "Dan"}) n.owner(x);
  const auto admin = [&](const std::string& of, const std::string& who) {
    n.boot(who, false);
    n.node(who).command("name " + who);
    n.node(who).command("owner " + n.id_of_owner(of));
    n.air.home[who] = of + "tower";
    n.air.run(8);
    CHECK(n.say(of, "network allow " + request_code(n.node(who).key()) + " 5", "Allowed in") != "");
    n.air.run(80);
    CHECK(n.all[who].radio->connected() && n.all[who].radio->level() == Level::admin);
  };
  admin("Ana", "Amy");
  admin("Bob", "Ben");
  n.join("Ana", "Bob");
  n.join("Bob", "Cat");
  n.days(2);
  CHECK(n.shows("Amy", "|0|3|5|") && n.all["Cat"].radio->pact().needs_vote());
  // Amy starts a vote. Five may vote: three owners and two admins.
  CHECK(n.say("Amy", "net vote limits 10 20 6", "The vote has started") != "");
  n.air.run(20);
  const auto open = [&](const std::string& who) { for (const auto& c : n.all[who].radio->pact().cases()) if (c.second.outcome == Verdict::counting) return to_hex(c.first.data(), 16); return std::string(); };
  std::string vote = open("Ben");
  CHECK(n.shows("Ben", "|1|0|5|3|0|can|") && n.shows("Amy", "|1|0|5|3|0|yes|") && n.shows("Ana", "|1|0|5|3|0|can|"));
  for (const char* x : {"Ben", "Ana"}) CHECK(n.say(x, "net yes " + vote, "Voted yes") != "");
  CHECK(n.say("Ben", "net yes " + vote, "Not counted") != "");
  n.air.run(20);
  CHECK(n.all["Cat"].radio->pact().limits().voice_seconds == 30);
  n.node("Cat").command("net yes " + vote);
  n.air.run(20);
  for (const char* x : {"Ana", "Bob", "Cat", "Amy", "Ben"}) CHECK(n.all[x].radio->pact().limits().voice_seconds == 10);

  // Dan is on their own and asks Cat. The three decide together.
  n.days(9);
  n.meet("Dantower", "Cattower");
  CHECK(n.shows("Dan", "3 networks, 3 towers and 5 people"));
  CHECK(n.say("Dan", "net ask " + n.network("Cat"), "Asked") != "");
  n.air.run(3);
  n.meet("Dantower", "Cattower");
  n.air.run(40);
  vote = open("Amy");
  CHECK(vote != "" && n.shows("Amy", "Join with Dannet (1 network, 1 tower and 1 person)"));
  CHECK(n.say("Cat", "net accept " + n.network("Dan"), "The admins are voting") != "" && !n.all["Cattower"].tower->pact().knows(network_id(*n.all["Dan"].radio->owner())));
  for (const char* x : {"Ana", "Bob", "Cat", "Amy"}) CHECK(n.say(x, "net yes " + vote, "Voted yes") != "");
  n.air.run(60);
  CHECK(n.all["Anatower"].tower->pact().networks().size() == 4);
  n.meet("Dantower", "Cattower");
  n.all["Dantower"].tower->link_to("Cattower");
  n.air.run(120);
  for (const char* x : {"Ana", "Dan", "Ben", "Cat"}) CHECK(n.all[x].radio->pact().networks().size() == 4);
  n.all["Amy"].says.all.clear();
  n.node("Dan").command("text Amy: hello all");
  n.air.run(20);
  CHECK(n.all["Amy"].says.has("Dan: hello all"));

  // The two bans. On Dan's own towers, at once. On every tower, by a vote that Dan can start about Dan's own people.
  n.person("Dan", "Eve");
  n.air.run(60);
  CHECK(n.say("Ben", "network ban " + n.box("Eve") + " rude", "Banned") != "");
  n.air.run(50);
  CHECK(n.all["Eve"].radio->connected() && !n.all["Anatower"].tower->pact().barred(n.node("Eve").key()));
  n.air.nodes.erase("Dantower");
  n.air.home["Eve"] = "Bobtower";
  n.air.run(100);
  CHECK(!n.all["Eve"].radio->connected());                 // not on Bob's towers, though Dan let Eve in
  n.air.home["Eve"] = "Anatower";
  n.air.run(100);
  CHECK(n.all["Eve"].radio->tower_name() == "Anatower" && n.all["Eve"].radio->connected());  // Ana's still do
  n.air.nodes["Dantower"] = &n.node("Dantower");
  n.air.home["Eve"] = "Dantower";
  n.air.nodes.erase("Anatower");
  n.air.run(100);
  n.air.nodes["Anatower"] = &n.node("Anatower");
  n.all["Dantower"].tower->link_to("Cattower");
  for (const char* x : {"Bobtower", "Cattower"}) n.all["Anatower"].tower->link_to(x);
  n.air.run(100);
  CHECK(n.all["Eve"].radio->connected());
  CHECK(n.say("Dan", "net vote ban " + n.box("Eve") + " spam", "The vote has started") != "");
  n.air.run(20);
  vote = open("Ben");
  for (const char* x : {"Ana", "Bob", "Cat", "Amy", "Ben"}) n.say(x, "net yes " + vote);
  n.air.run(60);
  CHECK(!n.all["Eve"].radio->connected());
  for (const char* x : {"Anatower", "Bobtower", "Cattower", "Dantower"}) CHECK(n.all[x].tower->pact().barred(n.node("Eve").key()));

  // Bob's admin loses that: no vote any more. A new ordinary key doesn't bring it back.
  CHECK(n.say("Bob", "network remove " + n.box("Ben") + " moved away", "Removed") != "");
  n.air.run(60);
  const Admins* list = n.all["Dan"].radio->pact().admins(*n.all["Bob"].radio->owner());
  CHECK(list && std::none_of(list->all.begin(), list->all.end(), [](const auto& e) { return !e.until; }));

  // Dan takes the tower out, without a vote. Dan's own radio still uses it.
  CHECK(n.say("Dantower", "alone on", "This tower is out") != "");
  n.air.run(100);
  CHECK(n.all["Dan"].radio->connected() && n.all["Dantower"].tower->connected() == 1);
  CHECK(!n.all["Dantower"].tower->should_link(network_id(*n.all["Cat"].radio->owner())) && !n.all["Dantower"].tower->may_visit());
  n.air.home["Cat"] = "Dantower";
  n.all["Cat"].radio->command("join");
  n.air.nodes.erase("Cattower");
  n.air.run(60);
  CHECK(!n.all["Cat"].radio->connected());
  n.air.nodes["Cattower"] = &n.node("Cattower");
  n.air.home["Cat"] = "Cattower";
  n.boot("Dantower", true);
  CHECK(n.say("Dantower", "alone", "This tower is out") != "");  // also after a restart
  CHECK(n.say("Dantower", "alone off", "This tower is in") != "" && n.all["Dantower"].tower->should_link(network_id(*n.all["Cat"].radio->owner())));
  n.all["Dantower"].tower->link_to("Cattower");
  n.air.run(120);
  // Dan's whole network leaves, without a vote. Only an owner can do that.
  CHECK(n.say("Amy", "net leave", "Only the network's owner") != "");
  CHECK(n.say("Dan", "net leave", "Your network is on its own again") != "" && n.say("Dan", "net leave", "Your network isn't joined") != "");
  n.air.run(60);
  CHECK(n.all["Anatower"].tower->pact().networks().size() == 3 && !n.all["Dantower"].tower->pact().joined());

  // The other way round: the three ask Dan. Their admins vote first, and Dan hears of it only after that.
  CHECK(n.say("Cat", "net ask " + n.network("Dan"), "The vote has started") != "");
  n.air.run(20);
  vote = open("Amy");
  CHECK(!n.shows("Dan", "net|ask|"));
  for (const char* x : {"Ana", "Bob", "Amy"}) CHECK(n.say(x, "net yes " + vote, "Voted yes") != "");
  n.air.run(60);
  n.meet("Cattower", "Dantower");
  n.air.run(5);
  CHECK(n.shows("Dan", "net|ask|" + n.network("Cat") + "|Catnet|in|"));
  // Dan refuses. Later Dan asks, and they say no: Dan is told, without any owner doing something.
  CHECK(n.say("Dan", "net refuse " + n.network("Cat"), "Refused") != "");
  n.air.run(5);
  n.meet("Dantower", "Cattower");
  n.air.run(60);
  CHECK(n.say("Dan", "net ask " + n.network("Cat"), "Asked") != "");
  n.air.run(5);
  n.meet("Dantower", "Cattower");
  n.air.run(60);
  vote = open("Amy");
  CHECK(vote != "");
  for (const char* x : {"Ana", "Bob", "Cat", "Amy"}) CHECK(n.say(x, "net no " + vote, "Voted no") != "");
  n.air.run(60);
  n.all["Dan"].says.all.clear();
  n.meet("Dantower", "Cattower");
  n.air.run(5);
  CHECK(n.all["Dan"].says.has("refused, or ended the link") && !n.shows("Dan", "net|ask|") && !n.all["Dantower"].tower->pact().joined());
}

// What firmware 7 saved: a decision by the owners of two networks still counts.
static void from_firmware_7() {
  Owners o(2);
  const Credential bob = o.card(1, Role::client, "Bob", today);
  const Time t = today + 2 * hour;
  Writer body;
  body.u8(uint8_t(Matter::ban_person));
  body.arr(o.k[0].pub);
  body.u32(t);
  for (uint8_t v : {0, 0, 0, 5, 80, 50}) body.u8(v);
  body.text("spam");
  body.blob(bob.encode());
  body.u8(2);
  for (const Id& m : {std::min(o.id(0), o.id(1)), std::max(o.id(0), o.id(1))}) body.arr(m);
  Writer paper;
  paper.u8(4);
  paper.raw(body.out);
  paper.arr(sign(o.k[0], "HopCell proposal v1", body.out));
  const auto h = hash("HopCell proposal id", body.out);
  Vote v{o.k[0].pub, {}, true, t, {}, {}};
  std::copy(h.begin(), h.begin() + 16, v.proposal.begin());
  v.sig = sign(o.k[0], "HopCell vote v1", v.body());
  Writer w;
  w.u8(1);
  w.u16(1);
  w.blob(o.join(0, 1, today));
  w.u16(1);
  w.blob(paper.out);
  w.u32(t);
  w.u32(t);
  w.u8(1);
  w.u8(1);
  w.blob(v.encode());
  w.u8(0);
  Flash f;
  f.put("pact", w.out);
  Pact p;
  p.start(o.k[0].pub, o.k[0].pub);
  CHECK(p.load(f) && p.joined() && p.barred(bob.pass.key) && p.cases().begin()->first == v.proposal && p.cases().begin()->second.tally().yes == 1);
  // Saved again by this firmware, and never taken from anybody else.
  CHECK(p.take(p.list_admins(o.k[0], {}, t), t) && p.save(f));
  Pact q;
  q.start(o.k[0].pub, o.k[0].pub);
  CHECK(q.load(f) && q.barred(bob.pass.key) && q.papers(false) == p.papers(false));
  Pact fresh = o.all(0, today);
  CHECK(!fresh.take(paper.out, t) && !fresh.barred(bob.pass.key));
}

// Firmware 8 named admins by 4 bytes. What was decided stays. A vote that was still open has to start again.
static void from_firmware_8() {
  Owners o(2);
  const Credential bob = o.card(1, Role::client, "Bob", today), cat = o.card(1, Role::client, "Cat", today);
  const Time t = today + 2 * hour;
  Writer list;
  list.u8(7);
  list.arr(o.k[0].pub);
  list.u32(today);
  list.u8(1);
  list.arr(Arr<4>{1, 2, 3, 4});
  list.u32(today);
  list.u32(0);
  list.arr(Signature{});
  Writer w;
  w.u8(2);
  w.u16(2);
  w.blob(o.join(0, 1, today));
  w.blob(list.out);
  w.u16(2);
  for (const auto& c : {bob, cat}) {
    Writer body;
    body.u8(uint8_t(Matter::ban_person));
    body.arr(o.k[0].pub);
    body.arr(short_of(o.id(0)));
    body.u32(t);
    for (uint8_t v : {0, 0, 0, 5, 80, 50}) body.u8(v);
    body.text("spam");
    body.blob(c.encode());
    body.u8(2);
    for (const Id& m : {std::min(o.id(0), o.id(1)), std::max(o.id(0), o.id(1))}) { body.arr(short_of(m)); body.u8(m == o.id(0)); if (m == o.id(0)) body.arr(Arr<4>{1, 2, 3, 4}); }
    Writer paper;
    paper.u8(8);
    paper.raw(body.out);
    paper.arr(sign(o.k[0], "HopCell proposal v2", body.out));
    const auto h = hash("HopCell proposal id", body.out);
    Vote v{o.k[0].pub, {}, true, t, {}, {}, {}};
    std::copy(h.begin(), h.begin() + 16, v.proposal.begin());
    v.sig = sign(o.k[0], "HopCell vote v1", v.body());
    w.blob(paper.out);
    w.u32(t);
    w.u32(c.pass.name == "Bob" ? t : 0);
    w.u8(c.pass.name == "Bob" ? 1 : 0);
    w.u8(1);
    w.blob(v.encode());
  }
  w.u8(0);
  w.u8(1);
  w.arr(o.id(1));
  w.u32(today);
  Flash f;
  f.put("pact", w.out);
  Pact p;
  p.start(o.k[0].pub, o.k[0].pub);
  CHECK(p.load(f) && p.joined() && p.barred(bob.pass.key) && !p.barred(cat.pass.key) && p.cases().size() == 1 && !p.admins(o.k[0].pub));
  for (Time x = t; x < t + 9 * day; x += 550) p.tick(x);
  CHECK(p.barred(bob.pass.key) && p.papers(false).size() == 1);
  Crew a(1, t);
  CHECK(p.take(p.list_admins(o.k[0], a.all, t + 9 * day), t + 9 * day) && p.save(f));
  Pact q;
  q.start(o.k[0].pub, o.k[0].pub);
  CHECK(q.load(f) && q.barred(bob.pass.key) && q.admins(o.k[0].pub)->active() == 1 && q.names(false) == p.names(false));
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
  // Bob is an admin now, but doesn't own the network: no joining on Bob's own, no new admins.
  n.air.run(60);
  CHECK(n.shows("Bob", "net|wait|" + cat));
  CHECK(n.say("Bob", "network allow " + cat + " 5", "Not allowed in") != "");
  CHECK(n.say("Bob", "net ask 00", "Only the network's owner") != "" && n.say("Bob", "network backup", "This radio doesn't") != "");
  CHECK(n.say("Bob", "network allow " + cat, "Allowed in") != "");
  n.air.run(70);
  CHECK(n.all["Cat"].radio->connected() && n.all["Cat"].radio->level() == Level::user);
  CHECK(n.say("Cat", "network allow " + bob, "Only an admin") != "" && !n.shows("Cat", "net|wait|"));
  // Without any vote, Bob removes and bans people on these towers. Cat comes back only with a new key.
  CHECK(n.say("Cat", "network remove " + n.box("Bob") + " no", "Only an admin") != "");
  CHECK(n.say("Bob", "network ban " + n.box("Cat") + " rude", "Banned") != "");
  n.air.run(50);
  CHECK(!n.all["Cat"].radio->connected() && n.all["Cat"].radio->registration() == Registration::banned);
  CHECK(n.say("Ana", "network unban " + n.box("Cat"), "") != "");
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

// A tower tells everyone in reach that it is there, and where, without anybody connecting to it.
static void adverts() {
  Net n;
  n.owner("Ana");
  n.owner("Bob");
  n.person("Ana", "Cat");
  n.air.run(20);
  TowerNode& a = *n.all["Anatower"].tower;
  TowerNode& b = *n.all["Bobtower"].tower;
  CHECK(n.say("Bobtower", "place") == "This tower doesn't say where it is.");
  for (const char* wrong : {"place 91 0", "place 49", "place x y", "place 0 0", "place 49 -123 7", "place nan 5"}) CHECK(n.say("Bobtower", wrong, "Use: ") != "");
  CHECK(n.say("Bobtower", "place 49.25 -123.5").rfind("This tower is at 49.250000, -123.500000. ", 0) == 0);
  n.air.run(3);
  const Bytes shout = b.shout();
  CHECK(!shout.empty());

  // Through the elements of a WiFi answer, among those of others.
  const auto parts = to_elements(shout);
  CHECK(!parts.empty() && parts.size() <= advert_parts);
  Bytes all{0, 2, 1, 1, 221, 3, 1, 2, 3};
  for (const Bytes& p : parts) { CHECK(p.size() <= 255); all.push_back(221); all.push_back(uint8_t(p.size())); all.insert(all.end(), p.begin(), p.end()); }
  CHECK(from_elements(all.data(), all.size()) == shout);
  for (size_t i = 0; i < all.size(); i++) CHECK(from_elements(all.data(), i) != shout);
  CHECK(from_elements(nullptr, 0).empty() && to_elements(Bytes(600)).empty());
  for (int i = 0; i < 2000; i++) { Bytes junk(size_t(i % 300)); random_bytes(junk.data(), junk.size()); from_elements(junk.data(), junk.size()); a.heard(junk); }
  // The longest one: a key that an admin signed.
  {
    Issuer admin{SigningKey::generate(), *n.all["Bob"].radio->owner(), {}};
    Pass boss;
    boss.name = std::string(24, 'x');
    TowerAdvert big;
    big.card.pass.name = boss.name;
    big.card.issuer = boss;
    CHECK(to_elements(big.encode(admin.key)).size() == 2);
  }

  // Changed on the way: it counts for nothing.
  for (size_t i = 0; i < shout.size(); i += 7) { Bytes x = shout; x[i] ^= 1; a.heard(x); }
  CHECK(a.spots().empty() && a.near().empty());
  // Nobody connects or visits, and the owner sees it, with its place.
  const size_t news = n.all["Anatower"].news.size();
  a.heard(shout);
  n.air.run(3);
  CHECK(a.spots().size() == 1 && a.near().size() == 1 && n.all["Anatower"].news.size() == news + 1);
  const std::string key = to_hex(b.key().data(), 32);
  CHECK(n.shows("Ana", "net|spot|" + n.network("Bob") + "|Bobtower|" + key + "|49250000|-123500000|"));
  CHECK(n.shows("Ana", "net|near|" + n.network("Bob") + "|Bobtower|"));
  CHECK(!n.shows("Cat", "net|spot|"));                       // only for those who can ask
  CHECK(n.say("Ana", "net ask " + n.network("Bob"), "Asked") != "");
  n.air.run(2);
  CHECK(a.wants_to_meet(network_id(*n.all["Bob"].radio->owner())) == 2);
  // An old one can't bring back an old place, and the same one is not news again.
  n.air.run(10);
  n.say("Bobtower", "place 50 -120");
  n.air.run(3);
  a.heard(b.shout());
  a.heard(shout);
  CHECK(a.spots().size() == 1 && a.spots()[0].lat == 50000000 && n.all["Anatower"].news.size() == news + 1);
  // A visit tells the place too, both ways.
  n.say("Anatower", "place 48 -121");
  n.meet("Anatower", "Bobtower");
  CHECK(b.spots().size() == 1 && b.spots()[0].lat == 48000000);
  // Its own, and its own network's, are no strangers.
  a.heard(a.shout());
  CHECK(a.spots().size() == 1);
  // Two days old: too late. A week unseen: forgotten.
  const Bytes old = b.shout();
  n.air.seconds += 3 * 86400;
  n.air.run(100);
  CHECK(!TowerAdvert::read(old, n.time()));
  // A tower that was taken out says nothing, and doesn't listen.
  n.say("Bobtower", "alone on");
  n.air.run(3);
  CHECK(b.shout().empty());
  n.say("Bobtower", "alone off");
  n.air.run(3);
  CHECK(!b.shout().empty());
  // It is all still there after a restart.
  n.boot("Anatower", true);
  CHECK(n.say("Anatower", "place").rfind("This tower is at 48.000000, -121.000000. ", 0) == 0 && n.all["Anatower"].tower->spots().size() == 1);
}

// Over LoRa once a day at most, however often it restarts or moves.
static void adverts_over_lora() {
  Net n;
  n.owner("Ana");
  n.person("Ana", "Cat");
  std::vector<std::pair<uint32_t, Bytes>> aired;
  const auto listen = [&] { n.all["Anatower"].tower->on_mesh_out = [&](const Bytes& p) { aired.push_back({n.air.seconds, p}); }; };
  std::vector<Bytes> given;
  n.all["Cat"].radio->on_mesh = [&](const Bytes& p) { given.push_back(p); };
  listen();
  n.air.run(700);
  CHECK(aired.empty());                                      // it has no place yet, so it waits a day
  n.say("Anatower", "place 49.25 -123.5");
  n.air.run(5);
  CHECK(aired.size() == 1 && !given.empty());
  for (int i = 0; i < 20; i++) {
    n.say("Anatower", "place 49." + std::to_string(30 + i) + " -123.5");
    if (i % 5 == 4) { n.boot("Anatower", true); listen(); n.air.run(1); n.say("Anatower", "time " + std::to_string(n.time())); }
    n.air.run(700);
  }
  CHECK(aired.size() == 1);
  n.days(6);
  CHECK(aired.size() >= 5 && aired.size() <= 7);
  for (size_t i = 1; i < aired.size(); i++) CHECK(aired[i].first - aired[i - 1].first >= 86400);
  // A clock that is put forward doesn't make it more often.
  const size_t so_far = aired.size();
  n.air.run(5);
  n.say("Anatower", "time " + std::to_string(n.time() + 5 * 86400));
  n.air.run(1000);
  CHECK(aired.size() <= so_far + 1 && aired.back().first - aired[aired.size() - 2].first >= 86400);
  n.say("Anatower", "time " + std::to_string(n.time()));
  // What it says, as a radio with LoRa hears it.
  Flash f;
  const SigningKey me = SigningKey::generate();
  Mesh m(f, me, [](const Bytes&) {}, [&] { return n.time(); });
  m.load();
  m.receive(aired.back().second);
  CHECK(m.contacts().size() == 1);
  const MeshContact& c = m.contacts()[0];
  CHECK(c.key == n.node("Anatower").key() && c.name == "Anatower" && c.type == 2 && (c.flags & MeshContact::halow) && c.lat == 49490000 && c.lon == -123500000);
  const auto s = Mesh::sender_of(aired.back().second);
  CHECK(s && s->name == "Anatower" && s->tower);
  // Not on a low battery, and not when it was taken out.
  const size_t before = aired.size();
  n.say("Anatower", "battery 40");
  n.days(3);
  CHECK(aired.size() == before);
  n.say("Anatower", "battery 90");
  n.say("Anatower", "alone on");
  n.days(3);
  CHECK(aired.size() == before);
}

// The long papers don't fit in one message. They get everywhere in parts, even if a third of all messages is lost.
static void many_admins_on_the_air() {
  Net n;
  for (const char* x : {"Ana", "Bob", "Cat"}) n.owner(x);
  // More real radios with an admin's key than the old limit of sixteen. The owner's radio lists them by itself.
  std::vector<std::string> crew;
  for (int i = 0; i < 20; i++) crew.push_back("Ad" + std::to_string(i));
  for (const auto& x : crew) { n.person("Ana", x, 5); n.node(x).command("time " + std::to_string(n.time())); n.air.seconds += 900; n.air.run(5); }  // a tower takes 5 requests an hour
  n.join("Ana", "Bob");
  n.join("Bob", "Cat");
  n.air.run(2 * hour);
  const PublicKey ana = *n.all["Ana"].radio->owner();
  for (const char* t : {"Anatower", "Bobtower", "Cattower"}) { const Admins* a = n.all[t].tower->pact().admins(ana); CHECK(a && a->active() == 20); }
  // Five hundred more, who are not here now.
  Reader key(n.all["Ana"].flash.data["netkey"]);
  SigningKey owner;
  owner.secret = key.arr<64>();
  owner.pub = ana;
  Pact p;
  p.start(ana, n.node("Ana").key());
  n.all["Ana"].radio->command("net");
  CHECK(p.load(n.all["Ana"].flash));
  auto all = p.admins(ana)->all;
  const Crew more(500, n.time());
  all.insert(all.end(), more.all.begin(), more.all.end());
  const Bytes list = p.list_admins(owner, all, n.time());
  CHECK(list.size() > 5 * Pact::one_message && p.take(list, n.time()) && p.save(n.all["Ana"].flash));
  uint32_t k = 0;
  size_t biggest = 0;
  n.air.lose = [&](const Air::Item& i) { biggest = std::max(biggest, i.data.size()); return ++k % 3 == 0; };
  n.boot("Ana", false);
  n.air.run(1);  // its seconds start again here, so the time is set once more
  n.node("Ana").command("time " + std::to_string(n.time()));
  n.air.run(hour);
  n.days(2);  // until they have been an admin for a day
  CHECK(n.say("Ana", "net vote limits 10 20 6", "The vote has started") != "");
  n.air.run(hour);
  for (const char* t : {"Anatower", "Bobtower", "Cattower"}) {
    const Pact& x = n.all[t].tower->pact();
    CHECK(x.admins(ana) && x.admins(ana)->active() == 520 && x.cases().size() == 1 && x.cases().begin()->second.proposal.voters() == 523);
  }
  CHECK(biggest <= 1400);  // what the HaLow radio takes
  // The twentieth admin has a vote like everyone else.
  const Id id = n.all["Cattower"].tower->pact().cases().begin()->first;
  n.air.lose = [](const Air::Item&) { return false; };
  n.air.run(10 * 60);
  CHECK(n.say("Ad19", "net yes " + to_hex(id.data(), 16), "Voted yes") != "");
  n.air.run(5 * 60);
  CHECK(n.all["Cattower"].tower->pact().cases().begin()->second.votes.size() == 2);
}

int main(int argc, char** argv) {
  if (!crypto_init()) return 1;
  const std::pair<const char*, void (*)()> tests[] = {
      {"both owners must agree", both_must_agree}, {"joined through others", through_others}, {"counting votes", counting}, {"voting", voting},
      {"votes and cheats", votes_and_cheats}, {"every admin votes", every_admin_votes}, {"any number of admins", any_number_of_admins}, {"votes go on", votes_go_on}, {"one admin, one vote", one_admin_one_vote}, {"many admins on the air", many_admins_on_the_air}, {"merging", merging}, {"groups join", groups_join}, {"from firmware 7", from_firmware_7}, {"from firmware 8", from_firmware_8}, {"papers in any order", any_order}, {"two networks", two_networks}, {"four networks vote", four_networks_vote},
      {"the owner's key", owner_key}, {"strangers", strangers}, {"letting people in", letting_people_in}, {"scouting", scouting}, {"junk", junk}, {"adverts over HaLow", adverts}, {"adverts over LoRa", adverts_over_lora}};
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
