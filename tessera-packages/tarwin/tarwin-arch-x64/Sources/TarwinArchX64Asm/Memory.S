/*
 * Tarwin x64 memory routines: memcpy, memmove, memset, memcmp, bcmp.
 *
 * Section 8.2 links only the Embedded Swift core library into the kernel.
 * That library, and the code the Swift compiler generates for copies,
 * initialisation and comparisons of large values, call these five C
 * symbols, so a freestanding kernel image has to define them.  They are
 * assembly because a compiler recognises a copy or fill loop written in
 * Swift and replaces it with a call to the very routine being defined
 * (decision AX-044).
 *
 * Rules every routine here keeps:
 *  - Leaf code: no stack use beyond the caller's return address, no call,
 *    and only the caller-saved rax, rcx, rdx, rsi, rdi, r8-r10 and flags
 *    are written, so it is callable in any context (section 8.1 rule 3)
 *    and adds nothing to a stack-depth path (section 8.3).
 *  - General-purpose registers only (section 8.1 rule 2).
 *  - The direction flag is never set: every string instruction runs
 *    forward, and the descending copy is an explicit loop.  An interrupt
 *    or NMI that arrives inside a routine therefore always finds DF clear.
 *  - Each entry is an indirect-branch target (endbr64, section 25.2).
 *
 * The file is separate from Entry.S and is empty on a hosted build: a host
 * tool linking this package keeps its C library's routines.
 */
#if defined(__x86_64__) && !defined(__linux__) && !defined(__APPLE__) && !defined(_WIN32)

.section .text.tarwin_x64_memory,"ax",@progbits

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
    endbr64
    mov %rdi, %rax
    mov %rdi, %r8
    sub %rsi, %r8
    cmp %rdx, %r8
    jb .Lmove_backward          /* source < destination < source + count */

    /* Forward: lowest address first, eight bytes at a time, then the rest. */
    mov %rdx, %rcx
    shr $3, %rcx
    rep movsq
    mov %edx, %ecx
    and $7, %ecx
    rep movsb
    ret

    /* Backward: highest address first.  rsi and rdi point one past the
     * bytes still to copy.  Each group is read whole before it is stored,
     * and every store lies above every later read. */
.Lmove_backward:
    add %rdx, %rsi
    add %rdx, %rdi
    sub $64, %rdx
    jb .Lbackward_under_64
.Lbackward_64:
    mov -8(%rsi), %rcx
    mov -16(%rsi), %r8
    mov -24(%rsi), %r9
    mov -32(%rsi), %r10
    mov %rcx, -8(%rdi)
    mov %r8, -16(%rdi)
    mov %r9, -24(%rdi)
    mov %r10, -32(%rdi)
    mov -40(%rsi), %rcx
    mov -48(%rsi), %r8
    mov -56(%rsi), %r9
    mov -64(%rsi), %r10
    mov %rcx, -40(%rdi)
    mov %r8, -48(%rdi)
    mov %r9, -56(%rdi)
    mov %r10, -64(%rdi)
    sub $64, %rsi
    sub $64, %rdi
    sub $64, %rdx
    jae .Lbackward_64
.Lbackward_under_64:
    add $64, %rdx
.Lbackward_8:
    sub $8, %rdx
    jb .Lbackward_under_8
    sub $8, %rsi
    sub $8, %rdi
    mov (%rsi), %rcx
    mov %rcx, (%rdi)
    jmp .Lbackward_8
.Lbackward_under_8:
    add $8, %rdx
    jz .Lbackward_done
.Lbackward_byte:
    dec %rsi
    dec %rdi
    movzbl (%rsi), %ecx
    mov %cl, (%rdi)
    dec %rdx
    jnz .Lbackward_byte
.Lbackward_done:
    ret
.size memmove, . - memmove
.size memcpy, . - memcpy

/* void *memset(void *destination, int value, size_t count) */
.balign 16
.globl memset
.type memset, @function
memset:
    endbr64
    mov %rdi, %r8
    movzbl %sil, %eax
    movabs $0x0101010101010101, %rcx
    imul %rcx, %rax
    mov %rdx, %rcx
    shr $3, %rcx
    rep stosq
    mov %edx, %ecx
    and $7, %ecx
    rep stosb
    mov %r8, %rax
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
    endbr64
.Lcompare_words:
    sub $8, %rdx
    jb .Lcompare_under_8
    mov (%rdi), %rax
    lea 8(%rdi), %rdi
    cmp (%rsi), %rax
    lea 8(%rsi), %rsi           /* lea: the flags of the compare survive */
    je .Lcompare_words
    mov -8(%rsi), %rcx
    /* x64 is little-endian, so the first byte in memory is the least
     * significant; reversing both words makes an unsigned word compare
     * order them as memcmp orders their bytes. */
    bswap %rax
    bswap %rcx
    cmp %rcx, %rax
    mov $1, %eax
    mov $-1, %ecx
    cmovb %ecx, %eax
    ret
.Lcompare_under_8:
    add $8, %rdx
    jz .Lcompare_equal
.Lcompare_byte:
    movzbl (%rdi), %eax
    movzbl (%rsi), %ecx
    sub %ecx, %eax
    jne .Lcompare_done
    inc %rdi
    inc %rsi
    dec %rdx
    jnz .Lcompare_byte
.Lcompare_equal:
    xor %eax, %eax
.Lcompare_done:
    ret
.size memcmp, . - memcmp
.size bcmp, . - bcmp

#endif
