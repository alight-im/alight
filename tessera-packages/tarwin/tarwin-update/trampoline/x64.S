/*
 * Tarwin section 29.3 step 3: the reserved trampoline, x64.
 *
 * void tarwin_soft_reboot_trampoline(entry, block, root)
 *
 * Entered in 64-bit mode with interrupts disabled, every application
 * processor returned to wait-for-SIPI, and the page holding this code mapped
 * at its physical address both in the current tables and in `root`.  `root`
 * is the physical address of a four-level table that identity-maps the
 * loaded images and the boot information block (writeX64IdentityRoot).  It
 * leaves the CPU in the kernel entry state of section 6.6: long mode, paging
 * on with that identity map, interrupts disabled, rdi = physical address of
 * the boot information block.  Control-flow enforcement, supervisor access
 * protections, process-context identifiers and global translations belong
 * to the old kernel and are turned off; the new kernel enables its own.
 *
 * The code is position independent and uses no stack or data, so the kernel
 * copies [tarwin_soft_reboot_trampoline, tarwin_soft_reboot_trampoline_end)
 * to the reserved trampoline page and jumps to the copy.
 */
.section .text.tarwin_soft_reboot,"ax",@progbits
.code64
.balign 16
.globl tarwin_soft_reboot_trampoline
.type tarwin_soft_reboot_trampoline,@function
tarwin_soft_reboot_trampoline:
    endbr64
    cli
    cld
    mov %cr4, %rax
    /* CET (23), SMEP (20), SMAP (21), UMIP (11), PCIDE (17) and PGE (7)
     * off. The first four are security controls section 6.7 has the entered
     * kernel install and prove itself; dropping PGE also flushes global
     * translations, which the root switch below would keep. */
    btr $23, %rax
    btr $21, %rax
    btr $20, %rax
    btr $17, %rax
    btr $11, %rax
    btr $7, %rax
    mov %rax, %cr4
    mov %rdx, %cr3
    mov %rdi, %rax
    mov %rsi, %rdi
    xor %esi, %esi
    xor %edx, %edx
    xor %ecx, %ecx
    xor %ebx, %ebx
    xor %ebp, %ebp
    xor %esp, %esp
    xor %r8d, %r8d
    xor %r9d, %r9d
    xor %r10d, %r10d
    xor %r11d, %r11d
    xor %r12d, %r12d
    xor %r13d, %r13d
    xor %r14d, %r14d
    xor %r15d, %r15d
    jmp *%rax
.globl tarwin_soft_reboot_trampoline_end
tarwin_soft_reboot_trampoline_end:
.size tarwin_soft_reboot_trampoline, . - tarwin_soft_reboot_trampoline

/* void tarwin_soft_reboot_install(page): copy the trampoline to the reserved
 * trampoline page. */
.balign 16
.globl tarwin_soft_reboot_install
.type tarwin_soft_reboot_install,@function
tarwin_soft_reboot_install:
    endbr64
    lea tarwin_soft_reboot_trampoline(%rip), %rsi
    lea tarwin_soft_reboot_trampoline_end(%rip), %rcx
    sub %rsi, %rcx
    cld
    rep movsb
    ret
.size tarwin_soft_reboot_install, . - tarwin_soft_reboot_install
