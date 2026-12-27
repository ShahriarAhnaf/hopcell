#include "sound.h"

#include <atomic>
#include <memory>

#include "driver/i2s_std.h"
#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/semphr.h"
#include "freertos/task.h"
#include "opus.h"

using namespace hopcell;

static constexpr int rate = 16000, piece = rate * 60 / 1000;
static constexpr size_t max_pieces = 500, max_bytes = 40800;
static i2s_chan_handle_t mic, speaker;
static OpusEncoder* encoder;
static OpusDecoder* decoder;
static QueueHandle_t to_play;
static SemaphoreHandle_t lock;
static std::atomic<bool> on_air{false}, full{false}, busy{false};
static Bytes recorded_sound;
static size_t pieces;
static std::function<void(const Bytes&)> live_to;

static void record_task(void*) {
  static int32_t in[piece * 2];
  static int16_t pcm[piece];
  uint8_t out[256];
  for (;;) {
    if (!on_air) { busy = false; vTaskDelay(pdMS_TO_TICKS(10)); continue; }
    busy = true;
    size_t got = 0;
    if (i2s_channel_read(mic, in, sizeof(in), &got, 200) != ESP_OK || got != sizeof(in)) continue;
    for (int i = 0; i < piece; i++) {
      const int32_t v = in[2 * i] >> 14;  // the left side, 4 times louder: these microphones are quiet
      pcm[i] = int16_t(v > 32767 ? 32767 : v < -32768 ? -32768 : v);
    }
    const int n = opus_encode(encoder, pcm, piece, out, 255);
    if (n <= 0) continue;
    Bytes b{uint8_t(n)};
    b.insert(b.end(), out, out + n);
    xSemaphoreTake(lock, portMAX_DELAY);
    if (on_air && live_to) {
      live_to(b);
    } else if (on_air) {
      if (pieces < max_pieces && recorded_sound.size() + b.size() <= max_bytes) {
        recorded_sound.insert(recorded_sound.end(), b.begin(), b.end());
        pieces++;
      } else {
        full = true;
      }
    }
    xSemaphoreGive(lock);
  }
}

static void play_task(void*) {
  static int16_t pcm[piece * 2];  // up to 120 ms, the longest Opus allows
  static int32_t out[piece * 4];
  for (;;) {
    Bytes* b = nullptr;
    if (xQueueReceive(to_play, &b, portMAX_DELAY) != pdTRUE) continue;
    std::unique_ptr<Bytes> keep(b);
    for (size_t at = 0; at < b->size();) {
      const size_t n = (*b)[at++];
      if (!n || at + n > b->size()) break;
      const int samples = opus_decode(decoder, b->data() + at, int32_t(n), pcm, piece * 2, 0);
      at += n;
      if (samples <= 0) continue;
      for (int i = 0; i < samples; i++) out[2 * i] = out[2 * i + 1] = int32_t(pcm[i]) * 65536;
      size_t done;
      i2s_channel_write(speaker, out, size_t(samples) * 8, &done, 500);
    }
  }
}

static bool open(i2s_chan_handle_t* tx, i2s_chan_handle_t* rx, int bit, int word, int out, int in) {
  i2s_chan_config_t c = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_AUTO, I2S_ROLE_MASTER);
  c.auto_clear = true;  // silence when there is nothing to play
  if (i2s_new_channel(&c, tx, rx) != ESP_OK) return false;
  i2s_std_config_t s = {};
  s.clk_cfg = I2S_STD_CLK_DEFAULT_CONFIG(rate);
  s.slot_cfg = I2S_STD_PHILIPS_SLOT_DEFAULT_CONFIG(I2S_DATA_BIT_WIDTH_32BIT, I2S_SLOT_MODE_STEREO);
  s.gpio_cfg.mclk = I2S_GPIO_UNUSED;
  s.gpio_cfg.bclk = gpio_num_t(bit);
  s.gpio_cfg.ws = gpio_num_t(word);
  s.gpio_cfg.dout = gpio_num_t(out);
  s.gpio_cfg.din = gpio_num_t(in);
  for (i2s_chan_handle_t* h : {tx, rx})
    if (h && (i2s_channel_init_std_mode(*h, &s) != ESP_OK || i2s_channel_enable(*h) != ESP_OK)) return false;
  return true;
}

bool sound_start(const Devices& devices) {
  const Device *m = devices.get("mic"), *s = devices.get("speaker");
  if (!m && !s) return true;
  lock = xSemaphoreCreateMutex();
  if (m && s && m->pins[0] == s->pins[0] && m->pins[1] == s->pins[1]) {
    if (!open(&speaker, &mic, m->pins[0], m->pins[1], s->pins[2], m->pins[2])) { mic = speaker = nullptr; return false; }
  } else {
    if (m && !open(nullptr, &mic, m->pins[0], m->pins[1], -1, m->pins[2])) { mic = nullptr; return false; }
    if (s && !open(&speaker, nullptr, s->pins[0], s->pins[1], s->pins[2], -1)) { speaker = nullptr; return false; }
  }
  int error = 0;
  if (mic) {
    encoder = opus_encoder_create(rate, 1, OPUS_APPLICATION_VOIP, &error);
    if (!encoder) { mic = nullptr; return false; }
    opus_encoder_ctl(encoder, OPUS_SET_BITRATE(8000));
    opus_encoder_ctl(encoder, OPUS_SET_COMPLEXITY(2));
    opus_encoder_ctl(encoder, OPUS_SET_SIGNAL(OPUS_SIGNAL_VOICE));
    if (xTaskCreatePinnedToCore(record_task, "record", 32768, nullptr, 6, nullptr, 1) != pdPASS) { mic = nullptr; return false; }
  }
  if (speaker) {
    decoder = opus_decoder_create(rate, 1, &error);
    to_play = xQueueCreate(32, sizeof(Bytes*));
    if (!decoder || !to_play || xTaskCreatePinnedToCore(play_task, "play", 24576, nullptr, 7, nullptr, 1) != pdPASS) { speaker = nullptr; return false; }
  }
  return true;
}

bool sound_has_mic() { return mic != nullptr; }
bool recording() { return on_air; }
bool record_full() { return full; }

void record_start(std::function<void(const Bytes&)> live) {
  if (!mic || on_air) return;
  xSemaphoreTake(lock, portMAX_DELAY);
  recorded_sound.clear();
  pieces = 0;
  full = false;
  live_to = std::move(live);
  on_air = true;
  xSemaphoreGive(lock);
}

Bytes record_stop(uint8_t& seconds) {
  if (!on_air) return {};
  xSemaphoreTake(lock, portMAX_DELAY);
  on_air = false;
  live_to = nullptr;
  Bytes b;
  b.swap(recorded_sound);
  seconds = uint8_t((pieces * 60 + 999) / 1000);
  xSemaphoreGive(lock);
  return b;
}

bool play(const Bytes& sound) {
  if (!speaker || sound.empty()) return false;
  auto* b = new Bytes(sound);
  if (xQueueSend(to_play, &b, 0) == pdTRUE) return true;
  delete b;
  return false;
}
