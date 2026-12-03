/*
 * Bare-metal harness for Tarwin's aarch64 firmware idle states
 * (tarwin_aarch64_cpu_suspend), run on QEMU's virt machine.
 *
 * The image starts at EL3 and leaves a small PSCI firmware stand-in there,
 * because QEMU's built-in PSCI has no power-down idle state.  The stand-in
 * answers PSCI_VERSION, PSCI_FEATURES and CPU_SUSPEND.  For a standby state
 * it waits for an interrupt and returns.  For a power-down state it waits
 * for an interrupt, then does what removing power does: it overwrites every
 * general register, the EL2 stack pointer and the EL2 system registers a
 * kernel relies on, and starts the CPU at the entry point the call named,
 * at EL2 with the MMU off and x0 = the context identifier.
 *
 * The kernel side is the LiveTranslationProbe arrangement: linked in the
 * upper half, loaded at physical addresses, translation turned on by the
 * package's own code.  Semihosting is the harness exit path only.  The
 * fixed device addresses are QEMU virt's: GICD at 0x08000000, CPU0's
 * redistributor at 0x080a0000 and its SGI frame at 0x080b0000.
 */
.arch armv8.5-a
.arch_extension sve

.equ GICD_BASE, 0x08000000
.equ GICR_BASE, 0x080a0000
.equ GICR_SGI_BASE, 0x080b0000
.equ TIMER_PPI, 26                /* EL2 physical timer */
.equ SCTLR_CFI_BITS, (1 << 36) | (1 << 31) | (1 << 30) | (1 << 27) | (1 << 26)
.equ CAPTURE_WORDS, 36

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    adr x9, el3_vectors
    msr vbar_el3, x9
    mov x9, #(1 << 8)             /* CPTR_EL3.EZ: SVE registers reach EL2 */
    msr cptr_el3, x9
    /* NS, RES1[5:4], HCE, RW, and APK | API so EL2 owns the PAC keys. */
    mov x9, #0x531
    orr x9, x9, #(3 << 16)
    msr scr_el3, x9
    mov x9, #0xf                  /* ICC_SRE_EL3: SRE, DFB, DIB, Enable */
    msr icc_sre_el3, x9
    isb

    /* The secure side of the interrupt controller: affinity routing in both
     * states, non-secure Group 1 on, the redistributor awake and every
     * per-CPU interrupt handed to non-secure Group 1. */
    mov x9, #GICD_BASE
    mov w10, #0x32                /* ARE_NS | ARE_S | EnableGrp1NS */
    str w10, [x9]
    mov x9, #GICR_BASE
    ldr w10, [x9, #0x14]          /* GICR_WAKER */
    bic w10, w10, #2
    str w10, [x9, #0x14]
1:  ldr w10, [x9, #0x14]
    tst w10, #6
    b.ne 1b
    mov x9, #GICR_SGI_BASE
    mov w10, #0xffffffff
    str w10, [x9, #0x80]          /* GICR_IGROUPR0 */
    dsb sy

    mov x9, #0x3c9                /* EL2h, DAIF masked */
    msr spsr_el3, x9
    adr x9, el2_start
    msr elr_el3, x9
    isb
    eret

el2_start:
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
    msr cptr_el2, xzr             /* CPACR layout: FP, SVE and SME trapped */
    isb

    /* Kernel pointer-authentication keys and the control-flow bits, the way
     * the kernel entry leaves them. */
    adr x9, probe_keys
    ldp x10, x11, [x9, #0]
    msr apiakeylo_el1, x10
    msr apiakeyhi_el1, x11
    ldp x10, x11, [x9, #16]
    msr apibkeylo_el1, x10
    msr apibkeyhi_el1, x11
    ldp x10, x11, [x9, #32]
    msr apdakeylo_el1, x10
    msr apdakeyhi_el1, x11
    ldp x10, x11, [x9, #48]
    msr apdbkeylo_el1, x10
    msr apdbkeyhi_el1, x11
    ldp x10, x11, [x9, #64]
    msr apgakeylo_el1, x10
    msr apgakeyhi_el1, x11
    ldr x10, =SCTLR_CFI_BITS
    mrs x11, sctlr_el2
    orr x11, x11, x10
    msr sctlr_el2, x11
    isb

    /* The EL2 timer's interrupt: enabled, ordinary priority. */
    mov x9, #GICR_SGI_BASE
    mov w11, #0xa0
    strb w11, [x9, #(0x400 + TIMER_PPI)]
    mov w10, #(1 << TIMER_PPI)
    str w10, [x9, #0x100]         /* GICR_ISENABLER0 */
    dsb sy
    mov x0, #0xf0
    bl tarwin_aarch64_gic_cpu_init
    cmp x0, #1
    mov x0, #1
    b.ne probe_fail

    bl probe_boot               /* returns only to report a failure */
    b probe_fail
    .ltorg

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
    .ltorg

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
address_of probe_keys_address, probe_keys

/* uint64_t probe_memory_features(void): ID_AA64MMFR0_EL1. */
.balign 16
.globl probe_memory_features
probe_memory_features:
    bti c
    mrs x0, id_aa64mmfr0_el1
    ret

/* uint64_t probe_suspend_calls(void): CPU_SUSPEND calls the stand-in saw. */
.balign 16
.globl probe_suspend_calls
probe_suspend_calls:
    bti c
    adrp x0, suspend_calls
    ldr x0, [x0, :lo12:suspend_calls]
    ret

/* void probe_seed(void): give the registers that have no other use here
 * values a restore has to reproduce. */
.balign 16
.globl probe_seed
probe_seed:
    bti c
    ldr x9, =0xffff900047300000
    msr tpidr_el1, x9
    ldr x9, =0x1111222233334444
    msr tpidr_el2, x9
    ldr x9, =0x5555666677778888
    msr tpidr_el0, x9
    ldr x9, =0x9999aaaabbbbcccc
    msr tpidrro_el0, x9
    ldr x9, =0x0000004000001230
    msr sp_el0, x9
    msr dit, #1
    mov x9, #3
    msr icc_bpr1_el1, x9
    mrs x10, cptr_el2
    orr x9, x10, #(3 << 16)
    msr cptr_el2, x9
    isb
    mov x9, #1                    /* 256-bit vectors where implemented */
    msr zcr_el2, x9
    msr cptr_el2, x10
    isb
    ret
    .ltorg

/* void probe_capture(uint64_t words[CAPTURE_WORDS]): the registers a
 * power-down state loses and the kernel needs back. */
.balign 16
.globl probe_capture
probe_capture:
    bti c
    .macro capture reg
    mrs x9, \reg
    str x9, [x0], #8
    .endm
    capture sctlr_el2
    capture tcr_el2
    capture mair_el2
    capture ttbr0_el2
    capture s3_4_c2_c0_1          /* TTBR1_EL2 */
    capture vbar_el2
    capture hcr_el2
    capture cptr_el2
    capture mdcr_el2
    capture cnthctl_el2
    capture tpidr_el1
    capture tpidr_el2
    capture tpidr_el0
    capture tpidrro_el0
    capture sp_el0
    capture icc_sre_el2
    capture icc_ctlr_el1
    capture icc_pmr_el1
    capture icc_bpr1_el1
    capture icc_igrpen1_el1
    mrs x9, cnthp_ctl_el2
    and x9, x9, #3                /* not ISTATUS, which is the time passing */
    str x9, [x0], #8
    capture cnthp_cval_el2
    capture pan
    capture ssbs
    capture dit
    mrs x10, cptr_el2
    orr x9, x10, #(3 << 16)
    msr cptr_el2, x9
    isb
    capture zcr_el2
    msr cptr_el2, x10
    isb
    capture apiakeylo_el1
    capture apiakeyhi_el1
    capture apibkeylo_el1
    capture apibkeyhi_el1
    capture apdakeylo_el1
    capture apdakeyhi_el1
    capture apdbkeylo_el1
    capture apdbkeyhi_el1
    capture apgakeylo_el1
    capture apgakeyhi_el1
    ret

/* void probe_arm_timer(ticks): the EL2 timer fires `ticks` from now. */
.balign 16
.globl probe_arm_timer
probe_arm_timer:
    bti c
    mrs x9, cntpct_el0
    add x9, x9, x0
    msr cnthp_cval_el2, x9
    mov x9, #1
    msr cnthp_ctl_el2, x9
    isb
    ret

/* void probe_stop_timer(void) */
.balign 16
.globl probe_stop_timer
probe_stop_timer:
    bti c
    msr cnthp_ctl_el2, xzr
    isb
    ret

/* void probe_set_vector_access(on): CPTR_EL2.ZEN, so a suspend can be
 * asked for while scalable vector state is reachable. */
.balign 16
.globl probe_set_vector_access
probe_set_vector_access:
    bti c
    mrs x9, cptr_el2
    bic x9, x9, #(3 << 16)
    cbz x0, 1f
    orr x9, x9, #(3 << 16)
1:  msr cptr_el2, x9
    isb
    ret

/* void probe_set_debug_mask(on): PSTATE.D. */
.balign 16
.globl probe_set_debug_mask
probe_set_debug_mask:
    bti c
    cbz x0, 1f
    msr daifset, #8
    ret
1:  msr daifclr, #8
    ret

/* uint64_t probe_suspend_checked(power_state, block): call
 * tarwin_aarch64_cpu_suspend with known values in every callee-saved
 * register.  Returns its result, with bit 8 set when one of them, or the
 * stack pointer, came back different. */
.balign 16
.globl probe_suspend_checked
probe_suspend_checked:
    paciasp
    stp x29, x30, [sp, #-112]!
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    stp x23, x24, [sp, #48]
    stp x25, x26, [sp, #64]
    stp x27, x28, [sp, #80]
    mov x9, sp
    str x9, [sp, #96]
    ldr x9, =0x0101010101010101
    mov x10, #19
    mul x19, x9, x10
    add x20, x19, x9
    add x21, x20, x9
    add x22, x21, x9
    add x23, x22, x9
    add x24, x23, x9
    add x25, x24, x9
    add x26, x25, x9
    add x27, x26, x9
    add x28, x27, x9
    add x29, x28, x9
    bl tarwin_aarch64_cpu_suspend
    ldr x9, =0x0101010101010101
    mov x10, #19
    mul x11, x9, x10
    .irp reg, x19, x20, x21, x22, x23, x24, x25, x26, x27, x28, x29
    cmp \reg, x11
    b.ne 7f
    add x11, x11, x9
    .endr
    mov x9, sp
    ldr x10, [x9, #96]
    cmp x9, x10
    b.eq 8f
7:  orr x0, x0, #0x100
8:  ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x23, x24, [sp, #48]
    ldp x25, x26, [sp, #64]
    ldp x27, x28, [sp, #80]
    ldp x29, x30, [sp], #112
    autiasp
    ret
    .ltorg

/* uint64_t probe_try_read(address, uint64_t *out): 1 when the read
 * completed, 0 when it raised a synchronous exception.  x9-x11 scratch. */
.balign 16
.globl probe_try_read
probe_try_read:
    bti c
    adr x9, 9f
    adrp x10, probe_recover
    str x9, [x10, :lo12:probe_recover]
    ldr x11, [x0]
    str x11, [x1]
    adrp x10, probe_recover
    str xzr, [x10, :lo12:probe_recover]
    mov x0, #1
    ret
9:  bti jc
    mov x0, #0
    ret

/* A synchronous exception from EL2 on SP_EL2 is expected only while a
 * recovery address is armed. */
probe_synchronous:
    adrp x10, probe_recover
    ldr x9, [x10, :lo12:probe_recover]
    cbz x9, probe_unexpected
    str xzr, [x10, :lo12:probe_recover]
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

/* The firmware stand-in.  It runs at physical addresses with the MMU off
 * and needs no stack; like real firmware it may use x4-x17 freely.
 * CPU_SUSPEND state identifiers it knows: 1 standby; 2 a power-down request
 * that a wake event overtakes, so the call returns; 3 power-down; anything
 * else is INVALID_PARAMETERS. */
.balign 2048
el3_vectors:
    .rept 8
    .balign 128
    b el3_unexpected
    .endr
    .balign 128
    b el3_lower_sync
    .rept 7
    .balign 128
    b el3_unexpected
    .endr

.balign 16
el3_lower_sync:
    mrs x9, esr_el3
    lsr x9, x9, #26
    cmp x9, #0x17                 /* SMC from AArch64 */
    b.ne el3_unexpected
    ldr x9, =0x84000000           /* PSCI_VERSION */
    cmp x0, x9
    b.eq el3_version
    ldr x9, =0x8400000a           /* PSCI_FEATURES */
    cmp x0, x9
    b.eq el3_features
    ldr x9, =0xc4000001           /* CPU_SUSPEND */
    cmp x0, x9
    b.eq el3_suspend
    mov x0, #-1                   /* NOT_SUPPORTED */
    b el3_return
el3_version:
    ldr x0, =0x10001              /* PSCI 1.1 */
    b el3_return
el3_features:
    ldr x9, =0xc4000001
    cmp x1, x9
    mov x0, #-1
    csel x0, xzr, x0, eq          /* original power-state layout */
    b el3_return
el3_suspend:
    adr x9, suspend_calls
    ldr x10, [x9]
    add x10, x10, #1
    str x10, [x9]
    mov w9, #1
    cmp w1, w9
    b.eq el3_standby
    ldr w9, =0x10002
    cmp w1, w9
    b.eq el3_success
    ldr w9, =0x10003
    cmp w1, w9
    b.eq el3_power_down
    mov x0, #-2                   /* INVALID_PARAMETERS */
    b el3_return
el3_standby:
    wfi
el3_success:
    mov x0, #0
el3_return:
    /* SMCCC lets firmware change x1-x17. */
    mov x1, #-1
    mov x2, #-1
    mov x3, #-1
    .irp n, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17
    mov x\n, #-1
    .endr
    eret

el3_power_down:
    wfi
    mov x20, x2                   /* entry point */
    mov x21, x3                   /* context identifier */
    ldr x9, =0x30c50830           /* SCTLR_EL2 out of reset: MMU and caches off */
    msr sctlr_el2, x9
    mov x9, #(1 << 31)
    msr hcr_el2, x9
    ldr x9, =0xdeadbeefcafe0000
    msr tcr_el2, xzr
    msr mair_el2, xzr
    msr ttbr0_el2, x9
    msr s3_4_c2_c0_1, x9          /* TTBR1_EL2 */
    msr vbar_el2, xzr
    msr tpidr_el2, x9
    msr tpidr_el1, x9
    msr tpidr_el0, x9
    msr tpidrro_el0, x9
    msr sp_el0, x9
    msr sp_el2, x9
    msr zcr_el2, xzr
    mov x10, #0x33ff
    msr cptr_el2, x10
    msr mdcr_el2, xzr
    mov x10, #3
    msr cnthctl_el2, x10
    msr cnthp_ctl_el2, xzr
    msr cnthp_cval_el2, xzr
    msr apiakeylo_el1, x9
    msr apiakeyhi_el1, x9
    msr apibkeylo_el1, x9
    msr apibkeyhi_el1, x9
    msr apdakeylo_el1, x9
    msr apdakeyhi_el1, x9
    msr apdbkeylo_el1, x9
    msr apdbkeyhi_el1, x9
    msr apgakeylo_el1, x9
    msr apgakeyhi_el1, x9
    /* The non-secure CPU interface, as SCR_EL3.NS selects it here. */
    msr icc_igrpen1_el1, xzr
    msr icc_pmr_el1, xzr
    mov x10, #7
    msr icc_bpr1_el1, x10
    msr icc_ctlr_el1, xzr
    mov x10, #1
    msr icc_ap1r0_el1, x10        /* a stale active priority */
    isb
    msr elr_el3, x20
    mov x10, #0x3c9               /* EL2h, DAIF masked, every other bit clear */
    msr spsr_el3, x10
    mov x0, x21
    .irp n, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30
    mov x\n, x9
    .endr
    eret

el3_unexpected:
    adr x1, firmware_message
    b report
    .ltorg

/* The strings and the exit block are read with adr at either address, so
 * they sit with the code. */
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-FIRMWARE-IDLE\n"
trap_message: .asciz "FAIL unexpected exception\n"
firmware_message: .asciz "FAIL unexpected firmware entry\n"

.section .data
.balign 8
probe_recover: .quad 0
suspend_calls: .quad 0
probe_keys:
    .quad 0x0f1e2d3c4b5a6978, 0x8796a5b4c3d2e1f0
    .quad 0x1122334455667788, 0x99aabbccddeeff00
    .quad 0x0123456789abcdef, 0xfedcba9876543210
    .quad 0x13579bdf02468ace, 0xeca86420fdb97531
    .quad 0x5a5a5a5aa5a5a5a5, 0x3c3c3c3cc3c3c3c3
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16384
probe_boot_stack_bottom: .skip 65536
.globl probe_boot_stack_top
probe_boot_stack_top:
