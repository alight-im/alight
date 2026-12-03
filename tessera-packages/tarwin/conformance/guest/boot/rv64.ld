ENTRY(_start)
PHDRS { text PT_LOAD FLAGS(5); data PT_LOAD FLAGS(6); }
SECTIONS {
  /* OpenSBI's dynamic firmware occupies 0x80000000 and jumps here. */
  . = 0x80200000;
  .text : { KEEP(*(.text.boot)) *(.text .text.*) } :text
  .rodata : { *(.rodata .rodata.* .srodata .srodata.* .data.rel.ro .data.rel.ro.* .got .got.*) } :text
  .data ALIGN(0x1000) : {
    *(.data .data.*)
    __global_pointer$ = . + 0x800;
    *(.sdata .sdata.*)
  } :data
  .bss ALIGN(16) (NOLOAD) : {
    __bss_start = .;
    *(.sbss .sbss.*) *(.bss .bss.*) *(COMMON)
    . = ALIGN(16);
    __bss_end = .;
  } :data
  . = ALIGN(0x1000);
  . += 0x100000;
  __stack_top = .;
  __heap_start = .;
  /DISCARD/ : { *(.comment) *(.note*) *(.eh_frame*) *(.swift_modhash) *(.riscv.attributes) }
}
