/*
 * Bare-metal execution probe for Tarwin's aarch64 user fault entry and
 * resumption.  It runs at EL2 on QEMU's virt machine in the VHE host regime,
 * enables real stage-one translation, enters EL0 through
 * tarwin_aarch64_eret_frame and proves on the real vector entry machinery:
 *
 *   - user branch-target identification is enforced on a guarded executable
 *     user block: an indirect branch to an instruction with no compatible BTI
 *     landing pad arrives as its own exact lower-AArch64 synchronous fault,
 *     while valid jump-only and call-only landing pads execute;
 *   - an undefined instruction, an unmapped read, an unmapped write and an
 *     instruction fetch from an unmapped address all arrive through the
 *     lower-AArch64 synchronous vector;
 *   - every frame carries the exact user SP, ELR, SPSR, TPIDR_EL0, syndrome,
 *     fault address and scalar register state live at the fault;
 *   - dispatch can skip the faulting memory-access instruction and the exit
 *     path restores the interrupted user context exactly, so the thread reaches
 *     the next fault without reloading its general registers;
 *   - the terminal instruction abort is itself the evidence that the three
 *     preceding resumes preserved the complete user register state.
 *
 * Semihosting is only the harness output/exit mechanism, executed at EL2 by
 * the dispatcher's terminal paths; the code under test is Entry.S.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.arch armv8.5-a

/* QEMU's 128 MiB virt RAM is blocks 32...35 of the 32 MiB block-index space
 * used by a 16 KiB-granule level-two table.  Blocks 32 and 33 hold this kernel
 * image and its tables, block 34 is user data and block 35 user text. */
.equ USER_DATA_BLOCK, 34
.equ USER_TEXT_BLOCK, 35
.equ USER_TEXT_BASE, 0x46000000
.equ USER_STACK_TOP, 0x44010000
.equ FAULT_READ_ADDR, 0x20000000
.equ FAULT_WRITE_ADDR, 0x20010000
.equ FAULT_FETCH_ADDR, 0x20020000

/* Exception classes used by this probe. */
.equ EC_UNKNOWN, 0x00
.equ EC_BRANCH_TARGET, 0x0d
.equ EC_IABORT_LOWER, 0x20
.equ EC_DABORT_LOWER, 0x24

/* A level-two translation fault, the table level at which blocks 0...31 are
 * absent in this probe's 48-bit, 16 KiB-granule root. */
.equ FSC_TRANSLATION_L2, 6

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* Host VHE regime: E2H (34) selects the EL2&0 translation regime,
     * RW (31) requires AArch64 below EL2 and TGE (27) routes lower-EL
     * exceptions to EL2.
     */
    ldr x9, =0x0000000488000000
    msr hcr_el2, x9
    isb

    /* Admit the ordinary floating-point and vector unit at EL2 and EL0 so the
     * frame machinery may save and restore q0...q31.  SVE and SME remain
     * trapped, as they are before machine-wide evidence.
     */
    mov x9, #(3 << 20)
    msr cptr_el2, x9
    msr cpacr_el1, x9
    isb

    /* Copy the position-independent user program into its user-executable
     * block.  The block is written before translation is enabled; invalidating
     * the whole instruction cache then makes the copy visible to the walker
     * and fetcher without depending on cache line geometry.
     */
    adr x10, user_code_start
    mov x11, #USER_TEXT_BASE
    mov x12, #(user_code_end - user_code_start)
1:  ldrb w13, [x10], #1
    strb w13, [x11], #1
    subs x12, x12, #1
    b.ne 1b
    dsb sy
    ic iallu
    dsb sy
    isb

    /* Identity-map QEMU's RAM with 16 KiB-granule translation tables.  The
     * kernel blocks are privileged read-write; the user data block adds EL0
     * read-write access; the user text block is read-only and executable at
     * EL0.  This identity-mapped harness does not use WXN because its kernel
     * image occupies the same writable low-memory blocks. */
    adr x23, fault_tables
    add x1, x23, #16384
    orr x2, x1, #3
    str x2, [x23]
    add x24, x23, #32768
    orr x2, x24, #3
    str x2, [x1]
    mov x1, #32
    mov x3, #(0x400 | 0x300 | 1)      /* AF, inner-shareable, block */
1:  orr x2, x3, x1, lsl #25
    cmp x1, #USER_DATA_BLOCK
    b.ne 2f
    orr x2, x2, #0x40               /* user read-write */
