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
 * protections and write enforcement, process-context identifiers and global
 * translations belong to the old kernel and are turned off; the new kernel
 * enables its own.
 * Linear Address Space Separation is the one control the copied code cannot
 * clear first: with it armed, even the first low-half fetch of this page
 * faults.  `tarwin_soft_reboot_x64_enter` below is therefore the required
 * upper-half pre-jump helper on x64.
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
    /* RFLAGS.AC is the replaced kernel's supervisor aperture into user
     * memory.  SMAP is Tarwin-mandatory on a machine admitted for the old
     * kernel, so CLAC is defined here; close the aperture before SMAP itself
     * is dropped below, while the instruction's control is still active. */
    clac
    /* EFER.SVME (bit 12) is the AMD hardware-virtualization enable of the
     * kernel being replaced.  Long mode requires EFER to exist, the bit is
     * low on every machine that implements it and is necessarily zero where
     * the feature does not, so preserving every other bit while clearing it
     * is architecture-neutral.  The entered kernel re-enables SVM only when
     * its own hypervisor composition admits the machine. */
    mov $0xc0000080, %ecx           /* IA32_EFER */
    rdmsr
    btr $12, %eax                   /* SVME */
    wrmsr
    mov %cr4, %rax
    /* LASS (27), PKS (24), CET (23), PKE (22), SMAP (21), SMEP (20),
     * PCIDE (17), SMXE (14), VMXE (13), UMIP (11) and PGE (7) off. The
     * protection and control-flow controls are what section 6.7 and the
     * protected-data composition have the entered kernel install and prove
     * itself; dropping PGE also flushes global translations, which the root
     * switch below would keep. VMXE and SMXE are virtualization-mode enables
     * of the replaced kernel. The hypervisor quiesce that precedes this jump
     * must already have left VMX/SMX operation: architecture provides no
     * memory-free way for this copied page to do so, and the control-register
     * write is the fail-closed boundary if that contract is broken.  LASS is
     * already clear when the helper below is used: it would fault the first
     * low-half fetch of this trampoline, so the helper clears it in the old
     * kernel's upper half.  Clearing it here keeps the state machine exact
     * rather than depending on which architectural control required the
     * pre-jump.  Bit positions are architectural even where a machine lacks
     * the feature, so clearing an already clear unsupported bit is not a
     * reserved-bit write. */
    btr $27, %rax
    btr $24, %rax
    btr $23, %rax
    btr $22, %rax
    btr $21, %rax
    btr $20, %rax
    btr $17, %rax
    btr $14, %rax
    btr $13, %rax
    btr $11, %rax
    btr $7, %rax
    mov %rax, %cr4
    /* CR0.WP is likewise the replaced kernel's enforcement of read-only
     * kernel memory.  Clear it only after CR4.CET has been cleared: CET
     * architecturally requires WP, so clearing WP first could make the CR0
     * write fault.  With user execution stopped and interrupts masked, the
     * few instructions before the entered kernel reinstalls WP perform no
     * memory write. */
    mov %cr0, %rax
    btr $16, %rax
    mov %rax, %cr0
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

/* void tarwin_soft_reboot_x64_enter(entry, block, root, trampoline)
 *
 * The kernel-side jump for a machine with Linear Address Space Separation.
 * Unlike the copied trampoline, this routine runs in the old kernel's upper
 * half, where execution with CR4.LASS armed is defined.  With interrupts
 * already masked, every other processor held and user execution stopped,
 * clearing LASS here exposes no low-half access to user code: the next
 * instruction is the indirect branch to the trampoline's padded low-half
 * entry, whose first action is the complete neutralization above.  The
 * helper must not return, use lower-half memory or take an interrupt between
 * the clear and the branch.  Clearing an unsupported but necessarily clear
 * bit is not a reserved-bit write. */
.balign 16
.globl tarwin_soft_reboot_x64_enter
.type tarwin_soft_reboot_x64_enter,@function
tarwin_soft_reboot_x64_enter:
    endbr64
    mov %cr4, %rax
    btr $27, %rax
    mov %rax, %cr4
    jmp *%rcx
.size tarwin_soft_reboot_x64_enter, . - tarwin_soft_reboot_x64_enter
