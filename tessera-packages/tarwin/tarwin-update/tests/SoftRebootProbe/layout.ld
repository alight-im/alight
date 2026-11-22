/* One loadable image at its physical address, entry first. Everything,
 * including zero-initialized data and the stack, is part of the file so
 * the flat image the boot set carries is the whole kernel. */
ENTRY(_start)
SECTIONS {
  . = PROBE_BASE;
  probe_image_start_symbol = .;
  .text : { KEEP(*(.text.boot)) *(.text*) }
  . = ALIGN(4096);
  .note.Xen : { KEEP(*(.note.Xen)) }
  .rodata : { *(.rodata*) *(.srodata*) }
  . = ALIGN(16384);
  probe_data_start_symbol = .;
  .data : { *(.data*) *(.sdata*) *(.got*) *(.bss*) *(.sbss*) *(COMMON) . = ALIGN(16384); }
  probe_image_end_symbol = .;
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note.GNU-stack) *(.eh_frame*) *(.riscv.attributes) *(.ARM.attributes) }
}
