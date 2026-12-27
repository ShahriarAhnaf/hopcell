#include "hopcell/lora.h"

namespace hopcell {

static constexpr uint8_t FEND = 0xC0, FESC = 0xDB, TFEND = 0xDC, TFESC = 0xDD;
static constexpr uint8_t data_frame = 0, hardware = 6;

static void le32(Bytes& b, uint32_t v) { for (int i = 0; i < 4; i++) b.push_back(uint8_t(v >> (8 * i))); }

bool LoraSettings::allowed() const {
  return khz >= 902000 + bandwidth_hz / 2000 && khz + bandwidth_hz / 2000 <= 928000 && bandwidth_hz >= 7800 && bandwidth_hz <= 500000 &&
         spreading >= 5 && spreading <= 12 && coding >= 5 && coding <= 8 && power_dbm <= 22;
}
// Semtech's formula, with MeshCore's 16 symbols of preamble.
uint32_t LoraSettings::airtime_ms(size_t bytes) const {
  const uint32_t symbol_us = uint32_t((uint64_t(1000000) << spreading) / bandwidth_hz);
  const int slow = symbol_us > 16000 ? 1 : 0, bits = 8 * int(bytes) - 4 * spreading + 28 + 16, each = 4 * (spreading - 2 * slow);
  const uint32_t body = 8 + uint32_t(bits > 0 ? (bits + each - 1) / each : 0) * coding;
  return uint32_t((uint64_t(4 * (16 + body) + 17) * symbol_us) / 4000);
}

Bytes LoraSettings::encode() const {
  Writer w;
  w.u32(khz);
  w.u32(bandwidth_hz);
  w.u8(spreading);
  w.u8(coding);
  w.u8(power_dbm);
  return w.out;
}
LoraSettings LoraSettings::decode(const Bytes& b) {
  Reader r(b);
  LoraSettings s;
  s.khz = r.u32();
  s.bandwidth_hz = r.u32();
  s.spreading = r.u8();
  s.coding = r.u8();
  s.power_dbm = r.u8();
  return r.done() && s.allowed() ? s : LoraSettings{};
}

Bytes LoraModem::frame(uint8_t type, const Bytes& body) {
  Bytes b{FEND, type};
  for (uint8_t c : body) {
    if (c == FEND) { b.push_back(FESC); b.push_back(TFEND); }
    else if (c == FESC) { b.push_back(FESC); b.push_back(TFESC); }
    else b.push_back(c);
  }
  b.push_back(FEND);
  return b;
}

void LoraModem::send(const Bytes& packet) {
  if (packet.empty() || packet.size() > 255 || waiting_.size() >= max_waiting) return;
  waiting_.push_back(packet);
  next();
}

void LoraModem::next() {
  // Nothing goes out until the radio has confirmed its frequency and power.
  if (busy_ || !told_ || !answered_ || waiting_.empty()) return;
  // A modem that restarts goes back to a frequency that isn't allowed here, and doesn't say so. So
  // it is asked again just before every packet.
  if (!checked_) {
    if (check_at_ && seconds_ - check_at_ < 2) return;
    check_at_ = seconds_ ? seconds_ : 1;
    write_(frame(hardware, {0x0B}));
    return;
  }
  checked_ = false;
  check_at_ = 0;
  busy_ = true;
  busy_since_ = seconds_;
  stats_.sent++;
  stats_.sent_ms += settings_.airtime_ms(waiting_.front().size());
  write_(frame(data_frame, waiting_.front()));
  waiting_.pop_front();
}

void LoraModem::tick(uint32_t seconds) {
  seconds_ = seconds;
  if (busy_ && seconds_ - busy_since_ > 15) busy_ = false;
  // Asked again every 30 seconds, since the modem forgets when it restarts.
  if (!told_ || seconds_ - asked_ >= (answered_ ? 30u : 3u)) {
    told_ = true;
    asked_ = seconds_;
    Bytes b{0x09};
    le32(b, settings_.khz * 1000);
    le32(b, settings_.bandwidth_hz);
    b.push_back(settings_.spreading);
    b.push_back(settings_.coding);
    write_(frame(hardware, b));
    write_(frame(hardware, {0x0A, settings_.power_dbm}));
    write_(frame(hardware, {0x0B}));  // read them back
  }
  if (answered_ && seconds_ - answer_at_ > 95) answered_ = false;
  if (wanted_ && seconds_ - wanted_at_ > 60) wanted_ = false;
  if (wanted_ && answered_ && !busy_) write_(frame(hardware, {0x10}));
  next();
}

void LoraModem::read(const uint8_t* data, size_t n) {
  for (size_t i = 0; i < n; i++) {
    const uint8_t c = data[i];
    if (c == FEND) {
      if (!in_.empty() && !too_long_) take(in_);
      in_.clear();
      escaped_ = too_long_ = false;
    } else if (escaped_) {
      in_.push_back(c == TFEND ? FEND : c == TFESC ? FESC : c);
      escaped_ = false;
    } else if (c == FESC) {
      escaped_ = true;
    } else if (in_.size() < 520) {
      in_.push_back(c);
    } else {
      too_long_ = true;
    }
  }
}

void LoraModem::count(int snr) {
  stats_.heard++;
  stats_.heard_ms += settings_.airtime_ms(last_.size());
  stats_.rssi = rssi_;
  stats_.snr_times_4 = snr;
}

void LoraModem::take(const Bytes& f) {
  if (f[0] == data_frame) {
    // Its signal strength comes straight after it.
    rssi_ = 0;
    if (!last_.empty()) { count(0); heard_(last_, 0); }
    last_.assign(f.begin() + 1, f.end());
    if (last_.size() > 255) last_.clear();
    return;
  }
  if (f[0] != hardware || f.size() < 2) return;
  if (f[1] == 0xF9 && f.size() >= 4) {
    rssi_ = int8_t(f[3]);
    if (!last_.empty()) { count(int8_t(f[2])); heard_(last_, int8_t(f[2])); }
    last_.clear();
  } else if (f[1] == 0x90 && f.size() >= 4) {
    stats_.noise = int16_t(uint16_t(f[2] | f[3] << 8));
  } else if (f[1] == 0x8B && f.size() >= 12) {
    Bytes want;
    le32(want, settings_.khz * 1000);
    le32(want, settings_.bandwidth_hz);
    want.push_back(settings_.spreading);
    want.push_back(settings_.coding);
    const Bytes got(f.begin() + 2, f.begin() + 12);
    // The modem keeps the frequency as a decimal number, so it can come back a few Hz off.
    const uint32_t hz = uint32_t(got[0]) | uint32_t(got[1]) << 8 | uint32_t(got[2]) << 16 | uint32_t(got[3]) << 24;
    const uint32_t off = hz > settings_.khz * 1000 ? hz - settings_.khz * 1000 : settings_.khz * 1000 - hz;
    answered_ = off <= 200 && std::equal(got.begin() + 8, got.end(), want.begin() + 8);
    checked_ = answered_;
    if (answered_) answer_at_ = seconds_;
    else check_at_ = 0;
    next();
  } else if (f[1] == 0xF8 || (f[1] == 0xF1 && f.size() >= 3 && f[2] == 7)) {
    busy_ = false;
    next();
  }
}

}  // namespace hopcell
