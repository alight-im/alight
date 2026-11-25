/*
 * AArch64 process-IA signing primitive for tarwin-security/random's
 * ArmProcessKeySigner. Empty for non-aarch64 host tools, as the
 * architecture packages' assembly targets are.
 *
 * extern "C" uint64_t tarwin_security_aarch64_sign_process_ia(
 *     const uint64_t *keyPair, uint64_t target, uint64_t modifier)
 *
 * The key-pair memory is lent only for this call. It is pinned kernel memory
 * and the platform has admitted PAC, so the load and PACIA do not
 * synchronously trap. Interrupts are masked while process IA occupies the
 * kernel's EL1 key registers, so no asynchronous exception or scheduler path
 * can observe or authenticate under the wrong key. Kernel IA is restored
 * before the original DAIF. The transient GPR copies of both the
 * process and kernel key words are erased before interrupts can return.
 */
#if defined(__aarch64__)

.arch armv8.5-a

.balign 16
.globl tarwin_security_aarch64_sign_process_ia
tarwin_security_aarch64_sign_process_ia:
    bti c
    mrs x9, daif
    msr daifset, #0xf
    mrs x5, apiakeylo_el1
    mrs x6, apiakeyhi_el1
    ldp x3, x4, [x0]
    msr apiakeylo_el1, x3
    msr apiakeyhi_el1, x4
    isb
    pacia x1, x2
    mov x0, x1
    msr apiakeylo_el1, x5
    msr apiakeyhi_el1, x6
    isb
    mov x3, xzr
    mov x4, xzr
    mov x5, xzr
    mov x6, xzr
    msr daif, x9
    ret

#endif
