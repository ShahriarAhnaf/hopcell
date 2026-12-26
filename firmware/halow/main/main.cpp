// Connects the tower or radio program (core/src/node.cpp) to the board: HaLow, flash and USB.
#include <cstdio>
#include <cstring>
#include <memory>

#include "bootloader_random.h"
#include "driver/uart.h"
#include "esp_mac.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "halow_link.h"
#include "hopcell/node.h"
#include "nvs.h"
#include "nvs_flash.h"

using namespace hopcell;

#ifndef CONFIG_MM_BCF_FILE
#define CONFIG_MM_BCF_FILE ""
#endif

// The build fails here for anything not certified in Canada.
static_assert(canada::radio_for_driver_file(CONFIG_MM_BCF_FILE) != nullptr,
              "NOT CERTIFIED IN CANADA: this HaLow module is not in core/include/hopcell/canada.h");
static_assert(canada::same_text(CONFIG_IDF_TARGET, "esp32s3"),
              "NOT CERTIFIED IN CANADA: this processor is not in core/include/hopcell/canada.h");
static_assert(canada::channel(CONFIG_HOPCELL_CHANNEL) != nullptr,
              "NOT CERTIFIED IN CANADA: this channel is not in core/include/hopcell/canada.h");

#ifdef CONFIG_HOPCELL_ROLE_TOWER
static constexpr bool is_tower = true;
#else
static constexpr bool is_tower = false;
#endif

class Flash : public Storage {
 public:
  explicit Flash(nvs_handle_t h) : nvs_(h) {}
  std::optional<Bytes> get(const char* name) override {
    size_t size = 0;
    esp_err_t e = nvs_get_blob(nvs_, name, nullptr, &size);
    if (e == ESP_ERR_NVS_NOT_FOUND) return std::nullopt;
    // A read error must not look like "nothing saved": that could forget a ban.
    ESP_ERROR_CHECK(e);
    Bytes b(size);
    if (size) ESP_ERROR_CHECK(nvs_get_blob(nvs_, name, b.data(), &size));
    return b;
  }
  bool put(const char* name, const Bytes& value) override {
    static const uint8_t none = 0;
    return nvs_set_blob(nvs_, name, value.empty() ? &none : value.data(), value.size()) == ESP_OK && nvs_commit(nvs_) == ESP_OK;
  }

 private:
  nvs_handle_t nvs_;
};

struct Frame { uint8_t from[6]; uint16_t size; uint8_t data[1400]; };
static QueueHandle_t inbox;

static void on_frame(const uint8_t from[6], const uint8_t* data, size_t size) {
  auto* f = static_cast<Frame*>(malloc(sizeof(Frame)));
  if (!f) return;
  if (size > sizeof(f->data)) { free(f); return; }
  memcpy(f->from, from, 6);
  f->size = uint16_t(size);
  memcpy(f->data, data, size);
  if (xQueueSend(inbox, &f, 0) != pdTRUE) free(f);
}

static void send(const Peer& to, const Bytes& packet) {
  if (to.size() == 6) halow_send(reinterpret_cast<const uint8_t*>(to.data()), packet.data(), packet.size());
}
static void print(const std::string& line) { printf("%s\n", line.c_str()); }

extern "C" void app_main() {
  // The chip only makes truly random numbers with a radio on or with this turned on. Its own radio
  // is never used, so leave this on for good: every key depends on it.
  bootloader_random_enable();
  if (!crypto_init()) { print("Cryptography failed to start."); return; }

  // If the flash is damaged, stop. Erasing it here would forget bans.
  if (nvs_flash_init() != ESP_OK) { print("The saved data can't be read. The radio stays off."); return; }
  nvs_handle_t handle;
  ESP_ERROR_CHECK(nvs_open("hopcell", NVS_READWRITE, &handle));
  static Flash flash(handle);

  HardwareId hardware{};
  ESP_ERROR_CHECK(esp_efuse_mac_get_default(hardware.data()));

  const auto& module = *canada::radio_for_driver_file(CONFIG_MM_BCF_FILE);
  std::unique_ptr<Node> node;
  if (is_tower) node = std::make_unique<TowerNode>(flash, hardware, module, send, print);
  else node = std::make_unique<RadioNode>(flash, hardware, module, Peer(6, '\xff'), send, print);

  inbox = xQueueCreate(16, sizeof(Frame*));
  ESP_ERROR_CHECK(inbox ? ESP_OK : ESP_ERR_NO_MEM);
  ESP_ERROR_CHECK(uart_driver_install(UART_NUM_0, 4096, 0, 0, nullptr, 0));

  print(is_tower ? "HopCell tower" : "HopCell radio");
  const bool ready = node->start();
  if (!ready) {
    print("Stopped. The HaLow radio is off.");
  } else if (!node->may_transmit()) {
    print(std::string("The HaLow radio is off. Read the \"IC:\" number on the HaLow module (") + module.model + ") and type: label <number>");
  } else {
    halow_channel channels[std::size(canada::channels)];
    for (size_t i = 0; i < std::size(channels); i++) {
      const auto& c = canada::channels[i];
      channels[i] = {uint32_t(c.centre_khz) * 1000, uint8_t(c.number), uint8_t(c.width_mhz)};
    }
    halow_start(is_tower, CONFIG_HOPCELL_CHANNEL, channels, std::size(channels), canada::max_power_dbm, on_frame);
  }

  std::string line;
  bool too_long = false;
  uint32_t last = UINT32_MAX;
  for (;;) {
    Frame* f = nullptr;
    if (xQueueReceive(inbox, &f, pdMS_TO_TICKS(20)) == pdTRUE) {
      node->receive(Peer(reinterpret_cast<char*>(f->from), 6), Bytes(f->data, f->data + f->size));
      free(f);
    }
    uint8_t typed[64];
    const int n = uart_read_bytes(UART_NUM_0, typed, sizeof(typed), 0);
    for (int i = 0; i < n; i++) {
      if (typed[i] == '\r' || typed[i] == '\n') {
        if (too_long) print("That line is too long.");
        else node->command(line);
        line.clear();
        too_long = false;
      } else if (line.size() < 4096) {
        line += char(typed[i]);
      } else {
        too_long = true;
      }
    }
    const uint32_t now = uint32_t(esp_timer_get_time() / 1000000);
    if (now != last) node->tick(last = now);
  }
}
