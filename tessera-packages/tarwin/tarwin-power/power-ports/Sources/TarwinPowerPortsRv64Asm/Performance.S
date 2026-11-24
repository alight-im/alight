/*
 * The two calls of the SBI collaborative processor performance control
 * extension (RISC-V SBI 2.0 chapter 13, extension "CPPC") the rv64
 * frequency port makes (Tarwin section 26.4 rule 1; decision PW-097).
 * tarwin-arch-rv64 exports named firmware services and no general call.
 *
 * The file is empty for hosted tools: only the freestanding rv64 kernel
 * build, which defines no host OS macro, emits the routines.
 */
#if defined(__riscv) && __riscv_xlen == 64 && !defined(__linux__) && !defined(__APPLE__)

.text

/* uint64_t tarwin_power_rv64_cppc_probe(uint64_t register_id)
 *
 * The width in bits of the register, or zero when firmware has no such
 * register or no such extension (an SBI call to an extension that is not
 * there returns an error and changes nothing). An SBI call keeps every
 * register but a0 and a1.
 */
.balign 4
.globl tarwin_power_rv64_cppc_probe
.type tarwin_power_rv64_cppc_probe, @function
tarwin_power_rv64_cppc_probe:
    li a7, 0x43505043
    li a6, 0
    ecall
    bnez a0, 1f
    mv a0, a1
    ret
1:  li a0, 0
    ret
.size tarwin_power_rv64_cppc_probe, . - tarwin_power_rv64_cppc_probe

/* int64_t tarwin_power_rv64_cppc_write(uint64_t register_id, uint64_t value)
 *
 * Writes the calling hart's register. Zero when firmware took the value,
 * its error otherwise.
 */
.balign 4
.globl tarwin_power_rv64_cppc_write
.type tarwin_power_rv64_cppc_write, @function
tarwin_power_rv64_cppc_write:
    li a7, 0x43505043
    li a6, 3
    ecall
    ret
.size tarwin_power_rv64_cppc_write, . - tarwin_power_rv64_cppc_write

#endif

#if defined(__ELF__)
.section .note.GNU-stack,"",%progbits
#endif
