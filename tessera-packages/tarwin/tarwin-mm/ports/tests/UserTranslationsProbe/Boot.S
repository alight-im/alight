/*
 * Bare-metal harness for a user address space whose translations TarwinMM
 * maintains (Tarwin section 13), run with translation on.
 *
 * The image is linked in the upper half and loaded at physical addresses,
 * the way section 6.6 hands the kernel a CPU: EL2, MMU off.  Probe.swift
 * builds the kernel root with a direct map, turns translation on through
 * tarwin_aarch64_enable_translation and continues at its linked upper-half
 * address.  There it installs a user root built by TarwinMM in TTBR0 and
 * runs a few instructions at EL0 through probe_user_enter; every exception
 * EL0 takes comes back to Probe.swift, which answers it as a trap handler
 * does.  The harness follows TaggedHeapProbe.  Semihosting is the harness
 * exit path, not kernel functionality.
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

/* uint64_t probe_memory_features(void): ID_AA64MMFR0_EL1. */
.balign 16
.globl probe_memory_features
probe_memory_features:
    bti c
    mrs x0, id_aa64mmfr0_el1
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

/* uint64_t probe_last_syndrome(void): ESR_EL2 of the last recovered fault. */
.balign 16
.globl probe_last_syndrome
probe_last_syndrome:
    bti c
    adrp x0, probe_syndrome
    ldr x0, [x0, :lo12:probe_syndrome]
    ret

/* uint64_t probe_last_fault_address(void), probe_last_fault_link(void):
 * FAR_EL2 and ELR_EL2 of the last recovered fault. */
.balign 16
.globl probe_last_fault_address
probe_last_fault_address:
    bti c
    adrp x0, probe_fault_address
    ldr x0, [x0, :lo12:probe_fault_address]
    ret
.balign 16
.globl probe_last_fault_link
probe_last_fault_link:
    bti c
    adrp x0, probe_fault_link
    ldr x0, [x0, :lo12:probe_fault_link]
    ret

/* uint64_t probe_translation_control(void): TCR_EL2. */
.balign 16
.globl probe_translation_control
probe_translation_control:
    bti c
    mrs x0, tcr_el2
    ret

/* uint64_t probe_isar0(void): ID_AA64ISAR0_EL1. */
.balign 16
.globl probe_isar0
probe_isar0:
    bti c
    mrs x0, id_aa64isar0_el1
    ret

/* void probe_user_enter(uint64_t *frame): run EL0 from the state in the
 * frame until it takes a synchronous exception, then return with the frame
 * holding the state at the exception.  The frame is x0-x30 (slots 0-30),
 * the program counter (31), ESR_EL2 (32) and FAR_EL2 (33).  One processor,
 * no nesting: the kernel context is the callee-saved registers pushed here,
 * under a stack pointer EL0 cannot move. */
.balign 16
.globl probe_user_enter
probe_user_enter:
    bti c
    stp x29, x30, [sp, #-112]!
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    str x0, [sp, #96]
    ldr x1, [x0, #248]
    msr elr_el2, x1
    mov x1, #0x3c0              /* EL0t, DAIF masked */
    msr spsr_el2, x1
    mov x30, x0
    ldp x0, x1, [x30, #0]
    ldp x2, x3, [x30, #16]
    ldp x4, x5, [x30, #32]
    ldp x6, x7, [x30, #48]
    ldp x8, x9, [x30, #64]
    ldp x10, x11, [x30, #80]
    ldp x12, x13, [x30, #96]
    ldp x14, x15, [x30, #112]
    ldp x16, x17, [x30, #128]
    ldp x18, x19, [x30, #144]
    ldp x20, x21, [x30, #160]
    ldp x22, x23, [x30, #176]
    ldp x24, x25, [x30, #192]
    ldp x26, x27, [x30, #208]
    ldp x28, x29, [x30, #224]
    ldr x30, [x30, #240]
    eret

/* A synchronous exception from EL0.  SP_EL2 is where probe_user_enter left
 * it, with the frame's address in its last slot. */
probe_user_synchronous:
    str x30, [sp, #104]
    ldr x30, [sp, #96]
    stp x0, x1, [x30, #0]
    stp x2, x3, [x30, #16]
    stp x4, x5, [x30, #32]
    stp x6, x7, [x30, #48]
    stp x8, x9, [x30, #64]
    stp x10, x11, [x30, #80]
    stp x12, x13, [x30, #96]
    stp x14, x15, [x30, #112]
    stp x16, x17, [x30, #128]
    stp x18, x19, [x30, #144]
    stp x20, x21, [x30, #160]
    stp x22, x23, [x30, #176]
    stp x24, x25, [x30, #192]
    stp x26, x27, [x30, #208]
    stp x28, x29, [x30, #224]
    ldr x0, [sp, #104]
    str x0, [x30, #240]
    mrs x0, elr_el2
    str x0, [x30, #248]
    mrs x0, esr_el2
    str x0, [x30, #256]
    mrs x0, far_el2
    str x0, [x30, #264]
    ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x23, x24, [sp, #48]
    ldp x25, x26, [sp, #64]
    ldp x27, x28, [sp, #80]
    ldp x29, x30, [sp], #112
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
    mrs x11, far_el2
    adrp x10, probe_fault_address
    str x11, [x10, :lo12:probe_fault_address]
    mrs x11, elr_el2
    adrp x10, probe_fault_link
    str x11, [x10, :lo12:probe_fault_link]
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
    .rept 3
    .balign 128
    b probe_unexpected
    .endr
    .balign 128
    b probe_user_synchronous    /* lower EL, AArch64, synchronous */
    .rept 7
    .balign 128
    b probe_unexpected
    .endr

/* The strings and the exit block are read with adr at either address, so
 * they sit with the code. */
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "TARWIN-MM-USER-TRANSLATIONS\n"
trap_message: .asciz "FAIL unexpected exception\n"

.section .data
.balign 8
probe_recover: .quad 0
probe_syndrome: .quad 0
probe_fault_address: .quad 0
probe_fault_link: .quad 0
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16384
probe_boot_stack_bottom: .skip 65536
.globl probe_boot_stack_top
probe_boot_stack_top:
