// What one rv64 hart can say about control-flow integrity in supervisor
// mode (Tarwin.md section 5.1, "Zicfiss and Zicfilp in supervisor mode";
// decision BO-076). Shared by the raw payload and the UEFI application.
//
// Landing pads and shadow stacks are switched for supervisor mode by
// menvcfg.LPE and menvcfg.SSE, which only machine mode reads or writes. A
// supervisor can see whether they are in force, and can ask firmware that
// has the SBI firmware-features extension (FWFT) to switch them.
//
// void tarboot_supervisor_integrity(uint64_t words[9])
//
//   words[0]  bit 0: landing pads are enforced; bit 1: shadow stacks are
//             enabled
//   words[1]  error of base probe_extension(FWFT); words[2] its value
//   words[3]  error of FWFT get(LANDING_PAD); words[4] its value;
//             words[5] error of FWFT set(LANDING_PAD, 0, no flags), called
//             only when get answered zero: it changes nothing and fails
//             when the feature is locked
//   words[6], words[7], words[8]: the same for SHADOW_STACK
//
// A word whose call was not made is all ones. Nothing is switched on here:
// that is the kernel's first act on each hart (section 6.7).
//
// The routine is a leaf that uses no stack, so a hart started for the probe
// alone can call it. It runs with supervisor interrupts masked and borrows
// stvec; sstatus, stvec and senvcfg are left as found, while sepc, scause
// and stval are not. Clobbers a0 to a7 and t0 to t6.

        .text
        .option push
        .option norvc
        .balign 4
        .globl  tarboot_supervisor_integrity
tarboot_supervisor_integrity:
        mv      t6, a0
        csrr    a5, sstatus
        csrci   sstatus, 2
        csrr    a4, stvec

        // Landing pads: a jump through a register that is neither a link
        // register nor x7 expects a landing pad; the instruction at 1: is
        // not one, so the jump ends in the software-check exception (cause
        // 18, stval 2) exactly when pads are enforced.
        li      a3, 0
        lla     t0, 2f
        csrw    stvec, t0
        lla     t1, 1f
        jr      t1
        .balign 4
1:      j       3f
        .balign 4
2:      csrr    t0, scause
        li      t1, 18
        bne     t0, t1, 3f
        csrr    t0, stval
        li      t1, 2
        bne     t0, t1, 3f
        li      a3, 1

        // Shadow stacks: senvcfg.SSE is read-only zero unless menvcfg.SSE
        // is set. A hart where senvcfg itself traps has neither.
3:      lla     t0, 4f
        csrw    stvec, t0
        csrr    t0, 0x10a               // senvcfg
        li      t1, 8
        csrs    0x10a, t1
        csrr    t1, 0x10a
        csrw    0x10a, t0
        andi    t1, t1, 8
        srli    t1, t1, 2
        or      a3, a3, t1
        .balign 4
4:      sd      a3, 0(t6)

        li      t0, -1
        sd      t0, 24(t6)
        sd      t0, 32(t6)
        sd      t0, 40(t6)
        sd      t0, 48(t6)
        sd      t0, 56(t6)
        sd      t0, 64(t6)
        li      a7, 0x10                // base
        li      a6, 3                   // probe_extension
        li      a0, 0x46574654          // FWFT
        ecall
        sd      a0, 8(t6)
        sd      a1, 16(t6)
        bnez    a0, 7f
        beqz    a1, 7f

        li      t3, 1                   // LANDING_PAD, then SHADOW_STACK
        addi    t4, t6, 24
5:      li      a7, 0x46574654
        li      a6, 1                   // get
        mv      a0, t3
        ecall
        sd      a0, 0(t4)
        sd      a1, 8(t4)
        bnez    a0, 6f
        bnez    a1, 6f
        li      a7, 0x46574654
        li      a6, 0                   // set: off stays off, unless locked
        mv      a0, t3
        li      a1, 0
        li      a2, 0
        ecall
        sd      a0, 16(t4)
6:      addi    t4, t4, 24
        addi    t3, t3, 1
        li      t0, 3
        bne     t3, t0, 5b

7:      csrw    stvec, a4
        csrw    sstatus, a5             // also the expected-landing-pad state a trap saved
        ret
        .option pop
