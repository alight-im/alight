/*
 * Tarwin aarch64 privileged entry and machine-context primitives.
 *
 * This file is the only aarch64 assembly implementation in the kernel.  It
 * is empty for non-aarch64 host tools; the freestanding aarch64 kernel build
 * defines __aarch64__ through the target assembler.
 */
#if defined(__aarch64__)

/* The mandatory aarch64.base profile includes PAN and the EL2 system-register
 * CPU-interface controls used below.  Spell the assembly baseline explicitly:
 * a host assembler's default armv8.0 target must never silently decide which
 * privileged instructions are available to the kernel.
 */
.arch armv8.2-a
.arch_extension ras
.arch_extension sb

.equ TARWIN_CONTEXT_SIZE, 640
.equ TARWIN_CONTEXT_SP, 96
.equ TARWIN_CONTEXT_FPCR, 104
.equ TARWIN_CONTEXT_FPSR, 112
.equ TARWIN_CONTEXT_Q0, 128

.equ TARWIN_FRAME_SIZE, 816
.equ TARWIN_FRAME_ALLOC, 832      /* frame plus 16 bytes of entry metadata */
.equ TARWIN_FRAME_TOTAL, 848      /* frame allocation plus entry scratch */
.equ TARWIN_FRAME_KIND, 816
.equ TARWIN_FRAME_FAR, 824
.equ TARWIN_FRAME_SP, 248
.equ TARWIN_FRAME_ELR, 256
.equ TARWIN_FRAME_SPSR, 264
.equ TARWIN_FRAME_ESR, 272
.equ TARWIN_FRAME_TPIDR, 280
.equ TARWIN_FRAME_FPCR, 288
.equ TARWIN_FRAME_FPSR, 296
.equ TARWIN_FRAME_Q0, 304
.equ TARWIN_VECTOR_TEMP, 96

/* Per-CPU exception control at TPIDR_EL1.  The composition publishes a
 * 16-byte-aligned exception/interrupt stack top at offset 0 before installing
 * the vector table.  Offset 8 is the nesting count, owned exclusively by the
 * entry/exit paths below and updated with exclusive access instructions because
 * a dispatcher may unmask interrupts while still running on the per-CPU stack.
 */
.equ TARWIN_PERCPU_EXCEPTION_TOP, 0
.equ TARWIN_PERCPU_EXCEPTION_NESTING, 8

/* Reset-resistant initial boot stack storage.  tarboot and the gated memory
 * composition are responsible for the guard mappings demanded by Tarwin
 * §8.3; the assembly establishes only the architectural entry discipline and
 * never uses caller memory before this stack is installed.
 */
.section .bss.tarwin_boot_stack, "aw", %nobits
.balign 4096
.globl tarwin_aarch64_boot_stack_bottom
.hidden tarwin_aarch64_boot_stack_bottom
tarwin_aarch64_boot_stack_bottom:
    .zero 32768
.globl tarwin_aarch64_boot_stack_top
tarwin_aarch64_boot_stack_top:

.section .text.tarwin_entry, "ax", %progbits
.balign 16
.globl tarwin_aarch64_kernel_entry
tarwin_aarch64_kernel_entry:
    msr daifset, #0xf
    mrs x9, CurrentEL
    cmp x9, #0x8                  /* EL2 is encoded in bits [3:2]. */
    b.ne tarwin_aarch64_bad_entry
    mov x19, x0                   /* x0 is the physical TBIB address. */
    adrp x9, tarwin_aarch64_boot_stack_top
    add x9, x9, :lo12:tarwin_aarch64_boot_stack_top
    and x9, x9, #~0xf
    mov sp, x9
    mov fp, xzr
    mov x0, x19
    bl tarwin_kernel_bootstrap    /* Owned by the kernel composition. */
    /* The bootstrap contract is noreturn.  A return is a fatal composition
     * error; keep the CPU offline rather than executing stale input state.
     */
    msr daifset, #0xf
0:  wfi
    b 0b

tarwin_aarch64_bad_entry:
    msr daifset, #0xf
0:  wfi
    b 0b

/* The composition supplies tarwin_kernel_thread_exit.  Initial machine
 * contexts carry their entry in x19 and argument in x20; the first switch to
 * them returns here because x30 is initialized to this symbol.
 */
.balign 16
.globl tarwin_aarch64_thread_entry
tarwin_aarch64_thread_entry:
    mov x0, x20
    blr x19
    bl tarwin_kernel_thread_exit
    /* Thread entry functions are noreturn and the exit call is noreturn. */
    brk #0x5457

/* Initialize one 640-byte machine context.  Arguments:
 *   x0 = 16-byte-aligned context storage
 *   x1 = 16-byte-aligned kernel stack top
 *   x2 = thread entry, x3 = thread argument
 * Result: x0 = 1 on exact validation, 0 otherwise.
 */
.balign 16
.globl tarwin_aarch64_context_init
tarwin_aarch64_context_init:
    cbz x0, 9f
    cbz x2, 9f
    mov x9, #0xf
    tst x0, x9
    b.ne 9f
    tst x1, x9
    b.ne 9f
    mov x10, x0
    mov x11, #(TARWIN_CONTEXT_SIZE / 16)
1:  stp xzr, xzr, [x10], #16
    subs x11, x11, #1
    b.ne 1b
    str x2, [x0, #0]              /* x19: entry */
    str x3, [x0, #8]              /* x20: argument */
    str x1, [x0, #TARWIN_CONTEXT_SP]
    adrp x10, tarwin_aarch64_thread_entry
    add x10, x10, :lo12:tarwin_aarch64_thread_entry
    str x10, [x0, #88]            /* x30: first-return target */
    mov x0, #1
    ret
9:  mov x0, xzr
    ret

/* Save every general integer callee-owned register, the kernel stack pointer,
 * FPCR/FPSR and all thirty-two vector registers into x0, then restore the
 * complete incoming context at x1.  Interrupt exclusion, stack ownership and
 * the scheduler's queue discipline are composition invariants.
 */
.balign 16
.globl tarwin_aarch64_context_switch
tarwin_aarch64_context_switch:
    mov x9, sp
    stp x19, x20, [x0, #0]
    stp x21, x22, [x0, #16]
    stp x23, x24, [x0, #32]
    stp x25, x26, [x0, #48]
    stp x27, x28, [x0, #64]
    stp x29, x30, [x0, #80]
    str x9, [x0, #TARWIN_CONTEXT_SP]
    mrs x10, fpcr
    mrs x11, fpsr
    str x10, [x0, #TARWIN_CONTEXT_FPCR]
    str x11, [x0, #TARWIN_CONTEXT_FPSR]
    stp q0, q1, [x0, #(TARWIN_CONTEXT_Q0 + 0)]
    stp q2, q3, [x0, #(TARWIN_CONTEXT_Q0 + 32)]
    stp q4, q5, [x0, #(TARWIN_CONTEXT_Q0 + 64)]
    stp q6, q7, [x0, #(TARWIN_CONTEXT_Q0 + 96)]
    stp q8, q9, [x0, #(TARWIN_CONTEXT_Q0 + 128)]
    stp q10, q11, [x0, #(TARWIN_CONTEXT_Q0 + 160)]
    stp q12, q13, [x0, #(TARWIN_CONTEXT_Q0 + 192)]
    stp q14, q15, [x0, #(TARWIN_CONTEXT_Q0 + 224)]
    stp q16, q17, [x0, #(TARWIN_CONTEXT_Q0 + 256)]
    stp q18, q19, [x0, #(TARWIN_CONTEXT_Q0 + 288)]
    stp q20, q21, [x0, #(TARWIN_CONTEXT_Q0 + 320)]
    stp q22, q23, [x0, #(TARWIN_CONTEXT_Q0 + 352)]
    stp q24, q25, [x0, #(TARWIN_CONTEXT_Q0 + 384)]
    stp q26, q27, [x0, #(TARWIN_CONTEXT_Q0 + 416)]
    stp q28, q29, [x0, #(TARWIN_CONTEXT_Q0 + 448)]
    stp q30, q31, [x0, #(TARWIN_CONTEXT_Q0 + 480)]

    ldr x9, [x1, #TARWIN_CONTEXT_SP]
    mov sp, x9
    ldr x10, [x1, #TARWIN_CONTEXT_FPCR]
    ldr x11, [x1, #TARWIN_CONTEXT_FPSR]
    msr fpcr, x10
    msr fpsr, x11
    ldp q0, q1, [x1, #(TARWIN_CONTEXT_Q0 + 0)]
    ldp q2, q3, [x1, #(TARWIN_CONTEXT_Q0 + 32)]
    ldp q4, q5, [x1, #(TARWIN_CONTEXT_Q0 + 64)]
    ldp q6, q7, [x1, #(TARWIN_CONTEXT_Q0 + 96)]
    ldp q8, q9, [x1, #(TARWIN_CONTEXT_Q0 + 128)]
    ldp q10, q11, [x1, #(TARWIN_CONTEXT_Q0 + 160)]
    ldp q12, q13, [x1, #(TARWIN_CONTEXT_Q0 + 192)]
    ldp q14, q15, [x1, #(TARWIN_CONTEXT_Q0 + 224)]
    ldp q16, q17, [x1, #(TARWIN_CONTEXT_Q0 + 256)]
    ldp q18, q19, [x1, #(TARWIN_CONTEXT_Q0 + 288)]
    ldp q20, q21, [x1, #(TARWIN_CONTEXT_Q0 + 320)]
    ldp q22, q23, [x1, #(TARWIN_CONTEXT_Q0 + 352)]
    ldp q24, q25, [x1, #(TARWIN_CONTEXT_Q0 + 384)]
    ldp q26, q27, [x1, #(TARWIN_CONTEXT_Q0 + 416)]
    ldp q28, q29, [x1, #(TARWIN_CONTEXT_Q0 + 448)]
    ldp q30, q31, [x1, #(TARWIN_CONTEXT_Q0 + 480)]
    ldp x19, x20, [x1, #0]
    ldp x21, x22, [x1, #16]
    ldp x23, x24, [x1, #32]
    ldp x25, x26, [x1, #48]
    ldp x27, x28, [x1, #64]
    ldp x29, x30, [x1, #80]
    ret

/* Unprivileged user-copy primitives.  The labels at each access and fixup are
 * exported so the synchronous-abort dispatcher can recognize exactly one
 * expected faulting instruction and redirect ELR to the corresponding fixup.
 * No other fault in these routines is recoverable.
 */
.balign 16
.globl tarwin_aarch64_ldtr8
tarwin_aarch64_ldtr8:
.globl tarwin_aarch64_ldtr8_access
tarwin_aarch64_ldtr8_access:
    ldtr x0, [x0]
    str x0, [x1]
    mov w0, #1
    ret
.globl tarwin_aarch64_ldtr8_fixup
tarwin_aarch64_ldtr8_fixup:
    mov w0, #0
    ret

.balign 16
.globl tarwin_aarch64_sttr8
tarwin_aarch64_sttr8:
.globl tarwin_aarch64_sttr8_access
tarwin_aarch64_sttr8_access:
    sttr x1, [x0]
    mov w0, #1
    ret
.globl tarwin_aarch64_sttr8_fixup
tarwin_aarch64_sttr8_fixup:
    mov w0, #0
    ret

/* Install the vector table. x0 must be the 2,048-byte-aligned physical or
 * translation-visible address of tarwin_aarch64_vectors in the active kernel
 * map, as appropriate for the caller's translation stage.
 */
.balign 16
.globl tarwin_aarch64_install_exception_vectors
tarwin_aarch64_install_exception_vectors:
    tst x0, #0x7ff
    b.ne 9f
    msr vbar_el2, x0
    isb
    mov w0, #1
    ret
9:  mov w0, #0
    ret

.macro TARWIN_VECTOR_STUB number
tarwin_vector_stub_\number:
    /* Tarwin's mandatory CPU baseline includes FEAT_SB.  Stop user-to-kernel
     * speculative execution before the entry shim touches kernel memory;
     * model-specific branch-history mitigation remains composition policy.
     */
    sb
    sub sp, sp, #TARWIN_VECTOR_TEMP
    stp x9, x10, [sp, #0]
    stp x11, x12, [sp, #16]
    stp x13, x14, [sp, #32]
    stp x15, x16, [sp, #48]
    str x17, [sp, #64]
    str x18, [sp, #72]
    mov x18, #\number
    b tarwin_vector_common
.endm

/* Vector order is architectural: current EL with SP0, current EL with SPx,
 * lower EL AArch64, lower EL AArch32; within each group sync, IRQ, FIQ,
 * SError.  The numeric kind handed to Swift is therefore the table slot.
 */
.balign 2048
.globl tarwin_aarch64_vectors
tarwin_aarch64_vectors:
    b tarwin_vector_stub_0
.balign 128
    b tarwin_vector_stub_1
.balign 128
    b tarwin_vector_stub_2
.balign 128
    b tarwin_vector_stub_3
.balign 128
    b tarwin_vector_stub_4
.balign 128
    b tarwin_vector_stub_5
.balign 128
    b tarwin_vector_stub_6
.balign 128
    b tarwin_vector_stub_7
.balign 128
    b tarwin_vector_stub_8
.balign 128
    b tarwin_vector_stub_9
.balign 128
    b tarwin_vector_stub_10
.balign 128
    b tarwin_vector_stub_11
.balign 128
    b tarwin_vector_stub_12
.balign 128
    b tarwin_vector_stub_13
.balign 128
    b tarwin_vector_stub_14
.balign 128
    b tarwin_vector_stub_15
.balign 128

TARWIN_VECTOR_STUB 0
TARWIN_VECTOR_STUB 1
TARWIN_VECTOR_STUB 2
TARWIN_VECTOR_STUB 3
TARWIN_VECTOR_STUB 4
TARWIN_VECTOR_STUB 5
TARWIN_VECTOR_STUB 6
TARWIN_VECTOR_STUB 7
TARWIN_VECTOR_STUB 8
TARWIN_VECTOR_STUB 9
TARWIN_VECTOR_STUB 10
TARWIN_VECTOR_STUB 11
TARWIN_VECTOR_STUB 12
TARWIN_VECTOR_STUB 13
TARWIN_VECTOR_STUB 14
TARWIN_VECTOR_STUB 15

/* Common exception entry.  The stub has preserved every register this entry
 * needs as a control temporary (x9...x18) in a 96-byte slot on the incoming
 * kernel stack and placed the vector-table slot in x18.  On the first nested
 * exception this CPU takes, entry moves to the per-CPU exception stack whose
 * top is published through TPIDR_EL1; nested exceptions continue on the same
 * stack.  Build the §8/§11 frame, save all scalar, floating-point and vector
 * state, pass it to the composition dispatcher and restore it exactly if
 * dispatch returns.  Fatal kernel exceptions do not return.
 */
.balign 16
tarwin_vector_common:
    mov x10, x18                  /* vector-table slot */
    ldr x18, [sp, #72]            /* interrupted x18 */
    add x11, sp, #TARWIN_VECTOR_TEMP  /* interrupted kernel sp */
    mov sp, x11                   /* pop the temporary slot */
    sub x12, x11, #TARWIN_VECTOR_TEMP  /* temporary slot base */

    mrs x9, tpidr_el1
    cbz x9, tarwin_vector_no_percpu
    add x14, x9, #TARWIN_PERCPU_EXCEPTION_NESTING
1:  ldxr x13, [x14]
    mov x15, x13                  /* old nesting depth */
    add x13, x13, #1
    stxr w16, x13, [x14]
    cbnz w16, 1b
    cbnz x15, 2f
    ldr x13, [x9, #TARWIN_PERCPU_EXCEPTION_TOP]
    cbz x13, tarwin_vector_no_percpu
    tst x13, #0xf
    b.ne tarwin_vector_no_percpu
    mov sp, x13
2:

    sub sp, sp, #TARWIN_FRAME_ALLOC
    str x10, [sp, #TARWIN_FRAME_KIND]

    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    ldr x13, [x12, #0]            /* interrupted x9 */
    stp x8, x13, [sp, #64]
    ldr x13, [x12, #8]            /* interrupted x10 */
    ldr x14, [x12, #16]           /* interrupted x11 */
    stp x13, x14, [sp, #80]
    ldr x13, [x12, #24]           /* interrupted x12 */
    ldr x14, [x12, #32]           /* interrupted x13 */
    stp x13, x14, [sp, #96]
    ldr x13, [x12, #40]           /* interrupted x14 */
    ldr x14, [x12, #48]           /* interrupted x15 */
    stp x13, x14, [sp, #112]
    ldr x13, [x12, #56]           /* interrupted x16 */
    ldr x14, [x12, #64]           /* interrupted x17 */
    stp x13, x14, [sp, #128]
    stp x18, x19, [sp, #144]
    stp x20, x21, [sp, #160]
    stp x22, x23, [sp, #176]
    stp x24, x25, [sp, #192]
    stp x26, x27, [sp, #208]
    stp x28, x29, [sp, #224]
    str x30, [sp, #240]

    cmp x10, #8
    b.hs 3f
    mov x9, x11                   /* same-EL exceptions resume this SP */
    b 4f
3:  mrs x9, sp_el0
4:  str x9, [sp, #TARWIN_FRAME_SP]
    mrs x9, elr_el2
    str x9, [sp, #TARWIN_FRAME_ELR]
    mrs x9, spsr_el2
    str x9, [sp, #TARWIN_FRAME_SPSR]
    mrs x9, esr_el2
    str x9, [sp, #TARWIN_FRAME_ESR]
    /* FAR_EL2 is syndrome evidence, not state restored by eret.  Keep it in
     * the entry-owned metadata word so a dispatcher can report the exact
     * faulting address required by Tarwin §11.4 without inventing a second
     * scan of live system registers after nested exceptions.
     */
    mrs x9, far_el2
    str x9, [sp, #TARWIN_FRAME_FAR]
    mrs x9, tpidr_el0
    str x9, [sp, #TARWIN_FRAME_TPIDR]
    mrs x9, fpcr
    str x9, [sp, #TARWIN_FRAME_FPCR]
    mrs x9, fpsr
    str x9, [sp, #TARWIN_FRAME_FPSR]
    stp q0, q1, [sp, #(TARWIN_FRAME_Q0 + 0)]
    stp q2, q3, [sp, #(TARWIN_FRAME_Q0 + 32)]
    stp q4, q5, [sp, #(TARWIN_FRAME_Q0 + 64)]
    stp q6, q7, [sp, #(TARWIN_FRAME_Q0 + 96)]
    stp q8, q9, [sp, #(TARWIN_FRAME_Q0 + 128)]
    stp q10, q11, [sp, #(TARWIN_FRAME_Q0 + 160)]
    stp q12, q13, [sp, #(TARWIN_FRAME_Q0 + 192)]
    stp q14, q15, [sp, #(TARWIN_FRAME_Q0 + 224)]
    stp q16, q17, [sp, #(TARWIN_FRAME_Q0 + 256)]
    stp q18, q19, [sp, #(TARWIN_FRAME_Q0 + 288)]
    stp q20, q21, [sp, #(TARWIN_FRAME_Q0 + 320)]
    stp q22, q23, [sp, #(TARWIN_FRAME_Q0 + 352)]
    stp q24, q25, [sp, #(TARWIN_FRAME_Q0 + 384)]
    stp q26, q27, [sp, #(TARWIN_FRAME_Q0 + 416)]
    stp q28, q29, [sp, #(TARWIN_FRAME_Q0 + 448)]
    stp q30, q31, [sp, #(TARWIN_FRAME_Q0 + 480)]

    mov x0, sp
    ldr x1, [sp, #TARWIN_FRAME_KIND]
    bl tarwin_aarch64_exception_dispatch

    /* Dispatch may unmask interrupts while handling them.  The exit path must
     * be atomic with respect to another entry: otherwise a fresh exception
     * after the nesting decrement could reuse the per-CPU stack and overwrite
     * the frame still being restored.  ERET restores the interrupted DAIF
     * from SPSR; masking here affects only the kernel's restore window.
     */
    msr daifset, #0xf

    /* Leave the per-CPU exception-stack generation before touching the
     * frame.  Exclusive instructions make the decrement exact even when the
     * dispatcher unmasked interrupts and a nested entry updated the count.
     */
    mrs x9, tpidr_el1
    cbz x9, tarwin_vector_no_percpu
    add x14, x9, #TARWIN_PERCPU_EXCEPTION_NESTING
1:  ldxr x13, [x14]
    cbz x13, tarwin_vector_no_percpu
    sub x13, x13, #1
    stxr w16, x13, [x14]
    cbnz w16, 1b

    mov x9, sp                    /* frame base; x9 is restored last */
    ldr x10, [x9, #TARWIN_FRAME_KIND]
    cmp x10, #8
    b.lo 3f
    ldr x10, [x9, #TARWIN_FRAME_SP]
    msr sp_el0, x10
3:  ldr x10, [x9, #TARWIN_FRAME_ELR]
    msr elr_el2, x10
    ldr x10, [x9, #TARWIN_FRAME_SPSR]
    msr spsr_el2, x10
    ldr x10, [x9, #TARWIN_FRAME_TPIDR]
    msr tpidr_el0, x10
    ldr x10, [x9, #TARWIN_FRAME_FPCR]
    msr fpcr, x10
    ldr x10, [x9, #TARWIN_FRAME_FPSR]
    msr fpsr, x10
    ldp q0, q1, [x9, #(TARWIN_FRAME_Q0 + 0)]
    ldp q2, q3, [x9, #(TARWIN_FRAME_Q0 + 32)]
    ldp q4, q5, [x9, #(TARWIN_FRAME_Q0 + 64)]
    ldp q6, q7, [x9, #(TARWIN_FRAME_Q0 + 96)]
    ldp q8, q9, [x9, #(TARWIN_FRAME_Q0 + 128)]
    ldp q10, q11, [x9, #(TARWIN_FRAME_Q0 + 160)]
    ldp q12, q13, [x9, #(TARWIN_FRAME_Q0 + 192)]
    ldp q14, q15, [x9, #(TARWIN_FRAME_Q0 + 224)]
    ldp q16, q17, [x9, #(TARWIN_FRAME_Q0 + 256)]
    ldp q18, q19, [x9, #(TARWIN_FRAME_Q0 + 288)]
    ldp q20, q21, [x9, #(TARWIN_FRAME_Q0 + 320)]
    ldp q22, q23, [x9, #(TARWIN_FRAME_Q0 + 352)]
    ldp q24, q25, [x9, #(TARWIN_FRAME_Q0 + 384)]
    ldp q26, q27, [x9, #(TARWIN_FRAME_Q0 + 416)]
    ldp q28, q29, [x9, #(TARWIN_FRAME_Q0 + 448)]
    ldp q30, q31, [x9, #(TARWIN_FRAME_Q0 + 480)]

    ldp x0, x1, [x9, #0]
    ldp x2, x3, [x9, #16]
    ldp x4, x5, [x9, #32]
    ldp x6, x7, [x9, #48]
    ldr x8, [x9, #64]
    ldp x10, x11, [x9, #80]
    ldp x12, x13, [x9, #96]
    ldp x14, x15, [x9, #112]
    ldr x17, [x9, #136]
    ldp x18, x19, [x9, #144]
    ldp x20, x21, [x9, #160]
    ldp x22, x23, [x9, #176]
    ldp x24, x25, [x9, #192]
    ldp x26, x27, [x9, #208]
    ldp x28, x29, [x9, #224]
    ldr x30, [x9, #240]

    /* x16 is the final control temporary.  Same-EL exceptions must resume
     * the interrupted kernel SP explicitly: the exception frame was built on
     * the separate per-CPU stack, so eret does not implicitly repair SP_EL2.
     * Lower-EL returns leave SP_EL2 at the per-CPU exception-stack base of
     * this frame; the next entry uses the published per-CPU top regardless.
     */
    ldr x16, [x9, #TARWIN_FRAME_KIND]
    cmp x16, #8
    b.hs 4f
    ldr x16, [x9, #TARWIN_FRAME_SP]
    mov sp, x16
    b 5f
4:  add sp, sp, #TARWIN_FRAME_ALLOC
5:  ldr x16, [x9, #128]
    ldr x9, [x9, #72]
    eret

tarwin_vector_no_percpu:
    msr daifset, #0xf
0:  wfi
    b 0b

/* Enter EL0 with one complete frame.  x0 is the 16-byte-aligned frame and x1
 * the 16-byte-aligned kernel stack top that becomes SP_EL2 while user code
 * runs.  Interrupts must already be masked; the frame's SPSR controls the
 * interrupted state.  This primitive does not return.
 */
.balign 16
.globl tarwin_aarch64_eret_frame
tarwin_aarch64_eret_frame:
    /* The primitive's contract requires interrupts masked; enforce that
     * invariant here because every following instruction is a non-restartable
     * transition into the user frame.  The frame's SPSR determines the DAIF
     * state with which EL0 resumes.
     */
    msr daifset, #0xf
    mov x18, x0
    mov sp, x1
    ldr x10, [x18, #TARWIN_FRAME_SP]
    msr sp_el0, x10
    ldr x10, [x18, #TARWIN_FRAME_ELR]
    msr elr_el2, x10
    ldr x10, [x18, #TARWIN_FRAME_SPSR]
    msr spsr_el2, x10
    ldr x10, [x18, #TARWIN_FRAME_TPIDR]
    msr tpidr_el0, x10
    ldr x10, [x18, #TARWIN_FRAME_FPCR]
    msr fpcr, x10
    ldr x10, [x18, #TARWIN_FRAME_FPSR]
    msr fpsr, x10
    ldp q0, q1, [x18, #(TARWIN_FRAME_Q0 + 0)]
    ldp q2, q3, [x18, #(TARWIN_FRAME_Q0 + 32)]
    ldp q4, q5, [x18, #(TARWIN_FRAME_Q0 + 64)]
    ldp q6, q7, [x18, #(TARWIN_FRAME_Q0 + 96)]
    ldp q8, q9, [x18, #(TARWIN_FRAME_Q0 + 128)]
    ldp q10, q11, [x18, #(TARWIN_FRAME_Q0 + 160)]
    ldp q12, q13, [x18, #(TARWIN_FRAME_Q0 + 192)]
    ldp q14, q15, [x18, #(TARWIN_FRAME_Q0 + 224)]
    ldp q16, q17, [x18, #(TARWIN_FRAME_Q0 + 256)]
    ldp q18, q19, [x18, #(TARWIN_FRAME_Q0 + 288)]
    ldp q20, q21, [x18, #(TARWIN_FRAME_Q0 + 320)]
    ldp q22, q23, [x18, #(TARWIN_FRAME_Q0 + 352)]
    ldp q24, q25, [x18, #(TARWIN_FRAME_Q0 + 384)]
    ldp q26, q27, [x18, #(TARWIN_FRAME_Q0 + 416)]
    ldp q28, q29, [x18, #(TARWIN_FRAME_Q0 + 448)]
    ldp q30, q31, [x18, #(TARWIN_FRAME_Q0 + 480)]
    ldp x0, x1, [x18, #0]
    ldp x2, x3, [x18, #16]
    ldp x4, x5, [x18, #32]
    ldp x6, x7, [x18, #48]
    ldp x8, x9, [x18, #64]
    ldp x10, x11, [x18, #80]
    ldp x12, x13, [x18, #96]
    ldp x14, x15, [x18, #112]
    ldp x16, x17, [x18, #128]
    ldr x19, [x18, #152]
    ldp x20, x21, [x18, #160]
    ldp x22, x23, [x18, #176]
    ldp x24, x25, [x18, #192]
    ldp x26, x27, [x18, #208]
    ldp x28, x29, [x18, #224]
    ldr x30, [x18, #240]
    ldr x18, [x18, #144]
    eret

/* PSCI SMC conduit.  The caller validates function IDs and owns concurrency. */
.balign 16
.globl tarwin_psci_smc
tarwin_psci_smc:
    dsb sy
    smc #0
    isb
    ret

/* Translation-root primitives used by RootSwitch.swift.  VHE places user and
 * kernel stage-one translations in the EL2&0 regime.  User-root replacement
 * never mutates the immutable host root: x1 is a witness that must equal the
 * live TTBR1_EL2 before TTBR0_EL2 changes.
 */
.balign 16
tarwin_w1_switch_common:
    mrs x2, s3_4_c2_c0_1
    cmp x2, x1
    b.ne 9f
    dsb ishst
    msr ttbr0_el2, x0
    isb
    mov w0, #1
    ret
9:  mov w0, #0
    ret

.balign 16
.globl tarwin_w1_switch_user_root
tarwin_w1_switch_user_root:
    b tarwin_w1_switch_common

.balign 16
.globl tarwin_w1_switch_guarded_root
tarwin_w1_switch_guarded_root:
    b tarwin_w1_switch_common

/* Check one writable host translation with AT S1E2W.  x0 is the expected host
 * root witness, x1 the host virtual frame, x2 its physical frame.  Success
 * requires the active TTBR1 witness, a successful writable translation and a
 * matching 16 KiB-aligned output address.
 */
.balign 16
.globl tarwin_w1_check_host_write
tarwin_w1_check_host_write:
    mrs x3, s3_4_c2_c0_1
    cmp x3, x0
    b.ne 9f
    at s1e2w, x1
    isb
    mrs x3, par_el1
    tbnz x3, #0, 9f
    movz x4, #0xf000
    movk x4, #0xffff, lsl #16
    movk x4, #0xffff, lsl #32
    and x4, x3, x4
    cmp x4, x2
    b.ne 9f
    mov w0, #1
    ret
9:  mov w0, #0
    ret


/* Save and mask all architected exception classes.  The result is the prior
 * DAIF value; restoring it with tarwin_aarch64_daif_write is the only way to
 * re-enable interrupts, so callers cannot accidentally drop a nested mask.
 */
.balign 16
.globl tarwin_aarch64_daif_mask
tarwin_aarch64_daif_mask:
    mrs x0, daif
    msr daifset, #0xf
    ret

.balign 16
.globl tarwin_aarch64_daif_read
tarwin_aarch64_daif_read:
    mrs x0, daif
    ret

.balign 16
.globl tarwin_aarch64_daif_write
tarwin_aarch64_daif_write:
    msr daif, x0
    isb
    ret

/* TPIDR_EL1 is Tarwin's per-CPU base (Tarwin §8.4).  The user thread pointer
 * remains TPIDR_EL0 and is part of the exception frame. */
.balign 16
.globl tarwin_aarch64_read_percpu_base
tarwin_aarch64_read_percpu_base:
    mrs x0, tpidr_el1
    ret

.balign 16
.globl tarwin_aarch64_write_percpu_base
tarwin_aarch64_write_percpu_base:
    msr tpidr_el1, x0
    isb
    ret

/* CPU identity and architectural clock facts. */
.balign 16
.globl tarwin_aarch64_read_mpidr
tarwin_aarch64_read_mpidr:
    mrs x0, mpidr_el1
    ret

.balign 16
.globl tarwin_aarch64_read_cntfrq
tarwin_aarch64_read_cntfrq:
    mrs x0, cntfrq_el0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cntvct
tarwin_aarch64_read_cntvct:
    isb
    mrs x0, cntvct_el0
    ret

/* Fill seventeen words in the exact order consumed by ArmProcessorFeatures:
 * the original twelve architectural identity words followed by ID_AA64PFR2,
 * ID_AA64ZFR0, ID_AA64SMFR0, ID_AA64MMFR3 and ID_AA64MMFR4.  x0 is
 * private writable kernel storage.  The ZFR0/SMFR0 encodings are spelled
 * numerically so the assembler does not require the optional SVE/SME target
 * features merely to read the architected feature-reporting registers.
 *
 * Concrete order:
 *   0 CurrentEL, 1 PFR0, 2 PFR1, 3 ISAR0, 4 ISAR1, 5 ISAR2,
 *   6 MMFR0, 7 MMFR1, 8 MMFR2, 9 CNTFRQ, 10 MIDR, 11 MPIDR,
 *   12 PFR2, 13 ZFR0, 14 SMFR0, 15 MMFR3, 16 MMFR4.
 */
.balign 16
.globl tarwin_aarch64_read_id_registers
tarwin_aarch64_read_id_registers:
    mrs x2, CurrentEL
    str x2, [x0, #0]
    mrs x2, id_aa64pfr0_el1
    str x2, [x0, #8]
    mrs x2, id_aa64pfr1_el1
    str x2, [x0, #16]
    mrs x2, id_aa64isar0_el1
    str x2, [x0, #24]
    mrs x2, id_aa64isar1_el1
    str x2, [x0, #32]
    mrs x2, id_aa64isar2_el1
    str x2, [x0, #40]
    mrs x2, id_aa64mmfr0_el1
    str x2, [x0, #48]
    mrs x2, id_aa64mmfr1_el1
    str x2, [x0, #56]
    mrs x2, id_aa64mmfr2_el1
    str x2, [x0, #64]
    mrs x2, cntfrq_el0
    str x2, [x0, #72]
    mrs x2, midr_el1
    str x2, [x0, #80]
    mrs x2, mpidr_el1
    str x2, [x0, #88]
    mrs x2, id_aa64pfr2_el1
    str x2, [x0, #96]
    mrs x2, s3_0_c0_c4_4            /* ID_AA64ZFR0_EL1 */
    str x2, [x0, #104]
    mrs x2, s3_0_c0_c4_5            /* ID_AA64SMFR0_EL1 */
    str x2, [x0, #112]
    mrs x2, id_aa64mmfr3_el1
    str x2, [x0, #120]
    mrs x2, id_aa64mmfr4_el1
    str x2, [x0, #128]
    ret

/* Raw EL2 control registers.  Swift constructs complete values from CPU
 * feature evidence; this primitive never merges caller bits with unknown
 * firmware state silently.  A write is followed by the required ISB.
 */
.balign 16
.globl tarwin_aarch64_read_hcr
tarwin_aarch64_read_hcr:
    mrs x0, hcr_el2
    ret

.balign 16
.globl tarwin_aarch64_write_hcr
tarwin_aarch64_write_hcr:
    msr hcr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_cptr
tarwin_aarch64_read_cptr:
    mrs x0, cptr_el2
    ret

.balign 16
.globl tarwin_aarch64_write_cptr
tarwin_aarch64_write_cptr:
    msr cptr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_sctlr
tarwin_aarch64_read_sctlr:
    mrs x0, sctlr_el2
    ret

.balign 16
.globl tarwin_aarch64_write_sctlr
tarwin_aarch64_write_sctlr:
    msr sctlr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_write_tcr
tarwin_aarch64_write_tcr:
    msr tcr_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_write_mair
tarwin_aarch64_write_mair:
    msr mair_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_set_pan
tarwin_aarch64_set_pan:
    msr pan, #1
    isb
    ret

/* TLB invalidation for the EL1&0 stage-one regime.  x0 is ArmTlbiOp's raw
 * value and x1 the operand produced by armTlbiOperand.  Unknown operations
 * are a no-op returning zero; valid operations return one after the completion
 * barrier.  The leading barrier orders the page-table write before the TLBI;
 * the trailing DSB waits for the broadcast invalidation itself.
 */
.balign 16
.globl tarwin_aarch64_tlbi
tarwin_aarch64_tlbi:
    dsb ishst
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    cmp x0, #3
    b.eq 3f
    cmp x0, #4
    b.eq 4f
    mov w0, #0
    ret
1:  tlbi vae1is, x1
    b 5f
2:  tlbi vale1is, x1
    b 5f
3:  tlbi aside1is, x1
    b 5f
4:  tlbi vmalle1is
5:  dsb ish
    isb
    mov w0, #1
    ret

/* GICv3 CPU-interface primitives.  The composition owns redistributor wake,
 * LPI configuration, ITS translation and interrupt routing.  These operations
 * only serialize access to the local CPU interface system registers.
 */
.balign 16
.globl tarwin_aarch64_icc_read_iar1
tarwin_aarch64_icc_read_iar1:
    mrs x0, icc_iar1_el1
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_write_eoir1
tarwin_aarch64_icc_write_eoir1:
    msr icc_eoir1_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_write_dir
tarwin_aarch64_icc_write_dir:
    msr icc_dir_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_write_pmr
tarwin_aarch64_icc_write_pmr:
    msr icc_pmr_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_write_bpr1
tarwin_aarch64_icc_write_bpr1:
    msr icc_bpr1_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_write_igrpen1
tarwin_aarch64_icc_write_igrpen1:
    msr icc_igrpen1_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_read_igrpen1
tarwin_aarch64_icc_read_igrpen1:
    mrs x0, icc_igrpen1_el1
    ret

.balign 16
.globl tarwin_aarch64_icc_write_sgi1r
tarwin_aarch64_icc_write_sgi1r:
    msr icc_sgi1r_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_read_sre_el2
tarwin_aarch64_icc_read_sre_el2:
    mrs x0, icc_sre_el2
    ret

.balign 16
.globl tarwin_aarch64_icc_write_sre_el2
tarwin_aarch64_icc_write_sre_el2:
    msr icc_sre_el2, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_icc_write_ctlr_el1
tarwin_aarch64_icc_write_ctlr_el1:
    /* There is no ICC_CTLR_EL2 encoding.  With the EL2 system-register
     * interface enabled, the EL1 control register is the architected CPU
     * interface control used by a VHE EL2 kernel.
     */
    msr icc_ctlr_el1, x0
    isb
    ret

/* RAS error-record system registers.  FEAT_RAS presence is established from
 * feature evidence before use; these primitives deliberately perform no
 * probing that could turn an implementation-defined out-of-range access into
 * an exception.  ERRSELR selection and every following ERX access are one
 * serialized composition sequence on the local CPU.
 */
.balign 16
.globl tarwin_aarch64_read_erridr
tarwin_aarch64_read_erridr:
    mrs x0, erridr_el1
    ret

.balign 16
.globl tarwin_aarch64_read_errselr
tarwin_aarch64_read_errselr:
    mrs x0, errselr_el1
    ret

.balign 16
.globl tarwin_aarch64_write_errselr
tarwin_aarch64_write_errselr:
    msr errselr_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_erxfr
tarwin_aarch64_read_erxfr:
    mrs x0, erxfr_el1
    ret

.balign 16
.globl tarwin_aarch64_read_erxstatus
tarwin_aarch64_read_erxstatus:
    mrs x0, erxstatus_el1
    ret

.balign 16
.globl tarwin_aarch64_write_erxstatus
tarwin_aarch64_write_erxstatus:
    msr erxstatus_el1, x0
    isb
    ret

.balign 16
.globl tarwin_aarch64_read_erxaddr
tarwin_aarch64_read_erxaddr:
    mrs x0, erxaddr_el1
    ret

/* Volatile memory-mapped I/O primitives.  Swift has no volatile memory
 * model: passing through an assembly boundary makes each access exactly one
 * architected load or store, and the page-table memory type plus these DMBs
 * prevent reordering around a device operation.  Wider or narrower accesses
 * are never coalesced because each width has a distinct entry point.
 */
.balign 16
.globl tarwin_aarch64_mmio_load8
tarwin_aarch64_mmio_load8:
    dmb sy
    ldrb w0, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_load16
tarwin_aarch64_mmio_load16:
    dmb sy
    ldrh w0, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_load32
tarwin_aarch64_mmio_load32:
    dmb sy
    ldr w0, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_load64
tarwin_aarch64_mmio_load64:
    dmb sy
    ldr x0, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_store8
tarwin_aarch64_mmio_store8:
    dmb sy
    strb w1, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_store16
tarwin_aarch64_mmio_store16:
    dmb sy
    strh w1, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_store32
tarwin_aarch64_mmio_store32:
    dmb sy
    str w1, [x0]
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_store64
tarwin_aarch64_mmio_store64:
    dmb sy
    str x1, [x0]
    dmb sy
    ret

/* Explicit device ordering/completion barriers for sequences in which the
 * composition deliberately performs several MMIO accesses between barriers.
 */
.balign 16
.globl tarwin_aarch64_mmio_order
tarwin_aarch64_mmio_order:
    dmb sy
    ret

.balign 16
.globl tarwin_aarch64_mmio_sync
tarwin_aarch64_mmio_sync:
    dsb sy
    isb
    ret

/* Scheduler and spin-wait hints. */
.balign 16
.globl tarwin_aarch64_wfi
tarwin_aarch64_wfi:
    dsb sy
    wfi
    ret

.balign 16
.globl tarwin_aarch64_sev
tarwin_aarch64_sev:
    sev
    ret

.balign 16
.globl tarwin_aarch64_pause
tarwin_aarch64_pause:
    yield
    ret


#endif /* __aarch64__ */
