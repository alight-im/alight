ENTRY(user_start)
SECTIONS {
  /* Nothing may precede the header at the image base. */
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note*) }
  . = 0x40600000;
  /* The image header, for the process to read what the kernel left in it. */
  probe_image_header = .;
  .text : {
    *(.text.start)
    /* LibTessera's registered code range (Tarwin section 10.1): the gate
     * object holds the image's only in-library system-call instruction. */
    library_code_begin = .;
    *gate.o(.text*)
    library_code_end = .;
    *(.text*)
  }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) *(.bss*) *(COMMON) }
}
