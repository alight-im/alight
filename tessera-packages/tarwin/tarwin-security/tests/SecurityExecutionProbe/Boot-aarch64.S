/*
 * Bare-metal harness for the security execution probe on aarch64.
 *
 * QEMU enters at EL2 with translation off.  This file selects the EL2 host
 * regime, installs pointer-authentication keys, and gives Probe.swift the
 * instructions it cannot write itself: turning translation and the section
 * 25.2 protections on, the accesses an attacker would make, and recovery
 * from the exception each one must raise.  Semihosting is the harness's
 * reporting and exit path, not kernel functionality.
 */
.arch armv8.5-a

/* probe_state fields */
.set RECOVER, 0
.set SAVED_SP, 8
.set CAUSE, 16
.set ADDRESS, 24
.set VALUE, 32
.set GADGET, 40
.set GUARD, 48
.set PROBE_KERNEL_IA_LO, 0x6b1d9f0c35a7e284
.set PROBE_KERNEL_IA_HI, 0xd2c4583e91f7a06b

.macro state register
    adrp \register, probe_state
    add \register, \register, :lo12:probe_state
.endm

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adrp x0, probe_stack_top
    add x0, x0, :lo12:probe_stack_top
    mov sp, x0
    adr x0, probe_vectors
    msr vbar_el2, x0
    /* HCR_EL2 = E2H | TGE | RW: the EL2 host regime, where user and kernel
     * permissions, PAN and the two execute-never bits all apply. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    isb
    /* Kernel IA key and PACIA/AUTIA on before any protected prologue runs,
     * so a return address signed on entry authenticates on exit. */
    ldr x0, =PROBE_KERNEL_IA_LO
    msr apiakeylo_el1, x0
    ldr x0, =PROBE_KERNEL_IA_HI
    msr apiakeyhi_el1, x0
    mrs x0, sctlr_el2
    orr x0, x0, #(1 << 31)      /* EnIA */
    msr sctlr_el2, x0
    isb
    bl probe_main
    cbnz x0, 1f
    adr x1, pass_message
    b report
1:  adr x1, fail_message
report:
    mov x0, #4
    hlt #0xf000
    adr x1, exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* void probe_write(const char *text): a NUL-terminated line to the host. */
.balign 16
.globl probe_write
probe_write:
    bti c
    mov x1, x0
    mov x0, #4
    hlt #0xf000
    ret

/* uint64_t probe_symbol(index): an address of the image layout. */
.balign 16
.globl probe_symbol
probe_symbol:
    bti c
    adrp x1, symbols
    add x1, x1, :lo12:symbols
    ldr x0, [x1, x0, lsl #3]
    ret

/* uint64_t probe_feature(index): 0 pointer authentication, 1 branch target
 * identification, 2 privileged access never, 3 16 KiB granule,
 * 4 FEAT_S1POE permission overlays. */
.balign 16
.globl probe_feature
probe_feature:
    bti c
    cmp x0, #1
    b.eq 1f
    cmp x0, #2
    b.eq 2f
    cmp x0, #3
    b.eq 3f
    cmp x0, #4
    b.eq 4f
    mrs x0, id_aa64isar1_el1
    ubfx x1, x0, #4, #4         /* APA */
    ubfx x2, x0, #8, #4         /* API */
    orr x0, x1, x2
    mrs x1, s3_0_c0_c6_2      /* ID_AA64ISAR2_EL1 */
    ubfx x1, x1, #12, #4        /* APA3 */
    orr x0, x0, x1
    ret
1:  mrs x0, id_aa64pfr1_el1
    and x0, x0, #0xf
    ret
2:  mrs x0, id_aa64mmfr1_el1
    ubfx x0, x0, #20, #4
    ret
3:  mrs x0, id_aa64mmfr0_el1
    ubfx x0, x0, #20, #4
    ret
4:  mrs x0, s3_0_c0_c7_3        /* ID_AA64MMFR3_EL1 */
    ubfx x0, x0, #16, #4        /* S1POE */
    ret

/* void probe_enable_protections(root): translation on through `root` with a
 * 16 KiB granule and 48-bit addresses, write-implies-execute-never, and
 * privileged access never. */
.balign 16
.globl probe_enable_protections
probe_enable_protections:
    bti c
    mov x1, #0xff
    msr mair_el2, x1
    mrs x1, id_aa64mmfr0_el1
    and x1, x1, #7              /* physical address range */
    mov x2, #5
    cmp x1, x2
    csel x1, x1, x2, ls
    lsl x1, x1, #32             /* IPS */
    mov x2, #16                 /* T0SZ: 48 bits */
    orr x2, x2, #(1 << 8)       /* IRGN0 */
    orr x2, x2, #(1 << 10)      /* ORGN0 */
    orr x2, x2, #(3 << 12)      /* SH0 */
    orr x2, x2, #(2 << 14)      /* TG0: 16 KiB */
    orr x2, x2, #(16 << 16)     /* T1SZ */
    orr x2, x2, #(1 << 23)      /* EPD1: the upper half is not walked */
    orr x2, x2, #(1 << 30)      /* TG1: 16 KiB */
    orr x1, x1, x2
    msr tcr_el2, x1
    msr ttbr0_el2, x0
    isb
    tlbi alle2
    tlbi vmalle1
    dsb nsh
    isb
    mrs x1, sctlr_el2
    orr x1, x1, #(1 << 0)       /* M */
    orr x1, x1, #(1 << 2)       /* C */
    orr x1, x1, #(1 << 12)      /* I */
    orr x1, x1, #(1 << 19)      /* WXN */
    bic x1, x1, #(1 << 23)      /* SPAN clear: PAN is set on every exception */
    msr sctlr_el2, x1
    isb
    msr pan, #1
    ret

/* void probe_flush_translation(void) */
.balign 16
.globl probe_flush_translation
probe_flush_translation:
    bti c
    dsb nsh
    tlbi alle2
    tlbi vmalle1
    dsb nsh
    isb
    ret

/* uint64_t probe_mask_interrupts(void); void probe_restore_interrupts(state) */
.balign 16
.globl probe_mask_interrupts
probe_mask_interrupts:
    bti c
    mrs x0, daif
    msr daifset, #0xf
    ret
.balign 16
.globl probe_restore_interrupts
probe_restore_interrupts:
    bti c
    msr daif, x0
    ret

/* uint64_t probe_open_user_access(void): clear PAN, return the prior state.
 * void probe_close_user_access(state): restore it. */
.balign 16
.globl probe_open_user_access
probe_open_user_access:
    bti c
    mrs x0, pan
    msr pan, #0
    ret
.balign 16
.globl probe_close_user_access
probe_close_user_access:
    bti c
    cbz x0, 1f
    msr pan, #1
1:  ret

/* Trap record accessors. */
.macro field name, offset
.balign 16
.globl \name
\name:
    bti c
    state x1
    ldr x0, [x1, #\offset]
    ret
.endm
field probe_trap_cause, CAUSE
field probe_trap_address, ADDRESS
field probe_value, VALUE
field probe_gadget_ran, GADGET
field probe_guard_failed, GUARD

.balign 16
.globl probe_reset
probe_reset:
    bti c
    state x1
    str xzr, [x1, #CAUSE]
    str xzr, [x1, #ADDRESS]
    str xzr, [x1, #VALUE]
    str xzr, [x1, #GADGET]
    str xzr, [x1, #GUARD]
    ret

/* void probe_sign_slot(slot, tag): store the landing function's address in
 * `slot`, signed in storage form with the slot's address and the type tag
 * as modifier (the loader's modifier of section 7.3). */
.balign 16
.globl probe_sign_slot
probe_sign_slot:
    bti c
    adr x9, routine_landing
    and x10, x0, #0x0000ffffffffffff
    orr x10, x10, x1, lsl #48
    pacia x9, x10
    str x9, [x0]
    ret

/* uint64_t probe_kernel_ia_matches(): whether the host IA pair is exactly
 * the one installed before any protected prologue ran. */
.balign 16
.globl probe_kernel_ia_matches
probe_kernel_ia_matches:
    bti c
    mrs x1, apiakeylo_el1
    ldr x2, =PROBE_KERNEL_IA_LO
    cmp x1, x2
    b.ne .Lkernel_ia_mismatch
    mrs x1, apiakeyhi_el1
    ldr x2, =PROBE_KERNEL_IA_HI
    cmp x1, x2
    b.ne .Lkernel_ia_mismatch
    mov x0, #1
    ret
.Lkernel_ia_mismatch:
    mov x0, #0
    ret

/* uint64_t probe_try(routine, a, b): run one routine below.  Returns 0 when
 * it completed and 1 when it raised a synchronous exception, whose syndrome
 * and fault address are then in the trap record. */
.balign 16
.globl probe_try
probe_try:
    paciasp
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    state x9
    mov x10, sp
    str x10, [x9, #SAVED_SP]
    adr x10, 9f
    str x10, [x9, #RECOVER]
    adrp x10, routines
    add x10, x10, :lo12:routines
    ldr x10, [x10, x0, lsl #3]
    mov x0, x1
    mov x1, x2
    blr x10
    state x9
    str xzr, [x9, #RECOVER]
    mov x0, #0
    b 8f
9:  state x9
    ldr x10, [x9, #SAVED_SP]
    mov sp, x10
    mov x0, #1
8:  ldp x29, x30, [sp], #16
    autiasp
    ret

/* 0: load(address) */
.balign 16
routine_load:
    bti c
    ldr x10, [x0]
    state x9
    str x10, [x9, #VALUE]
    ret

/* 1: store(address, value) */
.balign 16
routine_store:
    bti c
    str x1, [x0]
    ret

/* 2: call(address) */
.balign 16
routine_call:
    paciasp
    stp x29, x30, [sp, #-16]!
    blr x0
    ldp x29, x30, [sp], #16
    autiasp
    ret

/* 3: a function whose saved return address an attacker's stack write
 * replaces with the gadget's address before the epilogue runs. */
.balign 16
routine_return_attack:
    paciasp
    stp x29, x30, [sp, #-16]!
    adr x9, gadget
    str x9, [sp, #8]
    ldp x29, x30, [sp], #16
    autiasp
    ret

/* 4: an indirect branch into the middle of a function. */
.balign 16
routine_jump_attack:
    bti c
    adr x9, routine_landing_middle
    br x9

/* 5: the same protected function with its return address untouched. */
.balign 16
routine_return:
    paciasp
    stp x29, x30, [sp, #-16]!
    state x9
    mov x10, #0x600d
    str x10, [x9, #VALUE]
    ldp x29, x30, [sp], #16
    autiasp
    ret

/* 6: an indirect call to a function's landing pad. */
.balign 16
routine_indirect_call:
    paciasp
    stp x29, x30, [sp, #-16]!
    adr x9, routine_landing
    blr x9
    ldp x29, x30, [sp], #16
    autiasp
    ret

/* 7: use(slot, tag): load the code pointer stored in `slot`, authenticate
 * it for that slot and type tag, and call it. */
.balign 16
routine_pointer_use:
    paciasp
    stp x29, x30, [sp, #-16]!
    ldr x9, [x0]
    and x10, x0, #0x0000ffffffffffff
    orr x10, x10, x1, lsl #48
    autia x9, x10
    blr x9
    ldp x29, x30, [sp], #16
    autiasp
    ret

.balign 16
routine_landing:
    bti c
    state x9
    mov x10, #0x600d
    str x10, [x9, #VALUE]
    ret
routine_landing_middle:
    /* No landing pad: reached only when branch targets are not enforced. */
    state x9
    mov x10, #1
    str x10, [x9, #GADGET]
    ret

/* Reached only when a forged return address is accepted. */
.balign 16
gadget:
    state x9
    mov x10, #1
    str x10, [x9, #GADGET]
    brk #1

/* 8: frame(count): a stack-protected frame that writes `count` bytes into
 * its 64-byte buffer. */
.balign 16
routine_frame:
    bti c
    b probe_protected_frame

/* The kernel upcalls of the architecture package's entry assembly, which
 * the probe never takes. */
.balign 16
.globl probe_unreached
probe_unreached:
    udf #0

/* The stack protector's failure entry (the panic package's in the kernel):
 * record that a frame found its guard changed and abandon the frame, whose
 * return address is not to be trusted. */
.balign 16
.globl tarwin_stack_check_failed
tarwin_stack_check_failed:
    bti c
    state x10
    ldr x9, [x10, #RECOVER]
    cbz x9, probe_unexpected
    str xzr, [x10, #RECOVER]
    mov x11, #1
    str x11, [x10, #GUARD]
    ret x9                      /* not an indirect call: no landing pad there */

/* uint64_t probe_entropy(void): one draw from the CPU's random number
 * generator; 0 when it has none or the draw failed. */
.balign 16
.globl probe_entropy
probe_entropy:
    bti c
    mrs x0, id_aa64isar0_el1
    lsr x0, x0, #60
    cbz x0, 1f
    mrs x0, s3_3_c2_c4_0        /* RNDR */
    b.ne 1f
    mov x0, #0
1:  ret


/* A synchronous exception from EL2 is expected only inside probe_try.  The
 * handler uses x9-x11, which the routines treat as scratch. */
probe_synchronous:
    state x10
    ldr x9, [x10, #RECOVER]
    cbz x9, probe_unexpected
    str xzr, [x10, #RECOVER]
    mrs x11, esr_el2
    str x11, [x10, #CAUSE]
    mrs x11, far_el2
    str x11, [x10, #ADDRESS]
    msr elr_el2, x9
    mrs x11, spsr_el2
    bic x11, x11, #(3 << 10)    /* BTYPE: recovery is not a branch target */
    orr x11, x11, #(1 << 22)    /* PAN: a fault inside the window closes it */
    msr spsr_el2, x11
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

.ltorg

.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "SECURITY-EXECUTION-PROBE aarch64\n"
fail_message: .asciz "FAIL security execution probe\n"
trap_message: .asciz "FAIL unexpected exception\n"

.section .rodata,"a",%progbits
.balign 8
routines:
    .quad routine_load, routine_store, routine_call, routine_return_attack
    .quad routine_jump_attack, routine_return, routine_indirect_call, routine_pointer_use
    .quad routine_frame
symbols:
    .quad probe_text_start, probe_text_end, probe_rodata_end, probe_data_end
    .quad probe_tables_start, probe_tables_end, probe_alias_table
    .quad probe_user_data, probe_user_code, probe_spare, probe_image_end
    .quad gadget, routine_landing, probe_scratch, probe_image_end
    .quad probe_protected, probe_keyed, probe_port_state, probe_process_keys

.section .bss,"aw",%nobits
.balign 16
probe_state: .skip 56
.balign 16
probe_scratch: .skip 32
.balign 16
probe_process_keys: .skip 16
.balign 16
probe_stack_bottom: .skip 262144
probe_stack_top:
