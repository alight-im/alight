/*
 * Tarwin section 29.3 step 3: the reserved trampoline, rv64.
 *
 * void tarwin_soft_reboot_trampoline(entry, block, hart)
 *
 * Entered in S-mode with every other hart stopped through SBI HSM and the
 * page holding this code mapped at its physical address.  It leaves the hart
 * in the kernel entry state of section 6.6: S-mode, satp = 0, interrupts
 * disabled, a0 = hart identifier, a1 = physical address of the boot
 * information block.  The jump is made through t2, the software-guarded
 * register, so it needs no landing pad at the new kernel's entry.
 *
 * The code is position independent and uses no stack or data, so the kernel
 * copies [tarwin_soft_reboot_trampoline, tarwin_soft_reboot_trampoline_end)
 * to the reserved trampoline page and jumps to the copy.
 */
.option norelax
.option norvc

.section .text.tarwin_soft_reboot,"ax",@progbits
.balign 4
.globl tarwin_soft_reboot_trampoline
.type tarwin_soft_reboot_trampoline,@function
tarwin_soft_reboot_trampoline:
    .4byte 0x00000017             /* lpad 0 */
    csrci sstatus, 2              /* SIE */
    csrw sie, zero
    csrw satp, zero
    sfence.vma
    mv t2, a0
    mv a0, a2
    mv a2, zero
    mv a3, zero
    mv a4, zero
    mv a5, zero
    mv a6, zero
    mv a7, zero
    jr t2
.globl tarwin_soft_reboot_trampoline_end
tarwin_soft_reboot_trampoline_end:
.size tarwin_soft_reboot_trampoline, . - tarwin_soft_reboot_trampoline

/* void tarwin_soft_reboot_install(page): copy the trampoline to the reserved
 * trampoline page and synchronize the instruction stream. */
.balign 4
.globl tarwin_soft_reboot_install
.type tarwin_soft_reboot_install,@function
tarwin_soft_reboot_install:
    .4byte 0x00000017             /* lpad 0 */
    lla t0, tarwin_soft_reboot_trampoline
    lla t1, tarwin_soft_reboot_trampoline_end
1:  lw t3, 0(t0)
    sw t3, 0(a0)
    addi t0, t0, 4
    addi a0, a0, 4
    bltu t0, t1, 1b
    .4byte 0x0000100f             /* fence.i */
    ret
.size tarwin_soft_reboot_install, . - tarwin_soft_reboot_install
