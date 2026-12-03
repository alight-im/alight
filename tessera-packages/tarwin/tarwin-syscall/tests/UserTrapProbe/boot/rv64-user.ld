ENTRY(user_start)
SECTIONS {
  /* Nothing may precede the header at the image base. */
  /DISCARD/ : { *(.swift_modhash) *(.comment) *(.note*) }
  . = 0x80600000;
  .text : {
    *(.text.start)
    library_code_begin = .;
    *(.text.library)
    library_code_end = .;
    *(.text*)
  }
  .rodata : { *(.rodata*) }
  .data : { *(.data*) *(.bss*) *(COMMON) }
}
