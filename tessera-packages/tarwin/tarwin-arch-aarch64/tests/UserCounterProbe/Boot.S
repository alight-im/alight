/*
 * Bare-metal execution probe for the aarch64 process counter grant. It runs
 * in the EL2&0 VHE host regime and proves on the real exception entry/exit
 * machinery that CNTVCT_EL0 is closed before its CNTHCTL_EL2 grant, that the
 * grant admits CNTVCT_EL0 and CNTFRQ_EL0 at EL0 without opening CNTPCT_EL0,
 * and that CNTVOFF_EL2 writes are exact while the fixed E2H+TGE host regime
 * itself keeps the process-visible virtual counter on the host physical time
 * base independent of that guest-virtualization offset.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.arch armv8.5-a

.equ PROBE_ESR_EC_SYS64, 0x18
.equ PROBE_ESR_EC_SVC64, 0x15
.equ PROBE_SELECT_REPORT, 1
.equ PROBE_SKIP_EVIDENCE, 0xc0ff
.equ PROBE_PASS_WORD, 0xA11C0DE
.equ PROBE_COUNTER_BOUND, 0x1000000
.equ PROBE_TEST_OFFSET_SHIFT, 36

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* E2H | RW | TGE, the fixed host regime whose CNTHCTL layout this
     * package publishes.  Without TGE the lower-EL counter trap would go to
     * an EL1 that does not exist in this composition.
     */
    mov x9, #((1 << 27) | (1 << 31))
    movk x9, #(1 << 2), lsl #32
    msr hcr_el2, x9
    isb

    /* Exception frames always save and restore the ordinary vector lane. */
    mov x9, #(3 << 20)
    msr cptr_el2, x9
    msr cpacr_el1, x9
    isb

    /* Prove that the offset primitive is bit exact. In this fixed E2H host
     * regime the register is guest-virtualization state, not an offset of the
     * host counter view: even with a large nonzero value, EL2's physical and
     * virtual counter reads remain on the same time base apart from the small
     * time between the two reads.
     */
    mov x0, #1
    lsl x0, x0, #PROBE_TEST_OFFSET_SHIFT
    mov x19, x0
    bl tarwin_aarch64_write_cntvoff
    bl tarwin_aarch64_read_cntvoff
    cmp x0, x19
    b.ne fail_boot
    isb
    mrs x9, cntpct_el0
    isb
    mrs x10, cntvct_el0
    sub x11, x9, x10
    cmp x11, #0
    cneg x11, x11, mi
    mov x12, #0x100000
    cmp x11, x12
    b.hs fail_boot
    /* Close all four user counter/timer access bits while preserving every
     * other CNTHCTL field.  The first user read must trap in this state.
     */
    bl tarwin_aarch64_read_cnthctl
    mov x9, #0x303
    bic x0, x0, x9
    bl tarwin_aarch64_write_cnthctl
    bl tarwin_aarch64_read_cnthctl
    mov x10, #0x303
    and x9, x0, x10
    cbnz x9, fail_boot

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
    b.ne fail_boot

    adr x9, user_frame
    adr x10, user_stack_top
    str x10, [x9, #TARWIN_FRAME_SP]
    adr x10, user_main
    str x10, [x9, #TARWIN_FRAME_ELR]
    str xzr, [x9, #TARWIN_FRAME_SPSR]
    mov x0, x9
    adr x1, thread_kernel_stack_top
    bl tarwin_aarch64_eret_frame
    b fail_boot

/* EL0 evidence program.  The first counter read traps and is re-executed
 * after the dispatcher opens the virtual-counter grant; the physical counter
 * remains closed and its trap is skipped with exact frame evidence in x23.
 */
.balign 16
user_main:
    mov x23, xzr
    mrs x20, cntvct_el0
    mrs x21, cntfrq_el0
    mrs x22, cntpct_el0
    mov w9, #PROBE_SKIP_EVIDENCE
    cmp x23, x9
    b.ne user_fail
    cbz x21, user_fail
    mov w0, #(PROBE_PASS_WORD & 0xffff)
    movk w0, #(PROBE_PASS_WORD >> 16), lsl #16
    mov x8, #PROBE_SELECT_REPORT
    svc #0
user_fail:
    mov x0, xzr
    mov x8, #PROBE_SELECT_REPORT
    svc #0
0:  b 0b

/* Composition dispatcher for this probe. x0 is the exception frame and x1
 * the architectural vector slot.  Counter traps use the system-register trap
 * class; the completed user program reports through svc #0.
 */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    sub sp, sp, #16
    str x30, [sp]
    str x0, [sp, #8]
    cmp x1, #8                    /* lower AArch64 EL, synchronous */
    b.ne fail_dispatch
    ldr x9, [x0, #TARWIN_FRAME_ESR]
    ubfx x10, x9, #26, #6
    cmp x10, #PROBE_ESR_EC_SYS64
    b.eq dispatch_counter_trap
    cmp x10, #PROBE_ESR_EC_SVC64
    b.eq dispatch_report
    b fail_dispatch

dispatch_counter_trap:
    adr x9, counter_trap_count
    ldr x10, [x9]
    cmp x10, #0
    b.eq dispatch_open_virtual_counter
    cmp x10, #1
    b.ne fail_dispatch

    /* The physical counter must still be closed after only the virtual
     * counter grant.  Leave the instruction's destination untouched, place
     * distinct evidence in user x23 and skip exactly this trapped MRS.
     */
    mov x11, #2
    str x11, [x9]
    mov w12, #PROBE_SKIP_EVIDENCE
    str x12, [x0, #(8 * 23)]
    ldr x12, [x0, #TARWIN_FRAME_ELR]
    add x12, x12, #4
    str x12, [x0, #TARWIN_FRAME_ELR]
    b dispatch_return

dispatch_open_virtual_counter:
    mov x11, #1
    str x11, [x9]
    bl tarwin_aarch64_read_cnthctl
    mov x9, #0x303
    bic x0, x0, x9
    orr x0, x0, #(1 << 1)
    str x0, [sp, #8]             /* exact expected readback across calls */
    bl tarwin_aarch64_write_cnthctl
    bl tarwin_aarch64_read_cnthctl
    ldr x9, [sp, #8]
    cmp x0, x9
    b.ne fail_dispatch
    tst x0, #(1 << 0)              /* physical counter remains closed */
    b.ne fail_dispatch
    /* Do not advance ELR: the original CNTVCT read is re-executed and must
     * now succeed.  That is stronger evidence than merely decoding a trap.
     */
    b dispatch_return

dispatch_report:
    ldr x9, [x0, #64]             /* user x8 */
    cmp x9, #PROBE_SELECT_REPORT
    b.ne fail_dispatch
    adr x9, counter_trap_count
    ldr x10, [x9]
    cmp x10, #2
    b.ne fail_dispatch
    ldr x9, [x0, #(8 * 21)]
    cbz x9, fail_user_report       /* CNTFRQ was visible and nonzero */
    ldr x9, [x0, #(8 * 23)]
    mov w10, #PROBE_SKIP_EVIDENCE
    cmp x9, x10
    b.ne fail_user_report
    bl tarwin_aarch64_read_cntvoff
    mov x14, #1
    lsl x14, x14, #PROBE_TEST_OFFSET_SHIFT
    cmp x0, x14
    b.ne fail_user_report
    ldr x13, [sp, #8]             /* frame pointer across the primitive call */

    /* Even with the large guest-virtualization offset still installed, the
     * user-visible virtual counter sample and the host physical counter are
     * one monotonic time base in the fixed E2H+TGE host regime. Exact equality
     * is not possible across instructions, but a bounded difference is exact
     * evidence that the user read did not subtract the large offset.
     */
    isb
    mrs x10, cntpct_el0
    ldr x11, [x13, #(8 * 20)]
    sub x11, x10, x11
    cmp x11, #0
    cneg x11, x11, mi
    mov x12, #PROBE_COUNTER_BOUND
    cmp x11, x12
    b.hs fail_user_report

    ldr x9, [x13, #0]
    mov w10, #(PROBE_PASS_WORD & 0xffff)
    movk w10, #(PROBE_PASS_WORD >> 16), lsl #16
    cmp x9, x10
    b.eq pass
    b fail_user_report

dispatch_return:
    ldr x30, [sp]
    add sp, sp, #16
    ret

pass:
    adr x1, pass_message
    b finish
fail_boot:
    adr x1, boot_message
    b finish
fail_user_report:
    adr x1, user_message
    b finish
fail_dispatch:
    adr x1, dispatch_message
finish:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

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
pass_message: .asciz "AARCH64-USER-COUNTER-GRANT\n"
boot_message: .asciz "AARCH64-USER-COUNTER-BOOT-FAILED\n"
user_message: .asciz "AARCH64-USER-COUNTER-USER-FAILED\n"
dispatch_message: .asciz "AARCH64-USER-COUNTER-DISPATCH-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
counter_trap_count: .space 8
user_frame: .space TARWIN_FRAME_ALLOC
.balign 16
.space 4096
boot_stack_top:
.balign 16
.space 8192
exception_stack_top:
.balign 16
.space 4096
thread_kernel_stack_top:
.balign 16
.space 4096
user_stack_top:
