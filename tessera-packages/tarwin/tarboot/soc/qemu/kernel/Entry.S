// Entry of the boot-path test kernel (see Main.swift). tarboot enters here
// under Tarwin.md section 6.6: EL2, MMU off, interrupts masked, x0 = physical
// address of the boot information block. The state is captured before
// anything can change it and handed to Swift.
//
// The image runs where tarboot placed it, at physical addresses, so all
// code is PC-relative. The one relative relocation in the image is
// boottest_slot: tarboot must have slid it to the randomized virtual base.

        .section .text.startup, "ax"
        .globl  _start
_start:
        mrs     x1, CurrentEL
        mov     x2, #-1
        cmp     x1, #(2 << 2)
        b.ne    1f
        mrs     x2, sctlr_el2
1:      mrs     x3, daif
        msr     daifset, #0xf
        adrp    x4, boottest_stack_top
        add     x4, x4, :lo12:boottest_stack_top
        mov     sp, x4
        adr     x4, _start
        sub     x4, x4, #0x4000         // kernel.ld asserts _start is at 0x4000
        adrp    x5, boottest_slot
        ldr     x5, [x5, :lo12:boottest_slot]
        sub     x5, x5, #0x4000         // the slot names _start
        mov     x29, #0
        mov     x30, #0
        bl      boottest_main
        .globl  tarboot_stop
tarboot_stop:
        msr     daifset, #0xf
2:      wfe
        b       2b

        .text
// uint64_t boottest_smc(uint64_t function, uint64_t a, uint64_t b, uint64_t c)
        .globl  boottest_smc
boottest_smc:
        smc     #0
        ret

// uint64_t boottest_mpidr(void)
        .globl  boottest_mpidr
boottest_mpidr:
        mrs     x0, mpidr_el1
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

        .section .data.rel.ro, "aw"
        .balign 8
        .globl  boottest_slot
boottest_slot:
        .quad   _start
