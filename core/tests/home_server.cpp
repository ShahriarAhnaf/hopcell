// A home radio on this computer's own network, with a pretend tower behind it, to try the app on a phone or in a
// simulator: connect it to this computer's address, port 5001. For tests only, and not for Windows.
//
// Whoever asks for a key gets one after 5 seconds. "Ben", outside the house, answers every text.
#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cerrno>
#include <csignal>
#include <ctime>
#include <sstream>

#define PRETEND_TODAY Time(std::time(nullptr))
#include "pretend.h"

#include "hopcell/home.h"

static bool stay(int s) { return fcntl(s, F_SETFL, fcntl(s, F_GETFL) | O_NONBLOCK) == 0; }

int main() {
  if (!crypto_init()) return 1;
  std::signal(SIGPIPE, SIG_IGN);
  std::setvbuf(stdout, nullptr, _IOLBF, 0);
  Town t({"Ana", "Ben"});
  TowerNode& tower = *t.w.tower;
  // The phone has the real time.
  t.w.clocks();
  Handset own(t.people["Ana"].flash, t["Ana"], esp32s3_board, t.says("Ana").print());
  own.start();
  own.lora_works = [] { return true; };
  Household house(t.people["Ana"].flash, t["Ana"], own, t.says("Ana").print());
  house.rssi = [] { return -71; };
  house.lora_send = [](const Bytes& b) { std::printf("LORA %zu bytes\n", b.size()); return true; };
  t["Ben"].on_incoming = [&](const Incoming& i) {
    std::printf("BEN GOT %s %zu from %s: %s\n", i.kind == Kind::voice ? "voice" : i.kind == Kind::file ? "file" : "text", i.sound.size(), i.from.name.c_str(), i.text.c_str());
    if (i.kind == Kind::text && i.where.empty()) t["Ben"].command("text " + i.from.name + ": You said: " + i.text);
  };

  const int listener = socket(AF_INET, SOCK_STREAM, 0), yes = 1;
  setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
  sockaddr_in a = {};
  a.sin_family = AF_INET;
  a.sin_port = htons(5001);
  a.sin_addr.s_addr = htonl(INADDR_ANY);
  if (bind(listener, reinterpret_cast<sockaddr*>(&a), sizeof(a)) != 0 || listen(listener, 8) != 0 || !stay(listener)) { std::perror("port 5001"); return 1; }
  int sockets[Household::max_people];
  std::fill(std::begin(sockets), std::end(sockets), -1);
  const auto hang_up = [&](size_t i) { if (sockets[i] >= 0) ::close(sockets[i]); sockets[i] = -1; };
  house.hang_up = hang_up;
  house.send = [&](size_t i, const Bytes& b) {
    // A computer has room enough for everything at once.
    if (sockets[i] >= 0 && ::send(sockets[i], b.data(), b.size(), 0) != ssize_t(b.size())) std::printf("NOT SENT\n");
  };

  const auto start = std::chrono::steady_clock::now();
  const uint32_t began = t.w.air.seconds;
  std::map<std::string, uint32_t> asked;
  std::printf("READY\n");
  for (uint32_t last = 0;;) {
    usleep(20000);
    if (const int s = accept(listener, nullptr, nullptr); s >= 0) {
      const auto place = std::find(std::begin(sockets), std::end(sockets), -1);
      if (place == std::end(sockets) || !stay(s)) { ::close(s); continue; }
      *place = s;
      house.opened(size_t(place - sockets));
      std::printf("OPENED\n");
    }
    for (size_t i = 0; i < Household::max_people; i++) {
      uint8_t b[4096];
      while (sockets[i] >= 0) {
        const ssize_t n = recv(sockets[i], b, sizeof(b), 0);
        if (n > 0) { house.received(i, Bytes(b, b + n)); continue; }
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
        hang_up(i);
        house.closed(i);
        std::printf("CLOSED\n");
      }
    }
    // The same second again, so that what came in goes on at once.
    const uint32_t now = began + uint32_t(std::chrono::duration_cast<std::chrono::seconds>(std::chrono::steady_clock::now() - start).count());
    if (now <= last) t.w.air.seconds--;
    t.w.air.run(1);
    if (now <= last) continue;
    last = now;
    own.tick(now);
    house.tick(now);
    t.w.tower_says.all.clear();
    tower.command("requests");
    for (const std::string& line : t.w.tower_says.all) {
      // ABCD-EFGH  key <key>  tag <tag>  "name"  "note"
      std::istringstream words(line);
      std::string code, key, tag, skip;
      words >> code >> skip >> key >> skip >> tag;
      const auto k = from_hex(key), h = from_hex(tag);
      if (!k || k->size() != 32 || !h || h->size() != 16) continue;
      if (!asked.count(key)) { asked[key] = now; std::printf("ASKS %s\n", line.c_str()); }
      if (now - asked[key] < 5) continue;
      PublicKey who{};
      Id hardware{};
      std::copy(k->begin(), k->end(), who.begin());
      std::copy(h->begin(), h->end(), hardware.begin());
      std::string name = line.substr(line.find('"') + 1);
      name = name.substr(0, name.find('"'));
      const auto c = issue(t.w.owner, who, hardware, Grant{Role::client, Level::user, name, 2, 365}, tower.now());
      if (c) tower.command("approve " + to_hex(c->encode()));
    }
  }
}
