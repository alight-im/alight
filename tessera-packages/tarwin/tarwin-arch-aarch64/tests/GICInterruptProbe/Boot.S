/*
 * Bare-metal execution probe for the real GICv3 interrupt path used by
 * Tarwin's aarch64 exception entry. It runs at EL2 on QEMU's virt machine.
 * Semihosting is only the harness output/exit mechanism; the vector entry,
 * CPU-interface primitives and GIC architecture under test are production
 * mechanisms. The fixed addresses are QEMU virt's architectural test fixture:
 * GICD at 0x08000000, CPU0 RD_base at 0x080a0000 and SGI_base at 0x080b0000.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.equ GICD_BASE, 0x08000000
.equ GICR_SGI_BASE, 0x080b0000
.equ TIMER_PPI, 26
.equ TIMER_BIT, (1 << 26)
.equ GICD_CTLR_ARE_NS, (1 << 4)
.equ GICD_CTLR_ENABLE_GROUP1_AFFINITY, (1 << 1)
.equ GICD_CTLR_ENABLE_GROUP1, (1 << 0)

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1                 /* Current-EL exceptions use SPx. */
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* Publish the exact four-word TPIDR_EL1 control block consumed by the
     * vector entry: exception-stack top, zero nesting, no user GCS gate and
     * no MTE gate.
     */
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

    /* Enable non-secure affinity routing and non-secure Group 1.  These are
     * the architectural GICD_CTLR bits 4, 1 and 0 in the non-secure view;
     * losing one leaves the CPU interface unable to deliver Tarwin's interrupts.
     */
    mov x9, #GICD_BASE
    mov w10, #(GICD_CTLR_ARE_NS | GICD_CTLR_ENABLE_GROUP1_AFFINITY | GICD_CTLR_ENABLE_GROUP1)
    str w10, [x9]
    dsb sy
1:  ldr w10, [x9]
    tst w10, #(1 << 31)            /* GICD_CTLR.RWP */
    b.ne 1b
    tst w10, #GICD_CTLR_ARE_NS
    b.eq fail_no_arens
    tst w10, #GICD_CTLR_ENABLE_GROUP1_AFFINITY
    b.eq fail_no_group1ns
    tst w10, #GICD_CTLR_ENABLE_GROUP1
    b.eq fail_no_group1

    /* Wake CPU0's redistributor. */
    mov x9, #0x080a0000
    ldr w10, [x9, #0x14]           /* GICR_WAKER */
    bic w10, w10, #2               /* clear ProcessorSleep */
    str w10, [x9, #0x14]
    dsb sy
1:  ldr w10, [x9, #0x14]
    tst w10, #6                    /* ProcessorSleep or ChildrenAsleep */
    b.ne 1b

    /* Use the EL2 physical-timer PPI number as a non-secure Group-1
     * ordinary-priority interrupt, but drive its pending state architecturally
     * through the redistributor.  Keeping the virtual timer out of this probe
     * makes the priority-gate assertion deterministic: the interrupt is
     * pending while ICC_PMR masks it, never merely scheduled to arrive at an
     * implementation-defined time after the gate opens.  It starts disabled
     * and non-pending; the first interrupt is enabled only after the CPU
     * interface is ready.
     */
    mov x9, #GICR_SGI_BASE
    mov w10, #TIMER_BIT
    str w10, [x9, #0x80]           /* GICR_IGROUPR0 */
    str w10, [x9, #0x180]          /* GICR_ICENABLER0 */
    str w10, [x9, #0x280]          /* GICR_ICPENDR0 */
    mov w11, #0xa0                 /* ordinary interrupt priority */
    strb w11, [x9, #(0x400 + TIMER_PPI)]
    dsb sy

    /* Run the production local CPU-interface initializer.  Then seed one
     * inherited active-priority bit and run it again: warm-reset state must be
     * cleared before Group 1 is enabled for Tarwin, not carried into interrupt
     * delivery as an invisible preemption ceiling.
     */
    /* Enable the system-register CPU interface once with 0xf0, canonical for
     * every legal width, before ICC_CTLR can be read.  x8 then carries this
     * implementation's canonical maximum PMR byte across later initializer
     * calls rather than assuming a fixed five-bit QEMU priority space.
     */
    mov x0, #0xf0
    bl tarwin_aarch64_gic_cpu_init
    cmp x0, #1
    b.ne fail_cpu_init
    mrs x10, icc_ctlr_el1
    ubfx x10, x10, #8, #3
    add x10, x10, #1               /* implemented priority bits 4...8 */
    mov x11, #8
    sub x11, x11, x10              /* unimplemented low-bit count */
    mov x12, #0xff
    lsr x12, x12, x11
    lsl x8, x12, x11               /* canonical maximum mask */
    mov x0, x8
    bl tarwin_aarch64_gic_cpu_init
    cmp x0, #1
    b.ne fail_cpu_init
    mov x10, #1
    msr icc_ap1r0_el1, x10
    mov x0, x8
    bl tarwin_aarch64_gic_cpu_init
    cmp x0, #1
    b.ne fail_cpu_init
    mrs x10, icc_ap1r0_el1
    cbnz x10, fail_active_priority

    /* First round: ordinary delivery.  The dispatcher must acknowledge the
     * architectural PPI ID, clear the pending source, mask it in the
     * redistributor, drop priority and deactivate it before returning.
     */
    mov x9, #GICR_SGI_BASE
    mov w10, #TIMER_BIT
    str w10, [x9, #0x100]          /* GICR_ISENABLER0 */
    dsb sy
    str w10, [x9, #0x200]          /* GICR_ISPENDR0: one exact pending interrupt */
    dsb sy
    msr daifclr, #2                /* unmask IRQs; other classes stay masked */

    mov x20, #0x200000
1:  adr x9, irq_count
    ldr x21, [x9]
    cmp x21, #1
    b.hs first_received
    wfi
    subs x20, x20, #1
    b.ne 1b
    b fail_timeout

first_received:
    /* Kernel masking must really have cleared the redistributor enable. */
    mov x9, #GICR_SGI_BASE
    ldr w10, [x9, #0x100]
    tst w10, #TIMER_BIT
    b.ne fail_mask

    /* Second round: the same pending interrupt is not delivered while its
     * ordinary priority is masked by ICC_PMR, then is delivered without being
     * regenerated when the priority mask is lifted.
     */
    mov x10, #0x30
    msr icc_pmr_el1, x10
    isb
    mov w10, #TIMER_BIT
    str w10, [x9, #0x100]          /* Interrupt.complete-style unmask. */
    dsb sy
    str w10, [x9, #0x200]          /* pending while the priority gate closes */
    dsb sy

    mov x20, #0x20000
1:  adr x9, irq_count
    ldr x21, [x9]
    cmp x21, #1
    b.ne fail_masked_delivery
    subs x20, x20, #1
    b.ne 1b

    mov x10, #0xff
    msr icc_pmr_el1, x10
    isb
    mov x20, #0x200000
1:  adr x9, irq_count
    ldr x21, [x9]
    cmp x21, #2
    b.hs second_received
    wfi
    subs x20, x20, #1
    b.ne 1b
    b fail_timeout

second_received:
    mov x9, #GICR_SGI_BASE
    ldr w10, [x9, #0x100]
    tst w10, #TIMER_BIT
    b.ne fail_mask
    mrs x9, tpidr_el1
    ldr x10, [x9, #8]
    cbnz x10, fail_nesting

pass:
    adr x1, pass_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

fail_install:
    adr x1, install_message
    b fail_with_message
fail_cpu_init:
    adr x1, cpu_init_message
    b fail_with_message
fail_active_priority:
    adr x1, active_priority_message
    b fail_with_message
fail_no_arens:
    adr x1, no_arens_message
    b fail_with_message
fail_no_group1ns:
    adr x1, no_group1ns_message
    b fail_with_message
fail_no_group1:
    adr x1, no_group1_message
    b fail_with_message
fail_timeout:
    adr x1, timeout_message
    b fail_with_message
fail_mask:
    adr x1, mask_message
    b fail_with_message
fail_masked_delivery:
    adr x1, masked_message
    b fail_with_message
fail_nesting:
    adr x1, nesting_message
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
 * the frame and x1 the vector slot. It follows Tarwin §18.2's architecture
 * half exactly: acknowledge the interrupt, mask its redistributor enable,
 * quiesce the interrupt source, drop priority and deactivate it.  Only
 * caller-saved registers are used; the entry restores the interrupted state.
 */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    cmp x1, #5                    /* current EL using SPx, IRQ */
    b.ne fail_dispatch
    sub sp, sp, #16               /* preserve the dispatcher link across primitive calls */
    str x30, [sp]
    bl tarwin_aarch64_icc_read_iar1
    mov x9, x0
    cmp x9, #TIMER_PPI
    b.ne fail_dispatch
    adr x15, last_interrupt
    str x9, [x15]

    mov x11, #GICR_SGI_BASE
    mov w12, #TIMER_BIT
    str w12, [x11, #0x280]         /* quiesce the exact pending source */
    str w12, [x11, #0x180]         /* kernel handler masks the interrupt */
    dsb sy
    adr x15, last_interrupt
    ldr x0, [x15]
    bl tarwin_aarch64_icc_write_eoir1   /* priority drop */
    adr x15, last_interrupt
    ldr x0, [x15]
    bl tarwin_aarch64_icc_write_dir     /* separate deactivation */

    adr x10, irq_count
    ldr x11, [x10]
    add x11, x11, #1
    str x11, [x10]
    ldr x30, [sp]
    add sp, sp, #16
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
/* No probe step requests thread work: reaching it is a failure. */
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail_dispatch

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-GIC-INTERRUPT-MASK-EOI\n"
install_message: .asciz "AARCH64-GIC-VECTOR-INSTALL-FAILED\n"
cpu_init_message: .asciz "AARCH64-GIC-CPU-INIT-FAILED\n"
active_priority_message: .asciz "AARCH64-GIC-ACTIVE-PRIORITY-NOT-CLEARED\n"
no_arens_message: .asciz "AARCH64-GICD-NO-ARENS\n"
no_group1ns_message: .asciz "AARCH64-GICD-NO-GROUP1NS\n"
no_group1_message: .asciz "AARCH64-GICD-NO-GROUP1\n"
timeout_message: .asciz "AARCH64-GIC-INTERRUPT-TIMEOUT\n"
mask_message: .asciz "AARCH64-GIC-MASK-UNMASK-FAILED\n"
masked_message: .asciz "AARCH64-GIC-PRIORITY-MASK-FAILED\n"
nesting_message: .asciz "AARCH64-GIC-NESTING-FAILED\n"
dispatch_message: .asciz "AARCH64-GIC-DISPATCH-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
irq_count: .space 8
last_interrupt: .space 8
.balign 16
.space 4096
boot_stack_top:
.balign 16
.space 8192
exception_stack_top:
