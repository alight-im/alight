/*
 * Bare-metal harness for replicated self-hosted kernel debug on two aarch64
 * CPUs (Tarwin sections 5.1 and 28.5; decision AA-067), run on QEMU's virt
 * machine at EL2 in the host regime (HCR_EL2.E2H and TGE), translation off.
 *
 * Probe.swift is the kernel here.  This file holds the reset code of both
 * CPUs, the memory they run on, and the exact instructions and data the
 * debug session matches.  CPU 1 is started by PSCI through the package's
 * tarwin_aarch64_secondary_entry.  Semihosting is the harness exit path, not
 * kernel functionality.
 */
.arch armv8.5-a

.equ STACK_BYTES, 32768

/* HCR_EL2 = E2H | TGE | RW, and CPTR_EL2 in its E2H form with FPEN = 0b11:
 * exception entry saves the vector registers. */
.macro host_regime
    mov x9, #(1 << 34)
    orr x9, x9, #(1 << 31)
    orr x9, x9, #(1 << 27)
    msr hcr_el2, x9
    isb
    mov x9, #(3 << 20)
    msr cptr_el2, x9
    isb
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
    host_regime
    bl probe_main
    cbnz x0, probe_fail
    adrp x1, pass_message
    add x1, x1, :lo12:pass_message
    b report

/* CPU 1 arrives here from tarwin_aarch64_secondary_entry on its own stack
 * with x0 = context, x1 = MPIDR_EL1 and x2 = the handoff block. */
.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    host_regime
    bl probe_secondary_main
    mov x0, #0xff
    b probe_fail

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
    adrp x1, exit_block
    add x1, x1, :lo12:exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

.macro address_of name, symbol
.balign 16
.globl \name
\name:
    adrp x0, \symbol
    add x0, x0, :lo12:\symbol
    ret
.endm
address_of probe_vectors_address, tarwin_aarch64_vectors
address_of probe_secondary_entry_address, tarwin_aarch64_secondary_entry
address_of probe_percpu_address, probe_percpu
address_of probe_exception_stacks_address, probe_exception_stacks
address_of probe_boot_stack_top, probe_boot_stack_end
address_of probe_secondary_stack_top, probe_secondary_stack_end
address_of probe_words_address, probe_words
address_of probe_handoff_address, probe_handoff
address_of probe_keys_address, probe_keys
address_of probe_breakpoint_instruction_address, probe_breakpoint_instruction
address_of probe_watched_address, probe_watched

/* Unmask and mask debug exceptions on the calling code (PSTATE.D). */
.balign 16
.globl probe_debug_unmask
probe_debug_unmask:
    msr daifclr, #8
    ret
.balign 16
.globl probe_debug_mask
probe_debug_mask:
    msr daifset, #8
    ret

/* uint64_t probe_target(void): three instructions whose effects are exact.
 * The session's hardware breakpoint is the first add.  It must stop with
 * x0 still 0x30; after the debugger steps that instruction the function
 * returns 0x33. */
.balign 16
.globl probe_target
probe_target:
    mov x0, #0x30
.balign 4
.globl probe_breakpoint_instruction
probe_breakpoint_instruction:
    add x0, x0, #1
    add x0, x0, #2
    ret

/* void probe_watch_store(address, value): one watched access. */
.balign 16
.globl probe_watch_store
probe_watch_store:
    str x1, [x0]
    ret

.section .rodata
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-KERNEL-DEBUG-SMP\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"
/* The machine-wide pointer-authentication keys CPU 1 installs on entry. */
.balign 8
probe_keys:
    .quad 0x1111111111111111, 0x2222222222222222
    .quad 0x3333333333333333, 0x4444444444444444
    .quad 0x5555555555555555, 0x6666666666666666
    .quad 0x7777777777777777, 0x8888888888888888
    .quad 0x9999999999999999, 0xaaaaaaaaaaaaaaaa

.section .bss,"aw",%nobits
.balign 16384
probe_boot_stack: .skip STACK_BYTES
probe_boot_stack_end:
probe_secondary_stack: .skip STACK_BYTES
probe_secondary_stack_end:
probe_exception_stacks: .skip 2 * STACK_BYTES
.balign 64
probe_percpu: .skip 2 * 128
probe_handoff: .skip 32
probe_words: .skip 24 * 8
.balign 256
probe_watched: .skip 256
