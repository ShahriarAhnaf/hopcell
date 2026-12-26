// The network owner's tool. It runs on a computer, never on a tower.
//
//   hopcell_admin new <file>
//   hopcell_admin tower  <file> <signing key> <hardware ID> <name>
//   hopcell_admin key    <file> <signing key> <tag> <level> <name>
//   hopcell_admin notice <file> remove|ban|unban|revoke|restore <signing key> <tag> [reason]
//   hopcell_admin update <file> <program.bin> <version> <new file.hop>
//
// The file holds the owner's secret key. Anyone who has it owns the network. Keep it offline, and
// keep a copy somewhere safe: it can't be replaced.
#include <cstdio>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iostream>

#include "hopcell/node.h"

using namespace hopcell;

static int fail(const std::string& why) {
  std::cerr << why << "\n";
  return 1;
}

template <size_t N> static bool parse(const std::string& s, Arr<N>& to) {
  const auto b = from_hex(s);
  if (!b || b->size() != N) return false;
  std::copy(b->begin(), b->end(), to.begin());
  return true;
}

struct Network { Issuer owner; HardwareSecret secret{}; };

static bool load(const std::string& path, Network& n) {
  std::ifstream f(path);
  std::string title, key, secret;
  if (!(f >> title >> key >> secret) || title != "winternet-owner-1") return false;
  if (!parse(key, n.owner.key.secret) || !parse(secret, n.secret)) return false;
  std::copy(n.owner.key.secret.begin() + 32, n.owner.key.secret.end(), n.owner.key.pub.begin());
  n.owner.owner = n.owner.key.pub;
  return true;
}

int main(int argc, char** argv) {
  if (!crypto_init()) return fail("Cryptography failed to start.");
  const std::vector<std::string> a(argv + 1, argv + argc);
  if (a.size() < 2) return fail("Use: hopcell_admin new|tower|key|notice|update <file> ...");
  const Time now = Time(std::time(nullptr));

  if (a[0] == "new") {
    if (std::filesystem::exists(a[1])) return fail("That file already exists. Nothing was changed.");
    const SigningKey k = SigningKey::generate();
    HardwareSecret s{};
    random_bytes(s.data(), s.size());
    std::ofstream f(a[1]);
    std::error_code ignored;
    std::filesystem::permissions(a[1], std::filesystem::perms::owner_read | std::filesystem::perms::owner_write, ignored);
    f << "winternet-owner-1\n" << to_hex(k.secret.data(), k.secret.size()) << "\n" << to_hex(s.data(), s.size()) << "\n";
    f.close();
    if (!f) return fail("Could not write the file.");
    std::cout << "On each radio, type:\nowner " << to_hex(k.pub.data(), k.pub.size()) << "\n";
    return 0;
  }

  Network n;
  if (!load(a[1], n)) return fail("Could not read the owner file.");
  PublicKey key{};
  if (a[0] == "tower" && a.size() == 5) {
    HardwareId hw{};
    if (!parse(a[2], key) || !parse(a[3], hw)) return fail("The signing key or hardware ID is wrong.");
    const auto c = issue(n.owner, key, hardware_tag(n.secret, hw), Grant{Role::tower, Level::none, a[4], 0, 365}, now);
    if (!c) return fail("Not made. A name is 1 to 24 characters.");
    std::cout << "setup " << to_hex(n.owner.owner.data(), 32) << " " << to_hex(n.secret.data(), 32) << " " << to_hex(c->encode()) << "\n";
    return 0;
  }
  Id tag{};
  if (a[0] == "key" && a.size() == 6) {
    static const char* const levels[] = {"", "user", "announcer", "broadcaster", "operator", "admin"};
    int level = 0;
    for (int i = 1; i <= 5; i++) if (a[4] == levels[i]) level = i;
    if (!parse(a[2], key) || !parse(a[3], tag)) return fail("The signing key or tag is wrong.");
    if (!level) return fail("The level is user, announcer, broadcaster, operator or admin.");
    std::cerr << "Check with the person: their code must be " << request_code(key) << "\n";
    const auto c = issue(n.owner, key, tag, Grant{Role::client, Level(level), a[5], 0, 365}, now);
    if (!c) return fail("Not made. A name is 1 to 24 characters.");
    std::cout << "approve " << to_hex(c->encode()) << "\n";
    return 0;
  }
  if (a[0] == "update" && a.size() == 5) {
    const long version = std::strtol(a[3].c_str(), nullptr, 10);
    std::ifstream in(a[2], std::ios::binary);
    const Bytes program((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    if (program.empty() || version <= 0) return fail("The program can't be read, or the version is wrong.");
    if (std::filesystem::exists(a[4])) return fail("That file already exists. Nothing was changed.");
    const Bytes head = Release::make(n.owner.key, uint32_t(version), program).encode();
    std::ofstream out(a[4], std::ios::binary);
    out.write(reinterpret_cast<const char*>(head.data()), std::streamsize(head.size()));
    out.write(reinterpret_cast<const char*>(program.data()), std::streamsize(program.size()));
    out.close();
    if (!out) return fail("Could not write the file.");
    std::cout << "Send " << a[4] << " to one radio with the app. It spreads from there.\n";
    return 0;
  }
  if (a[0] == "notice" && (a.size() == 5 || a.size() == 6)) {
    static const char* const actions[] = {"", "remove", "ban", "unban", "revoke", "restore"};
    int action = 0;
    for (int i = 1; i <= 5; i++) if (a[2] == actions[i]) action = i;
    if (!action) return fail("The action is remove, ban, unban, revoke or restore.");
    if (!parse(a[3], key) || !parse(a[4], tag)) return fail("The signing key or tag is wrong.");
    const auto made = make_notice(n.owner, Action(action), permanent_id(key), tag, a.size() == 6 ? a[5] : "", 1, now);
    if (!made) return fail("Not made. A reason is at most 60 characters.");
    std::cout << "notice " << to_hex(made->encode()) << "\n";
    return 0;
  }
  return fail("Wrong number of values. See the top of tools/admin.cpp.");
}
