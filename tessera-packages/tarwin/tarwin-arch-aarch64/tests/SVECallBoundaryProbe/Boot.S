/*
 * Bare-metal execution probe for SVE state across Tarwin's aarch64 user-mode
 * system-call boundary. It runs at EL2 on QEMU's virt machine, publishes the
 * VHE host regime the composition uses (HCR_EL2 E2H, TGE and RW), admits
 * ordinary vector and SVE execution for EL0, programs a 256-bit vector length
 * and enters EL0 through tarwin_aarch64_eret_frame. The user program makes the
 * upper half of z0 architecturally nonzero, crosses svc #0 through the real
 * vector entry and proves the complete scalable register still has its upper
 * lanes on return. The inherited scalar-boundary checks remain in place so the
 * probe fails if preserving SVE regressed ordinary user state.
 *
 * This is the regression for the exception-exit vector-lane hazard: reloading
 * q0 with an AArch64 load zeroes z0 bits 128...255 at this vector length.
 * Semihosting is only the harness output/exit mechanism, executed at EL2 by
 * the dispatcher's terminal paths; the code under test is Entry.S.
 */

.arch armv8.5-a
.arch_extension sve2

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

/* Probe-owned calling convention over svc #0: x8 is the call selector,
 * x0...x5 the arguments and x0 the result. Selector 1 folds the arguments;
 * selector 2 is the terminal report. svc #7 is the nonzero-immediate case.
 */
.equ PROBE_CALL_FOLD, 1
.equ PROBE_CALL_REPORT, 2
.equ PROBE_NONZERO_IMM, 7
.equ PROBE_PASS_WORD, 0xA11C0DE
.equ PROBE_FAIL_WORD, 0xFA17
.equ PROBE_FOLD_BIAS, 0x5151
/* The process thread-ID word is 0x544C53555F415243, assembled in 16-bit
 * chunks at every use because no single mov encodes it.
 */

/* EC 0b010101: supervisor call from AArch64. */
.equ PROBE_ESR_EC_SVC64, 0x15

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1                 /* Current-EL exceptions use SPx. */
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* Host VHE regime: E2H (34) selects the EL2&0 translation regime, RW (31)
     * requires AArch64 below EL2 and TGE (27) routes lower-EL exceptions to
     * EL2. Without TGE the user svc would target an EL1 that does not exist.
     */
    /* Bits 27 and 31 share one 16-bit mov chunk: they must be constructed
     * together or the second move key would overwrite the first.
     */
    mov x9, #((1 << 27) | (1 << 31))
    movk x9, #(1 << 2), lsl #32
    msr hcr_el2, x9
    isb

    /* Once E2H is written, CPTR_EL2 takes its CPACR-form host layout. Admit
     * the ordinary unit and non-streaming SVE both in the host and for user
     * EL0, then program ZCR_EL2 to 256 bits. QEMU's max CPU implements that
     * length; rdvl is the write/read witness, so a machine that cannot supply
     * upper lanes cannot silently pass this regression.
     */
    mov x9, #(3 << 20)
    orr x9, x9, #(3 << 16)
    msr cptr_el2, x9
    msr cpacr_el1, x9
    mov x10, #1                   /* ZCR_EL2.LEN 1: 256 bits */
    msr zcr_el2, x10
    isb
    rdvl x11, #1
    cmp x11, #32
    b.ne fail_boot

    /* Publish the per-CPU TPIDR_EL1 control block consumed by the vector
     * entry: exception-stack top, zero nesting, no user GCS gate, no MTE
     * gate and no speculation mitigation beyond the mandatory SB.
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
    b.ne fail_boot

    /* Construct the first user frame: ELR is the user program, SP the user
     * stack top, SPSR EL0t (M[3:0] zero) with architected exceptions unmasked
     * as a running process has them, and TPIDR_EL0 the process's word. The
     * block is zero-filled bss, so every vector register starts zero.
     */
    adr x9, user_frame
    adr x10, user_stack_top
    str x10, [x9, #TARWIN_FRAME_SP]
    adr x10, user_main
    str x10, [x9, #TARWIN_FRAME_ELR]
    str xzr, [x9, #TARWIN_FRAME_SPSR]
    mov x10, #0x5243
    movk x10, #0x5F41, lsl #16
    movk x10, #0x5355, lsl #32
    movk x10, #0x544C, lsl #48
    str x10, [x9, #TARWIN_FRAME_TPIDR]

    mov x0, x9
    adr x1, thread_kernel_stack_top
    bl tarwin_aarch64_eret_frame   /* Never returns on a valid frame. */
    b fail_boot

/* ------------------------------------------------------------------ */
/* User-mode program at EL0.                                           */
/* ------------------------------------------------------------------ */
.balign 16
user_main:
    /* Executing at all is half the proof: the kernel's eret ran. Confirm
     * the environment the frame promised: user stack pointer and the
     * process thread-ID word, both readable at EL0.
     */
    adr x9, user_stack_top
    cmp sp, x9
    b.ne user_fail
    mrs x9, tpidr_el0
    mov x10, #0x5243
    movk x10, #0x5F41, lsl #16
    movk x10, #0x5355, lsl #32
    movk x10, #0x544C, lsl #48
    cmp x9, x10
    b.ne user_fail

    /* Make every byte of z0, including bits 128...255, architecturally
     * nonzero before crossing the system-call boundary.
     */
    ptrue p0.b
    mov z0.b, p0/m, #0xaa

    /* Callee-owned markers the boundary must preserve. */
    mov x19, #0x119
    mov x20, #0x220
    mov x21, #0x321
    mov x22, #0x422
    mov x23, #0x523
    mov x24, #0x624

    /* Fold call: six argument words the dispatcher re-adds at the machine
     * boundary, biased by its constant. 0x101+0x202+0x303+0x404+0x505+0x606
     * is 0x1515, plus 0x5151 is 0x6666.
     */
    mov x0, #0x101
    mov x1, #0x202
    mov x2, #0x303
    mov x3, #0x404
    mov x4, #0x505
    mov x5, #0x606
    mov x8, #PROBE_CALL_FOLD
    svc #0

    mov x9, #(PROBE_FOLD_BIAS + 0x1515)
    cmp x0, x9
    b.ne user_fail
    cmp x1, #0x202
    b.ne user_fail
    cmp x2, #0x303
    b.ne user_fail
    cmp x3, #0x404
    b.ne user_fail
    cmp x4, #0x505
    b.ne user_fail
    cmp x5, #0x606
    b.ne user_fail
    cmp x19, #0x119
    b.ne user_fail
    cmp x20, #0x220
    b.ne user_fail
    cmp x21, #0x321
    b.ne user_fail
    cmp x22, #0x422
    b.ne user_fail
    cmp x23, #0x523
    b.ne user_fail
    cmp x24, #0x624
    b.ne user_fail

    /* The interrupted user stack pointer must not have moved: this svc is
     * entered and left with sp still exactly at the frame's published top.
     */
    adr x9, user_stack_top
    cmp sp, x9
    b.ne user_fail

    /* The regression itself: z0 bits 128...255 must still be 0xaa after the
     * completed svc. At the programmed 256-bit length, bytes 16...31 are the
     * upper half; the first sixteen bytes are also checked so a failed SVE
     * write cannot masquerade as a pass. A q0 reload on exception exit would
     * preserve the low half and zero this upper half.
     */
    adr x9, sve_roundtrip_output
    str z0, [x9]
    mov x11, #0xaaaa
    movk x11, #0xaaaa, lsl #16
    movk x11, #0xaaaa, lsl #32
    movk x11, #0xaaaa, lsl #48
    ldr x10, [x9]
    cmp x10, x11
    b.ne user_fail
    ldr x10, [x9, #16]
    cmp x10, x11
    b.ne user_fail
    ldr x10, [x9, #24]
    cmp x10, x11
    b.ne user_fail

    /* Nonzero-immediate evidence: the dispatcher answers the nonzero
     * immediate with its witness constant instead of folding.
     */
    mov x8, #PROBE_CALL_FOLD
    svc #PROBE_NONZERO_IMM
    cmp x0, #0x77
    b.ne user_fail

    /* Report pass through the terminal call. */
    mov w0, #(PROBE_PASS_WORD & 0xffff)
    movk w0, #(PROBE_PASS_WORD >> 16), lsl #16
    mov x8, #PROBE_CALL_REPORT
    svc #0
    /* A returned report call is a failure by itself. */
user_fail:
    mov x0, #PROBE_FAIL_WORD
    mov x8, #PROBE_CALL_REPORT
    svc #0
0:  b 0b

/* ------------------------------------------------------------------ */
/* Composition-supplied dispatcher, running at EL2 on the per-CPU       */
/* exception stack. x0 is the frame and x1 the architectural vector slot.*/
/* ------------------------------------------------------------------ */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    cmp x1, #8                    /* lower AArch64 EL, synchronous */
    b.ne fail_dispatch
    mrs x9, tpidr_el1
    ldr x10, [x9, #TARWIN_PERCPU_EXCEPTION_NESTING]
    cmp x10, #1                   /* first-level entry owns the stack */
    b.ne fail_dispatch
    adr x11, exception_stack_base
    cmp x0, x11
    b.lo fail_dispatch
    adr x11, exception_stack_top
    cmp x0, x11
    b.hs fail_dispatch

    ldr x12, [x0, #TARWIN_FRAME_ESR]
    ubfx x13, x12, #26, #6
    cmp x13, #PROBE_ESR_EC_SVC64
    b.ne fail_dispatch
    ldr x14, [x0, #TARWIN_FRAME_SPSR]
    tst x14, #0xf                 /* interrupted state is EL0t */
    b.ne fail_dispatch
    ldr x14, [x0, #TARWIN_FRAME_SP]
    adr x15, user_stack_top
    cmp x14, x15
    b.ne fail_dispatch
    ldr x14, [x0, #TARWIN_FRAME_TPIDR]
    mov x15, #0x5243
    movk x15, #0x5F41, lsl #16
    movk x15, #0x5355, lsl #32
    movk x15, #0x544C, lsl #48
    cmp x14, x15
    b.ne fail_dispatch

    ubfx x13, x12, #0, #16        /* svc immediate */
    cbnz x13, dispatch_nonzero_immediate
    ldr x14, [x0, #64]            /* user x8: the call selector */
    cmp x14, #PROBE_CALL_REPORT
    b.eq dispatch_report
    cmp x14, #PROBE_CALL_FOLD
    b.ne fail_dispatch

    /* Fold the six argument words exactly as the user program predicts. */
    ldp x9, x10, [x0, #0]
    ldp x11, x12, [x0, #16]
    ldp x13, x14, [x0, #32]
    add x9, x9, x10
    add x11, x11, x12
    add x13, x13, x14
    add x9, x9, x11
    add x9, x9, x13
    mov x10, #PROBE_FOLD_BIAS
    add x9, x9, x10
    str x9, [x0, #0]
    b dispatch_advance_and_return

dispatch_nonzero_immediate:
    cmp x13, #PROBE_NONZERO_IMM
    b.ne fail_dispatch
    mov x9, #0x77                 /* nonzero-immediate witness */
    str x9, [x0, #0]

dispatch_advance_and_return:
    /* A completed svc leaves the exception link already pointing at the
     * next user instruction: unlike an abort, there is nothing to
     * re-execute and nothing to skip, so the frame returns untouched.
     */
    ret

dispatch_report:
    ldr x9, [x0, #0]              /* user's report word */
    mov w10, #(PROBE_PASS_WORD & 0xffff)
    movk w10, #(PROBE_PASS_WORD >> 16), lsl #16
    cmp x9, x10
    b.eq pass
    b fail_user_report

pass:
    adr x1, pass_message
    b finish
fail_boot:
    adr x1, boot_message
    b finish
fail_user_report:
    adr x1, user_report_message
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
/* No probe step requests thread work: reaching it is a failure. */
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail_dispatch

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-SVE-CALL-BOUNDARY\n"
boot_message: .asciz "AARCH64-SVE-CALL-BOOT-FAILED\n"
user_report_message: .asciz "AARCH64-SVE-CALL-USER-FAILED\n"
dispatch_message: .asciz "AARCH64-SVE-CALL-DISPATCH-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
.balign 16
user_frame: .space TARWIN_FRAME_ALLOC
.balign 32
sve_roundtrip_output: .space 32
.balign 16
.space 4096
boot_stack_top:
.balign 16
.space 4096
thread_kernel_stack_top:
.balign 16
.space 4096
user_stack_top:
.balign 16
exception_stack_base:
.space 8192
exception_stack_top:
