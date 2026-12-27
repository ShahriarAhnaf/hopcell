#include "hopcell/crypto.h"

#include <sodium.h>

namespace hopcell {
namespace {
Bytes with_domain(const char* domain, const Bytes& body) {
  Bytes b(domain, domain + std::strlen(domain) + 1);  // the zero byte ends the domain
  b.insert(b.end(), body.begin(), body.end());
  return b;
}
void nonce_for(uint32_t counter, uint8_t (&n)[crypto_aead_chacha20poly1305_ietf_NPUBBYTES]) {
  std::memset(n, 0, sizeof n);
  for (int i = 0; i < 4; i++) n[8 + i] = uint8_t(counter >> (24 - 8 * i));
}
}  // namespace

bool crypto_init() { return sodium_init() >= 0; }

SigningKey SigningKey::generate() {
  SigningKey k;
  crypto_sign_keypair(k.pub.data(), k.secret.data());
  return k;
}

SigningKey SigningKey::from_seed(const Arr<32>& seed) {
  SigningKey k;
  crypto_sign_seed_keypair(k.pub.data(), k.secret.data(), seed.data());
  return k;
}

ExchangeKey ExchangeKey::generate() {
  ExchangeKey k;
  crypto_box_keypair(k.pub.data(), k.secret.data());
  return k;
}

std::optional<PublicKey> exchange_key_of(const PublicKey& signing_key) {
  PublicKey k{};
  if (crypto_sign_ed25519_pk_to_curve25519(k.data(), signing_key.data()) != 0) return std::nullopt;
  return k;
}

ExchangeKey exchange_key_of(const SigningKey& key) {
  ExchangeKey k;
  crypto_sign_ed25519_sk_to_curve25519(k.secret.data(), key.secret.data());
  crypto_scalarmult_base(k.pub.data(), k.secret.data());
  return k;
}

Signature sign(const SigningKey& key, const char* domain, const Bytes& body) {
  Signature s{};
  Bytes m = with_domain(domain, body);
  crypto_sign_detached(s.data(), nullptr, m.data(), m.size(), key.secret.data());
  return s;
}

bool verify(const PublicKey& key, const char* domain, const Bytes& body, const Signature& sig) {
  Bytes m = with_domain(domain, body);
  return crypto_sign_verify_detached(sig.data(), m.data(), m.size(), key.data()) == 0;
}

Arr<32> hash(const char* domain, const Bytes& data) {
  Arr<32> h{};
  Bytes m = with_domain(domain, data);
  crypto_generichash(h.data(), h.size(), m.data(), m.size(), nullptr, 0);
  return h;
}

Arr<32> sha256(const Bytes& data) {
  Arr<32> h{};
  crypto_hash_sha256(h.data(), data.data(), data.size());
  return h;
}

Arr<32> keyed_hash(const Arr<32>& key, const char* domain, const Bytes& data) {
  Arr<32> h{};
  Bytes m = with_domain(domain, data);
  crypto_generichash(h.data(), h.size(), m.data(), m.size(), key.data(), key.size());
  return h;
}

std::optional<Arr<32>> shared_secret(const ExchangeKey& mine, const PublicKey& theirs) {
  Arr<32> s{};
  if (crypto_scalarmult(s.data(), mine.secret.data(), theirs.data()) != 0) return std::nullopt;
  return s;
}

Bytes seal(const Arr<32>& key, uint32_t counter, const Arr<32>& context, const Bytes& plain) {
  uint8_t n[crypto_aead_chacha20poly1305_ietf_NPUBBYTES];
  nonce_for(counter, n);
  Bytes out(plain.size() + crypto_aead_chacha20poly1305_ietf_ABYTES);
  unsigned long long len = 0;
  crypto_aead_chacha20poly1305_ietf_encrypt(out.data(), &len, plain.data(), plain.size(), context.data(),
                                            context.size(), nullptr, n, key.data());
  out.resize(size_t(len));
  return out;
}

std::optional<Bytes> open(const Arr<32>& key, uint32_t counter, const Arr<32>& context, const Bytes& sealed) {
  if (sealed.size() < crypto_aead_chacha20poly1305_ietf_ABYTES) return std::nullopt;
  uint8_t n[crypto_aead_chacha20poly1305_ietf_NPUBBYTES];
  nonce_for(counter, n);
  Bytes out(sealed.size());  // larger than needed, so data() is never null
  unsigned long long len = 0;
  if (crypto_aead_chacha20poly1305_ietf_decrypt(out.data(), &len, nullptr, sealed.data(), sealed.size(),
                                                context.data(), context.size(), n, key.data()) != 0)
    return std::nullopt;
  out.resize(size_t(len));
  return out;
}

void random_bytes(uint8_t* to, size_t n) {
  if (n) randombytes_buf(to, n);
}
void wipe(void* p, size_t n) { sodium_memzero(p, n); }

Id permanent_id(const PublicKey& key) {
  uint8_t h[crypto_hash_sha256_BYTES];
  crypto_hash_sha256(h, key.data(), key.size());
  Id id{};
  std::memcpy(id.data(), h, id.size());
  return id;
}

std::string request_code(const PublicKey& key) {
  static const char* letters = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";  // no I, L, O or U
  Arr<32> h = hash("Winternet request code", Bytes(key.begin(), key.end()));
  std::string s;
  for (int i = 0; i < 10; i++) {
    if (i == 5) s += '-';
    s += letters[h[size_t(i)] & 31];
  }
  return s;
}

}  // namespace hopcell
