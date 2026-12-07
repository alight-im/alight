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
 * the boot information block.  Control-flow enforcement and its MSR
 * control/pointer file, FRED event shadow-stack state, supervisor access
 * protections and write enforcement, segment-control instructions,
 * hardware-debug slots, the TSC-deadline countdown timer,
 * supervisor pointer masking, process-context identifiers, global
 * translations, system-call and segment-base control, and the descriptor
 * tables belong to the old kernel and are turned off. Branch prediction is
 * instead armed fail-closed with the machine's stationary barriers because
 * user-trained predictor state cannot be zeroed; the replacement
 * root is written without PCID, cache-control or user pointer-mask mode
 * residue, and the new kernel enables its own composition.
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
tarwin_soft_reboot_x64_idtr:            /* limit zero, base zero */
    .word 0
    .quad 0
tarwin_soft_reboot_x64_null_gdtr:       /* limit zero, base zero */
    .word 0
    .quad 0

.balign 16
tarwin_soft_reboot_trampoline_long:
    cli
    cld
    /* IDTR is execution-control residue even with RFLAGS.IF clear:
     * synchronous exceptions and NMI still vector through it.  The table
     * and handlers of the kernel being replaced are memory this handoff
     * releases, so the copied page installs the architectural null table
     * before any instruction whose fault could transfer control there.  A
     * zero-length table at base zero is not meant to service an event; it
     * makes an unexpected event stop the machine rather than resume the old
     * kernel.  The pseudo-descriptor is in the copied page, so this read
     * touches no memory outside the handoff. */
    lidt (tarwin_soft_reboot_x64_idtr-tarwin_soft_reboot_trampoline)(%rip)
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
    /* The system-call and segment-base register file is execution-control
     * residue of the same kind as IDTR.  STAR, LSTAR and SFMASK choose
     * syscall entry, and the FS,
     * GS and swapgs bases can still name the replaced kernel's per-CPU memory
     * after the jump.  Long mode makes these MSRs architectural; zero is the
     * inert state until the entered kernel publishes its own composition.
     * ebp already owns the replacement root, so WRMSR's use of edx is safe. */
    xor %eax, %eax
    xor %edx, %edx
    mov $0xc0000081, %ecx           /* IA32_STAR */
    wrmsr
    mov $0xc0000082, %ecx           /* IA32_LSTAR */
    wrmsr
    mov $0xc0000084, %ecx           /* IA32_SFMASK */
    wrmsr
    mov $0xc0000100, %ecx           /* IA32_FS_BASE */
    wrmsr
    mov $0xc0000101, %ecx           /* IA32_GS_BASE */
    wrmsr
    mov $0xc0000102, %ecx           /* IA32_KERNEL_GS_BASE */
    wrmsr
    /* Branch-prediction control is the replaced kernel's security policy of
     * a different polarity from the enables above.  Zero is not neutral here:
     * branch history trained by user code of the old system survives the jump,
     * while the entered kernel cannot publish its model-specific entry policy
     * before its first instructions.  Establish the architecture's strongest
     * enumerated stationary barrier instead.  IA32_SPEC_CTRL receives IBRS,
     * RRSBA-dis-supervisor and BHI-dis-supervisor only where their independent
     * CPUID controls exist; no other bit is written, because Tarwin's
     * speculation composition owns those meanings.  Where IBPB or the AMD
     * selective predictor barrier is enumerated, issue it once so the final
     * indirect branch and the entered kernel do not consume indirect or return
     * predictions trained before the handoff.  AMD Automatic IBRS is
     * an EFER control rather than an IA32_SPEC_CTRL bit and is armed below only
     * where CPUID.80000021H:EAX bit 8 enumerates it.  A machine whose model
     * needs a barrier the architecture cannot express is outside Tarwin's
     * section 1.4 processor admission; a control absent from the machine is
     * neither written nor part of entered-side evidence.  ebp already owns the
     * replacement root, rdi and rsi are not CPUID or WRMSR operands, and every
     * capability register used here is cleared with the other integer state. */
    xor %r8d, %r8d                  /* IA32_SPEC_CTRL mitigation bits */
    xor %r9d, %r9d                  /* nonzero when IBPB is enumerated */
    xor %r10d, %r10d                /* nonzero when selective branch barriers exist */
    xor %r11d, %r11d                /* nonzero when Automatic IBRS exists */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lspeculation_extended
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r12d                 /* maximum leaf-7 subleaf */
    test $0x4000000, %edx           /* EDX bit 26: IBRS and IBPB */
    jz .Lspeculation_subleaf2
    or $1, %r8d                     /* IBRS */
    mov $1, %r9d                    /* IBPB */
.Lspeculation_subleaf2:
    cmp $2, %r12d
    jb .Lspeculation_extended
    mov $7, %eax
    mov $2, %ecx
    cpuid
    test $4, %edx                   /* EDX bit 2: RRSBA_CTRL */
    jz .Lspeculation_bhi
    or $0x40, %r8d                  /* RRSBA_DIS_S */
.Lspeculation_bhi:
    test $0x10, %edx                /* EDX bit 4: BHI_CTRL */
    jz .Lspeculation_extended
    or $0x400, %r8d                 /* BHI_DIS_S */
.Lspeculation_extended:
    mov $0x80000000, %eax
    cpuid
    mov %eax, %r13d                 /* maximum extended leaf */
    cmp $0x80000008, %eax
    jb .Lspeculation_write
    mov $0x80000008, %eax
    cpuid
    test $0x4000, %ebx              /* EBX bit 14: AMD IBRS */
    jz .Lspeculation_amd_ibpb
    or $1, %r8d
.Lspeculation_amd_ibpb:
    test $0x1000, %ebx              /* EBX bit 12: AMD IBPB */
    jz .Lspeculation_automatic
    mov $1, %r9d
.Lspeculation_automatic:
    cmp $0x80000021, %r13d
    jb .Lspeculation_write
    mov $0x80000021, %eax
    cpuid
    test $0x100, %eax               /* EAX bit 8: Automatic IBRS */
    jz .Lspeculation_selective
    mov $1, %r11d
.Lspeculation_selective:
    test $0x8000000, %eax           /* EAX bit 27: selective branch barrier */
    jz .Lspeculation_write
    mov $1, %r10d
.Lspeculation_write:
    test %r8d, %r8d
    jz .Lspeculation_barrier
    mov %r8d, %eax
    xor %edx, %edx
    mov $0x48, %ecx                 /* IA32_SPEC_CTRL */
    wrmsr
.Lspeculation_barrier:
    test %r9d, %r9d
    jz .Lspeculation_selective_write
    mov $1, %eax                    /* IBPB */
    xor %edx, %edx
    mov $0x49, %ecx                 /* IA32_PRED_CMD */
    wrmsr
.Lspeculation_selective_write:
    test %r10d, %r10d
    jz .Lspeculation_done
    mov $0x80, %eax                 /* SBPB: selective return/indirect barrier */
    xor %edx, %edx
    mov $0x49, %ecx                 /* IA32_PRED_CMD */
    wrmsr
.Lspeculation_done:
    /* EFER.SVME (bit 12) is the AMD hardware-virtualization enable of the
     * kernel being replaced.  Long mode requires EFER to exist, the bit is
     * low on every machine that implements it and is necessarily zero where
     * the feature does not, so preserving every other bit while clearing it
     * is architecture-neutral.  EFER.AIBRSE (bit 21) has the opposite
     * polarity where AMD enumerates it: set is the fail-closed stationary
     * branch-barrier state the entered kernel starts from.  The entered
     * kernel re-enables SVM and chooses its model-specific speculation
     * composition only when its own admissions prove the machine. */
    mov $0xc0000080, %ecx           /* IA32_EFER */
    rdmsr
    btr $12, %eax                   /* SVME */
    btr $0, %eax                    /* SCE: the entered kernel installs syscall entry */
    test %r11d, %r11d
    jz .Lspeculation_efer_write
    bts $21, %eax                   /* AIBRSE: close inherited user-trained predictors */
.Lspeculation_efer_write:
    wrmsr
    mov %cr4, %rax
    /* FRED (32), LAM_SUP (28), LASS (27), PKS (24), CET (23), PKE (22),
     * SMAP (21), SMEP (20), PCIDE (17), FSGSBASE (16), SMXE (14), VMXE (13),
     * UMIP (11) and PGE (7) off.  The protection, pointer-masking,
     * segment-control and control-flow controls are what section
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
    btr $28, %rax                   /* LAM_SUP */
    btr $27, %rax                   /* LASS */
    btr $24, %rax                   /* PKS */
    btr $23, %rax                   /* CET */
    btr $22, %rax                   /* PKE */
    btr $21, %rax                   /* SMAP */
    btr $20, %rax                   /* SMEP */
    btr $17, %rax                   /* PCIDE */
    btr $16, %rax                   /* FSGSBASE */
    btr $14, %rax                   /* SMXE */
    btr $13, %rax                   /* VMXE */
    btr $11, %rax                   /* UMIP */
    btr $7, %rax                    /* PGE */
    bts $2, %rax                    /* TSD: close user timestamp-counter access */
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

    /* CET and FRED have control and shadow-stack pointer MSRs separate from
     * the CR4 master enables cleared above.  They are inert while those
     * enables are clear, but inert residue is still the replaced kernel's
     * event-control and kernel-stack state; the entered kernel must publish
     * its own rather than inherit it when it enables CET or FRED.  CPUID is
     * safe here because the root has already been preserved in ebp and the
     * architectural arguments in rdi and rsi are not clobbered.  The common
     * CET control MSRs exist when either CET mechanism does; the shadow-stack
     * pointer bank follows shadow stacks specifically, and the FRED event
     * shadow-stack pointers follow FRED.  All are written zero because zero
     * is the neutral disabled state and is the state an operating system
     * programs before enabling its own composition. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 5f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %ecx, %r8d                  /* control-leaf feature bits */
    test $0x100080, %ecx            /* CET_IBT (20) or CET_SS (7) */
    jz 6f
    xor %eax, %eax
    xor %edx, %edx
    mov $0x6a0, %ecx                /* IA32_U_CET */
    wrmsr
    mov $0x6a2, %ecx                /* IA32_S_CET */
    wrmsr
6:  test $0x80, %r8d                /* CET_SS */
    jz 7f
    xor %eax, %eax
    xor %edx, %edx
    mov $0x6a4, %ecx                /* IA32_PL0_SSP / IA32_FRED_SSP0 */
    wrmsr
    mov $0x6a5, %ecx                /* IA32_PL1_SSP */
    wrmsr
    mov $0x6a6, %ecx                /* IA32_PL2_SSP */
    wrmsr
    mov $0x6a7, %ecx                /* IA32_PL3_SSP */
    wrmsr
    mov $0x6a8, %ecx                /* IA32_INTERRUPT_SSP_TABLE_ADDR */
    wrmsr
7:  mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test %eax, %eax                 /* no subleaf 1 */
    jz 5f
    mov $7, %eax
    mov $1, %ecx
    cpuid
    test $0x20000, %eax             /* CPUID.7.1:EAX bit 17: FRED */
    jz 5f
    xor %eax, %eax
    xor %edx, %edx
    mov $0x1cc, %ecx                /* IA32_FRED_RSP0 */
    wrmsr
    mov $0x1cd, %ecx                /* IA32_FRED_RSP1 */
    wrmsr
    mov $0x1ce, %ecx                /* IA32_FRED_RSP2 */
    wrmsr
    mov $0x1cf, %ecx                /* IA32_FRED_RSP3 */
    wrmsr
    mov $0x1d0, %ecx                /* IA32_FRED_STKLVLS */
    wrmsr
    mov $0x1d4, %ecx                /* IA32_FRED_CONFIG */
    wrmsr
    /* FRED's level-one-to-three shadow-stack pointers are meaningful only
     * on a machine that also has shadow stacks; without CET_SS they cannot
     * become active residue, and on such a machine they need not be
     * architecturally implemented. */
    test $0x80, %r8d                /* CET_SS */
    jz 5f
    mov $0x1d1, %ecx                /* IA32_FRED_SSP1 */
    wrmsr
    mov $0x1d2, %ecx                /* IA32_FRED_SSP2 */
    wrmsr
    mov $0x1d3, %ecx                /* IA32_FRED_SSP3 */
    wrmsr
5:
    /* The TSC-deadline timer is countdown execution control of the kernel
     * being replaced: a deadline it programmed survives the jump and fires
     * through the local APIC's timer vector into the entered kernel's first
     * unmasked interrupt window.  CPUID.1:ECX bit 24 names the mode; leaf 1
     * is architectural on every x64 processor.  Writing zero is the
     * architecture's disarmed state.  The APIC's own mode, vector and count
     * state is device state of the step-3 quiesce rather than this register
     * boundary, exactly as the wire the deadline would have arrived on is
     * not the deadline.  rbx is still free here: its page-base role below
     * begins only after this write. */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x1000000, %ecx           /* TSC-Deadline */
    jz 4f
    xor %eax, %eax
    xor %edx, %edx
    mov $0x6e0, %ecx                /* IA32_TSC_DEADLINE */
    wrmsr
4:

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
    /* Both pager paths arrive here in long mode.  The LA57 transition used
     * the copied private GDT, while the direct path may still carry the old
     * kernel's table; either way GDTR now becomes fail-closed null state.
     * Hidden CS state remains valid for the final indirect branch, but any
     * far control transfer before the entered kernel publishes its own table
     * faults rather than consulting memory owned before the jump. */
    lgdt (tarwin_soft_reboot_x64_null_gdtr-tarwin_soft_reboot_trampoline)(%rbx)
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
