/*
 * Bare-metal execution probe for the aarch64 Statistical Profiling
 * Extension buffer interrupt route (Tarwin sections 18.2 and 28.3). It runs
 * at EL2 on QEMU's virt machine and drives the production SPE register
 * accessors, GICv3 CPU-interface initialiser and real vector entry.
 * Semihosting is only the harness output path. The fixed addresses are QEMU
 * virt's architectural test fixture: GICD at 0x08000000, CPU0 RD_base at
 * 0x080a0000 and SGI_base at 0x080b0000. QEMU virt's firmware binding for
 * SPE is the level-sensitive PPI whose architectural INTID is 21.
 *
 * The probe follows the same ordering as ArmStatisticalProfilingInterrupt
 * Route: cold-install the line masked, arm the exact profiling registers,
 * publish the level-sensitive PPI second, mask delivery before reading a live
 * PMBSR event, leave that source status set while the buffer evidence is
 * attributed, rearm pointer/limit/status/control in the architectural order,
 * re-enable the line and only then complete the CPU-interface interrupt. A
 * repeated fill proves restart continuity, the profiling priority is proven
 * across the ordinary-interrupt mask and teardown proves producer and line
 * silence. Machines without FEAT_SPE report ABSENT rather than failure.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.equ GICD_BASE, 0x08000000
.equ GICR_RD_BASE, 0x080a0000
.equ GICR_SGI_BASE, 0x080b0000
.equ SPE_PPI, 21
.equ SPE_BIT, (1 << 21)
.equ GICD_CTLR_ARE_NS, (1 << 4)
.equ GICD_CTLR_ENABLE_GROUP1_AFFINITY, (1 << 1)
.equ GICD_CTLR_ENABLE_GROUP1, (1 << 0)

/* PMSCR_EL2 kernel-only host profiling: E2SPE without host EL0, physical
 * addresses, context identifiers or timestamps. The complete ownership mask
 * is ArmStatisticalProfilingRegisterProgram.profilingControlMask.
 */
.equ SPE_CONTROL_KERNEL, (1 << 1)
.equ SPE_CONTROL_MASK, 0xfb
.equ SPE_LIMIT_CONTROL_MASK, 7
.equ SAMPLE_INTERVAL, 256
.equ SAMPLE_INTERVAL_RELOAD, (SAMPLE_INTERVAL << 8)
.equ SPE_BUFFER_LENGTH, 2048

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

    /* FEAT_SPE discovery. PMSVer encodings one through six are the versions
     * whose architectural contract Tarwin implements; zero and later unknown
     * encodings mean this machine cannot run the probe.
     */
    bl tarwin_aarch64_read_id_aa64dfr0
    ubfx x10, x0, #32, #4          /* ID_AA64DFR0_EL1.PMSVer */
    cmp x10, #1
    b.lo absent
    cmp x10, #6
    b.hi absent

    /* Quiesce any inherited profiler before measuring support, exactly the
     * discovery operation: profiling control zero, drain, buffer limit zero
     * and buffer status zero.
     */
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmscr_el2
    bl tarwin_aarch64_spe_synchronize
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmblimitr
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmbsr

    /* PMBIDR evidence: a higher exception level must not own the buffer,
     * alignment may not exceed the probe's exact 2 KiB-aligned base, and the
     * error-reporting encoding must be one of the three architectural kinds.
     */
    bl tarwin_aarch64_spe_read_pmbidr
    mov x20, x0
    tst x20, #(1 << 4)             /* PMBIDR.P */
    b.ne absent
    ubfx x10, x20, #0, #4          /* alignment as a power-of-two exponent */
    cmp x10, #11                   /* 2 KiB */
    b.hi absent
    ubfx x10, x20, #8, #4          /* PMBIDR.EA */
    cmp x10, #2
    b.hi absent

    /* PMSIDR evidence: format zero, a known ALTCLK encoding, a 12- or
     * 16-bit count, a maximum record of 16...2048 bytes and a known minimum
     * interval encoding. Unknown encodings are unsupported machine evidence,
     * never a degraded profile.
     */
    bl tarwin_aarch64_spe_read_pmsidr
    mov x21, x0
    adr x9, profiling_id
    str x21, [x9]
    ubfx x10, x21, #20, #4         /* FORMAT */
    cbnz x10, absent
    ubfx x10, x21, #28, #4         /* ALTCLK */
    cmp x10, #1
    b.ls altclk_known
    cmp x10, #15
    b.ne absent
altclk_known:
    ubfx x10, x21, #16, #4         /* COUNTSIZE */
    cmp x10, #2
    b.eq countsize_known
    cmp x10, #3
    b.ne absent
countsize_known:
    ubfx x10, x21, #12, #4         /* MAXSIZE as a power-of-two exponent */
    cmp x10, #4
    b.lo absent
    cmp x10, #11
    b.hi absent
    ubfx x10, x21, #8, #4          /* minimum interval encoding */
    cbz x10, interval_known
    cmp x10, #2
    b.lo absent
    cmp x10, #8
    b.ls interval_known
    b absent
interval_known:

    /* Measure PMSEVFR support while the profiler is quiesced, then restore
     * exact zero filtering. The mask itself is not needed by the unfiltered
     * probe program, but the write/read/clear proof is part of discovery.
     */
    mov x0, #-1
    bl tarwin_aarch64_spe_write_pmsevfr
    bl tarwin_aarch64_spe_read_pmsevfr
    adr x9, event_support_mask
    str x0, [x9]
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmsevfr
    bl tarwin_aarch64_spe_read_pmsevfr
    cbnz x0, fail_discovery

    /* The probe buffer occupies bytes 2048..4096 of one 8 KiB page-aligned
     * allocation. Its base is therefore aligned to every architectural write
     * alignment up to 2 KiB, its length is 2 KiB and its end is exactly the
     * next 4 KiB boundary representable in PMBLIMITR; the surrounding bytes
     * remain untouched guard space rather than consumer storage.
     */
    adr x9, spe_buffer
    add x10, x9, #2048
    add x11, x9, #4096
    adr x12, buffer_base
    str x10, [x12]
    adr x12, buffer_limit
    str x11, [x12]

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

    /* Reserved redistributor PPInum evidence makes the private register file
     * unusable. Ordinary PPIs such as INTID 21 exist on every conforming
     * redistributor, but encodings above two are still fail-closed evidence.
     */
    mov x9, #GICR_RD_BASE
    ldr x10, [x9, #8]              /* GICR_TYPER */
    ubfx x10, x10, #27, #5         /* PPInum */
    cmp x10, #2
    b.hi fail_line_install

    /* Install the SPE PPI masked in non-secure Group 1 at profiling priority
     * 0x20 with its exact level-trigger encoding. A cold line must have no
     * enabled, active, group, modifier, priority or malformed configuration
     * ownership evidence; pending level input is input evidence, not owner
     * evidence, and is drained before publication.
     */
    mov x9, #GICR_SGI_BASE
    ldr w10, [x9, #0x100]          /* enable readback */
    tst w10, #SPE_BIT
    b.ne fail_line_install
    ldr w10, [x9, #0x300]          /* active readback */
    tst w10, #SPE_BIT
    b.ne fail_line_install
    ldr w10, [x9, #0x80]           /* group */
    tst w10, #SPE_BIT
    b.ne fail_line_install
    ldr w10, [x9, #0xd00]          /* group modifier */
    tst w10, #SPE_BIT
    b.ne fail_line_install
    ldrb w10, [x9, #(0x400 + SPE_PPI)]
    cbnz w10, fail_line_install
    ldr w10, [x9, #0xc04]          /* ICFGR1, PPI 16...31 */
    ubfx w10, w10, #10, #2         /* INTID 21 has linear index five */
    cbnz w10, fail_line_install

    mov w10, #SPE_BIT
    str w10, [x9, #0x180]          /* GICR_ICENABLER0 */
    dsb sy
    mov x11, #GICR_RD_BASE
1:  ldr w12, [x11]
    tst w12, #(1 << 31)            /* GICR_CTLR.RWP */
    b.ne 1b

    ldr w10, [x9, #0xd00]          /* clear IGRPMODR bit */
    bic w10, w10, #SPE_BIT
    str w10, [x9, #0xd00]
    ldr w10, [x9, #0x80]           /* set non-secure Group 1 */
    orr w10, w10, #SPE_BIT
    str w10, [x9, #0x80]
    mov w10, #0x20                 /* profiling pseudo-NMI priority */
    strb w10, [x9, #(0x400 + SPE_PPI)]
    ldr w10, [x9, #0xc04]          /* exact level encoding zero */
    bic w10, w10, #(3 << 10)
    str w10, [x9, #0xc04]
    mov w10, #SPE_BIT
    str w10, [x9, #0x280]          /* drain pre-ownership pending latch */
    dsb sy
1:  ldr w12, [x11]
    tst w12, #(1 << 31)
    b.ne 1b

    ldr w10, [x9, #0x100]
    tst w10, #SPE_BIT
    b.ne fail_line_install
    ldr w10, [x9, #0x80]
    tst w10, #SPE_BIT
    b.eq fail_line_install
    ldr w10, [x9, #0xd00]
    tst w10, #SPE_BIT
    b.ne fail_line_install
    ldrb w10, [x9, #(0x400 + SPE_PPI)]
    cmp w10, #0x20
    b.ne fail_line_install
    ldr w10, [x9, #0xc04]
    ubfx w10, w10, #10, #2
    cbnz w10, fail_line_install

    /* Run the production local CPU-interface initialiser with this
     * implementation's canonical maximum priority byte.
     */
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

    /* Arm the exact unfiltered kernel-scope profiling program. Optional
     * inverse-event and data-source registers are touched only when their
     * feature evidence exists, matching ArmStatisticalProfilingSession.arm.
     */
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmsfcr
    bl tarwin_aarch64_spe_read_pmsfcr
    cbnz x0, fail_arm
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmsevfr
    bl tarwin_aarch64_spe_read_pmsevfr
    cbnz x0, fail_arm

    adr x9, profiling_id
    ldr x21, [x9]
    tst x21, #(1 << 6)             /* inverse event filtering implemented */
    b.eq no_inverse_filter
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmsnevfr
    bl tarwin_aarch64_spe_read_pmsnevfr
    cbnz x0, fail_arm
no_inverse_filter:
    tst x21, #(1 << 7)             /* data-source filtering implemented */
    b.eq no_datasource_filter
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmsdsfr
    bl tarwin_aarch64_spe_read_pmsdsfr
    cbnz x0, fail_arm
no_datasource_filter:
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmslatfr
    bl tarwin_aarch64_spe_read_pmslatfr
    tst x0, #0xffff
    b.ne fail_arm

    mov x0, #SAMPLE_INTERVAL_RELOAD
    bl tarwin_aarch64_spe_write_pmsirr
    bl tarwin_aarch64_spe_read_pmsirr
    movz x10, #0xff01
    movk x10, #0xffff, lsl #16
    and x0, x0, x10
    cmp x0, #SAMPLE_INTERVAL_RELOAD
    b.ne fail_arm
    mov x0, #SAMPLE_INTERVAL
    bl tarwin_aarch64_spe_write_pmsicr
    bl tarwin_aarch64_spe_read_pmsicr
    and x0, x0, #0xffffffff
    cmp x0, #SAMPLE_INTERVAL
    b.ne fail_arm

    adr x9, buffer_base
    ldr x19, [x9]
    adr x9, buffer_limit
    ldr x20, [x9]
    mov x0, x19
    bl tarwin_aarch64_spe_write_pmbptr
    bl tarwin_aarch64_spe_read_pmbptr
    cmp x0, x19
    b.ne fail_buffer_program
    orr x0, x20, #1                /* fill mode, enabled */
    bl tarwin_aarch64_spe_write_pmblimitr
    bl tarwin_aarch64_spe_read_pmblimitr
    orr x10, x20, #SPE_LIMIT_CONTROL_MASK
    and x0, x0, x10
    orr x11, x20, #1
    cmp x0, x11
    b.ne fail_buffer_program

    mov x0, #SPE_CONTROL_KERNEL
    bl tarwin_aarch64_spe_write_pmscr_el2
    bl tarwin_aarch64_spe_read_pmscr_el2
    movz x10, #SPE_CONTROL_MASK
    and x0, x0, x10
    cmp x0, #SPE_CONTROL_KERNEL
    b.ne fail_control_program

    /* Publication is second, never before the producer program is proven.
     * The architectural source remains pending while the line is masked, so
     * this tiny ordering window cannot lose the first full-buffer event.
     */
    bl publish_spe_line
    cmp x0, #1
    b.ne fail_line_install
    msr daifclr, #2

    mov x0, #1
    bl await_spe_event
    mov x0, #2
    bl await_spe_event

    /* The profiling priority passes the ordinary-interrupt mask. */
    mov x10, #0x30
    msr icc_pmr_el1, x10
    isb
    mov x0, #3
    bl await_spe_event
    mov x10, #0xff
    msr icc_pmr_el1, x10
    isb

    /* Stop delivery first and then the producer. A producer is never left
     * running behind uncertain interrupt ownership.
     */
    msr daifset, #2
    mov x9, #GICR_SGI_BASE
    mov w10, #SPE_BIT
    str w10, [x9, #0x180]
    dsb sy
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmscr_el2
    bl tarwin_aarch64_spe_synchronize
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmblimitr
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmbsr
    msr daifclr, #2
    adr x9, event_count
    ldr x21, [x9]
    mov x22, #0x400000
1:  adr x9, event_count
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

/* Wait for event_count to reach x0. The wait loop itself performs ordinary
 * instructions and one bounded memory operation per iteration, so it is also
 * the sampled workload; sleeping in WFI would stop the operation stream the
 * profiler needs to observe.
 */
.balign 16
await_spe_event:
    mov x23, x0
    mov x24, #0x2000000
1:  adr x9, event_count
    ldr x10, [x9]
    cmp x10, x23
    b.hs 2f
    adr x11, workload_word
    ldr x12, [x11]
    add x12, x12, #1
    str x12, [x11]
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
fail_discovery:
    adr x1, discovery_message
    b fail_with_message
fail_line_install:
    adr x1, line_install_message
    b fail_with_message
fail_arm:
    adr x1, arm_message
    b fail_with_message
fail_buffer_program:
    adr x1, buffer_program_message
    b fail_with_message
fail_control_program:
    adr x1, control_program_message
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
fail_rearm:
    adr x1, rearm_message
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

/* Disable the SPE line and prove both redistributor write completion and
 * the resulting enable bit. This helper is used inside interrupt service;
 * it is deliberately tiny and fixed-cost.
 */
.balign 16
mask_spe_line:
    mov x9, #GICR_SGI_BASE
    mov w10, #SPE_BIT
    str w10, [x9, #0x180]          /* GICR_ICENABLER0 */
    dsb sy
    mov x11, #GICR_RD_BASE
    mov x12, #0x10000
1:  ldr w13, [x11]
    tst w13, #(1 << 31)            /* GICR_CTLR.RWP */
    b.eq 2f
    subs x12, x12, #1
    b.ne 1b
    mov x0, #0
    ret
2:  ldr w13, [x9, #0x100]
    tst w13, #SPE_BIT
    mov x10, #1
    csel x0, x10, xzr, eq
    ret

/* Enable the line after buffer rearm and prove the resulting enable bit. */
.balign 16
publish_spe_line:
    mov x9, #GICR_SGI_BASE
    mov w10, #SPE_BIT
    str w10, [x9, #0x100]          /* GICR_ISENABLER0 */
    dsb sy
    mov x11, #GICR_RD_BASE
    mov x12, #0x10000
1:  ldr w13, [x11]
    tst w13, #(1 << 31)
    b.eq 2f
    subs x12, x12, #1
    b.ne 1b
    mov x0, #0
    ret
2:  ldr w13, [x9, #0x100]
    tst w13, #SPE_BIT
    mov x10, #1
    csel x0, x10, xzr, ne
    ret

/* Rearm at the empty aligned offset zero after the interrupt-time bytes have
 * been attributed. Pointer and limit are made sane first, PMBSR is cleared
 * second and profiling restarts last. Every ownership-significant readback
 * must be exact. x0 is one on success and zero on refusal.
 */
.balign 16
rearm_spe_buffer:
    sub sp, sp, #16
    str x30, [sp]
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmscr_el2
    bl tarwin_aarch64_spe_synchronize
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmblimitr
    adr x9, buffer_base
    ldr x19, [x9]
    adr x9, buffer_limit
    ldr x20, [x9]
    mov x0, x19
    bl tarwin_aarch64_spe_write_pmbptr
    bl tarwin_aarch64_spe_read_pmbptr
    cmp x0, x19
    b.ne rearm_failed
    orr x0, x20, #1
    bl tarwin_aarch64_spe_write_pmblimitr
    bl tarwin_aarch64_spe_read_pmblimitr
    orr x10, x20, #SPE_LIMIT_CONTROL_MASK
    and x0, x0, x10
    orr x11, x20, #1
    cmp x0, x11
    b.ne rearm_failed
    mov x0, #0
    bl tarwin_aarch64_spe_write_pmbsr
    bl tarwin_aarch64_spe_read_pmbsr
    cbnz x0, rearm_failed
    mov x0, #SPE_CONTROL_KERNEL
    bl tarwin_aarch64_spe_write_pmscr_el2
    bl tarwin_aarch64_spe_read_pmscr_el2
    movz x10, #SPE_CONTROL_MASK
    and x0, x0, x10
    cmp x0, #SPE_CONTROL_KERNEL
    b.ne rearm_failed
    mov x0, #1
    ldr x30, [sp]
    add sp, sp, #16
    ret
rearm_failed:
    mov x0, #0
    ldr x30, [sp]
    add sp, sp, #16
    ret

/* Probe interrupt dispatcher. It follows the exact route contract: foreign
 * INTIDs touch nothing, mask precedes PMBSR ownership, source status remains
 * set while bytes are attributed, the consumed buffer is rearmed before the
 * level-sensitive line is enabled again, and only then are priority drop and
 * deactivation written.
 */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    cmp x1, #5                    /* current EL using SPx, IRQ */
    b.ne fail_dispatch
    sub sp, sp, #48
    stp x30, x19, [sp]
    stp x20, x21, [sp, #16]
    str x22, [sp, #32]
    bl tarwin_aarch64_icc_read_iar1
    cmp x0, #SPE_PPI
    b.ne fail_dispatch
    mov x21, x0                   /* acknowledged intid */

    bl mask_spe_line
    cmp x0, #1
    b.ne fail_attribution
    bl tarwin_aarch64_spe_synchronize
    bl tarwin_aarch64_spe_read_pmbsr
    mov x19, x0                   /* PMBSR, left set until rearm */
    tst x19, #(1 << 17)            /* PMBSR.S */
    b.eq fail_attribution
    ubfx x10, x19, #26, #6         /* event class */
    cbnz x10, fail_attribution
    and x10, x19, #0xffff          /* whole buffer-status syndrome */
    cmp x10, #1                    /* full buffer */
    b.ne fail_attribution

    bl tarwin_aarch64_spe_read_pmbptr
    mov x20, x0
    adr x9, buffer_base
    ldr x10, [x9]
    cmp x20, x10
    b.lo fail_attribution
    adr x9, buffer_limit
    ldr x11, [x9]
    cmp x20, x11
    b.hi fail_attribution
    sub x10, x20, x10
    cbz x10, fail_attribution
    cmp x10, #SPE_BUFFER_LENGTH
    b.hi fail_attribution
    adr x9, last_bytes_written
    str x10, [x9]
    adr x9, last_status
    str x19, [x9]
    adr x9, last_pointer
    str x20, [x9]

    /* At this point the event's bytes belong to the probe and are treated
     * as consumed: the test's evidence is the exact byte count and source
     * status, not packet policy. Rearm and publish before CPU completion.
     */
    bl rearm_spe_buffer
    cmp x0, #1
    b.ne fail_rearm
    bl publish_spe_line
    cmp x0, #1
    b.ne fail_rearm

    mov x0, x21
    bl tarwin_aarch64_icc_write_eoir1
    mov x0, x21
    bl tarwin_aarch64_icc_write_dir

    adr x10, event_count
    ldr x11, [x10]
    add x11, x11, #1
    str x11, [x10]
    ldr x22, [sp, #32]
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
pass_message: .asciz "AARCH64-SPE-INTERRUPT-EXACT\n"
absent_message: .asciz "AARCH64-SPE-INTERRUPT-ABSENT\n"
install_message: .asciz "AARCH64-SPE-INTERRUPT-VECTOR-INSTALL-FAILED\n"
cpu_init_message: .asciz "AARCH64-SPE-INTERRUPT-CPU-INIT-FAILED\n"
discovery_message: .asciz "AARCH64-SPE-INTERRUPT-DISCOVERY-FAILED\n"
line_install_message: .asciz "AARCH64-SPE-INTERRUPT-LINE-INSTALL-FAILED\n"
arm_message: .asciz "AARCH64-SPE-INTERRUPT-ARM-FAILED\n"
buffer_program_message: .asciz "AARCH64-SPE-INTERRUPT-BUFFER-PROGRAM-FAILED\n"
control_program_message: .asciz "AARCH64-SPE-INTERRUPT-CONTROL-PROGRAM-FAILED\n"
timeout_message: .asciz "AARCH64-SPE-INTERRUPT-TIMEOUT\n"
disarm_message: .asciz "AARCH64-SPE-INTERRUPT-DISARM-FAILED\n"
attribution_message: .asciz "AARCH64-SPE-INTERRUPT-ATTRIBUTION-FAILED\n"
rearm_message: .asciz "AARCH64-SPE-INTERRUPT-REARM-FAILED\n"
dispatch_message: .asciz "AARCH64-SPE-INTERRUPT-DISPATCH-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
profiling_id: .space 8
event_support_mask: .space 8
buffer_base: .space 8
buffer_limit: .space 8
last_bytes_written: .space 8
last_status: .space 8
last_pointer: .space 8
event_count: .space 8
workload_word: .space 8
.balign 4096
spe_buffer: .space 8192
.balign 16
.space 4096
boot_stack_top:
.balign 16
.space 8192
exception_stack_top:
