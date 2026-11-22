ENTRY(_start)
SECTIONS {
  . = 0x80200000;
  .text : { *(.text.boot) *(.text*) }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) }
  .bss : { *(.bss*) *(COMMON) }
  ASSERT(. <= 0x80600000, "kernel exceeds its mapping")
  . = 0x80600000;
  .user : { KEEP(*(.user)) }
  ASSERT(. <= 0x80700000, "process image exceeds its half of the mapping")
}
