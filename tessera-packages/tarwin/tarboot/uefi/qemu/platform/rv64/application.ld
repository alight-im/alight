/* the QEMU platform stand-in as a UEFI application for rv64 (decision BO-071): linked as a
 * position-independent ELF at address 0 and copied out flat, so every
 * address here is an offset into the PE32+ image whose header Entry.S
 * writes. Three sections, each a whole number of pages in file and memory:
 * .text (code and constants), .reloc (one empty base relocation block) and
 * .data (everything written, the ELF relative relocations Entry.S applies,
 * and zero-initialized storage past the end of the file). */
ENTRY(platform_efi_entry)
SECTIONS
{
  . = 0;
  .head : { KEEP(*(.text.head)) }
  . = ALIGN(4096);
  platform_text_start = .;
  .text : { *(.text .text.*) }
  .rodata : ALIGN(16) { *(.rodata .rodata.*) *(.srodata .srodata.*) }
  . = ALIGN(4096);
  platform_text_end = .;
  platform_reloc_start = .;
  .reloc : { KEEP(*(.reloc)) }
  . = ALIGN(4096);
  platform_data_start = .;
  .data.rel.ro : { *(.data.rel.ro .data.rel.ro.*) }
  .got : ALIGN(16) { *(.got .got.*) }
  .rela.dyn : ALIGN(8) {
    platform_rela_start = .;
    *(.rela .rela.*)
    platform_rela_end = .;
  }
  .data : ALIGN(16) { *(.data .data.*) *(.sdata .sdata.*) . = ALIGN(4096); }
  platform_file_end = .;
  .bss (NOLOAD) : ALIGN(4096) {
    *(.bss .bss.*) *(.sbss .sbss.*) *(COMMON)
    . = ALIGN(4096);
  }
  platform_image_end = .;
  /DISCARD/ : {
    *(.comment) *(.note .note.*) *(.eh_frame .eh_frame_hdr) *(.dynsym .dynstr .dynamic .hash .gnu.hash)
    *(.interp) *(.swift_modhash) *(.riscv.attributes)
  }
}
