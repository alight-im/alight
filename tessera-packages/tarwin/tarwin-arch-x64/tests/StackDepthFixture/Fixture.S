/* Functions with known frames for tests/check-stack-depth.sh. DEEP_FRAME
 * sizes the locals of `deep`; every other frame is fixed. Each function
 * also owns the 8-byte return address its caller pushed.
 */
.text
.globl _start
.type _start, @function
_start:                           /* 8 + 8 + max(leaf 40, middle 56 + deep) */
    push %rbp
    call leaf
    call middle
    pop %rbp
    ret

.type leaf, @function
leaf:                             /* 8 + 32 */
    sub $32, %rsp
    mov %rax, 8(%rsp)
    lea 32(%rsp), %rsp
    ret

.type middle, @function
middle:                           /* 8 + 48, tail-calls deep after releasing it */
    push %rbx
    push %r12
    sub $32, %rsp
    movaps %xmm0, (%rsp)
    add $32, %rsp
    pop %r12
    pop %rbx
    jmp deep

.balign 8
.type literal, @object
literal:                          /* data in text must not be decoded */
    .quad 0xe8ec8148c3c3c3c3

.type deep, @function
deep:                             /* 8 + 8 + DEEP_FRAME, with a frame pointer */
    push %rbp
    mov %rsp, %rbp
    sub $DEEP_FRAME, %rsp
    lea -8(%rsp), %rax            /* a register other than rsp: not a frame */
#ifdef RECURSE
    call deep
#endif
#ifdef INDIRECT
    call *%r9
#endif
    leave
    ret

#ifdef JUMPTABLE
/* The compiler's position-independent table sequence, with one instruction
 * before the compare so the sequence is not entered at its guard. The table
 * entries are signed offsets from the table base, as LLVM emits them.
 */
.type tablejump, @function
tablejump:
    nop
#ifndef JUMPTABLE_UNGUARDED
    cmp $2, %rdi
    ja .Ltable_default
#endif
    lea .Ltable(%rip), %rax
    movslq (%rax,%rdi,4), %rcx
    add %rax, %rcx
    jmp *%rcx
.Ltable_zero:
    ret
.Ltable_one:
    ret
.Ltable_two:
    ret
.Ltable_default:
    ret

.section .rodata
.align 4
.Ltable:
    .long .Ltable_zero-.Ltable
    .long .Ltable_one-.Ltable
    .long .Ltable_two-.Ltable
.text
#endif
