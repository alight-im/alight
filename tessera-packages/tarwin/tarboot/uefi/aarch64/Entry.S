// tarboot as a PE32+ UEFI application for aarch64: the machine code the
// Swift boot sequence cannot express (Tarwin.md sections 5.1, 6.2 and 6.6;
// decision BO-057). Firmware enters `efi_main` (Main.swift) directly; there
// is no reset path here. Everything is position independent.

        .text
        .p2align 2

// void tarboot_processor_evidence(uint64_t words[17])
// The identification registers admitAArch64ProcessorEvidence reads, in its
// word order. The ID registers past ID_AA64MMFR2 read as zero where the
// processor does not implement them.
        .globl  tarboot_processor_evidence
tarboot_processor_evidence:
        mrs     x1, CurrentEL
        str     x1, [x0, #0]
        mrs     x1, id_aa64pfr0_el1
        str     x1, [x0, #8]
        mrs     x1, id_aa64pfr1_el1
        str     x1, [x0, #16]
        mrs     x1, id_aa64isar0_el1
        str     x1, [x0, #24]
        mrs     x1, id_aa64isar1_el1
        str     x1, [x0, #32]
        mrs     x1, s3_0_c0_c6_2        // ID_AA64ISAR2_EL1
        str     x1, [x0, #40]
        mrs     x1, id_aa64mmfr0_el1
        str     x1, [x0, #48]
        mrs     x1, id_aa64mmfr1_el1
        str     x1, [x0, #56]
        mrs     x1, id_aa64mmfr2_el1
        str     x1, [x0, #64]
        mrs     x1, cntfrq_el0
        str     x1, [x0, #72]
        mrs     x1, midr_el1
        str     x1, [x0, #80]
        mrs     x1, mpidr_el1
        str     x1, [x0, #88]
        mrs     x1, s3_0_c0_c4_2        // ID_AA64PFR2_EL1
        str     x1, [x0, #96]
        mrs     x1, s3_0_c0_c4_4        // ID_AA64ZFR0_EL1
        str     x1, [x0, #104]
        mrs     x1, s3_0_c0_c4_5        // ID_AA64SMFR0_EL1
        str     x1, [x0, #112]
        mrs     x1, s3_0_c0_c7_3        // ID_AA64MMFR3_EL1
        str     x1, [x0, #120]
        mrs     x1, s3_0_c0_c7_4        // ID_AA64MMFR4_EL1
        str     x1, [x0, #128]
        ret

// Entry point handed to PSCI CPU_ON for one secondary CPU; x0 = uint64_t
// words[18]. The CPU arrives at EL2 with translation and caches off, records
// its own identification registers, publishes word 17 = 1 and powers itself
// off again. It uses no stack and never returns: section 6.6 has every other
// CPU held by PSCI at kernel entry.
        .globl  tarboot_secondary_probe
tarboot_secondary_probe:
        msr     daifset, #0xf
        mov     x19, x0
        bl      tarboot_processor_evidence
        mov     x1, #1
        str     x1, [x19, #136]
        dsb     sy
        movz    x0, #0x0002
        movk    x0, #0x8400, lsl #16    // PSCI CPU_OFF
        smc     #0
1:      wfe
        b       1b

// uint64_t tarboot_secondary_entry(void): physical address of the probe
// (firmware maps tarboot one to one).
        .globl  tarboot_secondary_entry
tarboot_secondary_entry:
        adr     x0, tarboot_secondary_probe
        ret

// void tarboot_discard_cached(uint64_t base, uint64_t bytes)
// Write back and drop every data-cache line of [base, base + bytes), so the
// next read comes from memory. The boot CPU runs under firmware's
// translation with caches on while a probed CPU writes with them off.
        .globl  tarboot_discard_cached
tarboot_discard_cached:
        cbz     x1, 2f
        add     x1, x0, x1
        mrs     x2, ctr_el0
        ubfx    x3, x2, #16, #4         // DminLine
        mov     x4, #4
        lsl     x3, x4, x3
        sub     x5, x3, #1
        bic     x6, x0, x5
1:      dc      civac, x6
        add     x6, x6, x3
        cmp     x6, x1
        b.lo    1b
        dsb     sy
2:      ret

// void tarboot_entry_state(uint64_t words[3]): CurrentEL, SCTLR_EL2, DAIF.
// Only meaningful at EL2; the caller checks CurrentEL first.
        .globl  tarboot_entry_state
tarboot_entry_state:
        mrs     x1, CurrentEL
        str     x1, [x0, #0]
        mov     x2, #0
        cmp     x1, #8
        b.ne    1f
        mrs     x2, sctlr_el2
1:      str     x2, [x0, #8]
        mrs     x1, daif
        str     x1, [x0, #16]
        ret

// uint64_t tarboot_current_el(void)
        .globl  tarboot_current_el
tarboot_current_el:
        mrs     x0, CurrentEL
        ret

// uint64_t tarboot_smc(uint64_t function, uint64_t a, uint64_t b, uint64_t c)
// SMC Calling Convention: x4..x17 may be clobbered; they are caller-saved.
        .globl  tarboot_smc
tarboot_smc:
        smc     #0
        ret

// void tarboot_clean_range(uint64_t base, uint64_t bytes)
// Clean the data cache to the point of coherency and invalidate the
// instruction cache for [base, base + bytes) (section 6.6).
        .globl  tarboot_clean_range
tarboot_clean_range:
        cbz     x1, 3f
        add     x1, x0, x1
        mrs     x2, ctr_el0
        ubfx    x3, x2, #16, #4         // DminLine
        mov     x4, #4
        lsl     x3, x4, x3
        sub     x5, x3, #1
        bic     x6, x0, x5
1:      dc      cvac, x6
        add     x6, x6, x3
        cmp     x6, x1
        b.lo    1b
        dsb     ish
        and     x3, x2, #0xf            // IminLine
        lsl     x3, x4, x3
        sub     x5, x3, #1
        bic     x6, x0, x5
2:      ic      ivau, x6
        add     x6, x6, x3
        cmp     x6, x1
        b.lo    2b
        dsb     ish
        isb
3:      ret

// void tarboot_leave_translation(void)
// After ExitBootServices, on the only running CPU at EL2: mask interrupts,
// write every data-cache level back to memory by set and way, then turn
// EL2 stage-1 translation and the data cache off and drop the stale
// translations. Firmware's map is one to one, so execution continues at the
// same addresses and the caller's stack and data are what memory holds.
// Section 6.6 requires the kernel to be entered in this state.
        .globl  tarboot_leave_translation
tarboot_leave_translation:
        msr     daifset, #0xf
        dsb     sy
        mrs     x0, clidr_el1
        ubfx    x3, x0, #24, #3         // level of coherency
        cbz     x3, 5f
        mov     x10, #0                 // 2 * level
1:      add     x2, x10, x10, lsr #1    // 3 * level
        lsr     x1, x0, x2
        and     x1, x1, #7              // cache type at this level
        cmp     x1, #2
        b.lt    4f                      // no data cache here
        msr     csselr_el1, x10
        isb
        mrs     x1, ccsidr_el1
        and     x2, x1, #7
        add     x2, x2, #4              // log2(line bytes)
        ubfx    x4, x1, #3, #10         // ways - 1
        clz     w5, w4                  // way shift
        ubfx    x7, x1, #13, #15        // sets - 1
2:      mov     x9, x7
3:      lsl     x6, x4, x5
        orr     x11, x10, x6
        lsl     x6, x9, x2
        orr     x11, x11, x6
        dc      cisw, x11
        subs    x9, x9, #1
        b.ge    3b
        subs    x4, x4, #1
        b.ge    2b
4:      add     x10, x10, #2
        cmp     x10, x3, lsl #1
        b.lt    1b
5:      mov     x10, #0
        msr     csselr_el1, x10
        dsb     sy
        isb
        mrs     x0, sctlr_el2
        bic     x0, x0, #1              // M: stage-1 translation
        bic     x0, x0, #4              // C: data cache
        msr     sctlr_el2, x0
        isb
        tlbi    alle2
        ic      iallu
        dsb     sy
        isb
        ret

// noreturn tarboot_enter_kernel(uint64_t entry, uint64_t tbib)
// Section 6.6: x0 = boot information block, interrupts masked, MMU off.
        .globl  tarboot_enter_kernel
tarboot_enter_kernel:
        msr     daifset, #0xf
        mov     x16, x0
        mov     x0, x1
        mov     x1, #0
        mov     x2, #0
        mov     x3, #0
        mov     x29, #0
        mov     x30, #0
        br      x16

// noreturn tarboot_stop(void)
        .globl  tarboot_stop
tarboot_stop:
        msr     daifset, #0xf
1:      wfe
        b       1b

// The stack probe PE/COFF code generation calls before a frame larger than
// a page: x15 is the frame size in 16-byte units, x16 and x17 are scratch.
// Touch each page downward without moving sp.
        .globl  __chkstk
__chkstk:
        lsl     x16, x15, #4
        mov     x17, sp
1:      sub     x17, x17, #4096
        subs    x16, x16, #4096
        ldr     xzr, [x17]
        b.gt    1b
        ret

// const void *tarboot_trust_blob(uint64_t which, uint64_t *bytes)
// The enrolled trust material this image was built with (build.sh):
// 0 = release root, 1 = platform root, 2 = revocation list. An absent root
// is an empty blob.
        .globl  tarboot_trust_blob
tarboot_trust_blob:
        adrp    x2, tarboot_trust_table
        add     x2, x2, :lo12:tarboot_trust_table
        add     x2, x2, x0, lsl #4
        ldr     x0, [x2]
        ldr     x3, [x2, #8]
        sub     x3, x3, x0
        str     x3, [x1]
        ret

        .section .rdata, "dr"
        .p2align 4
tarboot_trust_table:
        .quad   1f, 2f
        .quad   3f, 4f
        .quad   5f, 6f
        .p2align 4
1:      .incbin "release-root.der"
2:      .p2align 4
3:      .incbin "platform-root.der"
4:      .p2align 4
5:      .incbin "revocations.bin"
6:
