/*
 * Bare-metal execution probe for Tarwin's aarch64 user guarded-control-stack
 * state across the exception boundary. It runs at EL2 on QEMU's virt machine,
 * publishes the VHE host regime, enables FEAT_GCS execution state for EL0
 * through the exact control policy of ArmInitialControlStack.control, gates
 * user GCS in the per-CPU control words and proves on the real entry/exit
 * machinery of Entry.S:
 *
 *   - first user entry installs the frame's initial GCSPR_EL0 exactly:
 *     the first svc capture must hold the published nonzero initial value,
 *     which neither the reset state nor any kernel execution can produce,
 *     and the live architected register the dispatcher reads at EL2
 *     immediately after capture must agree with the frame copy;
 *   - a dispatcher-written frame value is restored by exception return:
 *     the second entry must recapture the rewritten pointer, so a missing
 *     restore (which would recapture the previous value), a missing
 *     capture (which would leave the frame stale) and a capture of any
 *     other register state are all exact failure evidence.
 *
 * GCSPR_EL0 has no direct MSR/MRS access at EL0 (an attempt is architecturally
 * undefined, unlike the user-readable shadow-stack pointer of other
 * architectures), so user mode cannot observe the register itself. The
 * evidence chain is kernel-side but end to end: the initial value originates
 * only in the frame, user execution never touches the register, and every
 * transition of the value is therefore solely the work of the eret and
 * vector-entry machinery under test.
 *   - a zero frame continuation pointer for a lower-EL return is fatal
 *     composition state, never user-enterable: proven indirectly because
 *     every successful round trip above required the nonzero path.
 *
 * Semihosting is only the harness output/exit mechanism, executed at EL2 by
 * the terminal paths; the code under test is Entry.S.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.arch armv8.5-a
.arch_extension ras
.arch_extension rng
.arch_extension sb
.arch_extension memtag

/* Probe-owned calling convention over svc #0: x8 is the call selector.
 * Selector 1 is the capture/rewrite round trip; selector 2 is the terminal
 * report. */
.equ PROBE_CALL_ROUNDTRIP, 1
.equ PROBE_CALL_REPORT, 2
/* Distinct 8-aligned nonzero continuation-pointer witnesses. Every 16-bit
 * chunk is globally distinct so a lost write, truncation, permutation or
 * stale recapture cannot pass as another step's correct value. */
.equ PROBE_GCS_INITIAL, 0xCC01CC02CC03CC00
.equ PROBE_GCS_REWRITE, 0xCC21CC22CC23CC20
.equ PROBE_PASS_WORD, 0xA11C0DE
.equ PROBE_FAIL_WORD, 0xFA17
/* GCSCRE0_EL1 policy, the exact value of ArmInitialControlStack.control. */
.equ PROBE_GCSCRE0_CONTROL, 0x421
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

    /* FEAT_GCS evidence first: ID_AA64PFR1_EL1.GCS in bits [47:44]. Without
     * the feature this probe can prove nothing, which is a failure of the
     * execution environment rather than a pass. */
    mrs x9, s3_0_c0_c4_1          /* ID_AA64PFR1_EL1 */
    ubfx x9, x9, #44, #4
    cbz x9, fail_absent

    /* Host VHE regime: E2H (34) selects the EL2&0 translation regime, RW (31)
     * requires AArch64 below EL2 and TGE (27) routes lower-EL exceptions to
     * EL2. Without TGE the user svc would target an EL1 that does not exist.
     */
    mov x9, #((1 << 27) | (1 << 31))
    movk x9, #(1 << 2), lsl #32
    msr hcr_el2, x9
    isb

    /* FPEN 0b11 admits the ordinary floating-point and vector unit at EL2,
     * whose lane the frame machinery captures, and CPACR_EL1's pair admits
     * it for user EL0. */
    mov x9, #(3 << 20)
    msr cptr_el2, x9
    msr cpacr_el1, x9
    isb

    /* User GCS execution state: the exact EL0 control policy the security
     * composition publishes, with exact read-back evidence matching
     * armPublishUserGuardedControlStack. */
    mov x9, #PROBE_GCSCRE0_CONTROL
    msr s3_0_c2_c5_2, x9          /* GCSCRE0_EL1 */
    isb
    mrs x10, s3_0_c2_c5_2
    cmp x10, x9
    b.ne fail_boot

    /* Populate the machine-wide kernel key block and enable the exact
     * control-flow state Entry.S owns; entry installs this bank before
     * composition code runs. */
    adrp x9, tarwin_aarch64_pac_key_storage
    add x9, x9, :lo12:tarwin_aarch64_pac_key_storage
    adr x10, kernel_pac_bank
    mov x11, #5
1:  ldp x12, x13, [x10], #16
    stp x12, x13, [x9], #16
    subs x11, x11, #1
    b.ne 1b
    adrp x16, tarwin_aarch64_pac_key_storage
    add x16, x16, :lo12:tarwin_aarch64_pac_key_storage
    bl tarwin_aarch64_install_cfi

    /* Publish the per-CPU TPIDR_EL1 control block consumed by the vector
     * entry: exception-stack top, zero nesting, user GCS execution gated on,
     * no kernel GCS, no MTE gate and no speculation mitigation. */
    adr x9, percpu_control
    adr x10, exception_stack_top
    str x10, [x9, #TARWIN_PERCPU_EXCEPTION_TOP]
    str xzr, [x9, #TARWIN_PERCPU_EXCEPTION_NESTING]
    mov x11, #(1 << TARWIN_PERCPU_GCS_USER)
    str x11, [x9, #TARWIN_PERCPU_USER_GCS]
    str xzr, [x9, #TARWIN_PERCPU_MTE]
    str xzr, [x9, #TARWIN_PERCPU_SPECULATION]
    msr tpidr_el1, x9

    adr x0, tarwin_aarch64_vectors
    bl tarwin_aarch64_install_exception_vectors
    cmp x0, #1
    b.ne fail_boot

    /* Construct the first user frame: ELR is the user program, SP the user
     * stack top, SPSR EL0t with architected exceptions unmasked, and the
     * initial nonzero continuation pointer the first-entry path requires
     * under the gate. */
    adr x9, user_frame
    adr x10, user_stack_top
    str x10, [x9, #TARWIN_FRAME_SP]
    adr x10, user_main
    str x10, [x9, #TARWIN_FRAME_ELR]
    str xzr, [x9, #TARWIN_FRAME_SPSR]
    mov x10, #(PROBE_GCS_INITIAL & 0xffff)
    movk x10, #((PROBE_GCS_INITIAL >> 16) & 0xffff), lsl #16
    movk x10, #((PROBE_GCS_INITIAL >> 32) & 0xffff), lsl #32
    movk x10, #((PROBE_GCS_INITIAL >> 48) & 0xffff), lsl #48
    str x10, [x9, #TARWIN_FRAME_USER_GCSPR]

    mov x0, x9
    adr x1, thread_kernel_stack_top
    bl tarwin_aarch64_eret_frame   /* Never returns on a valid frame. */
    b fail_boot

/* ------------------------------------------------------------------ */
/* User-mode program at EL0.                                           */
/* ------------------------------------------------------------------ */
.balign 16
user_main:
    /* User mode cannot read or write its continuation pointer: every value
     * the kernel captures is solely the entry machinery's work. The first
     * call must capture the initial frame value; the second, after the
     * dispatcher's rewrite and exception return, the rewritten value. */
    mov x8, #PROBE_CALL_ROUNDTRIP
    svc #0

    /* Report pass through the terminal call. The report entry recaptures
     * the rewritten pointer, which the dispatcher validates before accepting
     * the report. */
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
    sub sp, sp, #16               /* inner bracket calls overwrite x30 */
    str x30, [sp]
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

    ldr x14, [x0, #64]            /* user x8: the call selector */
    cmp x14, #PROBE_CALL_REPORT
    b.eq dispatch_report
    cmp x14, #PROBE_CALL_ROUNDTRIP
    b.ne fail_dispatch

    /* The captured frame must hold the published initial pointer exactly:
     * user execution never touches the register, so this value proves both
     * that first entry installed the frame word and that the vector entry
     * captured the live architected register. Zero, the reset state any
     * missing install would capture, cannot pass. The live register at this
     * point still holds the user value: capture copies without destroying. */
    ldr x15, [x0, #TARWIN_FRAME_USER_GCSPR]
    mov x16, #(PROBE_GCS_INITIAL & 0xffff)
    movk x16, #((PROBE_GCS_INITIAL >> 16) & 0xffff), lsl #16
    movk x16, #((PROBE_GCS_INITIAL >> 32) & 0xffff), lsl #32
    movk x16, #((PROBE_GCS_INITIAL >> 48) & 0xffff), lsl #48
    cmp x15, x16
    b.ne fail_dispatch
    mrs x15, s3_3_c2_c5_1         /* GCSPR_EL0 still holds the captured value */
    cmp x15, x16
    b.ne fail_dispatch

    /* Rewrite the frame's continuation pointer. Exception return must
     * install it; the user-side read-back and the report entry's recapture
     * are the two independent proofs. */
    mov x16, #(PROBE_GCS_REWRITE & 0xffff)
    movk x16, #((PROBE_GCS_REWRITE >> 16) & 0xffff), lsl #16
    movk x16, #((PROBE_GCS_REWRITE >> 32) & 0xffff), lsl #32
    movk x16, #((PROBE_GCS_REWRITE >> 48) & 0xffff), lsl #48
    str x16, [x0, #TARWIN_FRAME_USER_GCSPR]

    /* A completed svc leaves the exception link already pointing at the
     * next user instruction: the frame returns untouched. */
    ldr x30, [sp]
    add sp, sp, #16
    ret

dispatch_report:
    /* The report entry is the second capture of the rewritten pointer. If
     * exception return failed to install it, this recaptures the previous
     * user value; if capture failed, the frame is stale. Both are exact
     * failure evidence, independent of the user-side read-back. */
    ldr x15, [x0, #TARWIN_FRAME_USER_GCSPR]
    mov x16, #(PROBE_GCS_REWRITE & 0xffff)
    movk x16, #((PROBE_GCS_REWRITE >> 16) & 0xffff), lsl #16
    movk x16, #((PROBE_GCS_REWRITE >> 32) & 0xffff), lsl #32
    movk x16, #((PROBE_GCS_REWRITE >> 48) & 0xffff), lsl #48
    cmp x15, x16
    b.ne fail_dispatch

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
fail_absent:
    adr x1, absent_message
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
pass_message: .asciz "AARCH64-USER-GUARDED-CONTROL\n"
boot_message: .asciz "AARCH64-USER-GCS-BOOT-FAILED\n"
absent_message: .asciz "AARCH64-USER-GCS-FEATURE-ABSENT\n"
user_report_message: .asciz "AARCH64-USER-GCS-USER-FAILED\n"
dispatch_message: .asciz "AARCH64-USER-GCS-DISPATCH-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .rodata.pac_banks,"a",%progbits
.balign 16
kernel_pac_bank:
    .quad 0x1000000000000001, 0x1000000000000002
    .quad 0x1000000000000011, 0x1000000000000012
    .quad 0x1000000000000021, 0x1000000000000022
    .quad 0x1000000000000031, 0x1000000000000032
    .quad 0x1000000000000041, 0x1000000000000042

.section .bss,"aw",%nobits
.balign 16
percpu_control:
.space TARWIN_PERCPU_CONTROL_SIZE
.balign 16
user_frame:
.space TARWIN_FRAME_TOTAL
.balign 16
boot_stack:
.space 4096
boot_stack_top:
.balign 16
thread_kernel_stack:
.space 4096
thread_kernel_stack_top:
.balign 16
user_stack:
.space 4096
user_stack_top:
.balign 16
exception_stack_base:
.space 8192
exception_stack_top:
