// The phone app's connection. The same Bluetooth service as MeshCore radios, so its apps work.
#pragma once
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
// The callbacks run on Bluetooth's own task: copy the data and return. Nothing is passed on until
// the phone has paired with the code.
typedef void (*bluetooth_write_fn)(const uint8_t* data, size_t size);
typedef void (*bluetooth_link_fn)(bool connected);
bool bluetooth_start(const char* name, uint32_t pin_code, bluetooth_write_fn on_write, bluetooth_link_fn on_link);
// After 3 wrong codes it makes a new one, and takes no new phones for an hour. Not 0: the new code, once, to save.
uint32_t bluetooth_new_code(void);
int bluetooth_rssi(void);  // of the phone; 0 if none
bool bluetooth_send(const uint8_t* data, size_t size);  // false: try again in a moment
#ifdef __cplusplus
}
#endif
