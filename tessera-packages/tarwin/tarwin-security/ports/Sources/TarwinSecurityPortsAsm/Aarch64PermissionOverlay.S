/*
 * FEAT_S1POE POR_EL2 access for tarwin-security's protected-data gate.
 * Empty for non-aarch64 host tools, as the architecture packages' assembly
 * targets are.
 */
#if defined(__aarch64__)

.arch armv8.5-a

.balign 16
.globl tarwin_security_aarch64_read_por
tarwin_security_aarch64_read_por:
    bti c
    mrs x0, s3_4_c10_c2_4      /* POR_EL2 */
    ret

.balign 16
.globl tarwin_security_aarch64_write_por
tarwin_security_aarch64_write_por:
    bti c
    msr s3_4_c10_c2_4, x0      /* POR_EL2 */
    isb
    ret

#endif
