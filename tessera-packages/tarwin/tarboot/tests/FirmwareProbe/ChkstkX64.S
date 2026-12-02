// Freestanding Microsoft x64 stack probe used by Windows-target UEFI codegen.
// rax is the byte count; like the compiler-runtime contract, this preserves rax
// and does not move rsp. rcx is probe scratch.
    .text
    .balign 4
    .globl __chkstk
__chkstk:
    push %rcx
    push %rax
    cmp $0x1000, %rax
    lea 24(%rsp), %rcx
    jb 1f
2:
    sub $0x1000, %rcx
    test %rcx, (%rcx)
    sub $0x1000, %rax
    cmp $0x1000, %rax
    ja 2b
1:
    sub %rax, %rcx
    test %rcx, (%rcx)
    pop %rax
    pop %rcx
    ret
