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
 *
 * The boot implementation hands every x64 kernel a four-level pager even on
 * a machine whose kernel later selects LA57.  CR4.LA57 cannot change while
 * paging is enabled, so when the replaced kernel leaves it set this copied
 * page makes the reverse mode transition before the root write: far into a
 * flat compatibility code selector, paging off, LA57 clear, the four-level
 * root in CR3, paging on and far back into a 64-bit selector.  The page and
 * root are required below 4 GiB because the compatibility-mode half can use
 * only 32-bit control and far-pointer values.  Its tiny descriptor table and
 * far-pointer images are inside the copied page itself; no stack or memory
 * outside the page is touched. `tarwin_soft_reboot_install` publishes the
 * copy-dependent far pointers and descriptor-table base when it copies the
 * page, so the copied execution path itself performs no write.
 *
 * Linear Address Space Separation is the one control the copied code cannot
 * clear first: with it armed, even the first low-half fetch of this page
 * faults.  `tarwin_soft_reboot_x64_enter` below is therefore the required
 * upper-half pre-jump helper on x64.
 *
 * The code is position independent and uses no stack, so the kernel copies
 * [tarwin_soft_reboot_trampoline, tarwin_soft_reboot_trampoline_end) to the
 * reserved trampoline page and jumps to the copy.
 */
.section .text.tarwin_soft_reboot,"ax",@progbits
.code64
.balign 16
.globl tarwin_soft_reboot_trampoline
.type tarwin_soft_reboot_trampoline,@function
tarwin_soft_reboot_trampoline:
    endbr64
    jmp tarwin_soft_reboot_trampoline_long

    /* The copied page's private mode-transition fields.  Their offsets are
     * relative to the entry label, so copying the page carries them with the
     * code.  tarwin_soft_reboot_install publishes the two far offsets and
     * descriptor-table base for the copy's physical address. */
    .balign 8
tarwin_soft_reboot_x64_far32:           /* 0x08 */
    .long 0
    .word 0x08
    .word 0
tarwin_soft_reboot_x64_far64:           /* 0x10 */
    .long 0
    .word 0x18
    .word 0
tarwin_soft_reboot_x64_gdtr:            /* 0x18 */
    .word 31
    .quad 0
    .space 6, 0
tarwin_soft_reboot_x64_gdt:             /* 0x28 */
    .quad 0
    .quad 0x00cf9b000000ffff      /* 0x08: flat 32-bit code, accessed */
    .quad 0x00cf93000000ffff      /* 0x10: flat data, accessed */
    .quad 0x00af9b000000ffff      /* 0x18: flat 64-bit code, accessed */

.balign 16
tarwin_soft_reboot_trampoline_long:
    cli
    cld
    /* RFLAGS.AC is the replaced kernel's supervisor aperture into user
     * memory.  SMAP is Tarwin-mandatory on a machine admitted for the old
     * kernel, so CLAC is defined here; close the aperture before SMAP itself
     * is dropped below, while the instruction's control is still active. */
    clac
    /* Preserve the root in ebp, whose low half stays usable across the
     * compatibility-mode half of the LA57 transition.  Validate it before
     * the zero-extending move: compatibility-mode control writes carry only
     * 32 bits.  The trampoline page is checked after rbx is established
     * below.  rdi and rsi need no spill: the mode transition performs no
     * write to either register, so both their full values survive. */
    mov %rdx, %rax
    shr $32, %rax
    jnz tarwin_soft_reboot_trampoline_halt
    mov %edx, %ebp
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
    /* FRED (32), LASS (27), PKS (24), CET (23), PKE (22), SMAP (21),
     * SMEP (20), PCIDE (17), SMXE (14), VMXE (13), UMIP (11) and PGE (7)
     * off.  The protection and control-flow controls are what section
     * 6.7's protected-data composition has the entered kernel install and
     * prove itself; dropping PGE also flushes global translations,
     * which the root switch below would keep.  FRED is the replaced
     * kernel's event-delivery mechanism: an entered kernel must publish
     * its own FRED or IDT entry machinery rather than inherit control of
     * every later exception and interrupt.  VMXE and SMXE are
     * virtualization-mode enables of the replaced kernel.  The hypervisor
     * quiesce that precedes this jump must already have left VMX/SMX
     * operation: architecture provides no memory-free way for this copied
     * page to do so, and the control-register write is the fail-closed
     * boundary if that contract is broken.  LASS is already clear when the
     * helper below is used: it would fault the first low-half fetch of
     * this trampoline, so the helper clears it in the old kernel's upper
     * half.  Clearing it here keeps the state machine exact rather than
     * depending on which architectural control required the pre-jump.
     * LA57 (12) is deliberately not touched here: changing it while paging
     * is enabled is architecturally invalid.  Bit positions are
     * architectural even where a machine lacks the feature, so clearing an
     * already clear unsupported bit is not a reserved-bit write. */
    btr $32, %rax                   /* FRED */
    btr $27, %rax                   /* LASS */
    btr $24, %rax                   /* PKS */
    btr $23, %rax                   /* CET */
    btr $22, %rax                   /* PKE */
    btr $21, %rax                   /* SMAP */
    btr $20, %rax                   /* SMEP */
    btr $17, %rax                   /* PCIDE */
    btr $14, %rax                   /* SMXE */
    btr $13, %rax                   /* VMXE */
    btr $11, %rax                   /* UMIP */
    btr $7, %rax                    /* PGE */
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

    /* Hardware debug state is the replaced kernel's execution-control and
     * address residue.  DR7's enables and conditions are cleared first so no
     * breakpoint or watchpoint can fire while its address is being removed;
     * bit 10 is the architecture's read-as-one fixed value rather than an
     * enable.  The four address registers are then cleared rather than
     * carrying kernel or session addresses into the entered kernel.  DR6 is
     * transient status, not an enable or an address, and its reset-one
     * architecture makes it unsuitable for a zero-valued neutrality proof.
     * This needs no feature probe: the architectural debug registers exist
     * on every x64 processor admitted to long mode. */
    mov $0x400, %rax              /* DR7 controls zero, bit 10 read-as-one */
    mov %rax, %dr7
    xor %eax, %eax
    mov %rax, %dr0
    mov %rax, %dr1
    mov %rax, %dr2
    mov %rax, %dr3

    /* The copied page itself must also be below 4 GiB.  Its base is rbx
     * through the transition, because ebx is one of the registers
     * compatibility mode can address.  A composition that violated the
     * layout contract cannot safely enter anything, so stop rather than
     * manufacture a half-valid handoff.  SoftRebootJump refuses such a
     * layout before the jump; this is the copied code's fail-closed
     * boundary. */
    lea tarwin_soft_reboot_trampoline(%rip), %rbx
    mov %rbx, %rax
    shr $32, %rax
    jnz tarwin_soft_reboot_trampoline_halt

    mov %cr4, %rax
    test $0x1000, %eax              /* LA57 */
    jz tarwin_soft_reboot_trampoline_root
    lgdt (tarwin_soft_reboot_x64_gdtr-tarwin_soft_reboot_trampoline)(%rbx)
    ljmpl *(tarwin_soft_reboot_x64_far32-tarwin_soft_reboot_trampoline)(%rbx)

tarwin_soft_reboot_trampoline_root:
    /* Four-level mode already: the root can be installed directly in long
     * mode.  The table and its target state are nevertheless the same as the
     * transition path's: tarboot's four-level entry contract. */
    mov %rbp, %cr3
    jmp tarwin_soft_reboot_trampoline_launch

.code32
tarwin_soft_reboot_trampoline32:
    endbr32
    mov $0x10, %eax
    mov %eax, %ds
    mov %eax, %es
    mov %eax, %ss
    mov %cr0, %eax
    and $0x7fffffff, %eax           /* paging off: leave long mode */
    mov %eax, %cr0
    mov %cr4, %eax
    and $0xffffefff, %eax           /* LA57 clear while paging is off */
    mov %eax, %cr4
    mov %ebp, %cr3                  /* the four-level root, below 4 GiB */
    mov %cr0, %eax
    or $0x80000000, %eax            /* paging on: long mode, four levels */
    mov %eax, %cr0
    ljmp *(tarwin_soft_reboot_x64_far64-tarwin_soft_reboot_trampoline)(%ebx)

.code64
tarwin_soft_reboot_trampoline64:
    endbr64
    mov $0x10, %eax
    mov %eax, %ds
    mov %eax, %es
    mov %eax, %ss

tarwin_soft_reboot_trampoline_launch:
    /* Move the architectural arguments to their final registers and clear
     * every other integer register.  rax remains the branch register, the
     * one residue the final indirect jump architecturally cannot clear
     * before using it. */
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

tarwin_soft_reboot_trampoline_halt:
    cli
0:  hlt
    jmp 0b
.globl tarwin_soft_reboot_trampoline_end
tarwin_soft_reboot_trampoline_end:
.size tarwin_soft_reboot_trampoline, . - tarwin_soft_reboot_trampoline

/* void tarwin_soft_reboot_install(linear, physical): copy the trampoline to
 * the reserved trampoline page. `linear` is the caller's writable mapping of
 * the page, which may be an upper-half physical-map alias unaffected by
 * LASS; `physical` is the low address at which the copied trampoline will
 * execute. The two are the same in the identity-mapped reference probe. */
.balign 16
.globl tarwin_soft_reboot_install
.type tarwin_soft_reboot_install,@function
tarwin_soft_reboot_install:
    endbr64
    mov %rdi, %r8
    mov %rsi, %r9
    lea tarwin_soft_reboot_trampoline(%rip), %rsi
    lea tarwin_soft_reboot_trampoline_end(%rip), %rcx
    sub %rsi, %rcx
    cld
    rep movsb
    /* The far targets and descriptor-table base depend on where the copy
     * lies.  Publish them in the copy now so the copied execution path
     * itself never writes memory.  Flat selectors have base zero, so each
     * far offset is the copy's low physical address plus the target offset
     * in the page. */
    mov %r9d, %eax
    add $(tarwin_soft_reboot_trampoline32-tarwin_soft_reboot_trampoline), %eax
    mov %eax, (tarwin_soft_reboot_x64_far32-tarwin_soft_reboot_trampoline)(%r8)
    mov %r9d, %eax
    add $(tarwin_soft_reboot_trampoline64-tarwin_soft_reboot_trampoline), %eax
    mov %eax, (tarwin_soft_reboot_x64_far64-tarwin_soft_reboot_trampoline)(%r8)
    lea (tarwin_soft_reboot_x64_gdt-tarwin_soft_reboot_trampoline)(%r9), %rax
    mov %rax, (tarwin_soft_reboot_x64_gdtr+2-tarwin_soft_reboot_trampoline)(%r8)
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
