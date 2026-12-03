/* Functions with known frames for tests/check-stack-depth.sh. DEEP_FRAME
 * sizes the frame of `deep`; every other frame is fixed.
 */
.text
.globl _start
.type _start, %function
_start:                           /* 16 + max(leaf 32, middle 48 + deep) */
    stp x29, x30, [sp, #-16]!
    bl leaf
    bl middle
    ldp x29, x30, [sp], #16
    ret

.type leaf, %function
leaf:                             /* 32 */
    sub sp, sp, #32
    str x0, [sp, #8]
    add sp, sp, #32
    ret

.type middle, %function
middle:                           /* 48, tail-calls deep after releasing it */
    str x30, [sp, #-48]!
    stp d8, d9, [sp, #16]
    ldr x30, [sp], #48
    b deep

.balign 8
literal:                          /* data in text must not be decoded */
    .quad 0x94000000d10fffff

.type deep, %function
#ifdef ALIAS
deep_alias:                       /* a second name for the same function */
#endif
deep:
    sub sp, sp, #(DEEP_FRAME >> 12), lsl #12
    sub sp, sp, #(DEEP_FRAME & 0xfff)
#ifdef RECURSE
    bl deep
#endif
#ifdef CYCLE
    bl middle                     /* middle tail-calls deep: a call cycle */
#endif
#ifdef INDIRECT
    blr x9
#endif
    add sp, sp, #(DEEP_FRAME & 0xfff)
    add sp, sp, #(DEEP_FRAME >> 12), lsl #12
    ret

#ifdef TABLE
/* A compiler-shaped jump table: three cases, the index compared first. */
#ifndef TABLE_LAST
#define TABLE_LAST 2
#endif
.type switcher, %function
switcher:
#ifdef TABLE_WIDE_COMPARE
    cmp w0, #2                    /* bounds only the low word of x0 */
#else
    cmp x0, #2
#endif
#ifdef TABLE_UNGUARDED
    nop
#else
    b.hi 9f
#endif
4:  adr x9, switch_table
    adr x10, 1f
    mov w1, #1
    ldrb w11, [x9, x0]
    add x10, x10, x11, lsl #2
    br x10
1:  ret
2:  ret
3:  ret
9:  ret

.type after_switcher, %function
after_switcher:                   /* entry 4 of the table would land here */
#ifdef TABLE_LANDING
    b 4b                          /* reaches the table with no index compared */
#endif
    ret

#ifdef TABLE_WRITABLE
.section .data, "aw"              /* the kernel could rewrite the table */
#else
.section .rodata, "a"
#endif
switch_table:
    .byte 0, 1, TABLE_LAST
.text
#endif
