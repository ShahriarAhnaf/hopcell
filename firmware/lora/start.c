/* Runs first on the LoRa board. Puts a new modem program in its place, if one waits, and starts it. */
#include "layout.h"

#define REG(a) (*(volatile unsigned*)(a))
#define NVMC_READY REG(0x4001E400u)
#define NVMC_CONFIG REG(0x4001E504u)
#define NVMC_ERASE REG(0x4001E508u)
#define NVMC_CACHE REG(0x4001E540u)

static void flash_ready(void) { while (!(NVMC_READY & 1u)) {} }
static void flash_mode(unsigned m) { NVMC_CONFIG = m; __asm volatile("isb\n dsb"); flash_ready(); }

static void erase(unsigned at) {
  flash_mode(2);
  NVMC_ERASE = at;
  flash_ready();
  flash_mode(0);
}

static int same(const volatile unsigned* a, const volatile unsigned* b) {
  unsigned i;
  for (i = 0; i < PAGE / 4; i++) if (a[i] != b[i]) return 0;
  return 1;
}

__attribute__((noreturn)) static void restart(void) {
  __asm volatile("dsb");
  REG(0xE000ED0Cu) = 0x05FA0004u;
  for (;;) {}
}

static void copy(unsigned size) {
  unsigned at, i;
  for (at = 0; at < size; at += PAGE) {
    volatile unsigned* to = (volatile unsigned*)(PROGRAM_AT + at);
    const volatile unsigned* from = (const volatile unsigned*)(NEXT_AT + at);
    if (same(to, from)) continue;
    erase(PROGRAM_AT + at);
    flash_mode(1);
    for (i = 0; i < PAGE / 4; i++) if (from[i] != 0xFFFFFFFFu) { to[i] = from[i]; flash_ready(); }
    flash_mode(0);
    if (!same(to, from)) restart(); /* the mark is still there, so it is done again */
  }
}

__attribute__((noreturn)) static void start(void) {
  const struct mark* m = (const struct mark*)MARK_AT;
  NVMC_CACHE = 0;
  if (m->magic == MARK_MAGIC && m->check == crc_more(0, (const unsigned char*)m, 12)) {
    if (m->size <= PROGRAM_MAX && m->crc == crc_more(0, (const unsigned char*)NEXT_AT, m->size)) copy(m->size);
    erase(MARK_AT);
  }
  {
    /* Nordic's part passes interrupts on to the table it is told about here. */
    register unsigned r0 __asm("r0") = PROGRAM_AT;
    __asm volatile("svc 0x13" : "+r"(r0) : : "r1", "r2", "r3", "r12", "lr", "memory");
  }
  {
    const unsigned* v = (const unsigned*)PROGRAM_AT;
    __asm volatile("msr msp, %0\n isb\n bx %1" : : "r"(v[0]), "r"(v[1]));
  }
  __builtin_unreachable();
}

__attribute__((section(".vectors"), used)) static void (*const vectors[64])(void) = {
    (void (*)(void))0x20040000u, start, [2 ... 63] = restart};
