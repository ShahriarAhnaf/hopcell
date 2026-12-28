// The only radios and channels this firmware may transmit with. A radio is listed here only after
// it was found in Canada's Radio Equipment List:
// https://sms-sgs.ic.gc.ca/equipmentSearch/searchRadioEquipments
#pragma once
#include <string>

namespace hopcell::canada {

struct CertifiedRadio {
  const char* model;
  const char* certification;  // the "IC:" number on its label
  const char* driver_file;    // board file the HaLow driver must be built with; empty if none
};

inline constexpr CertifiedRadio halow_radios[] = {
    {"Quectel FGH100M-H", "10224A-026FGH100MH", "bcf_fgh100mhaamd.bin"},
};

// The processor's own radio is used for Bluetooth to the phone app, and for the home's WiFi if that is turned on, so it must be certified too.
// A program can't tell these apart from other ESP32-S3 boards: check the label.
inline constexpr CertifiedRadio processors[] = {
    {"Espressif ESP32-S3-WROOM-1", "21098-ESPS3WROOM1", ""},
    {"Espressif ESP32-S3-WROOM-1U", "21098-ESPS3WROOMU", ""},
};

// Power out of the module. The certificate allows about 30 dBm counting the antenna (1012 mW), so
// this leaves room for an antenna of up to 2.5 dBi. A bigger antenna is not allowed.
inline constexpr int max_power_dbm = 27;

struct Channel {
  int number;
  int width_mhz;
  int centre_khz;
};

// 920-928 MHz only, to stay at least 11 MHz above the local MeshCore channel. The certificate lists
// 1 MHz channels centred up to 926.5 MHz and 8 MHz channels centred up to 924 MHz, so the 1 MHz
// channel at 927.5 (number 51) is left out.
inline constexpr Channel channels[] = {
    {44, 8, 924000}, {37, 1, 920500}, {39, 1, 921500}, {41, 1, 922500}, {43, 1, 923500},
    {45, 1, 924500}, {47, 1, 925500}, {49, 1, 926500},
};

constexpr const Channel* channel(int number) {
  for (const Channel& c : channels)
    if (c.number == number) return &c;
  return nullptr;
}

constexpr bool same_text(const char* a, const char* b) {
  while (*a && *a == *b) { ++a; ++b; }
  return *a == *b;
}

constexpr const CertifiedRadio* radio_for_driver_file(const char* file) {
  for (const CertifiedRadio& r : halow_radios)
    if (same_text(r.driver_file, file)) return &r;
  return nullptr;
}

// Yes or no, for checks made while compiling.
constexpr bool certified_halow(const char* driver_file) {
  for (const CertifiedRadio& r : halow_radios)
    if (same_text(r.driver_file, driver_file)) return true;
  return false;
}
constexpr bool allowed_channel(int number) {
  for (const Channel& c : channels)
    if (c.number == number) return true;
  return false;
}

// What a person types from the label. Case, spaces and a leading "IC:" don't matter.
bool label_matches(const CertifiedRadio& r, const std::string& typed);

}  // namespace hopcell::canada
