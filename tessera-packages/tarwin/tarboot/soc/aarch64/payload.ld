/* tarboot raw payload image for aarch64: one flat, position-independent
   image linked at zero. Entry.S relocates it in place. */
ENTRY(_start)
SECTIONS
{
  . = 0;
  .text : { KEEP(*(.text.head)) *(.text .text.*) }
  .rodata : ALIGN(16) { *(.rodata .rodata.*) *(.srodata .srodata.*) }
  .data.rel.ro : ALIGN(16) { *(.data.rel.ro .data.rel.ro.*) }
  .got : ALIGN(16) { *(.got .got.*) }
  .rela.dyn : ALIGN(8) {
    tarboot_rela_start = .;
    *(.rela .rela.*)
    tarboot_rela_end = .;
  }
  .data : ALIGN(16) { *(.data .data.*) *(.sdata .sdata.*) }
  . = ALIGN(4096);
  tarboot_file_end = .;
  .bss (NOLOAD) : ALIGN(4096) {
    tarboot_bss_start = .;
    *(.bss .bss.*) *(.sbss .sbss.*) *(COMMON)
    . = ALIGN(4096);
    tarboot_arena_start = .;
    . += 0x400000;
    tarboot_arena_end = .;
    tarboot_bss_end = .;
    . += 0x80000;
    tarboot_stack_top = .;
  }
  tarboot_image_end = .;
  tarboot_image_bytes = tarboot_image_end - _start;
  /DISCARD/ : {
    *(.comment) *(.note .note.*) *(.eh_frame .eh_frame_hdr) *(.dynsym .dynstr .dynamic .hash .gnu.hash)
    *(.interp) *(.swift_modhash) *(.ARM.attributes)
  }
}
