// Microphone and speaker on the radio itself. Sound is Opus, 16 kHz, 60 ms a piece: each piece is
// one byte with its length, then the Opus packet. The app uses the same form.
#pragma once
#include <functional>
#include "hopcell/devices.h"

bool sound_start(const hopcell::Devices& devices);
bool sound_has_mic();
// `live` gets each piece as it is made, on another task. Without it, record_stop() returns it all.
void record_start(std::function<void(const hopcell::Bytes&)> live);
hopcell::Bytes record_stop(uint8_t& seconds);
bool recording();
bool record_full();  // 30 seconds reached
bool play(const hopcell::Bytes& sound);  // false without a speaker
