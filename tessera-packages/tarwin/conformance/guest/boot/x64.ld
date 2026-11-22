ENTRY(_start)
PHDRS { text PT_LOAD FLAGS(5); data PT_LOAD FLAGS(6); note PT_NOTE FLAGS(4); }
SECTIONS {
  . = 0x200000;
  .note.Xen : { KEEP(*(.note.Xen)) } :text :note
  .text : { KEEP(*(.text.boot)) *(.text .text.*) } :text
  .rodata : { *(.rodata .rodata.* .data.rel.ro .data.rel.ro.* .got .got.*) } :text
  .data ALIGN(0x1000) : { *(.data .data.*) } :data
  /* The entry stub fills the page tables before it can zero .bss, so they
     live outside the range the stub clears. QEMU zeroes guest RAM. */
  .pagetables ALIGN(0x1000) (NOLOAD) : { *(.pagetables) } :data
  .bss ALIGN(16) (NOLOAD) : {
    __bss_start = .;
    *(.bss .bss.*) *(COMMON)
    . = ALIGN(16);
    __bss_end = .;
  } :data
  . = ALIGN(0x1000);
  . += 0x100000;
  __stack_top = .;
  __heap_start = .;
  /DISCARD/ : { *(.comment) *(.eh_frame*) *(.swift_modhash) }
}
