MEMORY { FLASH (rx) : ORIGIN = 0x26000, LENGTH = 0x1000 }
SECTIONS {
  .text : { KEEP(*(.vectors)) *(.text*) *(.rodata*) } > FLASH
  /DISCARD/ : { *(.ARM.*) *(.comment) }
  .none : { *(.data*) *(.bss*) } > FLASH
  ASSERT(SIZEOF(.none) == 0, "the start program may not have variables")
}
