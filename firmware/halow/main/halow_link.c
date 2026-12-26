#include "halow_link.h"

#include <string.h>

#include "esp_log.h"
#include "mmhal_os.h"
#include "mmhal_wlan.h"
#include "mmpkt.h"
#include "mmwlan.h"

static const char* TAG = "halow";

// Everyone knows this password. It only turns on HaLow's own encryption. Who may join is decided
// by the network key.
static const char ssid[] = "Winternet";
static const char passphrase[] = "winternet-public";

#define ETHERTYPE 0x88B5  // set aside by IEEE for local use
#define HEADER 14
#define MAX_DATA 1400
#define MAX_CHANNELS 16

static struct mmwlan_s1g_channel table[MAX_CHANNELS];
static struct mmwlan_s1g_channel_list list = {.country_code = "CA", .channels = table};
static uint8_t own_mac[6];
static bool running;
static halow_receive_fn on_receive;

static void received(uint8_t* header, unsigned header_len, uint8_t* payload, unsigned payload_len, void* arg) {
  (void)arg;
  if (header_len < HEADER || header[12] != (ETHERTYPE >> 8) || header[13] != (ETHERTYPE & 0xff)) return;
  if (payload_len == 0 || payload_len > MAX_DATA) return;
  on_receive(header + 6, payload, payload_len);
}

static void sta_status(enum mmwlan_sta_state state) {
  static const char* const names[] = {"off", "searching for a tower", "linked"};
  if ((unsigned)state < 3) ESP_LOGI(TAG, "%s", names[state]);
}

static bool ok(enum mmwlan_status s, const char* what) {
  if (s == MMWLAN_SUCCESS) return true;
  ESP_LOGE(TAG, "%s failed (%d). The radio stays off.", what, (int)s);
  return false;
}

bool halow_start(bool tower, uint8_t tower_channel, const struct halow_channel* channels, size_t count,
                 int max_dbm, halow_receive_fn receive) {
  if (count == 0 || count > MAX_CHANNELS) return false;
  uint16_t tower_class = 0;
  for (size_t i = 0; i < count; i++) {
    // Class numbers from the driver's own list for Canada.
    int16_t global, s1g;
    if (channels[i].width_mhz == 1) { global = 68; s1g = 1; }
    else if (channels[i].width_mhz == 8) { global = 71; s1g = 4; }
    else return false;
    table[i] = (struct mmwlan_s1g_channel){.centre_freq_hz = channels[i].hz,
                                           .duty_cycle_sta = 10000,
                                           .duty_cycle_ap = 10000,
                                           .global_operating_class = global,
                                           .s1g_operating_class = s1g,
                                           .s1g_chan_num = channels[i].number,
                                           .bw_mhz = channels[i].width_mhz,
                                           .max_tx_eirp_dbm = (int8_t)max_dbm};
    if (channels[i].number == tower_channel) tower_class = (uint16_t)global;
  }
  list.num_channels = count;
  on_receive = receive;

  mmhal_init();
  mmwlan_init();
  struct mmwlan_boot_args boot = MMWLAN_BOOT_ARGS_INIT;
  if (!ok(mmwlan_set_channel_list(&list), "Setting the channels") || !ok(mmwlan_boot(&boot), "Starting the HaLow module") ||
      !ok(mmwlan_set_power_save_mode(MMWLAN_PS_DISABLED), "Power setting") ||
      !ok(mmwlan_register_rx_cb(received, NULL), "Receiver"))
    return false;

  if (tower) {
#if CONFIG_HALOW_AP_MODE
    if (!tower_class) return false;
    struct mmwlan_ap_args ap = MMWLAN_AP_ARGS_INIT;
    memcpy(ap.ssid, ssid, sizeof(ssid) - 1);
    ap.ssid_len = sizeof(ssid) - 1;
    memcpy(ap.passphrase, passphrase, sizeof(passphrase));
    ap.security_type = MMWLAN_SAE;
    ap.op_class = tower_class;
    ap.s1g_chan_num = tower_channel;
    ap.client_isolation = true;  // radios only talk through the tower
    if (!ok(mmwlan_ap_enable(&ap), "Tower") || !ok(mmwlan_get_vif_mac_addr(MMWLAN_VIF_AP, own_mac), "Address")) return false;
#else
    return false;
#endif
  } else {
    struct mmwlan_sta_args sta = MMWLAN_STA_ARGS_INIT;
    memcpy(sta.ssid, ssid, sizeof(ssid) - 1);
    sta.ssid_len = sizeof(ssid) - 1;
    memcpy(sta.passphrase, passphrase, sizeof(passphrase));
    sta.security_type = MMWLAN_SAE;
    if (!ok(mmwlan_get_vif_mac_addr(MMWLAN_VIF_STA, own_mac), "Address") || !ok(mmwlan_sta_enable(&sta, sta_status), "Radio")) return false;
  }
  running = true;
  return true;
}

bool halow_send(const uint8_t to[6], const uint8_t* data, size_t size) {
  if (!running || size == 0 || size > MAX_DATA) return false;
  if (mmwlan_tx_wait_until_ready(200) != MMWLAN_SUCCESS) return false;
  struct mmpkt* packet = mmwlan_alloc_mmpkt_for_tx(HEADER + size, MMWLAN_TX_DEFAULT_QOS_TID);
  if (!packet) return false;
  uint8_t header[HEADER];
  memcpy(header, to, 6);
  memcpy(header + 6, own_mac, 6);
  header[12] = ETHERTYPE >> 8;
  header[13] = ETHERTYPE & 0xff;
  struct mmpktview* view = mmpkt_open(packet);
  mmpkt_append_data(view, header, HEADER);
  mmpkt_append_data(view, data, size);
  mmpkt_close(&view);
  struct mmwlan_tx_metadata meta = MMWLAN_TX_METADATA_INIT;
  return mmwlan_tx_pkt(packet, &meta) == MMWLAN_SUCCESS;
}
