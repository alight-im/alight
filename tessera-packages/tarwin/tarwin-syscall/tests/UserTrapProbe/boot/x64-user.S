/* Process half of the x64 user-trap probe: the image header the kernel
 * reads, LibTessera's system-call stub, and one stub outside LibTessera.
 */
.section .text.start,"ax",@progbits
.globl user_start
user_start:
    jmp user_main                 /* rdi = first handle name */
    .balign 8
    .quad library_code_begin      /* +8  */
    .quad library_code_end        /* +16 */
user_verdict:
    .quad 0                       /* +24: written by user_report */

.macro expect_equal a, b
    cmp \a, \b
    je 1f
    inc %rax
1:
.endm

.section .text.library,"ax",@progbits
/* uint64_t library_call(number, const uint64_t in[8], uint64_t out[4])
 * Issues the call with every register that carries neither an argument nor
 * a result holding a known value, and returns how many of them changed.
 * SYSCALL itself overwrites rcx and r11, which therefore carry nothing.
 */
.balign 16
.globl library_call
library_call:
    push %rbx
    push %rbp
    push %r12
    push %r13
    push %r14
    push %r15
    sub $40, %rsp
    mov %rdx, 0(%rsp)             /* out */
    mov %rsi, 16(%rsp)            /* in */
    mov %rsp, 24(%rsp)
    mov %rdi, %rax
    mov %rsi, %rcx
    /* Known values: the callee-saved registers hold a marker with their
     * index; xmm0..xmm15 hold another in their low half, zero above. */
    mov $0x5a5a0100, %r11d
    movq %r11, %xmm0
    mov $0x5a5a0101, %r11d
    movq %r11, %xmm1
    mov $0x5a5a0102, %r11d
    movq %r11, %xmm2
    mov $0x5a5a0103, %r11d
    movq %r11, %xmm3
    mov $0x5a5a0104, %r11d
    movq %r11, %xmm4
    mov $0x5a5a0105, %r11d
    movq %r11, %xmm5
    mov $0x5a5a0106, %r11d
    movq %r11, %xmm6
    mov $0x5a5a0107, %r11d
    movq %r11, %xmm7
    mov $0x5a5a0108, %r11d
    movq %r11, %xmm8
    mov $0x5a5a0109, %r11d
    movq %r11, %xmm9
    mov $0x5a5a010a, %r11d
    movq %r11, %xmm10
    mov $0x5a5a010b, %r11d
    movq %r11, %xmm11
    mov $0x5a5a010c, %r11d
    movq %r11, %xmm12
    mov $0x5a5a010d, %r11d
    movq %r11, %xmm13
    mov $0x5a5a010e, %r11d
    movq %r11, %xmm14
    mov $0x5a5a010f, %r11d
    movq %r11, %xmm15
    mov $0x5a5a0000, %ebx
    mov $0x5a5a0001, %ebp
    mov $0x5a5a0002, %r12d
    mov $0x5a5a0003, %r13d
    mov $0x5a5a0004, %r14d
    mov $0x5a5a0005, %r15d
    mov 0(%rcx), %rdi
    mov 8(%rcx), %rsi
    mov 16(%rcx), %rdx
    mov 24(%rcx), %r10
    mov 32(%rcx), %r8
    mov 40(%rcx), %r9
    syscall
    /* Store the four results; rcx, rdx, rsi, rdi and r11 are scratch from
     * here on and rax counts the registers that changed. */
    mov %rax, 32(%rsp)
    mov 0(%rsp), %rax
    mov %rdx, 8(%rax)
    mov %rsi, 16(%rax)
    mov %rdi, 24(%rax)
    mov 32(%rsp), %rdx
    mov %rdx, 0(%rax)
    xor %eax, %eax
    expect_equal 24(%rsp), %rsp
    mov 16(%rsp), %rsi
    expect_equal 24(%rsi), %r10
    expect_equal 32(%rsi), %r8
    expect_equal 40(%rsi), %r9
    mov $0x5a5a0000, %edx
    expect_equal %rdx, %rbx
    mov $0x5a5a0001, %edx
    expect_equal %rdx, %rbp
    mov $0x5a5a0002, %edx
    expect_equal %rdx, %r12
    mov $0x5a5a0003, %edx
    expect_equal %rdx, %r13
    mov $0x5a5a0004, %edx
    expect_equal %rdx, %r14
    mov $0x5a5a0005, %edx
    expect_equal %rdx, %r15
    mov $0x5a5a0100, %edx
    movq %xmm0, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm0
    movq %xmm0, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a0101, %edx
    movq %xmm1, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm1
    movq %xmm1, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a0102, %edx
    movq %xmm2, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm2
    movq %xmm2, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a0103, %edx
    movq %xmm3, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm3
    movq %xmm3, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a0104, %edx
    movq %xmm4, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm4
    movq %xmm4, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a0105, %edx
    movq %xmm5, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm5
    movq %xmm5, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a0106, %edx
    movq %xmm6, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm6
    movq %xmm6, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a0107, %edx
    movq %xmm7, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm7
    movq %xmm7, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a0108, %edx
    movq %xmm8, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm8
    movq %xmm8, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a0109, %edx
    movq %xmm9, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm9
    movq %xmm9, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a010a, %edx
    movq %xmm10, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm10
    movq %xmm10, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a010b, %edx
    movq %xmm11, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm11
    movq %xmm11, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a010c, %edx
    movq %xmm12, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm12
    movq %xmm12, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a010d, %edx
    movq %xmm13, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm13
    movq %xmm13, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a010e, %edx
    movq %xmm14, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm14
    movq %xmm14, %rcx
    expect_equal $0, %rcx
    mov $0x5a5a010f, %edx
    movq %xmm15, %rcx
    expect_equal %rdx, %rcx
    psrldq $8, %xmm15
    movq %xmm15, %rcx
    expect_equal $0, %rcx
    add $40, %rsp
    pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbp
    pop %rbx
    ret

.section .text,"ax",@progbits
/* The same instruction outside LibTessera's code. It does not return. */
.balign 16
.globl outside_call
outside_call:
    mov %rdi, %rax
    mov %rsi, %rdi
    syscall
1:  jmp 1b

/* void user_report(uint64_t verdict) */
.globl user_report
user_report:
    mov %rdi, user_verdict(%rip)
    ret

.globl memset
memset:
    mov %rdi, %r8
    mov %esi, %eax
    mov %rdx, %rcx
    rep stosb
    mov %r8, %rax
    ret
.globl memcpy
.globl memmove
memcpy:
memmove:
    mov %rdi, %rax
    mov %rdx, %rcx
    cmp %rsi, %rdi
    ja 1f
    rep movsb
    ret
1:  lea -1(%rsi, %rcx), %rsi
    lea -1(%rdi, %rcx), %rdi
    std
    rep movsb
    cld
    ret
