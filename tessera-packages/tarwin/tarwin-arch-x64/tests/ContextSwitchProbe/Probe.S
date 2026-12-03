/* Linux x64 execution probe for the exact machine-context primitive. The
 * ordinary switch uses only architectural user-visible state transitions when
 * CET is inactive: integer callee state, XSAVE state, stack and continuation.
 * RDSSP's seeded inactive value is part of the primitive under test. Linux
 * syscalls are used only for harness output and process exit.
 */

.equ CONTEXT_SIZE, 1152
.equ STACK_SIZE, 8192

/* Validate the callee-owned integer state and low XMM lane seeded by the
 * first context before either of its continuations. */
.macro validate_a_state
    cmp $0x11111111, %rbx
    jne fail_mismatch
    cmp $0x22222222, %rbp
    jne fail_mismatch
    cmp $0x33333333, %r12
    jne fail_mismatch
    cmp $0x44444444, %r13
    jne fail_mismatch
    cmp $0x55555555, %r14
    jne fail_mismatch
    cmp $0x66666666, %r15
    jne fail_mismatch
    movq %xmm0, %rax
    cmpq seed_xmm(%rip), %rax
    jne fail_mismatch
.endm

.section .text.probe,"ax",@progbits
.balign 16
.globl _start
_start:
    and $-16, %rsp

    /* Initialize the incoming context with this probe's entry function and
       exact argument. A zero token is the architectural non-CET handoff. */
    lea context_b(%rip), %rdi
    lea stack_b_top(%rip), %rsi
    lea probe_thread(%rip), %rdx
    mov $0x5f3759df, %ecx
    xor %r8d, %r8d
    call tarwin_x64_context_init
    cmp $1, %eax
    jne fail_harness

    movq seed_xmm(%rip), %xmm0
    mov $0x11111111, %ebx
    mov $0x22222222, %ebp
    mov $0x33333333, %r12d
    mov $0x44444444, %r13d
    mov $0x55555555, %r14d
    mov $0x66666666, %r15d

    lea context_a(%rip), %rdi
    lea context_b(%rip), %rsi
    call tarwin_x64_context_switch

    /* This continuation is reached only by the second exact primitive call
       in probe_thread. The first thread must have run, the outgoing integer
       state must return exactly, and XSAVE must restore the seeded vector. */
    cmpl $2, phase(%rip)
    jne fail_mismatch
    validate_a_state

    /* Resume B once. Its continuation must preserve B's independently seeded
       state and switch back a second time, proving this is a repeatable
       machine-context primitive rather than a one-way entry trampoline. */
    movl $3, phase(%rip)
    lea context_a(%rip), %rdi
    lea context_b(%rip), %rsi
    call tarwin_x64_context_switch

    cmpl $4, phase(%rip)
    jne fail_mismatch
    validate_a_state

    mov $1, %eax
    mov $1, %edi
    lea pass_message(%rip), %rsi
    mov $PASS_LEN, %edx
    syscall
    mov $60, %eax
    xor %edi, %edi
    syscall

/* First entry through tarwin_x64_thread_entry. The architecture primitive
 * passes the initialized argument in rdi, starts from initialized vector
 * state, and must be able to switch back while its callee registers differ. */
.balign 16
probe_thread:
    endbr64
    mov $0x5f3759df, %eax
    cmp %rax, %rdi
    jne fail_mismatch
    movq %xmm0, %rax
    test %rax, %rax
    jne fail_mismatch

    movl $2, phase(%rip)
    mov $0x77777777, %ebx
    mov $0x11111111, %ebp
    mov $0x22222222, %r12d
    mov $0x33333333, %r13d
    mov $0x44444444, %r14d
    mov $0x55555555, %r15d
    movq replacement_xmm(%rip), %xmm0

    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    call tarwin_x64_context_switch

    /* B resumes here after A's second switch. The state saved above must be
       exact even though it differs from A's state in every checked lane. */
    cmpl $3, phase(%rip)
    jne fail_mismatch
    cmp $0x77777777, %rbx
    jne fail_mismatch
    cmp $0x11111111, %rbp
    jne fail_mismatch
    cmp $0x22222222, %r12
    jne fail_mismatch
    cmp $0x33333333, %r13
    jne fail_mismatch
    cmp $0x44444444, %r14
    jne fail_mismatch
    cmp $0x55555555, %r15
    jne fail_mismatch
    movq %xmm0, %rax
    cmpq replacement_xmm(%rip), %rax
    jne fail_mismatch

    movl $4, phase(%rip)
    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    call tarwin_x64_context_switch
    jmp fail_mismatch              /* probe_thread is never resumed twice */

fail_mismatch:
    mov $1, %eax
    mov $1, %edi
    lea mismatch_message(%rip), %rsi
    mov $MISMATCH_LEN, %edx
    syscall
    mov $60, %eax
    mov $1, %edi
    syscall

fail_harness:
    mov $1, %eax
    mov $1, %edi
    lea harness_message(%rip), %rsi
    mov $HARNESS_LEN, %edx
    syscall
    mov $60, %eax
    mov $1, %edi
    syscall

/* Composition-owned symbols referenced by the complete privileged object.
   Thread exit is unreachable because this probe switches away permanently;
   every such path is still a harness fault if reached. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    ud2
.globl tarwin_kernel_thread_exit
/* No thread work is ever requested here. */
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    ud2
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    ud2

.section .rodata,"a",@progbits
.balign 8
seed_xmm: .quad 0x0000000013572468
replacement_xmm: .quad 0x0000000024681357
pass_message: .ascii "X64-CONTEXT-SWITCH-EXACT\n"
.equ PASS_LEN, .-pass_message
mismatch_message: .ascii "X64-CONTEXT-SWITCH-MISMATCH\n"
.equ MISMATCH_LEN, .-mismatch_message
harness_message: .ascii "X64-CONTEXT-SWITCH-HARNESS-FAILED\n"
.equ HARNESS_LEN, .-harness_message

.section .bss,"aw",@nobits
.balign 64
context_a: .space CONTEXT_SIZE
.balign 64
context_b: .space CONTEXT_SIZE
.balign 16
stack_b: .space STACK_SIZE
stack_b_top:
.balign 8
phase: .space 4

.section .note.GNU-stack,"",@progbits
