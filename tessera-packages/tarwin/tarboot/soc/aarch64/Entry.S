// tarboot raw payload entry for aarch64 SoC boot chains (Tarwin.md section
// 6.2; decision BO-054).
//
// The chain loads the flat image anywhere 2 MiB aligned in RAM and branches
// to its first byte at EL2 with the MMU off, interrupts masked or not, and
// x0 = physical address of the flattened device tree. The first 64 bytes are
// the arm64 boot image header, so chains that load "an arm64 Image" (U-Boot
// booti, QEMU -kernel) need nothing Tarwin-specific to start it.
//
// The image is position independent: this code runs before relocation and
// uses only PC-relative addressing; it applies the image's own
// R_AARCH64_RELATIVE records and then calls Swift.

        .section .text.head, "ax"
        .globl  _start
_start:
        b       tarboot_reset
        .long   0
        .quad   0                       // load offset from a 2 MiB boundary
        .quad   tarboot_image_bytes     // image size including .bss and stack
        .quad   0xa                     // little-endian, 4 KiB pages, load anywhere
        .quad   0
        .quad   0
        .quad   0
        .ascii  "ARM\x64"
        .long   0

tarboot_reset:
        msr     daifset, #0xf
        mrs     x1, CurrentEL
        cmp     x1, #(2 << 2)
        b.ne    tarboot_stop            // section 6.6: tarboot runs at EL2 only

        // The chain may leave FP/SIMD traps set; compiled Swift uses the
        // registers for copies. CPTR_EL2 with E2H clear: RES1 bits, TFP clear.
        mrs     x1, hcr_el2
        tbnz    x1, #34, 1f
        mov     x1, #0x33ff
        msr     cptr_el2, x1
        b       2f
1:      mov     x1, #(3 << 20)          // E2H set: FPEN = 0b11
        msr     cptr_el2, x1
2:      isb

        adrp    x1, tarboot_stack_top
        add     x1, x1, :lo12:tarboot_stack_top
        mov     sp, x1
        mov     x19, x0

        adrp    x1, tarboot_bss_start
        add     x1, x1, :lo12:tarboot_bss_start
        adrp    x2, tarboot_bss_end
        add     x2, x2, :lo12:tarboot_bss_end
3:      cmp     x1, x2
        b.hs    4f
        str     xzr, [x1], #8
        b       3b

4:      adrp    x20, _start
        add     x20, x20, :lo12:_start  // load bias: the image links at zero
        adrp    x1, tarboot_rela_start
        add     x1, x1, :lo12:tarboot_rela_start
        adrp    x2, tarboot_rela_end
        add     x2, x2, :lo12:tarboot_rela_end
5:      cmp     x1, x2
        b.hs    6f
        ldp     x3, x4, [x1], #16
        ldr     x5, [x1], #8
        cmp     w4, #1027               // R_AARCH64_RELATIVE
        b.ne    tarboot_stop            // any other record is a build error
        add     x5, x5, x20
        str     x5, [x20, x3]
        b       5b

6:      mov     x0, x19
        mov     x1, x20
        adrp    x2, tarboot_image_end
        add     x2, x2, :lo12:tarboot_image_end
        adrp    x3, tarboot_arena_start
        add     x3, x3, :lo12:tarboot_arena_start
        adrp    x4, tarboot_arena_end
        add     x4, x4, :lo12:tarboot_arena_end
        mov     x29, #0
        mov     x30, #0
        bl      tarboot_payload_main

        .globl  tarboot_stop
tarboot_stop:
        msr     daifset, #0xf
7:      wfe
        b       7b

        .text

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
// words[18]. The CPU records its own identification registers, publishes
// word 17 = 1 and powers itself off again. It uses no stack and never
// returns: section 6.6 has every other CPU held by PSCI at kernel entry.
        .globl  tarboot_secondary_probe
tarboot_secondary_probe:
        msr     daifset, #0xf
        mov     x19, x0
        bl      tarboot_processor_evidence
        mov     x1, #1
        str     x1, [x19, #136]
        dsb     sy
        ldr     x0, =0x84000002         // PSCI CPU_OFF
        smc     #0
1:      wfe
        b       1b
        .ltorg

// void tarboot_entry_state(uint64_t words[3]): CurrentEL, SCTLR_EL2, DAIF.
        .globl  tarboot_entry_state
tarboot_entry_state:
        mrs     x1, CurrentEL
        str     x1, [x0, #0]
        mrs     x1, sctlr_el2
        str     x1, [x0, #8]
        mrs     x1, daif
        str     x1, [x0, #16]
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

// uint64_t tarboot_secondary_entry(void): physical address of the probe.
        .globl  tarboot_secondary_entry
tarboot_secondary_entry:
        adr     x0, tarboot_secondary_probe
        ret

// Device register access: one load or store of exactly the stated width.
        .globl  tarboot_read32
tarboot_read32:
        ldr     w0, [x0]
        ret
        .globl  tarboot_write32
tarboot_write32:
        str     w1, [x0]
        ret
        .globl  tarboot_read8
tarboot_read8:
        ldrb    w0, [x0]
        ret
        .globl  tarboot_write8
tarboot_write8:
        strb    w1, [x0]
        ret
