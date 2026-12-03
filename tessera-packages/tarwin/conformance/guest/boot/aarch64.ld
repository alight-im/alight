ENTRY(_start)
PHDRS { text PT_LOAD FLAGS(5); data PT_LOAD FLAGS(6); }
SECTIONS {
  /* QEMU places the device tree at the base of RAM (0x40000000). */
  . = 0x40200000;
  .text : { KEEP(*(.text.boot)) *(.text .text.*) } :text
  .rodata : { *(.rodata .rodata.* .data.rel.ro .data.rel.ro.* .got .got.*) } :text
  .data ALIGN(0x10000) : { *(.data .data.*) } :data
  .bss ALIGN(16) (NOLOAD) : {
    __bss_start = .;
    *(.bss .bss.*) *(COMMON)
    . = ALIGN(16);
    __bss_end = .;
  } :data
  . = ALIGN(0x10000);
  . += 0x100000;
  __stack_top = .;
  __heap_start = .;
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.swift_modhash) }
}
