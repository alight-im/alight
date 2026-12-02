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
deep:
    sub sp, sp, #(DEEP_FRAME >> 12), lsl #12
    sub sp, sp, #(DEEP_FRAME & 0xfff)
#ifdef RECURSE
    bl deep
#endif
#ifdef INDIRECT
    blr x9
#endif
    add sp, sp, #(DEEP_FRAME & 0xfff)
    add sp, sp, #(DEEP_FRAME >> 12), lsl #12
    ret
