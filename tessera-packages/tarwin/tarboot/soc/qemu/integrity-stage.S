// A boot chain stage that enters tarboot with landing pads and shadow
// stacks in force for supervisor mode (Tarwin.md section 5.1; decisions
// BO-076, BO-079). QEMU only, and not part of tarboot: on a device the
// chain's machine-mode firmware sets menvcfg.LPE and menvcfg.SSE itself;
// here QEMU's SBI firmware enters this stage instead of tarboot, the stage
// asks it for both through the firmware-features extension (FWFT), and
// then jumps to tarboot as a later stage of a chain would, through a
// register that is no link register, so the hart demands a landing pad of
// tarboot's first instruction.
//
// Entered in supervisor mode with a0 = hart ID and a1 = device tree, both
// handed on. TARBOOT_BASE is where run.sh loaded tarboot's image. Firmware
// that refuses either feature ends the run: the stage says so on the SBI
// debug console and shuts the machine down.

        .option norvc
        .text
        .globl  _start
_start:
        mv      s0, a0
        mv      s1, a1
        li      s2, 1                   // LANDING_PAD, then SHADOW_STACK
1:      li      a7, 0x46574654          // FWFT
        li      a6, 0                   // set
        mv      a0, s2
        li      a1, 1
        li      a2, 0                   // not locked: the kernel may ask again
        ecall
        bnez    a0, 2f
        addi    s2, s2, 1
        li      t0, 3
        bne     s2, t0, 1b
        mv      a0, s0
        mv      a1, s1
        li      t1, TARBOOT_BASE
        jr      t1

2:      lla     s3, refused
3:      lbu     a0, 0(s3)
        beqz    a0, 4f
        li      a7, 0x4442434e          // debug console
        li      a6, 2                   // write byte
        ecall
        addi    s3, s3, 1
        j       3b
4:      li      a7, 0x53525354          // system reset
        li      a6, 0
        li      a0, 0                   // shutdown
        li      a1, 0
        ecall
5:      wfi
        j       5b

refused:
        .asciz  "integrity stage: firmware switched landing pads or shadow stacks on for no supervisor\n"
