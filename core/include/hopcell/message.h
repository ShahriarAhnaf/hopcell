// Text messages from one person to another, or to everyone. The network carries them without being
// able to change them, or to read private ones.
#pragma once
#include "hopcell/pass.h"

namespace hopcell {

using MessageId = Arr<8>;

enum class Kind : uint8_t { text = 1, receipt = 4 };
enum class Read : uint8_t { ok, malformed, wrong_sender, not_for_me, expired, damaged };

inline constexpr Id to_everyone{};  // "to" for a Public message

struct Envelope {
  static constexpr size_t header_size = 50;
  static constexpr size_t max_content = 256;
  static constexpr uint8_t is_private = 1;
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
  // Seconds until it expires. 0 if it already has, or if it is dated in the future.
  Time time_left(Time now) const;
  Bytes signed_part() const;
  Bytes encode() const;
  static std::optional<Envelope> decode(const Bytes& b);
};

inline constexpr size_t max_text = 133;  // bytes, the same as MeshCore

std::optional<Envelope> private_text(const SigningKey& from, const PublicKey& to, const std::string& text, Time now);
std::optional<Envelope> public_text(const SigningKey& from, const std::string& text, Time now);
Envelope receipt_for(const Envelope& received, const SigningKey& from, const PublicKey& to, Time now);

struct Opened { std::string text; MessageId receipt_for{}; };
// `sender` is the network key of the person it claims to come from, already checked.
Read open_message(const Envelope& e, const SigningKey& me, const Pass& sender, Time now, Opened& out);

}  // namespace hopcell
