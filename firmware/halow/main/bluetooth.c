#include "bluetooth.h"

#include <string.h>

#include "esp_log.h"
#include "esp_random.h"
#include "esp_timer.h"
#include "host/ble_hs.h"
#include "host/ble_store.h"
#include "host/util/util.h"
#include "nimble/nimble_port.h"
#include "nimble/nimble_port_freertos.h"
#include "services/gap/ble_svc_gap.h"
#include "services/gatt/ble_svc_gatt.h"

void ble_store_config_init(void);

static const char* TAG = "bluetooth";
// 6e40000x-b5a3-f393-e0a9-e50e24dcca9e
#define UUID(x) BLE_UUID128_INIT(0x9e, 0xca, 0xdc, 0x24, 0x0e, 0xe5, 0xa9, 0xe0, 0x93, 0xf3, 0xa3, 0xb5, x, 0x00, 0x40, 0x6e)
static const ble_uuid128_t service = UUID(1), from_app = UUID(2), to_app = UUID(3);

static uint32_t pin;
static uint8_t address_type;
static uint16_t connection = BLE_HS_CONN_HANDLE_NONE, to_app_handle;
static bool listening, paired, told;
static bluetooth_write_fn write_fn;
static bluetooth_link_fn link_fn;

static void advertise(void);

// Each wrong guess of a code that stays the same gives away one of its 20 bits, so without a limit about 20
// tries would be enough. With 3 tries for each code and an hour between, it takes months on average.
// Phones that are already paired don't need the code, and aren't affected.
#define TRIES 3
#define CLOSED_US (3600ll * 1000000)
static bool asked;  // this phone is typing the code
static int wrong;
static int64_t closed_until;
static volatile uint32_t new_code;

static bool closed(void) { return esp_timer_get_time() < closed_until; }
static void code_result(bool good, int status) {
  if (!asked) return;
  asked = false;
  if (good) { wrong = 0; return; }
  if (status == BLE_HS_ENOTCONN || ++wrong < TRIES) return;  // it only went away
  wrong = 0;
  closed_until = esp_timer_get_time() + CLOSED_US;
  new_code = pin = 100000 + esp_random() % 900000;
}
uint32_t bluetooth_new_code(void) {
  const uint32_t c = new_code;
  if (c) new_code = 0;
  return c;
}

static void check_ready(void) {
  const bool ready = connection != BLE_HS_CONN_HANDLE_NONE && listening && paired;
  if (ready != told) link_fn(told = ready);
}

static int access(uint16_t conn, uint16_t handle, struct ble_gatt_access_ctxt* c, void* arg) {
  (void)conn; (void)handle; (void)arg;
  if (c->op != BLE_GATT_ACCESS_OP_WRITE_CHR) return 0;
  uint8_t data[512];
  uint16_t n = 0;
  if (ble_hs_mbuf_to_flat(c->om, data, sizeof(data), &n) != 0) return BLE_ATT_ERR_INVALID_ATTR_VALUE_LEN;
  // MeshCore's app can write before it listens for answers, so this counts as ready too.
  if (paired) write_fn(data, n);
  return 0;
}

static const struct ble_gatt_svc_def services[] = {
    {.type = BLE_GATT_SVC_TYPE_PRIMARY,
     .uuid = &service.u,
     .characteristics = (struct ble_gatt_chr_def[]){
         {.uuid = &from_app.u, .access_cb = access,
          .flags = BLE_GATT_CHR_F_WRITE | BLE_GATT_CHR_F_WRITE_NO_RSP | BLE_GATT_CHR_F_WRITE_ENC | BLE_GATT_CHR_F_WRITE_AUTHEN},
         {.uuid = &to_app.u, .access_cb = access, .val_handle = &to_app_handle,
          .flags = BLE_GATT_CHR_F_READ | BLE_GATT_CHR_F_READ_ENC | BLE_GATT_CHR_F_READ_AUTHEN | BLE_GATT_CHR_F_NOTIFY},
         {0}}},
    {0}};

static int event(struct ble_gap_event* e, void* arg) {
  (void)arg;
  struct ble_gap_conn_desc d;
  switch (e->type) {
    case BLE_GAP_EVENT_CONNECT:
      if (e->connect.status != 0) { advertise(); break; }
      connection = e->connect.conn_handle;
      listening = paired = asked = false;
      ble_gap_security_initiate(connection);
      break;
    case BLE_GAP_EVENT_DISCONNECT:
      connection = BLE_HS_CONN_HANDLE_NONE;
      listening = paired = false;
      check_ready();
      advertise();
      break;
    case BLE_GAP_EVENT_ADV_COMPLETE: advertise(); break;
    case BLE_GAP_EVENT_SUBSCRIBE:
      if (e->subscribe.attr_handle == to_app_handle) { listening = e->subscribe.cur_notify; check_ready(); }
      break;
    case BLE_GAP_EVENT_ENC_CHANGE:
      paired = e->enc_change.status == 0 && ble_gap_conn_find(e->enc_change.conn_handle, &d) == 0 && d.sec_state.encrypted && d.sec_state.authenticated;
      code_result(paired, e->enc_change.status);
      if (!paired) ble_gap_terminate(e->enc_change.conn_handle, BLE_ERR_REM_USER_CONN_TERM);
      check_ready();
      break;
    case BLE_GAP_EVENT_REPEAT_PAIRING:
      if (closed()) return BLE_GAP_REPEAT_PAIRING_IGNORE;
      if (ble_gap_conn_find(e->repeat_pairing.conn_handle, &d) == 0) ble_store_util_delete_peer(&d.peer_id_addr);
      return BLE_GAP_REPEAT_PAIRING_RETRY;
    case BLE_GAP_EVENT_PASSKEY_ACTION:
      if (closed()) { ble_gap_terminate(e->passkey.conn_handle, BLE_ERR_REM_USER_CONN_TERM); break; }
      asked = true;
      if (e->passkey.params.action == BLE_SM_IOACT_DISP) {
        struct ble_sm_io io = {.action = BLE_SM_IOACT_DISP, .passkey = pin};
        ble_sm_inject_io(e->passkey.conn_handle, &io);
      }
      break;
    default: break;
  }
  return 0;
}

static void advertise(void) {
  struct ble_hs_adv_fields f = {0}, more = {0};
  f.flags = BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP;
  f.uuids128 = &service;
  f.num_uuids128 = 1;
  f.uuids128_is_complete = 1;
  const char* name = ble_svc_gap_device_name();
  more.name = (const uint8_t*)name;
  more.name_len = (uint8_t)strlen(name);
  more.name_is_complete = 1;
  if (ble_gap_adv_set_fields(&f) != 0 || ble_gap_adv_rsp_set_fields(&more) != 0) { ESP_LOGE(TAG, "advertising data"); return; }
  struct ble_gap_adv_params p = {.conn_mode = BLE_GAP_CONN_MODE_UND, .disc_mode = BLE_GAP_DISC_MODE_GEN, .itvl_min = 480, .itvl_max = 640};
  const int r = ble_gap_adv_start(address_type, NULL, BLE_HS_FOREVER, &p, event, NULL);
  if (r != 0 && r != BLE_HS_EALREADY) ESP_LOGE(TAG, "advertising: %d", r);
}

static void on_sync(void) {
  if (ble_hs_util_ensure_addr(0) == 0 && ble_hs_id_infer_auto(0, &address_type) == 0) advertise();
}
static void task(void* arg) {
  (void)arg;
  nimble_port_run();
  nimble_port_freertos_deinit();
}

bool bluetooth_start(const char* name, uint32_t pin_code, bluetooth_write_fn on_write, bluetooth_link_fn on_link) {
  pin = pin_code;
  write_fn = on_write;
  link_fn = on_link;
  if (nimble_port_init() != ESP_OK) return false;
  ble_hs_cfg.sync_cb = on_sync;
  ble_hs_cfg.store_status_cb = ble_store_util_status_rr;
  ble_hs_cfg.sm_io_cap = BLE_SM_IO_CAP_DISP_ONLY;
  ble_hs_cfg.sm_bonding = 1;
  ble_hs_cfg.sm_mitm = 1;
  ble_hs_cfg.sm_sc = 1;
  ble_hs_cfg.sm_our_key_dist = ble_hs_cfg.sm_their_key_dist = BLE_SM_PAIR_KEY_DIST_ENC | BLE_SM_PAIR_KEY_DIST_ID;
  ble_svc_gap_init();
  ble_svc_gatt_init();
  if (ble_gatts_count_cfg(services) != 0 || ble_gatts_add_svcs(services) != 0 || ble_svc_gap_device_name_set(name) != 0) return false;
  ble_store_config_init();
  nimble_port_freertos_init(task);
  return true;
}

bool bluetooth_send(const uint8_t* data, size_t size) {
  if (connection == BLE_HS_CONN_HANDLE_NONE || !paired) return true;  // nobody to send it to
  struct os_mbuf* m = ble_hs_mbuf_from_flat(data, (uint16_t)size);
  if (!m) return false;
  return ble_gatts_notify_custom(connection, to_app_handle, m) != BLE_HS_ENOMEM;
}

int bluetooth_rssi(void) {
  int8_t r = 0;
  if (connection == BLE_HS_CONN_HANDLE_NONE || ble_gap_conn_rssi(connection, &r) != 0) return 0;
  return r > 0 ? 0 : r;
}
