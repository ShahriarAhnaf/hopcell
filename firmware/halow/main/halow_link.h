// Sends and receives plain HaLow frames. No internet addresses are used over HaLow, so there is
// nothing here that could be connected to the internet by mistake.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct halow_channel { uint32_t hz; uint8_t number, width_mhz; };

// Only the given channels can be used, at no more than the given power. The callback runs on the
// driver's own task: copy the data and return. `via_uplink` is true for frames from the tower that
// this tower has joined.
typedef void (*halow_receive_fn)(bool via_uplink, const uint8_t from[6], const uint8_t* data, size_t size);
struct halow_settings {
  bool tower;
  uint8_t tower_channel;
  const uint8_t* uplink;  // the HaLow address of the tower to join, or NULL for none. For a radio, NULL is any tower
  const struct halow_channel* channels;
  size_t count;
  int max_dbm;
  halow_receive_fn receive;
};
bool halow_start(const struct halow_settings* s);
// What a tower adds to its answer to each scan, in at most 2 parts of 255 bytes. None: nothing.
// It is kept through halow_stop().
void halow_shout(const uint8_t* const* parts, const uint8_t* sizes, size_t count);
void halow_stop(void);
bool halow_running(void);
int halow_module(void);  // 1: it answered at its last start, -1: it didn't, 0: not tried yet
int halow_rssi(void);  // of the tower that this one, or this radio, has joined. 0 if none
// Looks for other towers. `found` runs on the driver's task. If the driver can't do it while a
// tower is on the air, the tower goes off the air for a few seconds: call halow_scanning() until it
// is false, then halow_start() again.
// `ours` is false for other people's HaLow networks, which are only looked for with `all`.
struct halow_network { const uint8_t* mac; int rssi, noise; uint32_t khz; uint8_t width_mhz; bool ours; const uint8_t* elements; size_t elements_size; };
typedef void (*halow_found_fn)(const struct halow_network* n);
bool halow_scan(const struct halow_settings* s, halow_found_fn found, bool all);
bool halow_scanning(void);
void halow_address(uint8_t mac[6]);  // a tower's address, for another tower to join it
bool halow_send(bool via_uplink, const uint8_t to[6], const uint8_t* data, size_t size);

#ifdef __cplusplus
}
#endif
