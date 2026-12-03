/*
 * Bare-metal entry for the live recovery probe on QEMU's `virt` machine
 * (aarch64): one CPU entered at EL1 with the MMU off.  Everything recovery
 * decides is in Probe.swift and the packages it links; this file is the CPU
 * entry, the register accessors, the C memory routines a kernel supplies,
 * the firmware reset and the semihosting calls, which are the harness's way
 * to report and not kernel functionality.
 */
.arch armv8-a

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adrp x0, probe_stack_top
    add x0, x0, :lo12:probe_stack_top
    mov sp, x0
    adrp x0, probe_vectors
    add x0, x0, :lo12:probe_vectors
    msr vbar_el1, x0
    /* Compiled code may use the vector registers for copies. */
    mov x0, #(3 << 20)
    msr cpacr_el1, x0
    isb
    adrp x0, probe_bss_start
    add x0, x0, :lo12:probe_bss_start
    adrp x1, probe_bss_end
    add x1, x1, :lo12:probe_bss_end
1:  cmp x0, x1
    b.hs 2f
    str xzr, [x0], #8
    b 1b
2:  mov x29, #0
    mov x30, #0
    bl recovery_probe_main
    b probe_exit

.text
/* Any exception is a failure of the probe. */
.balign 0x800
probe_vectors:
.rept 16
    .balign 0x80
    mov x0, #3
    b probe_exit
.endr

/* void probe_exit(uint32_t status): leave the emulator with this status. */
.globl probe_exit
probe_exit:
    adrp x1, probe_exit_block
    add x1, x1, :lo12:probe_exit_block
    mov x2, #0x26
    movk x2, #0x2, lsl #16
    str x2, [x1]
    and x0, x0, #0xff
    str x0, [x1, #8]
    mov x0, #0x18
    hlt #0xf000
1:  wfi
    b 1b

/* void probe_put(uint8_t character): one character on the harness's output. */
.globl probe_put
probe_put:
    adrp x1, probe_character
    add x1, x1, :lo12:probe_character
    strb w0, [x1]
    mov x0, #0x03
    hlt #0xf000
    ret

/* void probe_reset(void): reset the machine through firmware (PSCI SYSTEM_RESET). */
.globl probe_reset
probe_reset:
    mov x0, #0x0009
    movk x0, #0x8400, lsl #16
    hvc #0
1:  wfi
    b 1b

/* uint32_t probe_read32(uintptr_t address); void probe_write32(uintptr_t address, uint32_t value) */
.globl probe_read32
probe_read32:
    ldr w0, [x0]
    ret
.globl probe_write32
probe_write32:
    str w1, [x0]
    ret

.globl memset
memset:
    mov x3, x0
1:  cbz x2, 2f
    strb w1, [x3], #1
    sub x2, x2, #1
    b 1b
2:  ret

.globl memcpy
memcpy:
    mov x3, x0
1:  cmp x2, #8
    b.lo 2f
    ldr x4, [x1], #8
    str x4, [x3], #8
    sub x2, x2, #8
    b 1b
2:  cbz x2, 3f
    ldrb w4, [x1], #1
    strb w4, [x3], #1
    sub x2, x2, #1
    b 2b
3:  ret

.globl memmove
memmove:
    cmp x0, x1
    b.ls memcpy
    add x3, x0, x2
    add x1, x1, x2
1:  cbz x2, 2f
    ldrb w4, [x1, #-1]!
    strb w4, [x3, #-1]!
    sub x2, x2, #1
    b 1b
2:  ret

.globl memcmp
memcmp:
1:  cbz x2, 2f
    ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    sub x2, x2, #1
    subs w3, w3, w4
    b.eq 1b
    mov w0, w3
    ret
2:  mov w0, #0
    ret

.bss
.balign 16
probe_exit_block:
    .skip 16
probe_character:
    .skip 16
    .skip 0x40000
probe_stack_top:
