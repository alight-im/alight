/* Static position-independent link of the boot-path test kernel, in the
   shape tarwin-image-link converts (decision IM-001): image base zero, code
   above the first page, each protection class on its own pages. */
ENTRY(_start)
SECTIONS
{
  . = 0x4000;
  .text : { KEEP(*(.text.startup)) *(.text .text.*) }
  . = ALIGN(16384);
  .rodata : { *(.rodata .rodata.*) }
  . = ALIGN(16384);
  .data.rel.ro : { *(.data.rel.ro .data.rel.ro.*) *(.got .got.*) }
  . = ALIGN(16384);
  .data : { QUAD(0) *(.data .data.*) }
  .bss : {
    *(.bss .bss.*) *(COMMON)
    . = ALIGN(16);
    . += 0x10000;
    boottest_stack_top = .;
  }
  . = ALIGN(16384);
  .rela.dyn : { *(.rela .rela.*) }
  . = ALIGN(16384);
  .dynamic : { *(.dynamic) }
  .dynsym : { *(.dynsym) }
  .dynstr : { *(.dynstr) }
  .hash : { *(.hash) }
  .gnu.hash : { *(.gnu.hash) }
  ASSERT(_start == 0x4000, "Entry.S computes the image base from _start at 0x4000")
  /DISCARD/ : {
    *(.comment) *(.note .note.*) *(.eh_frame .eh_frame_hdr) *(.interp) *(.swift_modhash)
    *(.ARM.attributes) *(.riscv.attributes)
  }
}
