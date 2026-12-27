// Messages from one person to another, to a group, or to everyone. The network carries them without
// being able to change them, or to read private ones.
#pragma once
#include "hopcell/pass.h"

namespace hopcell {

using MessageId = Arr<8>;

enum class Kind : uint8_t {
  text = 1,
  voice = 2,      // one piece of a recording
  live = 3,       // admins only, during an emergency
  receipt = 4,    // delivered, or played
  emergency = 5,  // an admin opens, closes or answers an emergency
  group_key = 6,  // an invitation to a private group
  file = 7,       // one piece of a small file. HaLow only, never to Public
};
enum class Read : uint8_t { ok, malformed, wrong_sender, not_for_me, expired, damaged };

inline constexpr Id to_everyone{};

struct Group {
  static constexpr size_t max_name = 24;
  std::string name;
  Arr<32> key{};
  Id id() const;
  static Group create(const std::string& name);
};

struct Envelope {
  static constexpr size_t header_size = 50;
  static constexpr size_t max_content = 1000;
  static constexpr uint8_t is_private = 1, is_emergency = 2, for_group = 4;
  static constexpr int range_shift = 3;  // two bits: how far a Public message goes
  static constexpr uint8_t max_relays = 8;

  Kind kind = Kind::text;
  uint8_t flags = 0;
  uint8_t relays_left = max_relays;  // the only part a relay may change
  MessageId id{};
  Id from{}, to{};
  Time created = 0;
  uint16_t minutes = 0;
  Bytes content;

  bool is_public() const { return to == to_everyone; }
  bool to_group() const { return flags & for_group; }
  bool emergency() const { return flags & is_emergency; }
  uint8_t first_relays() const;  // how many towers may pass it on, at its first one
  uint8_t hops() const;          // how many towers it came through
  Range range() const { return Range(flags >> range_shift & 3); }
  // Seconds until it expires. 0 if it already has, or if it is dated in the future.
  Time time_left(Time now) const;
  Bytes signed_part() const;
  Bytes encode() const;
  static std::optional<Envelope> decode(const Bytes& b);
};

inline constexpr size_t max_text = 133;  // bytes, the same as MeshCore

std::optional<Envelope> to_person(Kind kind, const SigningKey& from, const PublicKey& to, const Bytes& plain, Time now, bool emergency = false);
std::optional<Envelope> to_group(Kind kind, const SigningKey& from, const Group& to, const Bytes& plain, Time now, bool emergency = false);
std::optional<Envelope> to_all(Kind kind, const SigningKey& from, const Bytes& plain, Time now, Range range = Range::cluster, bool emergency = false);
std::optional<Envelope> private_text(const SigningKey& from, const PublicKey& to, const std::string& text, Time now);
std::optional<Envelope> public_text(const SigningKey& from, const std::string& text, Time now);

struct Opened { Bytes plain; std::string text; };
// `sender` is the network key of the person it claims to come from, already checked. `group` is the
// one it is addressed to, if any.
Read open_message(const Envelope& e, const SigningKey& me, const Pass& sender, Time now, Opened& out, const Group* group = nullptr);

// A recording is cut into pieces, each sent as its own message, so only missing ones are resent.
enum class Codec : uint8_t { opus = 1, codec2_1600 = 2 };
struct VoicePiece {
  static constexpr size_t max_data = 850;
  static constexpr size_t max_pieces = 48;  // about 40 kB: 30 seconds of Opus with room to spare
  MessageId recording{};
  uint8_t index = 0, count = 0;
  Codec codec = Codec::opus;
  uint8_t seconds = 0;
  Bytes data;
  Bytes encode() const;
  static std::optional<VoicePiece> decode(const Bytes& b);
};
// A small file travels the same way. Its name goes first, so nobody else can read that either.
inline constexpr size_t max_file = 100 * 1024;
inline constexpr size_t max_file_name = 64;
struct FilePiece {
  static constexpr size_t max_data = VoicePiece::max_data;
  static constexpr size_t max_pieces = (1 + max_file_name + max_file + max_data - 1) / max_data;
  MessageId file{};
  uint8_t index = 0, count = 0;
  Bytes data;
  Bytes encode() const;
  static std::optional<FilePiece> decode(const Bytes& b);
};
static_assert(FilePiece::max_pieces <= 255);
struct SmallFile {
  std::string name;
  Bytes content;
  // One name, not a path, with nothing in it that could hide what it is.
  static bool good_name(const std::string& name);
  Bytes encode() const;
  static std::optional<SmallFile> decode(const Bytes& b);
};
struct LiveFrame {
  static constexpr size_t max_data = 400;
  MessageId talk{};
  uint16_t number = 0;
  Codec codec = Codec::opus;
  Bytes data;
  Bytes encode() const;
  static std::optional<LiveFrame> decode(const Bytes& b);
};
struct Receipt {
  MessageId of{};
  bool played = false;
  Bytes encode() const;
  static std::optional<Receipt> decode(const Bytes& b);
};
enum class EmergencyStep : uint8_t { close = 0, open = 1, answer = 2 };
struct EmergencyNews {
  static constexpr uint16_t lasts_minutes = 60;
  EmergencyStep step = EmergencyStep::close;
  Id person{};  // answer only: who is being answered
  Bytes encode() const;
  static std::optional<EmergencyNews> decode(const Bytes& b);
};

}  // namespace hopcell
