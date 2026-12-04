// The QEMU platform stand-in as a UEFI application for rv64. As tarboot
// itself (decision BO-071), no toolchain emits PE32+ for RISC-V, so the
// image is a flat copy of a position-independent ELF and this file writes
// the PE32+ header in front of it. Firmware loads the image wherever it
// likes; its one base relocation block is empty, and the entry applies the
// ELF relative relocations itself before any other code runs.

        .option norvc
        .section .text.head, "ax"
        .globl  platform_image_start
platform_image_start:
        .ascii  "MZ"
        .fill   58, 1, 0
        .long   pe_header - platform_image_start
pe_header:
        .ascii  "PE\0\0"
        .short  0x5064                  // IMAGE_FILE_MACHINE_RISCV64
        .short  3                       // sections
        .long   0, 0, 0
        .short  section_table - optional_header
        .short  0x0206                  // executable, no line numbers or debug data
optional_header:
        .short  0x020b                  // PE32+
        .byte   0, 0
        .long   platform_text_end - platform_text_start
        .long   platform_image_end - platform_data_start
        .long   0
        .long   platform_efi_entry - platform_image_start
        .long   platform_text_start - platform_image_start
        .quad   0                       // preferred base: none
        .long   0x1000, 0x1000          // section and file alignment
        .short  0, 0, 0, 0, 0, 0
        .long   0
        .long   platform_image_end - platform_image_start
        .long   platform_text_start - platform_image_start
        .long   0
        .short  10                      // EFI application
        .short  0
        .quad   0, 0, 0, 0
        .long   0
        .long   6                       // data directories, the last the base relocations
        .quad   0, 0, 0, 0, 0
        .long   platform_reloc_start - platform_image_start
        .long   12
section_table:
        .ascii  ".text\0\0\0"
        .long   platform_text_end - platform_text_start
        .long   platform_text_start - platform_image_start
        .long   platform_text_end - platform_text_start
        .long   platform_text_start - platform_image_start
        .long   0, 0
        .short  0, 0
        .long   0x60000020              // code, execute, read
        .ascii  ".reloc\0\0"
        .long   12
        .long   platform_reloc_start - platform_image_start
        .long   0x1000
        .long   platform_reloc_start - platform_image_start
        .long   0, 0
        .short  0, 0
        .long   0x42000040              // initialized data, discardable, read
        .ascii  ".data\0\0\0"
        .long   platform_image_end - platform_data_start
        .long   platform_data_start - platform_image_start
        .long   platform_file_end - platform_data_start
        .long   platform_data_start - platform_image_start
        .long   0, 0
        .short  0, 0
        .long   0xc0000040              // initialized data, read, write

// One base relocation block that relocates nothing: page 0, 12 bytes, two
// padding entries.
        .section .reloc, "a"
        .long   0, 12
        .short  0, 0

        .option rvc
        .text

// EFI_STATUS platform_efi_entry(EFI_HANDLE image, EFI_SYSTEM_TABLE *system)
// Firmware's entry. Applies every R_RISCV_RELATIVE relocation against the
// address the image was loaded at, turns the floating-point and vector
// units on for the compiled code, and runs efi_main. Firmware that runs
// with landing pads enforced calls a landing pad (decision BO-079).
        .balign 4
        .globl  platform_efi_entry
platform_efi_entry:
        .option push
        .option norvc
        auipc   zero, 0                 // lpad 0
        .option pop
        addi    sp, sp, -16
        sd      ra, 8(sp)
        lla     t0, platform_image_start
        lla     t1, platform_rela_start
        lla     t2, platform_rela_end
1:      bgeu    t1, t2, 2f
        ld      t3, 8(t1)
        li      t4, 3                   // R_RISCV_RELATIVE
        bne     t3, t4, 3f
        ld      t3, 0(t1)
        ld      t4, 16(t1)
        add     t3, t3, t0
        add     t4, t4, t0
        sd      t4, 0(t3)
        addi    t1, t1, 24
        j       1b
2:      li      t0, (1 << 13) | (1 << 9)
        csrs    sstatus, t0
        call    efi_main
        ld      ra, 8(sp)
        addi    sp, sp, 16
        ret
// A relocation of any other kind cannot be applied: EFI_LOAD_ERROR.
3:      li      a0, 1
        slli    a0, a0, 63
        ori     a0, a0, 1
        ld      ra, 8(sp)
        addi    sp, sp, 16
        ret
