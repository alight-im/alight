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
    /* senvcfg bits 33...32 (PMM), 3 (SSE) and 2 (LPE) are the user
     * pointer-masking and supervisor control-flow enables of the kernel being
     * replaced; sstatus.SUM is its supervisor access to user memory.  Clear
     * them before the jump: the entered kernel proves pointer masking disabled
     * and enables and proves its own access policy and Zicfiss/Zicfilp state
     * before kernel code runs.  A call made with the old control-flow state
     * would push onto the old kernel's shadow stack, while inherited SUM or
     * PMM would change the meaning of the first user-memory access or address
     * proof.  Tarwin's rv64 profile makes the CSR and control-flow mechanisms
     * mandatory; PMM is WARL, and writing zero is architecturally legal whether
     * or not the machine implements pointer masking. */
    li t3, 0x30000000c
    csrc senvcfg, t3
    li t3, 0x40000
    csrc sstatus, t3
    /* Tarwin's rv64 profile requires the H extension and runs in HS-mode, so
     * there is no VMXON-like enable to remove.  The residue is instead the
     * replaced kernel's hypervisor control state.  Write hstatus exactly as
     * a 64-bit virtual-supervisor baseline (VSXL = 2) with SPV, SPVP, GVA
     * and every trap, access and endianness control clear: inherited SPV
     * alone would make the entered kernel's first sret continue toward
     * virtual-supervisor state it never installed.  Turn guest second-stage
     * translation and its VMID off, invalidate the replaced machine's guest
     * translations, and clear the delegation, interrupt, counter,
     * environment, guest-external, time-delta, interrupt-pending and
     * trap-vector controls before the entered kernel can
     * mistake them for state it installed itself. */
    li t3, 0x200000000
    csrw hstatus, t3
    hfence.vvma zero, zero
    csrw hgatp, zero
    hfence.gvma zero, zero
    csrw hedeleg, zero
    csrw hideleg, zero
    csrw hvip, zero
    csrw hie, zero
    csrw hcounteren, zero
    csrw henvcfg, zero
    csrw hgeie, zero
    csrw htimedelta, zero
    csrw htvec, zero
    csrw satp, zero
    sfence.vma
    mv t2, a0
    mv a0, a2
    mv ra, zero
    mv sp, zero
    mv gp, zero
    mv tp, zero
    mv t0, zero
    mv t1, zero
    mv a2, zero
    mv a3, zero
    mv a4, zero
    mv a5, zero
    mv a6, zero
    mv a7, zero
    mv s0, zero
    mv s1, zero
    mv s2, zero
    mv s3, zero
    mv s4, zero
    mv s5, zero
    mv s6, zero
    mv s7, zero
    mv s8, zero
    mv s9, zero
    mv s10, zero
    mv s11, zero
    mv t3, zero
    mv t4, zero
    mv t5, zero
    mv t6, zero
    jr t2
.globl tarwin_soft_reboot_trampoline_end
tarwin_soft_reboot_trampoline_end:
.size tarwin_soft_reboot_trampoline, . - tarwin_soft_reboot_trampoline

/* void tarwin_soft_reboot_install(linear, physical): copy the trampoline
 * through `linear` to the reserved page that executes at `physical`.
 * This architecture needs no copy-dependent relocation, so `physical` is
 * not used by the copy routine itself. The instruction stream is then synchronized. */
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
