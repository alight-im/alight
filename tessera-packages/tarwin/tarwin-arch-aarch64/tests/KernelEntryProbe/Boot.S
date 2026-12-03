/* Positive bare-metal probe for tarwin_aarch64_kernel_entry. QEMU supplies
 * the architectural entry state; the probe substitutes an aligned test TBIB
 * address and proves the composition entry point receives exactly that value.
 */
.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    adr x0, tbib_storage
    b tarwin_aarch64_kernel_entry

.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    adr x9, tbib_storage
    cmp x0, x9
    b.ne fail
    adrp x10, tarwin_aarch64_boot_stack_top
    add x10, x10, :lo12:tarwin_aarch64_boot_stack_top
    cmp sp, x10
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
pass_message: .asciz "AARCH64-KERNEL-ENTRY-TBIB-AND-STACK\n"
failure_message: .asciz "AARCH64-KERNEL-ENTRY-FAILED\n"
.balign 8
exit_block: .quad 0x20026, 0

/* The entry shim refuses an all-zero entropy seed, so the probe block is
 * data with nonzero seed words at the Appendix A.1 offset rather than bss.
 */
.section .data,"aw",%progbits
.balign 4096
tbib_storage:
    .space 96
    .quad 0x0123456789abcdef, 0xfedcba9876543210
    .quad 0x0f1e2d3c4b5a6978, 0x87a695b4c3d2e1f0
    .quad 0xdeadbeefcafebabe, 0x1234567890abcdef
    .quad 0xa5a5a5a5a5a5a5a5, 0x5a5a5a5a5a5a5a5a
    .space 4096 - 96 - 64
