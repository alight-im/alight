/* Bare-metal execution probe for tarwin_rv64_kernel_entry. QEMU's virt
 * machine enters this harness in S-mode through OpenSBI with translation
 * off, the state section 6.6 specifies for the boot loader. The harness
 * dirties what the entry owns (interrupt enables, sstatus.SUM, the stack and
 * frame pointers), then transfers to the real Entry.S kernel entry with the
 * hart id in a0 and the boot information block's address in a1. The 16550
 * UART is the harness output path only.
 */
.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    /* A trap inside the entry is a failure with a message, not a hang. */
    la t0, trapped
    csrw stvec, t0
    mv s1, a0                     /* the boot hart id firmware supplied */
    la t0, expected_hart
    sd s1, 0(t0)
    li t0, 0x40000                /* sstatus.SUM: user memory left open */
    csrs sstatus, t0
    li t0, 0x6600                 /* FS and VS initially off: entry must enable both */
    csrc sstatus, t0
    li t0, 0x222                  /* SSIE, STIE, SEIE left enabled */
    csrs sie, t0
    la sp, harness_stack_top
    li fp, -1
    mv a0, s1
    la a1, tbib
    j tarwin_rv64_kernel_entry

/* The composition-owned bootstrap entry: the first kernel code after the
 * entry. Everything section 6.7 requires of the hart must already hold.
 */
.balign 4
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    la t0, expected_hart
    ld t0, 0(t0)
    bne a0, t0, fail
    la t0, tbib
    bne a1, t0, fail
    bnez fp, fail

    /* The boot stack: sp is 16-byte aligned and inside the entry's stack. */
    andi t0, sp, 15
    bnez t0, fail
    la t0, tarwin_rv64_boot_stack_top
    bgtu sp, t0, fail
    la t0, tarwin_rv64_boot_stack
    bltu sp, t0, fail

    csrr t0, sstatus
    li t1, 0x40000                /* SUM closed */
    and t2, t0, t1
    bnez t2, fail
    andi t2, t0, 2                /* SIE masked */
    bnez t2, fail
    li t1, 0x6600                 /* FS and VS dirty: FP/vector state is eager */
    and t2, t0, t1
    bne t2, t1, fail
    csrr t0, sie
    bnez t0, fail
    csrr t0, satp
    bnez t0, fail

    lbu t0, 0(a1)                 /* the block is passed through untouched */
    li t1, 0x54
    bne t0, t1, fail

    la a0, pass_message
    call write_uart
    j shutdown

/* An emulator older than the privileged 1.12 CSRs has no senvcfg. The
 * harness steps over exactly the entry's writes (csrs senvcfg, t0) and its
 * reads back (csrr t0, senvcfg, answered zero: no shadow stacks), and treats
 * every other trap as failure; t5 and t6 are free at that point of the entry.
 */
.balign 4
trapped:
    csrr t5, scause
    li t6, 2                      /* illegal instruction */
    bne t5, t6, fail
    csrr t5, sepc
    lwu t5, 0(t5)
    li t6, 0x10a2a073             /* csrrs x0, senvcfg, t0 */
    beq t5, t6, 1f
    li t6, 0x10a022f3             /* csrrs t0, senvcfg, x0 */
    bne t5, t6, fail
    li t0, 0
1:  csrr t5, sepc
    addi t5, t5, 4
    csrw sepc, t5
    sret
fail:
    la a0, fail_message
    call write_uart
    j shutdown

/* a0 names a NUL-terminated harness message. UART0 is polling-only here. */
write_uart:
    li t1, 0x10000000
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

shutdown:
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

/* No thread work is ever requested here. */
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    j fail

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-KERNEL-ENTRY-HART-STATE-AND-BOOT-STACK\n"
fail_message: .asciz "RV64-KERNEL-ENTRY-FAIL\n"

.section .data,"aw",@progbits
.balign 4096
tbib:
    .byte 0x54, 0x42, 0x49, 0x42  /* "TBIB" */
    .zero 4092
expected_hart: .quad 0

.section .bss,"aw",@nobits
.balign 16
.space 4096
harness_stack_top:
