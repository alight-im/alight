/* Bare-metal PSCI secondary-entry probe. The boot CPU starts CPU 1 through
 * the real tarwin_psci_smc conduit and tarwin_aarch64_secondary_entry. The
 * secondary validates its decoded handoff, raw MPIDR affinity and stack before
 * reporting success.
 */
.arch armv8.5-a
.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    adrp x9, handoff
    add x9, x9, :lo12:handoff
    adrp x10, secondary_stack_top
    add x10, x10, :lo12:secondary_stack_top
    mov x11, #0x123
    stp x10, x11, [x9]
    adrp x12, key_block
    add x12, x12, :lo12:key_block
    stp x12, xzr, [x9, #16]

    mov x0, #3                   /* PSCI CPU_ON (SMC64): 0xc4000003. */
    movk x0, #0xc400, lsl #16
    mov x1, #1                   /* QEMU virt CPU 1 affinity. */
    adrp x2, tarwin_aarch64_secondary_entry
    add x2, x2, :lo12:tarwin_aarch64_secondary_entry
    mov x3, x9
    bl tarwin_psci_smc
    cbnz x0, fail_boot

    movz x19, #0x4240, lsl #16
    movk x19, #0x9896
wait_secondary:
    adrp x9, secondary_phase
    add x9, x9, :lo12:secondary_phase
    ldar x10, [x9]
    cbnz x10, pass_boot
    subs x19, x19, #1
    b.ne wait_secondary
    b fail_boot

pass_boot:
    adr x1, pass_message
    b finish
fail_boot:
    adr x1, failure_message
    b finish

.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    cmp x0, #0x123
    b.ne fail_secondary
    adrp x9, handoff
    add x9, x9, :lo12:handoff
    cmp x2, x9
    b.ne fail_secondary
    and x10, x1, #0xffffff
    cmp x10, #1
    b.ne fail_secondary
    adrp x11, secondary_stack_top
    add x11, x11, :lo12:secondary_stack_top
    cmp sp, x11
    b.ne fail_secondary

    /* The §6.7 key installation must have happened before this first kernel
     * code: every key register reads back exactly the handoff block words.
     */
    adrp x9, key_block
    add x9, x9, :lo12:key_block
    ldp x10, x11, [x9, #0]
    mrs x12, apiakeylo_el1
    cmp x10, x12
    b.ne fail_secondary
    mrs x12, apiakeyhi_el1
    cmp x11, x12
    b.ne fail_secondary
    ldp x10, x11, [x9, #64]
    mrs x12, apgakeylo_el1
    cmp x10, x12
    b.ne fail_secondary
    mrs x12, apgakeyhi_el1
    cmp x11, x12
    b.ne fail_secondary
    mrs x12, sctlr_el2
    ldr x13, =(1 << 36) | (1 << 31) | (1 << 30) | (1 << 27) | (1 << 26)
    and x14, x12, x13
    cmp x14, x13
    b.ne fail_secondary

    adrp x9, secondary_phase
    add x9, x9, :lo12:secondary_phase
    mov x10, #1
    stlr x10, [x9]
1:  wfe
    b 1b

fail_secondary:
    adrp x9, secondary_failed
    add x9, x9, :lo12:secondary_failed
    mov x10, #1
    stlr x10, [x9]
1:  wfe
    b 1b

finish:
    adrp x9, secondary_failed
    add x9, x9, :lo12:secondary_failed
    ldar x10, [x9]
    cbnz x10, secondary_failure_message
print_and_exit:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .
secondary_failure_message:
    adr x1, secondary_failure_message_text
    b print_and_exit

.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b fail_boot
.balign 16
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail_boot
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    b fail_boot

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-SECONDARY-ENTRY-PSCI\n"
failure_message: .asciz "AARCH64-SECONDARY-ENTRY-FAILED\n"
secondary_failure_message_text: .asciz "AARCH64-SECONDARY-ENTRY-BAD-HANDOFF\n"
.balign 8
exit_block: .quad 0x20026, 0

.section .data,"aw",%progbits
.balign 8
key_block:
    .quad 0x1111111111111111, 0x2222222222222222
    .quad 0x3333333333333333, 0x4444444444444444
    .quad 0x5555555555555555, 0x6666666666666666
    .quad 0x7777777777777777, 0x8888888888888888
    .quad 0x9999999999999999, 0xaaaaaaaaaaaaaaaa

.section .bss,"aw",%nobits
.balign 32
handoff: .space 32
secondary_phase: .space 8
secondary_failed: .space 8
.balign 16
.space 4096
secondary_stack_top:
.space 4096
boot_stack_top:
