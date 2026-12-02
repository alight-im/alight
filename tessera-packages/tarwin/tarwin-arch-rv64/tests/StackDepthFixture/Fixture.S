/* Functions with known frames for tests/check-stack-depth.sh. DEEP_FRAME
 * sizes the frame of `deep`; every other frame is fixed. Compressed and
 * 32-bit encodings are both present.
 */
.text
.globl _start
.type _start, @function
_start:                           /* 16 + max(leaf 32, middle 48 + deep) */
    addi sp, sp, -16
    sd ra, 8(sp)
    call leaf
    jal ra, middle
    ld ra, 8(sp)
    addi sp, sp, 16
    ret

.type leaf, @function
leaf:                             /* 32 */
    c.addi16sp sp, -32
    sd a0, 8(sp)
    c.addi16sp sp, 32
    ret

.type middle, @function
middle:                           /* 48, tail-calls deep after releasing it */
    .option push
    .option norvc
    addi sp, sp, -48
    .option pop
    fsd fs0, 16(sp)
    sd ra, 40(sp)
    ld ra, 40(sp)
    addi sp, sp, 48
    tail deep

.balign 8
.type literal, @object
literal:                          /* data in text must not be decoded */
    .quad 0x000080e7f0010113

.type deep, @function
deep:
    li t0, DEEP_FRAME
    sub t1, sp, t0                /* a register other than sp: not a frame */
    addi sp, sp, -(DEEP_FRAME / 16)
    .rept 15
    addi sp, sp, -(DEEP_FRAME / 16)
    .endr
#ifdef RECURSE
    call deep
#endif
#ifdef INDIRECT
    jalr ra, 0(t2)
#endif
    .rept 16
    addi sp, sp, DEEP_FRAME / 16
    .endr
    ret
