#include "home_wifi.h"

#include <cerrno>
#include <cstring>
#include <deque>

#include "esp_attr.h"
#include "esp_event.h"
#include "esp_heap_caps.h"
#include "esp_netif.h"
#include "esp_system.h"
#include "esp_wifi.h"
#include "lwip/sockets.h"

using namespace hopcell;

static constexpr uint16_t port = 5001;             // the same in app/lib/radio/home.dart
static constexpr char question[] = "HopCell home?";  // what the app shouts to find it
static constexpr size_t max_waiting = 250;         // frames for one phone. More: its WiFi is gone, so hang up
static constexpr size_t needs_free = 60 * 1024;    // of the chip's own memory, which HaLow and Bluetooth need too

struct Phone {
  int socket = -1;
  std::deque<Bytes> out;
  size_t sent = 0;          // of the first one
  bool closing = false;
  uint32_t close_at = 0;
};
static Phone phones[Household::max_people];
static Household* home;
static esp_netif_t* net;
static int listener = -1, finder = -1;
static bool ready, running;
static volatile bool wanted, connected;
static volatile uint32_t my_ip, my_mask;
static uint32_t now_seconds, started_at, retry_at;

// If the board crashes in the first minute after its WiFi starts, it is not started again by itself. This memory
// survives a crash, but not a power cut, and then it is almost surely another number.
static constexpr uint32_t starting = 0x57494649;
RTC_NOINIT_ATTR static uint32_t mark;

// Runs on WiFi's own task: only sets what the main loop reads.
static void on_event(void*, esp_event_base_t base, int32_t id, void* data) {
  if (base == WIFI_EVENT && id == WIFI_EVENT_STA_START && wanted) esp_wifi_connect();
  if (base == WIFI_EVENT && id == WIFI_EVENT_STA_DISCONNECTED) connected = false;
  if (base == IP_EVENT && id == IP_EVENT_STA_LOST_IP) connected = false;
  if (base == IP_EVENT && id == IP_EVENT_STA_GOT_IP) {
    const auto& ip = static_cast<ip_event_got_ip_t*>(data)->ip_info;
    my_ip = ip.ip.addr;
    my_mask = ip.netmask.addr;
    connected = true;
  }
}

static bool set_up() {
  if (ready) return true;
  // The HaLow driver may have done these two already.
  esp_err_t e = esp_netif_init();
  if (e != ESP_OK && e != ESP_ERR_INVALID_STATE) return false;
  e = esp_event_loop_create_default();
  if (e != ESP_OK && e != ESP_ERR_INVALID_STATE) return false;
  if (!net) net = esp_netif_create_default_wifi_sta();
  wifi_init_config_t c = WIFI_INIT_CONFIG_DEFAULT();
  c.nvs_enable = 0;  // it keeps nothing of its own: the name and password are with the rest, behind the key lock
  if (!net || esp_wifi_init(&c) != ESP_OK) return false;
  ready = esp_wifi_set_storage(WIFI_STORAGE_RAM) == ESP_OK && esp_wifi_set_mode(WIFI_MODE_STA) == ESP_OK &&
          esp_wifi_set_country_code("CA", false) == ESP_OK &&  // Canada's channels and power, whatever the router says
          esp_event_handler_register(WIFI_EVENT, ESP_EVENT_ANY_ID, on_event, nullptr) == ESP_OK &&
          esp_event_handler_register(IP_EVENT, ESP_EVENT_ANY_ID, on_event, nullptr) == ESP_OK;
  if (!ready) esp_wifi_deinit();
  return ready;
}

static int open_socket(int type) {
  const int s = socket(AF_INET, type, 0);
  if (s < 0) return -1;
  const int yes = 1;
  setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));
  sockaddr_in a = {};
  a.sin_family = AF_INET;
  a.sin_port = htons(port);
  a.sin_addr.s_addr = htonl(INADDR_ANY);
  if (bind(s, reinterpret_cast<sockaddr*>(&a), sizeof(a)) == 0 && (type != SOCK_STREAM || listen(s, 3) == 0) && fcntl(s, F_SETFL, O_NONBLOCK) == 0) return s;
  close(s);
  return -1;
}

static void drop(size_t i, bool tell) {
  Phone& p = phones[i];
  if (p.socket >= 0) close(p.socket);
  p = {};
  if (tell) home->closed(i);
}

static void close_all() {
  for (size_t i = 0; i < Household::max_people; i++) if (phones[i].socket >= 0) drop(i, !phones[i].closing);
  if (listener >= 0) close(listener);
  if (finder >= 0) close(finder);
  listener = finder = -1;
}

// Only the house's own network. A router could be told to let the internet in; this stops that here.
static bool in_the_house(const sockaddr_in& from) { return (from.sin_addr.s_addr & my_mask) == (my_ip & my_mask); }

bool home_wifi_enough_memory() { return heap_caps_get_total_size(MALLOC_CAP_SPIRAM) > 0; }

std::string home_wifi_address() {
  if (!running || !connected) return "";
  char text[16];
  const esp_ip4_addr_t ip = {my_ip};
  return esp_ip4addr_ntoa(&ip, text, sizeof(text));
}

void home_wifi_use(Household& house) {
  home = &house;
  house.address = home_wifi_address;
  house.enough_memory = home_wifi_enough_memory;
  house.send = [](size_t i, const Bytes& b) {
    Phone& p = phones[i];
    if (p.socket < 0 || p.closing) return;
    if (p.out.size() >= max_waiting) p.out.clear(), p.closing = true, p.close_at = 0, p.sent = 0, home->closed(i);
    else p.out.push_back(b);
  };
  house.hang_up = [](size_t i) { phones[i].closing = true; phones[i].close_at = now_seconds + 2; };
}

void home_wifi_apply(const Print& print) {
  const auto& w = home->wifi();
  if (running) {
    wanted = false, connected = false, running = false;
    close_all();
    esp_wifi_stop();
    mark = 0;
  }
  if (!w.on || w.name.empty() || !home_wifi_enough_memory()) return;
  const esp_reset_reason_t why = esp_reset_reason();
  const bool crashed = mark == starting && why != ESP_RST_POWERON && why != ESP_RST_SW && why != ESP_RST_DEEPSLEEP;
  mark = 0;
  if (crashed) { print("Home WiFi stays off: the board stopped right after it was started. To try again, type: wifi on"); return; }
  if (heap_caps_get_free_size(MALLOC_CAP_INTERNAL) < needs_free) { print("Home WiFi stays off: there is too little memory left."); return; }
  if (!set_up()) { print("Home WiFi didn't start."); return; }
  wifi_config_t c = {};
  memcpy(c.sta.ssid, w.name.data(), std::min(w.name.size(), sizeof(c.sta.ssid)));
  memcpy(c.sta.password, w.password.data(), std::min(w.password.size(), sizeof(c.sta.password)));
  // Never less than the password promises: a false router with the same name and no password isn't taken.
  c.sta.threshold.authmode = w.password.empty() ? WIFI_AUTH_OPEN : WIFI_AUTH_WPA2_PSK;
  c.sta.sae_pwe_h2e = WPA3_SAE_PWE_BOTH;
  c.sta.pmf_cfg.capable = true;
  const bool good = esp_wifi_set_config(WIFI_IF_STA, &c) == ESP_OK;
  memset(&c, 0, sizeof(c));
  wanted = true;
  mark = starting;
  started_at = retry_at = now_seconds;
  running = good && esp_wifi_start() == ESP_OK;
  if (!running) { wanted = false; mark = 0; print("Home WiFi didn't start."); }
}

static void greet(const sockaddr_in& from, int s) {
  size_t i = 0;
  while (i < Household::max_people && phones[i].socket >= 0) i++;
  const int yes = 1;
  if (!in_the_house(from) || fcntl(s, F_SETFL, O_NONBLOCK) != 0) { close(s); return; }
  if (i == Household::max_people) {
    const Bytes sorry = HomeFrames::wrap(HomeStep::sorry, {uint8_t(HomeSorry::full)});
    send(s, sorry.data(), sorry.size(), 0);
    close(s);
    return;
  }
  setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &yes, sizeof(yes));
  phones[i] = {};
  phones[i].socket = s;
  home->opened(i);
}

void home_wifi_poll() {
  if (!running) return;
  if (!connected) { if (listener >= 0 || finder >= 0) close_all(); return; }
  if (listener < 0) listener = open_socket(SOCK_STREAM);
  if (finder < 0) finder = open_socket(SOCK_DGRAM);
  sockaddr_in from = {};
  socklen_t size = sizeof(from);
  if (listener >= 0)
    if (const int s = accept(listener, reinterpret_cast<sockaddr*>(&from), &size); s >= 0) greet(from, s);
  static uint8_t data[1460];
  size = sizeof(from);
  if (finder >= 0) {
    const int n = recvfrom(finder, data, sizeof(data), 0, reinterpret_cast<sockaddr*>(&from), &size);
    if (n == int(sizeof(question)) - 1 && !memcmp(data, question, size_t(n)) && in_the_house(from)) {
      const std::string me = "HopCell home|" + home->radio_name();
      sendto(finder, me.data(), me.size(), 0, reinterpret_cast<sockaddr*>(&from), size);
    }
  }
  for (size_t i = 0; i < Household::max_people; i++) {
    Phone& p = phones[i];
    // A few at a time, so one phone can't keep the board busy.
    for (int k = 0; k < 4 && p.socket >= 0 && !p.closing; k++) {
      const int n = recv(p.socket, data, sizeof(data), 0);
      if (n > 0) home->received(i, Bytes(data, data + n));
      else if (n == 0 || (errno != EAGAIN && errno != EWOULDBLOCK)) drop(i, true);
      else break;
    }
    for (int k = 0; k < 8 && p.socket >= 0 && !p.out.empty(); k++) {
      const Bytes& b = p.out.front();
      const int n = send(p.socket, b.data() + p.sent, b.size() - p.sent, 0);
      if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != ENOMEM) { drop(i, !p.closing); break; }
      if (n <= 0) break;
      p.sent += size_t(n);
      if (p.sent >= b.size()) { p.out.pop_front(); p.sent = 0; }
    }
    if (p.closing && (p.out.empty() || now_seconds >= p.close_at)) drop(i, false);
  }
}

void home_wifi_tick(uint32_t seconds) {
  now_seconds = seconds;
  if (!running) return;
  if (mark == starting && now_seconds - started_at >= 60) mark = 0;  // it runs well
  if (!connected && now_seconds - retry_at >= 15) {
    retry_at = now_seconds;
    esp_wifi_connect();
  }
}
