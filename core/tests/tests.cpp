#include <cstdio>
#include <algorithm>

#include "hopcell/join.h"
#include "hopcell/update.h"

using namespace hopcell;

static int failures = 0, checks = 0;
#define CHECK(x) do { checks++; if (!(x)) { failures++; std::printf("  FAILED %s:%d  %s\n", __FILE__, __LINE__, #x); } } while (0)
static void same(Result got, Result want, int line) {
  checks++;
  if (got != want) { failures++; std::printf("  FAILED line %d: got \"%s\", wanted \"%s\"\n", line, name_of(got), name_of(want)); }
}
#define SAME(got, want) same(got, Result::want, __LINE__)

constexpr Time day = 86400, T0 = 1800000000;

struct World {
  Issuer owner, admin, admin2;
  Tower tower;
  uint32_t n = 0;
  HardwareSecret secret{};
  static HardwareId hw(uint8_t i) { return {2, 0, 0, 0, 0, i}; }

  static SigningKey fresh() { return SigningKey::generate(); }
  World() : World(fresh()) {}
  explicit World(const SigningKey& ok) : tower{fresh(), {}, {}, NoticeStore(ok.pub), {}} {
    owner.key = ok;
    owner.owner = ok.pub;
    random_bytes(secret.data(), secret.size());
    tower.secret = secret;
    admin = make_admin(101);
    admin2 = make_admin(102);
    tower.credential = *issue(owner, tower.key.pub, tag(200), {Role::tower, Level::none, "Tower", 1, 365}, T0);
  }
  Id tag(uint8_t i) const { return hardware_tag(secret, hw(i)); }
  Issuer make_admin(uint8_t h) {
    Issuer a;
    a.key = fresh();
    a.owner = owner.key.pub;
    a.own_pass = issue(owner, a.key.pub, tag(h), {Role::client, Level::admin, "Admin", h, 365}, T0)->pass;
    return a;
  }
  Radio blank(uint8_t h) {
    Radio r;
    r.owner = owner.key.pub;
    r.key = fresh();
    r.hardware = hw(h);
    r.name = "Radio";
    r.note = "please";
    return r;
  }
  Radio member(uint8_t h, const Issuer& by, Time at = T0) {
    Radio r = blank(h);
    r.credential = issue(by, r.key.pub, tag(h), {Role::client, Level::user, "Member", h, 365}, at);
    return r;
  }
  Result notice(const Issuer& by, Action a, const Radio& r, Time at, Time until = 0) {
    auto x = make_notice(by, a, permanent_id(r.key.pub), hardware_tag(secret, r.hardware), "test", ++n, at, until);
    if (!x) return Result::not_allowed;
    auto back = Notice::decode(x->encode());
    return back ? tower.notices.apply(*back, at) : Result::malformed;
  }
};

struct Outcome { Result tower = Result::malformed, radio = Result::malformed; std::optional<Session> ts, rs; std::optional<Credential> key; };
static Outcome join(Tower& t, const Radio& r, Time now) {
  Outcome o;
  TowerJoin tj(t);
  RadioJoin rj(r);
  auto reply = tj.on_hello(rj.hello());
  if (!reply) return o;
  Bytes proof, answer;
  o.radio = rj.on_reply(*reply, now, proof);
  if (o.radio != Result::ok) return o;
  o.tower = tj.on_proof(proof, now, answer);
  if (!answer.empty()) o.radio = rj.on_answer(answer, now);
  o.ts = tj.session(); o.rs = rj.session(); o.key = rj.new_key();
  return o;
}

static void member_joins() {
  World w;
  for (const Issuer* by : {&w.owner, &w.admin}) {
    Outcome o = join(w.tower, w.member(1, *by), T0 + 10);
    SAME(o.tower, ok); SAME(o.radio, ok);
    CHECK(o.ts && o.rs);
    if (!o.ts || !o.rs) return;
    CHECK(o.ts->send == o.rs->receive && o.ts->receive == o.rs->send && o.ts->context == o.rs->context);
    CHECK(o.ts->send != o.ts->receive);
    Bytes m{1, 2, 3};
    Bytes s = seal(o.rs->send, 7, o.rs->context, m);
    CHECK(open(o.ts->receive, 7, o.ts->context, s) == m);
    CHECK(!open(o.ts->receive, 8, o.ts->context, s));
    s[0] ^= 1;
    CHECK(!open(o.ts->receive, 7, o.ts->context, s));
  }
}

static void no_key_gets_only_a_request() {
  World w;
  Radio r = w.blank(1);
  Outcome o = join(w.tower, r, T0 + 10);
  SAME(o.tower, request_pending); SAME(o.radio, request_pending);
  CHECK(!o.ts && !o.rs && !o.key);
  auto list = w.tower.requests.open(T0 + 11);
  CHECK(list.size() == 1 && list[0].key == r.key.pub && list[0].note == "please" && list[0].hardware == w.tag(1));

  // Approving for a different radio is refused; approving properly delivers the key.
  Grant g{Role::client, Level::user, "Radio", 5, 365};
  SAME(w.tower.requests.approve(*issue(w.admin, r.key.pub, w.tag(9), g, T0 + 20), w.tower.notices, T0 + 20), wrong_hardware);
  SAME(w.tower.requests.approve(*issue(w.admin, r.key.pub, w.tag(1), g, T0 + 20), w.tower.notices, T0 + 20), ok);
  o = join(w.tower, r, T0 + 30);
  SAME(o.radio, approved);
  CHECK(o.key && !o.rs);
  r.credential = o.key;
  o = join(w.tower, r, T0 + 40);
  SAME(o.radio, ok);
}

static void ban_survives_a_wipe() {
  World w;
  Radio r = w.member(1, w.admin);
  SAME(join(w.tower, r, T0 + 10).radio, ok);
  SAME(w.notice(w.admin, Action::ban, r, T0 + 20), ok);
  SAME(join(w.tower, r, T0 + 30).radio, banned);
  Radio wiped = w.blank(1);  // new secret key, same chip
  Outcome o = join(w.tower, wiped, T0 + 40);
  SAME(o.radio, banned);
  CHECK(w.tower.requests.open(T0 + 40).empty());
  // Even an admin who issues a fresh key by mistake can't bring it back.
  wiped = w.member(1, w.admin2, T0 + 50);
  SAME(join(w.tower, wiped, T0 + 60).radio, banned);
  // Years later, still banned.
  CHECK(w.tower.notices.banned(w.tag(1)));
  // Only the owner can undo it.
  SAME(w.notice(w.admin, Action::unban, r, T0 + 70), not_allowed);
  SAME(join(w.tower, wiped, T0 + 80).radio, banned);
  SAME(w.notice(w.owner, Action::unban, r, T0 + 90), ok);
  SAME(join(w.tower, wiped, T0 + 100).radio, ok);
}

static void false_hardware_id_still_needs_an_admin() {
  World w;
  Radio r = w.member(1, w.admin);
  w.notice(w.admin, Action::ban, r, T0 + 20);
  r.hardware = World::hw(77);  // modified firmware
  SAME(join(w.tower, r, T0 + 30).radio, banned);  // the old key is banned too
  Radio wiped = w.blank(77);
  SAME(join(w.tower, wiped, T0 + 40).radio, request_pending);  // looks new, and waits for an admin
}

static void copied_key_fails() {
  World w;
  Radio good = w.member(1, w.admin);
  Radio thief = w.blank(2);
  thief.credential = good.credential;  // copied the key but not the secret
  Outcome o = join(w.tower, thief, T0 + 10);
  SAME(o.tower, bad_signature);
  CHECK(!o.ts && !o.rs);
  thief.key = good.key;  // copied everything, on another chip
  SAME(join(w.tower, thief, T0 + 10).radio, wrong_hardware);
}

static void removed_can_return() {
  World w;
  Radio r = w.member(1, w.admin);
  SAME(w.notice(w.admin2, Action::remove, r, T0 + 20), ok);
  SAME(join(w.tower, r, T0 + 30).radio, removed);
  r.credential = issue(w.admin, r.key.pub, w.tag(1), {Role::client, Level::user, "Back", 5, 365}, T0 + 40);
  SAME(join(w.tower, r, T0 + 50).radio, ok);
}

static void who_may_do_what() {
  World w;
  PublicKey k = World::fresh().pub;
  CHECK(!issue(w.admin, k, w.tag(5), {Role::client, Level::admin, "x", 1, 365}, T0));  // only the owner makes admins
  CHECK(issue(w.owner, k, w.tag(5), {Role::client, Level::admin, "x", 1, 365}, T0).has_value());
  CHECK(!issue(w.admin, k, w.tag(5), {Role::client, Level::user, "x", 1, 0}, T0));
  CHECK(!issue(w.admin, k, w.tag(5), {Role::client, Level::user, std::string(25, 'x'), 1, 365}, T0));
  Issuer user;
  Radio u = w.member(3, w.admin);
  user.key = u.key; user.owner = u.owner; user.own_pass = u.credential->pass;
  CHECK(!issue(user, k, w.tag(5), {Role::client, Level::user, "x", 1, 365}, T0));
  Radio victim = w.member(4, w.admin);
  CHECK(w.notice(user, Action::ban, victim, T0 + 5) != Result::ok);
  SAME(join(w.tower, victim, T0 + 10).radio, ok);

  // An admin can't ban, remove or revoke another admin. The owner can, and no admin can undo it.
  Radio a2;
  a2.owner = u.owner; a2.key = w.admin2.key; a2.hardware = World::hw(102);
  a2.credential = Credential{*w.admin2.own_pass, std::nullopt};
  for (Action a : {Action::ban, Action::remove, Action::revoke}) w.notice(w.admin, a, a2, T0 + 20);
  SAME(join(w.tower, a2, T0 + 30).radio, ok);
  CHECK(w.tower.notices.may_use_emergency_voice(*w.admin2.own_pass, T0 + 30));
  w.notice(w.owner, Action::ban, a2, T0 + 40);
  w.notice(w.admin2, Action::ban, a2, T0 + 50);
  w.notice(w.admin, Action::ban, a2, T0 + 50);
  SAME(join(w.tower, a2, T0 + 60).radio, banned);

  CHECK(may_send_public(Level::user, Range::local) && !may_send_public(Level::user, Range::area));
  CHECK(may_send_public(Level::announcer, Range::area) && !may_send_public(Level::announcer, Range::cluster));
  CHECK(may_send_public(Level::broadcaster, Range::cluster) && !may_send_public(Level::op, Range::cluster));
  CHECK(may_send_public(Level::admin, Range::cluster) && !may_send_public(Level::none, Range::local));
  CHECK(may_talk_live(Level::admin, true) && !may_talk_live(Level::admin, false) && !may_talk_live(Level::op, true));
}

static void removed_admin_is_powerless() {
  World w;
  Radio before = w.member(1, w.admin), other = w.member(2, w.admin2), target = w.member(3, w.admin2);
  Radio gone = w.member(4, w.admin2);
  w.notice(w.admin, Action::ban, gone, T0 + 10);
  Radio a; a.key = w.admin.key; a.hardware = World::hw(101);
  SAME(w.notice(w.owner, Action::remove, a, T0 + 100), ok);
  SAME(join(w.tower, before, T0 + 110).radio, issuer_removed);
  SAME(join(w.tower, w.member(5, w.admin, T0 + 50), T0 + 110).radio, issuer_removed);  // backdated key
  SAME(join(w.tower, other, T0 + 110).radio, ok);
  SAME(w.notice(w.admin, Action::ban, target, T0 + 120), issuer_removed);
  SAME(join(w.tower, target, T0 + 130).radio, ok);
  SAME(join(w.tower, gone, T0 + 130).radio, banned);  // the earlier ban stands
}

static void revoke_and_restore() {
  World w;
  Radio r = w.member(1, w.admin);
  auto may = [&](const Radio& x, Time t) { return w.tower.notices.may_use_emergency_voice(x.credential->pass, t); };
  CHECK(may(r, T0 + 5));
  w.notice(w.admin, Action::revoke, r, T0 + 10, T0 + 100);
  CHECK(!may(r, T0 + 50) && may(r, T0 + 100));
  SAME(join(w.tower, r, T0 + 50).radio, ok);  // still on the network
  w.notice(w.admin2, Action::revoke, r, T0 + 110);
  CHECK(!may(r, T0 + 300 * day));
  Radio wiped = w.member(1, w.admin, T0 + 120);
  CHECK(!may(wiped, T0 + 130));  // carries over to the new key
  w.notice(w.admin, Action::restore, wiped, T0 + 140);
  CHECK(may(wiped, T0 + 150));
}

static void dates() {
  World w;
  Radio r = w.member(1, w.admin);
  SAME(join(w.tower, r, 0).radio, no_clock);
  SAME(w.tower.notices.check(*r.credential, T0 + 365 * day - 1), ok);
  SAME(w.tower.notices.check(*r.credential, T0 + 365 * day), expired);
  SAME(w.tower.notices.check(*r.credential, T0 - 3600), not_yet_valid);
}

static void other_networks_and_fake_towers() {
  World w, x;
  Outcome o = join(x.tower, w.member(1, w.admin), T0 + 10);
  CHECK(!o.ts && !o.rs);
  // A member's own key can't be used to pose as a tower.
  Radio m = w.member(2, w.admin), r = w.member(1, w.admin);
  Tower fake{m.key, *m.credential, {}, NoticeStore(w.owner.key.pub), {}};
  SAME(join(fake, r, T0 + 10).radio, wrong_role);
  // A copy of the real tower's key without its secret fails too.
  Tower copy{World::fresh(), w.tower.credential, {}, NoticeStore(w.owner.key.pub), {}};
  SAME(join(copy, r, T0 + 10).radio, bad_signature);
}

static void order_and_repeats_dont_matter() {
  World w;
  Radio r = w.member(1, w.admin), s = w.member(2, w.admin);
  const Id tr = w.tag(1), ts = w.tag(2), ir = permanent_id(r.key.pub), is = permanent_id(s.key.pub);
  std::vector<Notice> all = {
      *make_notice(w.admin, Action::ban, ir, tr, "a", 1, T0 + 10),
      *make_notice(w.owner, Action::unban, ir, tr, "b", 1, T0 + 20),
      *make_notice(w.admin2, Action::ban, is, ts, "c", 1, T0 + 20),
      *make_notice(w.admin, Action::revoke, ir, tr, "d", 2, T0 + 30),
      *make_notice(w.admin2, Action::restore, ir, tr, "e", 2, T0 + 40)};
  std::vector<int> order = {0, 1, 2, 3, 4};
  std::vector<Bytes> first;
  do {
    NoticeStore st(w.owner.key.pub);
    for (int round = 0; round < 2; round++) for (int i : order) SAME(st.apply(all[size_t(i)], T0 + 50), ok);
    CHECK(!st.banned(tr) && st.banned(ts) && st.may_use_emergency_voice(r.credential->pass, T0 + 60));
    if (first.empty()) first = st.current();
    CHECK(st.current() == first);
  } while (std::next_permutation(order.begin(), order.end()));

  // A tower that restarts, or a new one, rebuilds the same state from the saved notices.
  NoticeStore again(w.owner.key.pub);
  for (const Bytes& b : first) SAME(again.apply(*Notice::decode(b), T0 + 900 * day), ok);
  CHECK(again.current() == first && again.banned(ts));
}

static void full_store() {
  World w;
  NoticeStore st(w.owner.key.pub, 4);
  auto ban = [&](const Issuer& by, uint8_t h) {
    return st.apply(*make_notice(by, Action::ban, permanent_id(World::fresh().pub), w.tag(h), "", h, T0), T0);
  };
  SAME(ban(w.admin, 1), ok); SAME(ban(w.admin, 2), ok); SAME(ban(w.admin, 3), store_full); SAME(ban(w.owner, 4), ok);
  CHECK(st.banned(w.tag(1)) && st.banned(w.tag(4)));
}

static void request_limits() {
  World w;
  for (uint8_t i = 1; i <= 5; i++) SAME(join(w.tower, w.blank(i), T0 + i).radio, request_pending);
  SAME(join(w.tower, w.blank(6), T0 + 10).radio, request_limit);
  Radio again = w.blank(1);  // a wiped radio asking again doesn't add a second request
  SAME(join(w.tower, again, T0 + 20).radio, request_pending);
  CHECK(w.tower.requests.open(T0 + 20).size() == 5);
  SAME(join(w.tower, w.blank(6), T0 + 3700).radio, request_pending);
  CHECK(w.tower.requests.open(T0 + 8 * day).empty());
}

static void replay_and_reuse() {
  World w;
  Radio r = w.member(1, w.admin);
  TowerJoin a(w.tower), b(w.tower);
  RadioJoin rj(r);
  Bytes hello = rj.hello(), proof, answer;
  auto reply = a.on_hello(hello);
  auto reply2 = b.on_hello(hello);
  SAME(rj.on_reply(*reply, T0 + 1, proof), ok);
  SAME(b.on_proof(proof, T0 + 1, answer), malformed);  // recorded proof, new attempt
  CHECK(answer.empty() && !b.session());
  SAME(a.on_proof(proof, T0 + 1, answer), ok);
  Bytes again;
  SAME(a.on_proof(proof, T0 + 1, again), malformed);
  CHECK(again.empty() && !a.on_hello(hello));
  SAME(rj.on_answer(answer, T0 + 1), ok);
}

// Change every byte, and cut at every length, of each message. Nothing altered may ever get through.
static void damaged_messages() {
  World w;
  Radio r = w.member(1, w.admin);
  for (int which = 0; which < 4; which++) {
    size_t len = 1;
    for (size_t i = 0; i < 2 * len; i++) {
      TowerJoin tj(w.tower);
      RadioJoin rj(r);
      auto damage = [&](int step, Bytes& m) {
        if (step != which) return;
        len = m.size();
        if (i < len) m[i] ^= uint8_t(1 + i % 255); else m.resize(i - len);
      };
      Bytes hello = rj.hello(), proof, answer;
      damage(0, hello);
      auto reply = tj.on_hello(hello);
      if (!reply) { CHECK(which == 0); continue; }
      damage(1, *reply);
      Result got = rj.on_reply(*reply, T0 + 1, proof);
      if (got != Result::ok) { CHECK(which <= 1); continue; }
      damage(2, proof);
      got = tj.on_proof(proof, T0 + 1, answer);
      if (which == 2) { CHECK(got != Result::ok && !tj.session()); continue; }
      damage(3, answer);
      got = rj.on_answer(answer, T0 + 1);
      CHECK(which == 3 && got != Result::ok && !rj.session());
    }
  }
  // Stored forms: a changed byte must fail to parse or fail its signature.
  Bytes good = r.credential->encode();
  Bytes note = make_notice(w.admin, Action::ban, permanent_id(r.key.pub), w.tag(1), "why", 1, T0)->encode();
  for (size_t i = 0; i < good.size(); i++) {
    Bytes b = good; b[i] ^= 0x41;
    auto c = Credential::decode(b);
    CHECK(!c || w.tower.notices.check(*c, T0 + 1) != Result::ok);
    CHECK(!Credential::decode(Bytes(good.begin(), good.begin() + std::ptrdiff_t(i))));
  }
  for (size_t i = 0; i < note.size(); i++) {
    Bytes b = note; b[i] ^= 0x41;
    auto x = Notice::decode(b);
    CHECK(!x || w.tower.notices.apply(*x, T0 + 1) != Result::ok);
    CHECK(!Notice::decode(Bytes(note.begin(), note.begin() + std::ptrdiff_t(i))));
  }
  for (int i = 0; i < 20000; i++) {  // random junk must never crash a decoder
    uint8_t n; random_bytes(&n, 1);
    Bytes b(n); if (n) random_bytes(b.data(), n);
    if (n) b[0] = 1;
    Pass::decode(b); Credential::decode(b); Notice::decode(b);
  }
}

static void known_values() {
  PublicKey zero{};
  // SHA-256 of 32 zero bytes starts 66687aad f862bd77 6c8fc18b 8e9f8e20.
  Id want{0x66, 0x68, 0x7a, 0xad, 0xf8, 0x62, 0xbd, 0x77, 0x6c, 0x8f, 0xc1, 0x8b, 0x8e, 0x9f, 0x8e, 0x20};
  CHECK(permanent_id(zero) == want);
  std::string code = request_code(zero);
  CHECK(code.size() == 11 && code[5] == '-' && code == request_code(zero));
  ExchangeKey e = ExchangeKey::generate();
  CHECK(!shared_secret(e, zero));  // a useless key is refused
}

// The date and that day's release number, as people read it and as devices compare it.
static void version_numbers() {
  CHECK(version_name(2026122701) == "2026.12.27-1" && version_name(2027010512) == "2027.01.05-12" && version_name(8) == "8");
  CHECK(version_number("2026.12.27-1") == 2026122701 && version_number("2027.01.05-12") == 2027010512 && version_number("8") == 8);
  CHECK(version_number("2026.12.27-1") > 8 && version_number("2026.12.27-2") > version_number("2026.12.27-1"));
  CHECK(version_number("2026.12.27-10") > version_number("2026.12.27-9") && version_number("2027.01.01-1") > version_number("2026.12.31-99"));
  for (const char* bad : {"", "0", "x", "-1", "1.0.10", "2026.12.27", "2026.12.27-", "2026.12.27-0", "2026.12.27-100", "2026.13.01-1", "2026.12.32-1", "2026.1.05-1", "2026.12.27-a", "2026122701", "99999999999"}) CHECK(version_number(bad) == 0);
}

int main() {
  if (!crypto_init()) { std::printf("crypto failed to start\n"); return 1; }
  struct { const char* name; void (*run)(); } tests[] = {
      {"known values", known_values},
      {"version numbers", version_numbers},
      {"a member joins", member_joins},
      {"no key gets only a request", no_key_gets_only_a_request},
      {"a ban survives a wipe", ban_survives_a_wipe},
      {"a false hardware ID still needs an admin", false_hardware_id_still_needs_an_admin},
      {"a copied key fails", copied_key_fails},
      {"a removed radio can return with a new key", removed_can_return},
      {"who may do what", who_may_do_what},
      {"a removed admin is powerless", removed_admin_is_powerless},
      {"revoke and restore emergency voice", revoke_and_restore},
      {"dates", dates},
      {"other networks and fake towers", other_networks_and_fake_towers},
      {"order and repeats of notices don't matter", order_and_repeats_dont_matter},
      {"a full store", full_store},
      {"request limits", request_limits},
      {"replay and reuse", replay_and_reuse},
      {"damaged messages", damaged_messages}};
  for (auto& t : tests) {
    int before = failures;
    t.run();
    std::printf("%s  %s\n", failures == before ? "ok  " : "FAIL", t.name);
  }
  std::printf("%d checks, %d failed\n", checks, failures);
  return failures ? 1 : 0;
}
