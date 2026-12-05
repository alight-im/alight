/* Bare-metal QEMU execution probe for the exact x64 machine-context primitive.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * supplies only the boot machine state a composition owns — flat segmentation,
 * long-mode translation and the baseline XCR0 — then performs the same exact
 * two-context ping-pong as the host probe. The measured object is Entry.S's
 * real context initialization, thread entry, integer callee-state save,
 * XSAVE/XRSTOR transition, stack continuation and repeated machine-context
 * switch. No privileged entry path is replaced with a model.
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

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

.section .text.entry,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld
    lgdt gdtr
    movl $host_l4, %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x40620, %eax            /* PAE, OSFXSR, OSXMMEXCPT and OSXSAVE */
    movl %eax, %cr4
    xorl %ecx, %ecx               /* XCR0: x87, SSE and AVX state */
    movl $7, %eax
    xorl %edx, %edx
    xsetbv
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x901, %eax              /* SCE, LME and NXE */
    wrmsr
    movl %cr0, %eax
    andl $~4, %eax                /* EM clear */
    orl $0x80010023, %eax         /* PE, MP, NE, WP and PG */
    movl %eax, %cr0
    ljmp $8, $long_entry

.code64
.balign 16
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    lea harness_stack_top(%rip), %rsp
    xor %ebp, %ebp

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

    lea pass_message(%rip), %rsi
    call write_serial
    mov $0x10, %eax                 /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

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
    lea mismatch_message(%rip), %rsi
    call write_serial
    mov $0x11, %eax                 /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail_harness:
    lea harness_message(%rip), %rsi
    call write_serial
    mov $0x11, %eax                 /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* rsi names a NUL-terminated harness message. COM1 is polling-only here. */
write_serial:
    mov $0x3fd, %dx
1:  in (%dx), %al
    test $0x20, %al
    jz 1b
    lodsb
    test %al, %al
    jz 2f
    mov $0x3f8, %dx
    out %al, (%dx)
    jmp write_serial
2:  ret

/* Composition-owned symbols referenced by the complete privileged object.
   Thread exit is unreachable because this probe switches away permanently;
   every such path is still a harness fault if reached. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    jmp fail_harness
.globl tarwin_kernel_thread_exit
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail_harness
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    jmp fail_harness

.section .rodata,"a",@progbits
.balign 8
seed_xmm: .quad 0x0000000013572468
replacement_xmm: .quad 0x0000000024681357
pass_message: .asciz "X64-CONTEXT-SWITCH-EXACT\n"
mismatch_message: .asciz "X64-CONTEXT-SWITCH-MISMATCH\n"
harness_message: .asciz "X64-CONTEXT-SWITCH-HARNESS-FAILED\n"

.section .data,"aw",@progbits
.balign 8
gdt:
    .quad 0
    .quad 0x00af9a000000ffff      /* 0x08: flat 64-bit kernel code */
    .quad 0x00cf92000000ffff      /* 0x10: flat kernel data */
gdtr:
    .word 23
    .long gdt

.balign 4096
host_l4:
    .quad host_l3 + 0x3
    .zero 4096 - 8
.balign 4096
host_l3:
    .quad host_l2 + 0x3
    .zero 4096 - 8
.balign 4096
host_l2:
    /* Identity-map the first 16 MiB with writable 2 MiB pages. */
    .quad 0x0000000000000083
    .quad 0x0000000000200083
    .quad 0x0000000000400083
    .quad 0x0000000000600083
    .quad 0x0000000000800083
    .quad 0x0000000000a00083
    .quad 0x0000000000c00083
    .quad 0x0000000000e00083
    .zero 4096 - 8 * 8

.section .bss,"aw",@nobits
.balign 16
    .zero 8192
harness_stack_top:

.balign 64
context_a: .zero CONTEXT_SIZE
.balign 64
context_b: .zero CONTEXT_SIZE
.balign 16
stack_b: .zero STACK_SIZE
stack_b_top:
.balign 8
phase: .zero 4
