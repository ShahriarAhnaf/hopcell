#include "hopcell/mesh.h"

#include <sodium.h>

#include "node_util.h"

namespace hopcell {

// --- AES-128, for MeshCore only ---
// MeshCore's encryption is weaker than HopCell's: each block of 16 bytes is encrypted by itself and
// only 2 bytes protect against changes. It can't be made stronger without leaving MeshCore.

namespace mesh_crypto {

struct Boxes {
  uint8_t s[256], inv[256];
  Boxes() {
    uint8_t p = 1, q = 1;
    do {
      p = uint8_t(p ^ (p << 1) ^ (p & 0x80 ? 0x1b : 0));
      q = uint8_t(q ^ (q << 1));
      q = uint8_t(q ^ (q << 2));
      q = uint8_t(q ^ (q << 4));
      if (q & 0x80) q = uint8_t(q ^ 0x09);
      auto turn = [&](int n) { return uint8_t(q << n | q >> (8 - n)); };
      s[p] = uint8_t(q ^ turn(1) ^ turn(2) ^ turn(3) ^ turn(4) ^ 0x63);
    } while (p != 1);
    s[0] = 0x63;
    for (int i = 0; i < 256; i++) inv[s[i]] = uint8_t(i);
  }
};
static const Boxes& boxes() { static const Boxes b; return b; }
static uint8_t twice(uint8_t x) { return uint8_t(x << 1 ^ (x & 0x80 ? 0x1b : 0)); }
static uint8_t times(uint8_t x, int n) {
  uint8_t r = 0;
  for (; n; n >>= 1, x = twice(x)) if (n & 1) r = uint8_t(r ^ x);
  return r;
}

Arr<16> aes128(const Arr<16>& key, const Arr<16>& block, bool decrypt) {
  const Boxes& b = boxes();
  uint8_t k[176];
  std::copy(key.begin(), key.end(), k);
  uint8_t round = 1;
  for (int i = 16; i < 176; i += 4) {
    uint8_t t[4] = {k[i - 4], k[i - 3], k[i - 2], k[i - 1]};
    if (i % 16 == 0) {
      const uint8_t first = t[0];
      t[0] = uint8_t(b.s[t[1]] ^ round);
      t[1] = b.s[t[2]];
      t[2] = b.s[t[3]];
      t[3] = b.s[first];
      round = twice(round);
    }
    for (int j = 0; j < 4; j++) k[i + j] = uint8_t(k[i + j - 16] ^ t[j]);
  }
  Arr<16> x = block;
  auto add = [&](int r) { for (int i = 0; i < 16; i++) x[size_t(i)] = uint8_t(x[size_t(i)] ^ k[r * 16 + i]); };
  auto mix = [&](int m0, int m1, int m2, int m3) {
    for (size_t c = 0; c < 16; c += 4) {
      const uint8_t a[4] = {x[c], x[c + 1], x[c + 2], x[c + 3]};
      for (size_t i = 0; i < 4; i++)
        x[c + i] = uint8_t(times(a[i], m0) ^ times(a[(i + 1) % 4], m1) ^ times(a[(i + 2) % 4], m2) ^ times(a[(i + 3) % 4], m3));
    }
  };
  if (!decrypt) {
    add(0);
    for (int r = 1; r <= 10; r++) {
      Arr<16> y;
      for (size_t i = 0; i < 16; i++) y[i] = b.s[x[(i + 4 * (i % 4)) % 16]];
      x = y;
      if (r < 10) mix(2, 3, 1, 1);
      add(r);
    }
  } else {
    add(10);
    for (int r = 9; r >= 0; r--) {
      Arr<16> y;
      for (size_t i = 0; i < 16; i++) y[(i + 4 * (i % 4)) % 16] = b.inv[x[i]];
      x = y;
      add(r);
      if (r) mix(14, 11, 13, 9);
    }
  }
  return x;
}

static Arr<2> check(const Arr<32>& secret, const uint8_t* p, size_t n) {
  crypto_auth_hmacsha256_state st;
  crypto_auth_hmacsha256_init(&st, secret.data(), secret.size());
  crypto_auth_hmacsha256_update(&st, p, n);
  uint8_t out[32];
  crypto_auth_hmacsha256_final(&st, out);
  return {out[0], out[1]};
}
static Arr<16> key_of(const Arr<32>& secret) {
  Arr<16> k{};
  std::copy(secret.begin(), secret.begin() + 16, k.begin());
  return k;
}

// Call it as hopcell::lock: some compilers take std::lock otherwise.
Bytes lock(const Arr<32>& secret, const Bytes& plain) {
  Bytes out(2);
  for (size_t at = 0; at < plain.size(); at += 16) {
    Arr<16> block{};
    std::copy(plain.begin() + long(at), plain.begin() + long(std::min(plain.size(), at + 16)), block.begin());
    const auto c = aes128(key_of(secret), block, false);
    out.insert(out.end(), c.begin(), c.end());
  }
  const auto mac = check(secret, out.data() + 2, out.size() - 2);
  out[0] = mac[0];
  out[1] = mac[1];
  return out;
}

std::optional<Bytes> unlock(const Arr<32>& secret, const uint8_t* p, size_t n) {
  if (n <= 2 || (n - 2) % 16) return std::nullopt;
  const auto mac = check(secret, p + 2, n - 2);
  if (mac[0] != p[0] || mac[1] != p[1]) return std::nullopt;
  Bytes out;
  for (size_t at = 2; at < n; at += 16) {
    Arr<16> block;
    std::copy(p + at, p + at + 16, block.begin());
    const auto c = aes128(key_of(secret), block, true);
    out.insert(out.end(), c.begin(), c.end());
  }
  return out;
}

}  // namespace mesh_crypto

using namespace mesh_crypto;

constexpr uint8_t tower_mark[] = {0x48, 0x43};
enum : uint8_t { T_REQ = 0, T_RESPONSE = 1, T_TEXT = 2, T_ACK = 3, T_ADVERT = 4, T_CHANNEL = 5, T_ASK = 7, T_PATH = 8, T_TRACE = 9, T_MULTI = 10, T_CONTROL = 11 };
static constexpr size_t max_body = 184, max_path = 64;

static void le32(Bytes& b, uint32_t v) { for (int i = 0; i < 4; i++) b.push_back(uint8_t(v >> (8 * i))); }
static uint32_t le32(const uint8_t* p) { return uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24; }
static size_t path_bytes(uint8_t len) { return size_t(len & 63) * size_t((len >> 6) + 1); }
static bool good_path(uint8_t len) { return (len >> 6) != 3 && path_bytes(len) <= max_path; }
static std::string text_at(const Bytes& b, size_t at) {
  const auto end = std::find(b.begin() + long(at), b.end(), 0);
  return std::string(b.begin() + long(at), end);
}

std::optional<Mesh::Packet> Mesh::parse(const Bytes& b) {
  if (b.size() < 3 || b.size() > 255 || b[0] >> 6) return std::nullopt;  // only version 1
  Packet p;
  const int route = b[0] & 3;
  p.flood = route < 2;
  p.type = b[0] >> 2 & 15;
  size_t at = 1;
  if (route == 0 || route == 3) at += 4;  // region codes, which only matter to repeaters
  if (at >= b.size()) return std::nullopt;
  p.path_len = b[at++];
  if (!good_path(p.path_len) || at + path_bytes(p.path_len) >= b.size()) return std::nullopt;
  p.path.assign(b.begin() + long(at), b.begin() + long(at + path_bytes(p.path_len)));
  p.body.assign(b.begin() + long(at + p.path.size()), b.end());
  if (p.body.size() > max_body) return std::nullopt;
  return p;
}

Bytes Mesh::build(uint8_t type, bool flood, uint8_t path_len, const Bytes& path, const Bytes& body) {
  Bytes b{uint8_t(type << 2 | (flood ? 1 : 2)), path_len};
  b.insert(b.end(), path.begin(), path.end());
  b.insert(b.end(), body.begin(), body.end());
  return b;
}

std::optional<Arr<32>> Mesh::secret_with(const PublicKey& other) const {
  const auto x = exchange_key_of(other);
  return x ? shared_secret(exchange_key_of(key_), *x) : std::nullopt;
}

// --- Contacts ---

void Mesh::load() {
  if (const auto b = storage_.get("mesh")) {
    Reader r(*b);
    for (auto& c : channels_) { c.name = r.text(31); c.secret = r.arr<16>(); }
    while (r.ok() && !r.done() && contacts_.size() < max_contacts) {
      MeshContact c;
      c.key = r.arr<32>();
      c.name = r.text(31);
      c.type = r.u8();
      c.flags = r.u8();
      c.path_len = r.u8();
      if (c.path_len != MeshContact::no_path && !good_path(c.path_len)) return;
      c.path = r.blob(max_path);
      c.advert = r.u32();
      c.changed = r.u32();
      c.lat = int32_t(r.u32());
      c.lon = int32_t(r.u32());
      if (r.ok()) contacts_.push_back(c);
    }
  } else {
    // The channel every MeshCore radio starts with.
    channels_[0] = {"Public", {0x8b, 0x33, 0x87, 0xe9, 0xc5, 0xcd, 0xea, 0x6a, 0xc9, 0xe5, 0xed, 0xba, 0xa1, 0x15, 0xcd, 0x72}};
  }
}

void Mesh::tick(uint32_t seconds) {
  seconds_ = seconds;
  if (!save_at_ || seconds_ < save_at_) return;
  save_at_ = 0;
  Writer w;
  for (const auto& c : channels_) { w.text(c.name); w.arr(c.secret); }
  for (const auto& c : contacts_) {
    w.arr(c.key);
    w.text(c.name);
    w.u8(c.type);
    w.u8(c.flags);
    w.u8(c.path_len);
    w.blob(c.path);
    w.u32(c.advert);
    w.u32(c.changed);
    w.u32(uint32_t(c.lat));
    w.u32(uint32_t(c.lon));
  }
  storage_.put("mesh", w.out);
}

MeshContact* Mesh::find(const uint8_t* key, size_t n) {
  for (auto& c : contacts_) if (std::equal(key, key + n, c.key.begin())) return &c;
  return nullptr;
}

bool Mesh::put(const MeshContact& c) {
  if (c.key == PublicKey{} || c.key == key_.pub || c.name.size() > 31) return false;
  if (MeshContact* old = find(c.key.data(), 32)) *old = c;
  else {
    if (contacts_.size() >= max_contacts) {  // drop the one unheard for longest, but not a favourite
      const auto o = std::min_element(contacts_.begin(), contacts_.end(), [](const auto& a, const auto& b) {
        return std::make_pair(a.flags & 1, a.changed) < std::make_pair(b.flags & 1, b.changed);
      });
      if (o->flags & 1) return false;
      contacts_.erase(o);
    }
    contacts_.push_back(c);
  }
  changed();
  return true;
}

bool Mesh::remove(const PublicKey& key) {
  const auto c = std::find_if(contacts_.begin(), contacts_.end(), [&](const auto& x) { return x.key == key; });
  if (c == contacts_.end()) return false;
  contacts_.erase(c);
  changed();
  return true;
}

bool Mesh::set_channel(size_t i, const MeshChannel& c) {
  if (i >= max_channels || c.name.size() > 31) return false;
  channels_[i] = c;
  changed();
  return true;
}

// --- Sending ---

void Mesh::route(const MeshContact& c, uint8_t type, const Bytes& body) {
  if (c.path_len == MeshContact::no_path) send_(build(type, true, 0, {}, body));
  else send_(build(type, false, c.path_len, c.path, body));
}

std::optional<Mesh::Sent> Mesh::send_text(const PublicKey& to, const std::string& text, uint32_t stamp, uint8_t attempt) {
  const MeshContact* c = find(to.data(), to.size());
  return c ? send_text(*c, text, stamp, attempt) : std::nullopt;
}

std::optional<Mesh::Sent> Mesh::send_text(const MeshContact& c, const std::string& text, uint32_t stamp, uint8_t attempt) {
  if (text.empty() || text.size() > max_text - (attempt > 3 ? 2 : 0)) return std::nullopt;
  const auto secret = secret_with(c.key);
  if (!secret) return std::nullopt;
  Bytes plain;
  le32(plain, stamp);
  plain.push_back(attempt & 3);
  plain.insert(plain.end(), text.begin(), text.end());
  Bytes proof = plain;
  proof.insert(proof.end(), key_.pub.begin(), key_.pub.end());
  if (attempt > 3) { plain.push_back(0); plain.push_back(attempt); }
  Bytes body{c.key[0], key_.pub[0]};
  const Bytes locked = hopcell::lock(*secret, plain);
  body.insert(body.end(), locked.begin(), locked.end());
  route(c, T_TEXT, body);
  return Sent{le32(sha256(proof).data()), c.path_len == MeshContact::no_path};
}

bool Mesh::send_channel(size_t i, const std::string& name, const std::string& text, uint32_t stamp) {
  if (i >= max_channels || channels_[i].name.empty() || text.empty()) return false;
  const std::string say = name + ": " + text;
  if (say.size() > max_text) return false;
  Arr<32> secret{};
  std::copy(channels_[i].secret.begin(), channels_[i].secret.end(), secret.begin());
  Bytes plain;
  le32(plain, stamp);
  plain.push_back(0);
  plain.insert(plain.end(), say.begin(), say.end());
  Bytes body{sha256(Bytes(channels_[i].secret.begin(), channels_[i].secret.end()))[0]};
  const Bytes locked = hopcell::lock(secret, plain);
  body.insert(body.end(), locked.begin(), locked.end());
  const Bytes p = build(T_CHANNEL, true, 0, {}, body);
  first_time(seen_, sha256(body), 256);  // don't show it to its sender when a repeater repeats it
  send_(p);
  return true;
}

Bytes Mesh::advert(const std::string& name, bool flood, int32_t lat, int32_t lon) const {
  Bytes app{uint8_t(1 | 0x80 | (lat || lon ? 0x10 : 0))};
  if (lat || lon) { le32(app, uint32_t(lat)); le32(app, uint32_t(lon)); }
  app.insert(app.end(), name.begin(), name.begin() + long(std::min<size_t>(name.size(), 32 - app.size())));
  return signed_advert(key_, now_(), app, flood);
}

Bytes Mesh::tower_advert(const SigningKey& key, const std::string& name, Time at, int32_t lat, int32_t lon) {
  Bytes app{uint8_t(2 | 0x80 | 0x20 | (lat || lon ? 0x10 : 0))};
  if (lat || lon) { le32(app, uint32_t(lat)); le32(app, uint32_t(lon)); }
  app.insert(app.end(), tower_mark, tower_mark + 2);  // a field that MeshCore leaves free
  app.insert(app.end(), name.begin(), name.begin() + long(std::min<size_t>(name.size(), 32 - app.size())));
  return signed_advert(key, at, app, true);
}

Bytes Mesh::signed_advert(const SigningKey& key, Time at, const Bytes& app, bool flood) {
  Bytes body(key.pub.begin(), key.pub.end());
  le32(body, at);
  Bytes signing = body;
  signing.insert(signing.end(), app.begin(), app.end());
  uint8_t sig[64];
  crypto_sign_detached(sig, nullptr, signing.data(), signing.size(), key.secret.data());
  body.insert(body.end(), sig, sig + 64);
  body.insert(body.end(), app.begin(), app.end());
  return build(T_ADVERT, flood, 0, {}, body);
}

// Tells a contact how to reach this radio without flooding, usually with an answer inside.
void Mesh::send_path(const MeshContact& c, const Arr<32>& secret, const Packet& heard, uint8_t extra_type, const Bytes& extra) {
  Bytes plain{heard.path_len};
  plain.insert(plain.end(), heard.path.begin(), heard.path.end());
  if (extra.empty()) {
    plain.push_back(0xFF);
    plain.resize(plain.size() + 4);
    random_bytes(plain.data() + plain.size() - 4, 4);
  } else {
    plain.push_back(extra_type);
    plain.insert(plain.end(), extra.begin(), extra.end());
  }
  Bytes body{c.key[0], key_.pub[0]};
  const Bytes locked = hopcell::lock(secret, plain);
  body.insert(body.end(), locked.begin(), locked.end());
  if (body.size() > max_body) return;
  if (extra.empty()) route(c, T_PATH, body);
  else send_(build(T_PATH, true, 0, {}, body));
}

// --- Questions for the app's tools ---

uint32_t Mesh::next_tag() { return last_tag_ = std::max(now_(), last_tag_ + 1); }

std::optional<Mesh::Asked> Mesh::trace(uint32_t tag, uint32_t auth, uint8_t flags, const Bytes& way) {
  const int size = flags & 3;
  if (way.empty() || way.size() + 9 > max_body || way.size() % (size_t(1) << size) || (way.size() >> size) > max_path) return std::nullopt;
  Bytes body;
  le32(body, tag);
  le32(body, auth);
  body.push_back(flags);
  body.insert(body.end(), way.begin(), way.end());
  const Bytes p = build(T_TRACE, false, 0, {}, body);
  send_(p);
  return Asked{tag, false, p.size(), way.size() >> size};
}

bool Mesh::control(const Bytes& body) {
  if (body.empty() || body.size() > max_body || !(body[0] & 0x80)) return false;
  send_(build(T_CONTROL, false, 0, {}, body));
  return true;
}

std::optional<Mesh::Asked> Mesh::ask(const PublicKey& to, const Bytes& what) {
  const auto secret = secret_with(to);
  if (!secret || what.empty() || what.size() > 120) return std::nullopt;
  const MeshContact* c = find(to.data(), 32);
  MeshContact who;
  who.key = to;
  who.path_len = 0;  // a stranger must be close enough to hear this radio
  if (c) who = *c;
  stranger_.reset();
  if (!c) stranger_ = who;
  Bytes plain;
  const uint32_t tag = asked_tag_ = next_tag();
  le32(plain, tag);
  plain.insert(plain.end(), what.begin(), what.end());
  Bytes body{to[0]};
  body.insert(body.end(), key_.pub.begin(), key_.pub.end());
  const Bytes locked = hopcell::lock(*secret, plain);
  body.insert(body.end(), locked.begin(), locked.end());
  if (body.size() > max_body) return std::nullopt;
  route(who, T_ASK, body);
  const bool flood = who.path_len == MeshContact::no_path;
  return Asked{tag, flood, body.size() + 2 + (flood ? 0 : who.path.size()), flood ? 0u : size_t(who.path_len & 63)};
}

std::optional<Mesh::Asked> Mesh::find_ways(const PublicKey& to) {
  const auto secret = secret_with(to);
  if (!secret || !find(to.data(), 32)) return std::nullopt;
  Bytes plain;
  const uint32_t tag = ways_tag_ = next_tag();
  le32(plain, tag);
  plain.insert(plain.end(), {3, 0xFE, 0, 0, 0});  // MeshCore's question about its battery. Only the way matters
  plain.resize(plain.size() + 4);
  random_bytes(plain.data() + plain.size() - 4, 4);
  Bytes body{to[0], key_.pub[0]};
  const Bytes locked = hopcell::lock(*secret, plain);
  body.insert(body.end(), locked.begin(), locked.end());
  send_(build(T_REQ, true, 0, {}, body));
  return Asked{tag, true, body.size() + 2, 0};
}

std::optional<uint8_t> Mesh::text_for(const Bytes& packet) {
  const auto p = parse(packet);
  if (!p || p->type != T_TEXT || p->body.size() < 20) return std::nullopt;
  return p->body[0];
}
bool Mesh::same_text(const Bytes& a, const Bytes& b) {
  const auto x = parse(a), y = parse(b);
  return x && y && x->type == y->type && x->body == y->body;
}

// --- Receiving ---

bool Mesh::learn(const Bytes& packet) {
  const auto p = parse(packet);
  if (!p || p->type != T_ADVERT || p->body.size() < 32) return false;
  on_advert(p->body);
  return find(p->body.data(), 32) != nullptr;
}

void Mesh::on_advert(const Bytes& body) {
  if (body.size() < 102) return;
  MeshContact c;
  std::copy(body.begin(), body.begin() + 32, c.key.begin());
  if (c.key == key_.pub) return;
  Bytes signing(body.begin(), body.begin() + 36);
  signing.insert(signing.end(), body.begin() + 100, body.begin() + long(std::min<size_t>(body.size(), 132)));
  if (crypto_sign_verify_detached(body.data() + 36, signing.data(), signing.size(), c.key.data()) != 0) return;
  const uint32_t stamp = le32(body.data() + 32);
  const uint8_t flags = body[100];
  size_t at = 101;
  const MeshContact* old = find(c.key.data(), 32);
  if (old) {
    if (stamp <= old->advert) return;
    c = *old;
  }
  if (flags & 0x10) {
    if (body.size() < at + 8) return;
    c.lat = int32_t(le32(body.data() + at));
    c.lon = int32_t(le32(body.data() + at + 4));
    at += 8;
  }
  c.flags &= uint8_t(~MeshContact::halow);
  if (flags & 0x20) {
    if ((flags & 15) == 2 && body.size() >= at + 2 && std::equal(tower_mark, tower_mark + 2, body.begin() + long(at))) c.flags |= MeshContact::halow;
    at += 2;
  }
  if (flags & 0x40) at += 2;
  if (!(flags & 0x80) || at >= body.size()) return;  // no name
  c.name = std::string(body.begin() + long(at), body.begin() + long(std::min<size_t>(body.size(), 132)));
  c.name = c.name.substr(0, std::min<size_t>(31, c.name.find('\0')));
  if (c.name.empty()) return;
  c.type = flags & 15;
  c.advert = stamp;
  c.changed = now_();
  const bool is_new = !old;
  if (put(c) && on_contact) on_contact(c, is_new);
}

std::optional<Mesh::Sender> Mesh::sender_of(const Bytes& raw) {
  const auto p = parse(raw);
  if (!p) return std::nullopt;
  if (p->flood && !p->path.empty()) {
    // Each repeater adds the start of its key: 1, 2 or 3 bytes. The last one is who we heard.
    return Sender{p->path[p->path.size() - size_t(p->path_len >> 6) - 1], "", true};
  }
  const Bytes& b = p->body;
  if (p->flood && p->type == T_ADVERT && b.size() >= 102) {
    size_t at = 101;
    if (b[100] & 0x10) at += 8;
    if (b[100] & 0x20) at += 2;
    if (b[100] & 0x40) at += 2;
    Sender s{b[0], "", (b[100] & 0x0F) == 2};
    if (b[100] & 0x80 && at < b.size()) s.name = std::string(b.begin() + long(at), b.begin() + long(std::min(b.size(), at + 31)));
    s.name = s.name.substr(0, s.name.find('\0'));
    return s;
  }
  if (p->type == T_CONTROL && p->path.empty() && b.size() >= 14 && b[0] >> 4 == 9) return Sender{b[6], "", (b[0] & 0x0F) == 2};
  return std::nullopt;
}
Bytes Mesh::who_is_near(uint32_t tag) {
  Bytes b{T_CONTROL << 2 | 2, 0, 0x80, 1 << 2};  // straight to whoever hears it; repeaters only
  for (int i = 0; i < 4; i++) b.push_back(uint8_t(tag >> (8 * i)));
  return b;
}

void Mesh::receive(const Bytes& raw, int snr) {
  const auto p = parse(raw);
  if (!p) return;
  const Heard heard{snr, p->flood ? p->path_len : uint8_t(0xFF)};
  const Bytes& b = p->body;
  // This radio can hear a trace on its way. Only one that has come to its end counts.
  if (p->type == T_TRACE && (p->flood || b.size() < 10 || size_t(p->path_len) << (b[8] & 3) < b.size() - 9)) return;
  // A packet arrives once for each repeater in range.
  if (!first_time(seen_, sha256(b), 256)) return;
  switch (p->type) {
    case T_ACK: if (b.size() >= 4 && on_ack) on_ack(le32(b.data())); return;
    case T_MULTI: if (b.size() >= 5 && (b[0] & 15) == T_ACK && on_ack) on_ack(le32(b.data() + 1)); return;
    case T_ADVERT: on_advert(b); return;
    case T_CHANNEL: {
      if (b.size() < 4) return;
      for (size_t i = 0; i < max_channels; i++) {
        const auto& c = channels_[i];
        if (c.name.empty() || sha256(Bytes(c.secret.begin(), c.secret.end()))[0] != b[0]) continue;
        Arr<32> secret{};
        std::copy(c.secret.begin(), c.secret.end(), secret.begin());
        const auto plain = unlock(secret, b.data() + 1, b.size() - 1);
        if (!plain || (*plain)[4] >> 2) continue;
        if (on_channel) on_channel(i, le32(plain->data()), text_at(*plain, 5), heard);
        return;
      }
      return;
    }
    case T_TRACE: if (on_trace) on_trace(b, p->path, snr); return;
    case T_CONTROL: if (!p->flood && p->path.empty() && !b.empty() && b[0] & 0x80 && on_control) on_control(b, p->path_len, snr); return;
    case T_TEXT: case T_PATH: case T_RESPONSE: {
      if (b.size() < 20 || b[0] != key_.pub[0]) return;
      for (auto& c : contacts_) {
        if (c.key[0] != b[1]) continue;
        const auto secret = secret_with(c.key);
        const auto plain = secret ? unlock(*secret, b.data() + 2, b.size() - 2) : std::nullopt;
        if (plain && on_private(*p, c, *plain, *secret, heard)) return;
      }
      if (p->type != T_TEXT && stranger_ && stranger_->key[0] == b[1]) {
        const auto secret = secret_with(stranger_->key);
        const auto plain = secret ? unlock(*secret, b.data() + 2, b.size() - 2) : std::nullopt;
        if (plain) { on_private(*p, *stranger_, *plain, *secret, heard); return; }
      }
      if (!others) return;
      for (MeshContact& c : others(b[1])) {
        if (find(c.key.data(), 32)) continue;  // tried above
        const auto secret = secret_with(c.key);
        const auto plain = secret ? unlock(*secret, b.data() + 2, b.size() - 2) : std::nullopt;
        if (!plain) continue;
        MeshContact* from = &c;
        if (p->type == T_TEXT && !((*plain)[4] >> 2) && put(c)) {
          from = find(c.key.data(), 32);
          if (on_contact) on_contact(*from, true);
        }
        on_private(*p, *from, *plain, *secret, heard);
        return;
      }
      return;
    }
    default: return;
  }
}

bool Mesh::on_private(const Packet& p, MeshContact& from, const Bytes& plain, const Arr<32>& secret, Heard heard) {
  const auto answer = [&](const uint8_t* at, size_t n) {
    if (n <= 4 || !asked_tag_ || le32(at) != asked_tag_) return;
    asked_tag_ = 0;
    if (on_answer) on_answer(le32(at), Bytes(at + 4, at + n));
  };
  if (p.type == T_RESPONSE) { answer(plain.data(), plain.size()); return true; }
  if (p.type == T_PATH) {
    const uint8_t len = plain[0];
    if (!good_path(len) || 2 + path_bytes(len) > plain.size()) return true;
    const size_t at = 1 + path_bytes(len);
    const bool response = (plain[at] & 15) == T_RESPONSE && plain.size() > at + 5;
    if (response && ways_tag_ && le32(plain.data() + at + 1) == ways_tag_) {
      ways_tag_ = 0;
      if (on_ways) on_ways(from.key, len, Bytes(plain.begin() + 1, plain.begin() + long(at)), p.path_len, p.path);
      return true;
    }
    if (response) answer(plain.data() + at + 1, plain.size() - at - 1);
    from.path_len = len;
    from.path.assign(plain.begin() + 1, plain.begin() + long(at));
    from.changed = now_();
    changed();
    const MeshContact c = from;
    if ((plain[at] & 15) == T_ACK && plain.size() >= at + 5 && on_ack) on_ack(le32(plain.data() + at + 1));
    if (p.flood) send_path(c, secret, p, 0, {});
    if (on_contact && find(c.key.data(), 32)) on_contact(c, false);
    return true;
  }
  if (plain[4] >> 2) return true;  // commands, and messages from rooms: not supported
  const std::string text = text_at(plain, 5);
  const uint32_t stamp = le32(plain.data());
  from.changed = now_();
  const MeshContact c = from;
  Bytes proof(plain.begin(), plain.begin() + long(5 + text.size()));
  proof.insert(proof.end(), c.key.begin(), c.key.end());
  const auto h = sha256(proof);
  Bytes ack(h.begin(), h.begin() + 4);
  ack.push_back(plain.size() > 6 + text.size() ? plain[6 + text.size()] : 0);
  ack.push_back(0);
  random_bytes(&ack.back(), 1);
  if (p.flood) send_path(c, secret, p, T_ACK, ack);
  else route(c, T_ACK, ack);
  // A second try has another number, so the message itself is compared too.
  Bytes same(c.key.begin(), c.key.end());
  le32(same, stamp);
  same.insert(same.end(), text.begin(), text.end());
  if (!text.empty() && first_time(shown_, sha256(same), 64) && on_text) on_text(c, stamp, text, heard);
  return true;
}

}  // namespace hopcell
