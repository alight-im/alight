/*
 * Tarwin x64 cache-line maintenance entries.
 *
 * These are leaf architectural operations used only after the Swift port has
 * selected the exact instruction from CPUID evidence and validated the
 * canonical linear range.  They are separate from instruction publication:
 * x64 instruction fetch is coherent, while these operations concern data
 * cache writeback, invalidation and line placement.
 *
 * The optimized encodings are written as bytes as well as named in comments
 * so the freestanding assembler does not need vendor-specific mnemonic
 * extensions for CLFLUSHOPT, CLWB or CLDEMOTE.  Every entry remains an
 * indirect-branch target for the kernel's mandatory CET policy.
 */
#if defined(__x86_64__) && !defined(__linux__) && !defined(__APPLE__) && !defined(_WIN32)

.section .text.tarwin_x64_cache,"ax",@progbits

/* void tarwin_x64_cache_clflush(uint64_t address)
 * CLFLUSH is 0f ae /7.  ModRM 0x3f names /7 with memory operand [rdi].
 */
.balign 16
.globl tarwin_x64_cache_clflush
.type tarwin_x64_cache_clflush, @function
tarwin_x64_cache_clflush:
    endbr64
    .byte 0x0f, 0xae, 0x3f              /* clflush (%rdi) */
    ret
.size tarwin_x64_cache_clflush, . - tarwin_x64_cache_clflush

/* void tarwin_x64_cache_clflushopt(uint64_t address)
 * CLFLUSHOPT is 66 0f ae /7.
 */
.balign 16
.globl tarwin_x64_cache_clflushopt
.type tarwin_x64_cache_clflushopt, @function
tarwin_x64_cache_clflushopt:
    endbr64
    .byte 0x66, 0x0f, 0xae, 0x3f        /* clflushopt (%rdi) */
    ret
.size tarwin_x64_cache_clflushopt, . - tarwin_x64_cache_clflushopt

/* void tarwin_x64_cache_clwb(uint64_t address)
 * CLWB is 66 0f ae /6.
 */
.balign 16
.globl tarwin_x64_cache_clwb
.type tarwin_x64_cache_clwb, @function
tarwin_x64_cache_clwb:
    endbr64
    .byte 0x66, 0x0f, 0xae, 0x37        /* clwb (%rdi) */
    ret
.size tarwin_x64_cache_clwb, . - tarwin_x64_cache_clwb

/* void tarwin_x64_cache_cldemote(uint64_t address)
 * CLDEMOTE is 0f 1c /0.
 */
.balign 16
.globl tarwin_x64_cache_cldemote
.type tarwin_x64_cache_cldemote, @function
tarwin_x64_cache_cldemote:
    endbr64
    .byte 0x0f, 0x1c, 0x07              /* cldemote (%rdi) */
    ret
.size tarwin_x64_cache_cldemote, . - tarwin_x64_cache_cldemote

/* void tarwin_x64_cache_wbinvd(void)
 * Write back and invalidate every cache level associated with the executing
 * logical processor.  This is a machine-state operation selected only by an
 * architecture contract such as Intel TDX global-key conversion; it is not a
 * substitute for exact line maintenance or ordinary coherent ownership.
 */
.balign 16
.globl tarwin_x64_cache_wbinvd
.type tarwin_x64_cache_wbinvd, @function
tarwin_x64_cache_wbinvd:
    endbr64
    wbinvd
    ret
.size tarwin_x64_cache_wbinvd, . - tarwin_x64_cache_wbinvd

/* void tarwin_x64_cache_sfence(void)
 * Completion fence for weakly ordered optimized cache maintenance.
 */
.balign 16
.globl tarwin_x64_cache_sfence
.type tarwin_x64_cache_sfence, @function
tarwin_x64_cache_sfence:
    endbr64
    sfence
    ret
.size tarwin_x64_cache_sfence, . - tarwin_x64_cache_sfence

#endif
