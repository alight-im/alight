/*
 * Bare-metal execution probe for Tarwin's aarch64 user-mode entry and system
 * call boundary. It runs at EL2 on QEMU's virt machine, publishes the VHE host
 * regime the composition uses (HCR_EL2 E2H, TGE and RW), enters EL0 through
 * tarwin_aarch64_eret_frame with a complete user frame and proves on the real
 * entry/exit machinery:
 *
 *   - user execution reaches the lower-EL synchronous vector (architectural
 *     proof the CPU ran at EL0: the slot exists only for a lower exception
 *     level), with the exact SVC class and immediate in the syndrome;
 *   - the frame captures the interrupted user SP, ELR, SPSR, TPIDR_EL0,
 *     FPCR, FPSR, every scalar register and all thirty-two ordinary vector
 *     registers exactly, on the per-CPU exception stack at nesting depth one;
 *   - a composition result written into the frame reaches user x0 and every
 *     other user register, floating-point control state and the ordinary
 *     vector lane included, is restored exactly, even when the kernel-side
 *     dispatcher deliberately uses the floating-point bracket and vector lane;
 *   - the full four-register result contract of Tarwin's system-call
 *     boundary: status, detail and both value words written by the
 *     dispatcher into frame x0...x3 reach user x0...x3 at full 64-bit
 *     width, in order, while the argument registers return intact;
 *   - a nonzero svc immediate is reported in the syndrome unchanged, which is
 *     the undefined-instruction evidence Tarwin's dispatcher classifies;
 *   - user and kernel pointer-authentication key separation: PACIA over one
 *     fixed input yields the same process signature after exception round
 *     trips, while the dispatcher's kernel signature over that input differs,
 *     proving entry restored the machine-wide bank and return restored the
 *     process bank.
 *
 * Semihosting is only the harness output/exit mechanism, executed at EL2 by
 * the dispatcher's terminal paths; the code under test is Entry.S.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.arch armv8.5-a

/* Probe-owned calling convention over svc #0: x8 is the call selector,
 * x0...x5 the arguments and x0 the result. Selector 1 folds the arguments;
 * selector 2 is the terminal report; selector 3 is the four-register result
 * contract, where the dispatcher writes frame x0...x3 with the witnesses
 * below and x4...x7 carry arguments that must return intact. Every 16-bit
 * chunk of the four witnesses is globally distinct, so a lost write, a
 * truncated width, a swapped register or a misplaced chunk is exact failure
 * evidence. svc #7 is the nonzero-immediate case.
 */
.equ PROBE_CALL_FOLD, 1
.equ PROBE_CALL_REPORT, 2
.equ PROBE_CALL_RESULT4, 3
.equ PROBE_NONZERO_IMM, 7
.equ PROBE_R4_X0, 0xC000C001C002C003
.equ PROBE_R4_X1, 0xC100C101C102C103
.equ PROBE_R4_X2, 0xC200C201C202C203
.equ PROBE_R4_X3, 0xC300C301C302C303
.equ PROBE_PASS_WORD, 0xA11C0DE
.equ PROBE_FAIL_WORD, 0xFA17
.equ PROBE_FOLD_BIAS, 0x5151
/* Exact ordinary floating-point and vector evidence.  qN is PROBE_Q_BASE + N
 * in its low half and the complement in its high half; the control word is
 * a legal nonzero rounding mode and the status word every writable
 * architectural cumulative-exception bit. */
.equ PROBE_Q_BASE, 0x5100
.equ PROBE_FPCR_VALUE, 0x00400000
.equ PROBE_FPSR_VALUE, 0x0000009f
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

    /* Once E2H is written, CPTR_EL2 takes its CPACR-form host layout and an
     * FPEN pair of zero traps every floating-point and vector access the
     * frame machinery executes at EL2. IM-015's composition order: FPEN
     * 0b11 admits the ordinary unit at EL2, and CPACR_EL1's pair admits it
     * for user EL0. SVE and SME stay trapped, as they are until machine-wide
     * evidence.
     */
    mov x9, #(3 << 20)
    msr cptr_el2, x9
    msr cpacr_el1, x9
    isb

    /* Populate the machine-wide kernel key block, then enable the exact
     * control-flow state Entry.S owns.  The process bank below is separate
     * immutable probe state; no key material enters the user frame. */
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
     * entry: exception-stack top, zero nesting, no user GCS gate, no MTE
     * gate and no speculation mitigation beyond the mandatory SB.
     */
    adr x9, percpu_control
    adr x10, exception_stack_top
    str x10, [x9, #TARWIN_PERCPU_EXCEPTION_TOP]
    str xzr, [x9, #TARWIN_PERCPU_EXCEPTION_NESTING]
    /* Publish the user-state gate only with exact feature evidence; without
     * it even reading POR_EL0 is undefined. QEMU 11.4 does not implement
     * FEAT_S1POE, so the probe carries one word below the initial user stack
     * pointer telling user code whether to exercise the register. Newer QEMU
     * runs the full evidence; older QEMU still checks the syscall boundary.
     */
    mrs x10, s3_0_c0_c7_3          /* ID_AA64MMFR3_EL1 */
    ubfx x10, x10, #16, #4
    mov x11, xzr
    mov x12, #(1 << TARWIN_PERCPU_PAC_USER)
    cmp x10, #1
    b.ne 2f
    mov x11, #1
    orr x12, x12, #(1 << TARWIN_PERCPU_POE_USER)
2:  str x12, [x9, #TARWIN_PERCPU_USER_GCS]
3:  adr x10, user_stack_top
    str x11, [x10, #-16]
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
     * block is zero-filled bss except for the exact vector state below.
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

    /* Publish exact nonzero ordinary floating-point and vector state in the
     * first frame.  First user entry must load it, the trap frame must
     * capture it and the exception return must preserve it. */
    mov x10, #PROBE_Q_BASE
    mov x11, xzr
    mov x12, #TARWIN_FRAME_Q0
1:  add x13, x10, x11
    mvn x14, x13
    add x15, x9, x12
    stp x13, x14, [x15]
    add x12, x12, #16
    add x11, x11, #1
    cmp x11, #32
    b.lo 1b
    mov x10, #(PROBE_FPCR_VALUE & 0xffff)
    movk x10, #(PROBE_FPCR_VALUE >> 16), lsl #16
    str x10, [x9, #TARWIN_FRAME_FPCR]
    mov x10, #PROBE_FPSR_VALUE
    str x10, [x9, #TARWIN_FRAME_FPSR]
    mov x10, #7                    /* initial POR_EL0: index zero unrestricted */
    str x10, [x9, #TARWIN_FRAME_USER_POR]
    adr x10, process_pac_bank
    str x10, [x9, #TARWIN_FRAME_USER_PAC_KEYS]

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

    /* First entry must have loaded the frame's exact floating-point control
     * state and ordinary vector lane. */
    mrs x9, fpcr
    mov x10, #(PROBE_FPCR_VALUE & 0xffff)
    movk x10, #(PROBE_FPCR_VALUE >> 16), lsl #16
    cmp x9, x10
    b.ne user_fail
    mrs x9, fpsr
    cmp x9, #PROBE_FPSR_VALUE
    b.ne user_fail
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    mov x9, #(PROBE_Q_BASE + \n)
    fmov x10, d\n
    cmp x10, x9
    b.ne user_fail
    mvn x9, x9
    mov x10, v\n\().d[1]
    cmp x10, x9
    b.ne user_fail
.endr

    /* First entry must have loaded POR_EL0. Replace it at EL0 so the first
     * svc proves capture of a thread-written value rather than the initial
     * frame constant.
     */
    ldr x9, [sp, #-16]
    cmp x9, #1
    b.ne 3f
    mrs x9, s3_3_c10_c2_4          /* POR_EL0 */
    cmp x9, #7
    b.ne user_fail
    mov x9, #0x175
    msr s3_3_c10_c2_4, x9          /* POR_EL0 */
3:

    /* Sign one fixed input with the process IA key before the first trap.
     * The dispatcher signs the same input at EL2; equality there would prove
     * kernel entry failed to restore the machine-wide kernel bank. */
    mov x9, #0x1357
    mov x10, #0x2468
    pacia x9, x10
    adr x11, user_pacia_signature
    str x9, [x11]

    /* Distinct evidence in every scalar register the call itself does not
     * use.  x9...x30 are live at the svc instruction and must return intact. */
    mov x9, #0x209
    mov x10, #0x20a
    mov x11, #0x20b
    mov x12, #0x20c
    mov x13, #0x20d
    mov x14, #0x20e
    mov x15, #0x20f
    mov x16, #0x210
    mov x17, #0x211
    mov x18, #0x212
    mov x19, #0x213
    mov x20, #0x214
    mov x21, #0x215
    mov x22, #0x216
    mov x23, #0x217
    mov x24, #0x218
    mov x25, #0x219
    mov x26, #0x21a
    mov x27, #0x21b
    mov x28, #0x21c
    mov x29, #0x21d
    mov x30, #0x21e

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

    cmp x6, #0
    b.ne user_fail
    cmp x7, #0
    b.ne user_fail
    mov x6, #(PROBE_FOLD_BIAS + 0x1515)
    cmp x0, x6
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
    cmp x8, #PROBE_CALL_FOLD
    b.ne user_fail
    cmp x9, #0x209
    b.ne user_fail
    cmp x10, #0x20a
    b.ne user_fail
    cmp x11, #0x20b
    b.ne user_fail
    cmp x12, #0x20c
    b.ne user_fail
    cmp x13, #0x20d
    b.ne user_fail
    cmp x14, #0x20e
    b.ne user_fail
    cmp x15, #0x20f
    b.ne user_fail
    cmp x16, #0x210
    b.ne user_fail
    cmp x17, #0x211
    b.ne user_fail
    cmp x18, #0x212
    b.ne user_fail
    cmp x19, #0x213
    b.ne user_fail
    cmp x20, #0x214
    b.ne user_fail
    cmp x21, #0x215
    b.ne user_fail
    cmp x22, #0x216
    b.ne user_fail
    cmp x23, #0x217
    b.ne user_fail
    cmp x24, #0x218
    b.ne user_fail
    cmp x25, #0x219
    b.ne user_fail
    cmp x26, #0x21a
    b.ne user_fail
    cmp x27, #0x21b
    b.ne user_fail
    cmp x28, #0x21c
    b.ne user_fail
    cmp x29, #0x21d
    b.ne user_fail
    cmp x30, #0x21e
    b.ne user_fail
    ldr x0, [sp, #-16]
    cmp x0, #1
    b.ne 3f
    mrs x0, s3_3_c10_c2_4          /* POR_EL0 survived exception return */
    cmp x0, #0x175
    b.ne user_fail
3:

    /* The four-register result contract of Tarwin's system-call boundary:
     * status, detail and both value words return in x0...x3.  Distinct
     * argument evidence in x4...x7 must return intact, and the selector in
     * x8 must survive the round trip.  x9...x30 still carry their evidence
     * for the dispatcher's entry validation, so the full-width compares
     * below use x8 as scratch only after its own evidence is checked.
     */
    mov x4, #0x707
    mov x5, #0x808
    mov x6, #0x909
    mov x7, #0xa0a
    mov x8, #PROBE_CALL_RESULT4
    svc #0

    cmp x4, #0x707
    b.ne user_fail
    cmp x5, #0x808
    b.ne user_fail
    cmp x6, #0x909
    b.ne user_fail
    cmp x7, #0xa0a
    b.ne user_fail
    cmp x8, #PROBE_CALL_RESULT4
    b.ne user_fail
    /* x8 is scratch from here.  Every compare is against the register's own
     * witness: each of the sixteen chunks is globally distinct, so a lost
     * write, truncation or permutation cannot pass as another register's
     * correct value. */
    mov x8, #(PROBE_R4_X0 & 0xffff)
    movk x8, #((PROBE_R4_X0 >> 16) & 0xffff), lsl #16
    movk x8, #((PROBE_R4_X0 >> 32) & 0xffff), lsl #32
    movk x8, #((PROBE_R4_X0 >> 48) & 0xffff), lsl #48
    cmp x0, x8
    b.ne user_fail
    mov x8, #(PROBE_R4_X1 & 0xffff)
    movk x8, #((PROBE_R4_X1 >> 16) & 0xffff), lsl #16
    movk x8, #((PROBE_R4_X1 >> 32) & 0xffff), lsl #32
    movk x8, #((PROBE_R4_X1 >> 48) & 0xffff), lsl #48
    cmp x1, x8
    b.ne user_fail
    mov x8, #(PROBE_R4_X2 & 0xffff)
    movk x8, #((PROBE_R4_X2 >> 16) & 0xffff), lsl #16
    movk x8, #((PROBE_R4_X2 >> 32) & 0xffff), lsl #32
    movk x8, #((PROBE_R4_X2 >> 48) & 0xffff), lsl #48
    cmp x2, x8
    b.ne user_fail
    mov x8, #(PROBE_R4_X3 & 0xffff)
    movk x8, #((PROBE_R4_X3 >> 16) & 0xffff), lsl #16
    movk x8, #((PROBE_R4_X3 >> 32) & 0xffff), lsl #32
    movk x8, #((PROBE_R4_X3 >> 48) & 0xffff), lsl #48
    cmp x3, x8
    b.ne user_fail

    /* x9...x30 were never touched: the remaining entries revalidate them.
     * x8 is the call selector rather than evidence, so nothing is owed here.
     */

    /* The interrupted user stack pointer must not have moved: this svc is
     * entered and left with sp still exactly at the frame's published top.
     * x0 and x1 are scratch now: their own evidence has already been checked.
     */
    adr x0, user_stack_top
    cmp sp, x0
    b.ne user_fail

    /* Exception return must preserve the exact floating-point control state
     * and every byte of the ordinary vector lane. */
    mrs x0, fpcr
    mov x1, #(PROBE_FPCR_VALUE & 0xffff)
    movk x1, #(PROBE_FPCR_VALUE >> 16), lsl #16
    cmp x0, x1
    b.ne user_fail
    mrs x0, fpsr
    cmp x0, #PROBE_FPSR_VALUE
    b.ne user_fail
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    mov x0, #(PROBE_Q_BASE + \n)
    fmov x1, d\n
    cmp x1, x0
    b.ne user_fail
    mvn x0, x0
    mov x1, v\n\().d[1]
    cmp x1, x0
    b.ne user_fail
.endr

    ldr x8, [sp, #-16]
    cmp x8, #1
    b.ne 3f
    mrs x8, s3_3_c10_c2_4          /* and survived a second exception return */
    cmp x8, #0x175
    b.ne user_fail
3:

    /* Sign the same input again after several exception round trips.  Exact
     * equality with the first user signature proves every lower-EL return
     * reinstalled the process bank; equality with the kernel witness or any
     * other value is a key-separation failure. */
    mov x9, #0x1357
    mov x10, #0x2468
    pacia x9, x10
    adr x11, user_pacia_signature
    ldr x11, [x11]
    cmp x9, x11
    b.ne user_fail
    adr x11, kernel_pacia_signature
    ldr x11, [x11]
    cmp x9, x11
    b.eq user_fail
    mov x9, #0x209                 /* restore live scalar evidence for svc */
    mov x10, #0x20a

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
    ldr x14, [x0, #TARWIN_FRAME_TPIDR]
    mov x15, #0x5243
    movk x15, #0x5F41, lsl #16
    movk x15, #0x5355, lsl #32
    movk x15, #0x544C, lsl #48
    cmp x14, x15
    b.ne fail_dispatch

    /* x9...x30 carry distinct user evidence.  Validate every captured scalar
     * before using the frame for dispatch. */
    mov x14, #9
    mov x15, #72
    mov x16, #0x200
validate_scalars:
    add x17, x16, x14
    add x18, x0, x15
    ldr x19, [x18]
    cmp x19, x17
    b.ne fail_dispatch
    add x14, x14, #1
    add x15, x15, #8
    cmp x14, #31
    b.lo validate_scalars

    /* The ordinary vector lane and floating-point control state are exact
     * frame evidence too. */
    mov x14, xzr
    mov x15, #TARWIN_FRAME_Q0
    mov x16, #PROBE_Q_BASE
validate_vectors:
    add x17, x16, x14
    add x18, x0, x15
    ldp x19, x20, [x18]
    cmp x19, x17
    b.ne fail_dispatch
    mvn x17, x17
    cmp x20, x17
    b.ne fail_dispatch
    add x14, x14, #1
    add x15, x15, #16
    cmp x14, #32
    b.lo validate_vectors
    ldr x14, [x0, #TARWIN_FRAME_FPCR]
    mov x15, #(PROBE_FPCR_VALUE & 0xffff)
    movk x15, #(PROBE_FPCR_VALUE >> 16), lsl #16
    cmp x14, x15
    b.ne fail_dispatch
    ldr x14, [x0, #TARWIN_FRAME_FPSR]
    cmp x14, #PROBE_FPSR_VALUE
    b.ne fail_dispatch
    adr x15, user_stack_top
    ldr x15, [x15, #-16]
    cmp x15, #1
    b.ne 4f
    ldr x14, [x0, #TARWIN_FRAME_USER_POR]
    cmp x14, #0x175
    b.ne fail_dispatch
4:
    /* The captured frame inherited the active process-bank reference. It is
     * exactly an address: no five-pair key material entered frame storage. */
    ldr x14, [x0, #TARWIN_FRAME_USER_PAC_KEYS]
    adr x15, process_pac_bank
    cmp x14, x15
    b.ne fail_dispatch

    /* Kernel execution is under the machine-wide bank here, even though the
     * interrupted frame belongs to a process with its own bank.  PACIA is
     * architecturally visible evidence: if entry left user keys installed,
     * this signature equals the user witness and the probe fails before any
     * composition service runs. */
    mov x9, #0x1357
    mov x10, #0x2468
    pacia x9, x10
    adr x11, user_pacia_signature
    ldr x17, [x11]
    cmp x9, x17
    b.eq fail_dispatch
    adr x11, kernel_pacia_signature
    str x9, [x11]

    ubfx x13, x12, #0, #16        /* svc immediate */
    cbnz x13, dispatch_nonzero_immediate
    ldr x14, [x0, #64]            /* user x8: the call selector */
    cmp x14, #PROBE_CALL_REPORT
    b.eq dispatch_report
    cmp x14, #PROBE_CALL_RESULT4
    b.eq dispatch_result4
    cmp x14, #PROBE_CALL_FOLD
    b.ne fail_dispatch

    /* Exercise the composition discipline the entry relies on: kernel vector
     * work is bracketed by an exact save and restore.  Clobber every ordinary
     * vector register and both control registers inside the bracket; if the
     * bracket or exception boundary is wrong, the user-side exact-state checks
     * after this svc fail. */
    mov x19, x0
    adr x0, kernel_fp_save_area
    bl tarwin_aarch64_fp_save
    bl tarwin_aarch64_fp_kernel_defaults
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    mov x9, #(0x6400 + \n)
    mvn x10, x9
    fmov d\n, x9
    mov v\n\().d[1], x10
.endr
    adr x0, kernel_fp_save_area
    bl tarwin_aarch64_fp_restore
    mov x0, x19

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

dispatch_result4:
    /* The four-register result contract: status, detail and both value
     * words occupy frame x0...x3.  Write each witness in full because the
     * user-side compare proves the write's width, order and completeness;
     * the argument words in frame x4...x7 are evidence the call does not
     * consume and are left exactly as they arrived. */
    mov x9, #(PROBE_R4_X0 & 0xffff)
    movk x9, #((PROBE_R4_X0 >> 16) & 0xffff), lsl #16
    movk x9, #((PROBE_R4_X0 >> 32) & 0xffff), lsl #32
    movk x9, #((PROBE_R4_X0 >> 48) & 0xffff), lsl #48
    str x9, [x0, #0]
    mov x9, #(PROBE_R4_X1 & 0xffff)
    movk x9, #((PROBE_R4_X1 >> 16) & 0xffff), lsl #16
    movk x9, #((PROBE_R4_X1 >> 32) & 0xffff), lsl #32
    movk x9, #((PROBE_R4_X1 >> 48) & 0xffff), lsl #48
    str x9, [x0, #8]
    mov x9, #(PROBE_R4_X2 & 0xffff)
    movk x9, #((PROBE_R4_X2 >> 16) & 0xffff), lsl #16
    movk x9, #((PROBE_R4_X2 >> 32) & 0xffff), lsl #32
    movk x9, #((PROBE_R4_X2 >> 48) & 0xffff), lsl #48
    str x9, [x0, #16]
    mov x9, #(PROBE_R4_X3 & 0xffff)
    movk x9, #((PROBE_R4_X3 >> 16) & 0xffff), lsl #16
    movk x9, #((PROBE_R4_X3 >> 32) & 0xffff), lsl #32
    movk x9, #((PROBE_R4_X3 >> 48) & 0xffff), lsl #48
    str x9, [x0, #24]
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
    ldr x30, [sp]
    add sp, sp, #16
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
pass_message: .asciz "AARCH64-SYSCALL-ENTRY-USER-MODE\n"
boot_message: .asciz "AARCH64-SYSCALL-ENTRY-BOOT-FAILED\n"
user_report_message: .asciz "AARCH64-SYSCALL-ENTRY-USER-FAILED\n"
dispatch_message: .asciz "AARCH64-SYSCALL-ENTRY-DISPATCH-FAILED\n"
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
.balign 16
process_pac_bank:
    .quad 0x2000000000000001, 0x2000000000000002
    .quad 0x2000000000000011, 0x2000000000000012
    .quad 0x2000000000000021, 0x2000000000000022
    .quad 0x2000000000000031, 0x2000000000000032
    .quad 0x2000000000000041, 0x2000000000000042

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
.balign 16
user_frame: .space TARWIN_FRAME_ALLOC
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
kernel_fp_save_area: .space 528
.balign 8
user_pacia_signature: .space 8
kernel_pacia_signature: .space 8
.balign 16
exception_stack_base:
.space 8192
exception_stack_top:
