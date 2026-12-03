/*
 * Tarwin section 29.3 step 3: the reserved trampoline, aarch64.
 *
 * void tarwin_soft_reboot_trampoline(entry, block, clean_start, clean_end)
 *
 * Entered at EL2 with interrupts masked, every other CPU off through PSCI,
 * and the page holding this code mapped at its physical address.  It leaves
 * the CPU in the kernel entry state of section 6.6: EL2, MMU off, the range
 * [clean_start, clean_end) clean to the point of coherency, interrupts
 * masked, x0 = physical address of the boot information block.  The caller
 * cleans whatever else the new kernel reads before it turns its own caches
 * on (tarwin_soft_reboot_clean) and passes the loaded images here.
 *
 * The code is position independent and uses no stack or data, so the kernel
 * copies [tarwin_soft_reboot_trampoline, tarwin_soft_reboot_trampoline_end)
 * to the reserved trampoline page and branches to the copy.
 */
.arch armv8.5-a

.section .text.tarwin_soft_reboot,"ax"
.balign 16
.globl tarwin_soft_reboot_trampoline
.type tarwin_soft_reboot_trampoline,%function
tarwin_soft_reboot_trampoline:
    bti c
    msr daifset, #0xf
    mrs x4, ctr_el0
    ubfx x4, x4, #16, #4          /* log2 of the data line size in words */
    mov x5, #4
    lsl x5, x5, x4
    sub x6, x5, #1
    bic x2, x2, x6
1:  cmp x2, x3
    b.hs 2f
    dc cvac, x2
    add x2, x2, x5
    b 1b
2:  dsb sy
    mrs x4, sctlr_el2
    bic x4, x4, #1                /* M: stage-one translation off */
    bic x4, x4, #4                /* C: no data caching until the kernel says so */
    msr sctlr_el2, x4
    isb
    ic iallu
    tlbi alle2
    dsb sy
    isb
    mov x16, x0
    mov x0, x1
    mov x1, xzr
    mov x2, xzr
    mov x3, xzr
    mov x4, xzr
    mov x5, xzr
    mov x6, xzr
    br x16
.globl tarwin_soft_reboot_trampoline_end
tarwin_soft_reboot_trampoline_end:
.size tarwin_soft_reboot_trampoline, . - tarwin_soft_reboot_trampoline

/* void tarwin_soft_reboot_clean(start, end): clean [start, end) to the point
 * of coherency.  Ordinary kernel text; not part of the copied trampoline. */
.balign 16
.globl tarwin_soft_reboot_clean
.type tarwin_soft_reboot_clean,%function
tarwin_soft_reboot_clean:
    bti c
    mrs x4, ctr_el0
    ubfx x4, x4, #16, #4
    mov x5, #4
    lsl x5, x5, x4
    sub x6, x5, #1
    bic x0, x0, x6
1:  cmp x0, x1
    b.hs 2f
    dc cvac, x0
    add x0, x0, x5
    b 1b
2:  dsb sy
    ret
.size tarwin_soft_reboot_clean, . - tarwin_soft_reboot_clean

/* void tarwin_soft_reboot_install(page): copy the trampoline to the reserved
 * trampoline page and make the copy executable-coherent. */
.balign 16
.globl tarwin_soft_reboot_install
.type tarwin_soft_reboot_install,%function
tarwin_soft_reboot_install:
    bti c
    adr x1, tarwin_soft_reboot_trampoline
    adr x2, tarwin_soft_reboot_trampoline_end
    mov x3, x0
1:  ldr w4, [x1], #4
    str w4, [x3], #4
    cmp x1, x2
    b.lo 1b
    mrs x4, ctr_el0
    ubfx x4, x4, #16, #4
    mov x5, #4
    lsl x5, x5, x4
    sub x6, x5, #1
    bic x0, x0, x6
2:  dc cvau, x0
    add x0, x0, x5
    cmp x0, x3
    b.lo 2b
    dsb sy
    ic iallu
    dsb sy
    isb
    ret
.size tarwin_soft_reboot_install, . - tarwin_soft_reboot_install
