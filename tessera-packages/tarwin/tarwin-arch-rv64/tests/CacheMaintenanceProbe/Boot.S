/* Bare-metal execution probe for the rv64 Zicbom cache-block maintenance
 * primitives.
 *
 * QEMU/OpenSBI enters in S-mode. The probe fills five adjacent 64-byte
 * blocks, then runs the production clean, flush and invalidate span loops
 * over exactly the middle three. Clean and flush must preserve every byte.
 * Invalidate is exercised in the deterministic input shape: after a clean,
 * no dirty line remains for the invalidation to discard, so every byte must
 * still be preserved. The guard blocks beside the span are checked as well
 * as the span itself.
 *
 * QEMU's coherent emulation does not model a dirty cache line disappearing
 * under cbo.inval, so byte preservation is not proof of every cache-micro-
 * architectural effect. It is execution evidence that the real encodings are
 * enabled by the hart/firmware pair, that the production loops retire their
 * fences and instructions without trapping, and that none of the operations
 * was accidentally a destructive write such as cbo.zero.
 */

.equ SPAN_BLOCKS, 3
.equ SPAN_OFFSET, 64
.equ PATTERN, 0x5a5a5a5a5a5a5a5a

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    la t0, trapped
    csrw stvec, t0
    la sp, boot_stack_top
    mv fp, zero

    /* Fill all five blocks with one repeating nonzero qword pattern. */
    la t0, probe_span
    li t1, 40
    li t2, PATTERN
fill_loop:
    sd t2, 0(t0)
    addi t0, t0, 8
    addi t1, t1, -1
    bnez t1, fill_loop

    /* A clean writeback must not alter memory. */
    la a0, probe_span + SPAN_OFFSET
    li a1, SPAN_BLOCKS
    call tarwin_rv64_cbo_clean_blocks
    call verify_span
    bnez a0, fail_clean

    /* A writeback-plus-invalidate operation must preserve the contents it
       publishes back to memory even though the cached copies are dropped. */
    la a0, probe_span + SPAN_OFFSET
    li a1, SPAN_BLOCKS
    call tarwin_rv64_cbo_flush_blocks
    call verify_span
    bnez a0, fail_flush

    /* The deterministic invalidation shape: first write dirty data back,
       then invalidate. No operation may destroy the now-clean bytes. */
    la a0, probe_span + SPAN_OFFSET
    li a1, SPAN_BLOCKS
    call tarwin_rv64_cbo_clean_blocks
    la a0, probe_span + SPAN_OFFSET
    li a1, SPAN_BLOCKS
    call tarwin_rv64_cbo_inval_blocks
    call verify_span
    bnez a0, fail_invalidate

    la a0, pass_message
    call write_uart
    j shutdown

/* Returns a0=0 when all five probe blocks still hold PATTERN, otherwise 1.
   Clobbers only temporary registers and a0. */
.balign 4
verify_span:
    la t0, probe_span
    li t1, 40
    li t2, PATTERN
1:  ld t3, 0(t0)
    bne t3, t2, 2f
    addi t0, t0, 8
    addi t1, t1, -1
    bnez t1, 1b
    li a0, 0
    ret
2:  li a0, 1
    ret

fail_clean:
    la a0, clean_message
    call write_uart
    j shutdown
fail_flush:
    la a0, flush_message
    call write_uart
    j shutdown
fail_invalidate:
    la a0, invalidate_message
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
pass_message: .asciz "RV64-CACHE-MAINTENANCE\n"
clean_message: .asciz "RV64-CACHE-MAINTENANCE-FAIL clean changed memory\n"
flush_message: .asciz "RV64-CACHE-MAINTENANCE-FAIL flush changed memory\n"
invalidate_message: .asciz "RV64-CACHE-MAINTENANCE-FAIL clean invalidate changed memory\n"
trap_message: .asciz "RV64-CACHE-MAINTENANCE-FAIL trap\n"

.section .bss,"aw",@nobits
.balign 16
    .zero 4096
boot_stack_top:
.balign 64
probe_span:
    .zero 320
