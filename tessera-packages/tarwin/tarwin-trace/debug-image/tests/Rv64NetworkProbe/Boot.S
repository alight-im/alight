/*
 * Bare-metal harness for Tarwin's debug network transport (Tarwin section
 * 28.5) on one hart of QEMU's virt machine, in supervisor mode as the
 * machine's SBI firmware enters a kernel, translation off, interrupts
 * masked.  A bus address is the address the image itself uses because no
 * translation or IOMMU stands between the virtio-mmio device and memory.
 *
 * Probe.swift is the kernel here.  This file holds what Swift cannot say:
 * the entry, the memory it runs on, the device register accessors the
 * polled driver is given, the hart's time counter reads, the memory
 * routines the compiler calls and the reporting and exit paths through the
 * firmware's debug console and system reset extensions.  A trap before or
 * inside the probe is reported as one, so a hart or firmware without what
 * the probe asks for is told apart from a transport failure.
 */

.equ STACK_BYTES, 32768
.equ WORK_BYTES, 40960
.equ SCRATCH_BYTES, 2048

/* The SBI debug console extension, write byte. */
.equ DBCN, 0x4442434e
/* The SBI system reset extension. */
.equ SRST, 0x53525354

.section .text.boot,"ax"
.balign 4
.globl _start
_start:
    csrw sie, zero
    csrci sstatus, 2
    la t0, probe_trap
    csrw stvec, t0
    la sp, probe_stack_end
    mv s0, zero
    call probe_main
    /* a0 is the failing step or zero; 'a' is step zero, the high four bits
     * before the low ones. */
    beqz a0, probe_pass
    la t0, fail_digits
    andi t1, a0, 0xf
    addi t1, t1, 'a'
    sb t1, 6(t0)
    srli t1, a0, 4
    andi t1, t1, 0xf
    addi t1, t1, 'a'
    sb t1, 5(t0)
    la a0, fail_digits
    j probe_report
probe_pass:
    la a0, pass_message
probe_report:
    mv t2, a0
1:  lbu a0, 0(t2)
    beqz a0, probe_exit
    li a6, 1
    li a7, DBCN
    ecall
    addi t2, t2, 1
    j 1b
probe_exit:
    /* System reset, shutdown, no reason: the machine stops here. */
    li a0, 0
    li a1, 0
    li a6, 0
    li a7, SRST
    ecall
2:  wfi
    j 2b

/* A trap reports itself as one with its cause's low bits, so a missing
 * counter, register or extension is told apart from a wire failure. */
.balign 4
probe_trap:
    la t0, trap_digits
    csrr t1, scause
    andi t2, t1, 0xf
    addi t2, t2, 'a'
    sb t2, 6(t0)
    srli t2, t1, 4
    andi t2, t2, 0xf
    addi t2, t2, 'a'
    sb t2, 5(t0)
    la a0, trap_digits
    j probe_report

/* uint32_t probe_read8/16/32(uint64_t address),
 * void probe_write8/16/32(uint64_t address, uint32_t value): device
 * register access the compiler cannot fold, omit or merge.  Full fences
 * bracket each access: ring and frame memory written before a doorbell
 * store must reach the device before it, and no later memory access may
 * pass a completion read, the ordering the polled driver's
 * request-then-doorbell and completion-then-consume sequences need. */
.balign 4
.globl probe_read8
probe_read8:
    fence iorw,iorw
    lbu a0, 0(a0)
    fence iorw,iorw
    ret
.balign 4
.globl probe_read16
probe_read16:
    fence iorw,iorw
    lhu a0, 0(a0)
    fence iorw,iorw
    ret
.balign 4
.globl probe_read32
probe_read32:
    fence iorw,iorw
    lwu a0, 0(a0)
    fence iorw,iorw
    ret
.balign 4
.globl probe_write8
probe_write8:
    fence iorw,iorw
    sb a1, 0(a0)
    fence iorw,iorw
    ret
.balign 4
.globl probe_write16
probe_write16:
    fence iorw,iorw
    sh a1, 0(a0)
    fence iorw,iorw
    ret
.balign 4
.globl probe_write32
probe_write32:
    fence iorw,iorw
    sw a1, 0(a0)
    fence iorw,iorw
    ret

/* uint64_t probe_counter(void), uint64_t probe_counter_frequency(void):
 * the hart's time counter and its frequency in hertz.  QEMU's virt machine
 * states a ten-megahertz timebase in its device tree, and firmware enters
 * the kernel with the time counter unmasked for supervisor mode. */
.balign 4
.globl probe_counter
probe_counter:
    rdtime a0
    ret
.balign 4
.globl probe_counter_frequency
probe_counter_frequency:
    li a0, 10000000
    ret

/* uint64_t probe_work_address(void), uint64_t probe_work_bytes(void):
 * the aligned zeroed work area the network device's rings and frame
 * buffers live in; the device reaches it at the same addresses. */
.balign 4
.globl probe_work_address
probe_work_address:
    la a0, probe_work
    ret
.balign 4
.globl probe_work_bytes
probe_work_bytes:
    li a0, WORK_BYTES
    ret

/* uint64_t probe_scratch_address(void), uint64_t probe_scratch_bytes(void):
 * aligned frame scratch the oldest received frame is copied into. */
.balign 4
.globl probe_scratch_address
probe_scratch_address:
    la a0, probe_scratch
    ret
.balign 4
.globl probe_scratch_bytes
probe_scratch_bytes:
    li a0, SCRATCH_BYTES
    ret

/* The compiler's memory routines, a byte at a time. */
.balign 4
.globl memset
memset:
    beqz a2, 2f
    mv t0, a0
1:  sb a1, 0(t0)
    addi t0, t0, 1
    addi a2, a2, -1
    bnez a2, 1b
2:  ret
.balign 4
.globl memcpy
.globl memmove
memcpy:
memmove:
    beqz a2, 4f
    bltu a1, a0, 2f
    mv t0, a0
1:  lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a1, a1, 1
    addi t0, t0, 1
    addi a2, a2, -1
    bnez a2, 1b
    ret
2:  add t0, a0, a2
    add a1, a1, a2
3:  addi t0, t0, -1
    addi a1, a1, -1
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a2, a2, -1
    bnez a2, 3b
4:  ret

.section .rodata
.balign 8
pass_message: .asciz "RV64-DEBUG-NETWORK\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"
trap_digits: .asciz "TRAP aa\n"

.section .bss,"aw",@nobits
.balign 4096
probe_stack: .skip STACK_BYTES
probe_stack_end:
.balign 4096
probe_work: .skip WORK_BYTES
.balign 64
probe_scratch: .skip SCRATCH_BYTES
