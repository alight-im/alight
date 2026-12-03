/* Bare-metal probe for the §6.7 control-flow-integrity initialization.  The
 * boot entry shim must install nonzero machine-wide PAC keys derived from the
 * TBIB seed and enable every kernel key class plus BTI before the first
 * composition code runs.  This probe proves key-register installation matches
 * the published storage, proves the SCTLR_EL2 enable bits read back, executes
 * a sign/authenticate round trip with the active keys, and proves an indirect
 * call lands cleanly on a padded target with BTI enforcement live.
 */
.arch armv8.5-a
.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    adr x0, tbib_storage
    b tarwin_aarch64_kernel_entry

.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    /* Key registers read back exactly the derived storage, all ten words. */
    adrp x16, tarwin_aarch64_pac_key_storage
    add x16, x16, :lo12:tarwin_aarch64_pac_key_storage
    mrs x8, apiakeylo_el1
    ldr x9, [x16, #0]
    cmp x8, x9
    b.ne fail
    mrs x8, apiakeyhi_el1
    ldr x9, [x16, #8]
    cmp x8, x9
    b.ne fail
    mrs x8, apibkeylo_el1
    ldr x9, [x16, #16]
    cmp x8, x9
    b.ne fail
    mrs x8, apibkeyhi_el1
    ldr x9, [x16, #24]
    cmp x8, x9
    b.ne fail
    mrs x8, apdakeylo_el1
    ldr x9, [x16, #32]
    cmp x8, x9
    b.ne fail
    mrs x8, apdakeyhi_el1
    ldr x9, [x16, #40]
    cmp x8, x9
    b.ne fail
    mrs x8, apdbkeylo_el1
    ldr x9, [x16, #48]
    cmp x8, x9
    b.ne fail
    mrs x8, apdbkeyhi_el1
    ldr x9, [x16, #56]
    cmp x8, x9
    b.ne fail
    mrs x8, apgakeylo_el1
    ldr x9, [x16, #64]
    cmp x8, x9
    b.ne fail
    mrs x8, apgakeyhi_el1
    ldr x9, [x16, #72]
    cmp x8, x9
    b.ne fail

    /* Key material must not be constant repetition: derivation diffuses the
     * seed, so no two adjacent words of one key are equal.
     */
    ldp x8, x9, [x16, #0]
    cmp x8, x9
    b.eq fail

    /* The derived storage is exactly the reference derivation of the probe
     * seed: these ten words were computed independently of the assembly, so
     * equality proves the cross-language key contract rather than a property
     * of the implementation itself.
     */
    adr x17, expected_key_words
    mov x15, #10
2:  ldr x8, [x16], #8
    ldr x9, [x17], #8
    cmp x8, x9
    b.ne fail
    subs x15, x15, #1
    b.ne 2b

    /* SCTLR_EL2 carries every kernel key-class enable and BT. */
    mrs x10, sctlr_el2
    ldr x11, =(1 << 36) | (1 << 31) | (1 << 30) | (1 << 27) | (1 << 26)
    and x12, x10, x11
    cmp x12, x11
    b.ne fail

    /* Sign and authenticate round trip with the active instruction key: the
     * authenticated result is exactly the input, and signing actually changed
     * the value for this fixed seed, so the test cannot pass vacuously.
     */
    ldr x9, =0x0000004000880000
    mov x10, #0x3456
    movk x10, #0x1234, lsl #16
    mov x20, x9
    pacia x9, x10
    mov x21, x9
    autia x9, x10
    cmp x9, x20
    b.ne fail
    cmp x21, x20
    b.eq fail

    /* BTI is live: an indirect call must land on a padded target. */
    adr x19, padded_indirect_target
    mov x0, #0x77
    blr x19
    cmp x0, #0x78
    b.ne fail

    adr x1, pass_message
    b finish
fail:
    adr x1, failure_message
finish:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Indirect-call target carrying the architected call pad. */
.balign 16
padded_indirect_target:
    bti c
    add x0, x0, #1
    ret

.balign 16
/* No probe step requests thread work: reaching it is a failure. */
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail

.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    b fail

.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    b fail

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-CONTROL-FLOW-INTEGRITY\n"
failure_message: .asciz "AARCH64-CONTROL-FLOW-FAILED\n"
.balign 8
expected_key_words:
    .quad 0x1e98ad2dbbda830e, 0x92e8781794bc678f
    .quad 0x58c48f8262438e97, 0xd629f1116b0347c6
    .quad 0x6a711ae6d31d8eb4, 0xa5904a144ba00c13
    .quad 0x2ee0b9b63ae57a63, 0x2c54c2ba67b44a61
    .quad 0xa7274646ead25eae, 0xc28f7f8c01a57351
exit_block: .quad 0x20026, 0

.section .data,"aw",%progbits
.balign 4096
tbib_storage:
    .space 96
    .quad 0x0123456789abcdef, 0xfedcba9876543210
    .quad 0x0f1e2d3c4b5a6978, 0x87a695b4c3d2e1f0
    .quad 0xdeadbeefcafebabe, 0x1234567890abcdef
    .quad 0xa5a5a5a5a5a5a5a5, 0x5a5a5a5a5a5a5a5a
    .space 4096 - 96 - 64
