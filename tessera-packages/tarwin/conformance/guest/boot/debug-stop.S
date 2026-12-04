// The all-processor stop of the debugger stub case (trace.stop-all).
//
// A processor that runs `guest_debug_spin` counts with its stop interrupt
// open: the aarch64 software-generated interrupt taken as an IRQ at EL2, the
// rv64 supervisor software interrupt, the x64 non-maskable interrupt. The
// entry saves the interrupted registers on that processor's stack in the
// order the debugger's `g` packet has them, hands the frame to
// `guest_debug_stop_interrupt`, and returns to the interrupted code with
// whatever the frame holds then. Only the spin loop is ever interrupted, so
// no floating-point or vector register is live and none is saved; the stack
// pointer of an interrupted aarch64 or rv64 processor is reported but not
// taken back, the frame being on that stack.
//
// `guest_debug_spin(counter, quit, step, identity)` adds `step` to `*counter`
// until `*quit` is not zero. `step` stays in the third argument register for
// the whole loop, so a debugger that writes that register changes how the
// processor counts once it resumes. `guest_debug_capture(frame)` stores the
// caller's own registers in the same layout.
//
// The same processors take the debugger's traps there: a break instruction
// the stub wrote (aarch64 `brk`, rv64 `ebreak`, x64 `int3`) and the trap
// after one stepped instruction (the aarch64 software step exception, the
// x64 debug exception; an rv64 step ends at a break instruction). Those
// entries build the same frame and hand it to `guest_debug_break_trap` with
// what the architecture reported; a trap that function does not take is
// reported as every other trap of the image is. The loop's store is
// `guest_debug_spin_site` and the instruction after it
// `guest_debug_spin_next`: a breakpoint at the first stops a processor
// before its count changes, and one step from there changes it by `step`.
// `guest_debug_code_changed(address)` makes the calling processor execute
// what memory holds at `address` now.
#if defined(__aarch64__)
    .section .text.debugstop, "ax"
    .macro  guest_debug_vector index
    .balign 0x80
    mov     x0, #\index
    mrs     x1, esr_el2
    mrs     x2, elr_el2
    mrs     x3, far_el2
    b       guest_trap
    .endm

    .balign 0x800
