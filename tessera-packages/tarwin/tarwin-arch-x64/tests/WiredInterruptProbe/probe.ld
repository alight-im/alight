ENTRY(probe_physical_start)
PHDRS { text PT_LOAD FLAGS(5); rodata PT_LOAD FLAGS(4); data PT_LOAD FLAGS(6); note PT_NOTE FLAGS(4); }
SECTIONS {
  . = 0xffff800000000000 + 0x100000;
  probe_text_start = .;
  .text : AT(ADDR(.text) - 0xffff800000000000) { KEEP(*(.text.boot)) *(.text*) } :text
  . = ALIGN(4096);
  probe_rodata_start = .;
  .note.Xen : AT(ADDR(.note.Xen) - 0xffff800000000000) { KEEP(*(.note.Xen)) } :rodata :note
  .rodata : AT(ADDR(.rodata) - 0xffff800000000000) { *(.rodata*) } :rodata
  . = ALIGN(4096);
  probe_data_start = .;
  .data : AT(ADDR(.data) - 0xffff800000000000) { *(.data*) *(.got*) } :data
  .bss : AT(ADDR(.bss) - 0xffff800000000000) { *(.bss*) *(COMMON) } :data
  . = ALIGN(4096);
  probe_image_end = .;
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note.GNU-stack) *(.eh_frame*) }
}
probe_physical_start = _start - 0xffff800000000000;
