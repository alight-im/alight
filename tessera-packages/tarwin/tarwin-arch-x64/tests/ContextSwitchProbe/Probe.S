/* Linux x64 execution probe for the exact machine-context primitive. The
 * ordinary switch uses only architectural user-visible state transitions when
 * CET is inactive: integer callee state, XSAVE state, stack and continuation.
 * RDSSP's seeded inactive value is part of the primitive under test. Linux
 * syscalls are used only for harness output and process exit.
 */

.equ CONTEXT_SIZE, 1152
.equ STACK_SIZE, 8192

/* The complete eager ordinary-vector file is sixteen architectural YMM
 * registers plus the x87/SSE control words. Storing and reloading every lane
 * in the harness is deliberate: the measured XSAVE transition must preserve
 * the whole file, not merely the low half of XMM0. */
.macro store_vector_file dst
    vmovdqu %ymm0, \dst+0(%rip)
    vmovdqu %ymm1, \dst+32(%rip)
    vmovdqu %ymm2, \dst+64(%rip)
    vmovdqu %ymm3, \dst+96(%rip)
    vmovdqu %ymm4, \dst+128(%rip)
    vmovdqu %ymm5, \dst+160(%rip)
    vmovdqu %ymm6, \dst+192(%rip)
    vmovdqu %ymm7, \dst+224(%rip)
    vmovdqu %ymm8, \dst+256(%rip)
    vmovdqu %ymm9, \dst+288(%rip)
    vmovdqu %ymm10, \dst+320(%rip)
    vmovdqu %ymm11, \dst+352(%rip)
    vmovdqu %ymm12, \dst+384(%rip)
    vmovdqu %ymm13, \dst+416(%rip)
    vmovdqu %ymm14, \dst+448(%rip)
    vmovdqu %ymm15, \dst+480(%rip)
.endm

.macro load_vector_file src
    vmovdqu \src+0(%rip), %ymm0
    vmovdqu \src+32(%rip), %ymm1
    vmovdqu \src+64(%rip), %ymm2
    vmovdqu \src+96(%rip), %ymm3
    vmovdqu \src+128(%rip), %ymm4
    vmovdqu \src+160(%rip), %ymm5
    vmovdqu \src+192(%rip), %ymm6
    vmovdqu \src+224(%rip), %ymm7
    vmovdqu \src+256(%rip), %ymm8
    vmovdqu \src+288(%rip), %ymm9
    vmovdqu \src+320(%rip), %ymm10
    vmovdqu \src+352(%rip), %ymm11
    vmovdqu \src+384(%rip), %ymm12
    vmovdqu \src+416(%rip), %ymm13
    vmovdqu \src+448(%rip), %ymm14
    vmovdqu \src+480(%rip), %ymm15
.endm

.macro seed_vector_state prefix
    load_vector_file \prefix\()_vector
    fldcw \prefix\()_fcw(%rip)
    ldmxcsr \prefix\()_mxcsr(%rip)
.endm

.macro validate_vector_state prefix
    store_vector_file actual_vector
    lea actual_vector(%rip), %rsi
    lea \prefix\()_vector(%rip), %rdi
    mov $64, %ecx
    call check_quadwords
    fnstcw actual_fcw(%rip)
    movzwl actual_fcw(%rip), %eax
    movzwl \prefix\()_fcw(%rip), %ecx
    cmp %ecx, %eax
    jne fail_mismatch
    stmxcsr actual_mxcsr(%rip)
    mov actual_mxcsr(%rip), %eax
    mov \prefix\()_mxcsr(%rip), %ecx
    cmp %ecx, %eax
    jne fail_mismatch
.endm

.macro validate_initial_vector_state
    store_vector_file actual_vector
    lea actual_vector(%rip), %rsi
    lea zero_vector(%rip), %rdi
    mov $64, %ecx
    call check_quadwords
    fnstcw actual_fcw(%rip)
    cmpw $0x37f, actual_fcw(%rip)
    jne fail_mismatch
    stmxcsr actual_mxcsr(%rip)
    cmpl $0x1f80, actual_mxcsr(%rip)
    jne fail_mismatch
.endm

/* Validate the callee-owned integer state and complete eager vector state
 * seeded by the first context before either of its continuations. */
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
    validate_vector_state seed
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

    seed_vector_state seed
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
    validate_initial_vector_state

    movl $2, phase(%rip)
    mov $0x77777777, %ebx
    mov $0x11111111, %ebp
    mov $0x22222222, %r12d
    mov $0x33333333, %r13d
    mov $0x44444444, %r14d
    mov $0x55555555, %r15d
    seed_vector_state replacement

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
    validate_vector_state replacement

    movl $4, phase(%rip)
    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    call tarwin_x64_context_switch
    jmp fail_mismatch              /* probe_thread is never resumed twice */

/* rsi names ecx qwords to compare against rdi. Only caller-owned integer
 * registers are scratch here; vector state remains live evidence. */
check_quadwords:
    mov (%rsi), %rax
    cmp (%rdi), %rax
    jne fail_mismatch
    add $8, %rsi
    add $8, %rdi
    dec %ecx
    jne check_quadwords
    ret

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
.balign 32
/* Every register carries the same nonzero pattern so omission of any one
 * architectural register is observable; the two contexts differ in every
 * lane. The upper two qwords are the AVX-only high lanes. */
seed_vector:
    .rept 16
    .quad 0x1357246801020304, 0x2468135705060708
    .quad 0x91a2b3c4090a0b0c, 0xa1b2c3d40d0e0f10
    .endr
replacement_vector:
    .rept 16
    .quad 0xcafe010213572468, 0xcafe030424681357
    .quad 0xcafe050691a2b3c4, 0xcafe0708a1b2c3d4
    .endr
zero_vector:
    .zero 512
.balign 4
seed_mxcsr: .long 0x7f80
replacement_mxcsr: .long 0x5f80
seed_fcw: .word 0x027f
replacement_fcw: .word 0x017f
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
.balign 32
actual_vector: .space 512
actual_mxcsr: .space 4
actual_fcw: .space 2
.balign 8
phase: .space 4

.section .note.GNU-stack,"",@progbits
