/*
 * Bare-metal harness for the native hit probe on aarch64: one CPU of QEMU's
 * virt machine at EL1, translation off, interrupts masked.
 *
 * Probe.swift is the kernel here. This file holds what Swift cannot say:
 * the reset code, the synchronous-exception vector that plays the
 * architecture port's trap handler, and hand-written probe texts that do
 * what no verified probe does. Semihosting is the harness's reporting path.
 */
.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adrp x0, harness_stack_top
    add x0, x0, :lo12:harness_stack_top
    mov sp, x0
    mov x29, xzr
    adrp x0, vectors
    add x0, x0, :lo12:vectors
    msr vbar_el1, x0
    isb
    bl probe_main
    cbnz x0, 1f
    adr x1, pass_message
    bl write
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
1:  adr x1, fail_message
    bl write
    adr x1, fail_block
    mov x0, #0x20
    hlt #0xf000
    b .

write:
    mov x0, #4
    hlt #0xf000
    ret

/* void harness_write(const char *text) */
.balign 16
.globl harness_write
harness_write:
    mov x1, x0
    b write

/* void harness_sync_text(start, bytes): make stored instructions the ones
 * that execute. */
.balign 16
.globl harness_sync_text
harness_sync_text:
    add x1, x0, x1
1:  ic ivau, x0
    add x0, x0, #4
    cmp x0, x1
    b.lo 1b
    dsb ish
    isb
    ret

/* Shadow-stack machine evidence is rv64-only in this harness: answer absent
 * here so the shared kernel never enters hits in shadow mode. */
.balign 16
.globl harness_shadow_stack
harness_shadow_stack:
    mov x0, xzr
    ret
.balign 16
.globl harness_ssp
harness_ssp:
    brk #0x1

/* uint64_t harness_foreign_trap(void): kernel code that traps. The handler
 * steps over the instruction, so it returns 9. Also copied as an image. */
.balign 16
.globl harness_foreign_trap
.globl harness_foreign_trap_end
harness_foreign_trap:
    udf #0
    mov x0, #9
    ret
harness_foreign_trap_end:

/* The probe texts. Each is position independent. */
.balign 16
.globl blob_returns
.globl blob_returns_end
blob_returns:
    mov x0, #7
    ret
blob_returns_end:

/* Clobber every callee-saved register, move the stack pointer, trap. */
.balign 16
.globl blob_traps
.globl blob_traps_end
blob_traps:
    mov x19, #0
    mov x20, #0
    mov x21, #0
    mov x22, #0
    mov x23, #0
    mov x24, #0
    mov x25, #0
    mov x26, #0
    mov x27, #0
    mov x28, #0
    mov x29, #0
    mov x30, #0
    sub sp, sp, #64
    udf #0
blob_traps_end:

/* A store to an address no memory answers at. */
.balign 16
.globl blob_stores
.globl blob_stores_end
blob_stores:
    mov x9, #0xffff000000000000
    str x9, [x9]
    ret
blob_stores_end:

/* Call the function the trace record's first word names (lane 1), return
 * its second (lane 2); lane zero is the record's word count. */
.balign 16
.globl blob_calls
.globl blob_calls_end
blob_calls:
    stp x29, x30, [sp, #-32]!
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x0, #8]
    blr x9
    ldr x0, [x19, #16]
    ldr x19, [sp, #16]
    ldp x29, x30, [sp], #32
    ret
blob_calls_end:

.balign 16
.globl blob_calls_then_traps
.globl blob_calls_then_traps_end
blob_calls_then_traps:
    stp x29, x30, [sp, #-32]!
    str x19, [sp, #16]
    mov x19, x0
    ldr x9, [x0, #8]
    blr x9
    udf #0
blob_calls_then_traps_end:

/* The trap handler: ask Probe.swift (which asks the probe package) what the
 * trap is. 1: resume at the given program counter with the given first
 * argument. 0: not a probe's; step over the instruction. Otherwise stop. */
.balign 16
synchronous:
    sub sp, sp, #192
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    stp x8, x9, [sp, #64]
    stp x10, x11, [sp, #80]
    stp x12, x13, [sp, #96]
    stp x14, x15, [sp, #112]
    stp x16, x17, [sp, #128]
    stp x18, x30, [sp, #144]
    mrs x0, elr_el1
    add x1, sp, #160
    bl harness_trap
    cmp x0, #1
    b.eq 1f
    cbnz x0, unexpected
    mrs x9, elr_el1
    add x9, x9, #4
    msr elr_el1, x9
    b 2f
1:  ldr x9, [sp, #160]
    msr elr_el1, x9
    ldr x9, [sp, #168]
    str x9, [sp, #0]
    mrs x9, spsr_el1
    bic x9, x9, #(3 << 10)      /* BTYPE: the landing is not a branch target */
    msr spsr_el1, x9
2:  ldp x0, x1, [sp, #0]
    ldp x2, x3, [sp, #16]
    ldp x4, x5, [sp, #32]
    ldp x6, x7, [sp, #48]
    ldp x8, x9, [sp, #64]
    ldp x10, x11, [sp, #80]
    ldp x12, x13, [sp, #96]
    ldp x14, x15, [sp, #112]
    ldp x16, x17, [sp, #128]
    ldp x18, x30, [sp, #144]
    add sp, sp, #192
    eret

unexpected:
    adr x1, trap_message
    bl write
    adr x1, fail_block
    mov x0, #0x20
    hlt #0xf000
    b .

.balign 2048
vectors:
    .rept 4
    .balign 128
    b unexpected
    .endr
    .balign 128
    b synchronous               /* current EL, SP_ELx, synchronous */
    .rept 11
    .balign 128
    b unexpected
    .endr

.balign 8
exit_block: .quad 0x20026, 0
fail_block: .quad 0x20026, 1
pass_message: .asciz "NATIVE-HIT-PROBE aarch64\n"
fail_message: .asciz "FAIL native hit probe\n"
trap_message: .asciz "FAIL unexpected exception\n"

.section .bss,"aw",%nobits
.balign 16
    .skip 262144
harness_stack_top:
