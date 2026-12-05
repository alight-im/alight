/*
 * Bare-metal execution probe for lazy SME admission at Tarwin's aarch64
 * user boundary. It runs at EL2 on QEMU's virt machine in the VHE host
 * regime, gives EL0 the ordinary vector unit but not SME, and enters a user
 * frame through tarwin_aarch64_eret_frame. The user's first SME instruction
 * traps through the real vector entry; the dispatcher proves the exact trap
 * evidence, publishes the SME pair in CPACR_EL1 through the architecture's
 * control-register primitive and returns to the same ELR. The instruction
 * then executes, streaming mode and ZA mode are entered without a second
 * admission trap, streaming vector state is live and both modes are left
 * again before the terminal report.
 *
 * Semihosting is only the harness output/exit mechanism, executed at EL2 by
 * the dispatcher's terminal paths; the code under test is Entry.S.
 */

.arch armv8.5-a
.arch_extension sme2

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.equ PROBE_ESR_EC_SVC64, 0x15
.equ PROBE_ESR_EC_SME_ACCESS, 0x1d
.equ PROBE_PASS_WORD, 0xA11C0DE
.equ PROBE_FAIL_WORD, 0xFA17

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* HCR_EL2: E2H (34), RW (31) and TGE (27), Tarwin's EL2&0 host regime. */
    mov x9, #((1 << 27) | (1 << 31))
    movk x9, #(1 << 2), lsl #32
    msr hcr_el2, x9
    isb

    /* Tarwin's SME unit is the SME2 profile: its complete lazy state includes
     * ZT0. A machine whose ID register does not prove it cannot execute the
     * behavior under test and reports NOT RUN.
     */
    mrs x9, id_aa64pfr1_el1
    ubfx x9, x9, #24, #4
    cmp x9, #2
    b.ne absent

    /* Admit the ordinary vector unit and SME while EL2 programs the host
     * streaming-vector control. FPEN is required as well as SMEN: the
     * architecture gives an ordinary floating-point access trap priority over
     * SME use. CPACR is narrowed to ordinary-only before the first user ERET,
     * so the user's first SME use must trap.
     */
    mov x9, #(3 << 20)
    orr x9, x9, #(3 << 24)
    msr cptr_el2, x9
    msr cpacr_el1, x9             /* open while host streaming control is programmed */
    mov x10, #(1 << 30)           /* SMCR_EL2.EZT0, LEN zero: 128 bits */
    msr s3_4_c1_c2_6, x10         /* SMCR_EL2 */
    isb
    rdsvl x11, #1
    cmp x11, #16
    b.ne fail_boot

    /* Per-CPU exception control: exception stack, no nesting, no optional
     * GCS/MTE gates and no branch-history mitigation beyond mandatory SB.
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

    /* Close the lazy unit before user execution begins. The first SME
     * instruction at EL0 now has architected first-use trap evidence.
     */
    mov x0, #(3 << 20)
    bl tarwin_aarch64_write_cpacr

    /* Initial user frame: EL0t, user stack, process thread word and the
     * program below. BSS zeroes every other register and control word.
     */
    adr x9, user_frame
    adr x10, user_stack_top
    str x10, [x9, #TARWIN_FRAME_SP]
    adr x10, user_main
    str x10, [x9, #TARWIN_FRAME_ELR]
    str xzr, [x9, #TARWIN_FRAME_SPSR]
    mov x10, #0x5243
    movk x10, #0x5f41, lsl #16
    movk x10, #0x5355, lsl #32
    movk x10, #0x544c, lsl #48
    str x10, [x9, #TARWIN_FRAME_TPIDR]

    mov x0, x9
    adr x1, thread_kernel_stack_top
    bl tarwin_aarch64_eret_frame
    b fail_boot

/* User-mode program at EL0. */
.balign 16
user_main:
    /* Ordinary vector access was already admitted: this must not trap. */
    fmov d1, xzr

    /* First SME use. It must trap once; the dispatcher admits SME and the
     * exception return re-executes this same instruction.
     */
    smstart sm

    /* Admission is live after exactly one trap. RDSVL is SME state control,
     * not an ordinary vector instruction, and at the programmed streaming
     * length it returns sixteen bytes.
     */
    rdsvl x12, #1
    cmp x12, #16
    b.ne user_fail

    /* Streaming vector execution is part of the admitted unit. At 128 bits
     * every byte of z0 is inside the implemented lane; using SVE assembler
     * form here is deliberate: streaming mode reuses the z/p register lane.
     */
    ptrue p0.b
    mov z0.b, p0/m, #0xaa
    adr x9, sme_output
    str z0, [x9]
    mov x11, #0xaaaa
    movk x11, #0xaaaa, lsl #16
    movk x11, #0xaaaa, lsl #32
    movk x11, #0xaaaa, lsl #48
    ldr x10, [x9]
    cmp x10, x11
    b.ne user_fail
    ldr x10, [x9, #8]
    cmp x10, x11
    b.ne user_fail

    /* ZA mode belongs to the same admitted lazy unit. Entering it must not
     * produce a second first-use trap; zeroing the matrix and ZT0 and leaving
     * both modes proves the mode instructions execute on the admitted lane.
     */
    smstart za
    zero {za}
    zero {zt0}
    smstop za
    smstop sm

    mov w0, #(PROBE_PASS_WORD & 0xffff)
    movk w0, #(PROBE_PASS_WORD >> 16), lsl #16
    svc #0
user_fail:
    mov x0, #PROBE_FAIL_WORD
    svc #0
0:  b 0b

/* Composition-supplied dispatcher at EL2. x0 is the trap frame, x1 the
 * architectural vector slot. The SME trap is re-executed by leaving ELR
 * unchanged; the terminal svc completes because its ELR already names the
 * next instruction architecturally.
 */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    cmp x1, #8                    /* lower AArch64 EL, synchronous */
    b.ne fail_dispatch
    mrs x9, tpidr_el1
    ldr x10, [x9, #TARWIN_PERCPU_EXCEPTION_NESTING]
    cmp x10, #1
    b.ne fail_dispatch
    adr x11, exception_stack_base
    cmp x0, x11
    b.lo fail_dispatch
    adr x11, exception_stack_top
    cmp x0, x11
    b.hs fail_dispatch

    ldr x12, [x0, #TARWIN_FRAME_SPSR]
    tst x12, #0xf                 /* interrupted state is EL0t */
    b.ne fail_dispatch
    ldr x12, [x0, #TARWIN_FRAME_SP]
    adr x13, user_stack_top
    cmp x12, x13
    b.ne fail_dispatch
    ldr x12, [x0, #TARWIN_FRAME_TPIDR]
    mov x13, #0x5243
    movk x13, #0x5f41, lsl #16
    movk x13, #0x5355, lsl #32
    movk x13, #0x544c, lsl #48
    cmp x12, x13
    b.ne fail_dispatch

    ldr x12, [x0, #TARWIN_FRAME_ESR]
    ubfx x13, x12, #26, #6
    cmp x13, #PROBE_ESR_EC_SME_ACCESS
    b.eq first_sme_use
    cmp x13, #PROBE_ESR_EC_SVC64
    b.ne fail_dispatch

    /* Terminal report. Exactly one first-use trap may have arrived. */
    adr x9, first_use_count
    ldr x10, [x9]
    cmp x10, #1
    b.ne fail_user_report
    ldr x9, [x0, #0]
    mov w10, #(PROBE_PASS_WORD & 0xffff)
    movk w10, #(PROBE_PASS_WORD >> 16), lsl #16
    cmp x9, x10
    b.eq pass
    b fail_user_report

first_sme_use:
    /* The trapped instruction is re-executed, so admission must happen
     * exactly once here. CPACR starts with the ordinary pair enabled and both
     * SME bits clear; publication uses the architecture primitive.
     */
    adr x9, first_use_count
    ldr x10, [x9]
    cbnz x10, fail_dispatch
    add x10, x10, #1
    str x10, [x9]

    mov x19, x0                   /* frame, preserved across the primitive */
    mov x20, x30                  /* vector-entry return link */
    mrs x0, cpacr_el1
    and x10, x0, #(3 << 20)
    cmp x10, #(3 << 20)           /* ordinary vector access remains admitted */
    b.ne fail_dispatch
    tst x0, #(3 << 24)            /* SME was not admitted before first use */
    b.ne fail_dispatch
    orr x0, x0, #(3 << 24)
    bl tarwin_aarch64_write_cpacr
    mrs x10, cpacr_el1
    and x10, x10, #(3 << 24)
    mov x11, #(3 << 24)
    cmp x10, x11
    b.ne fail_dispatch
    mov x0, x19
    mov x30, x20
    ret

pass:
    adr x1, pass_message
    b finish
absent:
    adr x1, absent_message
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

/* Composition symbols Entry.S references but this probe must never enter. */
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
pass_message: .asciz "AARCH64-SME-FIRST-USE\n"
absent_message: .asciz "AARCH64-SME-FIRST-USE-ABSENT\n"
boot_message: .asciz "AARCH64-SME-FIRST-USE-BOOT-FAILED\n"
user_report_message: .asciz "AARCH64-SME-FIRST-USE-USER-FAILED\n"
dispatch_message: .asciz "AARCH64-SME-FIRST-USE-DISPATCH-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .data,"aw",%progbits
.balign 8
first_use_count: .quad 0

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
.balign 16
user_frame: .space TARWIN_FRAME_ALLOC
.balign 16
sme_output: .space 16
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
