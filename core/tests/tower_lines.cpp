// A tower that speaks the join over standard input and output, one hex line at a time, so that
// another program can be tested against it. For tests only: it prints its secrets.
#include <iostream>
#include <memory>
#include <string>

#include "hopcell/join.h"

using namespace hopcell;

static std::string hex(const uint8_t* p, size_t n) {
  static const char* d = "0123456789abcdef";
  std::string s;
  for (size_t i = 0; i < n; i++) { s += d[p[i] >> 4]; s += d[p[i] & 15]; }
  return s;
}
static std::string hex(const Bytes& b) { return hex(b.data(), b.size()); }
static Bytes unhex(const std::string& s) {
  Bytes b;
  for (size_t i = 0; i + 1 < s.size(); i += 2) b.push_back(uint8_t(std::stoi(s.substr(i, 2), nullptr, 16)));
  return b;
}

int main() {
  if (!crypto_init()) return 1;
  constexpr Time now = 1800000000;
  Issuer owner;
  owner.key = SigningKey::generate();
  owner.owner = owner.key.pub;
  HardwareSecret secret{};
  random_bytes(secret.data(), secret.size());
  Tower t{SigningKey::generate(), {}, secret, NoticeStore(owner.owner), {}};
  t.credential = *issue(owner, t.key.pub, hardware_tag(secret, {9, 9, 9, 9, 9, 9}), {Role::tower, Level::none, "T", 1, 365}, now);
  std::cout << hex(owner.key.secret.data(), 32) << "\n" << hex(secret.data(), 32) << "\n" << now << std::endl;

  std::unique_ptr<TowerJoin> join;
  std::string word, data;
  while (std::cin >> word >> data) {
    Bytes in = unhex(data);
    if (word == "hello") {
      join = std::make_unique<TowerJoin>(t);
      auto reply = join->on_hello(in);
      std::cout << (reply ? hex(*reply) : "none") << std::endl;
    } else if (word == "proof" && join) {
      Bytes answer;
      join->on_proof(in, now, answer);
      std::cout << (answer.empty() ? "none" : hex(answer)) << std::endl;
      if (join->session()) {
        const Session& s = *join->session();
        std::cout << hex(s.receive.data(), 32) << hex(s.send.data(), 32) << hex(s.context.data(), 32) << std::endl;
      }
    } else if (word == "notice") {
      auto n = Notice::decode(in);
      std::cout << int(n ? t.notices.apply(*n, now) : Result::malformed) << std::endl;
    } else if (word == "approve") {
      auto c = Credential::decode(in);
      std::cout << int(c ? t.requests.approve(*c, t.notices, now) : Result::malformed) << std::endl;
    }
  }
}
