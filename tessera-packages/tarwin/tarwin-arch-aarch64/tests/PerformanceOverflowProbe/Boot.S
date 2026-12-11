/*
 * Bare-metal execution probe for CPU-local routing of the shared aarch64 PMU
 * overflow interrupt (Tarwin sections 18.2 and 28.3). It runs at EL2 on
 * QEMU's virt machine and drives the production PMU indexed accessors, the
 * GICv3 CPU-interface initialiser and the real vector entry. Probe.swift owns
 * the production hard-lockup source, sampling counter session, overflow
 * router, sample sink and shared PPI route under test. Semihosting is only
 * the harness output path. The fixed addresses are QEMU virt's architectural
 * test fixture: GICD at 0x08000000, CPU0 RD_base at 0x080a0000 and SGI_base
 * at 0x080b0000.
 *
 * The highest general counter is the hard-lockup owner and the next lower
 * counter is the profiling owner. Both are programmed with the same CPU-
 * cycles event, privilege filter and initial load, then enabled by one
 * bit-mask write. Their first overflow must therefore appear as one
 * architectural bitmap in one shared PMU interrupt. Production Swift service
 * samples PMOVSCLR once while the PPI is masked, proves the watchdog and
 * profiling ownership classes from that same generation, restarts both
 * counters and captures bounded frame-pointer evidence for the profiling
 * sample. Repeated deliveries prove restart continuity, including delivery at
 * the watchdog pseudo-NMI priority while ordinary interrupts are masked.
 * Production disarm then proves silence.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.equ GICD_BASE, 0x08000000
.equ GICR_RD_BASE, 0x080a0000
.equ PMU_PPI, 23
.equ GICD_CTLR_ARE_NS, (1 << 4)
.equ GICD_CTLR_ENABLE_GROUP1_AFFINITY, (1 << 1)
.equ GICD_CTLR_ENABLE_GROUP1, (1 << 0)

/* Architectural common event 0x11 (CPU cycles), P excluding EL1, NSH set so
 * the non-secure EL2 host is counted and U clear so host EL0 is counted too:
 * exactly ArmPerformanceCounterScope.system. The mask is the architectural
 * event field plus the filter byte owned by the session contract.
 */
.equ SYSTEM_EVENT_TYPE, (0x11 | (1 << 31) | (1 << 27))
.equ EVENT_TYPE_MASK, (0xffff | (0xff << 24))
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

    /* PMU discovery, exactly the architectural facts used by
     * armDiscoverPerformanceCounterEvidence: an architected PMUv3 train,
     * at least two general counters and the CPU-cycles common event.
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
    b.lo absent
    sub x10, x10, #1
    adr x11, counter0_index
    str x10, [x11]
    mov x12, #1
    lsl x13, x12, x10
    adr x11, counter0_bit
    str x13, [x11]
    sub x10, x10, #1
    adr x11, counter1_index
    str x10, [x11]
    mov x12, #1
    lsl x13, x12, x10
    adr x11, counter1_bit
    str x13, [x11]
    adr x11, counter0_bit
    ldr x10, [x11]
    orr x10, x10, x13
    adr x11, registered_mask
    str x10, [x11]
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
    mov x9, #GICR_RD_BASE
    ldr w10, [x9, #0x14]           /* GICR_WAKER */
    bic w10, w10, #2
    str w10, [x9, #0x14]
    dsb sy
1:  ldr w10, [x9, #0x14]
    tst w10, #6
    b.ne 1b

    /* Run the production local CPU-interface initialiser with this
     * implementation's canonical maximum priority byte. */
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

    /* Quiesce user access, both counters, their interrupt enables and their
     * overflow flags before programming. Both counters share one bitmap write
     * where the architectural register permits it; ownership is still exact
     * because each bit is read back independently below.
     */
    mov x0, #0
    bl tarwin_aarch64_pmu_write_pmuserenr
    bl tarwin_aarch64_pmu_read_pmuserenr
    cbnz x0, fail_configure
    adr x9, registered_mask
    ldr x19, [x9]
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmintenclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmovsclr

    /* Program the exact system-scope CPU-cycles event into both counters. */
    adr x9, counter0_index
    ldr x0, [x9]
    mov x1, #0x11
    movk x1, #0x8800, lsl #16
    bl tarwin_aarch64_pmu_write_pmevtyper
    adr x9, counter0_index
    ldr x0, [x9]
    bl tarwin_aarch64_pmu_read_pmevtyper
    mov x10, #0xffff
    movk x10, #0xff00, lsl #16
    and x0, x0, x10
    mov x10, #0x11
    movk x10, #0x8800, lsl #16
    cmp x0, x10
    b.ne fail_event_type
    adr x9, counter1_index
    ldr x0, [x9]
    mov x1, #0x11
    movk x1, #0x8800, lsl #16
    bl tarwin_aarch64_pmu_write_pmevtyper
    adr x9, counter1_index
    ldr x0, [x9]
    bl tarwin_aarch64_pmu_read_pmevtyper
    mov x10, #0xffff
    movk x10, #0xff00, lsl #16
    and x0, x0, x10
    mov x10, #0x11
    movk x10, #0x8800, lsl #16
    cmp x0, x10
    b.ne fail_event_type

    /* Load the same whole sampling period into both counters and prove the
     * exact low thirty-two-bit architectural value in each register.
     */
    adr x9, counter0_index
    ldr x0, [x9]
    mov x1, #LOAD_VALUE
    bl tarwin_aarch64_pmu_write_pmevcntr
    adr x9, counter0_index
    ldr x0, [x9]
    bl tarwin_aarch64_pmu_read_pmevcntr
    and x0, x0, #0xffffffff
    mov x10, #LOAD_VALUE
    cmp x0, x10
    b.ne fail_load_value
    adr x9, counter1_index
    ldr x0, [x9]
    mov x1, #LOAD_VALUE
    bl tarwin_aarch64_pmu_write_pmevcntr
    adr x9, counter1_index
    ldr x0, [x9]
    bl tarwin_aarch64_pmu_read_pmevcntr
    and x0, x0, #0xffffffff
    mov x10, #LOAD_VALUE
    cmp x0, x10
    b.ne fail_load_value

    /* Cold-install and publish the production PPI route, then build and arm
     * the production Swift owners. No owned counter is running during
     * publication. Failure is probe failure, not a partially usable route.
     */
    bl probe_prepare
    cbnz x0, probe_fail

    /* Production arming necessarily releases the watchdog and profiling
     * counters in sequence. Stop them together, restore the exact initial
     * loads they both published, clear any pre-synchronization overflow
     * evidence and release them again in one architectural bitmap write.
     * This restores the simultaneous first-overflow fixture without changing
     * interrupt or event ownership.
     */
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenclr
    bl tarwin_aarch64_pmu_read_pmcntenset
    and x0, x0, x19
    cbnz x0, fail_arm
    adr x9, counter0_index
    ldr x0, [x9]
    mov x1, #LOAD_VALUE
    bl tarwin_aarch64_pmu_write_pmevcntr
    adr x9, counter1_index
    ldr x0, [x9]
    mov x1, #LOAD_VALUE
    bl tarwin_aarch64_pmu_write_pmevcntr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmovsclr
    mov x0, x19
    bl tarwin_aarch64_pmu_write_pmcntenset
    bl tarwin_aarch64_pmu_read_pmcntenset
    and x0, x0, x19
    cmp x0, x19
    b.ne fail_arm

    /* The production route has already published the shared PPI. Unmask
     * IRQs; the synchronized counters' first overflow must arrive as intid
     * 23 through the real vector entry.
     */
    msr daifclr, #2

    mov x0, #1
    bl await_service

    /* The first service is the bitmap proof: one sampled PMOVSCLR value had
     * both owner bits. The watchdog restart is counted through its claim;
     * the router summary contains exactly the profiling counter bit.
     */
    adr x9, probe_words
    ldr x10, [x9, #40]             /* first snapshot */
    adr x9, registered_mask
    ldr x11, [x9]
    and x10, x10, x11
    cmp x10, x11
    b.ne fail_bitmap
    adr x9, probe_words
    ldr x10, [x9, #48]             /* first restarted router bits */
    adr x9, counter1_bit
    ldr x11, [x9]
    cmp x10, x11
    b.ne fail_bitmap

    /* Restart evidence must be continuous: the second overflow arrives as
     * another complete two-counter bitmap with no further programming here.
     */
    mov x0, #2
    bl await_service

    /* The watchdog priority survives the ordinary-interrupt priority gate. */
    mov x10, #0x30
    msr icc_pmr_el1, x10
    isb
    mov x0, #3
    bl await_service
    mov x10, #0xff
    msr icc_pmr_el1, x10
    isb

    /* Three complete services must have produced exactly three watchdog
     * heartbeats, three profiling restarts and three accepted samples, with
     * complete chains and no foreign, malformed or incomplete route evidence.
     */
    adr x9, probe_words
    ldr x10, [x9, #8]              /* heartbeats */
    cmp x10, #3
    b.ne fail_attribution
    ldr x10, [x9, #16]             /* profiling overflows */
    cmp x10, #3
    b.ne fail_attribution
    ldr x10, [x9, #56]             /* accepted samples */
    cmp x10, #3
    b.ne fail_attribution
    ldr x10, [x9, #64]             /* complete chains */
    cmp x10, #3
    b.ne fail_attribution
    ldr x10, [x9, #24]             /* failed restarts */
    cbnz x10, fail_attribution
    ldr x10, [x9, #32]             /* foreign routes */
    cbnz x10, fail_attribution
    ldr x10, [x9, #72]             /* sample evidence mismatches */
    cbnz x10, fail_attribution
    ldr x10, [x9, #80]             /* unexpected routes */
    cbnz x10, fail_attribution
    ldr x10, [x9, #96]             /* completion failures */
    cbnz x10, fail_attribution
    ldr x10, [x9, #104]            /* lost samples */
    cbnz x10, fail_attribution
    ldr x10, [x9, #112]            /* foreign session evidence */
    cbnz x10, fail_attribution
    ldr x10, [x9, #120]            /* unowned overflow evidence */
    cbnz x10, fail_attribution

    /* Stop both owners through their production objects. No further service
     * may arrive across a window many periods long.
     */
    msr daifset, #2
    bl probe_disarm
    cbnz x0, probe_fail
    msr daifclr, #2
    adr x9, probe_words
    ldr x21, [x9]
    mov x22, #0x400000
1:  adr x9, probe_words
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

/* Wait for service_count to reach x0 inside the probe's compiled Swift
 * frame. That is deliberate sample evidence: the overflow normally interrupts
 * a live frame-pointer chain, not only hand-written assembly whose x29 is
 * the empty root.
 */
.balign 16
await_service:
    sub sp, sp, #16
    str x30, [sp]
    bl probe_wait_service
    cmp x0, #0
    b.eq fail_timeout
    ldr x30, [sp]
    add sp, sp, #16
    ret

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
fail_bitmap:
    adr x1, bitmap_message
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

/* void probe_fail(code): report "FAIL <code>" as two letters ('a' is 0),
 * the high and low four bits of the code, and stop. Production Swift uses
 * this for object-construction and dispatch failures; the linker also maps
 * the unused kernel composition entries here.
 */
.balign 16
.globl probe_fail
probe_fail:
    msr daifset, #0xf
    adr x1, fail_digits
    and x2, x0, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #6]
    lsr x2, x0, #4
    and x2, x2, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #5]
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

.macro address_of name, symbol
.balign 16
.globl \name
\name:
    adr x0, \symbol
    ret
.endm
address_of probe_words_address, probe_words
address_of probe_stack_start_address, boot_stack_bottom
address_of probe_stack_end_address, boot_stack_top

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-PERF-OVERFLOW-EXACT\n"
absent_message: .asciz "AARCH64-PERF-OVERFLOW-ABSENT\n"
install_message: .asciz "AARCH64-PERF-OVERFLOW-VECTOR-INSTALL-FAILED\n"
cpu_init_message: .asciz "AARCH64-PERF-OVERFLOW-CPU-INIT-FAILED\n"
configure_message: .asciz "AARCH64-PERF-OVERFLOW-CONFIGURE-FAILED\n"
event_type_message: .asciz "AARCH64-PERF-OVERFLOW-EVENT-TYPE-READBACK-FAILED\n"
arm_message: .asciz "AARCH64-PERF-OVERFLOW-ARM-FAILED\n"
load_value_message: .asciz "AARCH64-PERF-OVERFLOW-LOAD-VALUE-READBACK-FAILED\n"
bitmap_message: .asciz "AARCH64-PERF-OVERFLOW-BITMAP-FAILED\n"
timeout_message: .asciz "AARCH64-PERF-OVERFLOW-TIMEOUT\n"
disarm_message: .asciz "AARCH64-PERF-OVERFLOW-DISARM-FAILED\n"
attribution_message: .asciz "AARCH64-PERF-OVERFLOW-ATTRIBUTION-FAILED\n"
dispatch_message: .asciz "AARCH64-PERF-OVERFLOW-DISPATCH-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
counter0_index: .space 8
counter0_bit: .space 8
counter1_index: .space 8
counter1_bit: .space 8
registered_mask: .space 8
.balign 16
probe_words: .space 16 * 8
.balign 16
boot_stack_bottom: .space 32768
boot_stack_top:
.balign 16
.space 8192
exception_stack_top:
