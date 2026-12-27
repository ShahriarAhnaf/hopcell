// Thin wrapper over libsodium. HopCell messages use nothing else. (MeshCore needs AES-128, which
// libsodium does not have. That is in mesh.cpp, and only MeshCore packets use it.)
#pragma once
#include <optional>
#include "hopcell/bytes.h"

namespace hopcell {

bool crypto_init();  // call once at start; false means it must not be used

struct SigningKey {  // Ed25519
  PublicKey pub{};
  Arr<64> secret{};
  static SigningKey generate();
  static SigningKey from_seed(const Arr<32>& seed);
};

struct ExchangeKey {  // X25519, used once per join
  PublicKey pub{};
  Arr<32> secret{};
  static ExchangeKey generate();
};

// The X25519 form of a signing key, so a message can be locked to someone who is offline.
std::optional<PublicKey> exchange_key_of(const PublicKey& signing_key);
ExchangeKey exchange_key_of(const SigningKey& key);

// `domain` keeps a signature made for one purpose from being accepted for another.
Signature sign(const SigningKey& key, const char* domain, const Bytes& body);
bool verify(const PublicKey& key, const char* domain, const Bytes& body, const Signature& sig);

Arr<32> hash(const char* domain, const Bytes& data);
Arr<32> sha256(const Bytes& data);
Arr<32> keyed_hash(const Arr<32>& key, const char* domain, const Bytes& data);
std::optional<Arr<32>> shared_secret(const ExchangeKey& mine, const PublicKey& theirs);

// ChaCha20-Poly1305. A (key, counter) pair must never be used twice.
Bytes seal(const Arr<32>& key, uint32_t counter, const Arr<32>& context, const Bytes& plain);
std::optional<Bytes> open(const Arr<32>& key, uint32_t counter, const Arr<32>& context, const Bytes& sealed);

void random_bytes(uint8_t* to, size_t n);
void wipe(void* p, size_t n);

Id permanent_id(const PublicKey& key);          // first 16 bytes of the SHA-256 of the public key
std::string request_code(const PublicKey& key);  // the 10 characters that user and admin compare

}  // namespace hopcell
