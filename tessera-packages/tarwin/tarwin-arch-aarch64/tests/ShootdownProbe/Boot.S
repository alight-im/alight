/*
 * Bare-metal harness for Tarwin's aarch64 TLB maintenance across CPUs
 * (Tarwin section 18.3), on two CPUs of QEMU's virt machine.
 *
 * The image is linked in the upper half and loaded at physical addresses,
 * the way Tarwin section 6.6 hands the kernel a CPU: EL2, MMU off.  CPU 0
 * builds the tables and turns translation on; CPU 1 is started by PSCI
 * through the package's tarwin_aarch64_secondary_entry and turns translation
 * on over the same roots.  Probe.swift is the kernel on both.  Everything
 * here that runs before translation is on is position independent.
 * Semihosting is the harness exit path, not kernel functionality.
 */
.arch armv8.5-a

.equ STACK_BYTES, 65536

/* HCR_EL2 = E2H | TGE | RW: the EL2 host regime with two ranges. */
.macro host_regime
    adr x9, probe_vectors
    msr vbar_el2, x9
    mov x9, #(1 << 34)
    orr x9, x9, #(1 << 31)
    orr x9, x9, #(1 << 27)
    msr hcr_el2, x9
    isb
.endm

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adrp x0, probe_boot_stack_top
    add x0, x0, :lo12:probe_boot_stack_top
    mov sp, x0
    host_regime
    bl probe_boot               /* returns only to report a failure */
    b probe_fail

/* CPU 1 arrives here from tarwin_aarch64_secondary_entry, at physical
 * addresses on the stack its handoff names, with x0 = context,
 * x1 = MPIDR_EL1 and x2 = the handoff block. */
.balign 16
.globl tarwin_kernel_secondary_bootstrap
tarwin_kernel_secondary_bootstrap:
    bti c
    host_regime
    bl probe_secondary_boot     /* returns only to report a failure */
    b probe_fail

/* Where tarwin_aarch64_enable_translation continues on each CPU, at its
 * upper-half address and on the upper-half stack. */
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

.balign 16
.globl probe_secondary_high_entry
probe_secondary_high_entry:
    bti c
    ldr x1, =probe_vectors
    msr vbar_el2, x1
    isb
    bl probe_secondary_high     /* serves CPU 0 until the machine exits */
    b probe_fail

/* void probe_fail(code): report "FAIL <code>" as two letters ('a' is 0),
 * the high and low four bits of the code, and stop. */
.balign 16
.globl probe_fail
probe_fail:
    bti c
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
address_of probe_secondary_stack_top_address, probe_secondary_stack_top
address_of probe_high_entry_address, probe_high_entry
address_of probe_secondary_high_entry_address, probe_secondary_high_entry
address_of probe_secondary_entry_address, tarwin_aarch64_secondary_entry
address_of probe_handoff_address, probe_handoff
address_of probe_keys_address, probe_keys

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

/* void probe_set_cpu_block(index): TPIDR_EL1, where a kernel keeps its
 * per-CPU block; the root switch demands an upper-half address there.  The
 * probe's block holds the CPU's fault recovery address and last syndrome. */
.balign 16
.globl probe_set_cpu_block
probe_set_cpu_block:
    bti c
    adrp x1, probe_cpu_blocks
    add x1, x1, :lo12:probe_cpu_blocks
    add x1, x1, x0, lsl #4
    msr tpidr_el1, x1
    ret

/* The words the two CPUs talk through.  A barrier on each side keeps the
 * order of one CPU's stores as the other reads them. */
.balign 16
.globl probe_word_load
probe_word_load:
    bti c
    adrp x1, probe_words
    add x1, x1, :lo12:probe_words
    dmb ish
    ldr x0, [x1, x0, lsl #3]
    ret

.balign 16
.globl probe_word_store
probe_word_store:
    bti c
    adrp x2, probe_words
    add x2, x2, :lo12:probe_words
    str x1, [x2, x0, lsl #3]
    dmb ish
    ret

/* void probe_relax(void): a waiting CPU's hint. */
.balign 16
.globl probe_relax
probe_relax:
    bti c
    yield
    ret

/* void probe_local_invalidate(operand): the control.  It drops one leaf
 * translation from this CPU only (TLBI VALE1, no broadcast), which is what
 * the package's inner-shareable forms must do better than. */
.balign 16
.globl probe_local_invalidate
probe_local_invalidate:
    bti c
    dsb ishst
    tlbi vale1, x0
    dsb nsh
    isb
    ret

/* Accesses that may fault.  Each returns 1 when the access completed and 0
 * when it raised a synchronous exception; the vector resumes at the
 * recovery address the access left in this CPU's block.  x9-x11 are
 * scratch. */
.macro arm_recovery
    adr x9, 9f
    mrs x10, tpidr_el1
    str x9, [x10]
.endm
.macro disarm_recovery
    mrs x10, tpidr_el1
    str xzr, [x10]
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

/* uint64_t probe_last_syndrome(void): ESR_EL2 of this CPU's last recovered
 * fault. */
.balign 16
.globl probe_last_syndrome
probe_last_syndrome:
    bti c
    mrs x0, tpidr_el1
    ldr x0, [x0, #8]
    ret

/* A synchronous exception from EL2 on SP_EL2 is expected only while the CPU
 * has a recovery address armed.  The handler uses x9-x11, which the
 * accessors above treat as scratch, so it needs no stack. */
probe_synchronous:
    mrs x10, tpidr_el1
    cbz x10, probe_unexpected
    ldr x9, [x10]
    cbz x9, probe_unexpected
    str xzr, [x10]
    mrs x11, esr_el2
    str x11, [x10, #8]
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
pass_message: .asciz "AARCH64-SHOOTDOWN\n"
trap_message: .asciz "FAIL unexpected exception\n"

.section .data
.balign 16
probe_cpu_blocks: .quad 0, 0, 0, 0
probe_words: .quad 0, 0, 0, 0
fail_digits: .asciz "FAIL aa\n"
/* The machine-wide pointer-authentication keys CPU 1 installs on entry. */
.balign 8
probe_keys:
    .quad 0x1111111111111111, 0x2222222222222222
    .quad 0x3333333333333333, 0x4444444444444444
    .quad 0x5555555555555555, 0x6666666666666666
    .quad 0x7777777777777777, 0x8888888888888888
    .quad 0x9999999999999999, 0xaaaaaaaaaaaaaaaa
.balign 32
probe_handoff: .quad 0, 0, 0, 0

.section .bss,"aw",%nobits
.balign 16384
probe_boot_stack_bottom: .skip STACK_BYTES
.globl probe_boot_stack_top
probe_boot_stack_top:
probe_secondary_stack_bottom: .skip STACK_BYTES
.globl probe_secondary_stack_top
probe_secondary_stack_top:
