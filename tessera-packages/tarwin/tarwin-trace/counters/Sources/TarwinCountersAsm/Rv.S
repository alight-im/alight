/*
 * Tarwin section 28.3 on rv64: the counter CSRs, `scountovf`, the pending
 * bit of the counter-overflow interrupt and the SBI call.  A CSR number is
 * part of the instruction, so each counter has its own.  Leaf code, integer
 * registers only, no indirect jump.  Empty on a hosted build.
 */
#if defined(__riscv) && __riscv_xlen == 64 && !defined(__linux__)

.section .text.tarwin_counters_rv,"ax",@progbits

.balign 4
/* uint64_t tarwin_counters_rv_read(uint64_t csr): cycle, instret and
 * hpmcounter3 to hpmcounter31; zero for any other number. */
.balign 4
.globl tarwin_counters_rv_read
.type tarwin_counters_rv_read, @function
tarwin_counters_rv_read:
.option push
.option norvc
    li t0, 0xc00
    sub t0, a0, t0
    li t1, 32
    bgeu t0, t1, 9f
    /* Each entry below is eight bytes: a CSR read and a return. */
    slli t0, t0, 3
    la t2, 1f
    add t2, t2, t0
    li a0, 0
    /* The target is computed, not loaded from memory, and stays inside this
     * function; a jump through t2 is the one that needs no landing pad. */
    jr t2
1:
.set number, 0xc00
.rept 32
.if number == 0xc01
    li a0, 0
.else
    csrr a0, number
.endif
    ret
.set number, number + 1
.endr
9:
    li a0, 0
    ret
.option pop
.size tarwin_counters_rv_read, . - tarwin_counters_rv_read

/* uint64_t tarwin_counters_rv_overflow(void): scountovf */
.balign 4
.globl tarwin_counters_rv_overflow
.type tarwin_counters_rv_overflow, @function
tarwin_counters_rv_overflow:
    csrr a0, 0xda0
    ret
.size tarwin_counters_rv_overflow, . - tarwin_counters_rv_overflow

/* void tarwin_counters_rv_clear_pending(void): sip bit 13 (LCOFIP) */
.balign 4
.globl tarwin_counters_rv_clear_pending
.type tarwin_counters_rv_clear_pending, @function
tarwin_counters_rv_clear_pending:
    li t0, 1 << 13
    csrc sip, t0
    ret
.size tarwin_counters_rv_clear_pending, . - tarwin_counters_rv_clear_pending

/* void tarwin_counters_rv_sbi(uint64_t function, uint64_t arguments[5],
 *                             uint64_t result[2])   error, value */
.balign 4
.globl tarwin_counters_rv_sbi
.type tarwin_counters_rv_sbi, @function
tarwin_counters_rv_sbi:
    mv t0, a2
    mv a6, a0
    li a7, 0x504d55
    ld a0, 0(a1)
    ld a2, 16(a1)
    ld a3, 24(a1)
    ld a4, 32(a1)
    ld a1, 8(a1)
    ecall
    sd a0, 0(t0)
    sd a1, 8(t0)
    ret
.size tarwin_counters_rv_sbi, . - tarwin_counters_rv_sbi

#endif
