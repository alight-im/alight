/*
 * Bare-metal harness for the native hit probe on rv64: one hart of QEMU's
 * virt machine, entered at reset in M-mode with no firmware. The probe
 * kernel itself runs in S-mode, entered through one mret after the harness
 * opens the memory map to it: shadow-stack activation exists only below
 * M-mode, so the trampoline's shadow-stack path cannot execute any other
 * way. Traps stay with the M-mode vector, which answers them exactly as
 * before; the machine report and exit paths are unchanged.
 *
 * Probe.swift is the kernel here. This file holds what Swift cannot say:
 * the reset code, the trap vector that plays the architecture port's trap
 * handler, and hand-written probe texts that do what no verified probe
 * does. The UART and the test device are the harness's reporting path.
 */
.set UART, 0x10000000
.set TEST_DEVICE, 0x100000

.option norvc
.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    csrw mie, zero
    la sp, harness_stack_top
    /* Detect the shadow-stack extension before trusting any use of it: the
       enable bit is write-1-read in menvcfg, and a machine without the
       extension either has no such bit or no such register. Any trap during
       detection restarts at detect_done with the flag left zero. */
    la t0, detect_trap
    csrw mtvec, t0
    li t0, 0x8                      /* menvcfg.SSE: shadow stack in S-mode */
    csrs menvcfg, t0
    csrr t0, menvcfg
    andi t0, t0, 8
    la t1, harness_zicfiss
    sd t0, 0(t1)
detect_done:
    la t0, trap
    csrw mtvec, t0
    /* The machine executes the probe kernel in S-mode, as on a booted Tarwin:
       shadow-stack activation exists only below M-mode, so a pure M-mode
       harness could never exercise the trampoline's shadow-stack path. Open
       one PMP range over everything, keep every exception in M-mode and
       enter the kernel with MPP=S. */
    li t0, -1
    csrw pmpaddr0, t0
    li t0, 0x1f                     /* NAPOT, read, write and execute */
    csrw pmpcfg0, t0
    csrw medeleg, zero
    li t0, 0x1800
    csrc mstatus, t0
    li t0, 0x0800                   /* MPP = S */
    csrs mstatus, t0
    la t0, smode_entry
    csrw mepc, t0
    mret

.balign 16
detect_trap:
    la t0, detect_done
    csrw mepc, t0
    mret

.balign 16
smode_entry:
    /* With the extension live the hart needs its shadow stack pointer before
       the first kernel call pushes a return address. */
    la t0, harness_zicfiss
    ld t0, 0(t0)
    beqz t0, run_kernel
    la t0, harness_shadow_top
    csrw 0x011, t0                  /* ssp */
run_kernel:
    call probe_main
    bnez a0, kernel_failed
    la a0, pass_message
    call harness_write
    li t1, 0x5555
    j leave
kernel_failed:
    la a0, fail_message
    call harness_write
    li t1, 0x13333
leave:
    li t0, TEST_DEVICE
    sw t1, 0(t0)
0:  wfi
    j 0b

/* void harness_write(const char *text) */
.balign 16
.globl harness_write
harness_write:
    li t0, UART
1:  lbu t1, 0(a0)
    beqz t1, 3f
2:  lbu t2, 5(t0)
    andi t2, t2, 0x20
    beqz t2, 2b
    sb t1, 0(t0)
    addi a0, a0, 1
    j 1b
3:  ret

/* void harness_sync_text(start, bytes) */
.balign 16
.globl harness_sync_text
harness_sync_text:
    fence.i
    ret

/* uint64_t harness_shadow_stack(void): nonzero when the machine runs the
   kernel with the shadow-stack extension active. */
.balign 16
.globl harness_shadow_stack
harness_shadow_stack:
    la t0, harness_zicfiss
    ld a0, 0(t0)
    ret

/* uint64_t harness_ssp(void): the hart's shadow stack pointer. Reachable
   only while the extension is active; the caller proves that first. */
.balign 16
.globl harness_ssp
harness_ssp:
    csrr a0, 0x011
    ret

/* uint64_t harness_foreign_trap(void): kernel code that traps. The handler
 * steps over the instruction, so it returns 9. Also copied as an image. */
.balign 16
.globl harness_foreign_trap
.globl harness_foreign_trap_end
harness_foreign_trap:
    .4byte 0                    /* no instruction */
    li a0, 9
    ret
harness_foreign_trap_end:

/* The probe texts. Each is position independent. */
.balign 16
.globl blob_returns
.globl blob_returns_end
blob_returns:
    li a0, 7
    ret
blob_returns_end:

/* Clobber every callee-saved register, move the stack pointer, trap. */
.balign 16
.globl blob_traps
.globl blob_traps_end
blob_traps:
    li s0, 0
    li s1, 0
    li s2, 0
    li s3, 0
    li s4, 0
    li s5, 0
    li s6, 0
    li s7, 0
    li s8, 0
    li s9, 0
    li s10, 0
    li s11, 0
    li ra, 0
    addi sp, sp, -64
    .4byte 0
blob_traps_end:

/* A store to an address no memory answers at. */
.balign 16
.globl blob_stores
.globl blob_stores_end
blob_stores:
    li t0, 1
    slli t0, t0, 62
    sd t0, 0(t0)
    ret
blob_stores_end:

/* Call the function the trace record's first word names (lane 1), return
 * its second (lane 2); lane zero is the record's word count. */
.balign 16
.globl blob_calls
.globl blob_calls_end
blob_calls:
    addi sp, sp, -32
    sd ra, 24(sp)
    sd s0, 16(sp)
    mv s0, a0
    ld t0, 8(a0)
    jalr t0
    ld a0, 16(s0)
    ld s0, 16(sp)
    ld ra, 24(sp)
    addi sp, sp, 32
    ret
blob_calls_end:

.balign 16
.globl blob_calls_then_traps
.globl blob_calls_then_traps_end
blob_calls_then_traps:
    addi sp, sp, -32
    sd ra, 24(sp)
    sd s0, 16(sp)
    mv s0, a0
    ld t0, 8(a0)
    jalr t0
    .4byte 0
blob_calls_then_traps_end:

/* The trap handler: ask Probe.swift (which asks the probe package) what the
 * trap is. 1: resume at the given program counter with the given first
 * argument. 0: not a probe's; step over the instruction. Otherwise stop. */
.balign 16
trap:
    addi sp, sp, -160
    sd ra, 0(sp)
    sd t0, 8(sp)
    sd t1, 16(sp)
    sd t2, 24(sp)
    sd a0, 32(sp)
    sd a1, 40(sp)
    sd a2, 48(sp)
    sd a3, 56(sp)
    sd a4, 64(sp)
    sd a5, 72(sp)
    sd a6, 80(sp)
    sd a7, 88(sp)
    sd t3, 96(sp)
    sd t4, 104(sp)
    sd t5, 112(sp)
    sd t6, 120(sp)
    csrr a0, mepc
    addi a1, sp, 128
    call harness_trap
    li t0, 1
    beq a0, t0, 1f
    bnez a0, unexpected
    csrr t0, mepc
    addi t0, t0, 4
    csrw mepc, t0
    j 2f
1:  ld t0, 128(sp)
    csrw mepc, t0
    ld t0, 136(sp)
    sd t0, 32(sp)
2:  ld ra, 0(sp)
    ld t0, 8(sp)
    ld t1, 16(sp)
    ld t2, 24(sp)
    ld a0, 32(sp)
    ld a1, 40(sp)
    ld a2, 48(sp)
    ld a3, 56(sp)
    ld a4, 64(sp)
    ld a5, 72(sp)
    ld a6, 80(sp)
    ld a7, 88(sp)
    ld t3, 96(sp)
    ld t4, 104(sp)
    ld t5, 112(sp)
    ld t6, 120(sp)
    addi sp, sp, 160
    mret

unexpected:
    la a0, trap_message
    call harness_write
    li t1, 0x13333
    j leave

.section .rodata,"a",@progbits
pass_message: .asciz "NATIVE-HIT-PROBE rv64\n"
fail_message: .asciz "FAIL native hit probe\n"
trap_message: .asciz "FAIL unexpected exception\n"

.section .data,"aw",@progbits
.balign 8
.globl harness_zicfiss
harness_zicfiss:
    .zero 8

.section .bss,"aw",@nobits
.balign 16
    .zero 262144
harness_stack_top:
.balign 16
    .zero 4096
harness_shadow_top:
