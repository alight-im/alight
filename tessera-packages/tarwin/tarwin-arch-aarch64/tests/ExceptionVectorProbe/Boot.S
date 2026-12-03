/*
 * Bare-metal execution probe for Tarwin's real aarch64 exception-vector entry
 * and exit paths. It runs at EL2 on QEMU's virt machine. Semihosting is only
 * the harness output/exit mechanism; the code under test is Entry.S.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1                 /* Current-EL exceptions use SPx. */
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    /* Publish the exact four-word TPIDR_EL1 control block consumed by the
     * vector entry: exception-stack top, zero nesting, no user GCS gate and
     * no MTE gate.
     */
    adr x9, percpu_control
    adr x10, exception_stack_top
    str x10, [x9, #TARWIN_PERCPU_EXCEPTION_TOP]
    str xzr, [x9, #TARWIN_PERCPU_EXCEPTION_NESTING]
    str xzr, [x9, #TARWIN_PERCPU_USER_GCS]
    str xzr, [x9, #TARWIN_PERCPU_MTE]
    str xzr, [x9, #TARWIN_PERCPU_SPECULATION]
    msr tpidr_el1, x9

    adr x0, tarwin_aarch64_vectors
    bl tarwin_aarch64_install_exception_vectors
    cmp x0, #1
    b.ne fail_install

    /* Install recognizable callee-owned integer and vector state, then take
     * an architecturally undefined-instruction synchronous exception. The
     * dispatcher skips that instruction by advancing frame ELR.
     */
    mov x19, #0x1901
    movk x19, #0x5441, lsl #16
    movk x19, #0x5257, lsl #32
    movk x19, #0x4e49, lsl #48
    mov x20, #0x2002
    movk x20, #0x5645, lsl #16
    movk x20, #0x4354, lsl #32
    movk x20, #0x4f52, lsl #48
    mov x21, #0x103
    mov x22, #0x104
    mov x23, #0x105
    mov x29, #0x106
    adr x9, vector_pattern
    ldr q0, [x9]
    ldr q1, [x9, #16]

    udf #0

    /* The return path must have restored the interrupted kernel SP and every
     * sampled integer/vector register exactly, and must have balanced the
     * exception-stack nesting count through the nested exception.
     */
    adr x9, boot_stack_top
    cmp sp, x9
    b.ne fail_restore
    mov x10, #0x1901
    movk x10, #0x5441, lsl #16
    movk x10, #0x5257, lsl #32
    movk x10, #0x4e49, lsl #48
    cmp x19, x10
    b.ne fail_restore
    mov x10, #0x2002
    movk x10, #0x5645, lsl #16
    movk x10, #0x4354, lsl #32
    movk x10, #0x4f52, lsl #48
    cmp x20, x10
    b.ne fail_restore
    cmp x21, #0x103
    b.ne fail_restore
    cmp x22, #0x104
    b.ne fail_restore
    cmp x23, #0x105
    b.ne fail_restore
    cmp x29, #0x106
    b.ne fail_restore

    adr x9, vector_scratch
    str q0, [x9]
    str q1, [x9, #16]
    ldp x10, x11, [x9]
    ldp x12, x13, [x9, #16]
    adr x14, vector_pattern
    ldp x15, x16, [x14]
    cmp x10, x15
    b.ne fail_restore
    cmp x11, x16
    b.ne fail_restore
    ldp x15, x16, [x14, #16]
    cmp x12, x15
    b.ne fail_restore
    cmp x13, x16
    b.ne fail_restore

    mrs x9, tpidr_el1
    ldr x10, [x9, #8]
    cbnz x10, fail_nesting
    adr x9, dispatch_depth
    ldr x10, [x9]
    cmp x10, #2
    b.ne fail_nesting
    adr x9, nested_done
    ldr x10, [x9]
    cmp x10, #1
    b.ne fail_nesting

pass:
    adr x1, pass_message
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

fail_install:
    adr x1, install_message
    b fail_with_message
fail_restore:
    adr x1, restore_message
    b fail_with_message
fail_nesting:
    adr x1, nesting_message
    b fail_with_message
fail_dispatch:
    adr x1, dispatch_message
fail_with_message:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* Composition-supplied dispatcher used only by this probe. x0 is the frame
 * and x1 the architectural vector-table slot. The first UDF nests once; both
 * frames advance ELR by one instruction. No callee-owned register is used.
 */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    cmp x1, #4                    /* current EL using SPx, synchronous */
    b.ne fail_dispatch
    mrs x9, tpidr_el1
    ldr x10, [x9, #8]
    adr x11, dispatch_depth
    ldr x12, [x11]
    cbz x12, dispatch_outer
    cmp x12, #1
    b.ne fail_dispatch

    /* Nested frame: nesting is two and the frame is below the outer frame
     * on the same per-CPU exception stack.
     */
    cmp x10, #2
    b.ne fail_dispatch
    adr x13, outer_frame
    ldr x14, [x13]
    cmp x0, x14
    b.hs fail_dispatch
    mov x14, #1
    adr x13, nested_done
    str x14, [x13]
    b dispatch_skip_and_return

dispatch_outer:
    cmp x10, #1
    b.ne fail_dispatch
    mov x14, #1
    str x14, [x11]
    adr x13, outer_frame
    str x0, [x13]
    udf #0
    /* The nested dispatcher returned here. Record completion of the outer
     * frame too, then skip the outer UDF in its interrupted context.
     */
    adr x11, dispatch_depth
    ldr x12, [x11]
    cmp x12, #1
    b.ne fail_dispatch
    mov x14, #2
    str x14, [x11]

dispatch_skip_and_return:
    ldr x9, [x0, #256]            /* ArmTrapLayout.elr */
    add x9, x9, #4
    str x9, [x0, #256]
    ret

/* Entry.S also references these composition symbols. This probe never enters
 * them; reaching one is a harness failure.
 */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    b fail_dispatch
.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    b fail_dispatch
.balign 16
/* No probe step requests thread work: reaching it is a failure. */
.globl tarwin_aarch64_thread_work
.set tarwin_aarch64_thread_work, tarwin_kernel_thread_exit
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    b fail_dispatch

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-EXCEPTION-VECTOR-NESTED\n"
install_message: .asciz "AARCH64-EXCEPTION-INSTALL-FAILED\n"
restore_message: .asciz "AARCH64-EXCEPTION-RESTORE-FAILED\n"
nesting_message: .asciz "AARCH64-EXCEPTION-NESTING-FAILED\n"
dispatch_message: .asciz "AARCH64-EXCEPTION-DISPATCH-FAILED\n"
.balign 16
vector_pattern:
    .quad 0x1122334455667788, 0x99aabbccddeeff00
    .quad 0x0123456789abcdef, 0xfedcba9876543210
.balign 8
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
dispatch_depth: .space 8
nested_done: .space 8
outer_frame: .space 8
vector_scratch: .space 32
.balign 16
.space 4096
boot_stack_top:
.balign 16
.space 8192
exception_stack_top:
