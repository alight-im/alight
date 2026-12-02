// Freestanding Microsoft AArch64 stack probe used by Windows-target UEFI codegen.
// x15 is the allocation size in 16-byte units. x16/x17 are volatile probe scratch.
// The routine touches each protected page downward without changing sp.
    .text
    .p2align 2
    .globl __chkstk
__chkstk:
    lsl x16, x15, #4
    mov x17, sp
1:
    sub x17, x17, #4096
    subs x16, x16, #4096
    ldr xzr, [x17]
    b.gt 1b
    ret
