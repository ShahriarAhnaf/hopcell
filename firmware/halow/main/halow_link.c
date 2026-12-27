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
static uint8_t ap_mac[6], sta_mac[6];
static bool running, is_tower, has_uplink, initialised;
static halow_receive_fn on_receive;

static void received(struct mmpkt* packet, const struct mmwlan_rx_metadata* meta, void* arg) {
  (void)arg;
  struct mmpktview* view = mmpkt_open(packet);
  const uint8_t* p = mmpkt_get_data_start(view);
  const size_t n = mmpkt_get_data_length(view);
  if (n > HEADER && n <= HEADER + MAX_DATA && p[12] == (ETHERTYPE >> 8) && p[13] == (ETHERTYPE & 0xff))
    on_receive(is_tower && meta->vif == MMWLAN_VIF_STA, p + 6, p + HEADER, n - HEADER);
  mmpkt_close(&view);
  mmpkt_release(packet);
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

bool halow_running(void) { return running; }
void halow_address(uint8_t mac[6]) { memcpy(mac, ap_mac, 6); }

void halow_stop(void) {
  if (!running) return;
  running = false;
  if (!is_tower || has_uplink) mmwlan_sta_disable();
  if (is_tower) mmwlan_ap_disable();
  mmwlan_shutdown();
}

static bool join(const uint8_t* bssid) {
  struct mmwlan_sta_args sta = MMWLAN_STA_ARGS_INIT;
  memcpy(sta.ssid, ssid, sizeof(ssid) - 1);
  sta.ssid_len = sizeof(ssid) - 1;
  memcpy(sta.passphrase, passphrase, sizeof(passphrase));
  sta.security_type = MMWLAN_SAE;
  if (bssid) memcpy(sta.bssid, bssid, 6);
  return ok(mmwlan_get_vif_mac_addr(MMWLAN_VIF_STA, sta_mac), "Address") && ok(mmwlan_sta_enable(&sta, sta_status), "Joining");
}

static uint16_t tower_class;
static int module_state;
int halow_module(void) { return module_state; }
static bool prepare(const struct halow_settings* s) {
  const struct halow_channel* channels = s->channels;
  const size_t count = s->count;
  if (count == 0 || count > MAX_CHANNELS) return false;
  tower_class = 0;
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
                                           .max_tx_eirp_dbm = (int8_t)s->max_dbm};
    if (channels[i].number == s->tower_channel) tower_class = (uint16_t)global;
  }
  list.num_channels = count;
  on_receive = s->receive;
  is_tower = s->tower;
  has_uplink = s->tower && s->uplink;

  if (!initialised) {
    mmhal_init();
    mmwlan_init();
    initialised = true;
  }
  struct mmwlan_boot_args boot = MMWLAN_BOOT_ARGS_INIT;
  if (!ok(mmwlan_set_channel_list(&list), "Setting the channels")) return false;
  module_state = ok(mmwlan_boot(&boot), "Starting the HaLow module") ? 1 : -1;
  if (module_state < 0 || !ok(mmwlan_set_power_save_mode(MMWLAN_PS_DISABLED), "Power setting") ||
      !ok(mmwlan_register_rx_pkt_ext_cb(MMWLAN_VIF_UNSPECIFIED, received, NULL), "Receiver"))
    return false;
  return true;
}

static volatile bool scanning, scan_alone, scan_all;
static halow_found_fn on_found;
static void scan_result(const struct mmwlan_scan_result* r, void* arg) {
  (void)arg;
  const bool ours = r->ssid_len == sizeof(ssid) - 1 && !memcmp(r->ssid, ssid, r->ssid_len);
  if (!ours && !scan_all) return;
  const struct halow_network n = {r->bssid, r->rssi, r->noise_dbm, r->channel_freq_hz / 1000, r->op_bw_mhz ? r->op_bw_mhz : r->bw_mhz, ours, r->ies, r->ies_len};
  on_found(&n);
}
static void scan_complete(enum mmwlan_scan_state state, void* arg) {
  (void)state; (void)arg;
  scanning = false;
}
static bool ask_scan(void) {
  struct mmwlan_scan_req q = MMWLAN_SCAN_REQ_INIT;
  q.scan_rx_cb = scan_result;
  q.scan_complete_cb = scan_complete;
  if (!scan_all) {
    memcpy(q.args.ssid, ssid, sizeof(ssid) - 1);
    q.args.ssid_len = sizeof(ssid) - 1;
  }
  scanning = true;
  if (mmwlan_scan_request(&q) == MMWLAN_SUCCESS) return true;
  scanning = false;
  return false;
}
bool halow_scan(const struct halow_settings* s, halow_found_fn found, bool all) {
  if (scanning) return true;
  scan_all = all;
  on_found = found;
  if (running && ask_scan()) return true;
  halow_stop();
  scan_alone = true;
  if (prepare(s) && ask_scan()) return true;
  mmwlan_shutdown();
  scan_alone = false;
  return false;
}
bool halow_scanning(void) {
  if (scanning) return true;
  if (scan_alone) { scan_alone = false; mmwlan_shutdown(); }
  return false;
}
int halow_rssi(void) {
  if (!running || (is_tower && !has_uplink)) return 0;
  const int32_t r = mmwlan_get_rssi();
  return r < -127 || r > 0 ? 0 : (int)r;
}

// Only with the answer to a scan. In every beacon it would fill a tenth of the slowest channel.
static uint8_t shout[2][255], shout_sizes[2];
static void apply_shout(void) {
  mmwlan_clear_vendor_ies(MMWLAN_VENDOR_IE_MGMT_ALL);
  for (int i = 0; i < 2; i++) {
    if (!shout_sizes[i]) continue;
    const struct mmwlan_vendor_ie e = {.data = shout[i], .data_len = shout_sizes[i], .mgmt_type_mask = MMWLAN_VENDOR_IE_MGMT_PROBE_RESP};
    ok(mmwlan_add_vendor_ie(&e), "Announcing this tower");
  }
}
void halow_shout(const uint8_t* const* parts, const uint8_t* sizes, size_t count) {
  for (size_t i = 0; i < 2; i++) {
    shout_sizes[i] = i < count ? sizes[i] : 0;
    if (shout_sizes[i]) memcpy(shout[i], parts[i], sizes[i]);
  }
  if (running && is_tower) apply_shout();
}

bool halow_start(const struct halow_settings* s) {
  if (running) return true;
  if (halow_scanning() || !prepare(s)) return false;

  if (is_tower) {
#if CONFIG_HALOW_AP_MODE
    if (!tower_class) return false;
    struct mmwlan_ap_args ap = MMWLAN_AP_ARGS_INIT;
    memcpy(ap.ssid, ssid, sizeof(ssid) - 1);
    ap.ssid_len = sizeof(ssid) - 1;
    memcpy(ap.passphrase, passphrase, sizeof(passphrase));
    ap.security_type = MMWLAN_SAE;
    ap.op_class = tower_class;
    ap.s1g_chan_num = s->tower_channel;
    ap.max_stas = MMWLAN_AP_MAX_STAS_LIMIT;
    if (!ok(mmwlan_ap_enable(&ap), "Tower") || !ok(mmwlan_get_vif_mac_addr(MMWLAN_VIF_AP, ap_mac), "Address")) return false;
    apply_shout();
    // Both towers must be on the same channel. If the other one is missing, this one still works.
    if (has_uplink && !join(s->uplink)) has_uplink = false;
#else
    return false;
#endif
  } else if (!join(s->uplink)) {
    return false;
  }
  running = true;
  return true;
}

bool halow_send(bool via_uplink, const uint8_t to[6], const uint8_t* data, size_t size) {
  if (!running || (is_tower && via_uplink && !has_uplink) || size == 0 || size > MAX_DATA) return false;
  if (mmwlan_tx_wait_until_ready(200) != MMWLAN_SUCCESS) return false;
  struct mmpkt* packet = mmwlan_alloc_mmpkt_for_tx(HEADER + size, MMWLAN_TX_DEFAULT_QOS_TID);
  if (!packet) return false;
  uint8_t header[HEADER];
  memcpy(header, to, 6);
  const bool ap = is_tower && !via_uplink;
  memcpy(header + 6, ap ? ap_mac : sta_mac, 6);
  header[12] = ETHERTYPE >> 8;
  header[13] = ETHERTYPE & 0xff;
  struct mmpktview* view = mmpkt_open(packet);
  mmpkt_append_data(view, header, HEADER);
  mmpkt_append_data(view, data, size);
  mmpkt_close(&view);
  struct mmwlan_tx_metadata meta = MMWLAN_TX_METADATA_INIT;
  meta.vif = ap ? MMWLAN_VIF_AP : MMWLAN_VIF_STA;
  return mmwlan_tx_pkt(packet, &meta) == MMWLAN_SUCCESS;
}
