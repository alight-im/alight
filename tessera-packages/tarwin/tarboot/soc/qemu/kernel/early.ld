/* Static position-independent link of a stand-in early image (early.S). */
ENTRY(_start)
SECTIONS
{
  . = 0x4000;
  .text : { KEEP(*(.text.startup)) *(.text .text.*) }
  . = ALIGN(16384);
  .rela.dyn : { *(.rela .rela.*) }
  . = ALIGN(16384);
  .dynamic : { *(.dynamic) }
  .dynsym : { *(.dynsym) }
  .dynstr : { *(.dynstr) }
  .hash : { *(.hash) }
  .gnu.hash : { *(.gnu.hash) }
  /DISCARD/ : { *(.comment) *(.note .note.*) *(.eh_frame .eh_frame_hdr) *(.interp) *(.ARM.attributes) *(.riscv.attributes) }
}