guest_debug_vectors:
    guest_debug_vector 0
    guest_debug_vector 1
    guest_debug_vector 2
    guest_debug_vector 3
    .balign 0x80
    b       guest_debug_synchronous // a trap from EL2 on its own stack
    .balign 0x80
    b       guest_debug_interrupt   // IRQ from EL2 on its own stack
    guest_debug_vector 6
    guest_debug_vector 7
    guest_debug_vector 8
    guest_debug_vector 9
    guest_debug_vector 10
    guest_debug_vector 11
    guest_debug_vector 12
    guest_debug_vector 13
    guest_debug_vector 14
    guest_debug_vector 15

    .macro  guest_debug_save
    sub     sp, sp, #288
    stp     x0, x1, [sp, #0]
    stp     x2, x3, [sp, #16]
    stp     x4, x5, [sp, #32]
    stp     x6, x7, [sp, #48]
    stp     x8, x9, [sp, #64]
    stp     x10, x11, [sp, #80]
    stp     x12, x13, [sp, #96]
    stp     x14, x15, [sp, #112]
    stp     x16, x17, [sp, #128]
    stp     x18, x19, [sp, #144]
    stp     x20, x21, [sp, #160]
    stp     x22, x23, [sp, #176]
    stp     x24, x25, [sp, #192]
    stp     x26, x27, [sp, #208]
    stp     x28, x29, [sp, #224]
    str     x30, [sp, #240]
    add     x9, sp, #288
    str     x9, [sp, #248]
    mrs     x9, elr_el2
    str     x9, [sp, #256]
    mrs     x9, spsr_el2
    str     x9, [sp, #264]
    .endm

    .balign 4
guest_debug_synchronous:
    guest_debug_save
    mov     x0, sp
    mrs     x1, tpidr_el2
    mrs     x2, esr_el2
    bl      guest_debug_break_trap
    cbnz    x0, guest_debug_return
    // Not the debugger's: a fault of the case, reported like the boot vector's.
    mov     x0, #4
    mrs     x1, esr_el2
    ldr     x2, [sp, #256]
    mrs     x3, far_el2
    b       guest_trap

    .balign 4
guest_debug_interrupt:
    guest_debug_save
    mov     x0, sp
    mrs     x1, tpidr_el2
    bl      guest_debug_stop_interrupt
guest_debug_return:
    ldr     x9, [sp, #256]
    msr     elr_el2, x9
    ldr     x9, [sp, #264]
    msr     spsr_el2, x9
    // A frame that returns with the step state bit runs one instruction:
    // the step is on for this processor exactly then.
    mrs     x10, mdscr_el1
    bic     x10, x10, #1            // SS
    tbz     x9, #21, 1f
    orr     x10, x10, #1
    orr     x10, x10, #(1 << 13)    // KDE: debug exceptions from this level
1:  msr     mdscr_el1, x10
    ldr     x30, [sp, #240]
    ldp     x0, x1, [sp, #0]
    ldp     x2, x3, [sp, #16]
    ldp     x4, x5, [sp, #32]
    ldp     x6, x7, [sp, #48]
    ldp     x8, x9, [sp, #64]
    ldp     x10, x11, [sp, #80]
    ldp     x12, x13, [sp, #96]
    ldp     x14, x15, [sp, #112]
    ldp     x16, x17, [sp, #128]
    ldp     x18, x19, [sp, #144]
    ldp     x20, x21, [sp, #160]
    ldp     x22, x23, [sp, #176]
    ldp     x24, x25, [sp, #192]
    ldp     x26, x27, [sp, #208]
    ldp     x28, x29, [sp, #224]
    add     sp, sp, #288
    eret

    .global guest_debug_spin
    .type   guest_debug_spin, %function
guest_debug_spin:
    mrs     x9, vbar_el2
    msr     tpidr_el2, x3
    adrp    x10, guest_debug_vectors
    add     x10, x10, :lo12:guest_debug_vectors
    msr     vbar_el2, x10
    // At EL2 a physical IRQ is taken only when it is routed there.
    mrs     x11, hcr_el2
    orr     x10, x11, #(1 << 4)     // IMO
    msr     hcr_el2, x10
    // A step exception from EL2 is taken at EL2 only when debug exceptions
    // are routed there, and at all only with the OS lock open.
    mrs     x12, mdcr_el2
    orr     x10, x12, #(1 << 8)     // TDE
    msr     mdcr_el2, x10
    msr     oslar_el1, xzr
    isb
    msr     daifclr, #2
1:  ldr     x4, [x0]
    add     x4, x4, x2
    .global guest_debug_spin_site
guest_debug_spin_site:
    str     x4, [x0]
    .global guest_debug_spin_next
guest_debug_spin_next:
    ldr     w5, [x1]
    cbz     w5, 1b
    msr     daifset, #2
    msr     mdcr_el2, x12
    msr     hcr_el2, x11
    msr     vbar_el2, x9
    isb
    ret
    .size   guest_debug_spin, . - guest_debug_spin

    .global guest_debug_capture
    .type   guest_debug_capture, %function
guest_debug_capture:
    stp     x0, x1, [x0, #0]
    stp     x2, x3, [x0, #16]
    stp     x4, x5, [x0, #32]
    stp     x6, x7, [x0, #48]
    stp     x8, x9, [x0, #64]
    stp     x10, x11, [x0, #80]
    stp     x12, x13, [x0, #96]
    stp     x14, x15, [x0, #112]
    stp     x16, x17, [x0, #128]
    stp     x18, x19, [x0, #144]
    stp     x20, x21, [x0, #160]
    stp     x22, x23, [x0, #176]
    stp     x24, x25, [x0, #192]
    stp     x26, x27, [x0, #208]
    stp     x28, x29, [x0, #224]
    str     x30, [x0, #240]
    mov     x9, sp
    str     x9, [x0, #248]
    str     x30, [x0, #256]
    mrs     x9, nzcv
    mrs     x10, daif
    orr     x9, x9, x10
    mrs     x10, currentel
    orr     x9, x9, x10
    orr     x9, x9, #1              // on the exception level's own stack pointer
    str     x9, [x0, #264]
    ret
    .size   guest_debug_capture, . - guest_debug_capture

    .global guest_debug_code_changed
    .type   guest_debug_code_changed, %function
guest_debug_code_changed:
    dc      cvau, x0
    dsb     ish
    ic      ivau, x0
    dsb     ish
    isb
    ret
    .size   guest_debug_code_changed, . - guest_debug_code_changed
#elif defined(__riscv)
    .section .text.debugstop, "ax"
    .balign 4
guest_debug_trap:
    addi    sp, sp, -272
    sd      x1, 8(sp)
    sd      x3, 24(sp)
    sd      x4, 32(sp)
    sd      x5, 40(sp)
    sd      x6, 48(sp)
    sd      x7, 56(sp)
    sd      x8, 64(sp)
    sd      x9, 72(sp)
    sd      x10, 80(sp)
    sd      x11, 88(sp)
    sd      x12, 96(sp)
    sd      x13, 104(sp)
    sd      x14, 112(sp)
    sd      x15, 120(sp)
    sd      x16, 128(sp)
    sd      x17, 136(sp)
    sd      x18, 144(sp)
    sd      x19, 152(sp)
    sd      x20, 160(sp)
    sd      x21, 168(sp)
    sd      x22, 176(sp)
    sd      x23, 184(sp)
    sd      x24, 192(sp)
    sd      x25, 200(sp)
    sd      x26, 208(sp)
    sd      x27, 216(sp)
    sd      x28, 224(sp)
    sd      x29, 232(sp)
    sd      x30, 240(sp)
    sd      x31, 248(sp)
    sd      zero, 0(sp)
    addi    t0, sp, 272
    sd      t0, 16(sp)
    csrr    t0, sepc
    sd      t0, 256(sp)
    csrr    t0, scause
    li      t1, 1
    slli    t1, t1, 63
    addi    t1, t1, 1               // the supervisor software interrupt
    bne     t0, t1, 7f
    mv      a0, sp
    csrr    a1, sscratch
    call    guest_debug_stop_interrupt
6:  ld      t0, 256(sp)
    csrw    sepc, t0
    ld      x3, 24(sp)
    ld      x4, 32(sp)
    ld      x5, 40(sp)
    ld      x6, 48(sp)
    ld      x7, 56(sp)
    ld      x8, 64(sp)
    ld      x9, 72(sp)
    ld      x10, 80(sp)
    ld      x11, 88(sp)
    ld      x12, 96(sp)
    ld      x13, 104(sp)
    ld      x14, 112(sp)
    ld      x15, 120(sp)
    ld      x16, 128(sp)
    ld      x17, 136(sp)
    ld      x18, 144(sp)
    ld      x19, 152(sp)
    ld      x20, 160(sp)
    ld      x21, 168(sp)
    ld      x22, 176(sp)
    ld      x23, 184(sp)
    ld      x24, 192(sp)
    ld      x25, 200(sp)
    ld      x26, 208(sp)
    ld      x27, 216(sp)
    ld      x28, 224(sp)
    ld      x29, 232(sp)
    ld      x30, 240(sp)
    ld      x31, 248(sp)
    ld      x1, 8(sp)
    addi    sp, sp, 272
    sret
    // A break instruction may be the debugger's.
7:  li      t1, 3
    bne     t0, t1, 9f
    mv      a0, sp
    csrr    a1, sscratch
    li      a2, 3
    call    guest_debug_break_trap
    bnez    a0, 6b
    // Anything else is a fault of the case: report it like the boot vector.
9:  li      a0, 0
    csrr    a1, scause
    csrr    a2, sepc
    csrr    a3, stval
    andi    sp, sp, -16
    call    guest_trap
8:  wfi
    j       8b

    .balign 4
    .global guest_debug_spin
    .type   guest_debug_spin, %function
guest_debug_spin:
    csrr    t3, stvec
    csrr    t4, sie
    csrw    sscratch, a3
    la      t0, guest_debug_trap
    csrw    stvec, t0
    li      t0, 2
    csrs    sie, t0
    csrs    sstatus, t0
1:  ld      t1, 0(a0)
    add     t1, t1, a2
    .global guest_debug_spin_site
guest_debug_spin_site:
    sd      t1, 0(a0)
    .global guest_debug_spin_next
guest_debug_spin_next:
    lw      t2, 0(a1)
    beqz    t2, 1b
    li      t0, 2
    csrc    sstatus, t0
    csrw    sie, t4
    csrw    stvec, t3
    ret
    .size   guest_debug_spin, . - guest_debug_spin

    .balign 4
    .global guest_debug_capture
    .type   guest_debug_capture, %function
guest_debug_capture:
    sd      zero, 0(a0)
    sd      x1, 8(a0)
    sd      x2, 16(a0)
    sd      x3, 24(a0)
    sd      x4, 32(a0)
    sd      x5, 40(a0)
    sd      x6, 48(a0)
    sd      x7, 56(a0)
    sd      x8, 64(a0)
    sd      x9, 72(a0)
    sd      x10, 80(a0)
    sd      x11, 88(a0)
    sd      x12, 96(a0)
    sd      x13, 104(a0)
    sd      x14, 112(a0)
    sd      x15, 120(a0)
    sd      x16, 128(a0)
    sd      x17, 136(a0)
    sd      x18, 144(a0)
    sd      x19, 152(a0)
    sd      x20, 160(a0)
    sd      x21, 168(a0)
    sd      x22, 176(a0)
    sd      x23, 184(a0)
    sd      x24, 192(a0)
    sd      x25, 200(a0)
    sd      x26, 208(a0)
    sd      x27, 216(a0)
    sd      x28, 224(a0)
    sd      x29, 232(a0)
    sd      x30, 240(a0)
    sd      x31, 248(a0)
    sd      ra, 256(a0)
    ret
    .size   guest_debug_capture, . - guest_debug_capture

    .balign 4
    .global guest_debug_code_changed
    .type   guest_debug_code_changed, %function
guest_debug_code_changed:
    fence.i
    ret
    .size   guest_debug_code_changed, . - guest_debug_code_changed
#elif defined(__x86_64__)
    .section .text.debugstop, "ax"
    .code64
    // The processor pushed SS, RSP, RFLAGS, CS and RIP on a stack it aligned
    // first; 184 more bytes hold the frame and keep the call aligned. The
    // non-maskable interrupt also arrives while a processor runs compiled
    // code in its trap entry, so the vector state is kept around the call.
    .macro  guest_debug_enter function, cause
    subq    $184, %rsp
    movq    %rax, 0(%rsp)
    movq    %rbx, 8(%rsp)
    movq    %rcx, 16(%rsp)
    movq    %rdx, 24(%rsp)
    movq    %rsi, 32(%rsp)
    movq    %rdi, 40(%rsp)
    movq    %rbp, 48(%rsp)
    movq    %r8, 64(%rsp)
    movq    %r9, 72(%rsp)
    movq    %r10, 80(%rsp)
    movq    %r11, 88(%rsp)
    movq    %r12, 96(%rsp)
    movq    %r13, 104(%rsp)
    movq    %r14, 112(%rsp)
    movq    %r15, 120(%rsp)
    movq    208(%rsp), %rax
    movq    %rax, 56(%rsp)
    movq    184(%rsp), %rax
    movq    %rax, 128(%rsp)
    movq    200(%rsp), %rax
    movl    %eax, 136(%rsp)
    movq    192(%rsp), %rax
    movl    %eax, 140(%rsp)
    movq    216(%rsp), %rax
    movl    %eax, 144(%rsp)
    xorl    %eax, %eax
    movw    %ds, %ax
    movl    %eax, 148(%rsp)
    movw    %es, %ax
    movl    %eax, 152(%rsp)
    movw    %fs, %ax
    movl    %eax, 156(%rsp)
    movw    %gs, %ax
    movl    %eax, 160(%rsp)
    movq    %rsp, %rdi
    xorl    %esi, %esi
    movl    $\cause, %edx
    subq    $512, %rsp
    fxsave64 (%rsp)
    cld
    call    \function
    fxrstor64 (%rsp)
    addq    $512, %rsp
    .endm

    .macro  guest_debug_leave
    movq    128(%rsp), %rax
    movq    %rax, 184(%rsp)
    movl    136(%rsp), %eax
    movq    %rax, 200(%rsp)
    movq    56(%rsp), %rax
    movq    %rax, 208(%rsp)
    movq    0(%rsp), %rax
    movq    8(%rsp), %rbx
    movq    16(%rsp), %rcx
    movq    24(%rsp), %rdx
    movq    32(%rsp), %rsi
    movq    40(%rsp), %rdi
    movq    48(%rsp), %rbp
    movq    64(%rsp), %r8
    movq    72(%rsp), %r9
    movq    80(%rsp), %r10
    movq    88(%rsp), %r11
    movq    96(%rsp), %r12
    movq    104(%rsp), %r13
    movq    112(%rsp), %r14
    movq    120(%rsp), %r15
    addq    $184, %rsp
    iretq
    .endm

    .balign 16
    .global guest_debug_nmi
guest_debug_nmi:
    guest_debug_enter guest_debug_stop_interrupt, 2
    guest_debug_leave

    // Vector 1, after a stepped instruction, and vector 3, a break
    // instruction: neither pushes an error code.
    .macro  guest_debug_trap_entry name, vector
    .balign 16
    .global \name
\name:
    guest_debug_enter guest_debug_break_trap, \vector
    testq   %rax, %rax
    jz      9f
    guest_debug_leave
9:  movl    $\vector, %edi
    xorl    %esi, %esi
    movq    128(%rsp), %rdx
    movq    %rdx, %rcx
    movq    %cr2, %r8
    call    guest_trap_x64
8:  hlt
    jmp     8b
    .endm

    guest_debug_trap_entry guest_debug_step_trap, 1
    guest_debug_trap_entry guest_debug_break_instruction, 3

    .balign 16
    .global guest_debug_spin
    .type   guest_debug_spin, @function
guest_debug_spin:
1:  movq    (%rdi), %rax
    addq    %rdx, %rax
    .global guest_debug_spin_site
guest_debug_spin_site:
    movq    %rax, (%rdi)
    .global guest_debug_spin_next
guest_debug_spin_next:
    movl    (%rsi), %ecx
    testl   %ecx, %ecx
    jz      1b
    ret
    .size   guest_debug_spin, . - guest_debug_spin

    .balign 16
    .global guest_debug_capture
    .type   guest_debug_capture, @function
guest_debug_capture:
    movq    %rax, 0(%rdi)
    movq    %rbx, 8(%rdi)
    movq    %rcx, 16(%rdi)
    movq    %rdx, 24(%rdi)
    movq    %rsi, 32(%rdi)
    movq    %rdi, 40(%rdi)
    movq    %rbp, 48(%rdi)
    movq    %r8, 64(%rdi)
    movq    %r9, 72(%rdi)
    movq    %r10, 80(%rdi)
    movq    %r11, 88(%rdi)
    movq    %r12, 96(%rdi)
    movq    %r13, 104(%rdi)
    movq    %r14, 112(%rdi)
    movq    %r15, 120(%rdi)
    leaq    8(%rsp), %rax
    movq    %rax, 56(%rdi)
    movq    (%rsp), %rax
    movq    %rax, 128(%rdi)
    pushfq
    popq    %rax
    movl    %eax, 136(%rdi)
    xorl    %eax, %eax
    movw    %cs, %ax
    movl    %eax, 140(%rdi)
    movw    %ss, %ax
    movl    %eax, 144(%rdi)
    movw    %ds, %ax
    movl    %eax, 148(%rdi)
    movw    %es, %ax
    movl    %eax, 152(%rdi)
    movw    %fs, %ax
    movl    %eax, 156(%rdi)
    movw    %gs, %ax
    movl    %eax, 160(%rdi)
    movq    0(%rdi), %rax
    ret
    .size   guest_debug_capture, . - guest_debug_capture

    // A processor that executes a store to code sees it at once.
    .balign 16
    .global guest_debug_code_changed
    .type   guest_debug_code_changed, @function
guest_debug_code_changed:
    ret
    .size   guest_debug_code_changed, . - guest_debug_code_changed
#endif

    // Eight bytes a debugger reads and writes by name.
    .section .data
    .balign 8
    .global guest_debug_cell
#if defined(__x86_64__)
    .type   guest_debug_cell, @object
#else
    .type   guest_debug_cell, %object
#endif
guest_debug_cell:
    .quad   0
    .size   guest_debug_cell, 8
