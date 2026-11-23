// Stack-depth fixture: a compiler-shaped jump table (Tarwin section 8.3).
// `dispatch` jumps through a table of four offsets, guarded by an unsigned
// bound on the index. The check must prove the jump stays in `dispatch`
// from the image alone, and refuse each variant that breaks the proof:
//
//   -DWRITABLE   the table lies in writable memory
//   -DESCAPES    one entry leads into another function
//   -DBYPASS     a branch lands between the guard and the jump
//   -DSIGNED     the guard is a signed comparison
//   -DSHORT      the guard admits one more index than the table was built for
//                (the entry after the table leads out of the function)

    .option norvc
    .text
    .globl _start
    .type _start, @function
_start:
    addi    sp, sp, -16
    sd      ra, 8(sp)
    jal     ra, dispatch
    ld      ra, 8(sp)
    addi    sp, sp, 16
    ret

    .type dispatch, @function
dispatch:
    addi    sp, sp, -48
#ifdef BYPASS
    bnez    a1, 2f
#endif
#ifdef SHORT
    li      a2, 4
#else
    li      a2, 3
#endif
#ifdef SIGNED
    blt     a2, a0, 9f
#else
    bltu    a2, a0, 9f
#endif
    slli    a0, a0, 2
2:  lla     a2, table
    add     a0, a0, a2
    lw      a0, 0(a0)
    add     t2, a2, a0
    jr      t2
5:  li      a0, 10
    j       9f
6:  li      a0, 11
    j       9f
7:  li      a0, 12
    j       9f
8:  li      a0, 13
9:  addi    sp, sp, 48
    ret

    .type other, @function
other:
    addi    sp, sp, -32
    addi    sp, sp, 32
    ret

#ifdef WRITABLE
    .data
#else
    .section .rodata, "a"
#endif
    .balign 4
table:
    .word   5b - table
    .word   6b - table
    .word   7b - table
#ifdef ESCAPES
    .word   other - table
#else
    .word   8b - table
#endif
    // What follows the table in memory: an index one past the end reads it.
    .word   other - table
