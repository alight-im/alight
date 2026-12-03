/*
 * The probe entry trampoline (PR-045): the one place the kernel calls into a
 * probe image, and the place a trap inside the image comes back to.
 *
 *   tarwin_probe_enter(entry, context, state) -> word
 *       saves what a return from this call must restore (the callee-saved
 *       registers, the stack pointer and, where one is live, the shadow
 *       stack pointer) in `state`, then calls `entry(context)`.
 *
 *   tarwin_probe_trapped(state)
 *       the architecture's trap handler resumes here, on the trapped
 *       context's stack with `state` in the first argument register, when the
 *       trapping program counter lies inside a probe image. It restores what
 *       `tarwin_probe_enter` saved and returns from that call with the failed
 *       word, so the dispatcher sees an ordinary return.
 *
 * `state` is sixteen 64-bit words (`ProbeEntryState`). Word 15 is the shadow
 * stack word: nonzero on entry when the kernel runs with a shadow stack
 * (AArch64 GCS, RISC-V Zicfiss), replaced by the shadow stack pointer to
 * restore. x64 reads it from the processor instead, where RDSSP is a no-op
 * without CET.
 *
 * Nothing here touches a floating-point or vector register, and nothing is
 * stored below the stack pointer.
 */

#if defined(__APPLE__)
#define SYMBOL(name) _##name
#define END(name)
#else
#define SYMBOL(name) name
#define END(name) .size name, . - name
#endif

#define FAILED 0xff

#if defined(__aarch64__)

    .text
    .p2align 4
    .globl SYMBOL(tarwin_probe_enter)
#if !defined(__APPLE__)
    .type tarwin_probe_enter, %function
#endif
SYMBOL(tarwin_probe_enter):
    hint    #25                         /* paciasp: also the call landing pad */
    stp     x29, x30, [sp, #-16]!
    mov     x29, sp
    stp     x19, x20, [x2, #0]
    stp     x21, x22, [x2, #16]
    stp     x23, x24, [x2, #32]
    stp     x25, x26, [x2, #48]
    stp     x27, x28, [x2, #64]
    mov     x9, sp
    str     x9, [x2, #80]
    ldr     x9, [x2, #120]
    cbz     x9, 1f
    mrs     x9, s3_0_c2_c5_1            /* GCSPR_EL1 */
    str     x9, [x2, #120]
1:  mov     x9, x0
    mov     x0, x1
    blr     x9
2:  ldp     x29, x30, [sp], #16
    hint    #29                         /* autiasp */
    ret
END(tarwin_probe_enter)

    .p2align 4
    .globl SYMBOL(tarwin_probe_trapped)
#if !defined(__APPLE__)
    .type tarwin_probe_trapped, %function
#endif
SYMBOL(tarwin_probe_trapped):
    hint    #38                         /* bti jc */
    ldp     x19, x20, [x0, #0]
    ldp     x21, x22, [x0, #16]
    ldp     x23, x24, [x0, #32]
    ldp     x25, x26, [x0, #48]
    ldp     x27, x28, [x0, #64]
    ldr     x9, [x0, #80]
    mov     sp, x9
    ldr     x9, [x0, #120]
    cbz     x9, 1f
    msr     s3_0_c2_c5_1, x9
1:  mov     x0, #FAILED
    b       2b
END(tarwin_probe_trapped)

#elif defined(__x86_64__)

    .text
    .p2align 4
    .globl SYMBOL(tarwin_probe_enter)
#if !defined(__APPLE__)
    .type tarwin_probe_enter, @function
#endif
SYMBOL(tarwin_probe_enter):
    endbr64
    movq    %rbx, 0(%rdx)
    movq    %rbp, 8(%rdx)
    movq    %r12, 16(%rdx)
    movq    %r13, 24(%rdx)
    movq    %r14, 32(%rdx)
    movq    %r15, 40(%rdx)
    movq    %rsp, 48(%rdx)              /* points at this call's return address */
    xorl    %eax, %eax
    rdsspq  %rax                        /* stays zero without a shadow stack */
    movq    %rax, 120(%rdx)
    movq    %rdi, %rax
    movq    %rsi, %rdi
    subq    $8, %rsp
    callq   *%rax
    addq    $8, %rsp
    retq
END(tarwin_probe_enter)

    .p2align 4
    .globl SYMBOL(tarwin_probe_trapped)
#if !defined(__APPLE__)
    .type tarwin_probe_trapped, @function
#endif
SYMBOL(tarwin_probe_trapped):
    endbr64
    movq    0(%rdi), %rbx
    movq    8(%rdi), %rbp
    movq    16(%rdi), %r12
    movq    24(%rdi), %r13
    movq    32(%rdi), %r14
    movq    40(%rdi), %r15
    movq    48(%rdi), %rsp
    movq    120(%rdi), %rcx
    testq   %rcx, %rcx
    jz      2f
    /* Pop the shadow stack back to where the call found it. INCSSP takes at
       most 255 entries at a time. */
    xorl    %eax, %eax
    rdsspq  %rax
    subq    %rax, %rcx
    shrq    $3, %rcx
1:  testq   %rcx, %rcx
    jz      2f
    movl    $255, %edx
    cmpq    %rdx, %rcx
    cmovbq  %rcx, %rdx
    incsspq %rdx
    subq    %rdx, %rcx
    jmp     1b
2:  movl    $FAILED, %eax
    retq
END(tarwin_probe_trapped)

#elif defined(__riscv) && __riscv_xlen == 64

/* Zicfilp and Zicfiss instructions by encoding, so the file assembles for a
   base ISA; the shadow stack ones run only when the caller said one is live. */
#define LPAD_0          .4byte 0x00000017   /* lpad 0 (auipc zero, 0) */
#define SSPUSH_RA       .4byte 0xce104073
#define SSPOPCHK_RA     .4byte 0xcdc0c073
#define CSR_SSP         0x011

    .text
    .option push
    .option norvc
    .p2align 4
    .globl tarwin_probe_enter
    .type tarwin_probe_enter, @function
tarwin_probe_enter:
    LPAD_0
    addi    sp, sp, -16
    sd      ra, 8(sp)
    sd      a2, 0(sp)
    sd      sp, 0(a2)
    sd      s0, 8(a2)
    sd      s1, 16(a2)
    sd      s2, 24(a2)
    sd      s3, 32(a2)
    sd      s4, 40(a2)
    sd      s5, 48(a2)
    sd      s6, 56(a2)
    sd      s7, 64(a2)
    sd      s8, 72(a2)
    sd      s9, 80(a2)
    sd      s10, 88(a2)
    sd      s11, 96(a2)
    ld      t0, 120(a2)
    beqz    t0, 1f
    SSPUSH_RA
    csrr    t0, CSR_SSP
    sd      t0, 120(a2)
1:  mv      t1, a0
    mv      a0, a1
    jalr    t1
2:  ld      t0, 0(sp)
    ld      ra, 8(sp)
    addi    sp, sp, 16
    ld      t0, 120(t0)
    beqz    t0, 3f
    SSPOPCHK_RA
3:  ret
    .size tarwin_probe_enter, . - tarwin_probe_enter

    .p2align 4
    .globl tarwin_probe_trapped
    .type tarwin_probe_trapped, @function
tarwin_probe_trapped:
    LPAD_0
    ld      sp, 0(a0)
    ld      s0, 8(a0)
    ld      s1, 16(a0)
    ld      s2, 24(a0)
    ld      s3, 32(a0)
    ld      s4, 40(a0)
    ld      s5, 48(a0)
    ld      s6, 56(a0)
    ld      s7, 64(a0)
    ld      s8, 72(a0)
    ld      s9, 80(a0)
    ld      s10, 88(a0)
    ld      s11, 96(a0)
    ld      t0, 120(a0)
    beqz    t0, 1f
    csrw    CSR_SSP, t0
1:  li      a0, FAILED
    j       2b
    .size tarwin_probe_trapped, . - tarwin_probe_trapped
    .option pop

#else
#error "no probe entry trampoline for this architecture"
#endif

#if defined(__ELF__)
    .section .note.GNU-stack, "", %progbits
#endif