2:  cmp x1, #USER_TEXT_BLOCK
    b.ne 3f
    orr x2, x2, #0xc0               /* user read-only */
    mov x10, #1
    lsl x10, x10, #50               /* GP: BTI applies to this user text */
    orr x2, x2, x10
3:  str x2, [x24, x1, lsl #3]
    add x1, x1, #1
    cmp x1, #36
    b.lo 1b

    /* MAIR index zero is normal write-back cacheable memory.  T0SZ/T1SZ 16
     * select a 48-bit input and TG0/TG1 the mandatory 16 KiB granule; the
     * physical-address size is the machine's ID_AA64MMFR0 report, capped at
     * the non-LPA2 48-bit encoding. */
    mov x9, #0xff
    msr mair_el1, x9
    mrs x9, id_aa64mmfr0_el1
    and x22, x9, #0xf
    mov x10, #5
    cmp x22, x10
    csel x22, x22, x10, lo
    mov x9, #0xb510
    movk x9, #0x7510, lsl #16
    orr x9, x9, x22, lsl #32
    msr tcr_el1, x9
    msr ttbr0_el1, x23
    isb
    tlbi vmalle1
    tlbi alle2
    dsb sy
    isb

    /* Publish the per-CPU TPIDR_EL1 control block consumed by the vector
     * entry: exception-stack top, zero nesting, no user GCS gate, no MTE gate
     * and no speculation mitigation beyond the mandatory SB.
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

    /* M, C and I, with BT and BT0 live as they are after composition enables
     * user branch-target identification. Unguarded kernel text is unaffected;
     * the user text block carries GP and becomes enforcing.
     */
    mrs x9, sctlr_el1
    orr x9, x9, #1
    orr x9, x9, #(1 << 2)
    orr x9, x9, #(1 << 12)
    mov x10, #1
    lsl x10, x10, #35               /* BT0: enforce EL0 landing pads */
    orr x9, x9, x10
    lsl x10, x10, #1                /* BT: the kernel-side control state */
    orr x9, x9, x10
    msr sctlr_el1, x9
    isb

    /* Construct the first user frame.  Its scalar registers are zero here;
     * the user program itself publishes the uniform sentinels whose survival
     * across every fault/resume round trip is under test. */
    adr x9, user_frame
    mov x10, #USER_STACK_TOP
    str x10, [x9, #TARWIN_FRAME_SP]
    mov x10, #USER_TEXT_BASE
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
/* Position-independent user-mode program copied to USER_TEXT_BASE.    */
/* ------------------------------------------------------------------ */
.section .rodata.user,"a",%progbits
.balign 16
user_code_start:
    /* Uniform distinctive values in every scalar register.  They are loaded
     * once: each later fault frame proves the preceding exception return
     * restored them exactly. */
    mov x0, #0x100
    mov x1, #0x101
    mov x2, #0x102
    mov x3, #0x103
    mov x4, #0x104
    mov x5, #0x105
    mov x6, #0x106
    mov x7, #0x107
    mov x8, #0x108
    mov x9, #0x109
    mov x10, #0x10a
    mov x11, #0x10b
    mov x12, #0x10c
    mov x13, #0x10d
    mov x14, #0x10e
    mov x15, #0x10f
    mov x16, #0x110
    mov x17, #0x111
    mov x18, #0x112
    mov x19, #0x113
    mov x20, #0x114
    mov x21, #0x115
    mov x22, #0x116
    mov x23, #0x117
    mov x24, #0x118
    mov x25, #0x119
    mov x26, #0x11a
    mov x27, #0x11b
    mov x28, #0x11c
    mov x29, #0x11d
    mov x30, #0x11e

    /* First prove user BTI on this guarded text block. The initial indirect
     * branch names an instruction without a landing pad and must fault at the
     * target. Dispatch resumes after that branch; the valid jump-only and
     * call-only targets then execute, including the ordinary return whose
     * continuation carries a compatible landing pad. */
    adr x4, user_wrong_branch_target
    br x4
user_after_wrong_branch:
    bti j                           /* consumes the captured indirect-branch state */
    mov x4, #0x104
    adr x0, user_jump_target
    br x0
user_after_jump:
    adr x0, user_call_target
    blr x0
user_after_call:
    bti j
    mov x0, #0x100
    mov x30, #0x11e

fault_udf_insn:
    udf #0                          /* fault 2 */

    mov x0, #FAULT_READ_ADDR
fault_read_insn:
    ldr x2, [x0]                    /* fault 3; x2 must stay unchanged */

    mov x1, #FAULT_WRITE_ADDR
fault_write_insn:
    str x3, [x1]                    /* fault 4 */

    mov x4, #FAULT_FETCH_ADDR
    br x4                           /* fault 5 is the instruction fetch there */

user_bad:
    /* A control-flow mismatch reaches dispatch with corrupt completion
     * evidence, which the strict sequence rejects. */
    mov x30, xzr
    udf #1
0:  b 0b

user_jump_target:
    bti j
    b user_after_jump
user_call_target:
    bti c
    ret
user_wrong_branch_target:
    mov x0, xzr                     /* no BTI: the faulting indirect target */
    b user_bad
.balign 8
user_code_end:

.section .text.boot,"ax"
/* Compare one frame register with its small uniform sentinel. */
.macro CHECK_SMALL reg
    mov x15, #(0x100 + \reg)
    ldr x16, [x0, #(\reg * 8)]
    cmp x16, x15
    b.ne fail_dispatch
.endm

/* x5...x30 never become fault inputs, so every fault frame must carry the
 * uniform sentinel in each of them. */
.macro CHECK_R5_R30
    CHECK_SMALL 5
    CHECK_SMALL 6
    CHECK_SMALL 7
    CHECK_SMALL 8
    CHECK_SMALL 9
    CHECK_SMALL 10
    CHECK_SMALL 11
    CHECK_SMALL 12
    CHECK_SMALL 13
    CHECK_SMALL 14
    CHECK_SMALL 15
    CHECK_SMALL 16
    CHECK_SMALL 17
    CHECK_SMALL 18
    CHECK_SMALL 19
    CHECK_SMALL 20
    CHECK_SMALL 21
    CHECK_SMALL 22
    CHECK_SMALL 23
    CHECK_SMALL 24
    CHECK_SMALL 25
    CHECK_SMALL 26
    CHECK_SMALL 27
    CHECK_SMALL 28
    CHECK_SMALL 29
    CHECK_SMALL 30
.endm

.macro CHECK_REG64 reg, value
    ldr x15, =\value
    ldr x16, [x0, #(\reg * 8)]
    cmp x16, x15
    b.ne fail_dispatch
.endm

.macro CHECK_ELR_USER label
    mov x15, #USER_TEXT_BASE
    add x15, x15, #(\label - user_code_start)
    ldr x16, [x0, #TARWIN_FRAME_ELR]
    cmp x16, x15
    b.ne fail_dispatch
.endm

.macro CHECK_FAR value
    ldr x15, =\value
    ldr x16, [x0, #TARWIN_FRAME_FAR]
    cmp x16, x15
    b.ne fail_dispatch
.endm

/* Validate the frame shape shared by every user exception in this probe. */
.macro CHECK_COMMON_FRAME
    cmp x1, #8                      /* lower AArch64 EL, synchronous */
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
    tst x12, #0xf                   /* interrupted state is EL0t */
    b.ne fail_dispatch
    ldr x15, =USER_STACK_TOP
    ldr x16, [x0, #TARWIN_FRAME_SP]
    cmp x16, x15
    b.ne fail_dispatch
    ldr x15, =0x544C53555F415243
    ldr x16, [x0, #TARWIN_FRAME_TPIDR]
    cmp x16, x15
    b.ne fail_dispatch

    CHECK_SMALL 2
    CHECK_SMALL 3
    CHECK_R5_R30
.endm

/* ------------------------------------------------------------------ */
/* Composition-supplied dispatcher, running at EL2 on the per-CPU       */
/* exception stack.  It validates exact architectural fault evidence,   */
/* advances ordinary faults by one A64 instruction and returns.         */
/* ------------------------------------------------------------------ */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    adr x9, fault_step
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]

    CHECK_COMMON_FRAME
    adr x9, fault_step
    ldr x10, [x9]
    ldr x12, [x0, #TARWIN_FRAME_ESR]

    cmp x10, #1
    b.eq case_branch_target
    cmp x10, #2
    b.eq case_udf
    cmp x10, #3
    b.eq case_read
    cmp x10, #4
    b.eq case_write
    cmp x10, #5
    b.eq case_fetch
    b fail_dispatch

case_branch_target:
    ubfx x13, x12, #26, #6
    cmp x13, #EC_BRANCH_TARGET
    b.ne fail_dispatch
    CHECK_ELR_USER user_wrong_branch_target
    ldr x15, [x0, #TARWIN_FRAME_SPSR]
    ubfx x15, x15, #10, #2
    cmp x15, #3                     /* guarded-source BR outside x16/x17 */
    b.ne fail_dispatch
    ldr x15, [x0, #(4 * 8)]
    cmp x15, x16                    /* x4 still names the forbidden target */
    b.ne fail_dispatch
    mov x15, #USER_TEXT_BASE
    add x15, x15, #(user_after_wrong_branch - user_code_start)
    str x15, [x0, #TARWIN_FRAME_ELR]
    ret

case_udf:
    ubfx x13, x12, #26, #6
    cmp x13, #EC_UNKNOWN
    b.ne fail_dispatch
    CHECK_ELR_USER fault_udf_insn
    CHECK_SMALL 0
    CHECK_SMALL 1
    CHECK_SMALL 4
    b skip_instruction

case_read:
    ubfx x13, x12, #26, #6
    cmp x13, #EC_DABORT_LOWER
    b.ne fail_dispatch
    and x13, x12, #0x3f
    cmp x13, #FSC_TRANSLATION_L2
    b.ne fail_dispatch
    tbnz x12, #6, fail_dispatch     /* read, not write */
    CHECK_ELR_USER fault_read_insn
    CHECK_FAR FAULT_READ_ADDR
    CHECK_REG64 0, FAULT_READ_ADDR
    CHECK_SMALL 1
    CHECK_SMALL 4
    b skip_instruction

case_write:
    ubfx x13, x12, #26, #6
    cmp x13, #EC_DABORT_LOWER
    b.ne fail_dispatch
    and x13, x12, #0x3f
    cmp x13, #FSC_TRANSLATION_L2
    b.ne fail_dispatch
    tbz x12, #6, fail_dispatch      /* write, not read */
    CHECK_ELR_USER fault_write_insn
    CHECK_FAR FAULT_WRITE_ADDR
    CHECK_REG64 0, FAULT_READ_ADDR
    CHECK_REG64 1, FAULT_WRITE_ADDR
    CHECK_SMALL 4
    b skip_instruction

case_fetch:
    ubfx x13, x12, #26, #6
    cmp x13, #EC_IABORT_LOWER
    b.ne fail_dispatch
    and x13, x12, #0x3f
    cmp x13, #FSC_TRANSLATION_L2
    b.ne fail_dispatch
    ldr x15, =FAULT_FETCH_ADDR
    ldr x16, [x0, #TARWIN_FRAME_ELR]
    cmp x16, x15
    b.ne fail_dispatch
    CHECK_FAR FAULT_FETCH_ADDR
    CHECK_REG64 0, FAULT_READ_ADDR
    CHECK_REG64 1, FAULT_WRITE_ADDR
    CHECK_REG64 4, FAULT_FETCH_ADDR
    adr x1, pass_message
    b finish

skip_instruction:
    ldr x15, [x0, #TARWIN_FRAME_ELR]
    add x15, x15, #4
    str x15, [x0, #TARWIN_FRAME_ELR]
    ret

pass:
    adr x1, pass_message
    b finish
fail_boot:
    adr x1, boot_message
    b finish
fail_dispatch:
    adr x1, dispatch_message
    adr x9, fault_step
    ldr x10, [x9]
    cmp x10, #1
    b.ne 1f
    adr x1, dispatch_message_bti
1:  cmp x10, #2
    b.ne 2f
    adr x1, dispatch_message_udf
2:  cmp x10, #3
    b.ne 3f
    adr x1, dispatch_message_read
3:  cmp x10, #4
    b.ne 4f
    adr x1, dispatch_message_write
4:  cmp x10, #5
    b.ne finish
    adr x1, dispatch_message_fetch
finish:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Entry.S also references these composition symbols.  This probe never enters
 * them; reaching one is a harness failure. */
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
pass_message: .asciz "AARCH64-USER-FAULT-ROUNDTRIP\n"
boot_message: .asciz "AARCH64-USER-FAULT-BOOT-FAILED\n"
dispatch_message: .asciz "AARCH64-USER-FAULT-DISPATCH-FAILED\n"
dispatch_message_bti: .asciz "AARCH64-USER-FAULT-DISPATCH-FAILED-BTI\n"
dispatch_message_udf: .asciz "AARCH64-USER-FAULT-DISPATCH-FAILED-UDF\n"
dispatch_message_read: .asciz "AARCH64-USER-FAULT-DISPATCH-FAILED-READ\n"
dispatch_message_write: .asciz "AARCH64-USER-FAULT-DISPATCH-FAILED-WRITE\n"
dispatch_message_fetch: .asciz "AARCH64-USER-FAULT-DISPATCH-FAILED-FETCH\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 8
fault_step: .space 8
.balign 16384
fault_tables: .space 49152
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
exception_stack_base:
.space 8192
exception_stack_top:
