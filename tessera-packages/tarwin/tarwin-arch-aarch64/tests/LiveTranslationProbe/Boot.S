/*
 * Bare-metal harness for Tarwin's aarch64 stage-one translation, run on a
 * hardware page-table walker (QEMU's).
 *
 * The image is linked in the upper half and loaded at physical addresses,
 * the way Tarwin section 6.6 hands the kernel a CPU: EL2, MMU off.  Probe.swift
 * builds the kernel root, the direct map and the transition root with the
 * package's own Swift code while running at physical addresses, turns
 * translation on through tarwin_aarch64_enable_translation and continues at
 * its linked upper-half address.  Everything here before that point is
 * position independent.  Semihosting is the harness exit path, not kernel
 * functionality.
 */
.arch armv8.5-a

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adrp x0, probe_boot_stack_top
    add x0, x0, :lo12:probe_boot_stack_top
    mov sp, x0
    adr x0, probe_vectors
    msr vbar_el2, x0
    /* HCR_EL2 = E2H | TGE | RW: the EL2 host regime with two ranges. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    isb
    bl probe_boot               /* returns only to report a failure */
    b probe_fail

/* void probe_high_entry(argument): where tarwin_aarch64_enable_translation
 * continues, at its upper-half address and on the upper-half stack. */
.balign 16
.globl probe_high_entry
probe_high_entry:
    bti c
    ldr x1, =probe_vectors      /* the vectors' linked, upper-half address */
    msr vbar_el2, x1
    isb
    bl probe_high
    cbnz x0, probe_fail
    adr x1, pass_message
    b report

/* void probe_fail(code): report "FAIL <code>" and stop. */
.globl probe_fail
probe_fail:
    bti c
    adr x1, fail_digits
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

/* Addresses of the image's parts as the CPU sees them now: physical before
 * translation is on, upper-half after. */
.macro address_of name, symbol
.balign 16
.globl \name
\name:
    bti c
    adrp x0, \symbol
    add x0, x0, :lo12:\symbol
    ret
.endm
address_of probe_text_start_address, probe_text_start
address_of probe_rodata_start_address, probe_rodata_start
address_of probe_data_start_address, probe_data_start
address_of probe_image_end_address, probe_image_end
address_of probe_boot_stack_top_address, probe_boot_stack_top
address_of probe_high_entry_address, probe_high_entry
address_of probe_trampoline_address, tarwin_aarch64_enable_translation
address_of probe_production_vectors_address, tarwin_aarch64_vectors
address_of probe_native_recovery_address, probe_native_recovery
address_of probe_native_state_address, probe_native_state

/* void probe_prepare_native_trap(void): opening CPTR_EL2.FPEN is needed
 * because the production exception entry preserves the complete vector
 * register file before dispatch.  This probe does not otherwise use SIMD. */
.balign 16
.globl probe_prepare_native_trap
probe_prepare_native_trap:
    bti c
    mrs x0, cptr_el2
    orr x0, x0, #(3 << 20)
    msr cptr_el2, x0
    isb
    ret

/* void probe_trigger_undefined(void): one architecturally undefined
 * instruction, the synchronous hit this probe asks production dispatch to
 * recover. */
.balign 16
.globl probe_trigger_undefined
probe_trigger_undefined:
    bti c
    udf #0
    ret

/* void probe_native_recovery(argument): the production vector's fixed
 * recovery pad.  It proves that dispatch resumed the interrupted kernel
 * frame by recording the architecture-passed argument and returning through
 * the interrupted x30 to the instruction after the hit. */
.balign 16
.globl probe_native_recovery
probe_native_recovery:
    bti c
    adrp x1, probe_native_state
    add x1, x1, :lo12:probe_native_state
    str x0, [x1]
    mov x2, #1
    str x2, [x1, #8]
    ret

/* uint64_t probe_memory_features(void): ID_AA64MMFR0_EL1. */
.balign 16
.globl probe_memory_features
probe_memory_features:
    bti c
    mrs x0, id_aa64mmfr0_el1
    ret

/* uint64_t probe_instruction_features(void): ID_AA64ISAR0_EL1. */
.balign 16
.globl probe_instruction_features
probe_instruction_features:
    bti c
    mrs x0, id_aa64isar0_el1
    ret

/* void probe_set_pan(value): PSTATE.PAN.  The root switch demands it set;
 * the probe's own reads of user addresses from EL2 need it clear. */
.balign 16
.globl probe_set_pan
probe_set_pan:
    bti c
    cbz x0, 1f
    msr pan, #1
    ret
1:  msr pan, #0
    ret

/* void probe_set_cpu_block(address): TPIDR_EL1, where a kernel keeps its
 * per-CPU block; the root switch demands an upper-half address there. */
.balign 16
.globl probe_set_cpu_block
probe_set_cpu_block:
    bti c
    msr tpidr_el1, x0
    ret

/* Accesses that may fault.  Each returns 1 when the access completed and 0
 * when it raised a synchronous exception; the vector resumes at the
 * recovery address the access left in probe_recover.  x9-x11 are scratch.
 */
.macro arm_recovery
    adr x9, 9f
    adrp x10, probe_recover
    str x9, [x10, :lo12:probe_recover]
.endm
.macro disarm_recovery
    adrp x10, probe_recover
    str xzr, [x10, :lo12:probe_recover]
.endm

/* uint64_t probe_try_read(address, uint64_t *out) */
.balign 16
.globl probe_try_read
probe_try_read:
    bti c
    arm_recovery
    ldr x11, [x0]
    str x11, [x1]
    disarm_recovery
    mov x0, #1
    ret
9:  bti jc
    mov x0, #0
    ret

/* uint64_t probe_try_write(address, value) */
.balign 16
.globl probe_try_write
probe_try_write:
    bti c
    arm_recovery
    str x1, [x0]
    disarm_recovery
    mov x0, #1
    ret
9:  bti jc
    mov x0, #0
    ret

/* uint64_t probe_try_call(address): call the code at `address`. */
.balign 16
.globl probe_try_call
probe_try_call:
    paciasp
    stp x29, x30, [sp, #-16]!
    arm_recovery
    blr x0
    disarm_recovery
    mov x0, #1
    b 8f
9:  bti jc
    mov x0, #0
8:  ldp x29, x30, [sp], #16
    autiasp
    ret

/* uint64_t probe_last_syndrome(void): ESR_EL2 of the last recovered fault. */
.balign 16
.globl probe_last_syndrome
probe_last_syndrome:
    bti c
    adrp x0, probe_syndrome
    ldr x0, [x0, :lo12:probe_syndrome]
    ret

/* A synchronous exception from EL2 on SP_EL2 is expected only while a
 * recovery address is armed.  The handler uses x9-x11, which the accessors
 * above treat as scratch, so it needs no stack. */
probe_synchronous:
    adrp x10, probe_recover
    ldr x9, [x10, :lo12:probe_recover]
    cbz x9, probe_unexpected
    str xzr, [x10, :lo12:probe_recover]
    mrs x11, esr_el2
    adrp x10, probe_syndrome
    str x11, [x10, :lo12:probe_syndrome]
    msr elr_el2, x9
    eret

probe_unexpected:
    adr x1, trap_message
    b report

.balign 2048
probe_vectors:
    .rept 4
    .balign 128
    b probe_unexpected
    .endr
    .balign 128
    b probe_synchronous         /* current EL, SP_ELx, synchronous */
    .rept 11
    .balign 128
    b probe_unexpected
    .endr

/* The strings and the exit block are read with adr at either address, so
 * they sit with the code. */
.balign 8
exit_block: .quad 0x20026, 0
/* Another probe sharing this harness names its own pass line. */
#ifndef PROBE_PASS_MESSAGE
#define PROBE_PASS_MESSAGE "AARCH64-LIVE-TRANSLATION\n"
#endif
pass_message: .asciz PROBE_PASS_MESSAGE
trap_message: .asciz "FAIL unexpected exception\n"

.section .data
.balign 8
probe_recover: .quad 0
probe_syndrome: .quad 0
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 8
probe_native_state: .skip 16
.balign 16384
probe_boot_stack_bottom: .skip 65536
.globl probe_boot_stack_top
probe_boot_stack_top:
