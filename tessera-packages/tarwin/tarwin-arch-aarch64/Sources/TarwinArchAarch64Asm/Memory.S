/*
 * Tarwin aarch64 memory routines: memcpy, memmove, memset, memcmp, bcmp.
 *
 * Section 8.2 links only the Embedded Swift core library into the kernel.
 * That library, and the code the Swift compiler generates for copies,
 * initialisation and comparisons of large values, call these five C
 * symbols, so a freestanding kernel image has to define them.  They are
 * assembly because a compiler recognises a copy or fill loop written in
 * Swift and replaces it with a call to the very routine being defined
 * (decision AR-045).
 *
 * Rules every routine here keeps:
 *  - Leaf code: no stack use, no call, only x0-x7 and flags are written, so
 *    it is callable in any context (section 8.1 rule 3) and adds nothing to
 *    a stack-depth path (section 8.3).
 *  - General-purpose registers only (section 8.1 rule 2).
 *  - Every access wider than a byte is at an address aligned to its size.
 *    Before the MMU is on all memory behaves as device memory, where an
 *    unaligned access faults, and the boot path uses these routines too.
 *
 * The file is separate from Entry.S and is empty on a hosted build: a host
 * tool linking this package keeps its C library's routines.
 */
#if defined(__aarch64__) && !defined(__linux__) && !defined(__APPLE__)

.arch armv8.5-a

.section .text.tarwin_aarch64_memory,"ax",%progbits

/* void *memmove(void *destination, const void *source, size_t count)
 * void *memcpy(void *destination, const void *source, size_t count)
 *
 * memcpy is memmove: the C contract leaves an overlapping memcpy undefined,
 * and the kernel prefers a defined result to one compare saved.
 */
.balign 16
.globl memmove
.globl memcpy
.type memmove, %function
.type memcpy, %function
memmove:
memcpy:
    bti c
    sub x3, x0, x1
    cmp x3, x2
    b.lo .Lmove_backward        /* source < destination < source + count */

    /* Forward: lowest address first.  x3 is the write cursor. */
    mov x3, x0
    eor x4, x0, x1
    tst x4, #7
    b.ne .Lforward_bytes        /* never both aligned: bytes throughout */
.Lforward_head:
    tst x3, #7
    b.eq .Lforward_words
    cbz x2, .Lmove_done
    ldrb w4, [x1], #1
    strb w4, [x3], #1
    sub x2, x2, #1
    b .Lforward_head
.Lforward_words:
    subs x2, x2, #64
    b.lo .Lforward_under_64
.Lforward_64:
    ldp x4, x5, [x1]
    ldp x6, x7, [x1, #16]
    stp x4, x5, [x3]
    stp x6, x7, [x3, #16]
    ldp x4, x5, [x1, #32]
    ldp x6, x7, [x1, #48]
    stp x4, x5, [x3, #32]
    stp x6, x7, [x3, #48]
    add x1, x1, #64
    add x3, x3, #64
    subs x2, x2, #64
    b.hs .Lforward_64
.Lforward_under_64:
    add x2, x2, #64
.Lforward_8:
    subs x2, x2, #8
    b.lo .Lforward_under_8
    ldr x4, [x1], #8
    str x4, [x3], #8
    b .Lforward_8
.Lforward_under_8:
    add x2, x2, #8
.Lforward_bytes:
    cbz x2, .Lmove_done
.Lforward_byte:
    ldrb w4, [x1], #1
    strb w4, [x3], #1
    subs x2, x2, #1
    b.ne .Lforward_byte
.Lmove_done:
    ret

    /* Backward: highest address first.  x3 and x1 point one past the bytes
     * still to copy. */
.Lmove_backward:
    add x3, x0, x2
    add x1, x1, x2
    eor x4, x3, x1
    tst x4, #7
    b.ne .Lbackward_bytes
.Lbackward_head:
    tst x3, #7
    b.eq .Lbackward_words
    cbz x2, .Lmove_done
    ldrb w4, [x1, #-1]!
    strb w4, [x3, #-1]!
    sub x2, x2, #1
    b .Lbackward_head
.Lbackward_words:
    subs x2, x2, #64
    b.lo .Lbackward_under_64
.Lbackward_64:
    ldp x4, x5, [x1, #-16]
    ldp x6, x7, [x1, #-32]
    stp x4, x5, [x3, #-16]
    stp x6, x7, [x3, #-32]
    ldp x4, x5, [x1, #-48]
    ldp x6, x7, [x1, #-64]
    stp x4, x5, [x3, #-48]
    stp x6, x7, [x3, #-64]
    sub x1, x1, #64
    sub x3, x3, #64
    subs x2, x2, #64
    b.hs .Lbackward_64
.Lbackward_under_64:
    add x2, x2, #64
.Lbackward_8:
    subs x2, x2, #8
    b.lo .Lbackward_under_8
    ldr x4, [x1, #-8]!
    str x4, [x3, #-8]!
    b .Lbackward_8
.Lbackward_under_8:
    add x2, x2, #8
.Lbackward_bytes:
    cbz x2, .Lmove_done
.Lbackward_byte:
    ldrb w4, [x1, #-1]!
    strb w4, [x3, #-1]!
    subs x2, x2, #1
    b.ne .Lbackward_byte
    ret
.size memmove, . - memmove
.size memcpy, . - memcpy

/* void *memset(void *destination, int value, size_t count) */
.balign 16
.globl memset
.type memset, %function
memset:
    bti c
    and x1, x1, #0xff
    orr x1, x1, x1, lsl #8
    orr x1, x1, x1, lsl #16
    orr x1, x1, x1, lsl #32
    mov x3, x0
.Lset_head:
    tst x3, #7
    b.eq .Lset_words
    cbz x2, .Lset_done
    strb w1, [x3], #1
    sub x2, x2, #1
    b .Lset_head
.Lset_words:
    subs x2, x2, #64
    b.lo .Lset_under_64
.Lset_64:
    stp x1, x1, [x3]
    stp x1, x1, [x3, #16]
    stp x1, x1, [x3, #32]
    stp x1, x1, [x3, #48]
    add x3, x3, #64
    subs x2, x2, #64
    b.hs .Lset_64
.Lset_under_64:
    add x2, x2, #64
.Lset_8:
    subs x2, x2, #8
    b.lo .Lset_under_8
    str x1, [x3], #8
    b .Lset_8
.Lset_under_8:
    add x2, x2, #8
    cbz x2, .Lset_done
.Lset_byte:
    strb w1, [x3], #1
    subs x2, x2, #1
    b.ne .Lset_byte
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
.type memcmp, %function
.type bcmp, %function
memcmp:
bcmp:
    bti c
    eor x3, x0, x1
    tst x3, #7
    b.ne .Lcompare_bytes
.Lcompare_head:
    tst x0, #7
    b.eq .Lcompare_words
    cbz x2, .Lcompare_equal
    ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    subs w5, w3, w4
    b.ne .Lcompare_differ
    sub x2, x2, #1
    b .Lcompare_head
.Lcompare_words:
    subs x2, x2, #8
    b.lo .Lcompare_under_8
    ldr x3, [x0], #8
    ldr x4, [x1], #8
    cmp x3, x4
    b.eq .Lcompare_words
    /* The kernel is little-endian (checked at entry), so the first byte in
     * memory is the least significant; reversing both words makes an
     * unsigned word compare order them as memcmp orders their bytes. */
    rev x3, x3
    rev x4, x4
    cmp x3, x4
    mov w0, #1
    cneg w0, w0, lo
    ret
.Lcompare_under_8:
    add x2, x2, #8
.Lcompare_bytes:
    cbz x2, .Lcompare_equal
.Lcompare_byte:
    ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    subs w5, w3, w4
    b.ne .Lcompare_differ
    subs x2, x2, #1
    b.ne .Lcompare_byte
.Lcompare_equal:
    mov w0, #0
    ret
.Lcompare_differ:
    mov w0, w5
    ret
.size memcmp, . - memcmp
.size bcmp, . - bcmp

#endif
