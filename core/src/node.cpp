// What a tower and a radio have in common: starting up, the clock, updates and the simplest commands.
#include "node_util.h"

namespace hopcell {

namespace canada {
static std::string plain(const std::string& s) {
  std::string out;
  for (char ch : s) {
    const auto u = static_cast<unsigned char>(ch);
    if (std::isalnum(u)) out += char(std::toupper(u));
  }
  return out;
}

bool label_matches(const CertifiedRadio& r, const std::string& typed) {
  const std::string want = plain(r.certification), got = plain(typed);
  return got == want || got == "IC" + want;
}
}  // namespace canada

std::string to_hex(const uint8_t* p, size_t n) {
  static const char digits[] = "0123456789abcdef";
  std::string s;
  for (size_t i = 0; i < n; i++) { s += digits[p[i] >> 4]; s += digits[p[i] & 15]; }
  return s;
}
std::string to_hex(const Bytes& b) { return to_hex(b.data(), b.size()); }

std::optional<Bytes> from_hex(const std::string& s) {
  auto digit = [](char c) { return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : c >= 'A' && c <= 'F' ? c - 'A' + 10 : -1; };
  if (s.size() % 2) return std::nullopt;
  Bytes b;
  for (size_t i = 0; i < s.size(); i += 2) {
    const int hi = digit(s[i]), lo = digit(s[i + 1]);
    if (hi < 0 || lo < 0) return std::nullopt;
    b.push_back(uint8_t(hi * 16 + lo));
  }
  return b;
}

Bytes Link::pack(const Bytes& plain) {
  if (sent_ == UINT32_MAX) return {};
  Writer w;
  w.u8(uint8_t(Packet::data));
  w.u32(++sent_);
  w.raw(seal(session_.send, sent_, session_.context, plain));
  return w.out;
}

std::optional<Bytes> Link::unpack(const Bytes& p) {
  Reader r(p);
  if (r.u8() != uint8_t(Packet::data)) return std::nullopt;
  const uint32_t n = r.u32();
  const Bytes sealed = r.rest();
  if (!r.ok() || n <= received_) return std::nullopt;
  auto plain = open(session_.receive, n, session_.context, sealed);
  if (plain) received_ = n;
  return plain;
}

// --- Both ---

Node::Node(Storage& s, const HardwareId& hw, const canada::CertifiedRadio& r, Send send, Print print)
    : storage_(s), hardware_(hw), send_(std::move(send)), radio_(r) {
  print_ = [this, print = std::move(print)](const std::string& line) {
    // Only these lines go in bug reports, and those marked false without the rest of the line,
    // which can hold a name.
    static const struct { const char* start; bool whole; } kept[] = {
        {"Connected to", false}, {"Tower lost", true}, {"Not connected", true}, {"NOT SAVED", true}, {"Getting update", true},
        {"Update ", true}, {"The update", true}, {"An update", true}, {"Battery", true}, {"The tower", true}, {"Not sent", true},
        {"Voice message not sent", true}, {"Not confirmed", false}, {"joined", false}, {"Waiting for an admin", false}, {"The saved", true}, {"Restarting", true}};
    for (const auto& k : kept)
      if (line.compare(0, std::string(k.start).size(), k.start) == 0) { remember(k.whole ? line : k.start); break; }
    print(line);
  };
  speed_.done = [this](const std::string& line) { speed_said_ = line; print_("speed|" + line); };
}

void Node::remember(const std::string& event) {
  events_.push_back(std::to_string(seconds_) + " s  " + event);
  if (events_.size() > 80) events_.pop_front();
}

bool Node::save(const char* name, const Bytes& value) {
  if (storage_.put(name, value)) return true;
  print_(std::string("NOT SAVED: ") + name + ". The memory may be full or damaged.");
  return false;
}

bool Node::start() {
  if (auto saved = storage_.get("key")) {
    auto secret = exactly<64>(saved);
    if (!secret) { print_("The saved key is damaged. The radio stays off."); return false; }
    key_.secret = *secret;
    std::copy(secret->begin() + 32, secret->end(), key_.pub.begin());
    wipe(saved->data(), saved->size());
  } else {
    key_ = SigningKey::generate();
    if (!save("key", bytes_of(key_.secret))) return false;
  }
  if (auto o = storage_.get("owner")) {
    owner_ = exactly<32>(o);
    if (!owner_) { print_("The saved owner key is damaged. The radio stays off."); return false; }
  }
  if (auto l = storage_.get("label"); l && !no_radio_) label_ok_ = canada::label_matches(radio_, std::string(l->begin(), l->end()));
  started_ = true;
  return true;
}

void Node::use_updates(Programs& programs, uint32_t version) {
  updater_.start(storage_, programs, version, [this](const Peer& to, Step step, const Bytes& body) {
    Bytes b{uint8_t(step)};
    b.insert(b.end(), body.begin(), body.end());
    send_update(to, b);
  }, print_);
}

void Node::command(const std::string& line) {
  std::string rest = line;
  const std::string word = first_word(rest);
  if (word.empty()) return;
  if (!started_) { print_("Not running: the saved data could not be read."); return; }
  if (firmware_command && firmware_command(word, rest)) return;
  if (word == "label" && no_radio_) {
    print_("There is no label to confirm here. The home radio has its own.");
  } else if (word == "label") {
    if (!canada::label_matches(radio_, rest)) {
      print_(std::string("That is not the certified radio. This firmware is only for ") + radio_.model + ", IC: " +
             radio_.certification + ". The radio stays off.");
      return;
    }
    if (!save("label", Bytes(rest.begin(), rest.end()))) return;
    label_ok_ = true;
    print_("Label confirmed.");
  } else if (word == "time") {
    const auto t = number(rest);
    // 2026-01-01. An earlier date is a mistake, and going back in time could bring back old keys.
    if (!t || *t < 1767225600) { print_("Give the time as seconds since 1970."); return; }
    if (uint64_t(*t) + 600 < earliest_time()) { print_("That is earlier than a notice already saved. Check the date."); return; }
    set_time(*t);
    print_("Time set.");
  } else if (word == "update") {
    if (!updater_.running()) print_("Updates are not available here.");
    else if (updater_.held()) {
      if (!updater_.approve(rest)) print_("That is not the update that is waiting here.");
    } else if (!updater_.accept()) print_("No update is waiting.");
  } else if (word == "updates") {
    if (updater_.running() && (rest == "on" || rest == "off")) updater_.set_automatic(rest == "on");
    print_(std::string("Automatic updates are ") + (updater_.asks_owner && updater_.asks_owner() ? "off: this tower asks its owner first" : updater_.automatic() ? "on" : "off") + ". Use: updates on, or updates off");
  } else if (word == "report") {
    // For a bug report. No names, keys, places or messages.
    print_("--- report ---");
    print_("firmware " + version_name(updater_.version()) + ", running for " + std::to_string(seconds_) + " s, radio " + (label_ok_ ? "on" : "off"));
    for (const auto& e : std::deque<std::string>(events_)) print_(e);
    print_("--- end ---");
  } else if (word == "id") {
    print_("signing key  " + to_hex(key_.pub.data(), key_.pub.size()));
    print_("hardware ID  " + to_hex(hardware_.data(), hardware_.size()));
    print_("request code " + request_code(key_.pub));
  } else if (word == "status") {
    if (no_radio_) print_("radio        the home radio");
    else print_(std::string("radio        ") + radio_.model + ", IC: " + radio_.certification + (label_ok_ ? "" : " (label not confirmed, radio off)"));
    print_(std::string("time         ") + (!now() ? "not set" : std::to_string(now()) + (sure_ ? "" : " (estimated after a restart)")));
    if (updater_.running())
      print_("firmware     " + version_name(updater_.version()) + (updater_.ready() ? ", update waiting for a restart" : updater_.percent() ? ", getting an update: " + std::to_string(updater_.percent()) + "%" : ""));
    status();
  } else if (!run(word, rest)) {
    print_("Unknown command: " + printable(word) + ". Try: id, status, time, label");
  }
}

}  // namespace hopcell
