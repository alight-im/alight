/*
 * Bare-metal execution probe for the Tarwin §18.4/§25.8 user-to-kernel
 * branch-history mitigation in Entry.S. It boots at EL3 on QEMU's virt
 * machine so that a real SMCCC conduit exists: the EL3 handler below answers
 * SMCCC_ARCH_WORKAROUND_3, counts the calls and deliberately destroys x0...x3
 * as SMCCC permits. The kernel side runs at EL2 with HCR_EL2.{E2H,TGE} and
 * takes system calls from EL0 once per mitigation form. Semihosting is only
 * the harness output/exit mechanism.
 */

#include "../../Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"

.equ FRAME_X8, 64
.equ FRAME_ELR, 256
.equ FRAME_SPSR, 264
.equ STAGES, 5

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adr x9, el3_vectors
    msr vbar_el3, x9
    msr cptr_el3, xzr
    mov x9, #0x531                /* NS, RES1[5:4], HCE, RW; SMD clear */
    msr scr_el3, x9
    mov x9, #0x3c9                /* EL2h, DAIF masked */
    msr spsr_el3, x9
    adr x9, el2_start
    msr elr_el3, x9
    isb
    eret

el2_start:
    msr spsel, #1
    adr x9, boot_stack_top
    mov sp, x9
    mov fp, xzr

    mov x9, #(1 << 34)            /* E2H */
    orr x9, x9, #(1 << 27)        /* TGE */
    orr x9, x9, #(1 << 31)        /* RW */
    msr hcr_el2, x9
    isb
    mov x9, #(3 << 20)            /* CPACR-format CPTR_EL2: FP/SIMD untrapped */
    msr cptr_el2, x9
    isb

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

next_stage:
    adr x9, boot_stack_top
    mov sp, x9
    mrs x9, tpidr_el1
    ldr x10, [x9, #TARWIN_PERCPU_EXCEPTION_NESTING]
    cbnz x10, fail_nesting
    adr x11, stage
    ldr x12, [x11]
    cmp x12, #STAGES
    b.hs same_el_check
    adr x13, stage_words
    ldr x14, [x13, x12, lsl #3]
    str x14, [x9, #TARWIN_PERCPU_SPECULATION]

    adr x9, user_stack_top
    msr sp_el0, x9
    mov x9, #0x3c0                /* EL0t, DAIF masked */
    msr spsr_el2, x9
    adr x9, user_code
    msr elr_el2, x9
    isb
    eret

stage_done:
    adr x11, stage
    ldr x12, [x11]
    add x12, x12, #1
    str x12, [x11]
    b next_stage

same_el_check:
    /* Every form ran exactly one checked system call, and only the firmware
     * form reached EL3: one call for the check and one for the stage exit.
     */
    adr x9, check_count
    ldr x10, [x9]
    cmp x10, #STAGES
    b.ne fail_count
    adr x9, smc_count
    ldr x10, [x9]
    cmp x10, #2
    b.ne fail_count

    /* The firmware word is still published. A same-EL exception carries no
     * user-trained history and must not call firmware.
     */
    udf #0
    adr x9, smc_count
    ldr x10, [x9]
    cmp x10, #2
    b.ne fail_same_el
    adr x9, same_el_count
    ldr x10, [x9]
    cmp x10, #1
    b.ne fail_same_el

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
fail_nesting:
    adr x1, nesting_message
    b fail_with_message
fail_count:
    adr x1, count_message
    b fail_with_message
fail_same_el:
    adr x1, same_el_message
    b fail_with_message
fail_user:
    adr x1, user_message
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

/* EL0 program. Every general register the entry or firmware could disturb
 * holds a distinct value across a system call; x8 selects the request:
 * 1 check the saved frame, 2 stage finished, 3 a register came back changed.
 */
.macro USER_LOAD reg, value
    mov \reg, #\value
    movk \reg, #0x5a5a, lsl #32
.endm
.macro USER_CHECK reg, value
    mov x18, #\value
    movk x18, #0x5a5a, lsl #32
    cmp \reg, x18
    b.ne user_mismatch
.endm
.balign 16
user_code:
    USER_LOAD x0, 0x1000
    USER_LOAD x1, 0x1001
    USER_LOAD x2, 0x1002
    USER_LOAD x3, 0x1003
    USER_LOAD x4, 0x1004
    USER_LOAD x5, 0x1005
    USER_LOAD x6, 0x1006
    USER_LOAD x7, 0x1007
    mov x8, #1
    USER_LOAD x9, 0x1009
    USER_LOAD x10, 0x100a
    USER_LOAD x11, 0x100b
    USER_LOAD x12, 0x100c
    USER_LOAD x13, 0x100d
    USER_LOAD x14, 0x100e
    USER_LOAD x15, 0x100f
    USER_LOAD x16, 0x1010
    USER_LOAD x17, 0x1011
    USER_LOAD x30, 0x101e
    svc #0
    USER_CHECK x0, 0x1000
    USER_CHECK x1, 0x1001
    USER_CHECK x2, 0x1002
    USER_CHECK x3, 0x1003
    USER_CHECK x4, 0x1004
    USER_CHECK x5, 0x1005
    USER_CHECK x6, 0x1006
    USER_CHECK x7, 0x1007
    cmp x8, #1
    b.ne user_mismatch
    USER_CHECK x9, 0x1009
    USER_CHECK x10, 0x100a
    USER_CHECK x11, 0x100b
    USER_CHECK x12, 0x100c
    USER_CHECK x13, 0x100d
    USER_CHECK x14, 0x100e
    USER_CHECK x15, 0x100f
    USER_CHECK x16, 0x1010
    USER_CHECK x17, 0x1011
    USER_CHECK x30, 0x101e
    mov x8, #2
    svc #0
    b .
user_mismatch:
    mov x8, #3
    svc #0
    b .

/* Composition-supplied dispatcher used only by this probe. x0 is the frame
 * and x1 the architectural vector-table slot.
 */
.balign 16
.globl tarwin_aarch64_exception_dispatch
tarwin_aarch64_exception_dispatch:
    cmp x1, #4                    /* current EL using SPx, synchronous */
    b.eq dispatch_same_el
    cmp x1, #8                    /* lower EL AArch64, synchronous */
    b.ne fail_dispatch
    ldr x9, [x0, #272]            /* ArmTrapLayout.esr */
    lsr x9, x9, #26
    cmp x9, #0x15                 /* SVC from AArch64 */
    b.ne fail_dispatch
    ldr x9, [x0, #FRAME_X8]
    cmp x9, #1
    b.eq dispatch_check
    cmp x9, #2
    b.eq dispatch_stage_done
    b fail_user

dispatch_check:
    /* The frame must hold the user's x0...x3 and x13...x14 even when the
     * mitigation used them as scratch or firmware overwrote them.
     */
    mov x10, #0x1000
    movk x10, #0x5a5a, lsl #32
    ldr x11, [x0, #0]
    cmp x11, x10
    b.ne fail_dispatch
    add x10, x10, #1
    ldr x11, [x0, #8]
    cmp x11, x10
    b.ne fail_dispatch
    add x10, x10, #1
    ldr x11, [x0, #16]
    cmp x11, x10
    b.ne fail_dispatch
    add x10, x10, #1
    ldr x11, [x0, #24]
    cmp x11, x10
    b.ne fail_dispatch
    add x10, x10, #10
    ldr x11, [x0, #104]           /* x13 */
    cmp x11, x10
    b.ne fail_dispatch
    add x10, x10, #1
    ldr x11, [x0, #112]           /* x14 */
    cmp x11, x10
    b.ne fail_dispatch
    adr x9, check_count
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    ret

dispatch_stage_done:
    /* Return to the EL2 stage driver instead of EL0. */
    adr x9, stage_done
    str x9, [x0, #FRAME_ELR]
    mov x9, #0x3c9
    str x9, [x0, #FRAME_SPSR]
    ret

dispatch_same_el:
    adr x9, same_el_count
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    ldr x9, [x0, #FRAME_ELR]
    add x9, x9, #4
    str x9, [x0, #FRAME_ELR]
    ret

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

/* EL3 firmware stand-in. Only a 64-bit lower-EL synchronous exception that is
 * an SMC carrying SMCCC_ARCH_WORKAROUND_3 is answered; anything else stops
 * the probe. x0...x3 are returned destroyed.
 */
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
    mrs x1, esr_el3
    lsr x1, x1, #26
    cmp x1, #0x17                 /* SMC from AArch64 */
    b.ne el3_unexpected
    mov w1, #0x3fff
    movk w1, #0x8000, lsl #16
    cmp w0, w1
    b.ne el3_unexpected
    adr x1, smc_count
    ldr x2, [x1]
    add x2, x2, #1
    str x2, [x1]
    mov x0, #0
    mov x1, #-1
    mov x2, #-1
    mov x3, #-1
    eret
el3_unexpected:
    adr x1, firmware_message
    b fail_with_message

.section .rodata,"a",%progbits
pass_message: .asciz "AARCH64-SPECULATION-ENTRY-MITIGATED\n"
install_message: .asciz "AARCH64-SPECULATION-INSTALL-FAILED\n"
nesting_message: .asciz "AARCH64-SPECULATION-NESTING-FAILED\n"
count_message: .asciz "AARCH64-SPECULATION-COUNT-FAILED\n"
same_el_message: .asciz "AARCH64-SPECULATION-SAME-EL-FAILED\n"
user_message: .asciz "AARCH64-SPECULATION-USER-STATE-FAILED\n"
dispatch_message: .asciz "AARCH64-SPECULATION-DISPATCH-FAILED\n"
firmware_message: .asciz "AARCH64-SPECULATION-FIRMWARE-FAILED\n"
.balign 8
stage_words:
    .quad TARWIN_SPECULATION_NONE
    .quad TARWIN_SPECULATION_CLEAR_INSTRUCTION
    .quad TARWIN_SPECULATION_BRANCH_LOOP | (8 << 8)
    .quad TARWIN_SPECULATION_BRANCH_LOOP | (132 << 8)
    .quad TARWIN_SPECULATION_FIRMWARE
exit_block: .quad 0x20026, 0

.section .bss,"aw",%nobits
.balign 16
percpu_control: .space TARWIN_PERCPU_CONTROL_SIZE
stage: .space 8
check_count: .space 8
smc_count: .space 8
same_el_count: .space 8
.balign 16
.space 4096
user_stack_top:
.balign 16
.space 4096
boot_stack_top:
.balign 16
.space 8192
exception_stack_top:
