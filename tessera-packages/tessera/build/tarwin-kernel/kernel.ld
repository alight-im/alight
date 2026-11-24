/* Tarwin kernel link (Tarwin §7.5).
 *
 * The kernel is linked position independent at image base zero. The output
 * sections are exactly the Tessera section inventory a kernel image keeps;
 * each protection class starts on a page boundary (PAGE is supplied with
 * --defsym: 16 KiB on aarch64, 4 KiB on x64 and rv64) so that
 * tarwin-image-link can emit page-separated R-X, R, RELRO and RW segments.
 * The first page holds only the ELF and program headers and is never mapped.
 *
 * Everything a dynamic loader would consume is placed after the image and
 * removed by tarwin-image-link; the only relocations left are relative
 * relocations, which become the image's `.tirload` relative table.
 */
/* The entry symbol is the architecture package's kernel entry, named with -e. */

SECTIONS
{
  /* Boundary symbols are defined inside output sections so that they are
   * section relative: the linker then resolves every reference to them
   * relative to the program counter instead of through a global offset
   * table. */
  . = PAGE;
  .text : {
    __tarwin_image_code_start = .;
    KEEP(*(.text.tarwin_entry .text.tarwin_rv64_entry))
    /* The entry a failed stack guard takes follows the entry assembly, not
     * a compiled function. A function's last instruction can be its call
     * of __stack_chk_fail, which the stack-depth check reads as running on
     * into whatever is placed next; were that this entry or the function
     * it calls, every such
     * function of the panic path would close a cycle through the panic. */
    *(.text.tarwin_stack_check_failed .text.*tarwinStackCheckFailed*)
    *(.text .text.*)
  }

  . = ALIGN(PAGE);
  .rodata : {
    __tarwin_image_code_end = .;
    *(.rodata .rodata.* .srodata .srodata.*)
    *(.swift_modhash)
  }

  . = ALIGN(PAGE);
  .data.rel.ro : {
    __tarwin_image_read_only_end = .;
    *(.data.rel.ro .data.rel.ro.*)
    . = ALIGN(8);
    /* Where the compiler reaches a symbol through the global offset table
     * (the stack protector's guard on aarch64 and rv64), the table is part
     * of the relocated read-only data. Its entries hold virtual addresses;
     * the bootstrap rebases them while it runs at the physical placement. */
    __tarwin_image_got_start = .;
    *(.got .got.plt)
    . = ALIGN(8);
    __tarwin_image_got_end = .;
  }

  . = ALIGN(PAGE);
  .data : {
    __tarwin_image_relocated_end = .;
    /* The stack protector's guard word; the bootstrap fills it from the
     * boot entropy before any protected frame can return. */
    __stack_chk_guard = .;
    QUAD(0)
    *(.data .data.* .sdata .sdata.*)
    . = ALIGN(8);
  }
  .bss (NOLOAD) : {
    *(.sbss .sbss.* .bss .bss.* COMMON)
    /* Storage the bootstrap owns before any allocator exists: the first
     * translation tables, the record handed from the physical to the
     * virtual stage, the first thread's machine contexts and its stacks. */
    . = ALIGN(PAGE);
    __tarwin_boot_tables = .;
    . += 96 * PAGE;
    __tarwin_boot_tables_end = .;
    __tarwin_boot_record = .;
    . += PAGE;
    /* The boot processor's control block and descriptor tables. */
    __tarwin_boot_cpu = .;
    . += 3 * PAGE;
    __tarwin_boot_contexts = .;
    . += 0x20000;
    __tarwin_boot_contexts_end = .;
    __tarwin_boot_shadow_stack = .;
    . += 0x4000;
    __tarwin_boot_shadow_stack_top = .;
    __tarwin_boot_thread_stack = .;
    . += 0x10000;
    __tarwin_boot_thread_stack_top = .;
    __tarwin_boot_exception_stack = .;
    . += 0x10000;
    __tarwin_boot_exception_stack_top = .;
    __tarwin_image_end = .;
  }
  ASSERT(__tarwin_image_end % PAGE == 0, "kernel image ends on a page boundary")

  /* Dynamic-loader apparatus of the intermediate link; not part of the
   * kernel image. */
  . += PAGE;
  .rela.dyn : { *(.rela.*) }
  .dynsym : { *(.dynsym) }
  .dynstr : { *(.dynstr) }
  .hash : { *(.hash) }
  .gnu.hash : { *(.gnu.hash) }
  .dynamic : { *(.dynamic) }

  /DISCARD/ : {
    *(.eh_frame .eh_frame_hdr .note.* .comment .llvm_addrsig)
    *(.riscv.attributes .ARM.attributes .ARM.exidx*)
    *(.swift1_autolink_entries)
  }
}
