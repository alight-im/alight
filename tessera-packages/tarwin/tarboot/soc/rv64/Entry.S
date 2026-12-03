// tarboot raw payload entry for rv64 SoC boot chains (Tarwin.md section 6.2;
// decisions BO-054, BO-068).
//
// The chain (SBI firmware, or a loader after it) loads the flat image
// anywhere 2 MiB aligned in RAM and jumps to its first byte in supervisor
// mode with satp = 0, a0 = this hart's ID and a1 = physical address of the
// flattened device tree. The first 64 bytes are the RISC-V boot image
// header, so chains that load "a RISC-V Image" (U-Boot booti, QEMU -kernel)
// need nothing Tarwin-specific to start it.
//
// The image is position independent: this code runs before relocation and
// uses only PC-relative addressing; it applies the image's own
// R_RISCV_RELATIVE records and then calls Swift.
//
// A chain may enter with landing pads enforced in supervisor mode
// (menvcfg.LPE; section 5.1, decision BO-079). The image then runs as any
// other code does there: its first instruction and every function whose
// address it stores or passes begin with a landing pad of label 0, and
// build.sh compiles the Swift code the same way. Where pads are not
// enforced a landing pad does nothing.

        .option norvc
        .section .text.head, "ax"
        .globl  _start
_start:
        auipc   zero, 0                 // lpad 0: a chain may jump here expecting one
        j       tarboot_reset
        .quad   0x200000                // load offset from the start of RAM
        .quad   tarboot_image_bytes     // image size including .bss and stack
        .quad   0                       // little-endian
        .long   2                       // header version 0.2
        .long   0
        .quad   0
        .ascii  "RISCV\0\0\0"
        .ascii  "RSC\x05"
        .long   0

tarboot_reset:
        csrw    sie, zero
        csrci   sstatus, 2              // SIE off: no supervisor interrupts
        lla     t0, tarboot_stop
        csrw    stvec, t0               // any trap before the probe stops
        csrr    t0, satp
        bnez    t0, tarboot_stop        // section 6.6: translation is bare

        // Compiled Swift uses the floating-point registers for copies and
        // the hart probe reads vlenb: FS and VS leave the Off state.
        li      t0, (1 << 13) | (1 << 9)
        csrs    sstatus, t0

        lla     sp, tarboot_stack_top
        mv      s0, a0
        mv      s1, a1

        lla     t0, tarboot_bss_start
        lla     t1, tarboot_bss_end
1:      bgeu    t0, t1, 2f
        sd      zero, 0(t0)
        addi    t0, t0, 8
        j       1b

2:      lla     s2, _start              // load bias: the image links at zero
        lla     t0, tarboot_rela_start
        lla     t1, tarboot_rela_end
        li      t5, 3                   // R_RISCV_RELATIVE
3:      bgeu    t0, t1, 4f
        ld      t2, 0(t0)
        ld      t3, 8(t0)
        ld      t4, 16(t0)
        addi    t0, t0, 24
        bne     t3, t5, tarboot_stop    // any other record is a build error
        add     t4, t4, s2
        add     t2, t2, s2
        sd      t4, 0(t2)
        j       3b

4:      lla     t0, tarboot_boot_hart
        sd      s0, 0(t0)
        mv      a0, s1
        mv      a1, s2
        lla     a2, tarboot_image_end
        lla     a3, tarboot_arena_start
        lla     a4, tarboot_arena_end
        li      fp, 0
        li      ra, 0
        call    tarboot_payload_main

        .balign 4
        .globl  tarboot_stop
tarboot_stop:
        csrw    sie, zero
        csrci   sstatus, 2
5:      wfi
        j       5b

        .text
        .option rvc

// uint64_t tarboot_boot_hart_id(void): a0 as the chain passed it.
        .globl  tarboot_boot_hart_id
tarboot_boot_hart_id:
        lla     a0, tarboot_boot_hart
        ld      a0, 0(a0)
        ret

// One CSR read that may trap: the handler steps to the instruction after
// the pair at 1:, leaving a0 as it was before the read. stvec is restored.
        .macro  guarded_read csr
        csrr    t2, stvec
        lla     t0, 3f
        csrw    stvec, t0
        .option push
        .option norvc
1:      csrr    t1, \csr
        mv      a0, t1
        .option pop
2:      csrw    stvec, t2
        ret
        .balign 4
3:      lla     t0, 2b
        csrw    sepc, t0
        sret
        .endm

// uint64_t tarboot_vlenb(void): this hart's vector register length in
// bytes, or 0 when the hart has no vector registers to read.
        .globl  tarboot_vlenb
tarboot_vlenb:
        li      a0, 0
        guarded_read 0xc22

// uint64_t tarboot_hypervisor_mode(void)
// Nonzero when this hart runs in HS-mode. hstatus exists only there: in
// plain S-mode and in a guest's VS-mode reading it traps. In HS-mode the
// result is 1.
        .globl  tarboot_hypervisor_mode
tarboot_hypervisor_mode:
        li      a0, 0
        csrr    t2, stvec
        lla     t0, 3f
        csrw    stvec, t0
        .option push
        .option norvc
        csrr    t1, 0x600               // hstatus
        li      a0, 1
        .option pop
2:      csrw    stvec, t2
        ret
        .balign 4
3:      lla     t0, 2b
        csrw    sepc, t0
        sret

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
// ID, a1 = uint64_t words[11]. The hart records its vlenb in word 0 and
// its supervisor control-flow integrity in words 2 to 10 (Integrity.S),
// publishes word 1 = 1 and stops itself again. It uses no stack and never
// returns: section 6.6 has every other hart stopped through HSM at kernel
// entry.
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

// Device register access: one load or store of exactly the stated width.
        .globl  tarboot_read32
tarboot_read32:
        lwu     a0, 0(a0)
        ret
        .globl  tarboot_write32
tarboot_write32:
        sw      a1, 0(a0)
        ret
        .globl  tarboot_read8
tarboot_read8:
        lbu     a0, 0(a0)
        ret
        .globl  tarboot_write8
tarboot_write8:
        sb      a1, 0(a0)
        ret

#include "Integrity.S"

        .section .bss
        .balign 8
tarboot_boot_hart:
        .quad   0
