// Sends and receives plain HaLow frames. No internet addresses are used anywhere, so there is
// nothing here that could be connected to the internet by mistake.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*halow_receive_fn)(const uint8_t from[6], const uint8_t* data, size_t size);

struct halow_channel { uint32_t hz; uint8_t number, width_mhz; };

// Only the given channels can be used, at no more than the given power. The callback runs on the
// driver's own task: copy the data and return.
bool halow_start(bool tower, uint8_t tower_channel, const struct halow_channel* channels, size_t count,
                 int max_dbm, halow_receive_fn receive);
bool halow_send(const uint8_t to[6], const uint8_t* data, size_t size);

#ifdef __cplusplus
}
#endif
