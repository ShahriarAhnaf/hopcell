// The home's own WiFi, for a home radio (core/include/hopcell/home.h). Off unless its owner turns it on.
//
// It is only a door for the phones in the house. It answers devices on the same home network and nobody else, it
// never calls anyone, and it knows no names or time servers. So HopCell still doesn't touch the internet.
#pragma once
#include <string>

#include "hopcell/home.h"

// Connects it to the household. Call once.
void home_wifi_use(hopcell::Household& house);
// Does as house.wifi() says now: starts, stops, or changes to another network.
void home_wifi_apply(const hopcell::Print& print);
// Often, from the main loop. Everything happens here, so nothing else runs at the same time as the household.
void home_wifi_poll();
void home_wifi_tick(uint32_t seconds);
std::string home_wifi_address();  // empty: not connected
bool home_wifi_enough_memory();
