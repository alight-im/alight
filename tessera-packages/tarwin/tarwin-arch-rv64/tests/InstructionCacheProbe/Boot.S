/* Bare-metal execution probe for rv64 instruction-cache synchronisation.
 *
 * QEMU/OpenSBI enters in S-mode. The probe first fills one executable word
 * pair and executes it, so the hart's instruction stream has genuinely seen
 * the old bytes. It then rewrites the first instruction, synchronises through
 * the production FENCE.I primitive and proves the replacement executes. A
 * second replacement goes through the complete loader publication shape:
 * local FENCE.I followed by SBI RFENCE for the executing hart and the
 * architectural broadcast encoding. The probe proves the RFENCE probe and
 * both calls succeed before the replacement executes.
 *
 * The exact instruction words are addi a0, x0, imm followed by ret. QEMU's
 * coherent emulation is not a stale-cache model, so execution of the new
 * bytes is not a proof that FENCE.I was architecturally necessary on this
 * implementation; it is proof that the production primitive and the real
 * firmware path compose correctly and that no primitive traps or faults.
 */

.equ ADDI_A0_1, 0x00100513
.equ ADDI_A0_42, 0x02a00513
.equ ADDI_A0_43, 0x02b00513
.equ RET, 0x00008067

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    la t0, trapped
    csrw stvec, t0
    la sp, boot_stack_top
    mv fp, zero
    mv s1, a0                      /* OpenSBI's hart ID handoff */

    /* Write the initial two-instruction fragment, synchronise it and execute
       it once. This first execution is deliberate: later replacement bytes
       overwrite instructions the hart has already fetched and executed. */
    la t0, mutable_code
    li t1, ADDI_A0_1
    sw t1, 0(t0)
    li t1, RET
    sw t1, 4(t0)
    call tarwin_rv64_fence_i
    la t0, mutable_code
    jalr ra, 0(t0)
    li t0, 1
    bne a0, t0, fail_initial

    /* Replace only the immediate instruction. The production primitive is
       the whole local synchronisation; no probe-private fence is inserted. */
    la t0, mutable_code
    li t1, ADDI_A0_42
    sw t1, 0(t0)
    call tarwin_rv64_fence_i
    la t0, mutable_code
    jalr ra, 0(t0)
    li t0, 42
    bne a0, t0, fail_local

    /* Firmware must offer the real RFENCE extension; the probe never treats
       an absent firmware contract as a guessed or implied remote fence. */
    call tarwin_sbi_rfence_present
    li t0, 1
    bne a0, t0, fail_presence

    /* Publish another replacement in the shape a loader uses: local FENCE.I,
       then the exact RFENCE call for this hart. Boot hart IDs are not assumed
       to be zero: bit zero of the mask is relative to the base hart ID that
       OpenSBI passed in a0 at entry. */
    la t0, mutable_code
    li t1, ADDI_A0_43
    sw t1, 0(t0)
    call tarwin_rv64_fence_i
    li a0, 1
    mv a1, s1
    call tarwin_sbi_remote_fence_i
    bnez a0, fail_remote_hart

    /* The architectural broadcast form carries an ignored zero mask beside
       the all-ones base. This second call proves that encoding against the
       same real firmware transport. */
    li a0, 0
    li a1, -1
    call tarwin_sbi_remote_fence_i
    bnez a0, fail_remote_broadcast

    la t0, mutable_code
    jalr ra, 0(t0)
    li t0, 43
    bne a0, t0, fail_remote_execute

    la a0, pass_message
    call write_uart
    j shutdown

fail_initial:
    la a0, initial_message
    call write_uart
    j shutdown
fail_local:
    la a0, local_message
    call write_uart
    j shutdown
fail_presence:
    la a0, presence_message
    call write_uart
    j shutdown
fail_remote_hart:
    la a0, remote_hart_message
    call write_uart
    j shutdown
fail_remote_broadcast:
    la a0, remote_broadcast_message
    call write_uart
    j shutdown
fail_remote_execute:
    la a0, remote_execute_message
    call write_uart
    j shutdown

.balign 4
trapped:
    la a0, trap_message
    call write_uart
    j shutdown

/* a0 names a NUL-terminated harness message. UART0 is polling-only here. */
write_uart:
    li t1, 0x10000000
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

/* The reporting path deliberately uses the architectural SBI call itself. */
shutdown:
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

/* Composition symbols referenced by unused parts of Entry.S. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
0:  unimp
    j 0b

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-INSTRUCTION-CACHE\n"
initial_message: .asciz "RV64-INSTRUCTION-CACHE-FAIL initial fragment\n"
local_message: .asciz "RV64-INSTRUCTION-CACHE-FAIL local replacement\n"
presence_message: .asciz "RV64-INSTRUCTION-CACHE-FAIL RFENCE absent\n"
remote_hart_message: .asciz "RV64-INSTRUCTION-CACHE-FAIL hart RFENCE\n"
remote_broadcast_message: .asciz "RV64-INSTRUCTION-CACHE-FAIL broadcast RFENCE\n"
remote_execute_message: .asciz "RV64-INSTRUCTION-CACHE-FAIL remote replacement\n"
trap_message: .asciz "RV64-INSTRUCTION-CACHE-FAIL trap\n"

.section .data,"aw",@progbits
.balign 4
mutable_code:
    .zero 8

.section .bss,"aw",@nobits
.balign 16
    .zero 4096
boot_stack_top:
