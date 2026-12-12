/*
 * Tarwin x64 direct-store entries.
 *
 * MOVDIR64B is one architectural 64-byte direct store. It is used only after
 * Swift has decoded CPUID evidence and proved the destination alignment and
 * memory ownership contract. The instruction's weak ordering is deliberate:
 * the fence entries are separate architectural operations so composition can
 * publish exactly the ordering boundary its memory transition requires.
 */
#if defined(__x86_64__) && !defined(__linux__) && !defined(__APPLE__) && !defined(_WIN32)

.section .text.tarwin_x64_directstore,"ax",@progbits

/* void tarwin_x64_movdir64b(uint64_t destination, uint64_t source)
 * MOVDIR64B is 66 0f 38 f8 /r. The ModRM register field names the general-
 * purpose register containing the destination offset; the memory operand is
 * the source. ModRM 0x3e therefore encodes movdir64b (%rsi), %rdi.
 */
.balign 16
.globl tarwin_x64_movdir64b
.type tarwin_x64_movdir64b, @function
tarwin_x64_movdir64b:
    endbr64
    .byte 0x66, 0x0f, 0x38, 0xf8, 0x3e  /* movdir64b (%rsi), %rdi */
    ret
.size tarwin_x64_movdir64b, . - tarwin_x64_movdir64b

/* void tarwin_x64_directstore_sfence(void)
 * Store-fence ordering boundary for weakly ordered direct stores.
 */
.balign 16
.globl tarwin_x64_directstore_sfence
.type tarwin_x64_directstore_sfence, @function
tarwin_x64_directstore_sfence:
    endbr64
    sfence
    ret
.size tarwin_x64_directstore_sfence, . - tarwin_x64_directstore_sfence

/* void tarwin_x64_directstore_mfence(void)
 * Full memory-fence ordering boundary for a transition whose later evidence
 * includes load/store ordering rather than store ordering alone.
 */
.balign 16
.globl tarwin_x64_directstore_mfence
.type tarwin_x64_directstore_mfence, @function
tarwin_x64_directstore_mfence:
    endbr64
    mfence
    ret
.size tarwin_x64_directstore_mfence, . - tarwin_x64_directstore_mfence

#endif
