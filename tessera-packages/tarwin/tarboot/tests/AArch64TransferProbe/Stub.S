// Machine-code pieces of the aarch64 transfer probe: the QEMU virt PL011,
// the stand-in kernel's position-independent address and PSCI power-off.

        .text
        .p2align 2

// void probe_serial(uint64_t byte)
// QEMU virt's first PL011 is at 0x09000000. Firmware maps the machine one
// to one; after tarboot leaves translation the same physical address is the
// device itself. Poll UARTFR.TXFF before writing UARTDR.
        .globl  probe_serial
probe_serial:
        movz    x9, #0x0900, lsl #16
1:      ldr     w10, [x9, #0x18]
        tst     w10, #0x20
        b.ne    1b
        str     w0, [x9]
        dsb     sy
        ret

// uint64_t probe_kernel_address(void)
        .globl  probe_kernel_address
probe_kernel_address:
        adrp    x0, probe_kernel
        add     x0, x0, :lo12:probe_kernel
        ret

// noreturn probe_poweroff(void): PSCI SYSTEM_OFF.
        .globl  probe_poweroff
probe_poweroff:
        movz    x0, #0x0008
        movk    x0, #0x8400, lsl #16
        mov     x1, #0
        mov     x2, #0
        mov     x3, #0
        smc     #0
1:      wfe
        b       1b
