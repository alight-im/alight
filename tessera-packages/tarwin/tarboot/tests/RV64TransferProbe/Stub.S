// The transfer probe's machine code: the entry of the stand-in kernel.

        .text

// The stand-in kernel's entry, reached as section 6.6 has a kernel entered:
// a0 = hart identifier, a1 = the boot information block. It samples the
// state it was entered in before anything changes it, takes a stack of its
// own and hands a0 and a1 to `probe_kernel`.
        .balign 4
        .globl  probe_kernel_entry
probe_kernel_entry:
        .option push
        .option norvc
        auipc   zero, 0                 // lpad 0
        .option pop
        lla     t0, probe_entered
        csrr    t1, satp
        sd      t1, 0(t0)
        csrr    t1, sstatus
        sd      t1, 8(t0)
        lla     sp, probe_stack_top
        call    tarboot_hypervisor_mode_preserving
        lla     t0, probe_entered
        sd      t3, 16(t0)
        call    probe_kernel
1:      wfi
        j       1b

// t3 = tarboot_hypervisor_mode(), with a0 and a1 kept.
tarboot_hypervisor_mode_preserving:
        mv      s0, a0
        mv      s1, ra
        call    tarboot_hypervisor_mode
        mv      t3, a0
        mv      a0, s0
        mv      ra, s1
        ret

// uint64_t probe_kernel_address(void)
        .globl  probe_kernel_address
probe_kernel_address:
        lla     a0, probe_kernel_entry
        ret

// void probe_kernel_state(uint64_t words[3]): satp and sstatus at the
// stand-in kernel's first instruction, and whether it was in HS-mode.
        .globl  probe_kernel_state
probe_kernel_state:
        lla     t0, probe_entered
        ld      t1, 0(t0)
        sd      t1, 0(a0)
        ld      t1, 8(t0)
        sd      t1, 8(a0)
        ld      t1, 16(t0)
        sd      t1, 16(a0)
        ret

        .section .bss
        .balign 16
probe_entered:
        .skip   24
        .balign 16
        .skip   65536
probe_stack_top:
