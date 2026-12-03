/*
 * Bare-metal execution probe for tarwin_aarch64_context_init,
 * tarwin_aarch64_context_switch and the §25.8 process-boundary switch form.
 * It runs at EL2 in QEMU's virt machine and uses semihosting only as the
 * test harness's output and exit mechanism.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.macro LOADQ n
    ldr q\n, [x9, #(16*\n)]
.endm

.macro LOAD_VECTOR pattern
    adr x9, \pattern
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    LOADQ \n
.endr
.endm

.macro VERIFYQ n
    str q\n, [x12]
    ldp x10, x11, [x12]
    ldp x13, x14, [x9, #(16*\n)]
    cmp x10, x13
    b.ne 998f
    cmp x11, x14
    b.ne 998f
.endm

.macro VERIFY_VECTOR pattern
    adr x9, \pattern
    adr x12, vector_scratch
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    VERIFYQ \n
.endr
.endm

.macro VERIFY_INTEGER pattern
    adr x9, \pattern
    ldr x10, [x9, #0]
    cmp x10, x19
    b.ne 998f
    ldr x10, [x9, #8]
    cmp x10, x20
    b.ne 998f
    ldr x10, [x9, #16]
    cmp x10, x21
    b.ne 998f
    ldr x10, [x9, #24]
    cmp x10, x22
    b.ne 998f
    ldr x10, [x9, #32]
    cmp x10, x23
    b.ne 998f
    ldr x10, [x9, #40]
    cmp x10, x24
    b.ne 998f
    ldr x10, [x9, #48]
    cmp x10, x25
    b.ne 998f
    ldr x10, [x9, #56]
    cmp x10, x26
    b.ne 998f
    ldr x10, [x9, #64]
    cmp x10, x27
    b.ne 998f
    ldr x10, [x9, #72]
    cmp x10, x28
    b.ne 998f
    ldr x10, [x9, #80]
    cmp x10, x29
    b.ne 998f
.endm

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    mrs x9, CurrentEL
    cmp x9, #0x8
    b.ne fail_wrong_el
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    adr x0, context_b
    adr x1, thread_stack_top
    adr x2, probe_thread_main
    mov x3, #0x123
    adr x4, thread_shadow_initial
    bl tarwin_aarch64_context_init
    cmp x0, #1
    b.ne fail_init

    bl load_main_state
    adr x0, context_a
    adr x1, context_b
    bl tarwin_aarch64_context_switch

    bl verify_main_state
    cbz x0, fail_verify_main_first

    adr x0, context_a
    adr x1, context_b
    bl tarwin_aarch64_context_switch_process

    bl verify_main_state
    cbz x0, fail_verify_main_second

    adr x9, thread_phase
    ldr x10, [x9]
    cmp x10, #2
    b.ne fail_phase

pass:
    adr x1, pass_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_ok_block
    mov x0, #0x20
    hlt #0xf000
    b .

fail_wrong_el:
    adr x1, wrong_el_message
    b fail_with_message
fail_init:
    adr x1, init_message
    b fail_with_message
fail_verify_main_first:
    adr x1, verify_main_first_message
    b fail_with_message
fail_verify_main_second:
    adr x1, verify_main_second_message
    b fail_with_message
fail_phase:
    adr x1, phase_message
    b fail_with_message
fail_thread_argument:
    adr x1, thread_argument_message
    b fail_with_message
fail_verify_thread:
    adr x1, verify_thread_message
    b fail_with_message
failure:
    adr x1, failure_message
fail_with_message:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_failure_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* The composition-owned symbols referenced by Entry.S.  This probe exercises
 * only thread switching; reaching any of these is a test failure.
 */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b failure

.balign 16
/* No probe step requests thread work: reaching it is a failure. */
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b failure

.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    b failure

.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    b failure

/* First phase: validate the entry argument, install a second complete
 * register/vector state and switch back to the boot context.  Second phase:
 * prove that state resumed exactly, then return through the process-boundary
 * form.  A third resume means scheduler state escaped the two-context test
 * and fails.
 */
.balign 16
probe_thread_main:
    cmp x0, #0x123
    b.ne fail_thread_argument
    adr x9, thread_phase
    mov x10, #1
    str x10, [x9]

    bl load_thread_state
    adr x0, context_b
    adr x1, context_a
    bl tarwin_aarch64_context_switch

    bl verify_thread_state
    cbz x0, fail_verify_thread
    adr x9, thread_phase
    mov x10, #2
    str x10, [x9]

    adr x0, context_b
    adr x1, context_a
    bl tarwin_aarch64_context_switch_process
    b failure

.balign 16
load_main_state:
    adr x9, main_integer_pattern
    ldp x19, x20, [x9, #0]
    ldp x21, x22, [x9, #16]
    ldp x23, x24, [x9, #32]
    ldp x25, x26, [x9, #48]
    ldp x27, x28, [x9, #64]
    ldr x29, [x9, #80]
    LOAD_VECTOR main_vector_pattern
    mov x9, #0x00800000
    msr fpcr, x9
    mov x9, #0xf0000000
    msr fpsr, x9
    ret

.balign 16
verify_main_state:
    VERIFY_INTEGER main_integer_pattern
    VERIFY_VECTOR main_vector_pattern
    mrs x10, fpcr
    mov x11, #0x00800000
    cmp x10, x11
    b.ne 998f
    mrs x10, fpsr
    mov x11, #0xf0000000
    cmp x10, x11
    b.ne 998f
    mov x0, #1
    ret
998:mov x0, xzr
    ret

.balign 16
load_thread_state:
    adr x9, thread_integer_pattern
    ldp x19, x20, [x9, #0]
    ldp x21, x22, [x9, #16]
    ldp x23, x24, [x9, #32]
    ldp x25, x26, [x9, #48]
    ldp x27, x28, [x9, #64]
    ldr x29, [x9, #80]
    LOAD_VECTOR thread_vector_pattern
    mov x9, #0x00400000
    msr fpcr, x9
    mov x9, #0x50000000
    msr fpsr, x9
    ret

.balign 16
verify_thread_state:
    VERIFY_INTEGER thread_integer_pattern
    VERIFY_VECTOR thread_vector_pattern
    mrs x10, fpcr
    mov x11, #0x00400000
    cmp x10, x11
    b.ne 998f
    mrs x10, fpsr
    mov x11, #0x50000000
    cmp x10, x11
    b.ne 998f
    mov x0, #1
    ret
998:mov x0, xzr
    ret

.section .rodata,"a",%progbits
.balign 8
main_integer_pattern:
    .quad 0x1919191919191919, 0x2020202020202020
    .quad 0x2121212121212121, 0x2222222222222222
    .quad 0x2323232323232323, 0x2424242424242424
    .quad 0x2525252525252525, 0x2626262626262626
    .quad 0x2727272727272727, 0x2828282828282828
    .quad 0x2929292929292929

thread_integer_pattern:
    .quad 0xa919a919a919a919, 0xb020b020b020b020
    .quad 0xc121c121c121c121, 0xd222d222d222d222
    .quad 0xe323e323e323e323, 0xf424f424f424f424
    .quad 0x9525952595259525, 0x8626862686268626
    .quad 0x7727772777277727, 0x6828682868286828
    .quad 0x5929592959295929

.balign 16
main_vector_pattern:
    .quad 0x0000000000000000, 0x1000000000000000
    .quad 0x0000000000000001, 0x1000000000000001
    .quad 0x0000000000000002, 0x1000000000000002
    .quad 0x0000000000000003, 0x1000000000000003
    .quad 0x0000000000000004, 0x1000000000000004
    .quad 0x0000000000000005, 0x1000000000000005
    .quad 0x0000000000000006, 0x1000000000000006
    .quad 0x0000000000000007, 0x1000000000000007
    .quad 0x0000000000000008, 0x1000000000000008
    .quad 0x0000000000000009, 0x1000000000000009
    .quad 0x000000000000000a, 0x100000000000000a
    .quad 0x000000000000000b, 0x100000000000000b
    .quad 0x000000000000000c, 0x100000000000000c
    .quad 0x000000000000000d, 0x100000000000000d
    .quad 0x000000000000000e, 0x100000000000000e
    .quad 0x000000000000000f, 0x100000000000000f
    .quad 0x0000000000000010, 0x1000000000000010
    .quad 0x0000000000000011, 0x1000000000000011
    .quad 0x0000000000000012, 0x1000000000000012
    .quad 0x0000000000000013, 0x1000000000000013
    .quad 0x0000000000000014, 0x1000000000000014
    .quad 0x0000000000000015, 0x1000000000000015
    .quad 0x0000000000000016, 0x1000000000000016
    .quad 0x0000000000000017, 0x1000000000000017
    .quad 0x0000000000000018, 0x1000000000000018
    .quad 0x0000000000000019, 0x1000000000000019
    .quad 0x000000000000001a, 0x100000000000001a
    .quad 0x000000000000001b, 0x100000000000001b
    .quad 0x000000000000001c, 0x100000000000001c
    .quad 0x000000000000001d, 0x100000000000001d
    .quad 0x000000000000001e, 0x100000000000001e
    .quad 0x000000000000001f, 0x100000000000001f

thread_vector_pattern:
    .quad 0x5555000000000000, 0xaaaa000000000000
    .quad 0x5555000000000001, 0xaaaa000000000001
    .quad 0x5555000000000002, 0xaaaa000000000002
    .quad 0x5555000000000003, 0xaaaa000000000003
    .quad 0x5555000000000004, 0xaaaa000000000004
    .quad 0x5555000000000005, 0xaaaa000000000005
    .quad 0x5555000000000006, 0xaaaa000000000006
    .quad 0x5555000000000007, 0xaaaa000000000007
    .quad 0x5555000000000008, 0xaaaa000000000008
    .quad 0x5555000000000009, 0xaaaa000000000009
    .quad 0x555500000000000a, 0xaaaa00000000000a
    .quad 0x555500000000000b, 0xaaaa00000000000b
    .quad 0x555500000000000c, 0xaaaa00000000000c
    .quad 0x555500000000000d, 0xaaaa00000000000d
    .quad 0x555500000000000e, 0xaaaa00000000000e
    .quad 0x555500000000000f, 0xaaaa00000000000f
    .quad 0x5555000000000010, 0xaaaa000000000010
    .quad 0x5555000000000011, 0xaaaa000000000011
    .quad 0x5555000000000012, 0xaaaa000000000012
    .quad 0x5555000000000013, 0xaaaa000000000013
    .quad 0x5555000000000014, 0xaaaa000000000014
    .quad 0x5555000000000015, 0xaaaa000000000015
    .quad 0x5555000000000016, 0xaaaa000000000016
    .quad 0x5555000000000017, 0xaaaa000000000017
    .quad 0x5555000000000018, 0xaaaa000000000018
    .quad 0x5555000000000019, 0xaaaa000000000019
    .quad 0x555500000000001a, 0xaaaa00000000001a
    .quad 0x555500000000001b, 0xaaaa00000000001b
    .quad 0x555500000000001c, 0xaaaa00000000001c
    .quad 0x555500000000001d, 0xaaaa00000000001d
    .quad 0x555500000000001e, 0xaaaa00000000001e
    .quad 0x555500000000001f, 0xaaaa00000000001f

pass_message: .asciz "AARCH64-CONTEXT-SWITCH-TWO-THREADS\n"
failure_message: .asciz "AARCH64-CONTEXT-SWITCH-FAILED\n"
wrong_el_message: .asciz "AARCH64-CONTEXT-SWITCH-NOT-EL2\n"
init_message: .asciz "AARCH64-CONTEXT-SWITCH-INIT-FAILED\n"
verify_main_first_message: .asciz "AARCH64-CONTEXT-SWITCH-MAIN-FIRST-MISMATCH\n"
verify_main_second_message: .asciz "AARCH64-CONTEXT-SWITCH-MAIN-SECOND-MISMATCH\n"
phase_message: .asciz "AARCH64-CONTEXT-SWITCH-PHASE-MISMATCH\n"
thread_argument_message: .asciz "AARCH64-CONTEXT-SWITCH-THREAD-ARGUMENT\n"
verify_thread_message: .asciz "AARCH64-CONTEXT-SWITCH-THREAD-MISMATCH\n"
.balign 8
exit_ok_block: .quad 0x20026, 0
exit_failure_block: .quad 0x20026, 1

.section .bss,"aw",%nobits
.balign 16
context_a: .space TARWIN_CONTEXT_SIZE
context_b: .space TARWIN_CONTEXT_SIZE
thread_shadow_initial: .space 16
thread_phase: .space 8
vector_scratch: .space 16
.balign 16
.space 32768
thread_stack_top:
.space 32768
boot_stack_top:

