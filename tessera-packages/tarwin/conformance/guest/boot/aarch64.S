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

    // A hosted world for the doorbell case (Gpu.swift, `gpu.doorbell-revocation`):
    // the image, at EL2, is the hosting machine of a kernel at EL1 and a
    // client at EL0 that run under its stage-2 translation. `guest_world_enter`
    // runs the world from the register file at x0 until it traps to EL2, stores
    // the registers and the trap syndrome back, and returns. Word offsets in
    // the file: x0..x30 at 0..30, SP_EL0 31, PC 32, PSTATE 33, ESR_EL2 34,
    // FAR_EL2 35, HPFAR_EL2 36, the host stack 37, the vector taken 38.
    .section .text.world, "ax"
    .global guest_world_enter
guest_world_enter:
    stp     x29, x30, [sp, #-112]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    str     x18, [sp, #96]
    mov     x9, sp
    str     x9, [x0, #296]
    msr     tpidr_el2, x0
    adrp    x9, guest_world_vectors
    add     x9, x9, :lo12:guest_world_vectors
    msr     vbar_el2, x9
    ldr     x9, [x0, #248]
    msr     sp_el0, x9
    ldr     x9, [x0, #256]
    msr     elr_el2, x9
    ldr     x9, [x0, #264]
    msr     spsr_el2, x9
    isb
    mov     x30, x0
    ldp     x0, x1, [x30, #0]
    ldp     x2, x3, [x30, #16]
    ldp     x4, x5, [x30, #32]
    ldp     x6, x7, [x30, #48]
    ldp     x8, x9, [x30, #64]
    ldp     x10, x11, [x30, #80]
    ldp     x12, x13, [x30, #96]
    ldp     x14, x15, [x30, #112]
    ldp     x16, x17, [x30, #128]
    ldp     x18, x19, [x30, #144]
    ldp     x20, x21, [x30, #160]
    ldp     x22, x23, [x30, #176]
    ldp     x24, x25, [x30, #192]
    ldp     x26, x27, [x30, #208]
    ldp     x28, x29, [x30, #224]
    ldr     x30, [x30, #240]
    eret

guest_world_leave:
    mrs     x0, tpidr_el2
    str     x1, [x0, #304]
    stp     x2, x3, [x0, #16]
    stp     x4, x5, [x0, #32]
    stp     x6, x7, [x0, #48]
    stp     x8, x9, [x0, #64]
    stp     x10, x11, [x0, #80]
    stp     x12, x13, [x0, #96]
    stp     x14, x15, [x0, #112]
    stp     x16, x17, [x0, #128]
    stp     x18, x19, [x0, #144]
    stp     x20, x21, [x0, #160]
    stp     x22, x23, [x0, #176]
    stp     x24, x25, [x0, #192]
    stp     x26, x27, [x0, #208]
    stp     x28, x29, [x0, #224]
    str     x30, [x0, #240]
    ldp     x2, x3, [sp], #16
    stp     x2, x3, [x0, #0]
    mrs     x9, sp_el0
    str     x9, [x0, #248]
    mrs     x9, elr_el2
    str     x9, [x0, #256]
    mrs     x9, spsr_el2
    str     x9, [x0, #264]
    mrs     x9, esr_el2
    str     x9, [x0, #272]
    mrs     x9, far_el2
    str     x9, [x0, #280]
    mrs     x9, hpfar_el2
    str     x9, [x0, #288]
    adrp    x9, guest_vectors
    add     x9, x9, :lo12:guest_vectors
    msr     vbar_el2, x9
    isb
    ldr     x9, [x0, #296]
    mov     sp, x9
    ldr     x18, [sp, #96]
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #112
    ret

    .macro  guest_world_vector index
    .balign 0x80
    stp     x0, x1, [sp, #-16]!
    mov     x1, #\index
    b       guest_world_leave
    .endm

    .balign 0x800
guest_world_vectors:
    .set    index, 0
    .rept   16
    guest_world_vector index
    .set    index, index + 1
    .endr

    // The world's translation and control registers, from eight words at x0:
    // VTTBR_EL2, VTCR_EL2, HCR_EL2, TTBR0_EL1, TCR_EL1, MAIR_EL1, SCTLR_EL1,
    // VBAR_EL1. Returns the HCR_EL2 it replaced.
    .global guest_world_configure
guest_world_configure:
    mrs     x1, hcr_el2
    ldr     x9, [x0, #0]
    msr     vttbr_el2, x9
    ldr     x9, [x0, #8]
    msr     vtcr_el2, x9
    ldr     x9, [x0, #24]
    msr     ttbr0_el1, x9
    ldr     x9, [x0, #32]
    msr     tcr_el1, x9
    ldr     x9, [x0, #40]
    msr     mair_el1, x9
    ldr     x9, [x0, #56]
    msr     vbar_el1, x9
    ldr     x9, [x0, #48]
    msr     sctlr_el1, x9
    ldr     x9, [x0, #16]
    msr     hcr_el2, x9
    isb
    tlbi    alle1is
    dsb     ish
    isb
    mov     x0, x1
    ret
    // Leave the world: stage-1 translation off again, the saved HCR_EL2 back.
    .global guest_world_restore
guest_world_restore:
    msr     sctlr_el1, x1
    msr     hcr_el2, x0
    isb
    tlbi    alle1is
    dsb     ish
    isb
    ret
    // Every stage-1 and stage-2 translation of the world, on every processor.
    .global guest_world_invalidate
guest_world_invalidate:
    dsb     ish
    tlbi    alle1is
    dsb     ish
    isb
    ret
    // The world kernel's exception registers, to four words at x0:
    // ESR_EL1, FAR_EL1, ELR_EL1, SPSR_EL1.
    .global guest_world_kernel_exception
guest_world_kernel_exception:
    mrs     x9, esr_el1
    str     x9, [x0, #0]
    mrs     x9, far_el1
    str     x9, [x0, #8]
    mrs     x9, elr_el1
    str     x9, [x0, #16]
    mrs     x9, spsr_el1
    str     x9, [x0, #24]
    ret
    // What the hosting machine sets to deliver a synchronous exception to the
    // world's kernel: x0 = ESR_EL1, x1 = FAR_EL1, x2 = ELR_EL1, x3 = SPSR_EL1.
    .global guest_world_deliver
guest_world_deliver:
    msr     esr_el1, x0
    msr     far_el1, x1
    msr     elr_el1, x2
    msr     spsr_el1, x3
    isb
    ret
    .global guest_world_kernel_page
guest_world_kernel_page:
    adrp    x0, guest_world_kernel_vectors
    add     x0, x0, :lo12:guest_world_kernel_vectors
    ret
    .global guest_world_client_page
guest_world_client_page:
    adrp    x0, guest_world_client
    add     x0, x0, :lo12:guest_world_client
    ret

    // The world kernel's vector table, on a translation page of its own.
    // Each vector reports to the hosting machine which one was taken; the
    // case reads the kernel's exception registers there and never resumes it.
    .balign 0x4000
guest_world_kernel_vectors:
    .set    index, 0
    .rept   16
    .balign 0x80
    hvc     #index
    b       .
    .set    index, index + 1
    .endr

    // The client, on a page of its own: one access to the address in x0,
    // then a system call that names the routine. Routines are 16 bytes apart.
    .balign 0x4000
guest_world_client:
    str     w1, [x0]                // 0: the notification store
    svc     #0
    b       .
    nop
    ldr     w1, [x0]                // 1: a load
    svc     #1
    b       .
    nop
    str     w1, [x0, #8]            // 2: a store beside the notification bytes
    svc     #2
    b       .
    nop
    strb    w1, [x0]                // 3: a store of the wrong width
    svc     #3
    b       .
    nop
    br      x0                      // 4: a fetch
    svc     #4
    b       .
    nop
    .balign 0x4000

    // Storage-form pointer signing for the loader's authenticated
    // relocations: PACIA and AUTIA under an instruction key A installed here.
    // The key is enabled only around the one instruction, so the rest of the
    // image runs as it was compiled. x0 is the pointer, x1 the modifier.
    .arch_extension pauth
    .section .text.pointer_keys, "ax"
    .macro  guest_instruction_key_on
    ldr     x9, =0x0f1e2d3c4b5a6978
    msr     apiakeylo_el1, x9
    ldr     x9, =0x8796a5b4c3d2e1f0
    msr     apiakeyhi_el1, x9
    mrs     x10, sctlr_el2
    orr     x9, x10, #(1 << 31)     // EnIA
    msr     sctlr_el2, x9
    isb
    .endm
    .macro  guest_instruction_key_off
    msr     sctlr_el2, x10
    isb
    .endm
    .global guest_pointer_sign
guest_pointer_sign:
    guest_instruction_key_on
    pacia   x0, x1
    guest_instruction_key_off
    ret
    .global guest_pointer_authenticate
guest_pointer_authenticate:
    guest_instruction_key_on
    autia   x0, x1
    guest_instruction_key_off
    ret
    // Whether the processor implements address authentication at all
    // (ID_AA64ISAR1_EL1 APA or API, or ID_AA64ISAR2_EL1 APA3).
    .global guest_pointer_keys_present
guest_pointer_keys_present:
    mrs     x9, id_aa64isar1_el1
    ubfx    x0, x9, #4, #8
    mrs     x9, S3_0_C0_C6_2        // ID_AA64ISAR2_EL1
    ubfx    x9, x9, #12, #4
    orr     x0, x0, x9
    cmp     x0, #0
    cset    x0, ne
    ret
    .ltorg
