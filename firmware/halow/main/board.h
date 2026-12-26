// The parts people can wire to the board: lights, buttons, sensors, GPS, LoRa and battery.
#pragma once
#include <functional>
#include "hopcell/handset.h"

struct BoardEvents {
  std::function<void()> emergency, talk_down, talk_up, send, contact;
  std::function<void(size_t)> turned_to;
  std::function<void(int)> turned_by;
  std::function<void(const uint8_t*, size_t)> lora;
  std::function<void(const hopcell::Gps&)> gps;
};

// Call from one task only. `analog` is false when the chip's random numbers need the ADC off.
void board_start(const hopcell::Devices& devices, bool analog, BoardEvents events);
void board_poll();                      // every few milliseconds
void board_signal(hopcell::Signal s, int n);
void board_lora_write(const hopcell::Bytes& b);
int board_battery_millivolts();         // one cell; 0 if there is nothing to measure
bool board_battery_is_iron();
std::string board_readings();           // from the sensors, one per line
