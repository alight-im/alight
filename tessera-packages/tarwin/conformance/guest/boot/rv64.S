// Entry of the Tarwin conformance guest on QEMU's rv64 `virt` machine.
//
// OpenSBI enters the ELF `-kernel` in supervisor mode with a0 = hart id and
// a1 = device tree. Firmware that implements hart-state management enters
// on one hart and leaves the rest stopped until the guest starts them; older
// firmware releases every hart at this entry, so the first to take the boot
// lottery runs the suites and the others park. The stub only
// establishes a stack, zeroed .bss, enabled floating-point state and a trap
// vector that reports instead of hanging. It is conformance scaffolding, not
// the kernel's entry path (tarwin-arch-rv64).
    .section .text.boot, "ax"
    .global _start
_start:
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop
    csrw    sie, zero
    la      t0, guest_boot_lottery
    li      t1, 1
    amoswap.w t1, t1, (t0)
    bnez    t1, 3f
    la      sp, __stack_top
    la      t0, guest_trap_entry
    csrw    stvec, t0
    li      t0, (3 << 13)
    csrs    sstatus, t0
    la      t0, __bss_start
    la      t1, __bss_end
1:  bgeu    t0, t1, 2f
    sd      zero, 0(t0)
    addi    t0, t0, 8
    j       1b
2:  call    guest_main
3:  wfi
    j       3b

    // Entry of a hart started with the SBI hart-state-management extension:
    // a1 is the context the boot hart passed, the top of this hart's stack,
    // with its actor index stored just below.
    .balign 4
    .global guest_secondary_entry
guest_secondary_entry:
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop
    csrw    sie, zero
    mv      sp, a1
    la      t0, guest_trap_entry
    csrw    stvec, t0
    li      t0, (3 << 13)
    csrs    sstatus, t0
    ld      a0, -16(sp)
    addi    sp, sp, -16
    call    guest_secondary
5:  wfi
    j       5b

    // The trap report runs on the stack of the hart that trapped.
    .balign 4
guest_trap_entry:
    li      a0, 0
    csrr    a1, scause
    csrr    a2, sepc
    csrr    a3, stval
    andi    sp, sp, -16
    call    guest_trap
4:  wfi
    j       4b

    // a0..a2 = arguments, a3 = function id, a4 = extension id.
    .global guest_sbi
guest_sbi:
    mv      a6, a3
    mv      a7, a4
    ecall
    ret

    .section .data
    .balign 4
guest_boot_lottery:
    .word   0

    // Low-power idle and its wake sources, for the power cases. Supervisor
    // interrupts stay globally disabled: WFI still returns when an interrupt
    // enabled in sie is pending, and the caller reads sip instead of trapping.
    .section .text.idle, "ax"
    .balign 4
    .global guest_idle_wait
guest_idle_wait:
    wfi
    ret
    // guest_sbi_value(argument, function, extension): the value an SBI call
    // returns, or -1 when the call failed.
    .global guest_sbi_value
guest_sbi_value:
    mv      a6, a1
    mv      a7, a2
    ecall
    bnez    a0, 1f
    mv      a0, a1
    ret
1:  li      a0, -1
    ret
    .global guest_counter
guest_counter:
    rdtime  a0
    ret
    .global guest_interrupt_enable_set
guest_interrupt_enable_set:
    csrs    sie, a0
    ret
    .global guest_interrupt_enable_clear
guest_interrupt_enable_clear:
    csrc    sie, a0
    ret
    .global guest_interrupt_pending
guest_interrupt_pending:
    csrr    a0, sip
    ret
    .global guest_interrupt_pending_clear
guest_interrupt_pending_clear:
    csrc    sip, a0
    ret
