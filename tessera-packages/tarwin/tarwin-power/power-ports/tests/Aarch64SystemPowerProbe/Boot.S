/*
 * Bare-metal harness for TarwinPowerPorts' aarch64 terminal-power port.
 *
 * The image starts at EL3 and leaves a small PSCI firmware stand-in there.
 * The stand-in answers PSCI_VERSION, counts SYSTEM_OFF and SYSTEM_RESET
 * requests and can refuse them, return a malformed word or accept one.
 * Because an accepted terminal PSCI operation never returns, acceptance is
 * the machine boundary: the stand-in validates the exact function and its
 * zero operands, prints the operation it accepted through the harness's
 * semihosting exit and stops the virtual CPU.  A probe that reaches its
 * Swift continuation after such a call has failed.
 *
 * Probe.swift runs at EL2 in the host regime with translation off.  The
 * fixed firmware-state words below let it choose refusal, malformed-return
 * and acceptance modes and inspect how many terminal calls reached EL3.
 */
.arch armv8.5-a

.equ FW_MODE, 0
.equ FW_MODE_REFUSE, 0
.equ FW_MODE_MALFORMED, 1
.equ FW_MODE_ACCEPT, 2
.equ FW_CALLS, 8
.equ FW_BAD_OPERANDS, 16
.equ FW_LAST_FID, 24

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adr x9, el3_vectors
    msr vbar_el3, x9
    /* NS, RES1[5:4], HCE and RW; SMD clear so SMC reaches EL3. */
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
    adr x1, returned_message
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

/* uint64_t probe_firmware_state_address(void) */
.balign 16
.globl probe_firmware_state_address
probe_firmware_state_address:
    adrp x0, firmware_state
    add x0, x0, :lo12:firmware_state
    ret

probe_unexpected:
    adr x1, trap_message
    b report

.balign 2048
probe_vectors:
    .rept 16
    .balign 128
    b probe_unexpected
    .endr

/* The firmware stand-in.  It runs at EL3 with translation off and needs no
 * stack.  SYSTEM_OFF and SYSTEM_RESET are the only terminal requests this
 * probe admits; SYSTEM_RESET2 is deliberately unknown here so the generic
 * restart path cannot silently change architectural meaning. */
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
    ldr x9, =0x84000000           /* PSCI_VERSION */
    cmp x0, x9
    b.eq el3_version
    ldr x9, =0x84000008           /* SYSTEM_OFF */
    cmp x0, x9
    b.eq el3_terminal
    ldr x9, =0x84000009           /* SYSTEM_RESET */
    cmp x0, x9
    b.eq el3_terminal
    mov x0, #-1                   /* NOT_SUPPORTED */
    b el3_return

el3_version:
    ldr x0, =0x10001              /* PSCI 1.1 */
    b el3_return

el3_terminal:
    mov x11, x0                   /* the exact terminal function */
    adrp x9, firmware_state
    add x9, x9, :lo12:firmware_state
    ldr x10, [x9, #FW_CALLS]
    add x10, x10, #1
    str x10, [x9, #FW_CALLS]
    str x11, [x9, #FW_LAST_FID]
    orr x12, x1, x2
    orr x12, x12, x3
    cbz x12, 1f
    ldr x10, [x9, #FW_BAD_OPERANDS]
    add x10, x10, #1
    str x10, [x9, #FW_BAD_OPERANDS]
    mov x0, #-2                   /* INVALID_PARAMETERS */
    b el3_return
1:  ldr x10, [x9, #FW_MODE]
    cmp x10, #FW_MODE_ACCEPT
    b.eq el3_accept
    cmp x10, #FW_MODE_MALFORMED
    b.eq el3_malformed
    mov x0, #-1                   /* NOT_SUPPORTED */
    b el3_return

el3_malformed:
    mov x0, #0                    /* success must never return terminally */
    b el3_return

el3_accept:
    ldr x9, =0x84000008
    cmp x11, x9
    b.eq el3_accept_poweroff
    ldr x9, =0x84000009
    cmp x11, x9
    b.eq el3_accept_reset
    b el3_unexpected
el3_accept_poweroff:
    adr x1, poweroff_message
    b report
el3_accept_reset:
    adr x1, reset_message
    b report

el3_return:
    /* SMCCC lets firmware change x1-x17. */
    mov x1, #-1
    mov x2, #-1
    mov x3, #-1
    .irp n, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17
    mov x\n, #-1
    .endr
    eret

el3_unexpected:
    adr x1, firmware_message
    b report
    .ltorg

/* The strings and the exit block are read with adr at either address, so
 * they sit with the code. */
.balign 8
exit_block: .quad 0x20026, 0
returned_message: .asciz "FAIL terminal power returned to caller\n"
trap_message: .asciz "FAIL unexpected EL2 exception\n"
firmware_message: .asciz "FAIL unexpected firmware entry\n"
poweroff_message: .asciz "AARCH64-POWER-OFF-ACCEPTED\n"
reset_message: .asciz "AARCH64-POWER-RESET-ACCEPTED\n"
fail_digits: .asciz "FAIL aa\n"

.section .data
.balign 8
firmware_state:
    .quad FW_MODE_REFUSE            /* FW_MODE */
    .quad 0                         /* FW_CALLS */
    .quad 0                         /* FW_BAD_OPERANDS */
    .quad 0                         /* FW_LAST_FID */

.section .bss,"aw",%nobits
.balign 16
probe_boot_stack_bottom: .skip 32768
.globl probe_boot_stack_end
probe_boot_stack_end:
