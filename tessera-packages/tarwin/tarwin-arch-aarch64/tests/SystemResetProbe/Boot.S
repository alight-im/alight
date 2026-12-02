/*
 * Bare-metal execution probe for Tarwin's aarch64 PSCI terminal power
 * transitions on QEMU's virt machine. It uses the architecture package's
 * tarwin_psci_smc conduit for the exact production SMC boundary. Host tests
 * cover the Swift operand encoder/decoder; this probe covers what only a
 * machine can: SYSTEM_RESET and SYSTEM_RESET2 really re-enter the kernel
 * image, and SYSTEM_OFF really terminates it.
 *
 * Re-entry is observed through a four-word witness in the QEMU machine's
 * RAM, which survives these warm-reset operations on the model under test.
 * After each reset QEMU enters this image from its reset entry. The first
 * generation requests the untyped architectural reset, the second requests
 * SYSTEM_RESET2's architectural warm reset and the third reports success
 * before requesting power-off. No successful path uses the semihosting exit
 * call: the final proof is QEMU's termination from the guest SYSTEM_OFF.
 *
 * Failure numbers reported as two letters ('a' is 0):
 *   1 malformed or pre-1.1 PSCI version;
 *   2 malformed PSCI_FEATURES response;
 *   3 corrupt reset witness;
 *   4 unknown reset generation;
 *   5 SYSTEM_RESET returned;
 *   6 SYSTEM_RESET2 returned;
 *   7 SYSTEM_OFF returned.
 */
.arch armv8.5-a

.equ STATE_BASE_LOW16, 0x4703
.equ STATE_MAGIC, 0xa55a5aa5c3c33c3c
.equ FIRST_RESET_GENERATION, 0x1e57000000000001
.equ SECOND_RESET_GENERATION, 0x1e57000000000002

/* Write the four-word witness for the generation held in the operand
 * register, then clean its line to the point of coherency. The witness is
 * magic, generation, bitwise-complement generation and magic xor generation;
 * a partially preserved or aliased write is corruption, never a generation.
 * Clobbers x0, x9...x12 and x30. */
.macro write_state generation
    mov x9, #0
    movk x9, #STATE_BASE_LOW16, lsl #16   /* 0x47030000 in the 128 MiB RAM */
    ldr x11, =STATE_MAGIC
    str x11, [x9]
    str \generation, [x9, #8]
    mvn x12, \generation
    str x12, [x9, #16]
    eor x12, x11, \generation
    str x12, [x9, #24]
    mov x0, x9
    bl tarwin_aarch64_cache_clean_poc
.endm

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adrp x0, probe_boot_stack_end
    add x0, x0, :lo12:probe_boot_stack_end
    mov sp, x0
    mov x29, xzr

    /* The host EL2 regime in which Tarwin runs. */
    mov x9, #(1 << 34)
    orr x9, x9, #(1 << 31)
    orr x9, x9, #(1 << 27)
    msr hcr_el2, x9
    isb

    /* PSCI_VERSION must be a nonnegative W0 version with Tarwin's mandatory
     * 1.1 floor. Nonzero upper X0 bits or a negative error-shaped word are
     * malformed firmware evidence. */
    mov w0, #0
    movk w0, #0x8400, lsl #16             /* PSCI_VERSION */
    mov x1, xzr
    mov x2, xzr
    mov x3, xzr
    bl tarwin_psci_smc
    lsr x9, x0, #32
    cbnz x9, version_bad
    tbnz x0, #31, version_bad
    ubfx x9, x0, #16, #16                 /* major */
    cmp x9, #1
    b.lo version_bad
    b.hi version_ok
    and x10, x0, #0xffff                  /* minor, when major is one */
    cmp x10, #1
    b.hs version_ok
version_bad:
    mov x0, #1
    b probe_fail
version_ok:

    /* Discover whether this firmware offers the optional typed reset
     * operation. x20 carries the exact availability evidence into the second
     * reset generation: zero for no architectural advertisement, one for a
     * nonnegative feature word. Nonzero upper X0 bits remain malformed
     * firmware evidence because PSCI_FEATURES is an SMC32 result. */
    mov x20, xzr
    mov w0, #0x000a
    movk w0, #0x8400, lsl #16             /* PSCI_FEATURES */
    mov w1, #0x0012
    movk w1, #0xc400, lsl #16             /* SYSTEM_RESET2_64 */
    mov x2, xzr
    mov x3, xzr
    bl tarwin_psci_smc
    lsr x9, x0, #32
    cbnz x9, reset2_features_malformed
    tbnz x0, #31, reset2_features_done
    mov x20, #1
reset2_features_done:
    b reset2_features_known
reset2_features_malformed:
    mov x0, #2
    b probe_fail
reset2_features_known:

    /* Read and authenticate the reset witness. x19 is the witness base and
     * x10 its generation when the whole four-word shape is exact. */
    mov x19, #0
    movk x19, #STATE_BASE_LOW16, lsl #16
    ldp x9, x10, [x19]
    ldp x11, x12, [x19, #16]
    ldr x13, =STATE_MAGIC
    cmp x9, x13
    b.ne first_boot
    mvn x14, x10
    cmp x11, x14
    b.ne witness_corrupt
    eor x14, x13, x10
    cmp x12, x14
    b.ne witness_corrupt

    ldr x14, =FIRST_RESET_GENERATION
    cmp x10, x14
    b.eq second_boot
    ldr x14, =SECOND_RESET_GENERATION
    cmp x10, x14
    b.eq third_boot
    mov x0, #4
    b probe_fail

witness_corrupt:
    mov x0, #3
    b probe_fail

first_boot:
    /* First generation: prove the untyped architectural system reset. */
    ldr x10, =FIRST_RESET_GENERATION
    write_state x10
    mov w0, #0x0009
    movk w0, #0x8400, lsl #16             /* SYSTEM_RESET */
    mov x1, xzr
    mov x2, xzr
    mov x3, xzr
    bl tarwin_psci_smc
    mov x0, #5
    b probe_fail

second_boot:
    /* The untyped reset has re-entered. Where firmware does not implement
     * the optional typed operation, report that boundary honestly and finish
     * with the power-off half rather than claiming typed-reset evidence. */
    cbz x20, reset2_not_present

    /* Second generation: prove SYSTEM_RESET2's architectural warm reset,
     * whose type and cookie are both exactly zero. */
    ldr x10, =SECOND_RESET_GENERATION
    write_state x10
    mov w0, #0x0012
    movk w0, #0xc400, lsl #16             /* SYSTEM_RESET2_64 */
    mov x1, xzr                           /* warm reset */
    mov x2, xzr                           /* warm reset defines no cookie */
    mov x3, xzr
    bl tarwin_psci_smc
    mov x0, #6
    b probe_fail

reset2_not_present:
    adrp x1, no_reset2_message
    add x1, x1, :lo12:no_reset2_message
    b terminal_power_off

third_boot:
    /* Both reset generations have re-entered and authenticated their exact
     * witness. Report that before the terminal power-off; if SYSTEM_OFF is
     * refused, the FAIL line after it makes the refusal explicit. */
    adrp x1, pass_message
    add x1, x1, :lo12:pass_message

terminal_power_off:
    mov x0, #4
    hlt #0xf000

    mov w0, #0x0008
    movk w0, #0x8400, lsl #16             /* SYSTEM_OFF */
    mov x1, xzr
    mov x2, xzr
    mov x3, xzr
    bl tarwin_psci_smc
    mov x0, #7
    b probe_fail

/* void probe_fail(code): report "FAIL <code>" as two letters ('a' is 0),
 * the high and low four bits of the code, and exit through the harness. */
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
    mov x0, #4
    hlt #0xf000
    adrp x1, exit_block
    add x1, x1, :lo12:exit_block
    mov x0, #0x20
    hlt #0xf000
    b .
    .ltorg

.section .rodata
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-SYSTEM-RESET\n"
no_reset2_message: .asciz "AARCH64-SYSTEM-RESET-NO-RESET2\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16
probe_boot_stack: .skip 32768
probe_boot_stack_end:
