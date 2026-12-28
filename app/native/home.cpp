// The phone's own radio program, for a phone that uses a home radio over WiFi (core/include/hopcell/home.h). The app
// calls these functions directly, from app/lib/radio/home.dart, always from the same thread.
//
// Nothing here calls the app back. Whatever comes out waits in a list, and the app takes it after each call.
#include <chrono>
#include <cstdio>
#include <ctime>
#include <deque>
#include <memory>
#include <string>

#ifdef _WIN32
#include <io.h>
#define API extern "C" __declspec(dllexport)
#else
#include <unistd.h>
#define API extern "C" __attribute__((visibility("default")))
#endif

#include "hopcell/home.h"

using namespace hopcell;

namespace {

// Each saved thing is a file in the app's own folder, which other apps can't open. A new version is written beside the
// old one and then takes its place, so an empty battery never leaves half of one.
class Files : public Storage {
 public:
  explicit Files(std::string dir) : dir_(std::move(dir)) {}
  std::optional<Bytes> get(const char* name) override {
    std::FILE* f = std::fopen(path(name).c_str(), "rb");
    if (!f) return std::nullopt;
    Bytes b;
    uint8_t part[4096];
    for (size_t n; (n = std::fread(part, 1, sizeof(part), f)) > 0;) b.insert(b.end(), part, part + n);
    const bool good = !std::ferror(f);
    std::fclose(f);
    if (!good) bad_ = true;  // never the same as "nothing saved": that would make a new key
    return b;
  }
  bool put(const char* name, const Bytes& value) override {
    if (bad_) return false;
    const std::string to = path(name), fresh = to + ".new";
    std::FILE* f = std::fopen(fresh.c_str(), "wb");
    if (!f) return false;
    bool good = value.empty() || std::fwrite(value.data(), 1, value.size(), f) == value.size();
    good = std::fflush(f) == 0 && good;
#ifdef _WIN32
    good = _commit(_fileno(f)) == 0 && good;
#else
    good = fsync(fileno(f)) == 0 && good;
#endif
    good = std::fclose(f) == 0 && good;
#ifdef _WIN32
    if (good) std::remove(to.c_str());  // Windows doesn't replace. Only the tests run there
#endif
    return good && std::rename(fresh.c_str(), to.c_str()) == 0;
  }

 private:
  std::string path(const char* name) const { return dir_ + "/" + name; }
  std::string dir_;
  bool bad_ = false;
};

// Seconds that also count while the phone sleeps.
uint64_t clock_now() {
#ifdef CLOCK_BOOTTIME
  timespec t{};
  if (clock_gettime(CLOCK_BOOTTIME, &t) == 0) return uint64_t(t.tv_sec);
#endif
  return uint64_t(std::chrono::duration_cast<std::chrono::seconds>(std::chrono::steady_clock::now().time_since_epoch()).count());
}

struct Home {
  Home(const char* dir, uint32_t version) : files(dir), guest(files, version, {}), began(clock_now()) {}
  Files files;
  HomeGuest guest;
  std::deque<std::pair<int, Bytes>> out;
  uint64_t began;
};

}  // namespace

// `dir` is a folder that exists. Null if what is saved there can't be used.
API void* hopcell_home_open(const char* dir, uint32_t version) {
  if (!crypto_init()) return nullptr;
  auto h = std::make_unique<Home>(dir, version);
  Home* raw = h.get();
  h->guest.to_app = [raw](const Bytes& b) { raw->out.emplace_back(0, b); };
  h->guest.to_radio = [raw](const Bytes& b) { raw->out.emplace_back(1, b); };
  if (!h->guest.start()) return nullptr;
  return h.release();
}
API void hopcell_home_close(void* home) { delete static_cast<Home*>(home); }

// what: 0 a frame from the app, 1 bytes from the home radio, 2 the connection to it opened, 3 it closed. Returns 0 if
// the other side isn't a home radio, so the app should hang up.
API int hopcell_home_in(void* home, int what, const uint8_t* data, int size) {
  Home& h = *static_cast<Home*>(home);
  const Bytes b(data, data + (size > 0 ? size : 0));
  switch (what) {
    case 0: h.guest.from_app(b); break;
    case 1: return h.guest.received(b);
    case 2: h.guest.opened(); break;
    case 3: h.guest.closed(); break;
    default: break;
  }
  return 1;
}

// About once a second, and whenever something came in: the phone may have slept.
API void hopcell_home_tick(void* home) {
  Home& h = *static_cast<Home*>(home);
  h.guest.tick(uint32_t(clock_now() - h.began));
}

// The next thing that came out: 0 a frame for the app, 1 bytes for the home radio, -1 nothing. `size` is how much
// room `to` has, and becomes how much was put there.
API int hopcell_home_out(void* home, uint8_t* to, int* size) {
  Home& h = *static_cast<Home*>(home);
  if (h.out.empty()) return -1;
  const auto [what, b] = std::move(h.out.front());
  h.out.pop_front();
  const size_t n = std::min(b.size(), size_t(*size));
  std::copy(b.begin(), b.begin() + std::ptrdiff_t(n), to);
  *size = int(n);
  return what;
}

// 1: the home radio answered. 2 and 3: it said no, see HomeSorry. 0: nothing yet.
API int hopcell_home_state(void* home) {
  const HomeGuest& g = static_cast<Home*>(home)->guest;
  return g.sorry() ? 1 + int(*g.sorry()) : g.welcome() ? 1 : 0;
}
