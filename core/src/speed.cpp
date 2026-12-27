#include "hopcell/speed.h"

#include "hopcell/crypto.h"

namespace hopcell {

uint32_t SpeedTest::speed(const Count& c) {
  if (c.got < 2) return 0;
  const uint32_t ms = std::max<uint32_t>(1, c.last - c.first);
  return uint32_t(uint64_t(c.got - 1) * size * 8 / ms);  // bits in a millisecond are kilobits in a second
}

std::string SpeedTest::words(const std::string& name, uint32_t a, int la, uint32_t b, int lb) {
  auto say = [](uint32_t k) { return k >= 1000 ? std::to_string(k / 1000) + "." + std::to_string(k % 1000 / 100) + " Mbit/s" : std::to_string(k) + " kbit/s"; };
  return name + "|" + say(a) + "|" + std::to_string(la) + "|" + say(b) + "|" + std::to_string(lb);
}

void SpeedTest::begin_sending(uint32_t run) {
  run_ = run;
  sent_ = 0;
  since_ = ms_;
}

bool SpeedTest::start(const std::string& to, const std::string& name) {
  if (running() || (allowed && !allowed())) return false;
  to_ = to;
  name_ = name;
  uint32_t run;
  random_bytes(reinterpret_cast<uint8_t*>(&run), 4);
  begin_sending(run);
  step_ = Step::sending;
  return true;
}

void SpeedTest::poll(uint32_t ms) {
  ms_ = ms;
  if (!running()) return;
  if (ms_ - since_ > give_up * 1000) {
    if (step_ != Step::answering && done) done("No answer from " + name_ + ". It may need newer firmware.");
    step_ = Step::idle;
    return;
  }
  if (step_ != Step::sending && step_ != Step::answering) return;
  for (int i = 0; i < 8 && sent_ < packets && ms_ - since_ < longest; i++) {
    Writer w;
    w.u8(data);
    w.u32(run_);
    w.u16(uint16_t(sent_++));
    w.out.resize(size);
    send(to_, w.out);
  }
  if (sent_ < packets && ms_ - since_ < longest) return;
  Writer w;
  w.u8(end);
  w.u32(run_);
  w.u16(uint16_t(sent_));
  for (int i = 0; i < 3; i++) send(to_, w.out);
  since_ = ms_;
  step_ = step_ == Step::sending ? Step::waiting : Step::idle;
}

void SpeedTest::receive(const std::string& from, const Bytes& body) {
  Reader r(body);
  const uint8_t kind = r.u8();
  const uint32_t run = r.u32();
  if (kind == data || kind == end) {
    // Only what this one asked for, or the start of a test by a neighbour.
    if (in_.run != run) {
      const auto l = last_.find(from);
      if (step_ == Step::listening ? from != to_ || run != run_ : running() || (l != last_.end() && (ms_ - l->second) / 1000 < rest)) return;
      if (step_ != Step::listening) { if (last_.size() > 40) last_.clear(); last_[from] = ms_; }
      in_ = {run, 0, ms_, ms_};
    }
    if (kind == data) {
      if (!in_.got) in_.first = ms_;
      in_.got++;
      in_.last = ms_;
      return;
    }
    const int sent = r.u16();
    if (!r.done()) return;
    if (step_ == Step::listening) {
      if (from != to_ || run != run_) return;
      step_ = Step::idle;
      if (done) done(words(name_, out_speed_, out_lost_, speed(in_), lost(in_.got, sent)));
      return;
    }
    Writer w;
    w.u8(report);
    w.u32(run);
    w.u32(speed(in_));
    w.u8(uint8_t(lost(in_.got, sent)));
    send(from, w.out);
  } else if (kind == report) {
    const uint32_t k = r.u32();
    const int l = r.u8();
    if (!r.done() || step_ != Step::waiting || from != to_ || run != run_) return;
    out_speed_ = k;
    out_lost_ = l;
    step_ = Step::listening;
    since_ = ms_;
    run_++;  // the way back is counted by itself
    Writer w;
    w.u8(go);
    w.u32(run_);
    send(to_, w.out);
  } else if (kind == go) {
    // Only right after a test the same neighbour started.
    if (!r.done() || running() || run != in_.run + 1 || !last_.count(from) || (allowed && !allowed())) return;
    last_[from] = ms_;
    to_ = from;
    begin_sending(run);
    step_ = Step::answering;
  }
}

}  // namespace hopcell
