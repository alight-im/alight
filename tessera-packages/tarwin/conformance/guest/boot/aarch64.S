// Entry of the Tarwin conformance guest on QEMU's aarch64 `virt` machine.
//
// QEMU enters an ELF `-kernel` at its entry point in EL2 (virtualization=on)
// with the MMU off and interrupts masked. This stub only establishes what
// compiled Swift needs — a stack, zeroed .bss, untrapped floating point and a
// vector table that reports instead of hanging — and calls the Swift entry.
// It is conformance scaffolding, not the kernel's entry path; that lives in
// tarwin-arch-aarch64 and is exercised by its own suites.
    .section .text.boot, "ax"
    .global _start
_start:
    msr     daifset, #0xf
    adrp    x9, __stack_top
    add     x9, x9, :lo12:__stack_top
    mov     sp, x9
    // Leave floating point and Advanced SIMD untrapped at EL2 and below.
    mrs     x9, cptr_el2
    bic     x9, x9, #(1 << 10)
    bic     x9, x9, #(1 << 31)
    msr     cptr_el2, x9
    mov     x9, #(3 << 20)
    msr     cpacr_el1, x9
    adrp    x9, guest_vectors
    add     x9, x9, :lo12:guest_vectors
    msr     vbar_el2, x9
    isb
    adrp    x9, __bss_start
    add     x9, x9, :lo12:__bss_start
    adrp    x10, __bss_end
    add     x10, x10, :lo12:__bss_end
1:  cmp     x9, x10
    b.hs    2f
    str     xzr, [x9], #8
    b       1b
2:  bl      guest_main
3:  wfe
    b       3b

    // Entry of a processor started with PSCI CPU_ON: x0 is the context the
    // boot processor passed, the top of this processor's stack, with its
    // actor index stored just below.
    .global guest_secondary_entry
guest_secondary_entry:
    msr     daifset, #0xf
    mov     sp, x0
    mrs     x9, cptr_el2
    bic     x9, x9, #(1 << 10)
    bic     x9, x9, #(1 << 31)
    msr     cptr_el2, x9
    mov     x9, #(3 << 20)
    msr     cpacr_el1, x9
    adrp    x9, guest_vectors
    add     x9, x9, :lo12:guest_vectors
    msr     vbar_el2, x9
    isb
    ldr     x0, [sp, #-16]
    sub     sp, sp, #16
    bl      guest_secondary
4:  wfe
    b       4b

    // PSCI over the SMC conduit: QEMU's `virt` machine without EL3 services
    // PSCI calls made with SMC from EL2.
    .global guest_psci
guest_psci:
    smc     #0
    ret

    .macro  guest_vector index
    .balign 0x80
    mov     x0, #\index
    mrs     x1, esr_el2
    mrs     x2, elr_el2
    mrs     x3, far_el2
    b       guest_trap
    .endm

    .balign 0x800
guest_vectors:
    guest_vector 0
    guest_vector 1
    guest_vector 2
    guest_vector 3
    guest_vector 4
    guest_vector 5
    guest_vector 6
    guest_vector 7
    guest_vector 8
    guest_vector 9
    guest_vector 10
    guest_vector 11
    guest_vector 12
    guest_vector 13
    guest_vector 14
    guest_vector 15

    // Low-power idle and its wake sources, for the power cases. The guest
    // keeps interrupts masked: WFI still returns when an enabled interrupt is
    // pending at the interrupt controller, and the caller then acknowledges
    // it through the CPU interface instead of taking an exception.
    .section .text.idle, "ax"
    .global guest_idle_wait
guest_idle_wait:
    wfi
    ret
    .global guest_counter
guest_counter:
    isb
    mrs     x0, cntpct_el0
    ret
    .global guest_counter_frequency
guest_counter_frequency:
    mrs     x0, cntfrq_el0
    ret
    // The EL2 physical timer: compare value in x0, enabled and unmasked.
    .global guest_wake_timer_set
guest_wake_timer_set:
    msr     cnthp_cval_el2, x0
    mov     x9, #1
    msr     cnthp_ctl_el2, x9
    isb
    ret
    .global guest_wake_timer_off
guest_wake_timer_off:
    msr     cnthp_ctl_el2, xzr
    isb
    ret
    // Bit 2 is the timer condition: enabled and the compare value reached.
    .global guest_wake_timer_status
guest_wake_timer_status:
    mrs     x0, cnthp_ctl_el2
    ret
    // This processor's GICv3 CPU interface: system-register access, every
    // priority admitted, group 1 delivered.
    .global guest_interrupt_interface_enable
guest_interrupt_interface_enable:
    mrs     x9, S3_4_C12_C9_5       // ICC_SRE_EL2
    orr     x9, x9, #0x1            // SRE
    orr     x9, x9, #0x8            // Enable
    msr     S3_4_C12_C9_5, x9
    isb
    mov     x9, #0xff
    msr     S3_0_C4_C6_0, x9        // ICC_PMR_EL1
    mov     x9, #1
    msr     S3_0_C12_C12_7, x9      // ICC_IGRPEN1_EL1
    isb
    ret
    // Acknowledge the highest-priority pending group 1 interrupt (1023 when
    // none is pending), and end one.
    .global guest_interrupt_take
guest_interrupt_take:
    mrs     x0, S3_0_C12_C12_0      // ICC_IAR1_EL1
    ret
    .global guest_interrupt_end
guest_interrupt_end:
    msr     S3_0_C12_C12_1, x0      // ICC_EOIR1_EL1
    isb
    ret
    .global guest_interrupt_send
guest_interrupt_send:
    msr     S3_0_C12_C11_5, x0      // ICC_SGI1R_EL1
    isb
    ret
    .global guest_processor_affinity
guest_processor_affinity:
    mrs     x0, mpidr_el1
    ret
