/*
 * Bare-metal harness for the loader execution probe on aarch64.
 *
 * QEMU enters at EL2.  This file gives the probe a stack and an exception
 * vector that fails the run; the checks are Probe.swift.  Semihosting is the
 * harness's reporting and exit path, not kernel functionality.
 */
.arch armv8.5-a

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adrp x0, probe_stack_top
    add x0, x0, :lo12:probe_stack_top
    mov sp, x0
    adr x0, probe_vectors
    msr vbar_el2, x0
    /* A process IA key and PACIA/AUTIA enabled: storage-form signing is the
     * real instruction, not a model of it. */
    ldr x0, =0x0f1e2d3c4b5a6978
    msr apiakeylo_el1, x0
    ldr x0, =0x8796a5b4c3d2e1f0
    msr apiakeyhi_el1, x0
    mrs x0, sctlr_el2
    orr x0, x0, #(1 << 31)      /* EnIA */
    msr sctlr_el2, x0
    isb
    adrp x0, probe_image
    add x0, x0, :lo12:probe_image
    adrp x1, probe_image_bytes
    add x1, x1, :lo12:probe_image_bytes
    ldr x1, [x1]
    adrp x2, probe_arena
    add x2, x2, :lo12:probe_arena
    mov x3, #0x1000000
    adrp x4, probe_root
    add x4, x4, :lo12:probe_root
    adrp x5, probe_root_bytes
    add x5, x5, :lo12:probe_root_bytes
    ldr x5, [x5]
    adrp x6, probe_library
    add x6, x6, :lo12:probe_library
    adrp x7, probe_library_bytes
    add x7, x7, :lo12:probe_library_bytes
    ldr x7, [x7]
    /* Arguments nine through twelve are the closure image and its root. */
    sub sp, sp, #32
    adrp x8, probe_closure_image
    add x8, x8, :lo12:probe_closure_image
    str x8, [sp]
    adrp x8, probe_closure_image_bytes
    add x8, x8, :lo12:probe_closure_image_bytes
    ldr x8, [x8]
    str x8, [sp, #8]
    adrp x8, probe_closure_root
    add x8, x8, :lo12:probe_closure_root
    str x8, [sp, #16]
    adrp x8, probe_closure_root_bytes
    add x8, x8, :lo12:probe_closure_root_bytes
    ldr x8, [x8]
    str x8, [sp, #24]
    bl probe_main
    add sp, sp, #32
    cbnz x0, fail
    adr x1, pass_message
    b report
fail:
    adr x1, fail_message
report:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* void probe_write(const char *text): a NUL-terminated line to the host. */
.globl probe_write
probe_write:
    bti c
    mov x1, x0
    mov x0, #4
    hlt #0xf000
    ret

/* uint64_t probe_sign(uint64_t target, uint64_t modifier) */
.globl probe_sign
probe_sign:
    bti c
    pacia x0, x1
    ret

/* uint64_t probe_authenticate(uint64_t pointer, uint64_t modifier) */
.globl probe_authenticate
probe_authenticate:
    bti c
    autia x0, x1
    ret

/* uint64_t probe_instructions(void): instructions executed so far.  run.sh
 * starts QEMU with -icount shift=0, which advances the generic counter by
 * one nanosecond per instruction. */
.globl probe_instructions
probe_instructions:
    bti c
    mrs x0, cntpct_el0
    mrs x1, cntfrq_el0
    mov x2, #0xca00
    movk x2, #0x3b9a, lsl #16   /* 1,000,000,000 */
    mul x0, x0, x2
    udiv x0, x0, x1
    ret

trapped:
    adr x1, trap_message
    b report

.balign 2048
probe_vectors:
    .rept 16
    .balign 128
    b trapped
    .endr

.ltorg

.section .rodata
pass_message: .asciz "LOADER-EXECUTION-PROBE aarch64\n"
fail_message: .asciz "FAIL loader execution probe\n"
trap_message: .asciz "FAIL unexpected exception\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 16
probe_stack_bottom: .skip 1048576
probe_stack_top:
.balign 4096
.globl probe_arena
probe_arena: .skip 16777216
