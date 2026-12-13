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
 * hardware-debug slots and page-fault linear-address evidence, the
 * TSC-deadline countdown timer, timestamp
 * adjustment and auxiliary identity, supervisor pointer masking,
 * process-context identifiers, global
 * translations, user performance-counter access, Key Locker and
 * user-interrupt instruction, per-thread control-file, memory-routing and
 * delivery-mask state, user-wait, user-monitor and microcode side-channel
 * mitigation policy, hardware-duty-cycle
 * force-idle ownership, hardware P-state package, notification,
 * package-control polarity, per-thread request control and feedback
 * handshake state, energy/performance
 * bias and software clock modulation, core and package thermal interrupt
 * generation control, machine-check reporting/routing
 * ownership, enumerated bus-lock violation control,
 * ENQCMD process-address-space identity,
 * MPX supervisor bounds ownership and user
 * bounds-register/configuration XSAVE state, and APX extended integer lanes,
 * system-call,
 * Intel CPUID-enumeration,
 * vendor-exact
 * compatibility-entry/SYSENTER and segment-base control, AMD SVM host-state
 * ownership, RFLAGS interrupt/direction/I/O-privilege/nested-task/
 * alignment-check control, task-priority interrupt acceptance and the
 * descriptor tables belong to the
 * old kernel and are turned off. Architectural
 * performance-monitor counting, sticky overflow state, dormant PEBS/IBS
 * statistical-profiling composition and Hardware Feedback Interface table
 * ownership are neutralized as well: they are active interrupt or
 * memory-writing machinery, not user-visible register contents.  Logical
 * processor Thread Director feedback control and its accumulated execution
 * history are disabled and erased as scheduler classification ownership.
 * Intel Processor Trace control, output, filtering, trigger and sticky
 * status state is neutralized behind its CPUID feature evidence for the same
 * asynchronous memory-writing ownership reason.  Branch-trace generation and
 * architectural last-branch recording are stopped and erased as well: the
 * first is memory-writing execution trace machinery, while the second is
 * architecturally readable control-flow history whose entries are reset by
 * restoring the machine's maximum LBR depth.  Dormant supervisor
 * protection-key policy and page-attribute-table memory-type composition
 * are reset as well, as are CR0's cache-disable and
 * not-write-through controls after a conditional writeback-invalidate.
 * Branch prediction is
 * instead armed fail-closed with the machine's stationary barriers because
 * user-trained predictor state cannot be zeroed; the replacement
 * root is written without PCID, cache-control or user pointer-mask mode
 * residue, XSAVE user/supervisor component selection and lazy-component
 * fault control/evidence are restored to their exact reset handoff, and the
 * new kernel enables its own composition.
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

/* Long-mode entry has no architectural alignment requirement and the padded
 * entry jump above reaches it directly.  Four-byte alignment preserves bytes
 * inside the exactly sized copied page for machine-state neutralization. */
.balign 4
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
     * syscall entry, and the FS, GS and swapgs bases can still name the
     * replaced kernel's per-CPU memory after the jump.  Long mode makes
     * these MSRs architectural; zero is the inert state until the entered
     * kernel publishes its own composition.  ebp already owns the replacement
     * root, so WRMSR's use of edx is safe.  The same zero removes CR2's
     * page-fault linear-address evidence: that word can name memory and fault
     * composition of the machine being replaced even though the next fault
     * overwrites it. */
    xor %eax, %eax
    mov %rax, %cr2
    cdq
    mov $0xc0000081, %ecx           /* IA32_STAR */
    wrmsr
    inc %ecx                        /* IA32_LSTAR */
    wrmsr
    add $2, %ecx                    /* IA32_SFMASK */
    wrmsr
    add $0x7c, %ecx                 /* IA32_FS_BASE */
    wrmsr
    inc %ecx                        /* IA32_GS_BASE */
    wrmsr
    inc %ecx                        /* IA32_KERNEL_GS_BASE */
    wrmsr
    /* GenuineIntel's LIMIT_CPUID and XD_DISABLE controls are enumeration
     * ownership of the kernel being replaced and must close before this copied
     * page consumes any feature leaf.  Leaf zero remains architectural even
     * when the limit is two, so vendor identification itself is still exact.
     * XD_DISABLE hides the extended leaf's no-execute capability from the
     * machine evidence.  A machine admitted for the old Tarwin kernel
     * necessarily entered with both bits clear: otherwise mandatory x64
     * feature leaves and execute protection could not have been enumerated.
     * IA32_MISC_ENABLE is a mixed firmware/power/control register, so only
     * bits 22 and 34 are cleared and every unrelated bit is preserved.  No
     * write is made in the common already-clear state because the register
     * contains read-only implementation evidence beside its writable controls.
     * CPUID may clobber rdx here because ebp owns the replacement root; rbx
     * still has no copied-page role. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0x756e6547, %ebx           /* "Genu" */
    jne .Lcpuid_enumeration_reset_done
    cmp $0x49656e69, %edx           /* "ineI" */
    jne .Lcpuid_enumeration_reset_done
    cmp $0x6c65746e, %ecx           /* "ntel" */
    jne .Lcpuid_enumeration_reset_done
    mov $0x1a0, %ecx                /* IA32_MISC_ENABLE */
    rdmsr
    test $0x400000, %eax            /* bit 22: LIMIT_CPUID */
    jnz .Lcpuid_enumeration_reset
    test $4, %edx                   /* bit 34: XD_DISABLE */
    jz .Lcpuid_enumeration_reset_done
.Lcpuid_enumeration_reset:
    and $0xffbfffff, %eax
    and $0xfffffffb, %edx
    wrmsr
.Lcpuid_enumeration_reset_done:
    /* Compatibility SYSCALL and SYSENTER are vendor-distinct control
     * surfaces rather than one unconditional MSR bank.  On AMD, CSTAR is
     * the compatibility-mode SYSCALL target and is dormant state that can
     * become live with such a composition; CPUID.80000001H:EDX bit 11 is
     * the SYSCALL mechanism's existence test.  On Intel, compatibility-mode
     * SYSCALL is not implemented and CSTAR is not execution control, while
     * SYSENTER is a long-mode user-entry mechanism independent of EFER.SCE;
     * CPUID.1:EDX bit 11 is its SEP existence test.  CPUID may clobber rdx
     * here because ebp already owns the replacement root; rbx is not
     * assigned its copied-page role until below.  Evidence for a surface
     * absent from the executing vendor is zero padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0x68747541, %ebx           /* "Auth" */
    jne .Luser_entry_try_intel
    cmp $0x69746e65, %edx           /* "enti" */
    jne .Luser_entry_reset_done
    cmp $0x444d4163, %ecx           /* "cAMD" */
    jne .Luser_entry_reset_done
    mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb .Luser_entry_reset_done
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    test $0x800, %edx               /* extended SYSCALL/SYSRET */
    jz .Luser_entry_reset_done
    xor %eax, %eax
    cdq
    mov $0xc0000083, %ecx           /* IA32_CSTAR */
    wrmsr
    jmp .Luser_entry_reset_done
.Luser_entry_try_intel:
    cmp $0x756e6547, %ebx           /* "Genu" */
    jne .Luser_entry_reset_done
    cmp $0x49656e69, %edx           /* "ineI" */
    jne .Luser_entry_reset_done
    cmp $0x6c65746e, %ecx           /* "ntel" */
    jne .Luser_entry_reset_done
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x800, %edx               /* SEP */
    jz .Luser_entry_reset_done
    xor %eax, %eax
    cdq
    mov $0x174, %ecx                /* IA32_SYSENTER_CS */
    wrmsr
    inc %ecx                        /* IA32_SYSENTER_ESP */
    wrmsr
    inc %ecx                        /* IA32_SYSENTER_EIP */
    wrmsr
.Luser_entry_reset_done:
    /* Intel's Hardware Feedback Interface is an asynchronous memory writer
     * whose table belongs to the kernel being replaced.  CPUID.06H:EAX bit
     * 19 enumerates both MSRs.  Close the enable first, wait in a bounded
     * architectural acknowledgement window for hardware to finish accepted
     * updates, and only then invalidate the table pointer.  The wait is
     * bounded rather than a hang of the ownership boundary: one hundred
     * thousand MSR-read/pause iterations are the conservative drain window.
     * Expiry stops the machine rather than transferring memory while an
     * asynchronous writer may still own it.  Absent machines contribute zero
     * padding because neither MSR exists.  The MSRs are package-scoped:
     * instances outside the package executing this page are machine/power
     * quiesce state because the memory-free copied page cannot execute
     * writes there. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lhfi_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $0x80000, %eax             /* CPUID.6:EAX bit 19: HFI */
    jz .Lhfi_done
    mov $0x17d0, %ecx               /* IA32_HW_FEEDBACK_PTR */
    rdmsr
    mov %eax, %r12d                 /* prior valid-table evidence */
    inc %ecx                        /* IA32_HW_FEEDBACK_CONFIG */
    rdmsr
    mov %eax, %r11d                 /* prior enable evidence */
    xor %eax, %eax
    cdq
    wrmsr
    mov %r12d, %eax
    or %r11d, %eax
    test $1, %eax                   /* a valid table can still have updates in flight */
    jz .Lhfi_pointer
    mov $100000, %r10d
.Lhfi_drain:
    mov $0x1b1, %ecx                /* IA32_PACKAGE_THERM_STATUS */
    rdmsr
    test $0x4000000, %eax           /* HFI update acknowledgement */
    jnz .Lhfi_pointer
    pause
    dec %r10d
    jnz .Lhfi_drain
    jmp tarwin_soft_reboot_trampoline_halt
.Lhfi_pointer:
    xor %eax, %eax
    cdq
    mov $0x17d0, %ecx               /* IA32_HW_FEEDBACK_PTR */
    wrmsr
.Lhfi_done:
    /* Intel Thread Director's logical-processor enable is scheduler
     * classification ownership independent of the package feedback table:
     * while set, hardware accumulates execution history for this logical
     * processor and exposes the resulting class feedback to scheduling
     * composition.  CPUID.06H:EAX bit 23 enumerates the mechanism.  Zero is
     * the architectural disabled reset handoff and clearing the control also
     * clears that accumulated history; the read-only class-feedback MSR is
     * evidence rather than independent control.  The other logical processors
     * have already been returned to wait-for-SIPI, whose processing resets
     * their local enable architecturally. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lthread_director_reset_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $0x800000, %eax            /* Intel Thread Director */
    jz .Lthread_director_reset_done
    xor %eax, %eax
    cdq
    mov $0x17d4, %ecx               /* IA32_HW_FEEDBACK_THREAD_CONFIG */
    wrmsr
.Lthread_director_reset_done:
    /* Branch tracing is execution/memory composition of the kernel being
     * replaced.  IA32_DEBUGCTL's LBR, BTF, TR, BTS and interrupt/CPL bits can
     * emit branch messages or write branch records through the debug-store
     * area, and bus-lock detection uses the same architectural register on a
     * machine enumerating it.  Close the whole control word before touching
     * the area pointer: even dormant BTS composition is a memory writer whose
     * later partial republication must start from nothing.  GenuineIntel x64
     * implements the register; on another vendor the architectural bus-lock
     * feature is the existence evidence used here.  CPUID.1:EDX bit 21 is the
     * architectural evidence for IA32_DS_AREA itself, independent of whether
     * PEBS is available.  Architectural LBRs are then erased behind their
     * explicit Intel feature leaf: closing IA32_LBR_CTL stops recording, and
     * writing IA32_LBR_DEPTH with the largest CPUID-supported depth
     * architecturally resets every LBR entry.  LERs are not affected by that
     * depth write, so their three registers are erased explicitly.  ebp owns
     * the replacement root throughout; no input register is live here. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r15d                 /* maximum basic leaf */
    mov %ebx, %r12d
    mov %edx, %r13d
    mov %ecx, %r14d
    xor %r11d, %r11d                /* nonzero when IA32_DEBUGCTL exists */
    cmp $0x756e6547, %r12d          /* "Genu" */
    jne .Lbranch_debugctl_feature
    cmp $0x49656e69, %r13d          /* "ineI" */
    jne .Lbranch_debugctl_feature
    cmp $0x6c65746e, %r14d          /* "ntel" */
    jne .Lbranch_debugctl_feature
    mov $1, %r11d
    jmp .Lbranch_debugctl_write
.Lbranch_debugctl_feature:
    cmp $7, %r15d
    jb .Lbranch_debugctl_write
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x1000000, %ecx           /* bus-lock detection uses IA32_DEBUGCTL */
    jz .Lbranch_debugctl_write
    mov $1, %r11d
.Lbranch_debugctl_write:
    test %r11d, %r11d
    jz .Lbranch_debug_store
    xor %eax, %eax
    cdq
    mov $0x1d9, %ecx                /* IA32_DEBUGCTL */
    wrmsr
.Lbranch_debug_store:
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x200000, %edx            /* debug-store architecture */
    jz .Lbranch_arch_lbr
    xor %eax, %eax
    cdq
    mov $0x600, %ecx                /* IA32_DS_AREA */
    wrmsr
.Lbranch_arch_lbr:
    cmp $0x756e6547, %r12d          /* architectural LBR is Intel evidence */
    jne .Lbranch_done
    cmp $0x49656e69, %r13d
    jne .Lbranch_done
    cmp $0x6c65746e, %r14d
    jne .Lbranch_done
    cmp $7, %r15d
    jb .Lbranch_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x80000, %edx             /* CPUID.7.0:EDX bit 19: ARCH_LBRS */
    jz .Lbranch_done
    cmp $0x1c, %r15d
    jb .Lbranch_done
    xor %eax, %eax
    cdq
    mov $0x14ce, %ecx               /* IA32_LBR_CTL */
    wrmsr
    mov $0x1c, %eax
    xor %ecx, %ecx
    cpuid
    and $0xff, %eax                 /* bitmap of supported DEPTH values */
    jz .Lbranch_ler
    bsr %eax, %r10d                 /* highest supported index n */
    inc %r10d
    shl $3, %r10d                   /* DEPTH is 8 * (n + 1) */
    mov %r10d, %eax
    xor %edx, %edx
    mov $0x14cf, %ecx               /* IA32_LBR_DEPTH; resets all entries */
    wrmsr
.Lbranch_ler:
    xor %eax, %eax
    cdq
    mov $0x1dd, %ecx                /* IA32_LER_FROM_IP */
    wrmsr
    inc %ecx                        /* IA32_LER_TO_IP */
    wrmsr
    add $2, %ecx                    /* IA32_LER_INFO */
    wrmsr
.Lbranch_done:
    /* Split-lock and UC-lock disable are execution-control policy of the
     * kernel being replaced, distinct from bus-lock detection in
     * IA32_DEBUGCTL.  While either disable survives, locked accesses of the
     * replacement machine can fault under the old kernel's policy before the
     * entered kernel publishes its execution composition.  Leaf seven's
     * IA32_CORE_CAPABILITIES enumeration gates that model-specific
     * enumeration MSR; its bits five and four enumerate split-lock and the
     * older UC-lock form.  Leaf seven subleaf two's EDX bit six independently
     * enumerates the newer architectural UC-lock form.  MSR_MEMORY_CTRL is a
     * mixed model-specific register, so only the enumerated bits twenty-nine
     * and twenty-eight are cleared and every unrelated bit is preserved; no
     * write is made when both are already clear.  The maximum basic leaf in
     * r15 is still live from the branch-record proof, and r10/r11 have no
     * copied-page role. */
    cmp $7, %r15d
    jb .Lbus_lock_control_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r10d                 /* maximum leaf-seven subleaf */
    xor %r11d, %r11d                /* supported MSR_MEMORY_CTRL control mask */
    test $0x40000000, %edx          /* IA32_CORE_CAPABILITIES exists */
    jz .Lbus_lock_architectural_uc
    mov $0xcf, %ecx                 /* IA32_CORE_CAPABILITIES */
    rdmsr
    test $0x20, %eax                /* split-lock disable support */
    jz .Lbus_lock_core_uc
    or $0x20000000, %r11d           /* MSR_MEMORY_CTRL bit 29 */
.Lbus_lock_core_uc:
    test $0x10, %eax                /* UC-lock disable support */
    jz .Lbus_lock_architectural_uc
    or $0x10000000, %r11d           /* MSR_MEMORY_CTRL bit 28 */
.Lbus_lock_architectural_uc:
    cmp $2, %r10d
    jb .Lbus_lock_control_write
    mov $7, %eax
    mov $2, %ecx
    cpuid
    test $0x40, %edx                /* architectural UC-lock disable support */
    jz .Lbus_lock_control_write
    or $0x10000000, %r11d           /* MSR_MEMORY_CTRL bit 28 */
.Lbus_lock_control_write:
    test %r11d, %r11d
    jz .Lbus_lock_control_done
    mov $0x33, %ecx                 /* MSR_MEMORY_CTRL */
    rdmsr
    test %r11d, %eax
    jz .Lbus_lock_control_done
    andn %eax, %r11d, %eax          /* exactly the enumerated controls clear */
    wrmsr
.Lbus_lock_control_done:
    /* Architectural performance monitoring is active execution control of
     * the kernel being replaced, not user-visible register contents.  A
     * counter left enabled can interrupt the entered kernel's first unmasked
     * window; PEBS is additionally a memory-writing assist whose debug-store
     * area belongs to the memory ownership boundary being crossed.  Stop all
     * counting before erasing dormant statistical-profiling composition, and
     * clear only the sticky overflow bits of the counters Tarwin owns: freeze
     * and auxiliary status bits are separate mechanisms.  Intel's general
     * counter bank is bounded by the 32 enable bits of the architectural
     * global-control word; AMD's counter count and extended addresses follow
     * the same CPUID evidence as the counter composition.  Absent vendor
     * mechanisms are zero padding in entered-side evidence. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %ebx, %r12d
    mov %edx, %r13d
    mov %ecx, %r14d
    mov %eax, %r15d                 /* maximum basic leaf */
    cmp $0x756e6547, %r12d          /* "Genu" */
    jne .Lperf_try_amd
    cmp $0x49656e69, %r13d          /* "ineI" */
    jne .Lperf_done
    cmp $0x6c65746e, %r14d          /* "ntel" */
    je .Lperf_intel
    jmp .Lperf_done
.Lperf_try_amd:
    cmp $0x68747541, %r12d          /* "Auth" */
    jne .Lperf_done
    cmp $0x69746e65, %r13d          /* "enti" */
    jne .Lperf_done
    cmp $0x444d4163, %r14d          /* "cAMD" */
    je .Lperf_amd
    jmp .Lperf_done

.Lperf_intel:
    cmp $0xa, %r15d
    jb .Lperf_done
    mov $0xa, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r8d                  /* leaf A EAX */
    mov %edx, %r9d                  /* leaf A EDX */
    mov %ecx, %r10d                 /* version-5 fixed-counter bitmap */
    and $0xff, %eax
    cmp $2, %eax                    /* architectural PerfMon version */
    jb .Lperf_done
    xor %eax, %eax
    cdq
    mov $0x38f, %ecx                /* IA32_PERF_GLOBAL_CTRL */
    wrmsr
    mov %r9d, %eax
    and $0x1f, %eax                 /* fixed-counter count */
    or %r10d, %eax
    jz .Lperf_intel_fixed_done
    xor %eax, %eax
    cdq
    dec %ecx
    dec %ecx                        /* IA32_FIXED_CTR_CTRL */
    wrmsr
.Lperf_intel_fixed_done:
    mov %r8d, %r11d
    shr $8, %r11d
    and $0xff, %r11d                /* general counters */
    cmp $32, %r11d
    jbe .Lperf_intel_count_done
    mov $32, %r11d                  /* the global-control bank's width */
.Lperf_intel_count_done:
    xor %r12d, %r12d
.Lperf_intel_event_loop:
    cmp %r11d, %r12d
    jae .Lperf_intel_events_done
    xor %eax, %eax
    cdq
    mov $0x186, %ecx                /* IA32_PERFEVTSEL0 + index */
    add %r12d, %ecx
    wrmsr
    inc %r12d
    jmp .Lperf_intel_event_loop
.Lperf_intel_events_done:
    /* PEBS belongs to an available debug-store architecture.  Close its per-counter
     * assist enables and erase the dormant area before acknowledging its
     * sticky buffer overflow below.  IA32_PEBS_DATA_CFG exists with the
     * adaptive-record baseline (format 4); absent surfaces contribute zero
     * padding rather than receiving an unconditional write. */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    xor %r13d, %r13d                /* nonzero when PEBS is architectural */
    test $0x200000, %edx            /* DS */
    jz .Lperf_intel_overflow_mask
    test $4, %ecx                   /* DTES64 */
    jz .Lperf_intel_overflow_mask
    test $0x8000, %ecx              /* PDCM */
    jz .Lperf_intel_overflow_mask
    mov $0x1a0, %ecx                /* IA32_MISC_ENABLE */
    rdmsr
    test $0x1000, %eax              /* PEBS unavailable */
    jnz .Lperf_intel_overflow_mask
    mov $1, %r13d
    xor %eax, %eax
    cdq
    mov $0x3f1, %ecx                /* IA32_PEBS_ENABLE */
    wrmsr
    mov $0x600, %ecx                /* IA32_DS_AREA */
    wrmsr
    mov $0x345, %ecx                /* IA32_PERF_CAPABILITIES */
    rdmsr
    shr $8, %eax
    and $0xf, %eax                  /* PEBS_FMT */
    cmp $4, %eax
    jb .Lperf_intel_overflow_mask
    xor %eax, %eax
    cdq
    mov $0x3f2, %ecx                /* IA32_PEBS_DATA_CFG */
    wrmsr
.Lperf_intel_overflow_mask:
    xor %r14d, %r14d
    mov %r11d, %ecx                 /* general count, already capped at 32 */
    test %ecx, %ecx
    jz .Lperf_intel_fixed_mask
    cmp $32, %ecx
    jae .Lperf_intel_all_general
    mov $1, %rax
    shl %cl, %rax
    dec %rax
    jmp .Lperf_intel_general_done
.Lperf_intel_all_general:
    mov $0xffffffff, %eax
.Lperf_intel_general_done:
    mov %rax, %r14
.Lperf_intel_fixed_mask:
    mov %r9d, %ecx
    and $0x1f, %ecx
    jz .Lperf_intel_pebs_mask
    mov $1, %rax
    shl %cl, %rax
    dec %rax
    shl $32, %rax                   /* fixed-counter overflow bits */
    or %rax, %r14
.Lperf_intel_pebs_mask:
    test %r13d, %r13d
    jz .Lperf_intel_overflow_clear
    bts $62, %r14                   /* PEBS buffer overflow */
.Lperf_intel_overflow_clear:
    mov %r14, %rax
    mov %r14, %rdx
    shr $32, %rdx
    mov $0x390, %ecx                /* IA32_PERF_GLOBAL_OVF_CTRL */
    wrmsr
    jmp .Lperf_done

.Lperf_amd:
    mov $0x80000000, %eax
    cpuid
    mov %eax, %r14d                 /* maximum extended leaf */
    cmp $0x80000001, %eax
    jb .Lperf_done
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    mov %ecx, %r8d                  /* extended feature bits */
.Lperf_amd_counters:
    mov $4, %r9d                    /* legacy architectural count */
    mov $0xc0010000, %r10d          /* PerfEvtSel0 */
    mov $1, %r11d                   /* legacy control stride */
    test $0x800000, %r8d            /* PerfCtrExtCore */
    jz .Lperf_amd_global
    mov $6, %r9d
    mov $0xc0010200, %r10d          /* extended PerfEvtSel0 */
    mov $2, %r11d                   /* control/counter pairs */
.Lperf_amd_global:
    xor %r13d, %r13d                /* nonzero when PerfMonV2 globals exist */
    cmp $0x80000022, %r14d
    jb .Lperf_amd_loop_start
    mov $0x80000022, %eax
    xor %ecx, %ecx
    cpuid
    test $1, %eax                   /* PerfMonV2 */
    jz .Lperf_amd_loop_start
    mov $1, %r13d
    mov %ebx, %eax
    and $0xf, %eax                  /* NumCorePmcs when nonzero */
    jz .Lperf_amd_global_write
    mov %eax, %r9d
.Lperf_amd_global_write:
    xor %eax, %eax
    cdq
    mov $0xc0000301, %ecx           /* AMD PerfMonV2 global control */
    wrmsr
.Lperf_amd_loop_start:
    xor %r12d, %r12d
.Lperf_amd_event_loop:
    cmp %r9d, %r12d
    jae .Lperf_amd_status
    mov %r12d, %eax
    imul %r11d, %eax
    add %r10d, %eax
    mov %eax, %ecx
    xor %eax, %eax
    cdq
    wrmsr
    inc %r12d
    jmp .Lperf_amd_event_loop
.Lperf_amd_status:
    test %r13d, %r13d
    jz .Lperf_amd_ibs
    mov $0xc0000300, %ecx           /* AMD PerfMonV2 global status */
    rdmsr
    mov $0xc0000302, %ecx           /* write back exactly what is pending */
    wrmsr
.Lperf_amd_ibs:
    test $0x400, %r8d               /* CPUID.80000001H:ECX bit 10: IBS */
    jz .Lperf_done
    cmp $0x8000001b, %r14d
    jb .Lperf_done
    mov $0x8000001b, %eax
    xor %ecx, %ecx
    cpuid
    and $0xd, %eax                  /* FFV, OpSam and RdWrOpCnt */
    cmp $0xd, %eax
    jne .Lperf_done
    xor %eax, %eax
    cdq
    mov $0xc0011033, %ecx           /* IBS_OP_CTL */
    wrmsr
.Lperf_done:
    /* Intel Processor Trace is asynchronous execution-memory state of the
     * same ownership class as TRBE on aarch64: a trace enabled by the kernel
     * being replaced can write packet memory after the root transition, and
     * its dormant output/filter/trigger composition can become live again
     * when the entered kernel first publishes tracing.  CPUID.7.0:EBX bit 25
     * names the mechanism and leaf 14H names its optional register surfaces.
     * A zero control write both closes generation and erases the control composition;
     * when that is a disabling write the architecture serializes the other
     * processor-trace registers and causes accepted data packets to be written
     * to memory.  MFENCE makes those writes globally visible before ownership
     * of memory is transferred.  Output base/mask writes are conditional on
     * either memory-output scheme being enumerated, CR3 matching on its own
     * capability bit, address-range pairs on IP filtering and trigger
     * configuration registers on Processor Trace Trigger Tracing, each behind
     * the exact subleaf-one count, because an absent optional MSR encoding
     * must not become a new fault edge in the copied page.  STATUS is written
     * last so sticky error, stop, pending and byte-count evidence cannot
     * survive the erasure it reports. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r15d                 /* maximum basic leaf */
    cmp $0x756e6547, %ebx           /* "Genu" */
    jne .Lprocessor_trace_done
    cmp $0x49656e69, %edx           /* "ineI" */
    jne .Lprocessor_trace_done
    cmp $0x6c65746e, %ecx           /* "ntel" */
    jne .Lprocessor_trace_done
    cmp $7, %r15d
    jb .Lprocessor_trace_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x2000000, %ebx           /* CPUID.7.0:EBX bit 25: Intel PT */
    jz .Lprocessor_trace_done
    cmp $0x14, %r15d
    jb .Lprocessor_trace_done
    mov $0x14, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d                 /* maximum leaf-14 subleaf */
    mov %ebx, %r12d                 /* trace capability bits */
    mov %ecx, %r13d                 /* output capability bits */
    xor %eax, %eax
    cdq
    mov $0x570, %ecx                /* IA32_RTIT_CTL */
    wrmsr
    mfence                          /* accepted trace writes are globally visible */
    /* Subleaf one enumerates the two variable register banks once: its low
     * three bits count address-range pairs and bits 10:8 count trigger
     * configuration MSRs (each holding four trigger units).  Keep both counts
     * in callee-clobbered registers before the capability-dependent writes;
     * a machine without subleaf one has zero count in both banks. */
    xor %r15d, %r15d                /* capped address-range count */
    xor %r10d, %r10d                /* capped trigger-configuration count */
    cmp $1, %r14d
    jb .Lprocessor_trace_counts_done
    mov $0x14, %eax
    mov $1, %ecx
    cpuid
    mov %eax, %r11d                 /* leaf-14 subleaf-one counts */
    and $7, %eax                    /* configurable address-range count */
    cmp $4, %eax                    /* the architectural MSR bank has four pairs */
    jbe .Lprocessor_trace_range_count_done
    mov $4, %eax
.Lprocessor_trace_range_count_done:
    mov %eax, %r15d
    mov %r11d, %eax
    shr $8, %eax
    and $7, %eax                    /* trigger-configuration MSR count */
    cmp $8, %eax                    /* MSR 568H through 56FH is the named bank */
    jbe .Lprocessor_trace_trigger_count_done
    mov $8, %eax
.Lprocessor_trace_trigger_count_done:
    mov %eax, %r10d
.Lprocessor_trace_counts_done:
    xor %eax, %eax
    cdq
    test $1, %r12d                  /* CR3 filtering */
    jz .Lprocessor_trace_output
    mov $0x572, %ecx                /* IA32_RTIT_CR3_MATCH */
    wrmsr
.Lprocessor_trace_output:
    test $5, %r13d                  /* ToPA or single-range memory output */
    jz .Lprocessor_trace_filters
    mov $0x560, %ecx                /* IA32_RTIT_OUTPUT_BASE */
    wrmsr
    mov $0x7f, %eax                 /* forced-one low bits; writable cursor zero */
    inc %ecx                        /* IA32_RTIT_OUTPUT_MASK_PTRS */
    wrmsr
    xor %eax, %eax
.Lprocessor_trace_filters:
    test $4, %r12d                  /* IP filtering and TraceStop filtering */
    jz .Lprocessor_trace_triggers
    xor %r14d, %r14d
.Lprocessor_trace_filter_loop:
    cmp %r15d, %r14d
    jae .Lprocessor_trace_triggers
    mov %r14d, %eax
    shl $1, %eax
    add $0x580, %eax                /* IA32_RTIT_ADDR0_A + two per range */
    mov %eax, %ecx
    xor %eax, %eax
    cdq
    wrmsr                           /* range A */
    inc %ecx
    wrmsr                           /* range B */
    inc %r14d
    jmp .Lprocessor_trace_filter_loop
.Lprocessor_trace_triggers:
    test $0x200, %r12d              /* Processor Trace Trigger Tracing */
    jz .Lprocessor_trace_status
    xor %r14d, %r14d
.Lprocessor_trace_trigger_loop:
    cmp %r10d, %r14d
    jae .Lprocessor_trace_status
    mov %r14d, %eax
    add $0x568, %eax                /* IA32_RTIT_TRIGGER0_CFG + index */
    mov %eax, %ecx
    xor %eax, %eax
    cdq
    wrmsr
    inc %r14d
    jmp .Lprocessor_trace_trigger_loop
.Lprocessor_trace_status:
    xor %eax, %eax
    cdq
    mov $0x571, %ecx                /* IA32_RTIT_STATUS */
    wrmsr
.Lprocessor_trace_done:
    /* IA32_PAT is the replaced kernel's memory-type composition.  Its eight
     * entries decide what the memory-type indices in the entered kernel's
     * first page tables mean, so the trampoline cannot treat a nonzero table
     * as inert merely because the replacement root has not yet been written.
     * CPUID.1:EDX bit 16 is the mechanism's architectural existence test.
     * The reset table is WB, WT, UC-minus and UC in each half; exact equality
     * matters because even a rarely used high entry is dormant memory policy
     * which becomes live when a page uses its index.  MTRRs are deliberately
     * outside this write: their correct handoff is platform firmware policy,
     * not the operating-system composition PAT is. */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x10000, %edx             /* PAT */
    jz .Lpat_reset_done
    mov $0x00070406, %eax           /* entries 0...3: WB, WT, UC-, UC */
    mov %eax, %edx                  /* entries 4...7 are the same */
    mov $0x277, %ecx                /* IA32_PAT */
    wrmsr
.Lpat_reset_done:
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
    inc %r9d                        /* IBPB */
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
    cdq
    mov $0x49, %ecx                 /* IA32_PRED_CMD */
    wrmsr
.Lspeculation_selective_write:
    test %r10d, %r10d
    jz .Lspeculation_done
    mov $0x80, %eax                 /* SBPB: selective return/indirect barrier */
    cdq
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
    /* User-interrupt state is per-thread control and memory ownership, not
     * erased by the CR4 master enable cleared below.  UIRR is pending
     * delivery evidence; the handler and stack-adjust words are
     * receiving-thread entry composition; MISC carries the notification
     * vector and target-table size; the posted-interrupt descriptor and
     * target-table addresses are memory ownership used by hardware and
     * SENDUIPI.  UIF is architectural thread state distinct from
     * IA32_UINTR_MISC: bit 63 of that MSR is reserved, so none of the six
     * MSR writes can clear the flag.  CLUI is the direct live-state erase
     * and is defined only while CR4.UINTR is set, so open that bit
     * temporarily on an enumerated machine before clearing UIF.  Delivery
     * remains impossible at CPL0, ordinary interrupts are masked for
     * notification processing, and the common CR4 write below closes the
     * master control again.  The supervisor XSAVE component mask cleared
     * later only decides whether XSAVES moves this state; the architecture
     * explicitly permits direct RDMSR and WRMSR access to these MSRs even
     * when XSAVE is not configured to manage them.  CPUID.7.0:EDX bit 5 is
     * the mechanism's existence test.
     * Direct writes are exact here because the copied trampoline owns the
     * active logical processor rather than a saved XSAVE image.  Absent
     * machines contribute zero padding. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Luser_interrupt_file_reset_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x20, %edx                /* user interrupts */
    jz .Luser_interrupt_file_reset_done
    mov %cr4, %rax
    bts $25, %rax                   /* UINTR: temporary permission for CLUI */
    mov %rax, %cr4
    clui                            /* UIF zero before the master control closes */
    xor %eax, %eax
    cdq
    mov $0x985, %ecx                /* IA32_UINTR_RR */
    wrmsr
    inc %ecx                        /* IA32_UINTR_HANDLER */
    wrmsr
    inc %ecx                        /* IA32_UINTR_STACKADJUST */
    wrmsr
    inc %ecx                        /* IA32_UINTR_MISC */
    wrmsr
    inc %ecx                        /* IA32_UINTR_PD */
    wrmsr
    inc %ecx                        /* IA32_UINTR_TT */
    wrmsr
.Luser_interrupt_file_reset_done:
    /* User-wait, user-monitor and microcode side-channel policy is
     * operating-system power, latency and mitigation control rather than
     * thread context.  WAITPKG makes IA32_UMWAIT_CONTROL the replaced
     * kernel's C-state/time-bound policy; zero is the control-free handoff.
     * Where architectural capabilities enumerate the user-monitor or
     * side-channel microcode controls, IGN_UMONITOR is set because a
     * disarmed monitor is fail-closed, while every clear-polarity control
     * is clear: MON_UMON_MITG because that is the architectural default and
     * RNGDS_MITG_DIS, RTM_ALLOW, FB_CLEAR_DIS and GDS_MITG_DIS because the
     * entered kernel must start with the enumerated hardware mitigation active
     * and vulnerable-TSX development mode closed rather than the replaced
     * kernel's performance or development policy.  Every control is isolated
     * by its own enumeration: unsupported control bits are preserved exactly.
     * The GDS lock and every unrelated option bit are preserved exactly too.
     * PEXT/PDEP are x64.v3 baseline instructions, so the five monotonically
     * ordered clear-polarity enumeration bits are compressed and redeposited
     * directly as control bits zero, one, three, four and seven without a
     * branch for each surface. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Luser_wait_control_reset_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %edx, %r15d                 /* ARCH_CAPABILITIES enumeration evidence */
    mov %edx, %r13d                 /* leaf-seven side-channel enumeration */
    and $0x200, %r13d               /* EDX bit 9: SRBDS control */
    xor %eax, %eax                  /* common zero write data for this leaf's MSRs */
    cdq
    test $0x20, %ecx                /* WAITPKG */
    jz .Lumwait_control_reset_done
    mov $0xe1, %ecx                 /* IA32_UMWAIT_CONTROL */
    wrmsr
.Lumwait_control_reset_done:
    /* Resource monitoring and allocation association is per-logical-processor
     * ownership rather than thread context.  CPUID.07H:EBX bit 12 enumerates
     * the monitoring side and bit 15 the allocation side; either establishes
     * IA32_PQR_ASSOC.  Exact zero is the architectural reset handoff: the
     * default RMID and class of service, with no high-width residue.
     * Capacity masks, bandwidth controls and counter values are platform
     * composition/evidence outside this association register.  The write data
     * is already zero in both halves above; reusing it keeps the enumerate-
     * and-reset proof inside the assembly-time one-page bound. */
    test $0x90, %bh                 /* monitoring or allocation enumeration */
    jz .Lresource_control_association_reset_done
    mov $0xc8f, %ecx                /* IA32_PQR_ASSOC */
    wrmsr
.Lresource_control_association_reset_done:
    /* The monitoring event selector is the per-logical-processor query cursor
     * paired with the association: it decides which RMID and event a later
     * IA32_QM_CTR read reports.  Zero is the architectural reset selection.
     * The counter value itself is platform evidence and is deliberately not
     * erased.  EAX/EDX are still the common zero write data established above
     * because WRMSR does not modify them. */
    test $0x10, %bh                 /* resource monitoring enumeration */
    jz .Lresource_monitor_selection_reset_done
    dec %ecx
    dec %ecx                        /* IA32_QM_EVTSEL */
    wrmsr
.Lresource_monitor_selection_reset_done:
    mov %r13d, %r14d                /* independent leaf-seven SRBDS enumeration */
    test $0x20000000, %r15d         /* IA32_ARCH_CAPABILITIES exists */
    jz .Lmicrocode_control_enumeration_done
    mov $0x10a, %ecx                /* IA32_ARCH_CAPABILITIES */
    rdmsr
    mov %eax, %r15d                 /* complete architectural capabilities */
    and $0x62040000, %eax           /* capability-owned microcode controls */
    or %eax, %r14d                  /* leaf-seven and capability enumeration */
    /* RTM_ALLOW has no single architectural enumeration bit.  Its existence
     * conjunction is the TSX-control MSR, a TAA-susceptible machine
     * and the SRBDS control.  Compress those three inputs, test the exact
     * 1/0/1 pattern without a branch and deposit the result as synthetic
     * enumeration bit ten so the later ascending-order PEXT/PDEP transform
     * places it at control bit one. */
    or %r13d, %r15d                 /* leaf-seven SRBDS control bit nine */
    mov $0x380, %r10d               /* TSX_CTRL_MSR/TAA_NO/SRBDS_CTRL bits */
    pext %r10d, %r15d, %r11d        /* compressed in ascending bit order */
    xor $2, %r11d                   /* TAA_NO must be absent, not present */
    sub $7, %r11d                   /* exact conjunction is now zero */
    sbb %r11d, %r11d                /* zero when equal, minus one otherwise */
    inc %r11d                       /* exact conjunction is bit zero */
    shl $10, %r11d                  /* synthetic enumeration bit ten */
    or %r11d, %r14d
.Lmicrocode_control_enumeration_done:
    test %r14d, %r14d
    jz .Luser_wait_control_reset_done
    mov $0x123, %ecx                /* IA32_MCU_OPT_CTRL */
    rdmsr
    test $0x20000000, %r14d         /* IGN_UMONITOR is implemented */
    jz .Lignore_umonitor_done
    or $0x40, %eax                  /* disarmed is the fail-closed handoff */
.Lignore_umonitor_done:
    mov $0x42040600, %r10d          /* clear-polarity control enumeration bits */
    pext %r10d, %r14d, %r15d        /* compressed in ascending feature order */
    mov $0x9b, %r10d                /* control bits 0, 1, 3, 4 and 7 */
    pdep %r10d, %r15d, %r15d        /* exactly the implemented clear mask */
    andn %eax, %r15d, %eax          /* clear those controls; lock/options preserved */
    wrmsr
.Luser_wait_control_reset_done:
    /* Hardware duty cycling is replaced-kernel power and scheduling control,
     * not thread context.  CPUID.06H:EAX bit 13 is the complete architectural
     * test for its three MSRs.  The package control is ownership that can force
     * logical processors into HDC idle, so zero restores the architecturally
     * disabled handoff.  IA32_PM_CTL1 is the entering processor's participation
     * control and has the architectural default value one; restoring that exact
     * value erases a stopped kernel's per-processor block without inventing a
     * new power policy. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lhwp_request_reset_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d                 /* power-management feature evidence */
    test $0x2000, %r14d             /* HDC base registers */
    jz .Lhardware_duty_cycle_reset_done
    xor %eax, %eax
    cdq
    mov $0xdb0, %ecx                /* IA32_PKG_HDC_CTL: disabled */
    wrmsr
    mov $1, %eax
    inc %ecx                        /* IA32_PM_CTL1: HDC allowed */
    wrmsr
.Lhardware_duty_cycle_reset_done:
    /* IA32_HWP_REQUEST is the logical processor's live hardware P-state
     * policy and the sole register of supervisor XSAVE component 16.  CPUID
     * leaf six bit seven is the architectural existence test for the direct
     * MSR independent of whether the replaced kernel configured XSAVE to
     * manage that component.  0x8000ff01 is the architecture's initial
     * component value: minimum one, maximum 0xff, autonomous desired
     * performance zero and balanced energy/performance preference 0x80.
     * Unsupported optional fields ignore their corresponding writes, so this
     * exact architectural value is safe on every HWP base machine.  Fast
     * writes are posted and the fast enable itself is write-once until reset,
     * so when the fast-access capability exists and its write-once enable is
     * active the copied page first drains any replaced-kernel write already
     * in transit, writes the initial request and drains its own posted write
     * before entry. */
    test $0x80, %r14d               /* HWP base registers */
    jz .Lhwp_request_reset_done
    /* IA32_HWP_CTL bit zero reverses the meaning of the thread request's
     * package-control bit.  It is persistent routing ownership rather than
     * part of either request file: neutral requests still compose differently
     * under a surviving reversed polarity once the entered kernel publishes
     * its own hints.  CPUID leaf six bit 22 enumerates the control.  The MSR
     * faults while HWP is disabled, but in that case its content is already
     * the reset state: IA32_PM_ENABLE.HWP_ENABLE is write-once until hardware
     * reset, so software cannot previously have opened access to the control.
     * Clear the live control before replacing either request file. */
    test $0x400000, %r14d           /* HWP_CTL */
    jz .Lhwp_control_reset_done
    mov $0x770, %ecx                /* IA32_PM_ENABLE */
    rdmsr
    test $1, %eax                   /* HWP_ENABLE */
    jz .Lhwp_control_reset_done
    xor %eax, %eax
    cdq
    mov $0x776, %ecx                /* IA32_HWP_CTL: reset package polarity */
    wrmsr
.Lhwp_control_reset_done:
    xor %r13d, %r13d                /* fast access is not active */
    test $0x40000, %r14d            /* FAST_IA32_HWP_REQUEST support */
    jz .Lhwp_request_write
    mov $0x657, %ecx                /* FAST_UNCORE_MSRS_CTL */
    rdmsr
    and $1, %eax                    /* write-once fast-access enable */
    mov %eax, %r13d
    jz .Lhwp_request_write
    mov $0x65e, %ecx                /* FAST_UNCORE_MSRS_STATUS */
.Lhwp_request_inherited_write_drain:
    rdmsr
    test $1, %eax                   /* IA32_HWP_REQUEST write in transit */
    jnz .Lhwp_request_inherited_write_drain
.Lhwp_request_write:
    /* Close notification ownership before replacing the request that can
     * generate the underlying feedback events.  HWP notifications ride the
     * thermal LVT, so even a masked interrupt is a live vector composition
     * until both architectural enable bits are zero. */
    test $0x100, %r14d              /* HWP_INTERRUPT */
    jz .Lhwp_interrupt_reset_done
    xor %eax, %eax
    cdq
    mov $0x773, %ecx                /* IA32_HWP_INTERRUPT */
    wrmsr
.Lhwp_interrupt_reset_done:
    /* The package request is the shared half of the same hint composition.
     * Its structure is the thread request's minus package-control
     * and valid bits, so the same autonomous full-range request is
     * Tarwin's control-free package handoff.  Replace it before the thread
     * request: when IA32_HWP_CTL reverses package-control polarity, a clear
     * thread control bit selects this package file. */
    test $0x800, %r14d              /* HWP_REQUEST_PKG */
    jz .Lhwp_package_request_reset_done
    mov $0x8000ff01, %eax
    xor %edx, %edx
    mov $0x772, %ecx                /* IA32_HWP_REQUEST_PKG */
    wrmsr
.Lhwp_package_request_reset_done:
    mov $0x8000ff01, %eax           /* architectural initial HWP request */
    xor %edx, %edx
    mov $0x774, %ecx                /* IA32_HWP_REQUEST */
    wrmsr
    test %r13d, %r13d
    jz .Lhwp_feedback_reset
    mov $0x65e, %ecx                /* FAST_UNCORE_MSRS_STATUS */
.Lhwp_request_write_drain:
    rdmsr
    test $1, %eax
    jnz .Lhwp_request_write_drain
.Lhwp_feedback_reset:
    /* HWP feedback is the software notification handshake for the request
     * ownership just replaced, not durable evidence of a hardware fault.
     * Guaranteed/highest-performance changes, minimum excursions and PECI
     * entry/exit all refer to hints published by the kernel being replaced;
     * the architecture requires software to write zero to clear each RWC0
     * bit so a later condition can set it and issue a new notification.
     * Reserved bits are zero in the architectural word, so one exact-zero
     * write clears every current and future feedback bit without choosing a
     * policy.  IA32_THERM_STATUS retains the underlying hardware evidence. */
    xor %eax, %eax
    cdq
    mov $0x777, %ecx                /* IA32_HWP_STATUS */
    wrmsr
.Lhwp_request_reset_done:
    /* IA32_ENERGY_PERF_BIAS is a separate per-logical-processor power and
     * latency policy register.  HWP request neutralisation does not cover it:
     * machines without HWP use it as their energy/performance preference, and
     * machines with HWP can still carry the stopped kernel's dormant bias in
     * the MSR.  CPUID.06H:ECX bit 3 enumerates the architectural mechanism.
     * Zero is the architectural reset handoff rather than a newly chosen power
     * policy; the entered kernel publishes a nonzero bias only from its own
     * power composition. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lenergy_performance_bias_reset_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $8, %ecx                   /* energy/performance bias */
    jz .Lenergy_performance_bias_reset_done
    xor %eax, %eax
    cdq
    mov $0x1b0, %ecx                /* IA32_ENERGY_PERF_BIAS */
    wrmsr
.Lenergy_performance_bias_reset_done:
    /* Software clock modulation is direct power and scheduling ownership of
     * this logical processor: the enable and duty-cycle bits can keep the
     * replacement machine throttled before its power composition has run.
     * CPUID.1:EDX bit 22 is the architectural enumeration of the onboard
     * thermal-control and software clock-modulation MSR facility.  Zero is
     * the disabled handoff; thermal status is evidence rather than control. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $1, %eax
    jb .Lclock_modulation_reset_done
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x400000, %edx            /* thermal-control and clock-modulation MSRs */
    jz .Lclock_modulation_reset_done
    xor %eax, %eax
    cdq
    mov $0x19a, %ecx                /* IA32_CLOCK_MODULATION: modulation disabled */
    wrmsr
.Lclock_modulation_reset_done:
    /* Thermal interrupt generation is live interrupt ownership independent
     * of the device/power quiesce: while any enable bit survives, thermal
     * events of the replacement machine are still delivered through the
     * thermal LVT before the entered kernel owns either the generation
     * control or the vector.  CPUID.06H:EAX bit 0 enumerates the digital
     * thermal sensor facility behind IA32_THERM_INTERRUPT; bit 6 enumerates
     * package thermal management behind IA32_PACKAGE_THERM_INTERRUPT.  Zero
     * is the architectural reset handoff in both registers: no temperature
     * transition or threshold crossing generates an interrupt.  Thermal
     * status registers are machine evidence rather than control and are
     * deliberately not written. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lthermal_interrupt_reset_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $1, %eax                   /* digital thermal sensor facility */
    jz .Lthermal_interrupt_core_done
    xor %eax, %eax
    cdq
    mov $0x1b2, %ecx                /* IA32_THERM_INTERRUPT: generation disabled */
    wrmsr
.Lthermal_interrupt_core_done:
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $0x40, %eax                /* package thermal management */
    jz .Lthermal_interrupt_reset_done
    xor %eax, %eax
    cdq
    mov $0x1b3, %ecx                /* IA32_PACKAGE_THERM_INTERRUPT: generation disabled */
    wrmsr
.Lthermal_interrupt_reset_done:
    /* Machine-check reporting is execution-control composition, not passive
     * error evidence.  CR4.MCE is the master delivery control left live by
     * the common CR4 reset below, IA32_MCG_CTL and the per-bank MCi_CTL words
     * select which error sources report at all, MCi_CTL2 owns corrected-error
     * interrupt delivery beside firmware threshold composition and
     * IA32_MCG_EXT_CTL owns local-machine-check routing.
     * Close the master control before erasing the bank policy.  The bank count
     * is implementation width: Tarwin's x64 machine-check configuration admits
     * only one through thirty-two banks because the legacy MSR layout can name
     * exactly that many.  An impossible width stops the machine rather than
     * entering after a partial sweep.  Status, address and miscellaneous banks
     * are deliberately not erased: they are hardware error evidence the entered
     * kernel must consume, while the control words below are the replaced
     * kernel's reporting and interrupt composition.  Absent architectural
     * mechanisms contribute zero padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $1, %eax
    jb .Lmachine_check_reset_done
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    mov %edx, %r15d                 /* MCE/MCA feature evidence */
    test $0x80, %r15d               /* MCE: CR4 master control exists */
    jz .Lmachine_check_reset_done
    mov %cr4, %rax
    btr $6, %rax                    /* close delivery before erasing bank policy */
    mov %rax, %cr4
    test $0x4000, %r15d             /* MCA: machine-check bank architecture */
    jz .Lmachine_check_reset_done
    mov $0x179, %ecx                /* IA32_MCG_CAP */
    rdmsr
    mov %eax, %r14d                 /* machine-check capabilities */
    and $0xff, %eax                 /* implementation bank count */
    test %eax, %eax
    jz tarwin_soft_reboot_trampoline_halt
    cmp $32, %eax
    ja tarwin_soft_reboot_trampoline_halt
    mov %eax, %r13d                 /* implemented machine-check banks */
    test $0x100, %r14d              /* MCG_CTL exists */
    jz .Lmachine_check_global_reset_done
    xor %eax, %eax
    cdq
    inc %ecx
    inc %ecx                        /* IA32_MCG_CTL */
    wrmsr
.Lmachine_check_global_reset_done:
    xor %r12d, %r12d
.Lmachine_check_bank_control_reset:
    cmp %r13d, %r12d
    jae .Lmachine_check_bank_controls_reset_done
    mov %r12d, %ecx
    shl $2, %ecx
    add $0x400, %ecx                /* IA32_MCi_CTL */
    xor %eax, %eax
    cdq
    wrmsr
    inc %r12d
    jmp .Lmachine_check_bank_control_reset
.Lmachine_check_bank_controls_reset_done:
    test $0x400, %r14d              /* corrected machine-check interrupt */
    jz .Lmachine_check_ctl2_reset_done
    xor %r12d, %r12d
.Lmachine_check_ctl2_reset:
    cmp %r13d, %r12d
    jae .Lmachine_check_ctl2_reset_done
    mov %r12d, %ecx
    add $0x280, %ecx                /* IA32_MCi_CTL2 */
    rdmsr
    and $0xbfffffff, %eax           /* CMCI enable clear; firmware threshold preserved */
    wrmsr
    inc %r12d
    jmp .Lmachine_check_ctl2_reset
.Lmachine_check_ctl2_reset_done:
    /* Local machine-check routing is Intel's separate persistent enable.
     * It can be touched only when the capability exists and firmware has
     * both locked IA32_FEATURE_CONTROL and allowed LMCE.  If that access
     * contract is absent the routing enable cannot have been published by
     * Tarwin's machine-check composition, so skipping it is fail-closed
     * rather than a hole in the proof. */
    test $0x8000000, %r14d          /* LMCE capability */
    jz .Lmachine_check_reset_done
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0x756e6547, %ebx           /* "Genu" */
    jne .Lmachine_check_reset_done
    cmp $0x49656e69, %edx           /* "ineI" */
    jne .Lmachine_check_reset_done
    cmp $0x6c65746e, %ecx           /* "ntel" */
    jne .Lmachine_check_reset_done
    mov $0x3a, %ecx                 /* IA32_FEATURE_CONTROL */
    rdmsr
    and $0x100001, %eax             /* locked with LMCE allowed */
    cmp $0x100001, %eax
    jne .Lmachine_check_reset_done
    xor %eax, %eax
    cdq
    mov $0x4d0, %ecx                /* IA32_MCG_EXT_CTL */
    wrmsr
.Lmachine_check_reset_done:
    mov %cr4, %rax
    /* FRED (32), LAM_SUP (28), LASS (27), UINTR (25), PKS (24), CET (23),
     * PKE (22), SMAP (21), SMEP (20), KL (19), PCIDE (17), FSGSBASE (16),
     * SMXE (14), VMXE (13), UMIP (11), PCE (8) and PGE (7) off.  The
     * protection, pointer-masking, counter-access, Key Locker, user-interrupt,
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
    /* The low-half mask below is negative as a 32-bit immediate, so its
     * architectural sign extension preserves every CR4 bit above 32.  With
     * FRED already clear it is exactly the seventeen individual control
     * closures named above: bits 28, 27, 25, 24, 23, 22, 21, 20, 19, 17, 16,
     * 14, 13, 11, 8 and 7 clear, and every other low bit preserved.  The
     * following OR sets TSD (2), OSFXSR (9), OSXMMEXCPT (10) and OSXSAVE
     * (18), exactly as the architectural boot baseline requires. */
    and $0xffffffffe404967f, %rax
    or $0x40604, %rax
    mov %rax, %cr4
    /* AMD SVM's VM_HSAVE_PA is host-state ownership separate from EFER.SVME.
     * Closing SVME makes VMRUN unavailable but leaves the physical page every
     * later VMRUN would use; cold-start activation in the entered kernel
     * correctly treats a nonzero pointer as pre-existing ownership evidence
     * and refuses to overwrite it.  CPUID.80000001H:ECX bit 2 is the
     * architectural existence test.  Zero is the unowned handoff, and writing
     * it after SVME has closed is exactly the order cold-start activation
     * itself uses in reverse.  CPUID cannot disturb rdi, rsi or ebp here, and
     * rbx has not yet become the copied-page base register. */
    mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb .Lsvm_host_state_reset_done
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    test $4, %ecx                 /* CPUID.80000001H:ECX bit 2: SVM */
    jz .Lsvm_host_state_reset_done
    xor %eax, %eax
    cdq
    mov $0xc0010117, %ecx           /* VM_HSAVE_PA */
    wrmsr
.Lsvm_host_state_reset_done:
    mov %cr4, %rax
    /* CR0.WP is likewise the replaced kernel's enforcement of read-only
     * kernel memory.  CR0.CD and CR0.NW are its cache-control state, while
     * CR0.EM and CR0.TS are its x87/vector availability and lazy-save
     * controls.  Clear them only after CR4.CET has been cleared: CET
     * architecturally requires WP, so clearing WP first could make the CR0
     * write fault.  If cache disable or not-write-through is set, write back
     * and invalidate the caches before opening memory again: data the old
     * kernel last wrote may otherwise remain only in a cache mode the
     * handoff is ending.  The flush is conditional so the ordinary already-
     * neutral path does not pay a machine-wide cache invalidation for
     * residue that was never present.  Clearing TS first also makes the
     * XSETBV below valid even when the replaced kernel used the lazy-vector
     * fault.  With user execution stopped and interrupts masked, the few
     * instructions before the entered kernel reinstalls WP perform no memory
     * write. */
    mov %cr0, %rax
    test $0x60000000, %rax          /* CD or NW */
    jz .Lcache_control_flush_done
    wbinvd
.Lcache_control_flush_done:
    btr $30, %rax                   /* CD */
    btr $29, %rax                   /* NW */
    btr $16, %rax                   /* WP */
    btr $3, %rax                    /* TS */
    btr $2, %rax                    /* EM */
    mov %rax, %cr0
    /* x87, SSE, AVX, wide-vector, protection-key and tile data are live
     * thread-state residue of the same ownership class as the integer
     * registers erased below.  Resetting XCR0 alone only decides which
     * components later XSAVE frames can move; it does not initialize the
     * register file.  FNINIT is the exact architectural x87 reset: control
     * word 0x37f, status word zero, every data-register tag empty and the
     * exception instruction/data pointers erased.  MXCSR's reset word is
     * 0x1f80: exceptions masked, round-to-nearest, no sticky flags or
     * flush/denormal modes.  Both writes are mandatory in the admitted
     * x64 baseline now that CR0.EM/TS are clear and OSFXSR is open. */
    fninit
    /* FNINIT tags the x87 file empty but deliberately leaves its eight
     * physical 80-bit data registers unchanged.  Fill that file with zeros
     * while every slot is empty and TOP is zero, then initialize control,
     * status, tags and pointers again.  The second FNINIT does not reintroduce
     * data: the architecture preserves the register contents it has just
     * made zero, so the x87/MMX storage lane cannot be recovered through a
     * later XSAVE image of the entered machine. */
.rept 8
    fldz
.endr
    fninit
    ldmxcsr .Lx64_mxcsr_reset_value(%rip)
    /* SSE is in the architectural baseline.  Legacy PXOR writes only the
     * low 128-bit lane and does not depend on AVX or XCR0 component 2. */
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    pxor %xmm\n, %xmm\n
.endr
    /* Temporarily open every user XSAVE component the machine itself
     * enumerates.  Opening the mask makes the complete architectural lane
     * visible without inventing model-specific component state; XSETBV does
     * not initialize that state, so the zero-image XRSTOR below initializes
     * every implemented component before XCR0 is narrowed again.  CPUID leaf
     * 0d is the only architectural source of the valid user-component mask. */
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb .Lvector_lane_erased
    mov $0xd, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r13d                 /* valid user XCR0 components */
    mov %edx, %r10d
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    mov %eax, %r12d                 /* extended-state mechanism evidence */
    /* IA32_XFD can make even component initialization fault while the old
     * thread's lazy AMX policy survives.  Clear it before touching component
     * state; the same zero write below remains the observable control reset. */
    test $0x10, %r12d               /* XFD */
    jz .Lvector_xfd_open
    xor %eax, %eax
    cdq
    mov $0x1c4, %ecx                /* IA32_XFD */
    wrmsr
.Lvector_xfd_open:
    mov %r13d, %eax
    mov %r10d, %edx
    xor %ecx, %ecx
    xsetbv
    /* XRSTOR's initialization rule erases every open nonlegacy user component
     * whose image bit is clear: with the zero header below, that is the whole
     * architectural lane file outside x87/SSE.  Components zero and one are
     * deliberately absent from the requested mask.  Their state was already
     * erased exactly above, and standard-form XRSTOR still consumes MXCSR from
     * the legacy image when SSE is requested even while a clear XSTATE_BV bit
     * initializes the XMM registers.  No nonlegacy component payload is
     * consumed, so the fixed 64-byte header is sufficient even though
     * implementations give the remaining components different offsets and
     * sizes. */
    lea tarwin_soft_reboot_x64_xsave_header(%rip), %r8
    sub $512, %r8                   /* aligned standard-format image base */
    mov %r13d, %eax
    and $0xfffffffc, %eax           /* x87/SSE are already exact baseline state */
    mov %r10d, %edx
    xrstor64 (%r8)
    /* ENQCMD's PASID is live per-thread process-address-space identity rather
     * than frame-layout control.  The supervisor XSAVE component decides how
     * context operations preserve it, while direct access to IA32_PASID is
     * part of the ENQCMD mechanism itself.  Zero is the architectural initial
     * component state: no PASID is valid until the entered kernel publishes
     * one for a thread it owns. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lpasid_state_erased
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x20000000, %ecx          /* ENQCMD */
    jz .Lpasid_state_erased
    xor %eax, %eax
    cdq
    mov $0xd93, %ecx                /* IA32_PASID */
    wrmsr
.Lpasid_state_erased:
    /* MPX's supervisor bounds configuration is privileged memory-naming
     * control outside the user XSAVE lane file.  Require both the instruction
     * mechanism and the complete BNDREGS/BNDCSR component pair so a partly
     * implemented machine never receives a write to a surface it does not
     * architecturally have.  Zero disables the mechanism, requests no
     * preservation and names no supervisor bounds directory. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lmpx_supervisor_state_erased
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x4000, %ebx              /* MPX */
    jz .Lmpx_supervisor_state_erased
    mov %r13d, %eax
    and $0x18, %eax                 /* BNDREGS and BNDCSR user components */
    cmp $0x18, %eax
    jne .Lmpx_supervisor_state_erased
    xor %eax, %eax
    cdq
    mov $0xd90, %ecx                /* IA32_BNDCFGS */
    wrmsr
.Lmpx_supervisor_state_erased:
    /* XCR0 is the component mask every XSAVE/XRESTORE layout depends on.
     * After the live lane itself has been erased, reset the mask to the
     * architectural handoff's x87-only state: the entered kernel's section
     * 6.7 composition is what opens OSXSAVE and then SSE, AVX, AVX-512,
     * protection-key, CET-user, AMX or later components after proving its
     * machine and policy.  OSXSAVE is therefore closed again after the
     * control write rather than inherited as already-open residue. */
    mov $1, %eax
    cdq
    xor %ecx, %ecx
    xsetbv
    jmp .Lvector_control_reset
.Lvector_lane_erased:
    /* A machine with no extended-state enumeration has no architectural
     * XCR0 to reset; the mandatory x87/SSE lane above is still exact. */
    nop
.Lvector_control_reset:
    /* IA32_XSS is the supervisor half of the same frame-layout control.
     * Resetting XCR0 does not reset it: CET supervisor state and later
     * supervisor components selected there still decide what XSAVES and
     * XRSTORS move once the entered kernel composes vector state.  Where
     * XSAVES exists (CPUID.0D.1:EAX bit 3), write the mask exactly zero
     * before closing OSXSAVE.  Zero is always a legal component mask, unlike
     * a positive poison or model-specific steady state; a machine without
     * XSAVES has no observable register to clear. */
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb .Lextended_state_done
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    mov %eax, %r12d                 /* extended-state mechanism evidence */
    test $8, %eax                   /* XSAVES/XRSTORS */
    jz .Lsupervisor_xsave_done
    xor %eax, %eax
    cdq
    mov $0xda0, %ecx                /* IA32_XSS */
    wrmsr
.Lsupervisor_xsave_done:
    /* IA32_XFD is the per-thread lazy-component control of the same state
     * family.  Whatever policy the stopped thread had cannot be the entered
     * kernel's initial machine state: tarboot's reset handoff has no fault
     * armed, and the entered kernel publishes the lazy AMX bit itself for
     * each incoming user thread.  IA32_XFD_ERR is the independent sticky
     * answer naming the component whose first use already faulted; resetting
     * the control mask does not erase that evidence, so both words return to
     * zero here rather than making the entered kernel's first device-not-
     * available dispatch consume a fault owned by the machine being replaced.
     * CPUID.0D.1:EAX bit 4 names both registers; zero is again always a
     * legal mask or evidence word. */
    test $0x10, %r12d               /* XFD */
    jz .Lextended_state_done
    xor %eax, %eax
    cdq
    mov $0x1c4, %ecx                /* IA32_XFD */
    wrmsr
    inc %ecx                        /* IA32_XFD_ERR */
    wrmsr
.Lextended_state_done:
    mov %cr4, %rax
    btr $18, %rax                   /* OSXSAVE: not part of the entry baseline */
    mov %rax, %cr4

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
    /* IA32_PKRS is dormant rather than active while CR4.PKS is clear, but
     * dormant access policy is still the replaced kernel's composition: it
     * becomes live again when the entered kernel enables supervisor keys.
     * Where PKS exists, reset every key's access/disable pair before that
     * composition rather than carrying restrictions or permissions across.
     * CPUID.7.0:ECX bit 31 is the register's architectural existence test.
     * This is independent of CET: a machine with protection keys and no CET
     * has exactly the same dormant-policy residue. */
    test $0x80000000, %r8d          /* PKS */
    jz .Lpks_reset_done
    xor %eax, %eax
    cdq
    mov $0x6e1, %ecx                /* IA32_PKRS */
    wrmsr
.Lpks_reset_done:
    mov %r8d, %ecx                  /* WRMSR consumed ecx as the MSR selector */
    test $0x100080, %ecx            /* CET_IBT (20) or CET_SS (7) */
    jz 6f
    xor %eax, %eax
    cdq
    mov $0x6a0, %ecx                /* IA32_U_CET */
    wrmsr
    add $2, %ecx                    /* IA32_S_CET */
    wrmsr
6:  test $0x80, %r8d                /* CET_SS */
    jz 7f
    xor %eax, %eax
    cdq
    mov $0x6a4, %ecx                /* IA32_PL0_SSP / IA32_FRED_SSP0 */
    wrmsr
    inc %ecx                        /* IA32_PL1_SSP */
    wrmsr
    inc %ecx                        /* IA32_PL2_SSP */
    wrmsr
    inc %ecx                        /* IA32_PL3_SSP */
    wrmsr
    inc %ecx                        /* IA32_INTERRUPT_SSP_TABLE_ADDR */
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
    cdq
    mov $0x1cc, %ecx                /* IA32_FRED_RSP0 */
    wrmsr
    inc %ecx                        /* IA32_FRED_RSP1 */
    wrmsr
    inc %ecx                        /* IA32_FRED_RSP2 */
    wrmsr
    inc %ecx                        /* IA32_FRED_RSP3 */
    wrmsr
    inc %ecx                        /* IA32_FRED_STKLVLS */
    wrmsr
    add $4, %ecx                    /* IA32_FRED_CONFIG */
    wrmsr
    /* FRED's level-one-to-three shadow-stack pointers are meaningful only
     * on a machine that also has shadow stacks; without CET_SS they cannot
     * become active residue, and on such a machine they need not be
     * architecturally implemented. */
    test $0x80, %r8d                /* CET_SS */
    jz 5f
    mov $0x1d1, %ecx                /* IA32_FRED_SSP1 */
    wrmsr
    inc %ecx                        /* IA32_FRED_SSP2 */
    wrmsr
    inc %ecx                        /* IA32_FRED_SSP3 */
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
    cdq
    mov $0x6e0, %ecx                /* IA32_TSC_DEADLINE */
    wrmsr
4:
    /* IA32_TSC_ADJUST is machine-visible time base residue rather than a
     * device the step-3 quiesce owns: the value is added to every TSC read
     * on this logical processor, so the entered kernel would otherwise
     * inherit the replaced kernel's offset until its own time composition
     * discovered it.  CPUID.7.0:EBX bit 1 names the MSR; zero is the
     * architectural reset handoff.  rbx is still free before its copied-page
     * role below, so CPUID may clobber it here. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Ltsc_adjust_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $2, %ebx                   /* TSC_ADJUST */
    jz .Ltsc_adjust_done
    xor %eax, %eax
    cdq
    mov $0x3b, %ecx                 /* IA32_TSC_ADJUST */
    wrmsr
.Ltsc_adjust_done:
    /* IA32_TSC_AUX is the machine's auxiliary value returned with RDTSCP
     * or RDPID.  It is not a per-CPU memory base, but it is the same kind of
     * identity composition: the replaced kernel's numbering or session value
     * must not answer for the entered kernel before that kernel publishes
     * its own.  CPUID.7.0:ECX bit 22 names RDPID and CPUID.80000001H:EDX
     * bit 27 names RDTSCP; either mechanism makes the MSR observable.  Zero
     * is the architectural reset handoff. */
    xor %r12d, %r12d                /* nonzero when either consumer exists */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Ltsc_aux_extended
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x400000, %ecx            /* RDPID */
    jz .Ltsc_aux_extended
    mov $1, %r12d
.Ltsc_aux_extended:
    mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb .Ltsc_aux_test
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    test $0x8000000, %edx           /* RDTSCP */
    jz .Ltsc_aux_test
    mov $1, %r12d
.Ltsc_aux_test:
    test %r12d, %r12d
    jz .Ltsc_aux_done
    xor %eax, %eax
    cdq
    mov $0xc0000103, %ecx           /* IA32_TSC_AUX */
    wrmsr
.Ltsc_aux_done:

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
.balign 4
.Lx64_mxcsr_reset_value:
    .long 0x1f80
/* A zero XSAVE header used by the user-component XRSTOR above.  Its
 * XSTATE_BV and XCOMP_BV words are both zero; the first makes every requested
 * component initialize architecturally, and the second keeps the image in
 * standard rather than compacted form.  The label is 64-byte aligned so
 * subtracting the fixed 512-byte legacy region yields the required aligned
 * image base. */
.balign 64
tarwin_soft_reboot_x64_xsave_header:
    .zero 64
.globl tarwin_soft_reboot_trampoline_end
tarwin_soft_reboot_trampoline_end:
/* The copy target is one architectural page.  This zero fill is outside the
 * copied range but makes the assembler prove the contract: its count becomes
 * negative and the build fails if the copied path ever exceeds the page whose
 * successor holds the boot information block. */
.space 4096 - (tarwin_soft_reboot_trampoline_end - tarwin_soft_reboot_trampoline), 0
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
 * half, where execution with CR4.LASS armed is defined.  RFLAGS' persistent
 * control bits are part of the same ownership boundary: IF is the
 * processor's interrupt-acceptance mask, DF string-direction control, IOPL
 * and NT legacy privilege/task composition and AC the supervisor user-copy
 * aperture.  TF is pre-handoff debug execution state: if it were set, the
 * helper's first instruction would trap before any clear could execute, so
 * debug quiesce rather than this boundary owns it; RF is architecturally
 * transient.  Load the architectural control-neutral image (the always-one
 * bit and every modifiable control clear) through POPFQ here.  The image is
 * immutable upper-half bytes of this same entry object and RSP is used only as the
 * pop cursor, so the helper neither needs nor writes the kernel stack; the
 * copied trampoline erases that cursor with the other integer registers.
 * Arithmetic flags become zero in the image but remain outside the ownership
 * proof because they are transient results rather than machine control.
 *
 * CR8 is the second half of the processor's interrupt-acceptance control:
 * where RFLAGS.IF is the mask, the task-priority register decides which
 * interrupt priorities can deliver at all once that mask opens.  It is a
 * control register of long mode, not memory-mapped local-APIC device state
 * of the step-3 quiesce, so the exact boot boundary applies to it here: the
 * architectural reset value zero passes every priority, and any nonzero
 * inherited priority would keep suppressing deliveries inside the entered
 * kernel's own interrupt composition.  The write belongs with the RFLAGS
 * image before the LASS clear: nothing after it can re-arm the register
 * because no interrupt handler, user execution or old-kernel code runs
 * there, and the copied page itself is exactly occupied, so this word is
 * helper-owned.  The zeroing XOR rewrites only the transient arithmetic
 * flags, never the persistent control bits the image just established.
 *
 * With interrupts already masked at their controllers, every other processor
 * held and user execution stopped, clearing LASS here exposes no low-half
 * access to user code: the next control-register write is followed only by
 * the indirect branch to the trampoline's padded low-half entry, whose first
 * action is the complete neutralization above.  The helper must not return,
 * use lower-half memory or take an interrupt between the clear and the
 * branch.  Clearing an unsupported but necessarily clear bit is not a
 * reserved-bit write. */
.balign 16
.globl tarwin_soft_reboot_x64_enter
.type tarwin_soft_reboot_x64_enter,@function
tarwin_soft_reboot_x64_enter:
    endbr64
    cli
    lea tarwin_soft_reboot_x64_flags(%rip), %rsp
    popfq                           /* exactly the architectural control-neutral image */
    /* CR8 is the interrupt-priority acceptance mask, control state of the
     * same processor boundary as the RFLAGS image above.  Long mode makes
     * the register architectural; zero is the reset state that passes every
     * priority, inert here because IF is clear and the copied page installs
     * the null interrupt table before any event could deliver. */
    xor %eax, %eax
    mov %rax, %cr8
    mov %cr4, %rax
    btr $27, %rax
    mov %rax, %cr4
    jmp *%rcx
.size tarwin_soft_reboot_x64_enter, . - tarwin_soft_reboot_x64_enter

.balign 8
tarwin_soft_reboot_x64_flags:
    .quad 2                         /* always-one bit; arithmetic/control flags clear */
