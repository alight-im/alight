/*
 * Bare-metal execution probe for the aarch64 retired-instruction meter
 * (Tarwin section 27.2). It runs at EL2 on QEMU's virt machine and uses the
 * production indexed PMU accessors of TarwinArchAarch64Asm. The probe
 * discovers an instruction-capable counter while leaving the highest counter
 * to the hard-lockup watchdog, programs it exactly as ArmInstructionMeter
 * does, and proves on the real machine contract: kernel-mode loops retire
 * into the counter, a much longer EL0 loop does not, disabling the counter
 * stops it exactly, and the overflow interrupt stays off. Semihosting is
 * only harness output and exit.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.equ PMCR_ENABLE, (1 << 0)
.equ PMCR_LONG_COUNTERS, (1 << 7)
/* PMEVTYPER bits: architectural event 0x08, P excluding EL1, U excluding
 * EL0 and NSH including the non-secure EL2 kernel. The exact evidence mask
 * is the sixteen event bits and the architected filter byte.
 */
.equ METER_EVENT_TYPE, 0xc8000008
.equ EVENT_TYPE_MASK, 0xff00ffff
.equ SMALL_LOOP, 16
.equ LARGE_LOOP, 20000
.equ KERNEL_DELTA_MIN, 10000
.equ USER_DELTA_MAX, 1000

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* Host VHE regime: E2H (bit 34), RW (31) and TGE (27). TGE makes the
     * probe's user svc reach EL2; without it the exception would target an
     * EL1 this bare machine does not have.
     */
    mov x9, #((1 << 27) | (1 << 31))
    movk x9, #(1 << 2), lsl #32
    msr hcr_el2, x9
    isb

    adr x9, probe_vectors
    msr vbar_el2, x9
    isb

    /* Discovery, exactly ArmInstructionMeterCounter.init with the hard-
     * lockup watchdog's highest implemented counter reserved: an architected
     * PMUv3 train, at least one unreserved general counter and architectural
     * common event 0x08 (instructions retired).
     */
    bl tarwin_aarch64_read_id_aa64dfr0
    ubfx x10, x0, #8, #4           /* ID_AA64DFR0_EL1.PMUVer */
    cmp x10, #1
    b.eq pmu_versioned
    cmp x10, #4
    b.lo absent
    cmp x10, #9
    b.hi absent
pmu_versioned:
    bl tarwin_aarch64_pmu_read_pmcr
    ubfx x10, x0, #11, #5          /* PMCR_EL0.N general counters */
    cmp x10, #2
    b.lo absent                    /* none remains after the watchdog */
    sub x10, x10, #2               /* highest counter below the watchdog */
    mov x20, x10                   /* x20: meter index, probe-wide */
    mov x11, #1
    lsl x19, x11, x10              /* x19: meter counter bit, probe-wide */
    bl tarwin_aarch64_pmu_read_pmceid0
    mov x10, #(1 << 8)
    tst x0, x10
    b.eq absent

    /* Configure, exactly ArmInstructionMeter.configure: user-mode PMU access
     * disabled, the meter counter and interrupt quiesced, overflow evidence
     * cleared and the exact kernel-only instruction-retirement type read back. */
    mov x0, xzr
    bl tarwin_aarch64_pmu_write_pmuserenr
    bl tarwin_aarch64_pmu_read_pmuserenr
    cbnz x0, fail_configure
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmintenclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmovsclr
    mov x0, x20
    mov x1, #0x8
    movk x1, #0xc800, lsl #16
    bl tarwin_aarch64_pmu_write_pmevtyper
    bl tarwin_aarch64_pmu_read_pmcntenset
    tst x0, x19
    b.ne fail_configure
    bl tarwin_aarch64_pmu_read_pmintenset
    tst x0, x19
    b.ne fail_configure
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevtyper
    mov x10, #0xffff
    movk x10, #0xff00, lsl #16
    and x0, x0, x10
    mov x10, #0x8
    movk x10, #0xc800, lsl #16
    cmp x0, x10
    b.ne fail_event_type

    /* Arm, exactly .arm: 32-bit event-counter mode, the meter starts at
     * zero, its overflow interrupt remains off and its counter enable is
     * proved after the global PMU enable. */
    mov x0, x20
    mov x1, xzr
    bl tarwin_aarch64_pmu_write_pmevcntr
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevcntr
    and x0, x0, #0xffffffff
    cbnz x0, fail_arm
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmovsclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmintenclr
    bl tarwin_aarch64_pmu_read_pmintenset
    tst x0, x19
    b.ne fail_arm
    bl tarwin_aarch64_pmu_read_pmcr
    orr x0, x0, #PMCR_ENABLE
    bic x0, x0, #PMCR_LONG_COUNTERS
    bl tarwin_aarch64_pmu_write_pmcr
    bl tarwin_aarch64_pmu_read_pmcr
    tst x0, #PMCR_ENABLE
    b.eq fail_arm
    tst x0, #PMCR_LONG_COUNTERS
    b.ne fail_arm
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenset
    bl tarwin_aarch64_pmu_read_pmcntenset
    tst x0, x19
    b.eq fail_arm

    /* Kernel retirement: increasing the loop by 19,984 iterations must
     * retire tens of thousands of instructions into the meter. Measurement
     * overhead is identical in both rounds and cancels in the difference.
     */
    mov x0, #SMALL_LOOP
    bl measure_kernel
    mov x21, x0
    mov x0, #LARGE_LOOP
    bl measure_kernel
    sub x21, x0, x21
    mov x10, #KERNEL_DELTA_MIN
    cmp x21, x10
    b.lo fail_kernel_count

    /* User exclusion: the same increase executed at EL0 must not change the
     * meter beyond the fixed kernel boundary cost. If EL0 instructions were
     * counted this difference would be the same tens of thousands as above.
     */
    mov x0, #SMALL_LOOP
    bl measure_user
    mov x21, x0
    mov x0, #LARGE_LOOP
    bl measure_user
    sub x21, x0, x21
    mov x10, #USER_DELTA_MAX
    cmp x21, x10
    b.hs fail_user_count

    /* A disabled meter is exactly still. Clear only its counter enable,
     * read around a kernel loop and require the two raw values to agree. */
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenclr
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevcntr
    mov x21, x0
    mov x22, #5000
1:  subs x22, x22, #1
    b.ne 1b
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevcntr
    cmp x0, x21
    b.ne fail_stopped

pass:
    adr x1, pass_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

absent:
    adr x1, absent_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Read the meter, run x0 iterations of a two-instruction kernel loop and
 * read it again. x20 is the meter index; x25 is private to the measurement.
 */
.balign 16
measure_kernel:
    sub sp, sp, #32
    stp x30, x24, [sp]
    mov x24, x0
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevcntr
    mov x25, x0
1:  subs x24, x24, #1
    b.ne 1b
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevcntr
    sub x0, x0, x25
    ldp x30, x24, [sp]
    add sp, sp, #32
    ret

/* The same measurement around one trip into EL0. */
.balign 16
measure_user:
    sub sp, sp, #32
    stp x30, x24, [sp]
    mov x24, x0
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevcntr
    mov x25, x0
    mov x0, x24
    bl enter_user
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevcntr
    sub x0, x0, x25
    ldp x30, x24, [sp]
    add sp, sp, #32
    ret

/* Enter user code with x0 iterations. The harness vector returns to
 * user_kernel_return at EL2 after the user's svc.
 */
.balign 16
enter_user:
    adr x9, user_main
    msr elr_el2, x9
    adr x9, user_stack_top
    msr sp_el0, x9
    mov x9, #0x3c0                /* EL0t with asynchronous exceptions masked */
    msr spsr_el2, x9
    eret

.balign 16
user_main:
1:  subs x0, x0, #1
    b.ne 1b
    svc #0
    b user_main

.balign 16
.globl user_kernel_return
user_kernel_return:
    ret

fail_configure:
    adr x1, configure_message
    b fail_with_message
fail_event_type:
    adr x1, event_type_message
    b fail_with_message
fail_arm:
    adr x1, arm_message
    b fail_with_message
fail_kernel_count:
    adr x1, kernel_count_message
    b fail_with_message
fail_user_count:
    adr x1, user_count_message
    b fail_with_message
fail_stopped:
    adr x1, stopped_message
    b fail_with_message
fail_vector:
    adr x1, vector_message
fail_with_message:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Lower-AArch64 synchronous exceptions in this probe are exactly the user
 * svc. Return directly to the kernel-mode continuation at EL2h.
 */
.balign 16
lower_sync:
    mrs x9, esr_el2
    ubfx x9, x9, #26, #6
    cmp x9, #0x15                 /* SVC from AArch64 */
    b.ne fail_vector
    adr x9, user_kernel_return
    msr elr_el2, x9
    mov x9, #0x3c9                /* EL2h, asynchronous exceptions masked */
    msr spsr_el2, x9
    eret

.balign 16
unhandled_vector:
    b fail_vector

/* Entry.S also references these composition symbols. This probe never enters
 * them; reaching one is harness failure.
 */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    b fail_vector
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b fail_vector
.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    b fail_vector
.balign 16
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail_vector

.macro PROBE_VECTOR target
    b \target
    .space 124, 0
.endm

.section .rodata,"a",%progbits
.balign 2048
probe_vectors:
    PROBE_VECTOR unhandled_vector  /* current SP0 sync */
    PROBE_VECTOR unhandled_vector  /* current SP0 IRQ */
    PROBE_VECTOR unhandled_vector  /* current SP0 FIQ */
    PROBE_VECTOR unhandled_vector  /* current SP0 SError */
    PROBE_VECTOR unhandled_vector  /* current SPx sync */
    PROBE_VECTOR unhandled_vector  /* current SPx IRQ */
    PROBE_VECTOR unhandled_vector  /* current SPx FIQ */
    PROBE_VECTOR unhandled_vector  /* current SPx SError */
    PROBE_VECTOR lower_sync        /* lower A64 sync */
    PROBE_VECTOR unhandled_vector  /* lower A64 IRQ */
    PROBE_VECTOR unhandled_vector  /* lower A64 FIQ */
    PROBE_VECTOR unhandled_vector  /* lower A64 SError */
    PROBE_VECTOR unhandled_vector  /* lower A32 sync */
    PROBE_VECTOR unhandled_vector  /* lower A32 IRQ */
    PROBE_VECTOR unhandled_vector  /* lower A32 FIQ */
    PROBE_VECTOR unhandled_vector  /* lower A32 SError */

pass_message: .asciz "AARCH64-INSTRUCTION-METER-EXACT\n"
absent_message: .asciz "AARCH64-INSTRUCTION-METER-ABSENT\n"
configure_message: .asciz "AARCH64-INSTRUCTION-METER-CONFIGURE-FAILED\n"
event_type_message: .asciz "AARCH64-INSTRUCTION-METER-EVENT-TYPE-READBACK-FAILED\n"
arm_message: .asciz "AARCH64-INSTRUCTION-METER-ARM-FAILED\n"
kernel_count_message: .asciz "AARCH64-INSTRUCTION-METER-KERNEL-COUNT-FAILED\n"
user_count_message: .asciz "AARCH64-INSTRUCTION-METER-USER-EXCLUSION-FAILED\n"
stopped_message: .asciz "AARCH64-INSTRUCTION-METER-STOPPED-COUNT-FAILED\n"
vector_message: .asciz "AARCH64-INSTRUCTION-METER-VECTOR-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 16
.space 4096
boot_stack_top:
.balign 16
.space 4096
user_stack_top:
