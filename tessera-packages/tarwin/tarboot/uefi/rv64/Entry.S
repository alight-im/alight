// tarboot as a UEFI application for rv64 (Tarwin.md sections 6.2 and 6.6;
// decision BO-071).
//
// No toolchain emits PE32+ for RISC-V, so the image is a flat copy of a
// position-independent ELF and this file writes the PE32+ header in front
// of it (application.ld gives the layout). Firmware loads the image
// wherever it likes; its one base relocation block is empty, and the entry
// below applies the ELF relative relocations itself before any other code
// runs.

        .option norvc
        .section .text.head, "ax"
        .globl  tarboot_image_start
tarboot_image_start:
        .ascii  "MZ"
        .fill   58, 1, 0
        .long   pe_header - tarboot_image_start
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
        .long   tarboot_text_end - tarboot_text_start
        .long   tarboot_image_end - tarboot_data_start
        .long   0
        .long   tarboot_efi_entry - tarboot_image_start
        .long   tarboot_text_start - tarboot_image_start
        .quad   0                       // preferred base: none
        .long   0x1000, 0x1000          // section and file alignment
        .short  0, 0, 0, 0, 0, 0
        .long   0
        .long   tarboot_image_end - tarboot_image_start
        .long   tarboot_text_start - tarboot_image_start
        .long   0
        .short  10                      // EFI application
        .short  0
        .quad   0, 0, 0, 0
        .long   0
        .long   6                       // data directories, the last the base relocations
        .quad   0, 0, 0, 0, 0
        .long   tarboot_reloc_start - tarboot_image_start
        .long   12
section_table:
        .ascii  ".text\0\0\0"
        .long   tarboot_text_end - tarboot_text_start
        .long   tarboot_text_start - tarboot_image_start
        .long   tarboot_text_end - tarboot_text_start
        .long   tarboot_text_start - tarboot_image_start
        .long   0, 0
        .short  0, 0
        .long   0x60000020              // code, execute, read
        .ascii  ".reloc\0\0"
        .long   12
        .long   tarboot_reloc_start - tarboot_image_start
        .long   0x1000
        .long   tarboot_reloc_start - tarboot_image_start
        .long   0, 0
        .short  0, 0
        .long   0x42000040              // initialized data, discardable, read
        .ascii  ".data\0\0\0"
        .long   tarboot_image_end - tarboot_data_start
        .long   tarboot_data_start - tarboot_image_start
        .long   tarboot_file_end - tarboot_data_start
        .long   tarboot_data_start - tarboot_image_start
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

// EFI_STATUS tarboot_efi_entry(EFI_HANDLE image, EFI_SYSTEM_TABLE *system)
// Firmware's entry. Applies every R_RISCV_RELATIVE relocation against the
// address the image was loaded at, turns the floating-point and vector
// units on for the compiled code, and runs efi_main. Firmware that runs
// with landing pads enforced calls a landing pad (decision BO-079).
        .balign 4
        .globl  tarboot_efi_entry
tarboot_efi_entry:
        .option push
        .option norvc
        auipc   zero, 0                 // lpad 0
        .option pop
        addi    sp, sp, -16
        sd      ra, 8(sp)
        lla     t0, tarboot_image_start
        lla     t1, tarboot_rela_start
        lla     t2, tarboot_rela_end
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

// noreturn tarboot_stop(void)
        .balign 4
        .globl  tarboot_stop
tarboot_stop:
        csrw    sie, zero
        csrci   sstatus, 2
1:      wfi
        j       1b

// One CSR read that may trap, with interrupts held off while stvec is
// borrowed from firmware: the handler steps past the pair at 1:, leaving a0
// as it was before the read. stvec and the interrupt enable are restored.
        .macro  guarded_read csr, value
        csrrci  t3, sstatus, 2
        csrr    t2, stvec
        lla     t0, 3f
        csrw    stvec, t0
        .option push
        .option norvc
1:      csrr    t1, \csr
        \value
        .option pop
2:      csrw    stvec, t2
        andi    t3, t3, 2
        csrs    sstatus, t3
        ret
        .balign 4
3:      lla     t0, 2b
        csrw    sepc, t0
        li      t0, 1 << 8              // return to S-mode
        csrs    sstatus, t0
        sret
        .endm

// uint64_t tarboot_vlenb(void): this hart's vector register length in
// bytes, or 0 when the hart has no vector registers to read.
        .globl  tarboot_vlenb
tarboot_vlenb:
        li      a0, 0
        guarded_read 0xc22, "mv a0, t1"

// uint64_t tarboot_hypervisor_mode(void)
// Nonzero when this hart runs in HS-mode. hstatus exists only there: in
// plain S-mode and in a guest's VS-mode reading it traps.
        .globl  tarboot_hypervisor_mode
tarboot_hypervisor_mode:
        li      a0, 0
        guarded_read 0x600, "li a0, 1"

// void tarboot_entry_state(uint64_t words[2]): satp, sstatus.
        .globl  tarboot_entry_state
tarboot_entry_state:
        csrr    t0, satp
        sd      t0, 0(a0)
        csrr    t0, sstatus
        sd      t0, 8(a0)
        ret

// void tarboot_sbi(uint64_t extension, uint64_t function, uint64_t a,
//     uint64_t b, uint64_t c, int64_t result[2])
// The SBI calling convention: a7 extension, a6 function, a0... arguments;
// the call returns its error in a0 and its value in a1 and preserves every
// other register. result[0] = error, result[1] = value.
        .globl  tarboot_sbi
tarboot_sbi:
        mv      a7, a0
        mv      a6, a1
        mv      a0, a2
        mv      a1, a3
        mv      a2, a4
        ecall
        sd      a0, 0(a5)
        sd      a1, 8(a5)
        ret

// Entry point handed to SBI HSM hart_start for one other hart; a0 = hart
// ID, a1 = uint64_t words[11]. The hart starts with satp = 0 at this
// physical address, which firmware maps one to one. It records its vlenb in
// word 0 and its supervisor control-flow integrity in words 2 to 10
// (../../soc/rv64/Integrity.S), publishes word 1 = 1 and stops itself again. It uses no stack and
// never returns: section 6.6 has every other hart stopped through HSM at
// kernel entry.
        .balign 4
        .globl  tarboot_secondary_probe
tarboot_secondary_probe:
        csrw    sie, zero
        csrci   sstatus, 2
        lla     t0, 2f
        csrw    stvec, t0               // no vector registers: vlenb stays 0
        li      t0, 1 << 9
        csrs    sstatus, t0
        li      t1, 0
        .option push
        .option norvc
        csrr    t1, 0xc22
        .option pop
        .balign 4
2:      sd      t1, 0(a1)
        lla     t0, tarboot_stop
        csrw    stvec, t0
        mv      s1, a1                  // SBI calls return in a0 and a1
        addi    a0, s1, 16
        call    tarboot_supervisor_integrity
        li      t0, 1
        sd      t0, 8(s1)
        fence   rw, rw
        li      a7, 0x48534d            // HSM
        li      a6, 1                   // hart_stop
        ecall
        .balign 4
1:      wfi
        j       1b

// uint64_t tarboot_secondary_entry(void): physical address of the probe.
        .globl  tarboot_secondary_entry
tarboot_secondary_entry:
        lla     a0, tarboot_secondary_probe
        ret

// void tarboot_leave_translation(void)
// After ExitBootServices: interrupts off, traps stop the hart, and
// firmware's one-to-one translation is dropped, so the code that follows
// runs on physical addresses as section 6.6 has the kernel entered.
        .globl  tarboot_leave_translation
tarboot_leave_translation:
        csrw    sie, zero
        csrci   sstatus, 2
        lla     t0, tarboot_stop
        csrw    stvec, t0
        csrw    satp, zero
        sfence.vma
        ret

// noreturn tarboot_enter_kernel(uint64_t entry, uint64_t tbib, uint64_t hart)
// Section 6.6: a0 = hart ID, a1 = boot information block, satp = 0,
// interrupts disabled. The instruction cache is synchronized with the image
// just written before it is entered. The jump is through t1, which is no
// link register: where landing pads are enforced the hart itself refuses an
// entry that is not one (decision BO-079).
        .globl  tarboot_enter_kernel
tarboot_enter_kernel:
        csrw    sie, zero
        csrci   sstatus, 2
        fence.i
        mv      t1, a0
        mv      a0, a2
        li      a2, 0
        li      a3, 0
        li      fp, 0
        li      ra, 0
        jr      t1

// uint32_t tarboot_read32(uint64_t address): one aligned 32-bit load.
        .globl  tarboot_read32
tarboot_read32:
        lwu     a0, 0(a0)
        ret

#include "../../soc/rv64/Integrity.S"

// const void *tarboot_trust_blob(uint64_t which, uint64_t *bytes)
// The enrolled trust material this image was built with (build.sh):
// 0 = release root, 1 = platform root, 2 = revocation list. An absent root
// is an empty blob.
        .globl  tarboot_trust_blob
tarboot_trust_blob:
        lla     t0, tarboot_trust_table
        slli    a0, a0, 4
        add     t0, t0, a0
        ld      a0, 0(t0)
        ld      t1, 8(t0)
        sub     t1, t1, a0
        sd      t1, 0(a1)
        ret

        .section .data.rel.ro, "aw"
        .balign 16
tarboot_trust_table:
        .quad   1f, 2f
        .quad   3f, 4f
        .quad   5f, 6f
        .section .rodata, "a"
        .balign 16
1:      .incbin "release-root.der"
2:      .balign 16
3:      .incbin "platform-root.der"
4:      .balign 16
5:      .incbin "revocations.bin"
6:
