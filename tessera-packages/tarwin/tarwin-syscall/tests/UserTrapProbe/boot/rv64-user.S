/* Process half of the rv64 user-trap probe: the image header the kernel
 * reads, LibTessera's system-call stub, and one stub outside LibTessera.
 */
.section .text.start,"ax",@progbits
.globl user_start
user_start:
    j user_main                     /* a0 = first handle name */
    .balign 8
    .quad library_code_begin        /* +8  */
    .quad library_code_end          /* +16 */
user_verdict:
    .quad 0                         /* +24: written by user_report */

.section .text.library,"ax",@progbits
/* uint64_t library_call(number, const uint64_t in[8], uint64_t out[4])
 * Issues the call with every register that carries neither an argument nor
 * a result holding a known value, and returns how many of them changed.
 */
.balign 4
.globl library_call
library_call:
    addi sp, sp, -272
    sd x8, 0(sp)
    sd x9, 8(sp)
    sd x18, 16(sp)
    sd x19, 24(sp)
    sd x20, 32(sp)
    sd x21, 40(sp)
    sd x22, 48(sp)
    sd x23, 56(sp)
    sd x24, 64(sp)
    sd x25, 72(sp)
    sd x26, 80(sp)
    sd x27, 88(sp)
    sd ra, 96(sp)
    sd a2, 104(sp)                  /* out */
    sd a0, 112(sp)                  /* number */
    sd a1, 120(sp)                  /* in */
    sd gp, 136(sp)
    sd tp, 144(sp)
    fsd f8, 152(sp)
    fsd f9, 160(sp)
    fsd f18, 168(sp)
    fsd f19, 176(sp)
    fsd f20, 184(sp)
    fsd f21, 192(sp)
    fsd f22, 200(sp)
    fsd f23, 208(sp)
    fsd f24, 216(sp)
    fsd f25, 224(sp)
    fsd f26, 232(sp)
    fsd f27, 240(sp)
    sd sp, 248(sp)
    mv a7, a0
    /* Known values: ra, t0..t6 and s0..s11 hold their index under a marker;
     * f0..f31 hold the same marker with their index. */
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    li t0, 0x5a5a0100 + \n
    fmv.d.x f\n, t0
    .endr
    mv t0, a1
    ld a0, 0(t0)
    ld a1, 8(t0)
    ld a2, 16(t0)
    ld a3, 24(t0)
    ld a4, 32(t0)
    ld a5, 40(t0)
    ld a6, 48(t0)
    .irp n, 1, 5, 6, 7, 8, 9, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    li x\n, 0x5a5a0000 + \n
    .endr
    ecall
    /* Store the four results; a1..a3 are scratch from here on and a0
     * counts the registers that changed. */
    sd a0, 128(sp)
    ld a0, 104(sp)
    sd a1, 8(a0)
    sd a2, 16(a0)
    sd a3, 24(a0)
    ld a1, 128(sp)
    sd a1, 0(a0)
    li a0, 0
    ld a1, 248(sp)
    beq a1, sp, 1f
    addi a0, a0, 1
1:  ld a1, 112(sp)
    beq a1, a7, 1f
    addi a0, a0, 1
1:  ld a1, 136(sp)
    beq a1, gp, 1f
    addi a0, a0, 1
1:  ld a1, 144(sp)
    beq a1, tp, 1f
    addi a0, a0, 1
1:  ld a2, 120(sp)
    ld a1, 32(a2)
    beq a1, a4, 1f
    addi a0, a0, 1
1:  ld a1, 40(a2)
    beq a1, a5, 1f
    addi a0, a0, 1
1:  ld a1, 48(a2)
    beq a1, a6, 1f
    addi a0, a0, 1
1:
    .irp n, 1, 5, 6, 7, 8, 9, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    li a1, 0x5a5a0000 + \n
    beq a1, x\n, 1f
    addi a0, a0, 1
1:
    .endr
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    li a1, 0x5a5a0100 + \n
    fmv.x.d a2, f\n
    beq a1, a2, 1f
    addi a0, a0, 1
1:
    .endr
    ld x8, 0(sp)
    ld x9, 8(sp)
    ld x18, 16(sp)
    ld x19, 24(sp)
    ld x20, 32(sp)
    ld x21, 40(sp)
    ld x22, 48(sp)
    ld x23, 56(sp)
    ld x24, 64(sp)
    ld x25, 72(sp)
    ld x26, 80(sp)
    ld x27, 88(sp)
    fld f8, 152(sp)
    fld f9, 160(sp)
    fld f18, 168(sp)
    fld f19, 176(sp)
    fld f20, 184(sp)
    fld f21, 192(sp)
    fld f22, 200(sp)
    fld f23, 208(sp)
    fld f24, 216(sp)
    fld f25, 224(sp)
    fld f26, 232(sp)
    fld f27, 240(sp)
    ld ra, 96(sp)
    addi sp, sp, 272
    ret

.section .text,"ax",@progbits
/* The same instruction outside LibTessera's code. It does not return. */
.balign 4
.globl outside_call
outside_call:
    mv a7, a0
    mv a0, a1
    ecall
1:  j 1b

/* void user_report(uint64_t verdict) */
.globl user_report
user_report:
    la t0, user_verdict
    sd a0, 0(t0)
    ret

.globl memset
memset:
    mv t0, a0
1:  beqz a2, 2f
    sb a1, 0(t0)
    addi t0, t0, 1
    addi a2, a2, -1
    j 1b
2:  ret
.globl memcpy
.globl memmove
memcpy:
memmove:
    bgtu a0, a1, 3f
    mv t0, a0
1:  beqz a2, 2f
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a1, a1, 1
    addi t0, t0, 1
    addi a2, a2, -1
    j 1b
2:  ret
3:  beqz a2, 2b
    addi a2, a2, -1
    add t0, a1, a2
    lbu t1, 0(t0)
    add t0, a0, a2
    sb t1, 0(t0)
    j 3b
