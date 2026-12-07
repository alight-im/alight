/*
 * Tarwin x64 Intel TDX SEAMCALL instruction entry.
 *
 * This is a leaf architectural operation used only after the Swift port and
 * machine composition have established VMX root state, module lifecycle
 * position, memory ownership, preemption and cache-coherence obligations. The
 * wrapper deliberately performs none of that policy. SEAMCALL is written as
 * bytes as well as named in a comment so the freestanding assembler does not
 * need vendor-specific mnemonic extensions. The entry remains an
 * indirect-branch target for the kernel's mandatory CET policy.
 */
#if defined(__x86_64__) && !defined(__linux__) && !defined(__APPLE__) && !defined(_WIN32)

.section .text.tarwin_x64_tdx,"ax",@progbits

/* uint64 tarwin_x64_tdx_seamcall(uint64 selector, uint64 registers)
 *
 * `selector` is the complete architectural RAX image: leaf, ABI version,
 * pending-interrupt mode and module/P-SEAMLDR selector bits. `registers` is
 * an aligned block of six 64-bit cells in RCX, RDX, R8, R9, R10 and R11
 * order. The entry loads those cells, executes SEAMCALL (66 0F 01 CF) and,
 * when instruction entry succeeds, writes the same six output registers back
 * to the cells. It does not interpret them.
 *
 * SEAMCALL is a VM exit to SEAM VMX root mode. VMfailInvalid is reported in
 * CF without an architectural RAX status because the targeted module did not
 * execute. In that case this entry leaves all six cells unchanged and returns
 * the host-software status image 0x8000ff00ffff0000, reserved-class evidence
 * which cannot be confused with module output. #UD/#GP remain exception
 * evidence for the caller's machine composition; this leaf does not install
 * or invoke recovery policy.
 */
.balign 16
.globl tarwin_x64_tdx_seamcall
.type tarwin_x64_tdx_seamcall, @function
tarwin_x64_tdx_seamcall:
    endbr64
    push %rsi
    mov %rdi, %rax
    mov 0(%rsi), %rcx
    mov 8(%rsi), %rdx
    mov 16(%rsi), %r8
    mov 24(%rsi), %r9
    mov 32(%rsi), %r10
    mov 40(%rsi), %r11
    .byte 0x66, 0x0f, 0x01, 0xcf        /* seamcall */
    jc .Ltarwin_x64_seamcall_vmfailinvalid
    pop %rsi
    mov %rcx, 0(%rsi)
    mov %rdx, 8(%rsi)
    mov %r8, 16(%rsi)
    mov %r9, 24(%rsi)
    mov %r10, 32(%rsi)
    mov %r11, 40(%rsi)
    ret
.Ltarwin_x64_seamcall_vmfailinvalid:
    pop %rsi
    movabs $0x8000ff00ffff0000, %rax
    ret
.size tarwin_x64_tdx_seamcall, . - tarwin_x64_tdx_seamcall

#endif
