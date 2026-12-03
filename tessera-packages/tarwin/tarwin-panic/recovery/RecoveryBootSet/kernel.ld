/* Static position-independent link of the recovery kernel, in the shape
   tarwin-image-link converts: image base zero, code above the first page,
   each protection class on its own pages. The boundary symbols are defined
   inside output sections so that every reference to them is relative to the
   program counter. PAGE comes from --defsym. */
ENTRY(_start)
SECTIONS
{
  . = PAGE;
  .text : { KEEP(*(.text.startup)) *(.text .text.*) }
  . = ALIGN(PAGE);
  .rodata : { recovery_text_end = .; *(.rodata .rodata.* .srodata .srodata.*) }
  . = ALIGN(PAGE);
  .data.rel.ro : { *(.data.rel.ro .data.rel.ro.*) *(.got .got.*) }
  . = ALIGN(PAGE);
  .data : { recovery_relro_end = .; QUAD(0) *(.data .data.* .sdata .sdata.*) }
  .bss (NOLOAD) : {
    . = ALIGN(16);
    recovery_bss_start = .;
    *(.sbss .sbss.* .bss .bss.*) *(COMMON)
    . = ALIGN(PAGE);
    recovery_image_end = .;
  }
  . = ALIGN(PAGE);
  .rela.dyn : { *(.rela .rela.*) }
  . = ALIGN(PAGE);
  .dynamic : { *(.dynamic) }
  .dynsym : { *(.dynsym) }
  .dynstr : { *(.dynstr) }
  .hash : { *(.hash) }
  .gnu.hash : { *(.gnu.hash) }
  ASSERT(_start == PAGE, "the entry computes the image base from _start one page in")
  /DISCARD/ : {
    *(.comment) *(.note .note.*) *(.eh_frame .eh_frame_hdr) *(.interp) *(.swift_modhash)
    *(.ARM.attributes) *(.riscv.attributes) *(.llvm_addrsig) *(.swift1_autolink_entries)
  }
}
