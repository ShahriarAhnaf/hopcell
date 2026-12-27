// Speaks MeshCore, so HopCell people can text everyone on a MeshCore network. The packets are the
// same as those of MeshCore's own firmware (github.com/meshcore-dev/MeshCore, MIT licence).
#pragma once
#include <deque>
#include <functional>
#include "hopcell/node.h"

namespace hopcell {

struct MeshContact {
  static constexpr uint8_t no_path = 0xFF;
  PublicKey key{};
  std::string name;
  uint8_t type = 1, flags = 0;    // 1 person, 2 repeater, 3 room, 4 sensor
  uint8_t path_len = no_path;
  Bytes path;
  uint32_t advert = 0, changed = 0;
  int32_t lat = 0, lon = 0;       // millionths of a degree, 0 if unknown
};
struct MeshChannel { std::string name; Arr<16> secret{}; };

class Mesh {
 public:
  static constexpr size_t max_contacts = 150, max_channels = 8, max_text = 160;
  using Send = std::function<void(const Bytes& packet)>;
  Mesh(Storage& s, const SigningKey& key, Send send, std::function<Time()> now) : storage_(s), key_(key), send_(std::move(send)), now_(std::move(now)) {}
  void load();
  void tick(uint32_t seconds);
  void receive(const Bytes& packet, int snr_times_4 = 0);
  // Which radio this packet was heard from directly: the first byte of its key, and its name if the
  // packet tells. Nothing if the packet doesn't say.
  struct Sender { uint8_t id = 0; std::string name; bool tower = false; };  // tower: a repeater
  static std::optional<Sender> sender_of(const Bytes& packet);
  // Asks repeaters in direct range to answer, for a placement test.
  static Bytes who_is_near(uint32_t tag);

  struct Sent { uint32_t ack; bool flood; };
  std::optional<Sent> send_text(const PublicKey& to, const std::string& text, uint32_t stamp, uint8_t attempt = 0);
  bool send_channel(size_t index, const std::string& name, const std::string& text, uint32_t stamp);
  void advert_now(const std::string& name) { send_(advert(name, true)); }  // so others know this radio
  Bytes advert(const std::string& name, bool flood, int32_t lat = 0, int32_t lon = 0) const;

  const std::vector<MeshContact>& contacts() const { return contacts_; }
  MeshContact* find(const uint8_t* key, size_t n);  // by the first n bytes
  bool put(const MeshContact& c);
  bool remove(const PublicKey& key);
  bool learn(const Bytes& packet);                  // a contact shared as text or a QR code
  const MeshChannel& channel(size_t i) const { return channels_[i]; }
  bool set_channel(size_t i, const MeshChannel& c);
  void changed() { save_at_ = seconds_ + 30; }

  struct Heard { int snr = 0; uint8_t path_len = 0xFF; };
  std::function<void(const MeshContact&, bool is_new)> on_contact;
  std::function<void(const MeshContact&, uint32_t stamp, const std::string& text, Heard)> on_text;
  std::function<void(size_t channel, uint32_t stamp, const std::string& text, Heard)> on_channel;
  std::function<void(uint32_t ack)> on_ack;

 private:
  struct Packet { uint8_t type = 0; bool flood = false; uint8_t path_len = 0; Bytes path, body; };
  static std::optional<Packet> parse(const Bytes& b);
  static Bytes build(uint8_t type, bool flood, uint8_t path_len, const Bytes& path, const Bytes& body);
  std::optional<Arr<32>> secret_with(const PublicKey& other) const;
  void route(const MeshContact& c, uint8_t type, const Bytes& body);
  void send_path(const MeshContact& c, const Arr<32>& secret, const Packet& heard, uint8_t extra_type, const Bytes& extra);
  void on_advert(const Bytes& body);
  bool on_private(const Packet& p, MeshContact& from, const Bytes& plain, const Arr<32>& secret, Heard heard);

  Storage& storage_;
  const SigningKey& key_;
  Send send_;
  std::function<Time()> now_;
  std::vector<MeshContact> contacts_;
  std::array<MeshChannel, max_channels> channels_;
  std::deque<Arr<32>> seen_, shown_;
  uint32_t seconds_ = 0, save_at_ = 0;
};

namespace mesh_crypto {  // for the tests
Arr<16> aes128(const Arr<16>& key, const Arr<16>& block, bool decrypt);
Bytes lock(const Arr<32>& secret, const Bytes& plain);
std::optional<Bytes> unlock(const Arr<32>& secret, const uint8_t* p, size_t n);
}  // namespace mesh_crypto

}  // namespace hopcell
