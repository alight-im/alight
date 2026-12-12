/*
 * Bare-metal harness for Tarwin's debug network transport (Tarwin section
 * 28.5) on one CPU of QEMU's virt machine, at EL2 in the host regime
 * (HCR_EL2.E2H and TGE), translation off, interrupts masked.  A bus address
 * is the address the image itself uses because no translation or IOMMU
 * stands between the virtio-mmio device and memory.
 *
 * Probe.swift is the kernel here.  This file holds what Swift cannot say:
 * the reset code, the memory it runs on, the device register accessors the
 * polled driver is given, the architectural counter reads, the memory
 * routines the compiler calls and the reporting and exit paths.
 * Semihosting is the harness exit path, not kernel functionality.
 */
.arch armv8.5-a

.equ STACK_BYTES, 32768
.equ WORK_BYTES, 40960
.equ SCRATCH_BYTES, 2048

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adrp x0, probe_stack_end
    add x0, x0, :lo12:probe_stack_end
    mov sp, x0
    mov x29, xzr
    mov x9, #(1 << 34)
    orr x9, x9, #(1 << 31)
    orr x9, x9, #(1 << 27)
    msr hcr_el2, x9
    isb
    bl probe_main
    cbnz x0, probe_fail
    adrp x1, pass_message
    add x1, x1, :lo12:pass_message
    b report

/* void probe_fail(code): report "FAIL <code>" as two letters ('a' is 0),
 * the high and low four bits of the code, and stop. */
.balign 16
.globl probe_fail
probe_fail:
    adrp x1, fail_digits
    add x1, x1, :lo12:fail_digits
    and x2, x0, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #6]
    lsr x2, x0, #4
    and x2, x2, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #5]
report:
    mov x0, #4
    hlt #0xf000
    adrp x1, exit_block
    add x1, x1, :lo12:exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* uint32_t probe_read8/16/32(uint64_t address),
 * void probe_write8/16/32(uint64_t address, uint32_t value): device
 * register access the compiler cannot fold, omit or merge. */
.balign 16
.globl probe_read8
probe_read8:
    bti c
    ldrb w0, [x0]
    dsb ld
    ret
.balign 16
.globl probe_read16
probe_read16:
    bti c
    ldrh w0, [x0]
    dsb ld
    ret
.balign 16
.globl probe_read32
probe_read32:
    bti c
    ldr w0, [x0]
    dsb ld
    ret
.balign 16
.globl probe_write8
probe_write8:
    bti c
    strb w1, [x0]
    dsb st
    ret
.balign 16
.globl probe_write16
probe_write16:
    bti c
    strh w1, [x0]
    dsb st
    ret
.balign 16
.globl probe_write32
probe_write32:
    bti c
    str w1, [x0]
    dsb st
    ret

/* uint64_t probe_counter(void), uint64_t probe_counter_frequency(void):
 * the architectural counter and its frequency in hertz. */
.balign 16
.globl probe_counter
probe_counter:
    bti c
    isb
    mrs x0, cntpct_el0
    ret
.balign 16
.globl probe_counter_frequency
probe_counter_frequency:
    bti c
    mrs x0, cntfrq_el0
    ret

/* uint64_t probe_work_address(void), uint64_t probe_work_bytes(void):
 * the aligned zeroed work area the network device's rings and frame
 * buffers live in; the device reaches it at the same addresses. */
.balign 16
.globl probe_work_address
probe_work_address:
    bti c
    adrp x0, probe_work
    add x0, x0, :lo12:probe_work
    ret
.balign 16
.globl probe_work_bytes
probe_work_bytes:
    bti c
    mov x0, #WORK_BYTES
    ret

/* uint64_t probe_scratch_address(void), uint64_t probe_scratch_bytes(void):
 * aligned frame scratch the oldest received frame is copied into. */
.balign 16
.globl probe_scratch_address
probe_scratch_address:
    bti c
    adrp x0, probe_scratch
    add x0, x0, :lo12:probe_scratch
    ret
.balign 16
.globl probe_scratch_bytes
probe_scratch_bytes:
    bti c
    mov x0, #SCRATCH_BYTES
    ret

/* The compiler's memory routines, a byte at a time. */
.balign 16
.globl memset
memset:
    bti c
    mov x3, x0
    cbz x2, 2f
1:  strb w1, [x3], #1
    subs x2, x2, #1
    b.ne 1b
2:  ret
.balign 16
.globl memcpy
.globl memmove
memcpy:
memmove:
    bti c
    cbz x2, 4f
    cmp x0, x1
    b.hi 2f
    mov x3, x0
1:  ldrb w4, [x1], #1
    strb w4, [x3], #1
    subs x2, x2, #1
    b.ne 1b
    ret
2:  add x3, x0, x2
    add x1, x1, x2
3:  ldrb w4, [x1, #-1]!
    strb w4, [x3, #-1]!
    subs x2, x2, #1
    b.ne 3b
4:  ret

.section .rodata
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-DEBUG-NETWORK\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16384
probe_stack: .skip STACK_BYTES
probe_stack_end:
.balign 4096
probe_work: .skip WORK_BYTES
.balign 64
probe_scratch: .skip SCRATCH_BYTES
