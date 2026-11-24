/* The new kernel of the probe: a static position-independent link in the
 * shape the kernel's linker (`linkKernelImage`) converts into a kernel
 * image: image base zero, code above the first page, each protection class
 * on its own pages. */
ENTRY(_start)
SECTIONS {
  . = 0x4000;
  .text : { KEEP(*(.text.boot)) *(.text .text.*) }
  . = ALIGN(16384);
  .rodata : { *(.rodata .rodata.*) *(.srodata .srodata.*) }
  . = ALIGN(16384);
  .data.rel.ro : { *(.data.rel.ro .data.rel.ro.*) *(.got .got.*) }
  . = ALIGN(16384);
  .data : { QUAD(0) *(.data .data.*) *(.sdata .sdata.*) }
  .bss : {
    *(.bss .bss.*) *(.sbss .sbss.*) *(COMMON)
    . = ALIGN(16384);
    probe_image_end_symbol = .;
  }
  . = ALIGN(16384);
  .rela.dyn : { *(.rela .rela.*) }
  . = ALIGN(16384);
  .dynamic : { *(.dynamic) }
  .dynsym : { *(.dynsym) }
  .dynstr : { *(.dynstr) }
  .hash : { *(.hash) }
  .gnu.hash : { *(.gnu.hash) }
  ASSERT(_start == 0x4000, "Boot.S computes the image base from _start at 0x4000")
  /DISCARD/ : {
    *(.comment) *(.note .note.*) *(.eh_frame .eh_frame_hdr) *(.interp) *(.swift_modhash)
    *(.ARM.attributes) *(.riscv.attributes)
  }
}
