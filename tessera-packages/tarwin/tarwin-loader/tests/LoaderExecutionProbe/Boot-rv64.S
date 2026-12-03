/*
 * Bare-metal harness for the loader execution probe on rv64.
 *
 * QEMU's firmware enters in S-mode.  This file gives the probe a stack and
 * a trap vector that fails the run; sstatus.FS and sstatus.VS stay off, so
 * a floating-point or vector instruction traps.  The UART and the SBI reset
 * call are the harness's reporting path, not kernel functionality.
 */
.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    la t0, trapped
    csrw stvec, t0
    li t0, 0x6600
    csrc sstatus, t0
    la sp, boot_stack_top
    mv fp, zero
    la a0, probe_image
    la a1, probe_image_bytes
    ld a1, 0(a1)
    la a2, probe_arena
    li a3, 0x1000000
    la a4, probe_root
    la a5, probe_root_bytes
    ld a5, 0(a5)
    la a6, probe_library
    la a7, probe_library_bytes
    ld a7, 0(a7)
    # Arguments nine through twelve are the closure image and its root.
    addi sp, sp, -32
    la t0, probe_closure_image
    sd t0, 0(sp)
    la t0, probe_closure_image_bytes
    ld t0, 0(t0)
    sd t0, 8(sp)
    la t0, probe_closure_root
    sd t0, 16(sp)
    la t0, probe_closure_root_bytes
    ld t0, 0(t0)
    sd t0, 24(sp)
    call probe_main
    addi sp, sp, 32
    bnez a0, fail
    la a0, pass_message
    call probe_write
    j shutdown
fail:
    la a0, fail_message
    call probe_write
    j shutdown

.balign 4
trapped:
    la a0, trap_message
    call probe_write
    j shutdown

/* uint64_t probe_instructions(void): instructions retired so far. */
.globl probe_instructions
probe_instructions:
    rdinstret a0
    ret

/* void probe_write(const char *text): a NUL-terminated line to UART0. */
.globl probe_write
probe_write:
    li t1, 0x10000000
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

shutdown:
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

.section .rodata,"a",@progbits
pass_message: .asciz "LOADER-EXECUTION-PROBE rv64\n"
fail_message: .asciz "FAIL loader execution probe\n"
trap_message: .asciz "FAIL unexpected trap\n"

.section .bss,"aw",@nobits
.balign 16
    .zero 1048576
boot_stack_top:
.balign 4096
.globl probe_arena
probe_arena: .zero 16777216
