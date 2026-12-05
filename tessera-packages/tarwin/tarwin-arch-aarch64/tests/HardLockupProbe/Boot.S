/*
 * Bare-metal execution probe for the aarch64 hard-lockup watchdog source
 * (Tarwin section 30.2): one PMUv3 event counter counting CPU cycles whose
 * overflow is the performance-monitor interrupt. It runs at EL2 on QEMU's
 * virt machine and drives the production primitives of the package's entry
 * object: the PMU indexed accessors, the GICv3 CPU-interface initialiser and
 * the real vector entry. Semihosting is only the harness output and exit
 * mechanism. The fixed addresses are QEMU virt's architectural test fixture:
 * GICD at 0x08000000, CPU0 RD_base at 0x080a0000 and SGI_base at 0x080b0000.
 *
 * The probe programs the counter exactly as ArmHardLockupSource.configure
 * and .arm do, with every security-significant control read back, then
 * proves on the real machine contract: the overflow reaches the CPU as the
 * architected PMU interrupt, the claim attribution sequence restarts one
 * exact heartbeat after another, the watchdog-band priority passes a
 * priority mask that ordinary interrupts cannot, and disarming silences the
 * source.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.equ GICD_BASE, 0x08000000
.equ GICR_SGI_BASE, 0x080b0000
.equ PMU_PPI, 23
.equ PMU_BIT, (1 << 23)
.equ GICD_CTLR_ARE_NS, (1 << 4)
.equ GICD_CTLR_ENABLE_GROUP1_AFFINITY, (1 << 1)
.equ GICD_CTLR_ENABLE_GROUP1, (1 << 0)

/* ArmPMU.lockupEventType: architectural common event 0x11 (CPU cycles),
 * P excluding EL1, U clear so user execution counts and NSH including the
 * non-secure EL2 host. lockupEventTypeMask is the event field plus the
 * filter byte.
 */
.equ LOCKUP_EVENT_TYPE, (0x11 | (1 << 31) | (1 << 27))
.equ LOCKUP_EVENT_TYPE_MASK, (0xffff | (0xff << 24))
.equ PMCR_ENABLE, (1 << 0)
.equ PMCR_LONG_COUNTERS, (1 << 7)
/* A short period so the overflow arrives quickly even under TCG. The load
 * value is its negation in the low 32 bits, top bit set, exactly as
 * ArmHardLockupSource.loadValue forms it.
 */
.equ PERIOD, 0x10000
.equ LOAD_VALUE, ((0 - PERIOD) & 0xffffffff)

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* Publish the exact TPIDR_EL1 control block the vector entry consumes. */
    adr x9, percpu_control
    adr x10, exception_stack_top
    str x10, [x9, #TARWIN_PERCPU_EXCEPTION_TOP]
    str xzr, [x9, #TARWIN_PERCPU_EXCEPTION_NESTING]
    str xzr, [x9, #TARWIN_PERCPU_USER_GCS]
    str xzr, [x9, #TARWIN_PERCPU_MTE]
    str xzr, [x9, #TARWIN_PERCPU_SPECULATION]
    msr tpidr_el1, x9

    adr x0, tarwin_aarch64_vectors
    bl tarwin_aarch64_install_exception_vectors
    cmp x0, #1
    b.ne fail_install

    /* Route physical exceptions to EL2 in this bare-metal fixture. */
    mrs x9, hcr_el2
    orr x9, x9, #(7 << 3)          /* AMO, IMO and FMO. */
    msr hcr_el2, x9
    isb

    /* Discovery, exactly ArmHardLockupCounter.init: an architected PMUv3
     * train, at least one general counter and the CPU-cycles common event.
     * An implementation without them has no watchdog source; the probe then
     * reports that it did not run rather than failing.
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
    cbz x10, absent
    sub x10, x10, #1               /* highest implemented counter */
    adr x11, counter_index
    str x10, [x11]
    mov x12, #1
    lsl x12, x12, x10
    adr x11, counter_bit
    str x12, [x11]
    bl tarwin_aarch64_pmu_read_pmceid0
    mov x10, #(1 << 0x11)
    tst x0, x10
    b.eq absent

    /* Enable non-secure affinity routing and non-secure Group 1. */
    mov x9, #GICD_BASE
    mov w10, #(GICD_CTLR_ARE_NS | GICD_CTLR_ENABLE_GROUP1_AFFINITY | GICD_CTLR_ENABLE_GROUP1)
    str w10, [x9]
    dsb sy
1:  ldr w10, [x9]
    tst w10, #(1 << 31)            /* GICD_CTLR.RWP */
    b.ne 1b

    /* Wake CPU0's redistributor. */
    mov x9, #0x080a0000
    ldr w10, [x9, #0x14]           /* GICR_WAKER */
    bic w10, w10, #2
    str w10, [x9, #0x14]
    dsb sy
1:  ldr w10, [x9, #0x14]
    tst w10, #6
    b.ne 1b

    /* The performance-monitor interrupt starts disabled and non-pending in
     * non-secure Group 1 at the watchdog pseudo-NMI band's high priority.
     */
    mov x9, #GICR_SGI_BASE
    mov w10, #PMU_BIT
    str w10, [x9, #0x80]           /* GICR_IGROUPR0 */
    str w10, [x9, #0x180]          /* GICR_ICENABLER0 */
    str w10, [x9, #0x280]          /* GICR_ICPENDR0 */
    mov w11, #0x20                 /* watchdog band: passes an ordinary mask */
    strb w11, [x9, #(0x400 + PMU_PPI)]
    dsb sy

    /* Run the production local CPU-interface initialiser with the canonical
     * maximum mask this implementation carries. */
    mov x0, #0xf0
    bl tarwin_aarch64_gic_cpu_init
    cmp x0, #1
    b.ne fail_cpu_init
    mrs x10, icc_ctlr_el1
    ubfx x10, x10, #8, #3
    add x10, x10, #1
    mov x11, #8
    sub x11, x11, x10
    mov x12, #0xff
    lsr x12, x12, x11
    lsl x8, x12, x11
    mov x0, x8
    bl tarwin_aarch64_gic_cpu_init
    cmp x0, #1
    b.ne fail_cpu_init

    /* Configure, exactly ArmHardLockupSource.configure: user access off,
     * the counter and its interrupt quiesced, the event type written and
     * read back exactly. */
    mov x0, #0
    bl tarwin_aarch64_pmu_write_pmuserenr
    bl tarwin_aarch64_pmu_read_pmuserenr
    cbnz x0, fail_configure
    adr x9, counter_bit
    ldr x19, [x9]                  /* x19: the counter's bit, probe-wide */
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmintenclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmovsclr
    adr x9, counter_index
    ldr x20, [x9]                  /* x20: the counter's index, probe-wide */
    mov x0, x20
    mov x1, #0x11
    movk x1, #0x8800, lsl #16
    bl tarwin_aarch64_pmu_write_pmevtyper
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevtyper
    mov x10, #0xffff
    movk x10, #0xff00, lsl #16
    and x0, x0, x10
    mov x10, #0x11
    movk x10, #0x8800, lsl #16
    cmp x0, x10
    b.ne fail_event_type

    /* Arm, exactly .arm: long counters off, the exact load value read back,
     * overflow clear, interrupt then counter enabled with read-back proof
     * and the global enable with long counters still clear. */
    bl tarwin_aarch64_pmu_read_pmcr
    bic x0, x0, #PMCR_LONG_COUNTERS
    bl tarwin_aarch64_pmu_write_pmcr
    bl tarwin_aarch64_pmu_read_pmcr
    tst x0, #PMCR_LONG_COUNTERS
    b.ne fail_arm
    mov x0, x20
    mov x1, #0x11
    movk x1, #0x8800, lsl #16
    bl tarwin_aarch64_pmu_write_pmevtyper
    mov x0, x20
    mov x1, #LOAD_VALUE
    bl tarwin_aarch64_pmu_write_pmevcntr
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevcntr
    and x0, x0, #0xffffffff
    mov x10, #LOAD_VALUE
    cmp x0, x10
    b.ne fail_load_value
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmovsclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmintenset
    bl tarwin_aarch64_pmu_read_pmintenset
    tst x0, x19
    b.eq fail_arm
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenset
    bl tarwin_aarch64_pmu_read_pmcntenset
    tst x0, x19
    b.eq fail_arm
    bl tarwin_aarch64_pmu_read_pmcr
    orr x0, x0, #PMCR_ENABLE
    bic x0, x0, #PMCR_LONG_COUNTERS
    bl tarwin_aarch64_pmu_write_pmcr
    bl tarwin_aarch64_pmu_read_pmcr
    tst x0, #PMCR_ENABLE
    b.eq fail_arm
    tst x0, #PMCR_LONG_COUNTERS
    b.ne fail_arm

    /* Open the redistributor's enable for the exact interrupt and unmask
     * IRQs. The counter is already counting; the first overflow must arrive
     * as intid 23 through the vector entry. */
    mov x9, #GICR_SGI_BASE
    mov w10, #PMU_BIT
    str w10, [x9, #0x100]          /* GICR_ISENABLER0 */
    dsb sy
    msr daifclr, #2

    /* Round one and two: the claim sequence inside the dispatcher reloads
     * the counter, so two exact heartbeats must arrive one after another
     * with no further programming here. */
    mov x0, #1
    bl await_heartbeat
    mov x0, #2
    bl await_heartbeat

    /* Round three: close the ordinary priority gate. The watchdog band at
     * 0x20 passes a mask of 0x30 that ordinary interrupts cannot; the next
     * heartbeat must still arrive. */
    mov x10, #0x30
    msr icc_pmr_el1, x10
    isb
    mov x0, #3
    bl await_heartbeat
    mov x10, #0xff
    msr icc_pmr_el1, x10
    isb

    /* Disarm, exactly .disarm: counter and interrupt enables cleared. No
     * further heartbeat may arrive across a window many periods long. */
    msr daifset, #2
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmintenclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmovsclr
    msr daifclr, #2
    adr x9, heartbeat_count
    ldr x21, [x9]
    mov x22, #0x400000
1:  adr x9, heartbeat_count
    ldr x10, [x9]
    cmp x10, x21
    b.ne fail_disarm
    subs x22, x22, #1
    b.ne 1b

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

/* Wait for heartbeat_count to reach x0, bounded. */
.balign 16
await_heartbeat:
    mov x23, x0
    mov x24, #0x400000
1:  adr x9, heartbeat_count
    ldr x10, [x9]
    cmp x10, x23
    b.hs 2f
    wfi
    subs x24, x24, #1
    b.ne 1b
    b fail_timeout
2:  ret

fail_install:
    adr x1, install_message
    b fail_with_message
fail_cpu_init:
    adr x1, cpu_init_message
    b fail_with_message
fail_configure:
    adr x1, configure_message
    b fail_with_message
fail_event_type:
    adr x1, event_type_message
    b fail_with_message
fail_arm:
    adr x1, arm_message
    b fail_with_message
fail_load_value:
    adr x1, load_value_message
    b fail_with_message
fail_timeout:
    adr x1, timeout_message
    b fail_with_message
fail_disarm:
    adr x1, disarm_message
    b fail_with_message
fail_attribution:
    adr x1, attribution_message
    b fail_with_message
fail_dispatch:
    adr x1, dispatch_message
fail_with_message:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Composition-supplied interrupt dispatcher used only by this probe. x0 is
 * the frame and x1 the vector slot. It follows the ownership proof of
 * ArmHardLockupSource.claim exactly: the counter's overflow flag, its
 * interrupt enable, its counter enable and its exact event programming must
 * all be present before anything is written; then the counter is stopped,
 * the exact overflow bit acknowledged, a fresh whole period loaded and the
 * counter restarted. Only caller-saved registers are used; the entry
 * restores the interrupted state.
 */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    cmp x1, #5                    /* current EL using SPx, IRQ */
    b.ne fail_dispatch
    sub sp, sp, #48
    stp x30, x19, [sp]
    stp x20, x21, [sp, #16]
    bl tarwin_aarch64_icc_read_iar1
    cmp x0, #PMU_PPI
    b.ne fail_dispatch
    mov x21, x0                   /* the acknowledged intid */

    adr x9, counter_bit
    ldr x19, [x9]
    adr x9, counter_index
    ldr x20, [x9]

    bl tarwin_aarch64_pmu_read_pmovsclr
    tst x0, x19
    b.eq fail_attribution
    bl tarwin_aarch64_pmu_read_pmintenset
    tst x0, x19
    b.eq fail_attribution
    bl tarwin_aarch64_pmu_read_pmcntenset
    tst x0, x19
    b.eq fail_attribution
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevtyper
    mov x10, #0xffff
    movk x10, #0xff00, lsl #16
    and x0, x0, x10
    mov x10, #0x11
    movk x10, #0x8800, lsl #16
    cmp x0, x10
    b.ne fail_attribution

    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmovsclr
    mov x0, x20
    mov x1, #LOAD_VALUE
    bl tarwin_aarch64_pmu_write_pmevcntr
    mov x0, x20
    bl tarwin_aarch64_pmu_read_pmevcntr
    and x0, x0, #0xffffffff
    mov x10, #LOAD_VALUE
    cmp x0, x10
    b.ne fail_attribution
    bl tarwin_aarch64_pmu_read_pmcr
    orr x0, x0, #PMCR_ENABLE
    bic x0, x0, #PMCR_LONG_COUNTERS
    bl tarwin_aarch64_pmu_write_pmcr
    bl tarwin_aarch64_pmu_read_pmcr
    tst x0, #PMCR_ENABLE
    b.eq fail_attribution
    tst x0, #PMCR_LONG_COUNTERS
    b.ne fail_attribution
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenset
    bl tarwin_aarch64_pmu_read_pmcntenset
    tst x0, x19
    b.eq fail_attribution

    mov x0, x21
    bl tarwin_aarch64_icc_write_eoir1
    mov x0, x21
    bl tarwin_aarch64_icc_write_dir

    adr x10, heartbeat_count
    ldr x11, [x10]
    add x11, x11, #1
    str x11, [x10]
    ldp x20, x21, [sp, #16]
    ldp x30, x19, [sp]
    add sp, sp, #48
    ret

/* Entry.S also references these composition symbols. This probe never enters
 * them; reaching one is a harness failure.
 */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b fail_dispatch
.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    b fail_dispatch
.balign 16
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail_dispatch

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-HARDLOCKUP-EXACT\n"
absent_message: .asciz "AARCH64-HARDLOCKUP-ABSENT\n"
install_message: .asciz "AARCH64-HARDLOCKUP-VECTOR-INSTALL-FAILED\n"
cpu_init_message: .asciz "AARCH64-HARDLOCKUP-CPU-INIT-FAILED\n"
configure_message: .asciz "AARCH64-HARDLOCKUP-CONFIGURE-FAILED\n"
event_type_message: .asciz "AARCH64-HARDLOCKUP-EVENT-TYPE-READBACK-FAILED\n"
arm_message: .asciz "AARCH64-HARDLOCKUP-ARM-FAILED\n"
load_value_message: .asciz "AARCH64-HARDLOCKUP-LOAD-VALUE-READBACK-FAILED\n"
timeout_message: .asciz "AARCH64-HARDLOCKUP-HEARTBEAT-TIMEOUT\n"
disarm_message: .asciz "AARCH64-HARDLOCKUP-DISARM-FAILED\n"
attribution_message: .asciz "AARCH64-HARDLOCKUP-ATTRIBUTION-FAILED\n"
dispatch_message: .asciz "AARCH64-HARDLOCKUP-DISPATCH-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
counter_index: .space 8
counter_bit: .space 8
heartbeat_count: .space 8
.balign 16
.space 4096
boot_stack_top:
.balign 16
.space 8192
exception_stack_top:
