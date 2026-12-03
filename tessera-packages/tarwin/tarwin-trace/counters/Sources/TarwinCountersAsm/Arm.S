/*
 * Tarwin section 28.3 on aarch64: the performance monitor system registers,
 * which only `mrs` and `msr` reach.  The register is chosen by the number
 * `ArmPmuRegister` gives it.  Leaf code, general-purpose registers only, no
 * indirect branch.  Empty on a hosted build.
 */
#if defined(__aarch64__) && !defined(__linux__) && !defined(__APPLE__)

.arch armv8.5-a

.macro pmu_registers action
    \action 0, id_aa64dfr0_el1, 0
    \action 1, pmcr_el0, 1
    \action 2, pmcntenset_el0, 1
    \action 3, pmcntenclr_el0, 1
    \action 4, pmovsclr_el0, 1
    \action 5, pmintenset_el1, 1
    \action 6, pmintenclr_el1, 1
    \action 7, pmselr_el0, 1
    \action 8, pmxevtyper_el0, 1
    \action 9, pmxevcntr_el0, 1
    \action 10, pmccntr_el0, 1
    \action 11, pmccfiltr_el0, 1
    \action 12, pmceid0_el0, 0
    \action 13, pmceid1_el0, 0
    \action 14, pmuserenr_el0, 1
.endm

.macro read_one number, register, writable
    cmp x0, #\number
    b.ne 1f
    mrs x0, \register
    ret
1:
.endm

.macro write_one number, register, writable
.if \writable
    cmp x0, #\number
    b.ne 1f
    msr \register, x1
    isb
    ret
1:
.endif
.endm

.section .text.tarwin_counters_arm,"ax",%progbits

/* uint64_t tarwin_counters_arm_read(uint64_t register) */
.balign 16
.globl tarwin_counters_arm_read
.type tarwin_counters_arm_read, %function
tarwin_counters_arm_read:
    bti c
    pmu_registers read_one
    mov x0, xzr
    ret
.size tarwin_counters_arm_read, . - tarwin_counters_arm_read

/* void tarwin_counters_arm_write(uint64_t register, uint64_t value) */
.balign 16
.globl tarwin_counters_arm_write
.type tarwin_counters_arm_write, %function
tarwin_counters_arm_write:
    bti c
    pmu_registers write_one
    ret
.size tarwin_counters_arm_write, . - tarwin_counters_arm_write

#endif
