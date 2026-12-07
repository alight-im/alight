/*
 * Tarwin x64 AMD Secure Nested Paging instruction entries.
 *
 * These are leaf architectural operations used only after the Swift port has
 * validated feature evidence, physical geometry and the exact input image.
 * The opcodes are written as bytes as well as named in comments so the
 * freestanding assembler does not need vendor-specific mnemonic extensions.
 * Every entry remains an indirect-branch target for the kernel's mandatory
 * CET policy.
 */
#if defined(__x86_64__) && !defined(__linux__) && !defined(__APPLE__) && !defined(_WIN32)

.section .text.tarwin_x64_snp,"ax",@progbits

/* uint64 tarwin_x64_rmpupdate(uint64 targetPhysical, uint64 stateImage)
 * RMPUPDATE is F2 0F 01 FE.  RAX is the target system-physical address and
 * RCX the architectural 16-byte update-state image; EAX is the completion
 * status.  Writing EAX zero-extends the status into RAX for the SysV result.
 */
.balign 16
.globl tarwin_x64_rmpupdate
.type tarwin_x64_rmpupdate, @function
tarwin_x64_rmpupdate:
    endbr64
    mov %rdi, %rax
    mov %rsi, %rcx
    .byte 0xf2, 0x0f, 0x01, 0xfe        /* rmpupdate */
    ret
.size tarwin_x64_rmpupdate, . - tarwin_x64_rmpupdate

/* uint64 tarwin_x64_rmpread(uint64 targetPhysical, uint64 outputImage)
 * RMPREAD is F2 0F 01 FD.  RAX is the 4 KiB system-physical entry address
 * and RCX the architectural 16-byte output image; EAX is the completion
 * status.
 */
.balign 16
.globl tarwin_x64_rmpread
.type tarwin_x64_rmpread, @function
tarwin_x64_rmpread:
    endbr64
    mov %rdi, %rax
    mov %rsi, %rcx
    .byte 0xf2, 0x0f, 0x01, 0xfd        /* rmpread */
    ret
.size tarwin_x64_rmpread, . - tarwin_x64_rmpread

/* uint64 tarwin_x64_psmash(uint64 targetPhysical)
 * PSMASH is F3 0F 01 FF.  RAX is the aligned 2 MiB system-physical region;
 * EAX is the completion status.
 */
.balign 16
.globl tarwin_x64_psmash
.type tarwin_x64_psmash, @function
tarwin_x64_psmash:
    endbr64
    mov %rdi, %rax
    .byte 0xf3, 0x0f, 0x01, 0xff        /* psmash */
    ret
.size tarwin_x64_psmash, . - tarwin_x64_psmash

/* uint64 tarwin_x64_pvalidate(uint64 targetVirtual, uint64 pageSize,
 *                             uint64 validate)
 * PVALIDATE is F2 0F 01 FF.  RAX is the target guest virtual address, RCX
 * the RMP page-size selector and RDX the validate selector. EAX is the
 * completion status and CF is separate unchanged-validation evidence. The
 * SysV result packs EAX in bits 31...0 and CF in bit 32; the instruction's write
 * to EAX already zero-extends the status before CF is folded in.
 */
.balign 16
.globl tarwin_x64_pvalidate
.type tarwin_x64_pvalidate, @function
tarwin_x64_pvalidate:
    endbr64
    mov %rdi, %rax
    mov %rsi, %rcx
    /* RDX already carries the validate selector. */
    .byte 0xf2, 0x0f, 0x01, 0xff        /* pvalidate */
    setc %dl
    movzbl %dl, %edx
    shl $32, %rdx
    or %rdx, %rax
    ret
.size tarwin_x64_pvalidate, . - tarwin_x64_pvalidate

/* uint64 tarwin_x64_rmpadjust(uint64 targetVirtual, uint64 pageSize,
 *                             uint64 attributes)
 * RMPADJUST is F3 0F 01 FE. RAX is the target guest virtual address, RCX
 * the RMP page-size selector and RDX the architectural attribute input. EAX
 * is the completion status.
 */
.balign 16
.globl tarwin_x64_rmpadjust
.type tarwin_x64_rmpadjust, @function
tarwin_x64_rmpadjust:
    endbr64
    mov %rdi, %rax
    mov %rsi, %rcx
    /* RDX already carries the attribute input. */
    .byte 0xf3, 0x0f, 0x01, 0xfe        /* rmpadjust */
    ret
.size tarwin_x64_rmpadjust, . - tarwin_x64_rmpadjust

#endif
