/*
 * Tarwin x64 sixteen-byte atomic memory publication.
 *
 * CMPXCHG16B is part of Tarwin's mandatory x64 baseline (CPUID.1:ECX.CX16).
 * A locked execution is the architecture's sixteen-byte atomic access: the
 * unit or processor reading the same aligned pair never observes one old
 * word beside one new word.  AMD-Vi interrupt-remapping replacement uses
 * this primitive for exactly that architectural store.
 *
 * The function is a leaf and uses no vector state.  RBX is the
 * architectural desired-low input of CMPXCHG16B; it is kept in R8 for the
 * duration of the primitive and restored before return, so the externally
 * visible calling convention remains the platform convention.  There is no
 * competing software writer under the memory object's serialization.  The
 * retry loop is nevertheless exact if one exists: a failed comparison leaves
 * the current pair in RDX:RAX, which is precisely the expected pair of the
 * next attempt, while RBX:RCX continue to hold the desired pair.
 */
#if defined(__x86_64__) && !defined(__linux__) && !defined(__APPLE__) && !defined(_WIN32)

.section .text.tarwin_x64_atomic16,"ax",@progbits

/* void tarwin_x64_atomic_store16(void *address, uint64_t low,
 *   uint64_t high)
 *
 * rdi is the sixteen-byte-aligned address, rsi the desired low word and rdx
 * the desired high word.  The caller has validated both the address and the
 * memory's publication lifetime.  A memory fault is kernel-fatal evidence of
 * a broken caller, as with the other privileged primitives.
 */
.balign 16
.globl tarwin_x64_atomic_store16
.type tarwin_x64_atomic_store16, @function
tarwin_x64_atomic_store16:
    endbr64
    mov %rbx, %r8                 /* preserve the callee-saved register */
    mov %rsi, %rbx                /* desired low */
    mov %rdx, %rcx                /* desired high */
    mov (%rdi), %rax              /* expected low */
    mov 8(%rdi), %rdx             /* expected high */
1:
    lock cmpxchg16b (%rdi)
    je 2f
    pause                         /* a foreign writer won; retry its pair */
    jmp 1b
2:
    mov %r8, %rbx
    ret
.size tarwin_x64_atomic_store16, . - tarwin_x64_atomic_store16

#endif
