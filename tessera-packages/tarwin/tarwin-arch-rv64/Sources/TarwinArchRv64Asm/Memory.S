/*
 * Tarwin rv64 memory routines: memcpy, memmove, memset, memcmp, bcmp.
 *
 * Section 8.2 links only the Embedded Swift core library into the kernel.
 * That library, and the code the Swift compiler generates for copies,
 * initialisation and comparisons of large values, call these five C
 * symbols, so a freestanding kernel image has to define them.  They are
 * assembly because a compiler recognises a copy or fill loop written in
 * Swift and replaces it with a call to the very routine being defined
 * (decision AR-047).
 *
 * Rules every routine here keeps:
 *  - Leaf code: no stack use, no call, only a0-a2 and t0-t6 are written, so
 *    it is callable in any context (section 8.1 rule 3) and adds nothing to
 *    a stack-depth path (section 8.3).
 *  - Integer registers only (section 8.1 rule 2), base ISA instructions
 *    only: nothing depends on an extension being enabled yet.
 *  - Every access wider than a byte is at an address aligned to its size.
 *    A misaligned access may trap into firmware emulation or fault outright
 *    on rv64, and the boot path uses these routines before any handler
 *    exists.
 *  - Each entry is a landing pad (Zicfilp, section 25.2).
 *
 * The file is separate from Entry.S and is empty on a hosted build: a host
 * tool linking this package keeps its C library's routines.
 */
#if defined(__riscv) && (__riscv_xlen == 64) && !defined(__linux__) && !defined(__APPLE__) && !defined(_WIN32)
.option push
.option arch, +zicfilp
.option norvc

.section .text.tarwin_rv64_memory,"ax",@progbits

/* void *memmove(void *destination, const void *source, size_t count)
 * void *memcpy(void *destination, const void *source, size_t count)
 *
 * memcpy is memmove: the C contract leaves an overlapping memcpy undefined,
 * and the kernel prefers a defined result to one compare saved.
 */
.balign 16
.globl memmove
.globl memcpy
.type memmove, @function
.type memcpy, @function
memmove:
memcpy:
    lpad 0
    sub t0, a0, a1
    bltu t0, a2, .Lmove_backward    /* source < destination < source + count */

    /* Forward: lowest address first.  t0 is the write cursor. */
    mv t0, a0
    xor t1, a0, a1
    andi t1, t1, 7
    bnez t1, .Lforward_bytes        /* never both aligned: bytes throughout */
.Lforward_head:
    andi t1, t0, 7
    beqz t1, .Lforward_words
    beqz a2, .Lmove_done
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a1, a1, 1
    addi t0, t0, 1
    addi a2, a2, -1
    j .Lforward_head
.Lforward_words:
    li t6, 64
    bltu a2, t6, .Lforward_under_64
.Lforward_64:
    ld t1, 0(a1)
    ld t2, 8(a1)
    ld t3, 16(a1)
    ld t4, 24(a1)
    sd t1, 0(t0)
    sd t2, 8(t0)
    sd t3, 16(t0)
    sd t4, 24(t0)
    ld t1, 32(a1)
    ld t2, 40(a1)
    ld t3, 48(a1)
    ld t4, 56(a1)
    sd t1, 32(t0)
    sd t2, 40(t0)
    sd t3, 48(t0)
    sd t4, 56(t0)
    addi a1, a1, 64
    addi t0, t0, 64
    addi a2, a2, -64
    bgeu a2, t6, .Lforward_64
.Lforward_under_64:
    li t6, 8
    bltu a2, t6, .Lforward_bytes
.Lforward_8:
    ld t1, 0(a1)
    sd t1, 0(t0)
    addi a1, a1, 8
    addi t0, t0, 8
    addi a2, a2, -8
    bgeu a2, t6, .Lforward_8
.Lforward_bytes:
    beqz a2, .Lmove_done
.Lforward_byte:
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a1, a1, 1
    addi t0, t0, 1
    addi a2, a2, -1
    bnez a2, .Lforward_byte
.Lmove_done:
    ret

    /* Backward: highest address first.  t0 and a1 point one past the bytes
     * still to copy.  Each group is read whole before it is stored, and
     * every store lies above every later read. */
.Lmove_backward:
    add t0, a0, a2
    add a1, a1, a2
    xor t1, t0, a1
    andi t1, t1, 7
    bnez t1, .Lbackward_bytes
.Lbackward_head:
    andi t1, t0, 7
    beqz t1, .Lbackward_words
    beqz a2, .Lmove_done
    lbu t1, -1(a1)
    sb t1, -1(t0)
    addi a1, a1, -1
    addi t0, t0, -1
    addi a2, a2, -1
    j .Lbackward_head
.Lbackward_words:
    li t6, 64
    bltu a2, t6, .Lbackward_under_64
.Lbackward_64:
    ld t1, -8(a1)
    ld t2, -16(a1)
    ld t3, -24(a1)
    ld t4, -32(a1)
    sd t1, -8(t0)
    sd t2, -16(t0)
    sd t3, -24(t0)
    sd t4, -32(t0)
    ld t1, -40(a1)
    ld t2, -48(a1)
    ld t3, -56(a1)
    ld t4, -64(a1)
    sd t1, -40(t0)
    sd t2, -48(t0)
    sd t3, -56(t0)
    sd t4, -64(t0)
    addi a1, a1, -64
    addi t0, t0, -64
    addi a2, a2, -64
    bgeu a2, t6, .Lbackward_64
.Lbackward_under_64:
    li t6, 8
    bltu a2, t6, .Lbackward_bytes
.Lbackward_8:
    ld t1, -8(a1)
    sd t1, -8(t0)
    addi a1, a1, -8
    addi t0, t0, -8
    addi a2, a2, -8
    bgeu a2, t6, .Lbackward_8
.Lbackward_bytes:
    beqz a2, .Lmove_done
.Lbackward_byte:
    lbu t1, -1(a1)
    sb t1, -1(t0)
    addi a1, a1, -1
    addi t0, t0, -1
    addi a2, a2, -1
    bnez a2, .Lbackward_byte
    ret
.size memmove, . - memmove
.size memcpy, . - memcpy

/* void *memset(void *destination, int value, size_t count) */
.balign 16
.globl memset
.type memset, @function
memset:
    lpad 0
    andi a1, a1, 0xff
    slli t1, a1, 8
    or a1, a1, t1
    slli t1, a1, 16
    or a1, a1, t1
    slli t1, a1, 32
    or a1, a1, t1
    mv t0, a0
.Lset_head:
    andi t1, t0, 7
    beqz t1, .Lset_words
    beqz a2, .Lset_done
    sb a1, 0(t0)
    addi t0, t0, 1
    addi a2, a2, -1
    j .Lset_head
.Lset_words:
    li t6, 64
    bltu a2, t6, .Lset_under_64
.Lset_64:
    sd a1, 0(t0)
    sd a1, 8(t0)
    sd a1, 16(t0)
    sd a1, 24(t0)
    sd a1, 32(t0)
    sd a1, 40(t0)
    sd a1, 48(t0)
    sd a1, 56(t0)
    addi t0, t0, 64
    addi a2, a2, -64
    bgeu a2, t6, .Lset_64
.Lset_under_64:
    li t6, 8
    bltu a2, t6, .Lset_bytes
.Lset_8:
    sd a1, 0(t0)
    addi t0, t0, 8
    addi a2, a2, -8
    bgeu a2, t6, .Lset_8
.Lset_bytes:
    beqz a2, .Lset_done
.Lset_byte:
    sb a1, 0(t0)
    addi t0, t0, 1
    addi a2, a2, -1
    bnez a2, .Lset_byte
.Lset_done:
    ret
.size memset, . - memset

/* int memcmp(const void *left, const void *right, size_t count)
 * int bcmp(const void *left, const void *right, size_t count)
 *
 * Bytes compare as unsigned values; the result is negative, zero or
 * positive.  bcmp only promises zero or nonzero, which memcmp satisfies.
 */
.balign 16
.globl memcmp
.globl bcmp
.type memcmp, @function
.type bcmp, @function
memcmp:
bcmp:
    lpad 0
    xor t0, a0, a1
    andi t0, t0, 7
    bnez t0, .Lcompare_bytes
.Lcompare_head:
    andi t0, a0, 7
    beqz t0, .Lcompare_words
    beqz a2, .Lcompare_equal
    lbu t1, 0(a0)
    lbu t2, 0(a1)
    bne t1, t2, .Lcompare_differ
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    j .Lcompare_head
.Lcompare_words:
    li t6, 8
    bltu a2, t6, .Lcompare_bytes
.Lcompare_8:
    ld t1, 0(a0)
    ld t2, 0(a1)
    /* Two words that differ are compared again byte by byte, at most
     * eight steps, which finds the first differing byte without the
     * byte-reversal instruction of an extension. */
    bne t1, t2, .Lcompare_byte
    addi a0, a0, 8
    addi a1, a1, 8
    addi a2, a2, -8
    bgeu a2, t6, .Lcompare_8
.Lcompare_bytes:
    beqz a2, .Lcompare_equal
.Lcompare_byte:
    lbu t1, 0(a0)
    lbu t2, 0(a1)
    bne t1, t2, .Lcompare_differ
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    bnez a2, .Lcompare_byte
.Lcompare_equal:
    li a0, 0
    ret
.Lcompare_differ:
    sub a0, t1, t2
    ret
.size memcmp, . - memcmp
.size bcmp, . - bcmp

.option pop
#endif
