/*
 * Bare-metal harness for Tarwin's aarch64 entropy sources (Tarwin section
 * 5.2, "Random"; decision AA-065), run on QEMU's virt machine.
 *
 * The image starts at EL3 and leaves a firmware stand-in there that
 * implements the Arm TRNG firmware interface (DEN0098): TRNG_VERSION,
 * TRNG_FEATURES and TRNG_RND64, the entropy drawn from the processor's own
 * RNDRRS at EL3.  QEMU has no such firmware of its own.  The stand-in can be
 * told, through the words of `firmware_state`, to answer the ways firmware
 * may: NO_ENTROPY for a number of calls, NOT_SUPPORTED, the same words every
 * time, another version.  Like firmware of the calling convention's first
 * version it overwrites x4-x17 on every return.
 *
 * Probe.swift is the kernel here, at EL2 in the host regime, translation
 * off.  Semihosting is the harness exit path only.
 */
.arch armv8.5-a+rng

.equ STACK_BYTES, 32768
/* firmware_state words. */
.equ FW_VERSION, 0
.equ FW_MODE, 8
.equ FW_BUSY, 16
.equ FW_CALLS, 24
.equ FW_STRAY, 32

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adr x9, el3_vectors
    msr vbar_el3, x9
    /* NS, RES1[5:4], HCE, RW; SMD and TRNDR clear: SMC reaches EL3 and
     * RNDRRS is not trapped. */
    mov x9, #0x531
    msr scr_el3, x9
    msr cptr_el3, xzr
    isb
    mov x9, #0x3c9                /* EL2h, DAIF masked */
    msr spsr_el3, x9
    adr x9, el2_start
    msr elr_el3, x9
    isb
    eret

el2_start:
    adrp x0, probe_boot_stack_end
    add x0, x0, :lo12:probe_boot_stack_end
    mov sp, x0
    mov x29, xzr
    adr x0, probe_vectors
    msr vbar_el2, x0
    /* HCR_EL2 = E2H | TGE | RW. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    isb
    bl probe_main
    cbnz x0, probe_fail
    adr x1, pass_message
    b report

/* void probe_fail(code): report "FAIL <code>" as two letters ('a' is 0),
 * the high and low four bits of the code, and stop. */
.balign 16
.globl probe_fail
probe_fail:
    msr daifset, #0xf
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
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* uint64_t *probe_firmware_state(void) */
.balign 16
.globl probe_firmware_state
probe_firmware_state:
    adrp x0, firmware_state
    add x0, x0, :lo12:firmware_state
    ret

/* uint64_t probe_instruction_features(void): ID_AA64ISAR0_EL1. */
.balign 16
.globl probe_instruction_features
probe_instruction_features:
    mrs x0, id_aa64isar0_el1
    ret

/* uint64_t probe_call_checked(fid, a, b, c, uint64_t results[4]): call
 * tarwin_aarch64_smccc_call with known values in every callee-saved
 * register.  Returns 0, or 1 when one of them or the stack pointer came
 * back different. */
.balign 16
.globl probe_call_checked
probe_call_checked:
    stp x29, x30, [sp, #-112]!
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x9, sp
    str x9, [sp, #96]
    ldr x9, =0x0101010101010101
    mov x10, #19
    mul x19, x9, x10
    add x20, x19, x9
    add x21, x20, x9
    add x22, x21, x9
    add x23, x22, x9
    add x24, x23, x9
    add x25, x24, x9
    add x26, x25, x9
    add x27, x26, x9
    add x28, x27, x9
    add x29, x28, x9
    bl tarwin_aarch64_smccc_call
    mov x0, #0
    ldr x9, =0x0101010101010101
    mov x10, #19
    mul x11, x9, x10
    .irp reg, x19, x20, x21, x22, x23, x24, x25, x26, x27, x28, x29
    cmp \reg, x11
    b.ne 7f
    add x11, x11, x9
    .endr
    mov x9, sp
    ldr x10, [x9, #96]
    cmp x9, x10
    b.eq 8f
7:  mov x0, #1
8:  ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x23, x24, [sp, #48]
    ldp x25, x26, [sp, #64]
    ldp x27, x28, [sp, #80]
    ldp x29, x30, [sp], #112
    ret
    .ltorg

probe_unexpected:
    adr x1, trap_message
    b report

.balign 2048
probe_vectors:
    .rept 16
    .balign 128
    b probe_unexpected
    .endr

/* The firmware stand-in.  It runs with the MMU off and needs no stack. */
.balign 2048
el3_vectors:
    .rept 8
    .balign 128
    b el3_unexpected
    .endr
    .balign 128
    b el3_lower_sync
    .rept 7
    .balign 128
    b el3_unexpected
    .endr

.balign 16
el3_lower_sync:
    mrs x9, esr_el3
    lsr x9, x9, #26
    cmp x9, #0x17                 /* SMC from AArch64 */
    b.ne el3_unexpected
    adrp x10, firmware_state
    add x10, x10, :lo12:firmware_state
    /* Arguments the caller should have passed as zero. */
    orr x11, x4, x5
    orr x11, x11, x6
    orr x11, x11, x7
    ldr x12, [x10, #FW_STRAY]
    orr x12, x12, x11
    str x12, [x10, #FW_STRAY]
    ldr x9, =0x84000050           /* TRNG_VERSION */
    cmp x0, x9
    b.eq el3_version
    ldr x9, =0x84000051           /* TRNG_FEATURES */
    cmp x0, x9
    b.eq el3_features
    ldr x9, =0xc4000053           /* TRNG_RND64 */
    cmp x0, x9
    b.eq el3_random
    mov x0, #-1                   /* NOT_SUPPORTED */
    b el3_return
el3_version:
    ldr x0, [x10, #FW_VERSION]
    b el3_return
el3_features:
    ldr x9, =0xc4000053
    cmp x1, x9
    mov w0, #-1                   /* a 32-bit NOT_SUPPORTED */
    csel x0, xzr, x0, eq
    b el3_return
el3_random:
    ldr x12, [x10, #FW_CALLS]
    add x12, x12, #1
    str x12, [x10, #FW_CALLS]
    ldr x12, [x10, #FW_BUSY]
    cbz x12, 1f
    sub x12, x12, #1
    str x12, [x10, #FW_BUSY]
    b el3_none
1:  ldr x12, [x10, #FW_MODE]
    cmp x12, #1
    b.eq el3_refuse
    cbz x1, el3_invalid
    cmp x1, #192
    b.hi el3_invalid
    cmp x12, #2
    b.eq el3_stuck
    mrs x3, rndrrs                /* bits 63:0 */
    b.eq el3_none
    mrs x2, rndrrs                /* bits 127:64 */
    b.eq el3_none
    mrs x13, rndrrs               /* bits 191:128 */
    b.eq el3_none
    /* Bits at and above the count asked for are zero. */
    mov x15, #1
    cmp x1, #64
    b.hs 2f
    lsl x15, x15, x1
    sub x15, x15, #1
    and x3, x3, x15
    mov x2, xzr
    mov x13, xzr
    b 4f
2:  cmp x1, #128
    b.hs 3f
    sub x16, x1, #64
    lsl x15, x15, x16
    sub x15, x15, #1
    and x2, x2, x15
    mov x13, xzr
    b 4f
3:  cmp x1, #192
    b.eq 4f
    sub x16, x1, #128
    lsl x15, x15, x16
    sub x15, x15, #1
    and x13, x13, x15
4:  mov x1, x13
    mov x0, #0
    b el3_return_results
el3_stuck:
    ldr x3, =0x5a5a5a5a5a5a5a5a
    mov x2, x3
    mov x1, x3
    mov x0, #0
    b el3_return_results
el3_none:
    mov x0, #-3                   /* NO_ENTROPY */
    b el3_return
el3_refuse:
    mov x0, #-1                   /* NOT_SUPPORTED */
    b el3_return
el3_invalid:
    mov x0, #-2                   /* INVALID_PARAMETERS */
el3_return:
    mov x1, #-1
    mov x2, #-1
    mov x3, #-1
el3_return_results:
    .irp n, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17
    mov x\n, #-1
    .endr
    eret

el3_unexpected:
    adr x1, firmware_message
    b report
    .ltorg

.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-ENTROPY\n"
trap_message: .asciz "FAIL unexpected exception\n"
firmware_message: .asciz "FAIL unexpected firmware entry\n"

.section .data
.balign 8
firmware_state:
    .quad 0x10000                 /* version 1.0 */
    .quad 0                       /* mode: 0 entropy, 1 refuse, 2 stuck */
    .quad 0                       /* calls still answered NO_ENTROPY */
    .quad 0                       /* TRNG_RND64 calls seen */
    .quad 0                       /* x4-x7 of every call, ORed */
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16
probe_boot_stack: .skip STACK_BYTES
probe_boot_stack_end:
