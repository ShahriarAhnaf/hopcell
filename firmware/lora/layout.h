/* Where things are in the flash of the RAK4631 (nRF52840). Its own boot program and Nordic's part stay
   as they are, below 0x26000 and above 0xED000.

   The start program is never written again after the first time, over USB. A new modem program is first
   put in the second place, whole and checked. Then a mark is written, and the start program copies it
   to the first place. If the power fails while it copies, it copies again at the next start. */
#pragma once
#define PAGE 0x1000u
#define START_AT 0x26000u
#define PROGRAM_AT 0x27000u
#define PROGRAM_MAX 0x62000u
#define NEXT_AT 0x89000u /* right after the first place, and as big */
#define MARK_AT 0xEC000u
#define MARK_MAGIC 0x31504348u /* "HCP1" */

struct mark { unsigned magic, size, crc, check; }; /* check: the crc of the three before it */

static inline unsigned crc_more(unsigned crc, const unsigned char* p, unsigned n) {
  crc = ~crc;
  while (n--) {
    int i;
    crc ^= *p++;
    for (i = 0; i < 8; i++) crc = crc >> 1 ^ (crc & 1u ? 0xEDB88320u : 0u);
  }
  return ~crc;
}
