/* Bare-metal execution probe for Tarwin's rv64 Zkr entropy primitive
 * (Tarwin section 5.2, row "Random"). QEMU's virt machine enters in S-mode
 * through OpenSBI. OpenSBI is the platform firmware here: it grants the
 * supervisor seed-CSR access (mseccfg.SSEED) and clears user access. The
 * probe calls the exact tarwin_rv64_seed_csr object in Entry.S, accepts the
 * architectural WAIT/BIST answers only as bounded retries, requires ES16
 * entropy four times for one 64-bit seed image, checks the architectural
 * malformed/dead cases it can observe, and then proves that a read-only CSRR
 * of seed is illegal: a poll must be read-write because it flushes the
 * wipe-on-read entropy word. The UART is only harness output.
 */

.option arch, +zkr

.equ UART, 0x10000000
.equ POLLS, 1024

/* Print one 64-bit value as exactly sixteen lowercase hex digits, then a
 * newline. The seed image is evidence in the harness log, not a boolean. */
.macro print_hex64 reg
    li t0, UART
    mv t2, \reg
    li t3, 16
1:  srli t4, t2, 60
    li t5, 48
    add t5, t5, t4
    li t6, 58
    blt t5, t6, 2f
    addi t5, t5, 39
2:  sb t5, 0(t0)
    slli t2, t2, 4
    addi t3, t3, -1
    bnez t3, 1b
    li t5, 10
    sb t5, 0(t0)
.endm

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    la sp, boot_stack_top
    mv fp, zero
    la t0, supervisor_trap
    csrw stvec, t0

    la t0, trap_count
    ld s5, 0(t0)                    /* no trap is part of a successful poll */
    li s0, 0                        /* ES16 samples collected */
    li s1, POLLS
    li s3, 0                        /* packed low halves of four samples */
poll_seed:
    beqz s1, fail_starved
    addi s1, s1, -1
    call tarwin_rv64_seed_csr
    la t0, trap_count
    ld t0, 0(t0)
    bne t0, s5, fail_access

    /* The CSR is architecturally 32 bits zero-extended. OPST is bits
       31:30. In every status but ES16 the low sixteen bits are zero. */
    srli t0, a0, 32
    bnez t0, fail_malformed
    srli t0, a0, 30
    andi t0, t0, 3
    li t1, 2
    beq t0, t1, entropy_word
    slli t1, a0, 48
    srli t1, t1, 48
    bnez t1, fail_malformed
    li t1, 3
    beq t0, t1, fail_dead
    j poll_seed                     /* BIST or WAIT: bounded caller retry */

entropy_word:
    slli t0, a0, 48
    srli t0, t0, 48
    slli s3, s3, 16
    or s3, s3, t0
    addi s0, s0, 1
    li t1, 4
    blt s0, t1, poll_seed

    mv t1, s3
    print_hex64 t1

    /* CSRR with rs1=x0 is not a poll and is architecturally illegal even
       when the supervisor may use CSRRW. The trap handler skips it. */
    la t0, trap_count
    ld s0, 0(t0)
    csrr a0, seed
    ld t1, 0(t0)
    addi s0, s0, 1
    bne t1, s0, fail_readonly
    la t0, last_cause
    ld t0, 0(t0)
    li t1, 2                        /* illegal instruction */
    bne t0, t1, fail_readonly

    la a0, pass_message
    call write_uart
    j shutdown

fail_access:
    la a0, access_message
    call write_uart
    j shutdown
fail_starved:
    la a0, starved_message
    call write_uart
    j shutdown
fail_dead:
    la a0, dead_message
    call write_uart
    j shutdown
fail_malformed:
    la a0, malformed_message
    call write_uart
    j shutdown
fail_readonly:
    la a0, readonly_message
    call write_uart
    j shutdown

/* Record the trap and skip one four-byte instruction. Every intentional
   instruction in this probe is uncompressed; a trap from anything else is
   reported through the counts and fails the run. */
.balign 4
supervisor_trap:
    addi sp, sp, -32
    sd t0, 0(sp)
    sd t1, 8(sp)
    la t0, trap_count
    ld t1, 0(t0)
    addi t1, t1, 1
    sd t1, 0(t0)
    csrr t1, scause
    la t0, last_cause
    sd t1, 0(t0)
    csrr t1, sepc
    addi t1, t1, 4
    csrw sepc, t1
    ld t0, 0(sp)
    ld t1, 8(sp)
    addi sp, sp, 32
    sret

/* a0 names a NUL-terminated harness message. UART0 is polling-only here. */
write_uart:
    li t1, UART
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

shutdown:
    li a7, 0x53525354               /* SRST */
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

/* The composition-owned symbols referenced by Entry.S. This probe exercises
   only the entropy primitive; reaching any of these is a harness failure. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
0:  wfi
    j 0b

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-HARDWARE-ENTROPY\n"
access_message: .asciz "RV64-ENTROPY-FAIL supervisor access\n"
starved_message: .asciz "RV64-ENTROPY-FAIL starved\n"
dead_message: .asciz "RV64-ENTROPY-FAIL dead source\n"
malformed_message: .asciz "RV64-ENTROPY-FAIL malformed seed CSR\n"
readonly_message: .asciz "RV64-ENTROPY-FAIL read-only access accepted\n"

.section .bss,"aw",@nobits
.balign 8
trap_count: .space 8
last_cause: .space 8
.balign 16
.space 16384
boot_stack_top:
