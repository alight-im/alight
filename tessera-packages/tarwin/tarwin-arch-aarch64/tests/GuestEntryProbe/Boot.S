/*
 * Bare-metal execution probe for the aarch64 hypervisor guest entry and
 * exit. It runs at EL2 on QEMU's virt machine, publishes the VHE host regime
 * the composition uses (HCR_EL2 E2H, TGE and RW) and runs the real
 * tarwin_aarch64_guest_run from Entry.S twice against one guest with no
 * stage-two translation, so the guest's code is the probe's own:
 *
 *   1. a synchronous exit: the guest inverts all thirty-one integer
 *      registers and executes hvc #0, which the exit must report with the
 *      exact hypervisor-call syndrome at the vector table's lower-EL
 *      synchronous slot;
 *   2. an asynchronous exit: resumed where the link already points, the
 *      guest increments all thirty-one registers and spins until the host's
 *      EL2 physical timer interrupt, routed to EL2 through HCR_EL2.IMO,
 *      ends the run at the lower-EL IRQ slot.
 *
 * After each run the probe checks the guest registers, stack pointers, link,
 * SPSR and HCR the routine wrote back, that every callee-saved host
 * register, the stack pointer, VBAR_EL2 and the host HCR came back exactly,
 * and that no guest value is left in a caller-saved register. The second
 * run takes the section 25.8 branch-loop predictor overwrite at entry and
 * exit and must come back exactly the same. Semihosting is only the
 * harness's output and exit mechanism, executed at EL2 by the terminal
 * paths; the code under test is Entry.S.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

/* The host VHE regime: E2H (34), RW (31) and TGE (27). The guest runs with
 * the same minus TGE, plus IMO (4) for the asynchronous run. */
.equ PROBE_HOST_HCR_LO, (1 << 27) | (1 << 31)
.equ PROBE_GUEST_HCR_LO, (1 << 31)
.equ PROBE_GUEST_HCR_IMO, (1 << 4)
/* EC 0b010110 hypervisor call from AArch64, IL set, immediate zero. */
.equ PROBE_ESR_HVC64, (0x16 << 26) | (1 << 25)
/* SPSR values: EL1h with every DAIF exception masked for the synchronous
 * run; EL1h with only the interrupt mask clear for the timer run. */
.equ PROBE_SPSR_SYNC, 0x3c5
.equ PROBE_SPSR_IRQ, 0x345
/* The branch-loop overwrite form: 256 iterations. */
.equ PROBE_SPECULATION_LOOP, 2 | (256 << 8)
.equ PROBE_TIMER_TICKS, 1000

.macro FAIL_UNLESS_EQ a, b, code
    cmp \a, \b
    b.eq 9f
    mov x20, #\code
    b fail
9:
.endm

/* Sentinels the guest run must bring back: x19...x28 are 0x5e00 + n, x29 is
 * 0x6970 and the sp, VBAR and HCR witnesses are copied aside. Clobbers x9
 * and x10 before the call, which the run zeroes anyway. */
.macro SET_SENTINELS
    mov x19, #(0x5e00 + 0)
    mov x20, #(0x5e00 + 1)
    mov x21, #(0x5e00 + 2)
    mov x22, #(0x5e00 + 3)
    mov x23, #(0x5e00 + 4)
    mov x24, #(0x5e00 + 5)
    mov x25, #(0x5e00 + 6)
    mov x26, #(0x5e00 + 7)
    mov x27, #(0x5e00 + 8)
    mov x28, #(0x5e00 + 9)
    mov x29, #0x6970
    adr x9, host_witness
    mov x10, sp
    str x10, [x9, #0]
    mrs x10, vbar_el2
    str x10, [x9, #8]
    mrs x10, hcr_el2
    str x10, [x9, #16]
.endm

/* Immediately after the return, before any caller-saved register is
 * touched: no guest value may be left in one, and every host witness must
 * be exact. x20's sentinel check is the macro's last use of it, because the
 * failure path then takes the register for the code. */
.macro CHECK_HOST code
    cbz x1, 8f
    mov x20, #\code
    b fail
8:
.irp r,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18
    cbz x\r, 8f
    mov x20, #\code
    b fail
8:
.endr
    mov x9, #(0x5e00 + 0)
    FAIL_UNLESS_EQ x19, x9, \code + 1
    mov x9, #(0x5e00 + 2)
    FAIL_UNLESS_EQ x21, x9, \code + 1
    mov x9, #(0x5e00 + 3)
    FAIL_UNLESS_EQ x22, x9, \code + 1
    mov x9, #(0x5e00 + 4)
    FAIL_UNLESS_EQ x23, x9, \code + 1
    mov x9, #(0x5e00 + 5)
    FAIL_UNLESS_EQ x24, x9, \code + 1
    mov x9, #(0x5e00 + 6)
    FAIL_UNLESS_EQ x25, x9, \code + 1
    mov x9, #(0x5e00 + 7)
    FAIL_UNLESS_EQ x26, x9, \code + 1
    mov x9, #(0x5e00 + 8)
    FAIL_UNLESS_EQ x27, x9, \code + 1
    mov x9, #(0x5e00 + 9)
    FAIL_UNLESS_EQ x28, x9, \code + 1
    mov x9, #(0x5e00 + 1)
    cmp x20, x9
    b.eq 8f
    mov x20, #\code + 1
    b fail
8:
    mov x9, #0x6970
    FAIL_UNLESS_EQ x29, x9, \code + 2
    adr x9, host_witness
    ldr x10, [x9, #0]
    mov x11, sp
    FAIL_UNLESS_EQ x11, x10, \code + 3
    ldr x10, [x9, #8]
    mrs x11, vbar_el2
    FAIL_UNLESS_EQ x11, x10, \code + 4
    ldr x10, [x9, #16]
    mrs x11, hcr_el2
    FAIL_UNLESS_EQ x11, x10, \code + 5
.endm

/* x0 holds the state block after a run. Check that guest words 0 to 30 are
 * the expected transform of their 0x1000 + n entry values. Clobbers x9 to
 * x13; the checks run after CHECK_HOST. */
.macro CHECK_GUEST_REGS codebase, inverted, incremented
    mov x11, #0
1:
    mov x10, #(0x1000)
    add x10, x10, x11
.if \inverted
    mvn x10, x10
.endif
.if \incremented
    add x10, x10, #1
.endif
    lsl x12, x11, #3
    ldr x13, [x0, x12]
    FAIL_UNLESS_EQ x13, x10, \codebase
    add x11, x11, #1
    cmp x11, #31
    b.ne 1b
.endm

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1                 /* current-EL exceptions use SPx */
    adr x9, stack_top
    mov sp, x9
    mov x29, xzr

    /* Host VHE regime: E2H selects the EL2&0 translation regime, RW requires
     * AArch64 below EL2 and TGE routes lower-EL exceptions to EL2 while no
     * guest is loaded. Bits 27 and 31 share one 16-bit mov chunk and bit 34
     * is bit 2 of the upper half. */
    mov x9, #PROBE_HOST_HCR_LO
    movk x9, #(1 << 2), lsl #32
    msr hcr_el2, x9
    isb

    /* Publish the per-CPU TPIDR_EL1 control block the run routine reads its
     * speculation overwrite form from: zero, then the branch loop for the
     * second run. */
    adr x9, percpu_control
    str xzr, [x9, #TARWIN_PERCPU_SPECULATION]
    msr tpidr_el1, x9

    /* The timer interrupt of the asynchronous run is a real one through the
     * interrupt controller, not a pending bit planted in the redistributor:
     * the EL2 physical timer's PPI 26 must reach the CPU interface while the
     * guest spins. Enable non-secure affinity routing and Group 1 in the
     * distributor, wake CPU0's redistributor, hand the PPI to non-secure
     * Group 1 at an ordinary priority, enable it, and initialize the local
     * CPU interface with the production routine. The addresses are QEMU
     * virt's. */
    mov x9, #0x08000000           /* GICD */
    mov w10, #((1 << 4) | (1 << 1) | (1 << 0))
    str w10, [x9]
    dsb sy
1:  ldr w10, [x9]
    tst w10, #(1 << 31)           /* RWP */
    b.ne 1b
    mov x9, #0x080a0000           /* CPU0 redistributor */
    ldr w10, [x9, #0x14]          /* GICR_WAKER */
    bic w10, w10, #2
    str w10, [x9, #0x14]
    dsb sy
1:  ldr w10, [x9, #0x14]
    tst w10, #6
    b.ne 1b
    mov x9, #0x080b0000           /* its SGI frame */
    mov w10, #(1 << 26)
    str w10, [x9, #0x80]          /* GICR_IGROUPR0 */
    mov w11, #0xa0                /* ordinary interrupt priority */
    strb w11, [x9, #(0x400 + 26)]
    str w10, [x9, #0x100]         /* GICR_ISENABLER0 */
    dsb sy
    mov x0, #0xf0
    bl tarwin_aarch64_gic_cpu_init
    cmp x0, #1
    b.ne fail_gic

    /* The initial guest state: x0...x30 carry 0x1000 + n, the stack
     * pointers are the guest stack top, the link is the guest entry, the
     * SPSR EL1h with everything masked and the HCR the host regime minus
     * TGE. */
    adr x0, state
    mov x11, #0
1:  mov x10, #(0x1000)
    add x10, x10, x11
    lsl x12, x11, #3
    str x10, [x0, x12]
    add x11, x11, #1
    cmp x11, #31
    b.ne 1b
    adr x10, guest_stack_top
    str x10, [x0, #TARWIN_GUEST_SP_EL0]
    str x10, [x0, #TARWIN_GUEST_SP_EL1]
    adr x10, guest
    str x10, [x0, #TARWIN_GUEST_ELR]
    mov x10, #PROBE_SPSR_SYNC
    str x10, [x0, #TARWIN_GUEST_SPSR]
    mov x10, #PROBE_GUEST_HCR_LO
    movk x10, #(1 << 2), lsl #32
    str x10, [x0, #TARWIN_GUEST_HCR]

    /* 1. Synchronous exit. The timer witnesses bracketing the call are
     * memory, not registers: nothing caller-saved is touched between the
     * return and CHECK_HOST. */
    SET_SENTINELS
    mrs x9, cntvct_el0
    adr x8, round_trip
    str x9, [x8]
    adr x0, state
    bl tarwin_aarch64_guest_run
    cmp x0, #TARWIN_GUEST_EXIT    /* a compare first: the zero scan reads x1 */
    b.eq 1f
    mov x20, #17
    b fail
1:  CHECK_HOST 10
    mrs x9, cntvct_el0
    adr x8, round_trip
    ldr x10, [x8]
    sub x9, x9, x10
    str x9, [x8, #8]

    adr x0, state
    CHECK_GUEST_REGS 20, 1, 0
    ldr x10, [x0, #TARWIN_GUEST_SLOT]
    mov x11, #TARWIN_GUEST_SLOT_SYNC
    FAIL_UNLESS_EQ x10, x11, 21
    ldr x10, [x0, #TARWIN_GUEST_ESR]
    mov x11, #(PROBE_ESR_HVC64 & 0xffff)
    movk x11, #(PROBE_ESR_HVC64 >> 16), lsl #16
    FAIL_UNLESS_EQ x10, x11, 22
    ldr x10, [x0, #TARWIN_GUEST_ELR]
    adr x11, guest_hvc
    add x11, x11, #4              /* a completed hvc links the next word */
    FAIL_UNLESS_EQ x10, x11, 23
    ldr x10, [x0, #TARWIN_GUEST_SPSR]
    mov x11, #PROBE_SPSR_SYNC
    FAIL_UNLESS_EQ x10, x11, 24
    ldr x10, [x0, #TARWIN_GUEST_SP_EL1]
    adr x11, guest_stack_top
    FAIL_UNLESS_EQ x10, x11, 25
    ldr x10, [x0, #TARWIN_GUEST_HCR]
    tbz x10, #34, 1f
    tbnz x10, #27, 1f
    b 2f
1:  mov x20, #26
    b fail
2:
    /* The round trip is timer evidence only: icount makes it deterministic
     * and the bound is about a millisecond of virtual time, which a
     * straight-line switch cannot approach. */
    adr x8, round_trip
    ldr x9, [x8, #8]
    mrs x10, cntfrq_el0
    lsr x10, x10, #10
    cmp x9, x10
    b.ls 3f
    mov x20, #27
    b fail
3:

    /* 2. Asynchronous exit. The link already points past the hvc, so the
     * state resumes untouched. The guest's SPSR now leaves the interrupt
     * mask clear, HCR gains IMO so a physical interrupt routes to EL2, and
     * the speculation word names the branch-loop overwrite. */
    adr x9, percpu_control
    mov x10, #(PROBE_SPECULATION_LOOP & 0xffff)
    movk x10, #(PROBE_SPECULATION_LOOP >> 16), lsl #16
    str x10, [x9, #TARWIN_PERCPU_SPECULATION]
    adr x0, state
    mov x10, #PROBE_SPSR_IRQ
    str x10, [x0, #TARWIN_GUEST_SPSR]
    ldr x10, [x0, #TARWIN_GUEST_HCR]
    orr x10, x10, #PROBE_GUEST_HCR_IMO
    str x10, [x0, #TARWIN_GUEST_HCR]
    mov x9, #PROBE_TIMER_TICKS
    msr cnthp_tval_el2, x9
    mov x9, #1                    /* enable, unmasked */
    msr cnthp_ctl_el2, x9
    isb

    SET_SENTINELS
    adr x0, state
    bl tarwin_aarch64_guest_run
    cmp x0, #TARWIN_GUEST_EXIT
    b.eq 1f
    mov x20, #37
    b fail
1:  mov x9, xzr
    msr cnthp_ctl_el2, x9         /* the timer is host state again */
    CHECK_HOST 30

    adr x0, state
    CHECK_GUEST_REGS 40, 1, 1
    ldr x10, [x0, #TARWIN_GUEST_SLOT]
    mov x11, #TARWIN_GUEST_SLOT_IRQ
    FAIL_UNLESS_EQ x10, x11, 41
    ldr x10, [x0, #TARWIN_GUEST_ESR]
    cbnz x10, 1f
    ldr x10, [x0, #TARWIN_GUEST_FAR]
    cbnz x10, 1f
    ldr x10, [x0, #TARWIN_GUEST_HPFAR]
    cbz x10, 2f
1:  mov x20, #42
    b fail
2:  ldr x10, [x0, #TARWIN_GUEST_ELR]
    adr x11, guest_spin
    FAIL_UNLESS_EQ x10, x11, 43

    adr x1, pass_message
    b finish

fail_gic:
    mov x20, #0x60
    b fail
fail:
    adr x9, failure_number
    mov x10, x20
    mov x11, #3                   /* four hex digits of the check number */
1:  and x12, x10, #0xf
    cmp x12, #10
    b.lo 2f
    add x12, x12, #'a' - '0' - 10
2:  add x12, x12, #'0'
    strb w12, [x9, x11]
    lsr x10, x10, #4
    subs x11, x11, #1
    b.hs 1b
    adr x1, failure_message
    b finish
dead:
    adr x1, dead_message
finish:
    mov x0, #4                    /* semihosting SYS_WRITE0 */
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20                 /* semihosting SYS_EXIT */
    hlt #0xf000
    b .

/* The guest at EL1h: invert every integer register, make the hypervisor
 * call, increment every register once resumed, and spin for the timer. */
.balign 16
guest:
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30
    mvn x\n, x\n
.endr
guest_hvc:
    hvc #0
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30
    add x\n, x\n, #1
.endr
guest_spin:
    b guest_spin

/* Composition symbols Entry.S references but this probe never reaches:
 * vector dispatch is never installed over the run, and there is no thread
 * machinery. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
.globl tarwin_aarch64_thread_work
tarwin_aarch64_thread_work:
    b dead

.section .rodata,"a",@progbits
pass_message: .asciz "AARCH64-GUEST-ENTRY-EXACT"
failure_message: .ascii "AARCH64-GUEST-ENTRY-FAILED check "
failure_number: .ascii "0000"
    .byte 0
dead_message: .asciz "AARCH64-GUEST-ENTRY-FAILED unexpected dispatch"

.section .data,"aw",@progbits
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",@nobits
.balign 16
state: .zero TARWIN_GUEST_SIZE
.balign 16
percpu_control: .zero TARWIN_PERCPU_CONTROL_SIZE
host_witness: .zero 24
round_trip: .zero 16
.balign 16
stack: .zero 16384
stack_top:
.balign 16
guest_stack: .zero 4096
guest_stack_top:
