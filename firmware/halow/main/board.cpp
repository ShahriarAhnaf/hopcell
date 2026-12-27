#include "board.h"

#include <atomic>
#include <cmath>
#include <cstring>

#include "driver/gpio.h"
#include "driver/i2c_master.h"
#include "driver/ledc.h"
#include "driver/uart.h"
#include "esp_adc/adc_cali.h"
#include "esp_adc/adc_cali_scheme.h"
#include "esp_adc/adc_oneshot.h"
#include "esp_timer.h"

using namespace hopcell;

static BoardEvents on;
static uint32_t now_ms() { return uint32_t(esp_timer_get_time() / 1000); }

// --- Buttons ---

// Buttons connect the pin to ground. A change counts once it has lasted 30 ms.
struct Button {
  gpio_num_t pin = GPIO_NUM_NC;
  bool down = false, last = false;
  uint32_t since = 0;
  // 1: just pressed, -1: just released, 0: no change
  int poll(uint32_t now) {
    if (pin == GPIO_NUM_NC) return 0;
    const bool x = gpio_get_level(pin) == 0;
    if (x != last) { last = x; since = now; return 0; }
    if (x == down || now - since < 30) return 0;
    down = x;
    return x ? 1 : -1;
  }
};
static Button emergency, talk, send_button, contact, press, positions[8];
static size_t position_count;
static bool emergency_told;

static void input(Button& b, int pin) {
  b = {};
  b.pin = gpio_num_t(pin);
  gpio_config_t c = {};
  c.pin_bit_mask = 1ull << pin;
  c.mode = GPIO_MODE_INPUT;
  c.pull_up_en = GPIO_PULLUP_ENABLE;
  ESP_ERROR_CHECK_WITHOUT_ABORT(gpio_config(&c));
}

// The knob's two contacts change too fast for the main loop, so a 1 ms timer follows them.
static gpio_num_t knob_a = GPIO_NUM_NC, knob_b = GPIO_NUM_NC;
static std::atomic<int> knob_quarters{0};
static void follow_knob(void*) {
  static int before = 3;
  static const int8_t step[16] = {0, -1, 1, 0, 1, 0, 0, -1, -1, 0, 0, 1, 0, 1, -1, 0};
  const int x = gpio_get_level(knob_a) * 2 + gpio_get_level(knob_b);
  knob_quarters += step[before * 4 + x];
  before = x;
}

// --- Light, beeper and vibration ---

static gpio_num_t led = GPIO_NUM_NC, vibration = GPIO_NUM_NC;
static bool has_beeper;
static std::vector<uint16_t> pattern;  // on, off, on, ... in milliseconds
static size_t pattern_at;
static uint32_t pattern_next;

static void all(bool x) {
  if (led != GPIO_NUM_NC) gpio_set_level(led, x);
  if (vibration != GPIO_NUM_NC) gpio_set_level(vibration, x);
  if (has_beeper) {
    ledc_set_duty(LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_0, x ? 512 : 0);
    ledc_update_duty(LEDC_LOW_SPEED_MODE, LEDC_CHANNEL_0);
  }
}
static void output(gpio_num_t& p, int pin) {
  p = gpio_num_t(pin);
  gpio_reset_pin(p);
  gpio_set_direction(p, GPIO_MODE_OUTPUT);
  gpio_set_level(p, 0);
}

void board_signal(Signal s, int n) {
  static const std::vector<uint16_t> emergency_pattern = [] {
    std::vector<uint16_t> v;
    for (int i = 0; i < 20; i++) { v.push_back(400); v.push_back(200); }
    return v;
  }();
  // Nothing cuts an emergency signal short.
  if (pattern.size() == emergency_pattern.size() && pattern_at < pattern.size()) return;
  switch (s) {
    case Signal::emergency: pattern = emergency_pattern; break;
    case Signal::message: pattern = {150, 100, 150, 1}; break;
    case Signal::sent: pattern = {40, 1}; break;
    case Signal::failed: pattern = {600, 1}; break;
    case Signal::selected:
      pattern.clear();
      for (int i = 0; i < n && i < 16; i++) { pattern.push_back(50); pattern.push_back(150); }
      break;
  }
  pattern_at = 0;
  pattern_next = now_ms();
}

// --- Relays and sensors ---

struct Connection { gpio_num_t pin = GPIO_NUM_NC; Use use = Use::off; bool low = false; Button button; uint32_t since = 0; };
static Connection connections[Box::max_ports];

void board_port(int pin, size_t i, Use use, bool low) {
  Connection& c = connections[i];
  // Not gpio_reset_pin: it pulls the pin up a little, and that is enough to switch some relay boards on.
  gpio_config_t g = {};
  if (c.pin != GPIO_NUM_NC) {
    g.pin_bit_mask = 1ull << c.pin;
    g.mode = GPIO_MODE_INPUT;
    ESP_ERROR_CHECK_WITHOUT_ABORT(gpio_config(&g));
  }
  c = {};
  if (!pin || use == Use::off) return;
  c.pin = gpio_num_t(pin);
  c.use = use;
  c.low = low;
  c.since = now_ms();
  if (use == Use::sensor) { input(c.button, pin); return; }
  // The level comes first, so the relay doesn't click on when the pin becomes an output.
  // gpio_config also takes pins 39 to 42 away from the debugger, which has them after a start.
  gpio_set_level(c.pin, low);
  g.pin_bit_mask = 1ull << pin;
  g.mode = GPIO_MODE_OUTPUT;
  ESP_ERROR_CHECK_WITHOUT_ABORT(gpio_config(&g));
}
void board_relay(size_t i, bool on) {
  const Connection& c = connections[i];
  if (c.use == Use::relay) gpio_set_level(c.pin, on != c.low);
}

// --- GPS and LoRa ---

static bool has_gps, has_lora, gps_answers;
static Gps gps;
static bool serial(uart_port_t port, int rx, int tx, int speed) {
  uart_config_t c = {};
  c.baud_rate = speed;
  c.data_bits = UART_DATA_8_BITS;
  c.parity = UART_PARITY_DISABLE;
  c.stop_bits = UART_STOP_BITS_1;
  c.flow_ctrl = UART_HW_FLOWCTRL_DISABLE;
  c.source_clk = UART_SCLK_DEFAULT;
  return uart_driver_install(port, 2048, 2048, 0, nullptr, 0) == ESP_OK && uart_param_config(port, &c) == ESP_OK &&
         uart_set_pin(port, tx, rx, UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE) == ESP_OK;
}
void board_lora_write(const Bytes& b) {
  if (has_lora) uart_write_bytes(UART_NUM_2, b.data(), b.size());
}

// --- Battery ---

static adc_oneshot_unit_handle_t adc;
static adc_cali_handle_t adc_scale;
static adc_channel_t battery_channel;
static int battery_divider;
static bool battery_iron;

bool board_gps_answers() { return gps_answers; }
int board_battery_millivolts() {
  if (!adc || !adc_scale) return 0;
  int sum = 0;
  for (int i = 0; i < 16; i++) {
    int raw = 0, mv = 0;
    if (adc_oneshot_read(adc, battery_channel, &raw) != ESP_OK || adc_cali_raw_to_voltage(adc_scale, raw, &mv) != ESP_OK) return 0;
    sum += mv;
  }
  return sum / 16 * battery_divider / 100;
}
bool board_battery_is_iron() { return battery_iron; }

static void start_battery(const Device& d, bool iron) {
  adc_unit_t unit;
  if (adc_oneshot_io_to_channel(d.pins[0], &unit, &battery_channel) != ESP_OK || unit != ADC_UNIT_1) return;
  adc_oneshot_unit_init_cfg_t u = {};
  u.unit_id = unit;
  adc_oneshot_chan_cfg_t c = {};
  c.atten = ADC_ATTEN_DB_12;
  c.bitwidth = ADC_BITWIDTH_DEFAULT;
  adc_cali_curve_fitting_config_t s = {};
  s.unit_id = unit;
  s.chan = battery_channel;
  s.atten = ADC_ATTEN_DB_12;
  s.bitwidth = ADC_BITWIDTH_DEFAULT;
  if (adc_oneshot_new_unit(&u, &adc) != ESP_OK || adc_oneshot_config_channel(adc, battery_channel, &c) != ESP_OK ||
      adc_cali_create_scheme_curve_fitting(&s, &adc_scale) != ESP_OK) adc = nullptr;
  battery_divider = d.option;
  battery_iron = iron;
}

// --- Sensors ---

static i2c_master_bus_handle_t bus;
struct Sensor {
  i2c_master_dev_handle_t dev = nullptr;
  bool write(const Bytes& b) { return i2c_master_transmit(dev, b.data(), b.size(), 50) == ESP_OK; }
  std::optional<Bytes> read(const Bytes& ask, size_t n) {
    Bytes b(n);
    if (i2c_master_transmit_receive(dev, ask.data(), ask.size(), b.data(), n, 50) != ESP_OK) return std::nullopt;
    return b;
  }
};
static std::optional<Sensor> bme, sht, ina;
static struct { uint16_t t1, p1; int16_t t2, t3, p2, p3, p4, p5, p6, p7, p8, p9, h2, h4, h5; uint8_t h1, h3; int8_t h6; } cal;

static std::optional<Sensor> sensor_at(std::initializer_list<uint8_t> addresses) {
  for (uint8_t a : addresses) {
    if (i2c_master_probe(bus, a, 50) != ESP_OK) continue;
    i2c_device_config_t c = {};
    c.dev_addr_length = I2C_ADDR_BIT_LEN_7;
    c.device_address = a;
    c.scl_speed_hz = 100000;
    Sensor s;
    if (i2c_master_bus_add_device(bus, &c, &s.dev) == ESP_OK) return s;
  }
  return std::nullopt;
}
static uint16_t u16(const Bytes& b, size_t i) { return uint16_t(b[i] | b[i + 1] << 8); }

static void start_bme() {
  bme = sensor_at({0x76, 0x77});
  if (!bme) return;
  const auto id = bme->read({0xD0}, 1), a = bme->read({0x88}, 26), h = bme->read({0xE1}, 7);
  if (!id || (*id)[0] != 0x60 || !a || !h) { bme.reset(); return; }
  cal.t1 = u16(*a, 0); cal.t2 = int16_t(u16(*a, 2)); cal.t3 = int16_t(u16(*a, 4)); cal.p1 = u16(*a, 6);
  int16_t* const p[] = {&cal.p2, &cal.p3, &cal.p4, &cal.p5, &cal.p6, &cal.p7, &cal.p8, &cal.p9};
  for (size_t i = 0; i < 8; i++) *p[i] = int16_t(u16(*a, 8 + 2 * i));
  cal.h1 = (*a)[25];
  cal.h2 = int16_t(u16(*h, 0));
  cal.h3 = (*h)[2];
  cal.h4 = int16_t(int8_t((*h)[3]) * 16 | ((*h)[4] & 15));
  cal.h5 = int16_t(int8_t((*h)[5]) * 16 | (*h)[4] >> 4);
  cal.h6 = int8_t((*h)[6]);
}

static std::string one_place(double v) {
  char s[24];
  snprintf(s, sizeof(s), "%.1f", v);
  return s;
}

std::string board_readings() {
  std::string out;
  if (bme && bme->write({0xF2, 1}) && bme->write({0xF4, 0x25})) {  // measure once
    vTaskDelay(pdMS_TO_TICKS(15));
    if (const auto r = bme->read({0xF7}, 8)) {
      // The formulas are from Bosch's data sheet, section 8.1.
      const Bytes& d = *r;
      const double rp = d[0] << 12 | d[1] << 4 | d[2] >> 4, rt = d[3] << 12 | d[4] << 4 | d[5] >> 4, rh = d[6] << 8 | d[7];
      const double x = rt / 131072.0 - cal.t1 / 8192.0;
      const double fine = (rt / 16384.0 - cal.t1 / 1024.0) * cal.t2 + x * x * cal.t3;
      double v1 = fine / 2 - 64000, v2 = v1 * v1 * cal.p6 / 32768 + v1 * cal.p5 * 2;
      v2 = v2 / 4 + cal.p4 * 65536.0;
      v1 = (cal.p3 * v1 * v1 / 524288 + cal.p2 * v1) / 524288;
      v1 = (1 + v1 / 32768) * cal.p1;
      double p = v1 == 0 ? 0 : (1048576 - rp - v2 / 4096) * 6250 / v1;
      p += (cal.p9 * p * p / 2147483648.0 + p * cal.p8 / 32768 + cal.p7) / 16;
      double h = fine - 76800;
      h = (rh - (cal.h4 * 64.0 + cal.h5 / 16384.0 * h)) * (cal.h2 / 65536.0 * (1 + cal.h6 / 67108864.0 * h * (1 + cal.h3 / 67108864.0 * h)));
      h = std::fmin(100, std::fmax(0, h * (1 - cal.h1 * h / 524288)));
      out += "Temperature " + one_place(fine / 5120) + " C, humidity " + one_place(h) + "%, pressure " + one_place(p / 100) + " hPa\n";
    }
  }
  if (sht && sht->write({0x24, 0x00})) {
    vTaskDelay(pdMS_TO_TICKS(16));
    Bytes d(6);
    auto crc = [](const uint8_t* p) {
      uint8_t c = 0xFF;
      for (int i = 0; i < 2; i++) {
        c ^= p[i];
        for (int k = 0; k < 8; k++) c = uint8_t(c & 0x80 ? c << 1 ^ 0x31 : c << 1);
      }
      return c;
    };
    if (i2c_master_receive(sht->dev, d.data(), d.size(), 50) == ESP_OK && crc(&d[0]) == d[2] && crc(&d[3]) == d[5])
      out += "Temperature " + one_place(-45 + 175 * (d[0] << 8 | d[1]) / 65535.0) + " C, humidity " + one_place(100 * (d[3] << 8 | d[4]) / 65535.0) + "%\n";
  }
  if (ina) {
    // With the usual 0.1 ohm part: 10 microvolts a step is 0.1 mA.
    const auto shunt = ina->read({1}, 2), volts = ina->read({2}, 2);
    if (shunt && volts)
      out += "Solar or battery " + one_place((((*volts)[0] << 8 | (*volts)[1]) >> 3) * 0.004) + " V, " + one_place(int16_t((*shunt)[0] << 8 | (*shunt)[1]) * 0.1) + " mA\n";
  }
  if (!out.empty()) out.pop_back();
  return out;
}

// --- Starting and polling ---

void board_start(const Devices& devices, bool analog, BoardEvents events) {
  on = std::move(events);
  auto pin = [&](const char* name, size_t i = 0) { return devices.get(name)->pins[i]; };
  if (devices.get("led")) output(led, pin("led"));
  if (devices.get("vibration")) output(vibration, pin("vibration"));
  if (devices.get("beeper")) {
    ledc_timer_config_t t = {};
    t.speed_mode = LEDC_LOW_SPEED_MODE;
    t.duty_resolution = LEDC_TIMER_10_BIT;
    t.timer_num = LEDC_TIMER_0;
    t.freq_hz = 2700;  // where most small beepers are loudest
    t.clk_cfg = LEDC_AUTO_CLK;
    ledc_channel_config_t c = {};
    c.gpio_num = pin("beeper");
    c.speed_mode = LEDC_LOW_SPEED_MODE;
    c.channel = LEDC_CHANNEL_0;
    c.timer_sel = LEDC_TIMER_0;
    has_beeper = ledc_timer_config(&t) == ESP_OK && ledc_channel_config(&c) == ESP_OK;
  }
  if (devices.get("emergency")) input(emergency, pin("emergency"));
  if (devices.get("talk")) input(talk, pin("talk"));
  if (devices.get("send")) input(send_button, pin("send"));
  if (devices.get("contact")) input(contact, pin("contact"));
  if (const Device* d = devices.get("switch")) {
    position_count = d->pins.size();
    for (size_t i = 0; i < position_count; i++) input(positions[i], d->pins[i]);
  }
  if (const Device* d = devices.get("knob")) {
    Button a, b;
    input(a, d->pins[0]);
    input(b, d->pins[1]);
    input(press, d->pins[2]);
    knob_a = a.pin;
    knob_b = b.pin;
    esp_timer_create_args_t t = {};
    t.callback = follow_knob;
    t.name = "knob";
    esp_timer_handle_t h;
    if (esp_timer_create(&t, &h) == ESP_OK) esp_timer_start_periodic(h, 1000);
  }
  if (const Device* d = devices.get("gps")) has_gps = serial(UART_NUM_1, d->pins[0], d->pins[1], d->option);
  if (const Device* d = devices.get("lora")) has_lora = serial(UART_NUM_2, d->pins[0], d->pins[1], 115200);
  if (analog) {
    if (const Device* d = devices.get("battery")) start_battery(*d, false);
    else if (const Device* i = devices.get("battery-iron")) start_battery(*i, true);
  }
  for (const char* name : {"bme280", "sht31", "ina219"}) {
    const Device* d = devices.get(name);
    if (!d) continue;
    if (!bus) {
      i2c_master_bus_config_t c = {};
      c.i2c_port = -1;
      c.sda_io_num = gpio_num_t(d->pins[0]);
      c.scl_io_num = gpio_num_t(d->pins[1]);
      c.clk_source = I2C_CLK_SRC_DEFAULT;
      c.glitch_ignore_cnt = 7;
      c.flags.enable_internal_pullup = true;
      if (i2c_new_master_bus(&c, &bus) != ESP_OK) { bus = nullptr; break; }
    }
    if (!strcmp(name, "bme280")) start_bme();
    if (!strcmp(name, "sht31")) sht = sensor_at({0x44, 0x45});
    if (!strcmp(name, "ina219")) ina = sensor_at({0x40, 0x41, 0x44, 0x45});
  }
}

void board_poll() {
  const uint32_t now = now_ms();
  emergency.poll(now);
  if (!emergency.down) emergency_told = false;
  else if (!emergency_told && now - emergency.since >= 3000) { emergency_told = true; on.emergency(); }
  if (const int t = talk.poll(now)) t > 0 ? on.talk_down() : on.talk_up();
  if (send_button.poll(now) > 0 || press.poll(now) > 0) on.send();
  if (contact.poll(now) > 0) on.contact();
  for (size_t i = 0; i < Box::max_ports; i++) {
    Connection& c = connections[i];
    if (c.use != Use::sensor) continue;
    c.button.poll(now);
    if (now - c.since > 200) on.sensor(i, c.button.down);  // once it has settled
  }
  for (size_t i = 0; i < position_count; i++) if (positions[i].poll(now) > 0) on.turned_to(i);
  const int clicks = knob_quarters / 4;
  if (clicks) { knob_quarters -= clicks * 4; on.turned_by(clicks); }

  if (pattern_at < pattern.size() && int32_t(now - pattern_next) >= 0) {
    all(pattern_at % 2 == 0);
    pattern_next = now + pattern[pattern_at++];
    if (pattern_at == pattern.size()) all(false);
  }

  uint8_t b[256];
  int n;
  if (has_lora && (n = uart_read_bytes(UART_NUM_2, b, sizeof(b), 0)) > 0) on.lora(b, size_t(n));
  if (has_gps && (n = uart_read_bytes(UART_NUM_1, b, sizeof(b), 0)) > 0) {
    for (int i = 0; i < n; i++) {
      gps_answers |= b[i] == '$';  // each line of a GPS starts with it. A loose wire gives other bytes
      if (gps.read(char(b[i]))) on.gps(gps);
    }
  }
}
