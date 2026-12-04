/* Processor and firmware operations the kernel composition needs on its
 * panic path (Tarwin §30.1) that Swift cannot express and the architecture
 * packages do not provide. Every routine is a leaf: it uses no stack, calls
 * nothing and may run with interrupts masked on any stack.
 *
 *   tarwin_kernel_register_snapshot(words)
 *       The caller's own registers, in the layout of the architecture's
 *       trap frame (the leading words of ArmTrapLayout, X64TrapLayout,
 *       Rv64TrapLayout): the callee-saved registers, the stack pointer as
 *       the caller has it and, as the program counter, the return address.
 *       Words the routine does not write are the caller's to zero.
 *   tarwin_kernel_mask_interrupts()
 *   tarwin_kernel_relax()
 *   tarwin_kernel_stop()        wait for an interrupt; returns if one wakes it
 *   tarwin_kernel_counter()     x64: the time-stamp counter
 *   tarwin_kernel_firmware_call(function, a, b, c) -> result
 *       aarch64: an SMC under the SMC calling convention (PSCI at EL2).
 *       rv64: an SBI call, extension in `function`, function in `a`,
 *       arguments `b` and `c`; returns the SBI error.
 *   tarwin_kernel_port_write8(port, value)   x64
 *   tarwin_kernel_store8(address, value)     x64
 *       One byte written as one memory access, for a memory-mapped register.
 */
#if defined(__aarch64__)
    .text
    .balign 4
    .globl tarwin_kernel_register_snapshot
    .type tarwin_kernel_register_snapshot, %function
tarwin_kernel_register_snapshot:
    hint #34 /* bti c */
    stp x19, x20, [x0, #152]
    stp x21, x22, [x0, #168]
    stp x23, x24, [x0, #184]
    stp x25, x26, [x0, #200]
    stp x27, x28, [x0, #216]
    stp x29, x30, [x0, #232]
    mov x1, sp
    stp x1, x30, [x0, #248]
    mrs x1, daif
    str x1, [x0, #264]
    ret
    .size tarwin_kernel_register_snapshot, . - tarwin_kernel_register_snapshot

    .globl tarwin_kernel_mask_interrupts
    .type tarwin_kernel_mask_interrupts, %function
tarwin_kernel_mask_interrupts:
    hint #34 /* bti c */
    msr daifset, #0xf
    ret
    .size tarwin_kernel_mask_interrupts, . - tarwin_kernel_mask_interrupts

    .globl tarwin_kernel_relax
    .type tarwin_kernel_relax, %function
tarwin_kernel_relax:
    hint #34 /* bti c */
    yield
    ret
    .size tarwin_kernel_relax, . - tarwin_kernel_relax

    .globl tarwin_kernel_stop
    .type tarwin_kernel_stop, %function
tarwin_kernel_stop:
    hint #34 /* bti c */
    wfi
    ret
    .size tarwin_kernel_stop, . - tarwin_kernel_stop

    .globl tarwin_kernel_firmware_call
    .type tarwin_kernel_firmware_call, %function
tarwin_kernel_firmware_call:
    hint #34 /* bti c */
    smc #0
    ret
    .size tarwin_kernel_firmware_call, . - tarwin_kernel_firmware_call

/* tarwin_kernel_secondary_bootstrap(context, mpidr, handoff)
 * What the architecture package's secondary entry calls on a processor
 * PSCI CPU_ON started (Tarwin §6.7): translation is off, the security
 * features and the machine's pointer-authentication keys are installed, and
 * the stack is the tail of the start page. The image's global offset table
 * holds virtual addresses by now, so nothing here is Swift: the routine
 * loads the boot processor's translation regime from the words that follow
 * the handoff in the start page (Processors.swift, ArchAarch64.swift) and
 * continues through the architecture package's enable routine, which
 * checks every operand before it writes one.
 *
 *   +32 HCR_EL2            +40 CPTR_EL2
 *   +48 nonzero when TCR2_EL2 is written   +56 TCR2_EL2
 *   +64 transition root    +72 kernel root
 *   +80 TCR_EL2            +88 MAIR_EL2
 *   +96 SCTLR_EL2          +104 continuation (virtual)
 *   +112 stack top (virtual)   +120 the continuation's argument
 *
 * A refusal leaves the processor waiting with translation off; the boot
 * processor never sees it come online.
 */
    .globl tarwin_kernel_secondary_bootstrap
    .type tarwin_kernel_secondary_bootstrap, %function
tarwin_kernel_secondary_bootstrap:
    hint #34 /* bti c */
    add x9, x2, #32
    ldp x10, x11, [x9]
    msr hcr_el2, x10
    isb
    msr cptr_el2, x11
    ldp x10, x11, [x9, #16]
    cbz x10, 1f
    msr s3_4_c2_c0_3, x11 /* TCR2_EL2 */
1:  isb
    ldp x0, x1, [x9, #32]
    ldp x2, x3, [x9, #48]
    ldp x4, x5, [x9, #64]
    ldp x6, x7, [x9, #80]
    bl tarwin_aarch64_enable_translation
2:  wfi
    b 2b
    .size tarwin_kernel_secondary_bootstrap, . - tarwin_kernel_secondary_bootstrap

/* __stack_chk_fail: a kernel frame found its guard changed (Tarwin §25.2).
 * The stack that frame is on is no longer trusted and may be nearly used
 * up, so the panic path does not run on it: this moves to the image's boot
 * thread stack, which nothing runs on once the first thread has its placed
 * stack (and which, earlier, is the stack that failed: restarting at its top
 * gives up frames nothing returns to). The frame pointer and the return
 * address are left as they were, so the panic record's backtrace is the
 * failed stack's.
 *
 * The panic is entered by an indirect jump: to the stack-depth check that
 * is the root of a new stack, not a callee of the frame that failed. */
    .globl __stack_chk_fail
    .balign 4
__stack_chk_fail:
    hint #34 /* bti c */
    adrp x16, __tarwin_boot_thread_stack_top
    add x16, x16, :lo12:__tarwin_boot_thread_stack_top
    mov sp, x16
    adrp x16, tarwin_stack_check_failed
    add x16, x16, :lo12:tarwin_stack_check_failed
    br x16

#elif defined(__x86_64__)
    .text
    .globl tarwin_kernel_register_snapshot
    .type tarwin_kernel_register_snapshot, @function
tarwin_kernel_register_snapshot:
    endbr64
    movq %rbx, 8(%rdi)
    movq %rbp, 48(%rdi)
    leaq 8(%rsp), %rax
    movq %rax, 56(%rdi)
    movq %r12, 96(%rdi)
    movq %r13, 104(%rdi)
    movq %r14, 112(%rdi)
    movq %r15, 120(%rdi)
    movq (%rsp), %rax
    movq %rax, 128(%rdi)
    pushfq
    popq %rax
    movq %rax, 136(%rdi)
    ret
    .size tarwin_kernel_register_snapshot, . - tarwin_kernel_register_snapshot

    .globl tarwin_kernel_mask_interrupts
    .type tarwin_kernel_mask_interrupts, @function
tarwin_kernel_mask_interrupts:
    endbr64
    cli
    ret
    .size tarwin_kernel_mask_interrupts, . - tarwin_kernel_mask_interrupts

    .globl tarwin_kernel_relax
    .type tarwin_kernel_relax, @function
tarwin_kernel_relax:
    endbr64
    pause
    ret
    .size tarwin_kernel_relax, . - tarwin_kernel_relax

    .globl tarwin_kernel_stop
    .type tarwin_kernel_stop, @function
tarwin_kernel_stop:
    endbr64
    hlt
    ret
    .size tarwin_kernel_stop, . - tarwin_kernel_stop

    .globl tarwin_kernel_counter
    .type tarwin_kernel_counter, @function
tarwin_kernel_counter:
    endbr64
    lfence
    rdtsc
    shlq $32, %rdx
    orq %rdx, %rax
    ret
    .size tarwin_kernel_counter, . - tarwin_kernel_counter

    .globl tarwin_kernel_port_write8
    .type tarwin_kernel_port_write8, @function
tarwin_kernel_port_write8:
    endbr64
    movl %edi, %edx
    movl %esi, %eax
    outb %al, %dx
    ret
    .size tarwin_kernel_port_write8, . - tarwin_kernel_port_write8

    .globl tarwin_kernel_store8
    .type tarwin_kernel_store8, @function
tarwin_kernel_store8:
    endbr64
    movb %sil, (%rdi)
    ret
    .size tarwin_kernel_store8, . - tarwin_kernel_store8

/* __stack_chk_fail: a kernel frame found its guard changed (Tarwin §25.2).
 * The stack that frame is on is no longer trusted and may be nearly used
 * up, so the panic path does not run on it: this moves to the image's boot
 * thread stack, which nothing runs on once the first thread has its placed
 * stack (and which, earlier, is the stack that failed: restarting at its top
 * gives up frames nothing returns to). The frame pointer and the return
 * address are left as they were, so the panic record's backtrace is the
 * failed stack's.
 *
 * The panic is entered by an indirect jump: to the stack-depth check that
 * is the root of a new stack, not a callee of the frame that failed. */
    .globl __stack_chk_fail
__stack_chk_fail:
    endbr64
    leaq __tarwin_boot_thread_stack_top(%rip), %rsp
    subq $8, %rsp
    leaq tarwin_stack_check_failed(%rip), %rax
    jmp *%rax

#elif defined(__riscv)
    .text
    .balign 4
    .balign 4
    .globl tarwin_kernel_register_snapshot
    .type tarwin_kernel_register_snapshot, @function
tarwin_kernel_register_snapshot:
    .4byte 0x00000017 /* lpad 0 */
    sd ra, 0(a0)
    sd sp, 8(a0)
    sd gp, 16(a0)
    sd tp, 24(a0)
    sd s0, 56(a0)
    sd s1, 64(a0)
    sd s2, 136(a0)
    sd s3, 144(a0)
    sd s4, 152(a0)
    sd s5, 160(a0)
    sd s6, 168(a0)
    sd s7, 176(a0)
    sd s8, 184(a0)
    sd s9, 192(a0)
    sd s10, 200(a0)
    sd s11, 208(a0)
    sd ra, 248(a0)
    csrr t0, sstatus
    sd t0, 256(a0)
    ret
    .size tarwin_kernel_register_snapshot, . - tarwin_kernel_register_snapshot

    .balign 4
    .globl tarwin_kernel_mask_interrupts
    .type tarwin_kernel_mask_interrupts, @function
tarwin_kernel_mask_interrupts:
    .4byte 0x00000017 /* lpad 0 */
    csrci sstatus, 2
    ret
    .size tarwin_kernel_mask_interrupts, . - tarwin_kernel_mask_interrupts

    .balign 4
    .globl tarwin_kernel_relax
    .type tarwin_kernel_relax, @function
tarwin_kernel_relax:
    .4byte 0x00000017 /* lpad 0 */
    nop
    ret
    .size tarwin_kernel_relax, . - tarwin_kernel_relax

    .balign 4
    .globl tarwin_kernel_stop
    .type tarwin_kernel_stop, @function
tarwin_kernel_stop:
    .4byte 0x00000017 /* lpad 0 */
    wfi
    ret
    .size tarwin_kernel_stop, . - tarwin_kernel_stop

    .balign 4
    .globl tarwin_kernel_firmware_call
    .type tarwin_kernel_firmware_call, @function
tarwin_kernel_firmware_call:
    .4byte 0x00000017 /* lpad 0 */
    mv a7, a0
    mv a6, a1
    mv a0, a2
    mv a1, a3
    ecall
    ret
    .size tarwin_kernel_firmware_call, . - tarwin_kernel_firmware_call
/* __stack_chk_fail: a kernel frame found its guard changed (Tarwin §25.2).
 * The stack that frame is on is no longer trusted and may be nearly used
 * up, so the panic path does not run on it: this moves to the image's boot
 * thread stack, which nothing runs on once the first thread has its placed
 * stack (and which, earlier, is the stack that failed: restarting at its top
 * gives up frames nothing returns to). The frame pointer and the return
 * address are left as they were, so the panic record's backtrace is the
 * failed stack's.
 *
 * The panic is entered by an indirect jump: to the stack-depth check that
 * is the root of a new stack, not a callee of the frame that failed. */
    .globl __stack_chk_fail
    .balign 4
__stack_chk_fail:
    .4byte 0x00000017 /* lpad 0 */
    lla sp, __tarwin_boot_thread_stack_top
    lla t2, tarwin_stack_check_failed
    jr t2

#else
#error "unsupported architecture"
#endif
    .section .note.GNU-stack, "", %progbits
