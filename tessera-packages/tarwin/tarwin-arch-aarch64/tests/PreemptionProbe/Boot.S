/*
 * Bare-metal harness for kernel preemption on Tarwin's aarch64 exception
 * path (Tarwin sections 8.3, 12.9 and 18), run on QEMU's virt machine at EL2
 * in the host regime (HCR_EL2.E2H and TGE), translation off.
 *
 * Probe.swift is the kernel here: it programs the GICv3 and the EL2 physical
 * timer through the package's Swift code, takes interrupts and system calls
 * through tarwin_aarch64_vectors and switches between three kernel threads
 * and one user thread from tarwin_aarch64_thread_work.  This file holds what
 * Swift cannot say: the reset code, the memory the threads run on, a loop
 * that notices any register an interruption failed to restore, and the user
 * program.  Semihosting is the harness exit path, not kernel functionality.
 */
.arch armv8.5-a

.equ STACK_BYTES, 32768
.equ CONTEXT_SLOT, 1024

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adrp x0, probe_stacks
    add x0, x0, :lo12:probe_stacks
    add x0, x0, #STACK_BYTES       /* thread 0 is the boot thread */
    mov sp, x0
    mov x29, xzr
    /* HCR_EL2 = E2H | TGE | RW: user exceptions and interrupts come to EL2. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    isb
    /* CPTR_EL2 in its E2H form: FPEN = 0b11.  Exception entry and the
     * context switch save the vector registers. */
    mov x0, #(3 << 20)
    msr cptr_el2, x0
    isb
    bl probe_main
    cbnz x0, probe_fail
    adrp x1, pass_message
    add x1, x1, :lo12:pass_message
    b report

/* void probe_fail(code): report "FAIL <code>" as two letters ('a' is 0),
 * the high and low four bits of the code, and stop. */
.balign 16
.globl probe_fail
probe_fail:
    msr daifset, #0xf
    adrp x1, fail_digits
    add x1, x1, :lo12:fail_digits
    and x2, x0, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #6]
    lsr x2, x0, #4
    and x2, x2, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #5]
report:
    mov x0, #4
    hlt #0xf000
    adrp x1, exit_block
    add x1, x1, :lo12:exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

.macro address_of name, symbol
.balign 16
.globl \name
\name:
    adrp x0, \symbol
    add x0, x0, :lo12:\symbol
    ret
.endm
address_of probe_vectors_address, tarwin_aarch64_vectors
address_of probe_percpu_address, probe_percpu
address_of probe_exception_stack_top, probe_exception_stack_end
address_of probe_words_address, probe_words
address_of probe_user_frame_address, probe_user_frame
address_of probe_user_code_address, probe_user_code
address_of probe_user_stack_top, probe_user_stack_end
address_of probe_worker_address, probe_worker
address_of probe_user_thread_address, probe_user_thread

/* uint64_t probe_thread_stack_top(index): top of thread `index`'s 32 KiB
 * kernel stack. */
.balign 16
.globl probe_thread_stack_top
probe_thread_stack_top:
    adrp x1, probe_stacks
    add x1, x1, :lo12:probe_stacks
    add x0, x0, #1
    add x0, x1, x0, lsl #15
    ret

/* uint64_t probe_context_address(index): thread `index`'s machine context. */
.balign 16
.globl probe_context_address
probe_context_address:
    adrp x1, probe_contexts
    add x1, x1, :lo12:probe_contexts
    add x0, x1, x0, lsl #10
    ret

/* uint64_t probe_shadow_stack_top(index): the address recorded as thread
 * `index`'s initial shadow-stack pointer.  QEMU's CPU has no FEAT_GCS, so
 * the word is carried and never dereferenced. */
.balign 16
.globl probe_shadow_stack_top
probe_shadow_stack_top:
    adrp x1, probe_shadow_stacks
    add x1, x1, :lo12:probe_shadow_stacks
    add x0, x0, #1
    add x0, x1, x0, lsl #8
    ret

/* void probe_kernel_trap(void): a synchronous exception from kernel code. */
.balign 16
.globl probe_kernel_trap
probe_kernel_trap:
    svc #0x55
    ret

/* uint64_t probe_stack_pointer(void) */
.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    mov x0, sp
    ret

/* Every register a loop below holds across an interruption: x3...x17 and
 * x19...x28 hold seed + their number, d0 and d31 hold the seed. */
.macro load_pattern
    .irp n, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28
    add x\n, x1, #\n
    .endr
    fmov d0, x1
    fmov d31, x1
.endm
.macro check_pattern temporary, mismatch
    .irp n, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28
    sub \temporary, x\n, #\n
    cmp \temporary, x1
    b.ne \mismatch
    .endr
    fmov \temporary, d0
    cmp \temporary, x1
    b.ne \mismatch
    fmov \temporary, d31
    cmp \temporary, x1
    b.ne \mismatch
.endm

/* uint64_t probe_register_soak(uint64_t *counter, seed, iterations): count
 * `iterations` in *counter, checking every held register each time.  Returns
 * 0, or 1 as soon as a register differs from what was loaded. */
.balign 16
.globl probe_register_soak
probe_register_soak:
    stp x29, x30, [sp, #-112]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    load_pattern
1:  ldr x30, [x0]
    add x30, x30, #1
    str x30, [x0]
    check_pattern x30, 9f
    subs x2, x2, #1
    b.ne 1b
    mov x0, #0
    b 8f
9:  mov x0, #1
8:  ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x23, x24, [sp, #48]
    ldp x25, x26, [sp, #64]
    ldp x27, x28, [sp, #80]
    ldp x29, x30, [sp], #112
    ret

/* The user program, entered at EL0 with x0 = counter, x1 = seed and
 * x2 = the number of system calls to make.  Between system calls it counts
 * 20000 in *counter, checking every held register each time.  System call 7
 * returns its argument plus one; 9 ends the program; 11 reports a register
 * that changed or a wrong result. */
.balign 16
.globl probe_user_code
probe_user_code:
    load_pattern
2:  mov x29, #20000
1:  ldr x30, [x0]
    add x30, x30, #1
    str x30, [x0]
    check_pattern x30, 9f
    subs x29, x29, #1
    b.ne 1b
    mov x30, x0
    mov x0, x2
    mov x8, #7
    svc #0
    sub x0, x0, #1
    cmp x0, x2
    b.ne 9f
    mov x0, x30
    add x8, x1, #8
    subs x2, x2, #1
    b.ne 2b
    mov x8, #9
    svc #0
    b .
9:  mov x8, #11
    svc #0
    b .

.section .rodata
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-PREEMPTION\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16384
probe_stacks: .skip 4 * STACK_BYTES
probe_exception_stack: .skip STACK_BYTES
probe_exception_stack_end:
probe_user_stack: .skip 16384
probe_user_stack_end:
probe_contexts: .skip 4 * CONTEXT_SLOT
probe_shadow_stacks: .skip 4 * 256
probe_user_frame: .skip 1024
probe_percpu: .skip 128
probe_words: .skip 8 * 8
