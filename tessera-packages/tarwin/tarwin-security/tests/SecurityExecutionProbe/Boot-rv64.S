/*
 * Bare-metal harness for the security execution probe on rv64.
 *
 * QEMU's firmware enters in S-mode with translation off.  This file gives
 * Probe.swift the instructions it cannot write itself: turning Sv48
 * translation on with `sstatus.SUM` clear, the accesses an attacker would
 * make, and recovery from the trap each one must raise.  The SBI console
 * and reset calls are the harness's reporting path, not kernel
 * functionality.
 *
 * Landing pads (Zicfilp) and the shadow stack (Zicfiss) in S-mode are
 * switched by M-mode's menvcfg, which the firmware changes for a supervisor
 * through the SBI firmware-features extension.  The harness asks for each
 * at start; a firmware or CPU without them answers with an error and the
 * cases that need them are reported as not run.  The Swift code of the
 * probe is not compiled with landing pads, so each control is armed around
 * the routine that exercises it and disarmed before control returns.
 */

/* probe_state fields */
.set RECOVER, 0
.set SAVED_SP, 8
.set CAUSE, 16
.set ADDRESS, 24
.set VALUE, 32
.set GADGET, 40
.set GUARD, 48
.set FEATURES, 56               /* bit 0 landing pads, bit 1 shadow stack */
.set ARMED, 64

.set FWFT, 0x46574654           /* SBI firmware features; function 0 is set */
.set FWFT_LANDING_PAD, 1
.set FWFT_SHADOW_STACK, 2
.set CSR_SSP, 0x011

/* a0 = SBI error from setting firmware feature `feature` to `value`.
 * Changes a0-a2, a6 and a7 only. */
.macro firmware_feature feature, value
    li a7, FWFT
    li a6, 0
    li a0, \feature
    li a1, \value
    li a2, 0
    ecall
.endm

/* sspush ra / sspopchk ra, by encoding: the assembler is not told about
 * Zicfiss, and these are executed only when the shadow stack is armed. */
.macro shadow_push_ra
    .4byte 0xce104073
.endm
.macro shadow_pop_check_ra
    .4byte 0xcdc0c073
.endm
/* lpad 0 (auipc x0, 0): a landing pad any indirect branch may target. */
.macro landing_pad
    .4byte 0x00000017
.endm

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    la t0, probe_trap
    csrw stvec, t0
    li t0, 0x6600               /* FS and VS off */
    csrc sstatus, t0
    li t0, 0x40000              /* SUM clear */
    csrc sstatus, t0
    la sp, probe_stack_top
    mv fp, zero
    /* A control counts as available when the firmware both grants it and
     * takes it back. */
    li s1, 0
    firmware_feature FWFT_LANDING_PAD, 1
    bnez a0, 2f
    firmware_feature FWFT_LANDING_PAD, 0
    bnez a0, 2f
    ori s1, s1, 1
2:  firmware_feature FWFT_SHADOW_STACK, 1
    bnez a0, 3f
    firmware_feature FWFT_SHADOW_STACK, 0
    bnez a0, 3f
    ori s1, s1, 2
3:  la t0, probe_state
    sd s1, FEATURES(t0)
    call probe_main
    bnez a0, 1f
    la a0, pass_message
    call probe_write
    j shutdown
1:  la a0, fail_message
    call probe_write
shutdown:
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

/* void probe_write(const char *text): a NUL-terminated line to the SBI
 * console. */
.globl probe_write
probe_write:
    mv t2, a0
1:  lbu a0, 0(t2)
    beqz a0, 2f
    li a7, 1
    li a6, 0
    ecall
    addi t2, t2, 1
    j 1b
2:  ret

/* uint64_t probe_symbol(index): an address of the image layout. */
.globl probe_symbol
probe_symbol:
    la t0, symbols
    slli a0, a0, 3
    add t0, t0, a0
    ld a0, 0(t0)
    ret

/* uint64_t probe_feature(index): 0 landing pads, 1 shadow stack; nonzero
 * when the firmware arms the control for S-mode. */
.globl probe_feature
probe_feature:
    la t0, probe_state
    ld t0, FEATURES(t0)
    srl a0, t0, a0
    andi a0, a0, 1
    ret

/* Arm landing pads for the code that follows.  Changes t0-t2 and a0-a7. */
arm_landing_pads:
    mv t2, ra
    la t0, probe_state
    li t1, 1
    sd t1, ARMED(t0)
    firmware_feature FWFT_LANDING_PAD, 1
    mv ra, t2
    ret

/* Arm the shadow stack, empty, for the code that follows. */
arm_shadow_stack:
    mv t2, ra
    la t0, probe_state
    li t1, 1
    sd t1, ARMED(t0)
    firmware_feature FWFT_SHADOW_STACK, 1
    la t0, probe_shadow_stack
    li t1, 4096
    add t0, t0, t1
    csrw CSR_SSP, t0
    mv ra, t2
    ret

/* Disarm both controls. */
disarm:
    mv t2, ra
    firmware_feature FWFT_LANDING_PAD, 0
    firmware_feature FWFT_SHADOW_STACK, 0
    la t0, probe_state
    sd zero, ARMED(t0)
    mv ra, t2
    ret

/* void probe_enable_protections(root): Sv48 translation through `root`.
 * S-mode never executes a user page, and with SUM clear never touches one. */
.globl probe_enable_protections
probe_enable_protections:
    srli a0, a0, 12
    li t0, 9
    slli t0, t0, 60
    or a0, a0, t0
    csrw satp, a0
    sfence.vma
    ret

/* void probe_flush_translation(void) */
.globl probe_flush_translation
probe_flush_translation:
    sfence.vma
    ret

/* uint64_t probe_mask_interrupts(void); void probe_restore_interrupts(state) */
.globl probe_mask_interrupts
probe_mask_interrupts:
    csrrci a0, sstatus, 2
    ret
.globl probe_restore_interrupts
probe_restore_interrupts:
    andi a0, a0, 2
    csrs sstatus, a0
    ret

/* uint64_t probe_open_user_access(void): set SUM, return the prior status.
 * void probe_close_user_access(state): restore SUM. */
.globl probe_open_user_access
probe_open_user_access:
    li t0, 0x40000
    csrrs a0, sstatus, t0
    ret
.globl probe_close_user_access
probe_close_user_access:
    li t0, 0x40000
    and a0, a0, t0
    bnez a0, 1f
    csrc sstatus, t0
1:  ret

/* Trap record accessors. */
.macro field name, offset
.globl \name
\name:
    la t0, probe_state
    ld a0, \offset(t0)
    ret
.endm
field probe_trap_cause, CAUSE
field probe_trap_address, ADDRESS
field probe_value, VALUE
field probe_gadget_ran, GADGET
field probe_guard_failed, GUARD

.globl probe_reset
probe_reset:
    la t0, probe_state
    sd zero, CAUSE(t0)
    sd zero, ADDRESS(t0)
    sd zero, VALUE(t0)
    sd zero, GADGET(t0)
    sd zero, GUARD(t0)
    ret

/* uint64_t probe_try(routine, a, b): run one routine below.  Returns 0 when
 * it completed and 1 when it trapped; the cause and the trap value are then
 * in the trap record. */
.globl probe_try
probe_try:
    addi sp, sp, -16
    sd ra, 8(sp)
    la t0, probe_state
    sd sp, SAVED_SP(t0)
    la t1, 9f
    sd t1, RECOVER(t0)
    la t1, routines
    slli a0, a0, 3
    add t1, t1, a0
    ld t1, 0(t1)
    mv a0, a1
    mv a1, a2
    jalr t1
    la t0, probe_state
    sd zero, RECOVER(t0)
    li a0, 0
    j 8f
.balign 4
9:  li a0, 1
8:  ld ra, 8(sp)
    addi sp, sp, 16
    ret

/* 0: load(address) */
routine_load:
    ld t1, 0(a0)
    la t0, probe_state
    sd t1, VALUE(t0)
    ret

/* 1: store(address, value) */
routine_store:
    sd a1, 0(a0)
    ret

/* 2: call(address) */
routine_call:
    addi sp, sp, -16
    sd ra, 8(sp)
    jalr a0
    ld ra, 8(sp)
    addi sp, sp, 16
    ret

/* 3: a function whose saved return address an attacker's stack write
 * replaces with the gadget's address before the epilogue runs.  Selected
 * only when the shadow stack is available. */
routine_return_attack:
    addi sp, sp, -16
    sd ra, 8(sp)
    call arm_shadow_stack
    call victim_forged
    call disarm
    ld ra, 8(sp)
    addi sp, sp, 16
    ret
victim_forged:
    shadow_push_ra
    addi sp, sp, -16
    sd ra, 8(sp)
    la t1, gadget
    sd t1, 8(sp)
    ld ra, 8(sp)
    addi sp, sp, 16
    shadow_pop_check_ra
    ret

/* Reached only when a forged return address is accepted. */
.balign 4
gadget:
    la t0, probe_state
    li t1, 1
    sd t1, GADGET(t0)
    ebreak

/* 4: an indirect branch into the middle of a function.  Selected only when
 * landing pads are available. */
routine_jump_attack:
    addi sp, sp, -16
    sd ra, 8(sp)
    call arm_landing_pads
    la t1, routine_landing_middle
    jalr t1
    call disarm
    ld ra, 8(sp)
    addi sp, sp, 16
    ret

/* 5: a function that returns to its caller, its return address checked
 * against the shadow stack when there is one. */
routine_return:
    la t0, probe_state
    ld t0, FEATURES(t0)
    andi t0, t0, 2
    bnez t0, 1f
    la t0, probe_state
    li t1, 0x600d
    sd t1, VALUE(t0)
    ret
1:  addi sp, sp, -16
    sd ra, 8(sp)
    call arm_shadow_stack
    call victim_protected
    call disarm
    ld ra, 8(sp)
    addi sp, sp, 16
    ret
victim_protected:
    shadow_push_ra
    addi sp, sp, -16
    sd ra, 8(sp)
    la t0, probe_state
    li t1, 0x600d
    sd t1, VALUE(t0)
    ld ra, 8(sp)
    addi sp, sp, 16
    shadow_pop_check_ra
    ret

/* 6: an indirect call to a function's landing pad, with landing pads armed
 * when there are any. */
routine_indirect_call:
    addi sp, sp, -16
    sd ra, 8(sp)
    la t0, probe_state
    ld t0, FEATURES(t0)
    andi t0, t0, 1
    beqz t0, 1f
    call arm_landing_pads
1:  la t1, routine_landing
    jalr t1
    call disarm
    ld ra, 8(sp)
    addi sp, sp, 16
    ret

.balign 4
routine_landing:
    landing_pad
    la t0, probe_state
    li t1, 0x600d
    sd t1, VALUE(t0)
    ret

/* A function with a landing pad at its entry and none in its middle. */
.balign 4
routine_guarded:
    landing_pad
    nop
.balign 4
routine_landing_middle:
    la t0, probe_state
    li t1, 1
    sd t1, GADGET(t0)
    ret

/* 8: frame(count): a stack-protected frame that writes `count` bytes into
 * its 64-byte buffer. */
routine_frame:
    tail probe_protected_frame

/* The stack protector's failure entry (the panic package's in the kernel):
 * record that a frame found its guard changed and abandon the frame, whose
 * return address is not to be trusted. */
.globl tarwin_stack_check_failed
tarwin_stack_check_failed:
    la t0, probe_state
    ld t1, RECOVER(t0)
    beqz t1, unexpected
    sd zero, RECOVER(t0)
    li t2, 1
    sd t2, GUARD(t0)
    ld sp, SAVED_SP(t0)
    jr t1

/* uint64_t probe_entropy(void): this machine has no random number
 * generator the guest can reach, so the guard is drawn from the timer.
 * That is not entropy; it gives the frame cases a guard to check and says
 * nothing about the guard's unpredictability. */
.globl probe_entropy
probe_entropy:
    rdtime a0
    li t0, 0x9e3779b97f4a7c15
    mul a0, a0, t0
    ret

/* 7 needs pointer signing; Probe.swift never selects it on this ISA. */
routine_absent:
    unimp

/* The kernel upcalls of the architecture package's entry assembly, which
 * the probe never takes. */
.globl probe_unreached
probe_unreached:
    unimp

/* A trap is expected only inside probe_try.  Interrupts are never enabled
 * and the probe stays in S-mode, so recovery unwinds to the saved stack
 * without returning through the trapped context.  t0-t2 are scratch to the
 * routines. */
.balign 4
probe_trap:
    la t0, probe_state
    ld t1, RECOVER(t0)
    beqz t1, unexpected
    sd zero, RECOVER(t0)
    csrr t2, scause
    sd t2, CAUSE(t0)
    csrr t2, stval
    sd t2, ADDRESS(t0)
    ld sp, SAVED_SP(t0)
    li t2, 0x40000              /* a fault inside the window closes it */
    csrc sstatus, t2
    ld t2, ARMED(t0)
    beqz t2, 1f
    /* A refused branch or return leaves its control armed: disarm before
     * the indirect jump below, and forget the expected landing pad. */
    firmware_feature FWFT_LANDING_PAD, 0
    firmware_feature FWFT_SHADOW_STACK, 0
    sd zero, ARMED(t0)
    li t2, 0x800000             /* SPELP */
    csrc sstatus, t2
1:  jr t1
unexpected:
    la a0, trap_message
    call probe_write
    j shutdown

.section .rodata,"a",@progbits
pass_message: .asciz "SECURITY-EXECUTION-PROBE rv64\n"
fail_message: .asciz "FAIL security execution probe\n"
trap_message: .asciz "FAIL unexpected trap\n"
.balign 8
routines:
    .quad routine_load, routine_store, routine_call, routine_return_attack
    .quad routine_jump_attack, routine_return, routine_indirect_call, routine_absent
    .quad routine_frame
symbols:
    .quad probe_text_start, probe_text_end, probe_rodata_end, probe_data_end
    .quad probe_tables_start, probe_tables_end, probe_alias_table
    .quad probe_user_data, probe_user_code, probe_spare, probe_image_end
    .quad gadget, routine_landing, probe_scratch, probe_shadow_stack
    .quad probe_protected, probe_keyed, probe_port_state

.section .bss,"aw",@nobits
.balign 16
probe_state: .zero 72
.balign 16
probe_scratch: .zero 32
.balign 16
    .zero 262144
probe_stack_top:
