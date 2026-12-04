ENTRY(_start)
PHDRS { text PT_LOAD FLAGS(5); data PT_LOAD FLAGS(6); note PT_NOTE FLAGS(4); }
SECTIONS {
  . = 0x200000;
  .note.Xen : { KEEP(*(.note.Xen)) } :text :note
  .text : { KEEP(*(.text.boot)) *(.text .text.*) } :text
  .rodata : { *(.rodata .rodata.* .data.rel.ro .data.rel.ro.* .got .got.*) } :text
  .data ALIGN(0x1000) : { *(.data .data.*) } :data
  /* The entry stub fills these before it can zero .bss; QEMU zeroes RAM. */
  .pagetables ALIGN(0x1000) (NOLOAD) : { *(.pagetables) } :data
  .bss ALIGN(16) (NOLOAD) : {
    __bss_start = .;
    *(.bss .bss.*) *(COMMON)
    . = ALIGN(16);
    __bss_end = .;
  } :data
  . = ALIGN(0x1000);
  /* The whole-module volume path exceeds 64 KiB of x64 frames. */
  . += 0x100000;
  guest_stack_top = .;
  /DISCARD/ : { *(.comment) *(.eh_frame*) *(.swift_modhash) }
}
