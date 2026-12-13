/*
 * Soft-reboot probe, x64: entry and machine primitives of the old and the
 * new kernel.  The old kernel (PROBE_OLD) is entered by QEMU through PVH in
 * 32-bit protected mode and establishes long mode with an identity map of
 * the low 4 GiB, entering five-level paging where the machine implements
 * LA57 so the trampoline's reverse mode transition is exercised; the new
 * kernel is entered by the reserved trampoline in
 * long mode and records the state it was entered in before it changes
 * anything.  COM1 and the debug-exit device are the harness's reporting
 * path.
 */
#ifdef PROBE_OLD
.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

.section .text.boot,"ax",@progbits
.code32
.globl _start
_start:
    cli
    cld
    movl %ebx, %esi               /* the PVH start information */
    lgdt probe_gdtr
    movl $probe_l4, %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x20, %eax               /* PAE */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x100, %eax              /* LME */
    wrmsr
    movl %cr0, %eax
    orl $0x80010001, %eax         /* PE, WP and PG */
    movl %eax, %cr0
    ljmp $8, $long_entry
.code64
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    /* Where the machine implements LA57, run the old kernel in five-level
     * paging.  The trampoline being probed owes the next kernel tarboot's
     * four-level entry contract even from that state, so the probe must not
     * exercise only the already-four-level path.  The mode transition itself
     * is the architectural inverse: compatibility mode, paging off, LA57 on,
     * a five-level root, paging on and a far return to 64-bit code. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb probe_machine_ready
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x10000, %ecx           /* CPUID.7.0:ECX bit 16: LA57 */
    jz probe_machine_ready
    ljmp *probe_far32(%rip)

probe_machine_ready:
    /* Where the processor implements each supervisor, segment-control,
     * pointer-masking or translation-caching control this low-half probe can
     * arm, make it the old kernel's inherited machine state so the
     * probe proves the trampoline cleared it rather than merely finding a
     * machine that never had it. LASS is necessarily absent here: arming it
     * in low-half execution would fault the next fetch, which is why the
     * production jump has an upper-half helper. CR0.WP is already set as the
     * architecture requires before CET. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 1f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %cr4, %rax
    test $0x80, %ebx              /* CPUID.7.0:EBX bit 7: SMEP */
    jz 2f
    or $0x100000, %rax            /* SMEP */
2:  test $0x100000, %ebx          /* CPUID.7.0:EBX bit 20: SMAP */
    jz 3f
    or $0x200000, %rax            /* SMAP */
3:  test $0x4, %ecx               /* CPUID.7.0:ECX bit 2: UMIP */
    jz 4f
    or $0x800, %rax               /* UMIP */
4:  test $0x8, %ecx               /* CPUID.7.0:ECX bit 3: PKU */
    jz 5f
    or $0x400000, %rax            /* PKE */
5:  test $0x80, %ecx              /* CPUID.7.0:ECX bit 7: CET_SS */
    jz 6f
    or $0x800000, %rax            /* CET */
6:  test $0x80000000, %ecx        /* CPUID.7.0:ECX bit 31: PKS */
    jz 7f
    or $0x1000000, %rax           /* PKS */
    /* Dormant supervisor-key policy is positive residue where the register
     * exists.  Its master PKS bit is already armed above; IA32_PKRS itself
     * accepts every per-key access/disable pair independently of whether the
     * few scalar instructions before the jump use keyed memory. */
    test $0x80000000, %ecx          /* CPUID.7.0:ECX bit 31: PKS */
    jz 71f
    mov %eax, %r13d                 /* keep the CR4 controls being assembled */
    mov %ecx, %r12d                 /* keep the leaf-7 feature word */
    mov $0x55555555, %eax           /* alternate access-disable/write-disable pairs */
    xor %edx, %edx
    mov $0x6e1, %ecx                /* IA32_PKRS */
    wrmsr
    mov %r13d, %eax
    mov %r12d, %ecx
71:
7:  test $1, %ebx                 /* CPUID.7.0:EBX bit 0: FSGSBASE */
    jz 8f
    or $0x10000, %rax             /* FSGSBASE */
8:  test $0x4000000, %ecx         /* CPUID.7.0:ECX bit 26: LAM */
    jz 9f
    or $0x10000000, %rax          /* LAM_SUP */
9:  test $0x200, %ebx             /* CPUID.7.0:EBX bit 9: PCID */
    jz 12f
    or $0x20000, %rax             /* PCIDE */
12: mov %rax, %cr4
    /* The CR4 master bits alone would not prove control-register-file
     * neutrality. CET's policy words and shadow-stack pointers, and FRED's
     * event shadow-stack pointers, survive independently until explicitly
     * programmed. Use an inert LEG_IW-only CET policy and canonical aligned
     * pointers: enough residue to observe, without making the short jump to
     * the trampoline depend on a valid shadow-stack composition. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 1f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %ecx, %r12d
    /* CR3's low PCID and high user-LAM mode are control residue in the same
     * register as the root address. Arm each only under its master feature;
     * low identity addresses are unaffected, while the entered kernel's root
     * sample proves the replacement write carried neither control forward. */
    mov %cr4, %rax
    test $0x20000, %eax             /* PCIDE was armed above when PCID exists */
    jz 13f
    mov %cr3, %rax
    or $1, %rax                     /* a nonzero process-context identifier */
    mov %rax, %cr3
13: test $0x4000000, %r12d          /* LAM */
    jz 14f
    mov %cr3, %rax
    bts $61, %rax                   /* LAM_U57 */
    mov %rax, %cr3
14: test $0x100000, %ecx            /* CET_IBT */
    jz 10f
    mov $8, %eax                    /* CET_LEG_IW_EN without enforcement */
    xor %edx, %edx
    mov $0x6a0, %ecx
    wrmsr
    mov $0x6a2, %ecx
    wrmsr
10: test $0x80, %r12d               /* CET_SS */
    jz 11f
    mov $0x1000, %eax
    xor %edx, %edx
    mov $0x6a4, %ecx
    wrmsr
    mov $0x6a5, %ecx
    wrmsr
    mov $0x6a6, %ecx
    wrmsr
    mov $0x6a7, %ecx
    wrmsr
    mov $0x6a8, %ecx
    wrmsr
11:
    /* FRED is in leaf 7 subleaf 1 rather than the control leaf above. Where
     * implemented, arm the old kernel's event-delivery mode as positive
     * residue; the copied trampoline must return the entered kernel to the
     * architectural choice of its own FRED or IDT machinery. */
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test %eax, %eax               /* subleaf 1 exists only when the count is nonzero */
    jz 1f
    mov $7, %eax
    mov $1, %ecx
    cpuid
    test $0x20000, %eax           /* CPUID.7.1:EAX bit 17: FRED */
    jz 1f
    mov %cr4, %rax
    bts $32, %rax                 /* FRED */
    mov %rax, %cr4
    mov $0x1000, %eax
    xor %edx, %edx
    mov $0x1cc, %ecx                /* IA32_FRED_RSP0 */
    wrmsr
    mov $0x1cd, %ecx                /* IA32_FRED_RSP1 */
    wrmsr
    mov $0x1ce, %ecx                /* IA32_FRED_RSP2 */
    wrmsr
    mov $0x1cf, %ecx                /* IA32_FRED_RSP3 */
    wrmsr
    mov $1, %eax                    /* a nonzero but valid exception stack level */
    mov $0x1d0, %ecx                /* IA32_FRED_STKLVLS */
    wrmsr
    mov $0x1000, %eax
    mov $0x1d4, %ecx                /* IA32_FRED_CONFIG */
    wrmsr
    test $0x80, %r12d               /* CET_SS: the FRED SSP bank exists with it */
    jz 15f
    mov $0x1d1, %ecx                /* IA32_FRED_SSP1 */
    wrmsr
    mov $0x1d2, %ecx                /* IA32_FRED_SSP2 */
    wrmsr
    mov $0x1d3, %ecx                /* IA32_FRED_SSP3 */
    wrmsr
15:
1:  mov %rsi, probe_evidence_words(%rip)
    lea probe_stack_top(%rip), %rsp
    xor %ebp, %ebp
    call probe_main
0:  hlt
    jmp 0b

/* Enter five-level paging from the probe's initial four-level long mode.
 * The whole kernel is below 4 GiB, so the memory far pointers used by both
 * halves are 32-bit architectural values.  The five-level root reuses the
 * existing level-four table as its first child; translation therefore does
 * not change while the mode does. */
.code32
probe_la57_compatibility:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movl %cr0, %eax
    andl $0x7fffffff, %eax        /* paging off */
    movl %eax, %cr0
    movl %cr4, %eax
    orl $0x1000, %eax             /* LA57 */
    movl %eax, %cr4
    movl $probe_l5, %eax
    movl %eax, %cr3
    movl %cr0, %eax
    orl $0x80000000, %eax         /* paging on */
    movl %eax, %cr0
    ljmp *probe_far64

.code64
probe_la57_64:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    jmp probe_machine_ready
#else
.section .text.boot,"ax",@progbits
.code64
.globl _start
_start:
    mov %rdi, probe_evidence_words(%rip)
    /* Integer-register hygiene at the first entered instruction. RIP-
     * relative stores disturb none of the sampled registers. rax is recorded
     * for evidence but excluded from neutrality as the branch register. */
    mov %rbx, probe_evidence_words + 56(%rip)
    mov %rcx, probe_evidence_words + 64(%rip)
    mov %rdx, probe_evidence_words + 72(%rip)
    mov %rsi, probe_evidence_words + 80(%rip)
    mov %rbp, probe_evidence_words + 88(%rip)
    mov %rsp, probe_evidence_words + 96(%rip)
    mov %r8, probe_evidence_words + 104(%rip)
    mov %r9, probe_evidence_words + 112(%rip)
    mov %r10, probe_evidence_words + 120(%rip)
    mov %r11, probe_evidence_words + 128(%rip)
    mov %r12, probe_evidence_words + 136(%rip)
    mov %r13, probe_evidence_words + 144(%rip)
    mov %r14, probe_evidence_words + 152(%rip)
    mov %r15, probe_evidence_words + 160(%rip)
    mov %rax, probe_evidence_words + 168(%rip)
    /* Hardware-debug residue at the same instruction.  DR6 is not sampled:
     * it is transient status rather than enable/address state and its
     * architectural reset value contains set bits. */
    mov %dr0, %rax
    mov %rax, probe_evidence_words + 176(%rip)
    mov %dr1, %rax
    mov %rax, probe_evidence_words + 184(%rip)
    mov %dr2, %rax
    mov %rax, probe_evidence_words + 192(%rip)
    mov %dr3, %rax
    mov %rax, probe_evidence_words + 200(%rip)
    mov %dr7, %rax
    mov %rax, probe_evidence_words + 208(%rip)
    /* CR2 is the architectural linear-address evidence of the most recent
     * page fault.  The next fault overwrites it, but before that it can name
     * memory and fault composition owned by the machine being replaced. */
    mov %cr2, %rax
    mov %rax, probe_evidence_words + 1248(%rip)
    /* CR8 is the interrupt-priority acceptance mask at the same first
     * instruction.  It is a control register rather than local-APIC device
     * state, so its zero is the boot boundary independent of how the
     * interrupt controllers were quiesced. */
    mov %cr8, %rax
    mov %rax, probe_evidence_words + 1256(%rip)
    /* IDTR at the same first instruction.  sidt's packed ten-byte form is
     * expanded into independent base and limit evidence words before any
     * descriptor-table composition of this kernel.  The evidence page itself
     * is the scratch because rsp is deliberately zero at this point. */
    sidt probe_evidence_words + 352(%rip)
    mov probe_evidence_words + 352(%rip), %rax
    mov probe_evidence_words + 360(%rip), %rdx
    mov %rax, %rcx
    and $0xffff, %ecx               /* the packed limit */
    shr $16, %rax                   /* base bytes 0...5 */
    shl $48, %rdx                   /* base bytes 6 and 7 */
    or %rdx, %rax
    mov %rax, probe_evidence_words + 352(%rip)
    mov %rcx, probe_evidence_words + 360(%rip)
    /* GDTR and the system-entry/segment-base MSRs at the same instruction.
     * sgdt has the same packed ten-byte form as sidt; MSRs are expanded to
     * independent evidence words before this kernel installs table or entry
     * composition. */
    sgdt probe_evidence_words + 368(%rip)
    mov probe_evidence_words + 368(%rip), %rax
    mov probe_evidence_words + 376(%rip), %rdx
    mov %rax, %rcx
    and $0xffff, %ecx
    shr $16, %rax
    shl $48, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 368(%rip)
    mov %rcx, probe_evidence_words + 376(%rip)
    mov $0xc0000100, %ecx           /* IA32_FS_BASE */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 384(%rip)
    mov $0xc0000101, %ecx           /* IA32_GS_BASE */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 392(%rip)
    mov $0xc0000102, %ecx           /* IA32_KERNEL_GS_BASE */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 400(%rip)
    mov $0xc0000081, %ecx           /* IA32_STAR */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 408(%rip)
    mov $0xc0000082, %ecx           /* IA32_LSTAR */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 416(%rip)
    mov $0xc0000084, %ecx           /* IA32_SFMASK */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 432(%rip)
    /* Compatibility SYSCALL and SYSENTER evidence is vendor-exact rather
     * than one unconditional bank.  CSTAR is execution control only in the
     * AMD compatibility-SYSCALL composition; SYSENTER reaches long-mode
     * user execution only in Intel's composition.  Words for the surface
     * absent from the executing vendor stay zero padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0x68747541, %ebx           /* "Auth" */
    jne .Lprobe_user_entry_try_intel
    cmp $0x69746e65, %edx           /* "enti" */
    jne .Lprobe_user_entry_sampled
    cmp $0x444d4163, %ecx           /* "cAMD" */
    jne .Lprobe_user_entry_sampled
    mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb .Lprobe_user_entry_sampled
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    test $0x800, %edx               /* extended SYSCALL/SYSRET */
    jz .Lprobe_user_entry_sampled
    mov $0xc0000083, %ecx           /* IA32_CSTAR */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 424(%rip)
    jmp .Lprobe_user_entry_sampled
.Lprobe_user_entry_try_intel:
    cmp $0x756e6547, %ebx           /* "Genu" */
    jne .Lprobe_user_entry_sampled
    cmp $0x49656e69, %edx           /* "ineI" */
    jne .Lprobe_user_entry_sampled
    cmp $0x6c65746e, %ecx           /* "ntel" */
    jne .Lprobe_user_entry_sampled
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x800, %edx               /* SEP */
    jz .Lprobe_user_entry_sampled
    mov $0x174, %ecx                /* IA32_SYSENTER_CS */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 488(%rip)
    mov $0x175, %ecx                /* IA32_SYSENTER_ESP */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 496(%rip)
    mov $0x176, %ecx                /* IA32_SYSENTER_EIP */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 504(%rip)
.Lprobe_user_entry_sampled:
    /* VM_HSAVE_PA is AMD SVM's persistent host-state ownership word.  It is
     * readable before SVME is republished by the entered kernel, exactly as
     * cold-start activation proves it unowned; absent SVM leaves the evidence
     * page's zero padding. */
    mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb .Lprobe_svm_host_state_sampled
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    test $4, %ecx                   /* CPUID.80000001H:ECX bit 2: SVM */
    jz .Lprobe_svm_host_state_sampled
    mov $0xc0010117, %ecx           /* VM_HSAVE_PA */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 816(%rip)  /* 102: VM_HSAVE_PA */
.Lprobe_svm_host_state_sampled:
    /* IA32_TSC_ADJUST is machine-visible time-base residue.  Where the
     * mechanism is absent the evidence page's zero padding is the exact
     * absent-feature representation. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_tsc_adjust_sampled
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $2, %ebx                   /* TSC_ADJUST */
    jz .Lprobe_tsc_adjust_sampled
    mov $0x3b, %ecx                 /* IA32_TSC_ADJUST */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 512(%rip)
.Lprobe_tsc_adjust_sampled:
    /* IA32_TSC_AUX is processor-identity composition returned through
     * RDTSCP or RDPID.  Absence of both consumers has the same zero-padding
     * representation. */
    xor %r12d, %r12d
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_tsc_aux_extended
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x400000, %ecx            /* RDPID */
    jz .Lprobe_tsc_aux_extended
    mov $1, %r12d
.Lprobe_tsc_aux_extended:
    mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb .Lprobe_tsc_aux_test
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    test $0x8000000, %edx           /* RDTSCP */
    jz .Lprobe_tsc_aux_test
    mov $1, %r12d
.Lprobe_tsc_aux_test:
    test %r12d, %r12d
    jz .Lprobe_tsc_aux_sampled
    mov $0xc0000103, %ecx           /* IA32_TSC_AUX */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 520(%rip)
.Lprobe_tsc_aux_sampled:
    /* IA32_PAT at the same first instruction.  The evidence word is separate
     * from the sample because zero is both the absent-feature padding and a
     * possible malformed register value; CPUID leaf 1 is architectural on
     * every x64 processor. */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x10000, %edx             /* PAT */
    jz .Lprobe_pat_sampled
    mov $1, %eax
    mov %rax, probe_evidence_words + 528(%rip)
    mov $0x277, %ecx                /* IA32_PAT */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 536(%rip)
.Lprobe_pat_sampled:
    /* Performance-monitor and statistical-profiling residue at the same
     * first instruction. The words are fixed-width vendor evidence: an absent
     * vendor or mechanism leaves zero padding, while the mask is the entered
     * kernel's CPUID-derived implemented-counter/PEBS subset rather than a
     * sample trusted from the old kernel. Event selectors are OR-reduced in
     * machine-count order so one residue bit anywhere in the implemented
     * bank is visible without a machine-width evidence array. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %ebx, %r12d
    mov %edx, %r13d
    mov %ecx, %r14d
    mov %eax, %r15d
    cmp $0x756e6547, %r12d          /* Intel */
    jne .Lprobe_perf_try_amd
    cmp $0x49656e69, %r13d
    jne .Lprobe_perf_done
    cmp $0x6c65746e, %r14d
    je .Lprobe_perf_intel
    jmp .Lprobe_perf_done
.Lprobe_perf_try_amd:
    cmp $0x68747541, %r12d          /* AMD */
    jne .Lprobe_perf_done
    cmp $0x69746e65, %r13d
    jne .Lprobe_perf_done
    cmp $0x444d4163, %r14d
    je .Lprobe_perf_amd
    jmp .Lprobe_perf_done

.Lprobe_perf_intel:
    cmp $0xa, %r15d
    jb .Lprobe_perf_done
    mov $0xa, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r8d                  /* leaf A EAX */
    mov %edx, %r9d                  /* leaf A EDX */
    mov %ecx, %r10d                 /* fixed-counter bitmap */
    and $0xff, %eax
    cmp $2, %eax
    jb .Lprobe_perf_done
    mov $0x38f, %ecx                /* IA32_PERF_GLOBAL_CTRL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 552(%rip)
    mov $0x38e, %ecx                /* IA32_PERF_GLOBAL_STATUS */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 560(%rip)
    mov %r9d, %eax
    and $0x1f, %eax
    or %r10d, %eax
    jz .Lprobe_perf_intel_fixed_done
    mov $0x38d, %ecx                /* IA32_FIXED_CTR_CTRL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 544(%rip)
.Lprobe_perf_intel_fixed_done:
    mov %r8d, %r11d
    shr $8, %r11d
    and $0xff, %r11d                /* general count */
    cmp $32, %r11d
    jbe .Lprobe_perf_intel_count_done
    mov $32, %r11d
.Lprobe_perf_intel_count_done:
    xor %r12d, %r12d                /* index */
    xor %r13d, %r13d                /* OR of event selectors */
.Lprobe_perf_intel_event_loop:
    cmp %r11d, %r12d
    jae .Lprobe_perf_intel_events_done
    mov $0x186, %ecx
    add %r12d, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r13
    inc %r12d
    jmp .Lprobe_perf_intel_event_loop
.Lprobe_perf_intel_events_done:
    mov %r13, probe_evidence_words + 576(%rip)
    /* The overflow mask is the implemented general and fixed bits, plus the
     * PEBS buffer bit only where the architectural debug-store composition
     * exists. */
    xor %r14d, %r14d
    mov %r11d, %ecx
    test %ecx, %ecx
    jz .Lprobe_perf_intel_fixed_mask
    cmp $32, %ecx
    jae .Lprobe_perf_intel_all_general
    mov $1, %rax
    shl %cl, %rax
    dec %rax
    jmp .Lprobe_perf_intel_general_done
.Lprobe_perf_intel_all_general:
    mov $0xffffffff, %eax
.Lprobe_perf_intel_general_done:
    mov %rax, %r14
.Lprobe_perf_intel_fixed_mask:
    mov %r9d, %ecx
    and $0x1f, %ecx
    jz .Lprobe_perf_intel_pebs
    mov $1, %rax
    shl %cl, %rax
    dec %rax
    shl $32, %rax
    or %rax, %r14
.Lprobe_perf_intel_pebs:
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x200000, %edx            /* DS */
    jz .Lprobe_perf_intel_mask_done
    test $4, %ecx                   /* DTES64 */
    jz .Lprobe_perf_intel_mask_done
    test $0x8000, %ecx              /* PDCM */
    jz .Lprobe_perf_intel_mask_done
    mov $0x1a0, %ecx                /* IA32_MISC_ENABLE */
    rdmsr
    test $0x1000, %eax              /* PEBS unavailable */
    jnz .Lprobe_perf_intel_mask_done
    bts $62, %r14
    mov $0x3f1, %ecx                /* IA32_PEBS_ENABLE */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 584(%rip)
    mov $0x600, %ecx                /* IA32_DS_AREA */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 600(%rip)
    mov $0x345, %ecx                /* IA32_PERF_CAPABILITIES */
    rdmsr
    shr $8, %eax
    and $0xf, %eax
    cmp $4, %eax
    jb .Lprobe_perf_intel_mask_done
    mov $0x3f2, %ecx                /* IA32_PEBS_DATA_CFG */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 592(%rip)
.Lprobe_perf_intel_mask_done:
    mov %r14, probe_evidence_words + 568(%rip)
    jmp .Lprobe_perf_done

.Lprobe_perf_amd:
    mov $0x80000000, %eax
    cpuid
    mov %eax, %r15d
    cmp $0x80000001, %eax
    jb .Lprobe_perf_done
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    mov %ecx, %r8d
.Lprobe_perf_amd_counters:
    mov $4, %r9d
    mov $0xc0010000, %r10d
    mov $1, %r11d
    test $0x800000, %r8d            /* PerfCtrExtCore */
    jz .Lprobe_perf_amd_global
    mov $6, %r9d
    mov $0xc0010200, %r10d
    mov $2, %r11d
.Lprobe_perf_amd_global:
    xor %r13d, %r13d                /* PerfMonV2 exists */
    cmp $0x80000022, %r15d
    jb .Lprobe_perf_amd_loop_start
    mov $0x80000022, %eax
    xor %ecx, %ecx
    cpuid
    test $1, %eax
    jz .Lprobe_perf_amd_loop_start
    mov $1, %r13d
    mov %ebx, %eax
    and $0xf, %eax
    jz .Lprobe_perf_amd_global_sample
    mov %eax, %r9d
.Lprobe_perf_amd_global_sample:
    mov $0xc0000301, %ecx           /* global control */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 552(%rip)
    mov $0xc0000300, %ecx           /* global status */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 560(%rip)
    mov %r9d, %ecx
    cmp $64, %ecx
    jae .Lprobe_perf_amd_all_mask
    mov $1, %rax
    shl %cl, %rax
    dec %rax
    jmp .Lprobe_perf_amd_mask_done
.Lprobe_perf_amd_all_mask:
    mov $-1, %rax
.Lprobe_perf_amd_mask_done:
    mov %rax, probe_evidence_words + 568(%rip)
.Lprobe_perf_amd_loop_start:
    xor %r12d, %r12d
    xor %r14d, %r14d                /* OR of event selectors */
.Lprobe_perf_amd_event_loop:
    cmp %r9d, %r12d
    jae .Lprobe_perf_amd_events_done
    mov %r12d, %eax
    imul %r11d, %eax
    add %r10d, %eax
    mov %eax, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r14
    inc %r12d
    jmp .Lprobe_perf_amd_event_loop
.Lprobe_perf_amd_events_done:
    mov %r14, probe_evidence_words + 576(%rip)
.Lprobe_perf_amd_ibs:
    test $0x400, %r8d               /* IBS */
    jz .Lprobe_perf_done
    cmp $0x8000001b, %r15d
    jb .Lprobe_perf_done
    mov $0x8000001b, %eax
    xor %ecx, %ecx
    cpuid
    and $0xd, %eax                  /* FFV, OpSam and RdWrOpCnt */
    cmp $0xd, %eax
    jne .Lprobe_perf_done
    mov $0xc0011033, %ecx           /* IBS_OP_CTL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 608(%rip)
.Lprobe_perf_done:
    /* Branch-trace and architectural last-branch-record residue at the same
     * first instruction. IA32_DEBUGCTL is sampled where the executing vendor
     * is GenuineIntel or where architectural bus-lock detection proves the
     * register exists; other machines leave zero padding. IA32_DS_AREA is
     * sampled independently of PEBS because CPUID.1:EDX bit 21 is the debug
     * store architecture's own existence evidence and BTS can use it without
     * statistical profiling. Architectural LBR words are Intel-only feature
     * evidence: the record banks are OR-reduced in entry order so one nonzero
     * source, destination or metadata word anywhere in the implemented bank
     * is fixed-width proof without a machine-width evidence array. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r15d                 /* maximum basic leaf */
    mov %ebx, %r12d
    mov %edx, %r13d
    mov %ecx, %r14d
    xor %r11d, %r11d                /* nonzero when IA32_DEBUGCTL exists */
    cmp $0x756e6547, %r12d          /* Intel */
    jne .Lprobe_branch_debugctl_feature
    cmp $0x49656e69, %r13d
    jne .Lprobe_branch_debugctl_feature
    cmp $0x6c65746e, %r14d
    jne .Lprobe_branch_debugctl_feature
    mov $1, %r11d
    jmp .Lprobe_branch_debugctl_sample
.Lprobe_branch_debugctl_feature:
    cmp $7, %r15d
    jb .Lprobe_branch_debugctl_sample
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x1000000, %ecx           /* bus-lock detection */
    jz .Lprobe_branch_debugctl_sample
    mov $1, %r11d
.Lprobe_branch_debugctl_sample:
    test %r11d, %r11d
    jz .Lprobe_branch_debug_store
    mov $0x1d9, %ecx                /* IA32_DEBUGCTL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 672(%rip)
.Lprobe_branch_debug_store:
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x200000, %edx            /* debug-store architecture */
    jz .Lprobe_branch_arch_lbr
    mov $0x600, %ecx                /* IA32_DS_AREA */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 600(%rip)
.Lprobe_branch_arch_lbr:
    cmp $0x756e6547, %r12d          /* architectural LBR is Intel evidence */
    jne .Lprobe_branch_done
    cmp $0x49656e69, %r13d
    jne .Lprobe_branch_done
    cmp $0x6c65746e, %r14d
    jne .Lprobe_branch_done
    cmp $7, %r15d
    jb .Lprobe_branch_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x80000, %edx             /* ARCH_LBRS */
    jz .Lprobe_branch_done
    cmp $0x1c, %r15d
    jb .Lprobe_branch_done
    mov $0x14ce, %ecx               /* IA32_LBR_CTL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 680(%rip)
    mov $0x14cf, %ecx               /* IA32_LBR_DEPTH */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 688(%rip)
    mov %eax, %r11d                 /* active depth for the read loop */
    cmp $32, %r11d                  /* the named architectural MSR bank has 32 entries */
    jbe .Lprobe_branch_depth_capped
    mov $32, %r11d
.Lprobe_branch_depth_capped:
    mov $0x1c, %eax
    xor %ecx, %ecx
    cpuid
    and $0xff, %eax                 /* supported-depth bitmap */
    jz .Lprobe_branch_records
    bsr %eax, %r9d
    inc %r9d
    shl $3, %r9d                    /* maximum DEPTH is 8 * (n + 1) */
    mov %r9d, %eax
    mov %rax, probe_evidence_words + 696(%rip)
.Lprobe_branch_records:
    xor %r14d, %r14d                /* entry index */
    xor %r10d, %r10d                /* OR of FROM/TO/INFO records */
.Lprobe_branch_record_loop:
    cmp %r11d, %r14d
    jae .Lprobe_branch_records_done
    mov %r14d, %eax
    add $0x1500, %eax               /* IA32_LBR_x_FROM_IP */
    mov %eax, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r10
    mov %r14d, %eax
    add $0x1600, %eax               /* IA32_LBR_x_TO_IP */
    mov %eax, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r10
    mov %r14d, %eax
    add $0x1200, %eax               /* IA32_LBR_x_INFO */
    mov %eax, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r10
    inc %r14d
    jmp .Lprobe_branch_record_loop
.Lprobe_branch_records_done:
    mov %r10, probe_evidence_words + 704(%rip)
    xor %r10d, %r10d
    mov $0x1dd, %ecx                /* IA32_LER_FROM_IP */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r10
    mov $0x1de, %ecx                /* IA32_LER_TO_IP */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r10
    mov $0x1e0, %ecx                /* IA32_LER_INFO */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r10
    mov %r10, probe_evidence_words + 712(%rip)
.Lprobe_branch_done:
    /* Intel Processor Trace residue at the same first instruction. The
     * mechanism is Intel-only CPUID.7.0:EBX bit 25; absent mechanisms and
     * absent optional surfaces leave the zero padding already in the evidence
     * page. Address pairs and trigger configuration registers are OR-reduced
     * in ascending machine order so one surviving composition word anywhere
     * in either implemented bank is fixed-width evidence. All CPUID use is
     * safe here because integer-register residue was recorded before
     * control-state sampling began. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r15d                 /* maximum basic leaf */
    cmp $0x756e6547, %ebx           /* Intel */
    jne .Lprobe_pt_done
    cmp $0x49656e69, %edx
    jne .Lprobe_pt_done
    cmp $0x6c65746e, %ecx
    jne .Lprobe_pt_done
    cmp $7, %r15d
    jb .Lprobe_pt_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x2000000, %ebx           /* Intel Processor Trace */
    jz .Lprobe_pt_done
    cmp $0x14, %r15d
    jb .Lprobe_pt_done
    mov $0x14, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d                 /* maximum leaf-14 subleaf */
    mov %ebx, %r12d                 /* trace capabilities */
    mov %ecx, %r13d                 /* output capabilities */
    xor %r15d, %r15d                /* capped address-range count */
    xor %r9d, %r9d                  /* capped trigger-configuration count */
    cmp $1, %r14d
    jb .Lprobe_pt_counts_done
    mov $0x14, %eax
    mov $1, %ecx
    cpuid
    mov %eax, %r11d                 /* subleaf-one count evidence */
    and $7, %eax
    cmp $4, %eax
    jbe .Lprobe_pt_range_count_done
    mov $4, %eax
.Lprobe_pt_range_count_done:
    mov %eax, %r15d
    mov %r11d, %eax
    shr $8, %eax
    and $7, %eax
    cmp $8, %eax
    jbe .Lprobe_pt_trigger_count_done
    mov $8, %eax
.Lprobe_pt_trigger_count_done:
    mov %eax, %r9d
.Lprobe_pt_counts_done:
    mov $0x570, %ecx                /* IA32_RTIT_CTL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 616(%rip)
    mov $0x571, %ecx                /* IA32_RTIT_STATUS */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 624(%rip)
    test $5, %r13d                  /* ToPA or single-range output */
    jz .Lprobe_pt_cr3
    mov $0x560, %ecx                /* IA32_RTIT_OUTPUT_BASE */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 632(%rip)
    mov $0x561, %ecx                /* IA32_RTIT_OUTPUT_MASK_PTRS */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 640(%rip)
.Lprobe_pt_cr3:
    test $1, %r12d                  /* CR3 filtering */
    jz .Lprobe_pt_filters
    mov $0x572, %ecx                /* IA32_RTIT_CR3_MATCH */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 648(%rip)
.Lprobe_pt_filters:
    test $4, %r12d                  /* IP filtering */
    jz .Lprobe_pt_triggers
    xor %r14d, %r14d
    xor %r10d, %r10d
.Lprobe_pt_filter_loop:
    cmp %r15d, %r14d
    jae .Lprobe_pt_filters_done
    mov %r14d, %eax
    shl $1, %eax
    add $0x580, %eax
    mov %eax, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r10
    inc %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r10
    inc %r14d
    jmp .Lprobe_pt_filter_loop
.Lprobe_pt_filters_done:
    mov %r10, probe_evidence_words + 656(%rip)
.Lprobe_pt_triggers:
    test $0x200, %r12d              /* Processor Trace Trigger Tracing */
    jz .Lprobe_pt_done
    xor %r14d, %r14d
    xor %r10d, %r10d
.Lprobe_pt_trigger_loop:
    cmp %r9d, %r14d
    jae .Lprobe_pt_triggers_done
    mov %r14d, %eax
    add $0x568, %eax                /* IA32_RTIT_TRIGGER0_CFG + index */
    mov %eax, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r10
    inc %r14d
    jmp .Lprobe_pt_trigger_loop
.Lprobe_pt_triggers_done:
    mov %r10, probe_evidence_words + 664(%rip)
.Lprobe_pt_done:
    mov %cr0, %rax
    mov %rax, probe_evidence_words + 8(%rip)
    mov %cr3, %rax
    mov %rax, probe_evidence_words + 16(%rip)
    mov %cr4, %rax
    mov %rax, probe_evidence_words + 24(%rip)
    mov $0xc0000080, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 32(%rip)
    /* CET and FRED control/event-stack/pointer residue at the same instruction. The
     * feature tests are execution-side observations of the machine, not
     * values trusted from the old kernel; words for an absent feature stay
     * zero. Integer-register evidence has already been recorded, so CPUID
     * and RDMSR may clobber their working registers. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_msr_sampled
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %ecx, %r12d
    /* IA32_PKRS at the same first instruction, zero-padded where supervisor
     * protection keys do not exist. Dormant nonzero pairs would become live
     * policy when this kernel enabled PKS, so they are entry evidence rather
     * than mere register contents. Sample before the conditional MSR banks:
     * FRED's subleaf absence must not erase evidence of PKS ownership. */
    test $0x80000000, %r12d           /* PKS */
    jz .Lprobe_pkrs_sampled
    mov $0x6e1, %ecx                  /* IA32_PKRS */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 480(%rip)
.Lprobe_pkrs_sampled:
    mov %r12d, %ecx
    test $0x100080, %ecx            /* CET_IBT or CET_SS */
    jz .Lprobe_common_cet_sampled
    mov $0x6a0, %ecx                /* IA32_U_CET */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 216(%rip)
    mov $0x6a2, %ecx                /* IA32_S_CET */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 224(%rip)
.Lprobe_common_cet_sampled:
    test $0x80, %r12d               /* CET_SS */
    jz .Lprobe_ssp_sampled
    mov $0x6a4, %ecx                /* IA32_PL0_SSP / IA32_FRED_SSP0 */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 232(%rip)
    mov $0x6a5, %ecx                /* IA32_PL1_SSP */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 240(%rip)
    mov $0x6a6, %ecx                /* IA32_PL2_SSP */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 248(%rip)
    mov $0x6a7, %ecx                /* IA32_PL3_SSP */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 256(%rip)
    mov $0x6a8, %ecx                /* IA32_INTERRUPT_SSP_TABLE_ADDR */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 264(%rip)
.Lprobe_ssp_sampled:
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test %eax, %eax
    jz .Lprobe_msr_sampled
    mov $7, %eax
    mov $1, %ecx
    cpuid
    test $0x20000, %eax             /* FRED */
    jz .Lprobe_msr_sampled
    mov $0x1cc, %ecx                /* IA32_FRED_RSP0 */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 272(%rip)
    mov $0x1cd, %ecx                /* IA32_FRED_RSP1 */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 280(%rip)
    mov $0x1ce, %ecx                /* IA32_FRED_RSP2 */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 288(%rip)
    mov $0x1cf, %ecx                /* IA32_FRED_RSP3 */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 296(%rip)
    mov $0x1d0, %ecx                /* IA32_FRED_STKLVLS */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 304(%rip)
    test $0x80, %r12d               /* CET_SS gates the FRED SSP bank */
    jz .Lprobe_fred_config
    mov $0x1d1, %ecx                /* IA32_FRED_SSP1 */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 312(%rip)
    mov $0x1d2, %ecx                /* IA32_FRED_SSP2 */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 320(%rip)
    mov $0x1d3, %ecx                /* IA32_FRED_SSP3 */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 328(%rip)
.Lprobe_fred_config:
    mov $0x1d4, %ecx                /* IA32_FRED_CONFIG */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 336(%rip)
.Lprobe_msr_sampled:
    /* The TSC-deadline countdown is the one machine-visible control word of
     * the replaced kernel's timer; leaf 1 is architectural on every x64
     * processor, and an absent mode leaves the zero padding as the proof. */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x1000000, %ecx           /* TSC-Deadline */
    jz .Lprobe_deadline_sampled
    mov $0x6e0, %ecx                /* IA32_TSC_DEADLINE */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 344(%rip)
.Lprobe_deadline_sampled:
    /* Branch-prediction control and its execution-side capability evidence.
     * The capability word is the probe predicate's public encoding: bit 0
     * IBRS control, bit 1 IBPB, bit 2 RRSBA control, bit 3 BHI control,
     * bit 4 AMD Automatic IBRS and bit 5 the selective predictor barrier.
     * Barrier commands are machine evidence even though they leave no
     * persistent register state.  The MSR is read
     * only when at least one persistent control exists; otherwise its zero
     * padding is exactly what the predicate expects. */
    xor %r8d, %r8d
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_speculation_extended
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r12d
    test $0x4000000, %edx           /* IBRS and IBPB */
    jz .Lprobe_speculation_subleaf2
    or $3, %r8d
.Lprobe_speculation_subleaf2:
    cmp $2, %r12d
    jb .Lprobe_speculation_extended
    mov $7, %eax
    mov $2, %ecx
    cpuid
    test $4, %edx                   /* RRSBA_CTRL */
    jz .Lprobe_speculation_bhi
    or $4, %r8d
.Lprobe_speculation_bhi:
    test $0x10, %edx                /* BHI_CTRL */
    jz .Lprobe_speculation_extended
    or $8, %r8d
.Lprobe_speculation_extended:
    mov $0x80000000, %eax
    cpuid
    mov %eax, %r13d
    cmp $0x80000008, %eax
    jb .Lprobe_speculation_sample
    mov $0x80000008, %eax
    cpuid
    test $0x4000, %ebx              /* AMD IBRS */
    jz .Lprobe_speculation_amd_ibpb
    or $1, %r8d
.Lprobe_speculation_amd_ibpb:
    test $0x1000, %ebx              /* AMD IBPB */
    jz .Lprobe_speculation_automatic
    or $2, %r8d
.Lprobe_speculation_automatic:
    cmp $0x80000021, %r13d
    jb .Lprobe_speculation_sample
    mov $0x80000021, %eax
    cpuid
    test $0x100, %eax               /* Automatic IBRS */
    jz .Lprobe_speculation_selective
    or $16, %r8d
.Lprobe_speculation_selective:
    test $0x8000000, %eax           /* selective branch barrier */
    jz .Lprobe_speculation_sample
    or $32, %r8d
.Lprobe_speculation_sample:
    mov %r8, probe_evidence_words + 448(%rip)
    /* XCR0 is the component mask under which the first XSAVE composition of
     * this kernel would run.  OSXSAVE itself is entry evidence already
     * recorded in the CR4 sample, so the measurement may open it only long
     * enough for the architecturally controlled read and must close it again
     * before any composition could mistake measurement for entry state. */
    mov %cr4, %rax
    bts $18, %rax
    mov %rax, %cr4
    xor %ecx, %ecx
    xgetbv
    mov %eax, %r9d
    mov %cr4, %rax
    btr $18, %rax
    mov %rax, %cr4
    mov %r9d, %eax
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 456(%rip)
    /* IA32_XSS independently selects supervisor XSAVE components.  It is
     * observable only where XSAVES exists; otherwise the zero padding is the
     * fixed-width evidence of a feature whose residue cannot architecturally
     * exist.  CPUID is safe here for the same reason as the XCR0 measurement:
     * every inherited general register has already been recorded. */
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb .Lprobe_xss_done
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    test $8, %eax                   /* XSAVES/XRSTORS */
    jz .Lprobe_xss_done
    mov $0xda0, %ecx                /* IA32_XSS */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 464(%rip)
.Lprobe_xss_done:
    /* IA32_XFD is the stopped thread's lazy-component control.  It has the
     * same absent-feature zero-padding rule as XSS and is sampled before the
     * entered kernel publishes its first per-thread vector policy. */
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb .Lprobe_xfd_done
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    test $0x10, %eax                /* XFD */
    jz .Lprobe_xfd_done
    mov $0x1c4, %ecx                /* IA32_XFD */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 472(%rip)
    /* IA32_XFD_ERR is the sticky component answer left by a fault the
     * stopped thread already consumed.  It exists with the same XFD
     * mechanism evidence and is independent of the control mask. */
    mov $0x1c5, %ecx                /* IA32_XFD_ERR */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 824(%rip)  /* 103: XFD error */
.Lprobe_xfd_done:
    /* Hardware Feedback Interface state is sampled before any power or
     * scheduler composition can publish a new table.  Both MSRs exist with
     * the same CPUID mechanism evidence; absent implementations keep the
     * zero padding already in the evidence page. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_hfi_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $0x80000, %eax             /* CPUID.6:EAX bit 19: HFI */
    jz .Lprobe_hfi_done
    mov $0x17d0, %ecx               /* IA32_HW_FEEDBACK_PTR */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 832(%rip)  /* 104: HFI pointer */
    mov $0x17d1, %ecx               /* IA32_HW_FEEDBACK_CONFIG */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 840(%rip)  /* 105: HFI configuration */
.Lprobe_hfi_done:
    /* Logical-processor Thread Director control is independent scheduler
     * classification ownership.  CPUID leaf six bit 23 enumerates the MSR;
     * absent implementations keep zero padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_thread_director_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $0x800000, %eax            /* Intel Thread Director */
    jz .Lprobe_thread_director_done
    mov $0x17d4, %ecx               /* IA32_HW_FEEDBACK_THREAD_CONFIG */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1072(%rip) /* 134: Thread Director control */
.Lprobe_thread_director_done:
    /* The user-interrupt file and delivery mask are sampled before the
     * entered kernel can publish receiving, notification or sender
     * composition of its own.  The six MSRs and TESTUI share CPUID.7.0:EDX
     * bit 5 as their mechanism evidence; absent implementations keep zero
     * padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $7, %eax
    jb .Lprobe_uintr_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x20, %edx                /* user interrupts */
    jz .Lprobe_uintr_done
    mov $0x985, %ecx                /* IA32_UINTR_RR */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 848(%rip)  /* 106: user-interrupt requests */
    mov $0x986, %ecx                /* IA32_UINTR_HANDLER */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 856(%rip)  /* 107: user-interrupt handler */
    mov $0x987, %ecx                /* IA32_UINTR_STACKADJUST */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 864(%rip)  /* 108: user-interrupt stack adjust */
    mov $0x988, %ecx                /* IA32_UINTR_MISC */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 872(%rip)  /* 109: user-interrupt misc */
    mov $0x989, %ecx                /* IA32_UINTR_PD */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 880(%rip)  /* 110: posted-interrupt descriptor */
    mov $0x98a, %ecx                /* IA32_UINTR_TT */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 888(%rip)  /* 111: target table */
    /* UIF is not part of IA32_UINTR_MISC: bit 63 of that MSR is reserved,
     * while the XSAVE image carries it as bit 63 of the same 8-byte
     * component word.  Open the master control only for TESTUI, copy CF
     * exactly as zero or one, and close the control again before any later
     * composition.  The inherited CR4 value itself has already been
     * recorded, so this measurement cannot launder control evidence. */
    mov %cr4, %rax
    bts $25, %rax                   /* UINTR: temporary permission for TESTUI */
    mov %rax, %cr4
    xor %eax, %eax
    testui
    setc %al
    mov %rax, probe_evidence_words + 896(%rip)  /* 112: user-interrupt flag */
    mov %cr4, %rax
    btr $25, %rax                   /* UINTR: measurement permission ends */
    mov %rax, %cr4
.Lprobe_uintr_done:
    /* User-wait, user-monitor and microcode side-channel controls are
     * operating-system policy rather than vector or interrupt state.  Sample
     * WAITPKG's UMWAIT control and, where architectural capabilities
     * enumerate the microcode controls, normalized support and value words for
     * IGN_UMONITOR/MON_UMON_MITG plus the complete mitigation-control word.
     * Absent surfaces keep zero padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $7, %eax
    jb .Lprobe_user_wait_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %ebx, %r12d                 /* MPX evidence */
    mov %ecx, %r14d                 /* WAITPKG/ENQCMD evidence */
    mov %edx, %r15d                 /* ARCH_CAPABILITIES enumeration evidence */
    test $0x20, %r14d               /* WAITPKG */
    jz .Lprobe_umwait_sampled
    mov $0xe1, %ecx                 /* IA32_UMWAIT_CONTROL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 912(%rip)  /* 114: UMWAIT control */
.Lprobe_umwait_sampled:
    test $0x9000, %r12d             /* resource monitoring or allocation */
    jz .Lprobe_resource_association_sampled
    mov $0xc8f, %ecx                /* IA32_PQR_ASSOC */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1232(%rip) /* 154: resource association */
.Lprobe_resource_association_sampled:
    test $0x1000, %r12d             /* resource monitoring */
    jz .Lprobe_resource_selection_sampled
    mov $0xc8d, %ecx                /* IA32_QM_EVTSEL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1240(%rip) /* 155: monitor selection */
.Lprobe_resource_selection_sampled:
    mov %r15d, %r8d
    and $0x200, %r8d                /* CPUID.07H:EDX bit 9: SRBDS control */
    mov %r8d, %r10d                 /* complete microcode control enumeration */
    test $0x20000000, %r15d         /* IA32_ARCH_CAPABILITIES exists */
    jz .Lprobe_microcode_enumeration_done
    mov $0x10a, %ecx                /* IA32_ARCH_CAPABILITIES */
    rdmsr
    mov %eax, %r13d                 /* complete architectural capabilities */
    mov %eax, %r11d
    and $0x62040000, %r11d          /* capability-owned microcode controls */
    or %r11d, %r10d                 /* leaf-seven and capability enumeration */
    /* RTM_ALLOW exists exactly when the TSX-control MSR exists, the machine
     * remains TAA susceptible and the leaf-seven SRBDS control exists.
     * Deposit that conjunction as synthetic enumeration bit ten so the same
     * ascending compression order used by the trampoline yields support bit
     * one. */
    test $0x80, %r13d               /* TSX-control MSR */
    jz .Lprobe_rtm_allow_support_done
    test $0x100, %r13d              /* TAA immunity */
    jnz .Lprobe_rtm_allow_support_done
    test %r8d, %r8d                 /* SRBDS control */
    jz .Lprobe_rtm_allow_support_done
    or $0x400, %r10d                /* synthetic RTM_ALLOW support bit ten */
.Lprobe_rtm_allow_support_done:
.Lprobe_microcode_enumeration_done:
    mov %r10d, %r13d                /* complete control enumeration */
    test %r13d, %r13d
    jz .Lprobe_monitor_control_done
    mov $0x123, %ecx                /* IA32_MCU_OPT_CTRL */
    rdmsr
    mov %eax, %r9d
    mov $0x02040600, %r10d          /* control enumeration bits including RTM */
    pext %r10d, %r13d, %r11d        /* compressed control support mask */
    test %r11d, %r11d
    jz .Lprobe_mitigation_control_sampled
    mov %r9d, %eax
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1224(%rip) /* 153: mitigation control */
    mov %r11, probe_evidence_words + 1216(%rip) /* 152: mitigation support mask */
.Lprobe_mitigation_control_sampled:
    test $0x20000000, %r13d         /* IGN_UMONITOR support */
    jz .Lprobe_ignore_umonitor_sampled
    mov $1, %rax
    mov %rax, probe_evidence_words + 920(%rip)  /* 115: ignore support */
    mov %r9d, %eax
    shr $6, %eax
    and $1, %eax
    mov %rax, probe_evidence_words + 928(%rip)  /* 116: IGN_UMONITOR */
.Lprobe_ignore_umonitor_sampled:
    test $0x40000000, %r13d         /* MON_UMON_MITG support */
    jz .Lprobe_monitor_control_done
    mov $1, %rax
    mov %rax, probe_evidence_words + 936(%rip)  /* 117: mitigation support */
    mov %r9d, %eax
    shr $7, %eax
    and $1, %eax
    mov %rax, probe_evidence_words + 944(%rip)  /* 118: MON_UMON_MITG */
.Lprobe_monitor_control_done:
    /* ENQCMD's PASID is live per-thread address-space identity.  It is
     * directly addressable even though context preservation has a supervisor
     * XSAVE component. */
    test $0x20000000, %r14d         /* ENQCMD */
    jz .Lprobe_pasid_sampled
    mov $0xd93, %ecx                /* IA32_PASID */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 952(%rip)  /* 119: PASID */
.Lprobe_pasid_sampled:
    /* IA32_BNDCFGS exists as the complete MPX machine contract only with the
     * instruction evidence and both user XSAVE components. */
    test $0x4000, %r12d             /* MPX */
    jz .Lprobe_user_wait_done
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb .Lprobe_user_wait_done
    mov $0xd, %eax
    xor %ecx, %ecx
    cpuid
    and $0x18, %eax                 /* BNDREGS and BNDCSR */
    cmp $0x18, %eax
    jne .Lprobe_user_wait_done
    mov $0xd90, %ecx                /* IA32_BNDCFGS */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 960(%rip)  /* 120: MPX supervisor control */
.Lprobe_user_wait_done:
    /* Hardware duty-cycle controls are power and scheduling ownership rather
     * than thread context.  Sample the package enable and this logical
     * processor's participation control only when CPUID enumerates the HDC
     * base-register contract; absent machines retain zero padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_hdc_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $0x2000, %eax              /* HDC base registers */
    jz .Lprobe_hdc_done
    mov $1, %rax
    mov %rax, probe_evidence_words + 1000(%rip) /* 125: HDC support */
    mov $0xdb0, %ecx                /* IA32_PKG_HDC_CTL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 984(%rip)  /* 123: package HDC control */
    mov $0xdb1, %ecx                /* IA32_PM_CTL1 */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 992(%rip)  /* 124: thread HDC control */
.Lprobe_hdc_done:
    /* IA32_HWP_REQUEST is live per-logical-processor power policy and the
     * sole register of supervisor XSAVE component 16.  The exact proof uses
     * the complete machine contract: HWP base plus the EPP field, because
     * unsupported fields read as zero and therefore cannot prove the
     * architectural initial constant, plus the component enumeration.  Other
     * machines retain zero padding even though the trampoline still resets
     * the direct MSR whenever the base register exists. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r15d                 /* maximum basic leaf */
    cmp $6, %r15d
    jb .Lprobe_hwp_request_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d                 /* HWP evidence */
    test $0x80, %r14d               /* HWP base registers */
    jz .Lprobe_hwp_request_done
    test $0x400, %r14d              /* HWP energy/performance preference */
    jz .Lprobe_hwp_request_done
    cmp $0xd, %r15d
    jb .Lprobe_hwp_request_done
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    test $0x10000, %ecx             /* supervisor component 16: HWP */
    jz .Lprobe_hwp_request_done
    mov $1, %rax
    mov %rax, probe_evidence_words + 1008(%rip) /* 126: HWP proof support */
    mov $0x774, %ecx                /* IA32_HWP_REQUEST */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1016(%rip) /* 127: HWP request */
.Lprobe_hwp_request_done:
    /* The package request and notification enables are direct machine
     * composition independent of the thread component proof above.  The
     * package proof requires the EPP field because unsupported fields read as
     * zero and cannot distinguish the exact neutral package handoff. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_hwp_machine_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d
    /* IA32_HWP_STATUS is hardware-set RWC0 feedback: software cannot create
     * a positive fixture by writing one, but the entered kernel must still
     * find the notification handshake at reset-zero before it publishes HWP
     * composition.  Sample it wherever the base register file exists. */
    test $0x80, %r14d               /* HWP base registers */
    jz .Lprobe_hwp_feedback_sampled
    mov $0x777, %ecx                /* IA32_HWP_STATUS */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1208(%rip) /* 151: HWP feedback */
.Lprobe_hwp_feedback_sampled:
    /* IA32_HWP_CTL is the persistent package-control polarity.  It is
     * accessible only after the write-once HWP enable is active; when that
     * enable is clear no software can have opened the MSR since reset, so the
     * architectural zero padding here is also the unreachable reset word. */
    test $0x80, %r14d               /* HWP base registers */
    jz .Lprobe_hwp_control_sampled
    test $0x400000, %r14d           /* HWP_CTL */
    jz .Lprobe_hwp_control_sampled
    mov $0x770, %ecx                /* IA32_PM_ENABLE */
    rdmsr
    test $1, %eax                   /* HWP_ENABLE */
    jz .Lprobe_hwp_control_sampled
    mov $0x776, %ecx                /* IA32_HWP_CTL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1064(%rip) /* 133: HWP package polarity */
.Lprobe_hwp_control_sampled:
    test $0x800, %r14d              /* HWP_REQUEST_PKG */
    jz .Lprobe_hwp_package_sampled
    test $0x400, %r14d              /* HWP energy/performance preference */
    jz .Lprobe_hwp_package_sampled
    mov $1, %rax
    mov %rax, probe_evidence_words + 1024(%rip) /* 128: package HWP support */
    mov $0x772, %ecx                /* IA32_HWP_REQUEST_PKG */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1032(%rip) /* 129: package HWP request */
.Lprobe_hwp_package_sampled:
    test $0x100, %r14d              /* HWP_INTERRUPT */
    jz .Lprobe_hwp_machine_done
    mov $0x773, %ecx                /* IA32_HWP_INTERRUPT */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1040(%rip) /* 130: HWP notifications */
.Lprobe_hwp_machine_done:
    /* IA32_ENERGY_PERF_BIAS is separate power and latency policy rather than
     * part of the HWP request component.  Sample it only where CPUID leaf six
     * enumerates the architectural mechanism; other machines retain zero
     * padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_energy_performance_bias_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $8, %ecx                   /* energy/performance bias */
    jz .Lprobe_energy_performance_bias_done
    mov $0x1b0, %ecx                /* IA32_ENERGY_PERF_BIAS */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1048(%rip) /* 131: energy/performance bias */
.Lprobe_energy_performance_bias_done:
    /* IA32_CLOCK_MODULATION is live software clock-throttling control.  Sample
     * it behind the same CPUID thermal-control and clock-modulation MSR
     * enumeration the trampoline uses; other machines retain zero padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $1, %eax
    jb .Lprobe_clock_modulation_done
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x400000, %edx            /* thermal-control and clock-modulation MSRs */
    jz .Lprobe_clock_modulation_done
    mov $0x19a, %ecx                /* IA32_CLOCK_MODULATION */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1056(%rip) /* 132: clock modulation */
.Lprobe_clock_modulation_done:
    /* IA32_MISC_ENABLE is vendor-specific mixed state rather than an exact-zero
     * control word.  Sample the complete architectural register on GenuineIntel
     * so the Swift predicate can isolate LIMIT_CPUID and XD_DISABLE while
     * firmware and power bits remain outside the ownership proof; other
     * vendors keep zero padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0x756e6547, %ebx           /* "Genu" */
    jne .Lprobe_cpuid_enumeration_done
    cmp $0x49656e69, %edx           /* "ineI" */
    jne .Lprobe_cpuid_enumeration_done
    cmp $0x6c65746e, %ecx           /* "ntel" */
    jne .Lprobe_cpuid_enumeration_done
    mov $0x1a0, %ecx                /* IA32_MISC_ENABLE */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1176(%rip) /* 147: CPUID enumeration control */
.Lprobe_cpuid_enumeration_done:
    /* Thermal interrupt generation control is live interrupt ownership.
     * Sample both MSRs behind the same CPUID leaf-six enumeration the
     * trampoline uses; machines without the digital thermal sensor facility
     * or package thermal management retain zero padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_thermal_interrupt_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d                 /* thermal facility evidence */
    test $1, %r14d                  /* digital thermal sensor facility */
    jz .Lprobe_thermal_interrupt_core_sampled
    mov $0x1b2, %ecx                /* IA32_THERM_INTERRUPT */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1160(%rip) /* 145: thermal interrupt control */
.Lprobe_thermal_interrupt_core_sampled:
    test $0x40, %r14d               /* package thermal management */
    jz .Lprobe_thermal_interrupt_done
    mov $0x1b3, %ecx                /* IA32_PACKAGE_THERM_INTERRUPT */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1168(%rip) /* 146: package thermal interrupt control */
.Lprobe_thermal_interrupt_done:
    /* Machine-check controls are sampled before the entered kernel can publish
     * its own error ownership.  The OR reductions cover exactly the implemented
     * bank width; status, address and miscellaneous registers are hardware
     * error evidence and deliberately are not part of this control proof. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $1, %eax
    jb .Lprobe_machine_check_sample_done
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    mov %edx, %r15d                 /* MCE/MCA feature evidence */
    test $0x80, %r15d               /* MCE: CR4 master control exists */
    jz .Lprobe_machine_check_sample_done
    test $0x4000, %r15d             /* MCA: machine-check bank architecture */
    jz .Lprobe_machine_check_cr4_sample
    mov $0x179, %ecx                /* IA32_MCG_CAP */
    rdmsr
    mov %eax, %r14d                 /* capabilities */
    and $0xff, %eax
    test %eax, %eax
    jz .Lprobe_machine_check_cr4_sample
    cmp $32, %eax
    ja .Lprobe_machine_check_cr4_sample
    mov %eax, %r13d                 /* implemented bank count */
    mov $1, %rax
    mov %rax, probe_evidence_words + 1080(%rip) /* 135: machine-check support */
    mov %r13, probe_evidence_words + 1088(%rip) /* 136: bank count */
    test $0x100, %r14d              /* MCG_CTL exists */
    jz .Lprobe_machine_check_global_sampled
    mov $0x17b, %ecx                /* IA32_MCG_CTL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1096(%rip) /* 137: global control */
.Lprobe_machine_check_global_sampled:
    xor %r12d, %r12d                /* control OR reduction */
    xor %r15d, %r15d                /* bank index */
.Lprobe_machine_check_ctl_sample:
    cmp %r13d, %r15d
    jae .Lprobe_machine_check_ctl_sampled
    mov %r15d, %ecx
    shl $2, %ecx
    add $0x400, %ecx                /* IA32_MCi_CTL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or %rax, %r12
    inc %r15d
    jmp .Lprobe_machine_check_ctl_sample
.Lprobe_machine_check_ctl_sampled:
    mov %r12, probe_evidence_words + 1104(%rip) /* 138: MCi_CTL OR */
    test $0x400, %r14d              /* corrected machine-check interrupt */
    jz .Lprobe_machine_check_ctl2_evidence_done
    mov $1, %rax
    mov %rax, probe_evidence_words + 1112(%rip) /* 139: CTL2 support */
    xor %r12d, %r12d
    mov $1, %ebx                    /* every poisoned first-error threshold survives */
    xor %r15d, %r15d
.Lprobe_machine_check_ctl2_sample:
    cmp %r13d, %r15d
    jae .Lprobe_machine_check_ctl2_sampled
    mov %r15d, %ecx
    add $0x280, %ecx                /* IA32_MCi_CTL2 */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, %r10
    and $1, %r10d                   /* the poisoned firmware-threshold bit */
    and %r10, %rbx
    and $0x40000000, %rax           /* CMCI enable ownership, not firmware threshold */
    or %rax, %r12
    inc %r15d
    jmp .Lprobe_machine_check_ctl2_sample
.Lprobe_machine_check_ctl2_sampled:
    mov %r12, probe_evidence_words + 1120(%rip) /* 140: MCi_CTL2 OR */
    mov %rbx, probe_evidence_words + 1152(%rip) /* 144: every threshold bit preserved */
.Lprobe_machine_check_ctl2_evidence_done:
    test $0x8000000, %r14d          /* LMCE capability */
    jz .Lprobe_machine_check_cr4_sample
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0x756e6547, %ebx           /* Intel */
    jne .Lprobe_machine_check_cr4_sample
    cmp $0x49656e69, %edx
    jne .Lprobe_machine_check_cr4_sample
    cmp $0x6c65746e, %ecx
    jne .Lprobe_machine_check_cr4_sample
    mov $0x3a, %ecx                 /* IA32_FEATURE_CONTROL */
    rdmsr
    and $0x100001, %eax
    cmp $0x100001, %eax
    jne .Lprobe_machine_check_cr4_sample
    mov $1, %rax
    mov %rax, probe_evidence_words + 1128(%rip) /* 141: LMCE support */
    mov $0x4d0, %ecx                /* IA32_MCG_EXT_CTL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1136(%rip) /* 142: LMCE control */
.Lprobe_machine_check_cr4_sample:
    mov %cr4, %rax
    shr $6, %rax
    and $1, %rax                    /* MCE */
    mov %rax, probe_evidence_words + 1144(%rip) /* 143: CR4 machine-check enable */
.Lprobe_machine_check_sample_done:
    /* Vector-register data is entry evidence independent of the component
     * controls above.  Capture the legacy x87 environment before touching
     * vector state.  FNSTENV also masks x87 exceptions after storing, but
     * every word this proof uses has already been written to memory.  The
     * protected-mode environment layout has control, status and full tag
     * words at byte offsets 0, 4 and 8; bytes 12...27 are the exception
     * instruction/data pointer, selector and opcode residue ORed below. */
    fnstenv probe_evidence_words + 2048(%rip)
    movzwl probe_evidence_words + 2048(%rip), %eax
    mov %rax, probe_evidence_words + 720(%rip)   /* 90: x87 control */
    movzwl probe_evidence_words + 2052(%rip), %eax
    mov %rax, probe_evidence_words + 728(%rip)   /* 91: x87 status */
    movzwl probe_evidence_words + 2056(%rip), %eax
    mov %rax, probe_evidence_words + 736(%rip)   /* 92: x87 tag */
    mov probe_evidence_words + 2060(%rip), %r10  /* environment bytes 12...19 */
    or probe_evidence_words + 2068(%rip), %r10   /* environment bytes 20...27 */
    mov %r10, probe_evidence_words + 808(%rip)   /* 101: x87 exception OR */
    stmxcsr probe_evidence_words + 2048(%rip)
    mov probe_evidence_words + 2048(%rip), %eax
    mov %rax, probe_evidence_words + 744(%rip)   /* 93: MXCSR */
    /* Store each architectural xmm register and scalar-OR both qwords of its
     * 128-bit lane.  The stores do not modify the lane file, so the complete
     * reduction is exact even when a wider measurement below is absent. */
    xor %r10d, %r10d
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    movdqu %xmm\n, probe_evidence_words + 2048(%rip)
    or probe_evidence_words + 2048(%rip), %r10
    or probe_evidence_words + 2056(%rip), %r10
.endr
    mov %r10, probe_evidence_words + 752(%rip)   /* 94: xmm OR */
    /* Wider lanes are measurable only after opening the machine's valid user
     * XCR0 components.  This is measurement, not entry composition: word 57
     * already records the inherited control, and the measurement closes both
     * XCR0 and OSXSAVE again before the probe's first Swift-visible state. */
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb .Lprobe_vector_measurement_done
    mov $0xd, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r13d                 /* valid user XCR0 components */
    mov %edx, %r11d
    /* XFD itself has already been sampled.  Clear it while measuring so a
     * deliberately poisoned lazy-AMX control cannot fault the tile-config
     * sample on a positive-failure kernel. */
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    test $0x10, %eax                /* XFD */
    jz .Lprobe_measurement_xfd_done
    xor %eax, %eax
    xor %edx, %edx
    mov $0x1c4, %ecx
    wrmsr
.Lprobe_measurement_xfd_done:
    mov %cr4, %rax
    bts $18, %rax                   /* OSXSAVE */
    mov %rax, %cr4
    mov %r13d, %eax
    mov %r11d, %edx
    xor %ecx, %ecx
    xsetbv
    /* APX R16...R31 are live integer lanes outside the legacy register proof.
     * Measure them only in this explicitly temporary all-component window and
     * only when leaf 7 subleaf one enumerates APX_F while the user component
     * bitmap enumerates component 19.  The OR encodings are exact REX2 bytes:
     * the assembler mode used for this probe need not name APX operands, and
     * a machine without the contract never decodes them. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_apx_sampled
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test %eax, %eax                 /* subleaf one exists */
    jz .Lprobe_apx_sampled
    mov $7, %eax
    mov $1, %ecx
    cpuid
    test $0x200000, %edx            /* APX_F */
    jz .Lprobe_apx_sampled
    test $0x80000, %r13d            /* XCR0 component 19 */
    jz .Lprobe_apx_sampled
    xor %r10d, %r10d
    .byte 0xd5,0x49,0x09,0xc2       /* or %r16,%r10 */
    .byte 0xd5,0x49,0x09,0xca       /* or %r17,%r10 */
    .byte 0xd5,0x49,0x09,0xd2       /* or %r18,%r10 */
    .byte 0xd5,0x49,0x09,0xda       /* or %r19,%r10 */
    .byte 0xd5,0x49,0x09,0xe2       /* or %r20,%r10 */
    .byte 0xd5,0x49,0x09,0xea       /* or %r21,%r10 */
    .byte 0xd5,0x49,0x09,0xf2       /* or %r22,%r10 */
    .byte 0xd5,0x49,0x09,0xfa       /* or %r23,%r10 */
    .byte 0xd5,0x4d,0x09,0xc2       /* or %r24,%r10 */
    .byte 0xd5,0x4d,0x09,0xca       /* or %r25,%r10 */
    .byte 0xd5,0x4d,0x09,0xd2       /* or %r26,%r10 */
    .byte 0xd5,0x4d,0x09,0xda       /* or %r27,%r10 */
    .byte 0xd5,0x4d,0x09,0xe2       /* or %r28,%r10 */
    .byte 0xd5,0x4d,0x09,0xea       /* or %r29,%r10 */
    .byte 0xd5,0x4d,0x09,0xf2       /* or %r30,%r10 */
    .byte 0xd5,0x4d,0x09,0xfa       /* or %r31,%r10 */
    mov %r10, probe_evidence_words + 904(%rip)  /* 113: APX extended-register OR */
.Lprobe_apx_sampled:
    /* MPX's BNDREGS and BNDCSR components are live user XSAVE state outside
     * the ordinary vector lanes.  Measure both architectural 64-byte
     * components through the standard-format component offsets CPUID itself
     * publishes.  The scratch line is 6144 bytes here, so both offset plus
     * size pairs are bounded before XSAVE is allowed to write it. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_mpx_user_sampled
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x4000, %ebx              /* MPX */
    jz .Lprobe_mpx_user_sampled
    mov %r13d, %eax
    and $0x18, %eax                 /* BNDREGS and BNDCSR */
    cmp $0x18, %eax
    jne .Lprobe_mpx_user_sampled
    mov $0xd, %eax
    mov $3, %ecx                    /* BNDREGS */
    cpuid
    cmp $64, %eax
    jb .Lprobe_mpx_user_sampled
    mov %ebx, %r10d                  /* standard-format BNDREGS offset */
    mov $0xd, %eax
    mov $4, %ecx                    /* BNDCSR */
    cpuid
    cmp $64, %eax
    jb .Lprobe_mpx_user_sampled
    mov %ebx, %r9d                  /* standard-format BNDCSR offset */
    lea 64(%r10), %rax
    cmp $3072, %rax
    ja .Lprobe_mpx_user_sampled
    lea 64(%r9), %rax
    cmp $3072, %rax
    ja .Lprobe_mpx_user_sampled
    /* XSAVE may use its init optimization for an already-neutral component,
     * leaving payload bytes untouched and merely clearing its XSTATE_BV bit.
     * Zero both exact payload destinations first: untouched bytes then mean
     * the same architectural zero state rather than stale scratch residue. */
    lea probe_evidence_words + 2048(%rip), %rdx
    add %r10, %rdx
    xor %eax, %eax
    mov %rax, 0(%rdx)
    mov %rax, 8(%rdx)
    mov %rax, 16(%rdx)
    mov %rax, 24(%rdx)
    mov %rax, 32(%rdx)
    mov %rax, 40(%rdx)
    mov %rax, 48(%rdx)
    mov %rax, 56(%rdx)
    lea probe_evidence_words + 2048(%rip), %rdx
    add %r9, %rdx
    mov %rax, 0(%rdx)
    mov %rax, 8(%rdx)
    mov %rax, 16(%rdx)
    mov %rax, 24(%rdx)
    mov %rax, 32(%rdx)
    mov %rax, 40(%rdx)
    mov %rax, 48(%rdx)
    mov %rax, 56(%rdx)
    mov $0x18, %eax                 /* XCR0 components 3 and 4 only */
    xor %edx, %edx
    xsave64 probe_evidence_words + 2048(%rip)
    lea probe_evidence_words + 2048(%rip), %rdx
    add %r10, %rdx
    xor %r10d, %r10d
    or 0(%rdx), %r10
    or 8(%rdx), %r10
    or 16(%rdx), %r10
    or 24(%rdx), %r10
    or 32(%rdx), %r10
    or 40(%rdx), %r10
    or 48(%rdx), %r10
    or 56(%rdx), %r10
    mov %r10, probe_evidence_words + 968(%rip)   /* 121: BNDREGS OR */
    lea probe_evidence_words + 2048(%rip), %rdx
    add %r9, %rdx
    xor %r10d, %r10d
    or 0(%rdx), %r10
    or 8(%rdx), %r10
    or 16(%rdx), %r10
    or 24(%rdx), %r10
    or 32(%rdx), %r10
    or 40(%rdx), %r10
    or 48(%rdx), %r10
    or 56(%rdx), %r10
    mov %r10, probe_evidence_words + 976(%rip)   /* 122: BNDCSR OR */
.Lprobe_mpx_user_sampled:
    /* XSAVE's fixed legacy region exposes the physical x87/MMX storage lane
     * even though FNINIT has tagged every register empty.  Request only
     * component zero so the frame is the fixed 576-byte legacy/header form;
     * each 80-bit register occupies bytes 32+16n through 41+16n.  Reduce its
     * low qword and high word exactly. */
    mov $1, %eax                    /* x87 component only */
    xor %edx, %edx
    xsave64 probe_evidence_words + 2048(%rip)
    xor %r10d, %r10d
.irp n,0,1,2,3,4,5,6,7
    or probe_evidence_words + 2080 + (16 * \n)(%rip), %r10
    movzwl probe_evidence_words + 2088 + (16 * \n)(%rip), %eax
    or %rax, %r10
.endr
    mov %r10, probe_evidence_words + 800(%rip)   /* 100: x87 data OR */
    /* AVX's 256-bit lane file: four qwords from each ymm register. */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x10000000, %ecx          /* AVX */
    jz .Lprobe_ymm_sampled
    test $4, %r13d                  /* XCR0 component 2 */
    jz .Lprobe_ymm_sampled
    xor %r10d, %r10d
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    vmovdqu %ymm\n, probe_evidence_words + 2048(%rip)
    or probe_evidence_words + 2048(%rip), %r10
    or probe_evidence_words + 2056(%rip), %r10
    or probe_evidence_words + 2064(%rip), %r10
    or probe_evidence_words + 2072(%rip), %r10
.endr
    mov %r10, probe_evidence_words + 760(%rip)   /* 95: ymm OR */
.Lprobe_ymm_sampled:
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_measurement_close
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %ebx, %r12d                 /* AVX-512 evidence */
    mov %ecx, %r14d                 /* protection-key evidence */
    mov %edx, %r15d                 /* AMX evidence */
    /* AVX-512's complete component triple is required before the wide lane
     * can carry Tarwin machine state.  Reduce all eight qwords of every zmm
     * register, then every architectural opmask word exposed by AVX512F. */
    mov %r13d, %eax
    and $0xe0, %eax
    cmp $0xe0, %eax
    jne .Lprobe_zmm_sampled
    test $0x10000, %r12d            /* AVX512F */
    jz .Lprobe_zmm_sampled
    xor %r10d, %r10d
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    vmovdqu64 %zmm\n, probe_evidence_words + 2048(%rip)
    or probe_evidence_words + 2048(%rip), %r10
    or probe_evidence_words + 2056(%rip), %r10
    or probe_evidence_words + 2064(%rip), %r10
    or probe_evidence_words + 2072(%rip), %r10
    or probe_evidence_words + 2080(%rip), %r10
    or probe_evidence_words + 2088(%rip), %r10
    or probe_evidence_words + 2096(%rip), %r10
    or probe_evidence_words + 2104(%rip), %r10
.endr
    mov %r10, probe_evidence_words + 768(%rip)   /* 96: zmm OR */
    /* Measure opmask state through its XSAVE component rather than through a
     * mask-move instruction subset.  The component is the architectural
     * eight-register 64-byte file even on a machine whose AVX512BW subset
     * cannot move all sixty-four bits of one register in a single instruction;
     * XSAVE component evidence, not instruction width, is the ownership
     * boundary. */
    mov $0xd, %eax
    mov $5, %ecx                    /* opmask component */
    cpuid
    cmp $64, %eax
    jb .Lprobe_opmask_xsave_done
    mov %ebx, %r9d                  /* standard-format component offset */
    lea 64(%rbx), %rax
    cmp $3072, %rax                 /* bytes available after the 1 KiB line */
    ja .Lprobe_opmask_xsave_done
    mov $0x20, %eax                 /* XCR0 component 5 only */
    xor %edx, %edx
    xsave64 probe_evidence_words + 2048(%rip)
    lea probe_evidence_words + 2048(%rip), %rdx
    add %r9, %rdx
    xor %r10d, %r10d
    or 0(%rdx), %r10
    or 8(%rdx), %r10
    or 16(%rdx), %r10
    or 24(%rdx), %r10
    or 32(%rdx), %r10
    or 40(%rdx), %r10
    or 48(%rdx), %r10
    or 56(%rdx), %r10
    mov %r10, probe_evidence_words + 776(%rip)   /* 97: opmask OR */
.Lprobe_opmask_xsave_done:
.Lprobe_zmm_sampled:
    /* PKRU is outside the fixed ordinary vector image and inaccessible while
     * PKE is closed.  Open the control only long enough to read the register;
     * the zero-padding rule for an absent machine is the same as XSS/XFD. */
    test $8, %r14d                  /* PKU */
    jz .Lprobe_pkru_sampled
    test $0x200, %r13d              /* XCR0 component 9 */
    jz .Lprobe_pkru_sampled
    mov %cr4, %rax
    bts $22, %rax                   /* PKE */
    mov %rax, %cr4
    xor %ecx, %ecx
    rdpkru
    mov %rax, probe_evidence_words + 784(%rip)   /* 98: PKRU */
.Lprobe_pkru_sampled:
    /* AMX tile data itself is architecturally released, but its
     * configuration is directly observable.  STTILECFG writes the 64-byte
     * configuration; a nonzero palette/start-row/row/column byte anywhere in
     * it survives this scalar reduction. */
    test $0x1000000, %r15d          /* AMX-TILE */
    jz .Lprobe_amx_sampled
    mov %r13d, %eax
    and $0x60000, %eax
    cmp $0x60000, %eax
    jne .Lprobe_amx_sampled
    sttilecfg probe_evidence_words + 2048(%rip)
    xor %r10d, %r10d
    or probe_evidence_words + 2048(%rip), %r10
    or probe_evidence_words + 2056(%rip), %r10
    or probe_evidence_words + 2064(%rip), %r10
    or probe_evidence_words + 2072(%rip), %r10
    or probe_evidence_words + 2080(%rip), %r10
    or probe_evidence_words + 2088(%rip), %r10
    or probe_evidence_words + 2096(%rip), %r10
    or probe_evidence_words + 2104(%rip), %r10
    mov %r10, probe_evidence_words + 792(%rip)   /* 99: tile-config OR */
.Lprobe_amx_sampled:
.Lprobe_measurement_close:
    mov $1, %eax
    xor %edx, %edx
    xor %ecx, %ecx
    xsetbv
    mov %cr4, %rax
    btr $18, %rax                   /* OSXSAVE */
    btr $22, %rax                   /* PKE */
    mov %rax, %cr4
.Lprobe_vector_measurement_done:
    mov %r8d, %eax
    and $13, %eax                   /* a persistent control exists */
    jz .Lprobe_speculation_done
    mov $0x48, %ecx                 /* IA32_SPEC_CTRL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 440(%rip)
.Lprobe_speculation_done:
    /* MSR_MEMORY_CTRL is a mixed model-specific word.  Once the probe stack
     * exists, derive the exact split/UC support mask and sample the complete
     * register only when at least one control exists; nothing above writes
     * the register, so this remains the entered-kernel inheritance. */
    lea probe_stack_top(%rip), %rsp
    call probe_bus_lock_control_mask
    mov %r11d, %eax
    and $0x20000000, %eax
    mov %rax, probe_evidence_words + 1192(%rip) /* 149: split-lock control support */
    mov %r11d, %eax
    and $0x10000000, %eax
    mov %rax, probe_evidence_words + 1200(%rip) /* 150: UC-lock control support */
    test %r11d, %r11d
    jz .Lprobe_bus_lock_measurement_done
    mov $0x33, %ecx                 /* MSR_MEMORY_CTRL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 1184(%rip) /* 148: bus-lock violation control */
.Lprobe_bus_lock_measurement_done:
    pushfq
    pop %rax
    mov %rax, probe_evidence_words + 40(%rip)
    mov %cs, %eax
    lar %eax, %eax                /* bit 21: a 64-bit code segment */
    mov %rax, probe_evidence_words + 48(%rip)
    cli
    cld
    /* The old kernel's descriptor table is in memory this kernel may reuse.
     * This image runs where it was installed, not at the virtual base its
     * relocated words name, so the table's address is taken from here. */
    lea probe_gdt(%rip), %rax
    sub $16, %rsp
    movw $23, (%rsp)
    mov %rax, 2(%rsp)
    lgdt (%rsp)
    add $16, %rsp
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    lea 1f(%rip), %rax
    push $8
    push %rax
    lretq
1:  xor %ebp, %ebp
    call probe_main
0:  hlt
    jmp 0b
#endif

.section .text,"ax",@progbits
.code64
.macro function name
.balign 16
.globl \name
.type \name,@function
\name:
    endbr64
.endm

function probe_putc
    mov $0x3fd, %dx
1:  in (%dx), %al
    test $0x20, %al
    jz 1b
    mov %edi, %eax
    mov $0x3f8, %dx
    out %al, (%dx)
    ret

/* Never returns: isa-debug-exit; QEMU exits with (value << 1) | 1. */
function probe_exit
    mov $0x10, %eax
    add %edi, %eax
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

function probe_ticks
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    ret

function probe_evidence
    lea probe_evidence_words(%rip), %rax
    mov (%rax,%rdi,8), %rax
    ret

/* Return the supported MSR_MEMORY_CTRL bus-lock violation control mask in
 * r11d: bit 29 for split-lock disable and bit 28 for UC-lock disable, or
 * zero when neither control is enumerated.  This is probe-machine evidence
 * collection rather than an ABI function; it clobbers the CPUID/RDMSR
 * registers and r10. */
function probe_bus_lock_control_mask
    xor %r11d, %r11d
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $7, %eax
    jb .Lprobe_bus_lock_control_mask_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r10d                 /* maximum leaf-seven subleaf */
    test $0x40000000, %edx          /* IA32_CORE_CAPABILITIES exists */
    jz .Lprobe_bus_lock_architectural_uc
    mov $0xcf, %ecx                 /* IA32_CORE_CAPABILITIES */
    rdmsr
    test $0x20, %eax                /* split-lock disable support */
    jz .Lprobe_bus_lock_core_uc
    or $0x20000000, %r11d           /* MSR_MEMORY_CTRL bit 29 */
.Lprobe_bus_lock_core_uc:
    test $0x10, %eax                /* UC-lock disable support */
    jz .Lprobe_bus_lock_architectural_uc
    or $0x10000000, %r11d           /* MSR_MEMORY_CTRL bit 28 */
.Lprobe_bus_lock_architectural_uc:
    cmp $2, %r10d
    jb .Lprobe_bus_lock_control_mask_done
    mov $7, %eax
    mov $2, %ecx
    cpuid
    test $0x40, %edx                /* architectural UC-lock disable support */
    jz .Lprobe_bus_lock_control_mask_done
    or $0x10000000, %r11d           /* MSR_MEMORY_CTRL bit 28 */
.Lprobe_bus_lock_control_mask_done:
    ret

.macro address_of name, symbol
function \name
    lea \symbol(%rip), %rax
    ret
.endm
#ifdef PROBE_OLD
address_of probe_image_start, probe_image_start_symbol
#else
/* kernel.ld asserts _start is 0x4000 above the image's base. */
function probe_image_start
    lea _start - 0x4000(%rip), %rax
    ret
/* The one relocated word: the address the image was relocated to run at. */
function probe_slot
    mov probe_slot_word(%rip), %rax
    ret
#endif
address_of probe_image_end, probe_image_end_symbol

function probe_in32
    mov %edi, %edx
    in (%dx), %eax
    ret

function probe_read32
    mov (%rdi), %eax
    ret

function probe_write32
    mov %esi, (%rdi)
    ret

/* Masks interrupts and returns the flags it found. */
function probe_mask
    pushfq
    pop %rax
    cli
    ret

function probe_unmask
    test $0x200, %edi
    jz 1f
    sti
1:  ret

/* CPUID.80000001H:EDX bit 26: 1 GiB pages. */
function probe_gigabyte_pages
    push %rbx
    mov $0x80000001, %eax
    cpuid
    shr $26, %edx
    and $1, %edx
    mov %edx, %eax
    pop %rbx
    ret

#ifdef PROBE_OLD
address_of probe_ap_stub, probe_ap_code
address_of probe_ap_stub_end, probe_ap_code_end
address_of probe_train, probe_train_table

/* void probe_enter_trampoline(entry, block, root, trampoline): enter the
 * upper-half x64 helper with clearable register residue in place. rdi, rsi,
 * rdx and rcx already carry its nonzero inputs; the other clearable integer
 * registers are poisoned. The wrapper's positive RFLAGS image opens the
 * supervisor user-copy aperture with AC, so the entered kernel's clear
 * evidence is positive rather than observation of reset state. It is read
 * through the same read-only POPFQ cursor form the helper uses, so neither
 * this wrapper nor the helper needs or writes the kernel stack and neither
 * returns. */
function probe_enter_trampoline
    /* Preserve the four helper inputs while CPUID uses rcx and rdx.  The
     * shuffles use only registers and need no live stack or writable memory. */
    mov %rdi, %r8
    mov %rsi, %r9
    mov %rdx, %r10
    mov %rcx, %r11
    /* Give the jump positive virtualization-enable residue where the machine
     * exposes either mechanism.  VMXE is enabled without entering VMX
     * operation: the architectural feature-control gate is opened only when
     * it is unlocked or already permits VMXON outside SMX.  That is enough
     * for the entered-side proof because the trampoline never executes
     * VMXOFF; production hypervisor quiesce owns operation teardown, while
     * the copied trampoline owns the enable bits.  SVME is likewise only an
     * enable bit here.  Neither primitive uses memory. */
    mov $1, %eax
    cpuid
    test $0x20, %ecx              /* CPUID.1:ECX bit 5: VMX */
    jz 2f
    mov $0x3a, %ecx               /* IA32_FEATURE_CONTROL */
    rdmsr
    test $1, %eax                 /* lock */
    jnz 1f
    or $5, %eax                   /* lock, VMXON outside SMX */
    wrmsr
    rdmsr
1:  test $4, %eax                 /* VMXON outside SMX */
    jz 2f
    mov %cr4, %rax
    or $0x2000, %rax              /* CR4.VMXE */
    mov %rax, %cr4
2:  mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb 3f
    mov $0x80000001, %eax
    cpuid
    test $4, %ecx                 /* CPUID.80000001:ECX bit 2: SVM */
    jz 3f
    /* The host-state page pointer is positive dormant ownership residue as
     * well as the enable bit: no VMRUN executes, so the nonzero but aligned
     * address is inert in the old kernel, while the entered zero sample can
     * only come from the copied trampoline erasing it. */
    mov $0x2000, %eax
    xor %edx, %edx
    mov $0xc0010117, %ecx           /* VM_HSAVE_PA */
    wrmsr
    mov $0xc0000080, %ecx           /* IA32_EFER */
    rdmsr
    or $0x1000, %eax              /* EFER.SVME */
    wrmsr
3:  /* Countdown-timer residue: where the machine has the mode, arm a
     * nonzero deadline the copied trampoline must disarm.  The probe never
     * puts the local APIC's timer into TSC-deadline mode, so this is inert
     * register state rather than a live interrupt source; what it proves is
     * that the handoff does not carry the old kernel's chosen deadline. */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x1000000, %ecx           /* TSC-Deadline */
    jz 4f
    mov $0x51515151, %eax
    mov %eax, %edx
    mov $0x6e0, %ecx                /* IA32_TSC_DEADLINE */
    wrmsr
4:  /* Branch-prediction residue is inverted: the entered proof expects the
     * stationary controls on, so explicitly put every persistent control the
     * machine enumerates into its weaker zero state and clear Automatic IBRS
     * where it exists.  User execution is already stopped and only a few
     * control-transfer instructions remain before the copied trampoline, so
     * this temporary opening cannot be trained further by user code; it makes
     * the entered sample proof of the trampoline's write rather than machine
     * reset state. */
    xor %r12d, %r12d                /* any persistent IA32_SPEC_CTRL control */
    xor %r13d, %r13d                /* Automatic IBRS */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lpoison_speculation_extended
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d
    test $0x4000000, %edx           /* IBRS and IBPB */
    jz .Lpoison_speculation_subleaf2
    mov $1, %r12d
.Lpoison_speculation_subleaf2:
    cmp $2, %r14d
    jb .Lpoison_speculation_extended
    mov $7, %eax
    mov $2, %ecx
    cpuid
    test $0x14, %edx                /* RRSBA_CTRL or BHI_CTRL */
    jz .Lpoison_speculation_extended
    mov $1, %r12d
.Lpoison_speculation_extended:
    mov $0x80000000, %eax
    cpuid
    mov %eax, %r15d
    cmp $0x80000008, %eax
    jb .Lpoison_speculation_automatic
    mov $0x80000008, %eax
    cpuid
    test $0x4000, %ebx              /* AMD IBRS */
    jz .Lpoison_speculation_automatic
    mov $1, %r12d
.Lpoison_speculation_automatic:
    cmp $0x80000021, %r15d
    jb .Lpoison_speculation_write
    mov $0x80000021, %eax
    cpuid
    test $0x100, %eax
    jz .Lpoison_speculation_write
    mov $1, %r13d
.Lpoison_speculation_write:
    test %r12d, %r12d
    jz .Lpoison_speculation_auto_write
    xor %eax, %eax
    xor %edx, %edx
    mov $0x48, %ecx                 /* IA32_SPEC_CTRL */
    wrmsr
.Lpoison_speculation_auto_write:
    test %r13d, %r13d
    jz .Lpoison_speculation_done
    mov $0xc0000080, %ecx           /* IA32_EFER */
    rdmsr
    btr $21, %eax                   /* AIBRSE */
    wrmsr
.Lpoison_speculation_done:
  /* Positive system-entry and segment-base residue.  No user or syscall
     * path runs before the trampoline, so these writes are inert control
     * state; their zero samples prove the copied trampoline removed the old
     * kernel's entry composition rather than observing reset state. */
    mov $0xc0000080, %ecx           /* IA32_EFER */
    rdmsr
    or $1, %eax                     /* SCE */
    wrmsr
    mov $0x1000, %eax
    xor %edx, %edx
    mov $0xc0000100, %ecx           /* IA32_FS_BASE */
    wrmsr
    mov $0xc0000101, %ecx           /* IA32_GS_BASE */
    wrmsr
    mov $0xc0000102, %ecx           /* IA32_KERNEL_GS_BASE */
    wrmsr
    mov $0xc0000082, %ecx           /* IA32_LSTAR */
    wrmsr
    mov $0xc0000084, %ecx           /* IA32_SFMASK */
    wrmsr
    mov $8, %eax
    mov $0xc0000081, %ecx           /* IA32_STAR */
    wrmsr
    /* Poison exactly the vendor's executable compatibility/user-entry
     * surface: CSTAR in AMD's compatibility-SYSCALL composition, or the
     * complete Intel SYSENTER selector, stack and target file.  Neither
     * entry runs in the few instructions before the jump; the entered zero
     * sample proves the copy removed control rather than inheriting a
     * machine that happened to be reset. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0x68747541, %ebx           /* "Auth" */
    jne .Lprobe_user_entry_try_intel_poison
    cmp $0x69746e65, %edx           /* "enti" */
    jne .Lprobe_user_entry_poison_done
    cmp $0x444d4163, %ecx           /* "cAMD" */
    jne .Lprobe_user_entry_poison_done
    mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb .Lprobe_user_entry_poison_done
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    test $0x800, %edx               /* extended SYSCALL/SYSRET */
    jz .Lprobe_user_entry_poison_done
    mov $0x1000, %eax
    xor %edx, %edx
    mov $0xc0000083, %ecx           /* IA32_CSTAR */
    wrmsr
    jmp .Lprobe_user_entry_poison_done
.Lprobe_user_entry_try_intel_poison:
    cmp $0x756e6547, %ebx           /* "Genu" */
    jne .Lprobe_user_entry_poison_done
    cmp $0x49656e69, %edx           /* "ineI" */
    jne .Lprobe_user_entry_poison_done
    cmp $0x6c65746e, %ecx           /* "ntel" */
    jne .Lprobe_user_entry_poison_done
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x800, %edx               /* SEP */
    jz .Lprobe_user_entry_poison_done
    mov $8, %eax
    xor %edx, %edx
    mov $0x174, %ecx                /* IA32_SYSENTER_CS */
    wrmsr
    mov $0x1000, %eax
    mov $0x175, %ecx                /* IA32_SYSENTER_ESP */
    wrmsr
    mov $0x176, %ecx                /* IA32_SYSENTER_EIP */
    wrmsr
.Lprobe_user_entry_poison_done:
    /* Positive time-base residue where the machine implements TSC_ADJUST.
     * No timestamp instruction runs before the jump; the entered zero sample
     * proves the copy removed the replaced kernel's offset. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_tsc_adjust_poison_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $2, %ebx                   /* TSC_ADJUST */
    jz .Lprobe_tsc_adjust_poison_done
    mov $0x1000, %eax
    xor %edx, %edx
    mov $0x3b, %ecx                 /* IA32_TSC_ADJUST */
    wrmsr
.Lprobe_tsc_adjust_poison_done:
    /* Positive processor-identity residue where RDTSCP or RDPID exists.
     * Neither instruction runs before the jump; the entered zero sample
     * proves the copy removed the replaced kernel's auxiliary value. */
    xor %r12d, %r12d
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_tsc_aux_poison_extended
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x400000, %ecx            /* RDPID */
    jz .Lprobe_tsc_aux_poison_extended
    mov $1, %r12d
.Lprobe_tsc_aux_poison_extended:
    mov $0x80000000, %eax
    cpuid
    cmp $0x80000001, %eax
    jb .Lprobe_tsc_aux_poison_test
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    test $0x8000000, %edx           /* RDTSCP */
    jz .Lprobe_tsc_aux_poison_test
    mov $1, %r12d
.Lprobe_tsc_aux_poison_test:
    test %r12d, %r12d
    jz .Lprobe_tsc_aux_poison_done
    mov $0x1000, %eax
    xor %edx, %edx
    mov $0xc0000103, %ecx           /* IA32_TSC_AUX */
    wrmsr
.Lprobe_tsc_aux_poison_done:
    /* Positive Hardware Feedback Interface residue where the machine
     * enumerates it.  The probe table page is valid aligned memory, so a
     * nonzero valid pointer plus enable is architectural positive ownership
     * rather than malformed poison; hardware may update it freely before the
     * jump.  The copied trampoline must close the writer and invalidate the
     * pointer before memory ownership transfers. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_hfi_poison_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $0x80000, %eax             /* CPUID.6:EAX bit 19: HFI */
    jz .Lprobe_hfi_poison_done
    lea probe_hfi_area(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    or $1, %eax                     /* valid hardware table pointer */
    mov $0x17d0, %ecx               /* IA32_HW_FEEDBACK_PTR */
    wrmsr
    mov $1, %eax                    /* enable feedback updates */
    xor %edx, %edx
    mov $0x17d1, %ecx               /* IA32_HW_FEEDBACK_CONFIG */
    wrmsr
.Lprobe_hfi_poison_done:
    /* Positive logical-processor Thread Director residue.  The architecture
     * permits this enable independent of the package feedback configuration;
     * a zero first-instruction sample can therefore come only from the copied
     * trampoline's reset where the mechanism exists. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_thread_director_poison_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $0x800000, %eax            /* Intel Thread Director */
    jz .Lprobe_thread_director_poison_done
    mov $1, %eax                    /* logical-processor feedback enabled */
    xor %edx, %edx
    mov $0x17d4, %ecx               /* IA32_HW_FEEDBACK_THREAD_CONFIG */
    wrmsr
.Lprobe_thread_director_poison_done:
    /* Positive user-wait, user-monitor and microcode mitigation policy
     * residue immediately before the jump.  UMWAIT receives the C0.2 disable
     * plus a nonzero maximum-time bit; where the monitor controls are
     * enumerated, IGN_UMONITOR is cleared and MON_UMON_MITG set; where each
     * side-channel control is enumerated, its mitigation-disable bit is set.
     * The trampoline must restore the control-free, disarmed,
     * architectural-default and mitigation-active handoff without disturbing
     * unrelated microcode options. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $7, %eax
    jb .Lprobe_user_wait_poison_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %ebx, %r12d                 /* resource-control enumeration evidence */
    mov %ecx, %r14d                 /* WAITPKG evidence */
    mov %edx, %r15d                 /* ARCH_CAPABILITIES enumeration evidence */
    test $0x20, %r14d               /* WAITPKG */
    jz .Lprobe_umwait_poison_done
    mov $0x80000001, %eax           /* C0.2 disabled, nonzero maximum time */
    xor %edx, %edx
    mov $0xe1, %ecx                 /* IA32_UMWAIT_CONTROL */
    wrmsr
.Lprobe_umwait_poison_done:
    /* Positive resource-control association residue.  A class-of-service or
     * RMID can be written only inside the implementation's enumerated maximum;
     * derive one from CPUID rather than inventing a model-specific width.
     * Leaf 10H resource subleaves enumerate allocation classes, while leaf
     * 0FH subleaf one enumerates the monitoring RMID width.  If a machine has
     * only the default association in a category, that category cannot make a
     * positive fixture and the other category is tried; absence still leaves
     * architectural zero padding. */
    test $0x9000, %r12d             /* resource monitoring or allocation */
    jz .Lprobe_resource_association_poison_done
    xor %r10d, %r10d                /* positive RMID */
    xor %r11d, %r11d                /* positive class of service */
    xor %r9d, %r9d                  /* selected valid event identifier */
    test $0x8000, %r12d             /* allocation enumeration */
    jz .Lprobe_resource_association_monitor
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0x10, %eax
    jb .Lprobe_resource_association_monitor
    mov $0x10, %eax
    xor %ecx, %ecx
    cpuid
    mov %ebx, %r8d                  /* allocation resource bitmap */
    mov $1, %ecx                    /* L3 allocation */
    test $2, %r8b
    jnz .Lprobe_resource_association_cos_query
    inc %ecx                        /* L2 allocation */
    test $4, %r8b
    jnz .Lprobe_resource_association_cos_query
    inc %ecx                        /* memory-bandwidth allocation */
    test $8, %r8b
    jz .Lprobe_resource_association_monitor
.Lprobe_resource_association_cos_query:
    mov $0x10, %eax
    cpuid
    test $0xffff, %edx              /* maximum class of service */
    jz .Lprobe_resource_association_monitor
    mov $1, %r11d                   /* class one is inside a nonzero maximum */
.Lprobe_resource_association_monitor:
    test $0x1000, %r12d             /* monitoring enumeration */
    jz .Lprobe_resource_association_write
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0xf, %eax
    jb .Lprobe_resource_association_write
    mov $0xf, %eax
    xor %ecx, %ecx
    cpuid
    test $2, %edx                   /* L3 monitoring resource */
    jz .Lprobe_resource_association_write
    mov $0xf, %eax
    mov $1, %ecx
    cpuid
    xor %r9d, %r9d                  /* selected valid event identifier */
    test $1, %edx                   /* L3 occupancy event */
    jz .Lprobe_resource_selection_total
    mov $1, %r9d
    jmp .Lprobe_resource_selection_rmid
.Lprobe_resource_selection_total:
    test $2, %edx                   /* total memory-bandwidth event */
    jz .Lprobe_resource_selection_local
    mov $2, %r9d
    jmp .Lprobe_resource_selection_rmid
.Lprobe_resource_selection_local:
    test $4, %edx                   /* local memory-bandwidth event */
    jz .Lprobe_resource_selection_rmid
    mov $3, %r9d
.Lprobe_resource_selection_rmid:
    test %ecx, %ecx                 /* maximum RMID */
    jz .Lprobe_resource_association_write
    mov $1, %r10d                   /* RMID one is inside a nonzero maximum */
.Lprobe_resource_association_write:
    mov %r10d, %eax
    or %r11d, %eax
    jz .Lprobe_resource_association_written
    mov %r10d, %eax
    mov %r11d, %edx
    mov $0xc8f, %ecx                /* IA32_PQR_ASSOC */
    wrmsr
.Lprobe_resource_association_written:
    test %r9d, %r9d                 /* valid monitoring event selection */
    jz .Lprobe_resource_association_poison_done
    mov %r9d, %eax                  /* positive event identifier */
    mov %r10d, %edx                 /* RMID in bits 41:32 */
    mov $0xc8d, %ecx                /* IA32_QM_EVTSEL */
    wrmsr
.Lprobe_resource_association_poison_done:
    mov %r15d, %r8d
    and $0x200, %r8d                /* CPUID.07H:EDX bit 9: SRBDS control */
    mov %r8d, %r13d                 /* complete microcode control enumeration */
    xor %r10d, %r10d                /* vulnerable-TSX development poison */
    test $0x20000000, %r15d         /* IA32_ARCH_CAPABILITIES exists */
    jz .Lprobe_microcode_poison_enumeration_done
    mov $0x10a, %ecx                /* IA32_ARCH_CAPABILITIES */
    rdmsr
    mov %eax, %r11d                 /* complete architectural capabilities */
    mov %eax, %r9d
    and $0x62040000, %r9d           /* capability-owned microcode controls */
    or %r9d, %r13d                  /* leaf-seven and capability enumeration */
    test $0x80, %r11d               /* TSX-control MSR exists */
    jz .Lprobe_microcode_poison_enumeration_done
    test $0x100, %r11d              /* TAA immunity */
    jnz .Lprobe_microcode_poison_enumeration_done
    test %r8d, %r8d                 /* SRBDS control exists */
    jz .Lprobe_microcode_poison_enumeration_done
    mov $1, %r10d
.Lprobe_microcode_poison_enumeration_done:
    test %r13d, %r13d
    jz .Lprobe_user_wait_poison_done
    mov $0x123, %ecx                /* IA32_MCU_OPT_CTRL */
    rdmsr
    test %r10d, %r10d
    jz .Lprobe_rtm_allow_poisoned
    or $2, %eax                     /* nonzero vulnerable-TSX development policy */
.Lprobe_rtm_allow_poisoned:
    test $0x20000000, %r13d         /* IGN_UMONITOR implemented */
    jz .Lprobe_ignore_umonitor_poisoned
    and $0xffffffbf, %eax           /* monitoring armed: nonzero risk residue */
.Lprobe_ignore_umonitor_poisoned:
    test $0x40000000, %r13d         /* MON_UMON_MITG implemented */
    jz .Lprobe_umon_mitigation_poisoned
    or $0x80, %eax                  /* nonzero cache-flush mitigation policy */
.Lprobe_umon_mitigation_poisoned:
    test $0x200, %r13d              /* SRBDS control implemented */
    jz .Lprobe_srbds_poisoned
    or $1, %eax                     /* nonzero SRBDS mitigation-disable policy */
.Lprobe_srbds_poisoned:
    test $0x40000, %r13d            /* fill-buffer clear control implemented */
    jz .Lprobe_fb_clear_poisoned
    or $8, %eax                     /* nonzero fill-buffer-clear-disable policy */
.Lprobe_fb_clear_poisoned:
    test $0x2000000, %r13d          /* GDS control implemented */
    jz .Lprobe_gds_poisoned
    or $0x10, %eax                  /* nonzero GDS mitigation-disable policy */
.Lprobe_gds_poisoned:
    wrmsr
.Lprobe_user_wait_poison_done:
    /* Positive hardware duty-cycle residue.  Enabling the package control
     * while blocking this logical processor is the exact inverse of the
     * architectural handoff values: the package may force HDC idle, while
     * this thread's participation is blocked.  Blocking the current thread
     * keeps the poison itself from idling away the probe before the jump;
     * other processors are already parked. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_hdc_poison_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $0x2000, %eax              /* HDC base registers */
    jz .Lprobe_hdc_poison_done
    xor %eax, %eax
    xor %edx, %edx
    mov $0xdb1, %ecx                /* IA32_PM_CTL1: participation blocked first */
    wrmsr
    mov $1, %eax
    mov $0xdb0, %ecx                /* IA32_PKG_HDC_CTL: force-idle ownership */
    wrmsr
.Lprobe_hdc_poison_done:
    /* Positive hardware P-state request residue.  The written minimum,
     * maximum and desired fields are all valid nonzero local-processor hints
     * with autonomous selection displaced; the high package-control and
     * valid bits are zero.  Where fast posted writes are active, drain both
     * sides of the poison so the residue is architectural before the jump
     * and cannot still be in transit inside the processor. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r15d                 /* maximum basic leaf */
    cmp $6, %r15d
    jb .Lprobe_hwp_request_poison_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d                 /* HWP evidence */
    test $0x80, %r14d               /* HWP base registers */
    jz .Lprobe_hwp_request_poison_done
    test $0x400, %r14d              /* HWP energy/performance preference */
    jz .Lprobe_hwp_request_poison_done
    cmp $0xd, %r15d
    jb .Lprobe_hwp_request_poison_done
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    test $0x10000, %ecx             /* supervisor component 16: HWP */
    jz .Lprobe_hwp_request_poison_done
    xor %r13d, %r13d                /* fast access is not active */
    test $0x40000, %r14d            /* FAST_IA32_HWP_REQUEST support */
    jz .Lprobe_hwp_request_poison_write
    mov $0x657, %ecx                /* FAST_UNCORE_MSRS_CTL */
    rdmsr
    and $1, %eax                    /* write-once fast-access enable */
    mov %eax, %r13d
    test %eax, %eax
    jz .Lprobe_hwp_request_poison_write
    mov $0x65e, %ecx                /* FAST_UNCORE_MSRS_STATUS */
.Lprobe_hwp_request_pre_poison_drain:
    rdmsr
    test $1, %eax
    jnz .Lprobe_hwp_request_pre_poison_drain
.Lprobe_hwp_request_poison_write:
    mov $0x1ff01, %eax             /* min 1, max 0xff, desired 1, epp 0 */
    xor %edx, %edx
    mov $0x774, %ecx                /* IA32_HWP_REQUEST */
    wrmsr
    test %r13d, %r13d
    jz .Lprobe_hwp_request_poison_done
    mov $0x65e, %ecx                /* FAST_UNCORE_MSRS_STATUS */
.Lprobe_hwp_request_poison_drain:
    rdmsr
    test $1, %eax
    jnz .Lprobe_hwp_request_poison_drain
.Lprobe_hwp_request_poison_done:
    /* Positive package-request, package-polarity and notification residue.
     * These MSRs are direct power/interrupt composition independent of
     * whether the exact thread-component proof contract exists. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_hwp_machine_poison_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d
    /* IA32_HWP_CTL bit zero would be enough to reverse thread/package
     * routing after entry.  It can be armed only when the write-once HWP
     * enable is already active; otherwise it is architecturally inaccessible
     * and still in its zero reset state. */
    test $0x80, %r14d               /* HWP base registers */
    jz .Lprobe_hwp_control_poisoned
    test $0x400000, %r14d           /* HWP_CTL */
    jz .Lprobe_hwp_control_poisoned
    mov $0x770, %ecx                /* IA32_PM_ENABLE */
    rdmsr
    test $1, %eax                   /* HWP_ENABLE */
    jz .Lprobe_hwp_control_poisoned
    mov $1, %eax                    /* reversed package-control polarity */
    xor %edx, %edx
    mov $0x776, %ecx                /* IA32_HWP_CTL */
    wrmsr
.Lprobe_hwp_control_poisoned:
    test $0x800, %r14d              /* HWP_REQUEST_PKG */
    jz .Lprobe_hwp_package_poisoned
    test $0x400, %r14d              /* HWP energy/performance preference */
    jz .Lprobe_hwp_package_poisoned
    mov $0x1ff01, %eax              /* nonzero package performance policy */
    xor %edx, %edx
    mov $0x772, %ecx                /* IA32_HWP_REQUEST_PKG */
    wrmsr
.Lprobe_hwp_package_poisoned:
    test $0x100, %r14d              /* HWP_INTERRUPT */
    jz .Lprobe_hwp_machine_poison_done
    mov $3, %eax                    /* both base notification enables */
    xor %edx, %edx
    mov $0x773, %ecx                /* IA32_HWP_INTERRUPT */
    wrmsr
.Lprobe_hwp_machine_poison_done:
    /* Positive energy/performance-bias residue.  The maximum energy-saving
     * preference is a valid nonzero architectural bias and is independent of
     * whether HWP is present, so a zero sample at entry can only come from
     * the copied trampoline's reset of this separate MSR. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_energy_performance_bias_poison_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    test $8, %ecx                   /* energy/performance bias */
    jz .Lprobe_energy_performance_bias_poison_done
    mov $0xf, %eax                  /* maximum energy-saving preference */
    xor %edx, %edx
    mov $0x1b0, %ecx                /* IA32_ENERGY_PERF_BIAS */
    wrmsr
.Lprobe_energy_performance_bias_poison_done:
    /* Positive software clock-modulation residue.  Duty-cycle seven with the
     * enable bit set is a valid nonzero ownership word while remaining the
     * least disruptive nonzero modulation for the few instructions before
     * the jump.  The CPUID thermal-control and clock-modulation MSR
     * enumeration is the same one the copied trampoline uses. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $1, %eax
    jb .Lprobe_clock_modulation_poison_done
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x400000, %edx            /* thermal-control and clock-modulation MSRs */
    jz .Lprobe_clock_modulation_poison_done
    mov $0x1e, %eax                 /* enabled, duty-cycle seven */
    xor %edx, %edx
    mov $0x19a, %ecx                /* IA32_CLOCK_MODULATION */
    wrmsr
.Lprobe_clock_modulation_poison_done:
    /* Positive thermal interrupt generation residue.  The enable bits are
     * valid architectural control: a nonzero first-instruction sample would
     * mean the replaced kernel's thermal interrupt generation survives into
     * the replacement machine.  Absent facilities keep zero padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $6, %eax
    jb .Lprobe_thermal_interrupt_poison_done
    mov $6, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d                 /* thermal facility evidence */
    test $1, %r14d                  /* digital thermal sensor facility */
    jz .Lprobe_thermal_interrupt_core_poisoned
    mov $1, %eax                    /* high-temperature interrupt enabled */
    xor %edx, %edx
    mov $0x1b2, %ecx                /* IA32_THERM_INTERRUPT */
    wrmsr
.Lprobe_thermal_interrupt_core_poisoned:
    test $0x40, %r14d               /* package thermal management */
    jz .Lprobe_thermal_interrupt_poison_done
    mov $1, %eax                    /* package high-temperature interrupt enabled */
    xor %edx, %edx
    mov $0x1b3, %ecx                /* IA32_PACKAGE_THERM_INTERRUPT */
    wrmsr
.Lprobe_thermal_interrupt_poison_done:
    /* Positive machine-check reporting residue.  Every implemented CTL bank
     * receives the same all-sources reporting composition Tarwin publishes,
     * corrected-interrupt banks receive a valid enable and first-error
     * threshold where the mechanism exists, accessible LMCE routing is armed,
     * and CR4.MCE is opened last exactly as machine-check enablement does.
     * The few instructions before the jump do not depend on an error arriving;
     * zero control reductions at entry can only come from the trampoline's
     * ownership reset.  r8 through r11 still carry helper inputs, so the width
     * loops use only r12 through r15 beside CPUID/MSR scratch. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $1, %eax
    jb .Lprobe_machine_check_poison_done
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    mov %edx, %r15d                 /* MCE/MCA feature evidence */
    test $0x80, %r15d               /* MCE: CR4 master control exists */
    jz .Lprobe_machine_check_poison_done
    test $0x4000, %r15d             /* MCA: machine-check bank architecture */
    jz .Lprobe_machine_check_master_poison
    mov $0x179, %ecx                /* IA32_MCG_CAP */
    rdmsr
    mov %eax, %r14d                 /* capabilities */
    and $0xff, %eax
    test %eax, %eax
    jz .Lprobe_machine_check_master_poison
    cmp $32, %eax
    ja .Lprobe_machine_check_master_poison
    mov %eax, %r13d                 /* implemented bank count */
    test $0x100, %r14d              /* MCG_CTL exists */
    jz .Lprobe_machine_check_global_poisoned
    mov $0xffffffff, %eax
    mov $0xffffffff, %edx
    mov $0x17b, %ecx                /* IA32_MCG_CTL */
    wrmsr
.Lprobe_machine_check_global_poisoned:
    xor %r12d, %r12d
.Lprobe_machine_check_ctl_poison:
    cmp %r13d, %r12d
    jae .Lprobe_machine_check_ctl_poison_done
    mov %r12d, %ecx
    shl $2, %ecx
    add $0x400, %ecx                /* IA32_MCi_CTL */
    mov $0xffffffff, %eax
    mov $0xffffffff, %edx
    wrmsr
    inc %r12d
    jmp .Lprobe_machine_check_ctl_poison
.Lprobe_machine_check_ctl_poison_done:
    test $0x400, %r14d              /* corrected machine-check interrupt */
    jz .Lprobe_machine_check_ctl2_poison_done
    xor %r12d, %r12d
.Lprobe_machine_check_ctl2_poison:
    cmp %r13d, %r12d
    jae .Lprobe_machine_check_ctl2_poison_done
    mov %r12d, %ecx
    add $0x280, %ecx                /* IA32_MCi_CTL2 */
    mov $0x40000001, %eax           /* CMCI enable, first-error threshold */
    xor %edx, %edx
    wrmsr
    inc %r12d
    jmp .Lprobe_machine_check_ctl2_poison
.Lprobe_machine_check_ctl2_poison_done:
    test $0x8000000, %r14d          /* LMCE capability */
    jz .Lprobe_machine_check_master_poison
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0x756e6547, %ebx           /* Intel */
    jne .Lprobe_machine_check_master_poison
    cmp $0x49656e69, %edx
    jne .Lprobe_machine_check_master_poison
    cmp $0x6c65746e, %ecx
    jne .Lprobe_machine_check_master_poison
    mov $0x3a, %ecx                 /* IA32_FEATURE_CONTROL */
    rdmsr
    and $0x100001, %eax
    cmp $0x100001, %eax
    jne .Lprobe_machine_check_master_poison
    mov $1, %eax                    /* local machine-check delivery */
    xor %edx, %edx
    mov $0x4d0, %ecx                /* IA32_MCG_EXT_CTL */
    wrmsr
.Lprobe_machine_check_master_poison:
    mov %cr4, %rax
    bts $6, %rax                    /* MCE: reporting master enable */
    mov %rax, %cr4
.Lprobe_machine_check_poison_done:
    /* Positive vector-state-control residue.  Tarwin's admitted machine has
     * XSAVE and AVX, so the data lane can be poisoned under XCR0=7 and every
     * valid optional component before the final narrowing below.  CR0.EM/TS
     * are armed immediately before the jump while OSXSAVE remains open.  The
     * copied trampoline must restore the boot vector baseline before its own
     * XSETBV; the entered kernel's exact evidence is proof of that restoration
     * rather than reset state. */
    mov %cr4, %rax
    bts $9, %rax                    /* OSFXSR */
    bts $10, %rax                   /* OSXMMEXCPT */
    bts $18, %rax                   /* OSXSAVE */
    mov %rax, %cr4
    /* Positive vector-data residue beside the control residue.  The x87
     * control word is given a legal rounding/precision difference, FLD1
     * makes the tag word non-empty, MXCSR receives sticky exception
     * evidence, and every xmm/ymm lane is made nonzero.  The final narrowing
     * to XCR0=3 below leaves AVX data physically intact while making it
     * inaccessible: the trampoline must erase the lane, not merely close the
     * component mask. */
    fldcw probe_x87_poison_control(%rip)
    fld1
    ldmxcsr probe_mxcsr_poison(%rip)
    mov $7, %eax                    /* x87, SSE and AVX */
    xor %edx, %edx
    xor %ecx, %ecx
    xsetbv
    vmovdqu probe_vector_poison(%rip), %ymm0
.irp n,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15
    vmovdqu %ymm0, %ymm\n
.endr
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb .Lprobe_vector_poison_narrow
    mov $0xd, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r13d                 /* valid user XCR0 components */
    mov %edx, %r11d
    mov %r13d, %eax
    mov %r11d, %edx
    xor %ecx, %ecx
    xsetbv
    /* ENQCMD PASID, MPX supervisor bounds configuration and APX extended
     * integer lanes are independent live thread or memory-naming residue.
     * Poison them while the complete user-component mask is open; the final
     * narrowing below then makes survival observable only if the trampoline
     * physically erases or resets the state rather than merely closing XSAVE
     * components. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_vector_residue_poison_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %ebx, %r12d                 /* MPX evidence */
    mov %ecx, %r14d                 /* ENQCMD evidence */
    mov %eax, %r15d                 /* leaf-7 subleaf count */
    mov %edx, %r9d                  /* subleaf-zero feature evidence */
    test $0x20000000, %r14d         /* ENQCMD */
    jz .Lprobe_pasid_poison_done
    mov $0x80000053, %eax           /* valid PASID 0x53 */
    xor %edx, %edx
    mov $0xd93, %ecx                /* IA32_PASID */
    wrmsr
.Lprobe_pasid_poison_done:
    test $0x4000, %r12d             /* MPX */
    jz .Lprobe_mpx_poison_done
    mov %r13d, %eax
    and $0x18, %eax                 /* BNDREGS and BNDCSR */
    cmp $0x18, %eax
    jne .Lprobe_mpx_poison_done
    mov $0x1001, %eax               /* enabled, canonical nonzero directory */
    xor %edx, %edx
    mov $0xd90, %ecx                /* IA32_BNDCFGS */
    wrmsr
    /* Poison the user half of MPX as live XSAVE state as well.  Build a
     * standard-format image whose XSTATE_BV selects BNDREGS and BNDCSR, give
     * every bound register nonzero upper/lower words and make BNDCFGU a
     * valid enabled configuration naming a canonical nonzero user directory.
     * XRSTOR loads that exact component pair while every user component is
     * open; narrowing XCR0 below then cannot erase it. */
    lea probe_mpx_poison_image(%rip), %r8
    movq $0x18, 512(%r8)            /* XSTATE_BV: BNDREGS and BNDCSR */
    mov $0xd, %eax
    mov $3, %ecx                    /* BNDREGS */
    cpuid
    cmp $64, %eax
    jb .Lprobe_mpx_poison_done
    mov %ebx, %r9d                  /* standard-format component offset */
    lea 64(%rbx), %rax
    cmp $2048, %rax
    ja .Lprobe_mpx_poison_done
    lea (%r8,%r9), %rdx
    mov $-1, %rax
    mov %rax, 0(%rdx)
    mov %rax, 8(%rdx)
    mov %rax, 16(%rdx)
    mov %rax, 24(%rdx)
    mov %rax, 32(%rdx)
    mov %rax, 40(%rdx)
    mov %rax, 48(%rdx)
    mov %rax, 56(%rdx)
    mov $0xd, %eax
    mov $4, %ecx                    /* BNDCSR */
    cpuid
    cmp $64, %eax
    jb .Lprobe_mpx_poison_done
    mov %ebx, %r9d                  /* standard-format component offset */
    lea 64(%rbx), %rax
    cmp $2048, %rax
    ja .Lprobe_mpx_poison_done
    lea (%r8,%r9), %rdx
    mov $0x1001, %eax               /* enabled, canonical nonzero directory */
    mov %rax, 0(%rdx)               /* BNDCFGU; BNDSTATUS remains zero */
    mov $0x18, %eax                 /* restore exactly BNDREGS and BNDCSR */
    xor %edx, %edx
    xrstor64 (%r8)
.Lprobe_mpx_poison_done:
    test %r15d, %r15d               /* leaf-7 subleaf one exists */
    jz .Lprobe_vector_residue_poison_done
    mov $7, %eax
    mov $1, %ecx
    cpuid
    test $0x200000, %edx            /* APX_F */
    jz .Lprobe_vector_residue_poison_done
    test $0x80000, %r13d            /* XCR0 component 19: R16...R31 */
    jz .Lprobe_vector_residue_poison_done
    /* movabs $0x123456789abcdef0,%r16 through %r31, exact REX2 bytes.
     * Every architectural 64-bit lane is nonzero, so closing component 19
     * cannot itself produce the entered kernel's zero reduction. */
    .byte 0xd5,0x18,0xb8,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x18,0xb9,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x18,0xba,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x18,0xbb,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x18,0xbc,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x18,0xbd,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x18,0xbe,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x18,0xbf,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x19,0xb8,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x19,0xb9,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x19,0xba,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x19,0xbb,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x19,0xbc,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x19,0xbd,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x19,0xbe,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
    .byte 0xd5,0x19,0xbf,0xf0,0xde,0xbc,0x9a,0x78,0x56,0x34,0x12
.Lprobe_vector_residue_poison_done:
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_vector_poison_narrow
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    mov %ebx, %r12d                 /* AVX-512 evidence */
    mov %ecx, %r14d                 /* protection-key evidence */
    mov %edx, %r15d                 /* AMX evidence */
    /* Where the complete wide-vector component triple exists, poison every
     * zmm register and every opmask register as well.  Writing ymm above
     * cannot reach these upper lanes, so they are independent positive
     * evidence rather than a wider restatement of the same residue. */
    mov %r13d, %eax
    and $0xe0, %eax
    cmp $0xe0, %eax
    jne .Lprobe_opmask_poison_done
    test $0x10000, %r12d            /* AVX512F */
    jz .Lprobe_opmask_poison_done
    vmovdqu64 probe_vector_poison(%rip), %zmm0
.irp n,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    vmovdqa64 %zmm0, %zmm\n
.endr
    test $0x40000000, %r12d         /* AVX512BW: 64-bit opmask moves */
    jz .Lprobe_opmask_poison_word
    mov $-1, %rax
.irp n,0,1,2,3,4,5,6,7
    kmovq %rax, %k\n
.endr
    jmp .Lprobe_opmask_poison_done
.Lprobe_opmask_poison_word:
    mov $0xffff, %eax
.irp n,0,1,2,3,4,5,6,7
    kmovw %eax, %k\n
.endr
.Lprobe_opmask_poison_done:
    /* User key rights are per-thread data-plane residue.  PKE was already
     * armed as control residue at startup where PKU exists, so WRPKRU is
     * architecturally legal here on exactly the machines that can carry the
     * state across the jump. */
    test $8, %r14d                  /* PKU */
    jz .Lprobe_pkru_poison_done
    test $0x200, %r13d              /* XCR0 component 9 */
    jz .Lprobe_pkru_poison_done
    mov $0x55555555, %eax
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru
.Lprobe_pkru_poison_done:
    /* A one-row, one-byte tile in palette one is a minimal valid nonzero
     * AMX composition.  Loading the configuration makes the architectural
     * tile file live; TILERELEASE in the trampoline must erase both sides
     * before the entered kernel can measure a zero configuration. */
    test $0x1000000, %r15d          /* AMX-TILE */
    jz .Lprobe_amx_poison_done
    mov %r13d, %eax
    and $0x60000, %eax
    cmp $0x60000, %eax
    jne .Lprobe_amx_poison_done
    ldtilecfg probe_amx_poison_config(%rip)
.Lprobe_amx_poison_done:
.Lprobe_vector_poison_narrow:
    mov $3, %eax                    /* x87 and SSE, but not AVX */
    xor %edx, %edx
    xor %ecx, %ecx
    xsetbv
    /* Positive supervisor-extended-state residue where the machine has
     * XSAVES and a supervisor component Tarwin can arm: component 12 is CET_S
     * and component 14 is the user-interrupt register file in IA32_XSS.  The
     * leaf D component bitmap is the write-validity evidence for both; leaf 7
     * ties each component to its feature.  On a machine without either pair
     * the residue cannot be installed architecturally, so the zero sample is
     * absence rather than a skipped positive case; host predicate tests cover
     * the nonzero refusal. */
    xor %r12d, %r12d                /* supervisor component mask */
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb .Lprobe_xss_poison_done
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    test $8, %eax                   /* XSAVES/XRSTORS */
    jz .Lprobe_xss_poison_done
    mov %ecx, %r13d                 /* implemented supervisor components */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_xss_poison_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x80, %ecx                /* CET_SS */
    jz .Lprobe_xss_uintr_poison
    test $0x1000, %r13d             /* CET supervisor component implemented */
    jz .Lprobe_xss_uintr_poison
    or $0x1000, %r12d               /* XSAVE component 12: CET supervisor state */
.Lprobe_xss_uintr_poison:
    test $0x20, %edx                /* user interrupts */
    jz .Lprobe_xss_poison_write
    test $0x4000, %r13d             /* user-interrupt component implemented */
    jz .Lprobe_xss_poison_write
    or $0x4000, %r12d               /* XSAVE component 14: user-interrupt state */
.Lprobe_xss_poison_write:
    test %r12d, %r12d
    jz .Lprobe_xss_poison_done
    mov %r12d, %eax
    xor %edx, %edx
    mov $0xda0, %ecx                /* IA32_XSS */
    wrmsr
.Lprobe_xss_poison_done:
    /* Positive lazy-component residue where XFD exists for XTILEDATA: bit
     * 18 is the first-use fault of the stopped thread.  Component evidence
     * is needed as well as the mechanism bit because both XFD MSRs are
     * bitmaps whose writable bits are enumerated component by component.
     * The trampoline must return the control to the reset handoff rather
     * than carrying that thread policy across kernels. */
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb .Lprobe_xfd_poison_done
    mov $0xd, %eax
    mov $1, %ecx
    cpuid
    test $0x10, %eax                /* XFD */
    jz .Lprobe_xfd_poison_done
    mov $0xd, %eax
    mov $18, %ecx
    cpuid
    test $4, %ecx                   /* XTILEDATA is XFD-controlled */
    jz .Lprobe_xfd_poison_done
    mov $0x40000, %eax              /* XSAVE component 18: XTILEDATA */
    xor %edx, %edx
    mov $0x1c4, %ecx                /* IA32_XFD */
    wrmsr
    /* The sticky fault answer is positive residue as well as the control
     * mask: a first use consumed by the stopped thread would leave exactly
     * this component number for the next kernel to misattribute. */
    mov $0x1c5, %ecx                /* IA32_XFD_ERR */
    wrmsr
.Lprobe_xfd_poison_done:
    /* Refresh dormant supervisor-key residue immediately before the jump as
     * well. The startup-time poison above proves nothing if a later control
     * path rewrote the register; this machine-enumerated write makes the
     * entered zero sample direct evidence of the copied trampoline's reset. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lprobe_pkrs_poison_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x80000000, %ecx            /* PKS */
    jz .Lprobe_pkrs_poison_done
    mov $0x55555555, %eax
    xor %edx, %edx
    mov $0x6e1, %ecx                  /* IA32_PKRS */
    wrmsr
.Lprobe_pkrs_poison_done:
    /* Positive memory-type and cache-control residue.  Write-combining is a
     * legal type in every PAT entry and differs from the architectural reset
     * table in every entry, while the few instructions before the jump perform
     * no data memory write whose caching behaviour matters.  The copied
     * trampoline must restore the exact reset PAT rather than merely close a
     * master enable.  CR0.CD/NW are then both armed: they are independent
     * memory controls of the old kernel, and the conditional writeback-
     * invalidate in the copied trampoline is part of the handoff being
     * exercised rather than a performance shortcut around dirty cache state. */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x10000, %edx             /* PAT */
    jz .Lprobe_pat_poison_done
    mov $0x01010101, %eax           /* every entry WC rather than the reset table */
    mov %eax, %edx
    mov $0x277, %ecx                /* IA32_PAT */
    wrmsr
.Lprobe_pat_poison_done:
    mov %cr0, %rax
    bts $30, %rax                   /* CD */
    bts $29, %rax                   /* NW */
    mov %rax, %cr0
    /* Positive branch-trace and architectural last-branch-record residue.
     * IA32_DEBUGCTL is given only inert control bits: LBR/BTF on Intel, or
     * bus-lock detection alone where that architectural feature is what proves
     * the register on another vendor. No TR or BTS bit is opened, so the
     * nonzero debug-store area pointer remains dormant legal composition
     * rather than a live memory writer in the probe. On an architectural-LBR
     * machine the maximum depth is written first, the smallest supported
     * depth second, and one record plus the Last Event Record are then given
     * nonzero source, destination and metadata before LBREn opens. The depth
     * transition exercises the trampoline's restoration of the exact maximum
     * reset handoff, while the record words prove that its depth write really
     * performed the architectural entry reset rather than merely changing a
     * control register. r8 through r11 still hold the helper inputs, so this
     * block uses only r12-r15 for machine evidence. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r15d                 /* maximum basic leaf */
    mov %ebx, %r12d
    mov %edx, %r13d
    mov %ecx, %r14d
    xor %r11d, %r11d                /* 1 Intel DEBUGCTL, 2 bus-lock evidence */
    cmp $0x756e6547, %r12d          /* Intel */
    jne .Lprobe_branch_poison_feature
    cmp $0x49656e69, %r13d
    jne .Lprobe_branch_poison_feature
    cmp $0x6c65746e, %r14d
    jne .Lprobe_branch_poison_feature
    mov $1, %r11d
    jmp .Lprobe_branch_poison_debugctl
.Lprobe_branch_poison_feature:
    cmp $7, %r15d
    jb .Lprobe_branch_poison_debugctl
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x1000000, %ecx           /* bus-lock detection */
    jz .Lprobe_branch_poison_debugctl
    mov $2, %r11d
.Lprobe_branch_poison_debugctl:
    test %r11d, %r11d
    jz .Lprobe_branch_poison_debug_store
    mov $3, %eax                    /* Intel: LBR and BTF, no trace output */
    cmp $2, %r11d
    jne .Lprobe_branch_poison_debugctl_write
    mov $4, %eax                    /* non-Intel evidence: bus-lock detect only */
.Lprobe_branch_poison_debugctl_write:
    xor %edx, %edx
    mov $0x1d9, %ecx                /* IA32_DEBUGCTL */
    wrmsr
.Lprobe_branch_poison_debug_store:
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x200000, %edx            /* debug-store architecture */
    jz .Lprobe_branch_poison_arch_lbr
    lea probe_pebs_area(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0x600, %ecx                /* IA32_DS_AREA */
    wrmsr
.Lprobe_branch_poison_arch_lbr:
    cmp $0x756e6547, %r12d          /* architectural LBR is Intel evidence */
    jne .Lprobe_branch_poison_done
    cmp $0x49656e69, %r13d
    jne .Lprobe_branch_poison_done
    cmp $0x6c65746e, %r14d
    jne .Lprobe_branch_poison_done
    cmp $7, %r15d
    jb .Lprobe_branch_poison_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x80000, %edx             /* ARCH_LBRS */
    jz .Lprobe_branch_poison_done
    cmp $0x1c, %r15d
    jb .Lprobe_branch_poison_done
    mov $0x1c, %eax
    xor %ecx, %ecx
    cpuid
    and $0xff, %eax                 /* supported-depth bitmap */
    jz .Lprobe_branch_poison_done
    bsf %eax, %r10d                 /* lowest supported index */
    bsr %eax, %r11d                 /* highest supported index */
    inc %r10d
    shl $3, %r10d                   /* smallest supported depth */
    inc %r11d
    shl $3, %r11d                   /* maximum/reset depth */
    mov %r11d, %eax
    xor %edx, %edx
    mov $0x14cf, %ecx               /* IA32_LBR_DEPTH */
    wrmsr
    mov %r10d, %eax                 /* reduced nonzero composition where distinct */
    xor %edx, %edx
    mov $0x14cf, %ecx
    wrmsr
    mov $0x1000, %eax
    xor %edx, %edx
    mov $0x1500, %ecx               /* IA32_LBR_0_FROM_IP */
    wrmsr
    mov $0x2000, %eax
    xor %edx, %edx
    mov $0x1600, %ecx               /* IA32_LBR_0_TO_IP */
    wrmsr
    mov $1, %eax
    xor %edx, %edx
    mov $0x1200, %ecx               /* IA32_LBR_0_INFO */
    wrmsr
    mov $0x3000, %eax
    xor %edx, %edx
    mov $0x1dd, %ecx                /* IA32_LER_FROM_IP */
    wrmsr
    mov $0x4000, %eax
    xor %edx, %edx
    mov $0x1de, %ecx                /* IA32_LER_TO_IP */
    wrmsr
    mov $1, %eax
    xor %edx, %edx
    mov $0x1e0, %ecx                /* IA32_LER_INFO */
    wrmsr
    mov $1, %eax                    /* LBREn */
    xor %edx, %edx
    mov $0x14ce, %ecx               /* IA32_LBR_CTL */
    wrmsr
.Lprobe_branch_poison_done:
    /* Positive performance-monitor and statistical-profiling residue where
     * the machine enumerates it.  The first implemented general counter is
     * given an in-kernel instruction-retired event with interrupt delivery
     * enabled, its fixed or global enables are opened, and Intel's dormant
     * PEBS composition or AMD's IBS operation control is armed.  The few
     * instructions before the copied trampoline cannot plausibly retire
     * enough operations to overflow a reset-width counter, so this does not
     * depend on handling a profiling interrupt; it makes the entered zero
     * samples direct proof that active counting and dormant memory-writing
     * composition did not cross the ownership boundary. r8 through r11 still
     * hold the helper inputs, so this block uses only rdi, rsi and r12-r15
     * for machine evidence. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %ebx, %r12d
    mov %edx, %r13d
    mov %ecx, %r14d
    mov %eax, %r15d
    cmp $0x756e6547, %r12d          /* Intel */
    jne .Lprobe_perf_poison_try_amd
    cmp $0x49656e69, %r13d
    jne .Lprobe_perf_poison_done
    cmp $0x6c65746e, %r14d
    je .Lprobe_perf_poison_intel
    jmp .Lprobe_perf_poison_done
.Lprobe_perf_poison_try_amd:
    cmp $0x68747541, %r12d          /* AMD */
    jne .Lprobe_perf_poison_done
    cmp $0x69746e65, %r13d
    jne .Lprobe_perf_poison_done
    cmp $0x444d4163, %r14d
    je .Lprobe_perf_poison_amd
    jmp .Lprobe_perf_poison_done

.Lprobe_perf_poison_intel:
    cmp $0xa, %r15d
    jb .Lprobe_perf_poison_done
    mov $0xa, %eax
    xor %ecx, %ecx
    cpuid
    mov %edx, %r12d                 /* fixed count */
    mov %ecx, %r13d                 /* fixed bitmap */
    mov %eax, %r14d
    shr $8, %r14d
    and $0xff, %r14d                /* general count */
    and $0xff, %eax
    cmp $2, %eax
    jb .Lprobe_perf_poison_done
    mov %edx, %eax
    and $0x1f, %eax
    or %r13d, %eax
    jz .Lprobe_perf_poison_intel_pebs
    mov $1, %eax                    /* fixed counter zero, supervisor enabled */
    xor %edx, %edx
    mov $0x38d, %ecx                /* IA32_FIXED_CTR_CTRL */
    wrmsr
.Lprobe_perf_poison_intel_pebs:
    /* PEBS positive residue requires the architectural debug-store bank and IA32_MISC_ENABLE's PEBS-unavailable bit clear.
     * Configure the dormant area before any counter is enabled: a positive
     * proof must not make even one counting instruction use memory owned by
     * accident.  The area points at the probe's own valid low memory; an
     * impossible immediate overflow after the enables open would be a probe
     * defect rather than tolerable handoff state. */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    test $0x200000, %edx            /* DS */
    jz .Lprobe_perf_poison_intel_event
    test $4, %ecx                   /* DTES64 */
    jz .Lprobe_perf_poison_intel_event
    test $0x8000, %ecx              /* PDCM */
    jz .Lprobe_perf_poison_intel_event
    mov $0x1a0, %ecx                /* IA32_MISC_ENABLE */
    rdmsr
    test $0x1000, %eax              /* PEBS unavailable */
    jnz .Lprobe_perf_poison_intel_event
    test %r14d, %r14d               /* PEBS is a general counter's assist */
    jz .Lprobe_perf_poison_intel_event
    xor %eax, %eax
    xor %edx, %edx
    mov $0xc1, %ecx                 /* IA32_PMC0: no accidental overflow */
    wrmsr
    mov $1, %eax                    /* PEBS through counter zero */
    xor %edx, %edx
    mov $0x3f1, %ecx                /* IA32_PEBS_ENABLE */
    wrmsr
    lea probe_pebs_area(%rip), %rax
    lea 0x200(%rax), %rcx           /* first record */
    mov %rcx, 0x20(%rax)            /* PEBS base */
    mov %rcx, 0x28(%rax)            /* PEBS index */
    lea 0x1000(%rax), %rcx
    mov %rcx, 0x30(%rax)            /* PEBS maximum */
    mov %rcx, 0x38(%rax)            /* PEBS threshold */
    mov %rax, %rdx
    shr $32, %rdx
    mov $0x600, %ecx                /* IA32_DS_AREA */
    wrmsr
    mov $0x345, %ecx                /* IA32_PERF_CAPABILITIES */
    rdmsr
    shr $8, %eax
    and $0xf, %eax                  /* PEBS_FMT */
    cmp $4, %eax
    jb .Lprobe_perf_poison_intel_event
    mov $1, %eax                    /* memory-information group */
    xor %edx, %edx
    mov $0x3f2, %ecx                /* IA32_PEBS_DATA_CFG */
    wrmsr
.Lprobe_perf_poison_intel_event:
    test %r14d, %r14d
    jz .Lprobe_perf_poison_intel_fixed_enable
    mov $0x5300c0, %eax             /* instructions retired, ring 0, INT */
    xor %edx, %edx
    mov $0x186, %ecx                /* IA32_PERFEVTSEL0 */
    wrmsr
.Lprobe_perf_poison_intel_fixed_enable:
    xor %edx, %edx
    mov %r12d, %eax
    and $0x1f, %eax
    or %r13d, %eax
    jz .Lprobe_perf_poison_intel_global
    mov $1, %edx                    /* fixed counter zero in bits 32...63 */
.Lprobe_perf_poison_intel_global:
    xor %eax, %eax
    test %r14d, %r14d
    setne %al                       /* general counter zero where it exists */
    mov $0x38f, %ecx                /* IA32_PERF_GLOBAL_CTRL */
    wrmsr
    jmp .Lprobe_perf_poison_done
.Lprobe_perf_poison_amd:
    mov $0x80000000, %eax
    cpuid
    mov %eax, %r15d
    cmp $0x80000001, %eax
    jb .Lprobe_perf_poison_done
    mov $0x80000001, %eax
    xor %ecx, %ecx
    cpuid
    mov %ecx, %r12d
.Lprobe_perf_poison_amd_counter:
    mov $0xc0010000, %ecx           /* legacy event-select zero */
    test $0x800000, %r12d
    jz .Lprobe_perf_poison_amd_event
    mov $0xc0010200, %ecx           /* extended event-select zero */
.Lprobe_perf_poison_amd_event:
    mov $0x5300c0, %eax
    xor %edx, %edx
    wrmsr
    cmp $0x80000022, %r15d
    jb .Lprobe_perf_poison_amd_ibs
    mov $0x80000022, %eax
    xor %ecx, %ecx
    cpuid
    test $1, %eax                   /* PerfMonV2 */
    jz .Lprobe_perf_poison_amd_ibs
    mov $1, %eax
    xor %edx, %edx
    mov $0xc0000301, %ecx           /* AMD global control */
    wrmsr
.Lprobe_perf_poison_amd_ibs:
    test $0x400, %r12d              /* IBS */
    jz .Lprobe_perf_poison_done
    cmp $0x8000001b, %r15d
    jb .Lprobe_perf_poison_done
    mov $0x8000001b, %eax
    xor %ecx, %ecx
    cpuid
    and $0xd, %eax                  /* FFV, OpSam and RdWrOpCnt */
    cmp $0xd, %eax
    jne .Lprobe_perf_poison_done
    mov $0x20100, %eax              /* IbsOpEn and a valid 0x1000-cycle interval */
    xor %edx, %edx
    mov $0xc0011033, %ecx           /* IBS_OP_CTL */
    wrmsr
.Lprobe_perf_poison_done:
    /* Positive processor-trace composition residue where the machine has the
     * feature. TraceEn itself remains closed: the point here is not to depend
     * on a model-specific packet cadence, but to give the trampoline nonzero
     * dormant control, output, CR3-filter, address-filter and trigger
     * ownership which its entered neutral samples can only explain through
     * erasure. The output base is the probe's own aligned low page and the
     * output cursor is a legal nonzero 4 KiB mask with a small in-range
     * output offset, so even the dormant file is legal composition rather
     * than a reserved-bit probe. STATUS is poisoned with its two architectural
     * sticky report bits, Error and Stopped: both are writable while TraceEn
     * is closed, so their absence from the normalized writable-status
     * evidence is positive proof of the trampoline's final status erasure
     * rather than merely reset-state padding. */
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r15d                 /* maximum basic leaf */
    cmp $0x756e6547, %ebx           /* Intel */
    jne .Lprobe_pt_poison_done
    cmp $0x49656e69, %edx
    jne .Lprobe_pt_poison_done
    cmp $0x6c65746e, %ecx
    jne .Lprobe_pt_poison_done
    cmp $7, %r15d
    jb .Lprobe_pt_poison_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x2000000, %ebx           /* Intel Processor Trace */
    jz .Lprobe_pt_poison_done
    cmp $0x14, %r15d
    jb .Lprobe_pt_poison_done
    mov $0x14, %eax
    xor %ecx, %ecx
    cpuid
    mov %eax, %r14d                 /* maximum leaf-14 subleaf */
    mov %ebx, %r12d                 /* trace capabilities */
    mov %ecx, %r13d                 /* output capabilities */
    xor %r15d, %r15d                /* capped address-range count */
    xor %ebp, %ebp                  /* capped trigger-configuration count */
    cmp $1, %r14d
    jb .Lprobe_pt_poison_counts_done
    mov $0x14, %eax
    mov $1, %ecx
    cpuid
    mov %eax, %ebx                  /* subleaf-one count evidence */
    and $7, %eax
    cmp $4, %eax
    jbe .Lprobe_pt_poison_range_count_done
    mov $4, %eax
.Lprobe_pt_poison_range_count_done:
    mov %eax, %r15d
    mov %ebx, %eax
    shr $8, %eax
    and $7, %eax
    cmp $8, %eax
    jbe .Lprobe_pt_poison_trigger_count_done
    mov $8, %eax
.Lprobe_pt_poison_trigger_count_done:
    mov %eax, %ebp
.Lprobe_pt_poison_counts_done:
    mov $0x2000, %eax               /* BranchEn, with TraceEn closed */
    xor %edx, %edx
    mov $0x570, %ecx                /* IA32_RTIT_CTL */
    wrmsr
    test $5, %r13d                  /* ToPA or single-range output */
    jz .Lprobe_pt_poison_cr3
    lea probe_pebs_area(%rip), %rax /* aligned low-memory output identity */
    mov %rax, %rdx
    shr $32, %rdx
    mov $0x560, %ecx                /* IA32_RTIT_OUTPUT_BASE */
    wrmsr
    mov $0xfff, %eax                /* nonzero contiguous 4 KiB mask */
    mov $1, %edx                    /* small in-range output offset */
    mov $0x561, %ecx                /* IA32_RTIT_OUTPUT_MASK_PTRS */
    wrmsr
.Lprobe_pt_poison_cr3:
    test $1, %r12d                  /* CR3 filtering */
    jz .Lprobe_pt_poison_filters
    mov $0x1000, %eax
    xor %edx, %edx
    mov $0x572, %ecx                /* IA32_RTIT_CR3_MATCH */
    wrmsr
.Lprobe_pt_poison_filters:
    test $4, %r12d                  /* IP filtering */
    jz .Lprobe_pt_poison_triggers
    xor %r14d, %r14d
.Lprobe_pt_poison_filter_loop:
    cmp %r15d, %r14d
    jae .Lprobe_pt_poison_triggers
    mov %r14d, %eax
    shl $1, %eax
    add $0x580, %eax
    mov %eax, %ecx
    mov $0x1000, %eax               /* canonical range start */
    xor %edx, %edx
    wrmsr
    inc %ecx
    mov $0x2000, %eax               /* canonical range end */
    wrmsr
    inc %r14d
    jmp .Lprobe_pt_poison_filter_loop
.Lprobe_pt_poison_triggers:
    test $0x200, %r12d              /* Processor Trace Trigger Tracing */
    jz .Lprobe_pt_poison_status
    xor %r14d, %r14d
.Lprobe_pt_poison_trigger_loop:
    cmp %ebp, %r14d
    jae .Lprobe_pt_poison_status
    mov %r14d, %eax
    add $0x568, %eax                /* IA32_RTIT_TRIGGER0_CFG + index */
    mov %eax, %ecx
    mov $0x8000, %eax               /* trigger unit zero enabled, no action */
    xor %edx, %edx
    wrmsr
    inc %r14d
    jmp .Lprobe_pt_poison_trigger_loop
.Lprobe_pt_poison_status:
    mov $0x30, %eax                 /* Error and Stopped sticky reports */
    xor %edx, %edx
    mov $0x571, %ecx                /* IA32_RTIT_STATUS */
    wrmsr
.Lprobe_pt_poison_done:
    /* CPUID and WRMSR consume rcx and rdx; restore the two architectural
     * inputs those registers carry before the remaining residue setup. */
    mov %r10, %rdx
    mov %r11, %rcx
    /* OSXSAVE deliberately remains open here: the copied trampoline must
     * use it for its own XCR0 reset and then close it again for the entry
     * baseline rather than merely finding the control closed. */
    mov %cr0, %rax
    bts $2, %rax                    /* EM */
    bts $3, %rax                    /* TS */
    mov %rax, %cr0
  mov %r8, %rdi
    mov %r9, %rsi
    mov %r10, %rdx
    mov %r11, %rcx
    /* Hardware breakpoints are unconditional x64 residue.  Arm slot zero
     * with its local enable and put nonzero addresses in the other slots, so
     * the entered kernel's zero sample proves the trampoline removed both
     * execution control and address residue rather than inheriting a reset
     * machine.  DR7 is written after the addresses, the reverse of the
     * production clear order. */
    movabs $0x5151515151515151, %rax
    mov %rax, %dr0
    mov %rax, %dr1
    mov %rax, %dr2
    mov %rax, %dr3
    mov $1, %rax                  /* L0: slot zero enabled */
    mov %rax, %dr7
    /* Positive IDTR residue.  The GDT descriptor has exactly the pseudo-
     * descriptor shape and a nonzero table base; it is not a valid
     * interrupt table, but no exception is expected in the few instructions
     * before the trampoline.  The entered kernel's zero base/limit sample
     * proves the copied page removed control of that failure edge rather
     * than observing a reset table. */
    lidt probe_gdtr(%rip)
    /* Leave user timestamp-counter and performance-counter access open as
     * positive residue, and enable Key Locker or user-interrupt instruction
     * state where the machine enumerates it.  The trampoline owns every
     * polarity here: TSD must become set fail closed, while PCE, KL and
     * UINTR must be gone rather than carried as the entered kernel's first
     * user/instruction composition. */
    mov %cr4, %rax
    btr $2, %rax                    /* TSD clear: user RDTSC open */
    bts $8, %rax                    /* PCE set: user RDPMC open */
    mov %rax, %r12
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb .Lpoison_cr4_write
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x800000, %ecx            /* CPUID.7.0:ECX bit 23: Key Locker */
    jz .Lpoison_uintr
    bts $19, %r12                   /* KL */
.Lpoison_uintr:
    test $0x20, %edx                /* CPUID.7.0:EDX bit 5: user interrupts */
    jz .Lpoison_cr4_write
    bts $25, %r12                   /* UINTR */
.Lpoison_cr4_write:
    mov %r12, %rax
    mov %rax, %cr4
    /* Positive user-interrupt file residue where the mechanism exists.  The
     * master enable above makes the writes unambiguously architectural, but
     * no user interrupt can be delivered at CPL0 in the few instructions
     * before the jump.  The values use valid canonical low memory and legal
     * notification/table shapes: pending vector zero, a nonzero handler and
     * red-zone adjustment, vector 0x30 with eight table entries, and the
     * probe's aligned UPID and UITT; STUI then leaves the independent UIF
     * delivery mask set.  The trampoline must erase the whole dormant file
     * and flag rather than only close CR4.UINTR.  CPUID and WRMSR consume
     * the two architectural inputs in rcx and rdx, so preserve them across
     * the feature test and register writes. */
    mov %rdx, %r14
    mov %rcx, %r15
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $7, %eax
    jb .Lpoison_uintr_file_done
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x20, %edx                /* CPUID.7.0:EDX bit 5: user interrupts */
    jz .Lpoison_uintr_file_done
    mov $1, %eax                    /* user-interrupt vector zero pending */
    xor %edx, %edx
    mov $0x985, %ecx                /* IA32_UINTR_RR */
    wrmsr
    mov $0x1000, %eax               /* canonical handler identity */
    xor %edx, %edx
    mov $0x986, %ecx                /* IA32_UINTR_HANDLER */
    wrmsr
    mov $0x80, %eax                 /* ordinary red-zone stack adjustment */
    xor %edx, %edx
    mov $0x987, %ecx                /* IA32_UINTR_STACKADJUST */
    wrmsr
    mov $7, %eax                    /* eight target-table entries */
    mov $0x30, %edx                 /* notification vector 0x30 */
    mov $0x988, %ecx                /* IA32_UINTR_MISC */
    wrmsr
    /* Make routing genuinely usable rather than merely naming memory: UPID
     * notification vector 0x30 is neither outstanding nor suppressed, and
     * target-table entry zero validly routes user vector zero to that UPID. */
    lea probe_uintr_upid(%rip), %rax
    movq $0x300000, (%rax)          /* NV 0x30; ON/SN clear */
    lea probe_uintr_uitt(%rip), %rdx
    movq $1, (%rdx)                 /* V set; UV zero */
    mov %rax, 8(%rdx)               /* UPIDADDR */
    lea probe_uintr_upid(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0x989, %ecx                /* IA32_UINTR_PD */
    wrmsr
    lea probe_uintr_uitt(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    or $1, %rax                     /* valid target-table composition */
    mov $0x98a, %ecx                /* IA32_UINTR_TT */
    wrmsr
    stui                            /* UIF one: independent delivery-mask residue */
.Lpoison_uintr_file_done:
    mov %r14, %rdx
    mov %r15, %rcx
    /* Positive bus-lock violation residue is execution policy rather than
     * live memory traffic: the split/UC disable bits only change how a later
     * locked access faults.  Arm exactly the controls the machine enumerates
     * after all feature probing above; the short remainder uses no split or
     * uncacheable locked memory access. */
    mov %rdx, %r14
    mov %rcx, %r15
    call probe_bus_lock_control_mask
    test %r11d, %r11d
    jz .Lpoison_bus_lock_control_done
    mov $0x33, %ecx                 /* MSR_MEMORY_CTRL */
    rdmsr
    or %r11d, %eax                  /* enumerated split/UC disable controls */
    wrmsr
.Lpoison_bus_lock_control_done:
    mov %r14, %rdx
    mov %r15, %rcx
    /* Positive CPUID-enumeration residue is deliberately armed only after
     * every feature probe above: while LIMIT_CPUID is set, later CPUID leaf
     * admission would itself be corrupted, and XD_DISABLE hides the extended
     * leaf's execute-protection evidence.  The few remaining instructions use
     * no CPUID.  Preserve the trampoline inputs in rcx and rdx across the
     * vendor check and MSR write; every scratch register clobbered here is
     * poisoned immediately below anyway. */
    mov %rdx, %r14
    mov %rcx, %r15
    xor %eax, %eax
    xor %ecx, %ecx
    cpuid
    cmp $0x756e6547, %ebx           /* "Genu" */
    jne .Lpoison_cpuid_enumeration_done
    cmp $0x49656e69, %edx           /* "ineI" */
    jne .Lpoison_cpuid_enumeration_done
    cmp $0x6c65746e, %ecx           /* "ntel" */
    jne .Lpoison_cpuid_enumeration_done
    mov $0x1a0, %ecx                /* IA32_MISC_ENABLE */
    rdmsr
    bts $22, %rax                   /* LIMIT_CPUID */
    bts $2, %rdx                    /* bit 34: XD_DISABLE */
    wrmsr
.Lpoison_cpuid_enumeration_done:
    mov %r14, %rdx
    mov %r15, %rcx
    movabs $0x5151515151515151, %rax
    mov %rax, %rbx
    mov %rax, %rbp
    mov %rax, %rsp
    mov %rax, %r8
    mov %rax, %r9
    mov %rax, %r10
    mov %rax, %r11
    mov %rax, %r12
    mov %rax, %r13
    mov %rax, %r14
    mov %rax, %r15
    /* CR2 is positive fault-address evidence.  Use a canonical page-aligned
     * linear address rather than the noncanonical integer-residue pattern:
     * the point is architectural evidence ownership, not a second integer
     * sample, and no later instruction is allowed to depend on the address. */
    movabs $0x515151515000, %rax
    mov %rax, %cr2
    /* CR8 is positive interrupt-priority control residue.  The maximum
     * priority is the strongest positive evidence and is inert in the poison
     * window because no interrupt controller source is left unmasked. */
    mov $15, %eax
    mov %rax, %cr8
    /* AC, DF, IF, IOPL and NT are positive execution-control residue in one
     * immutable POPFQ image.  It is the final write before the jump: no
     * interrupt controller source is left unmasked to consume the deliberately
     * open processor mask in the one-branch window before the helper closes
     * it.  TF and RF are outside this exact proof: the first is pre-handoff
     * debug quiesce state because it would trap before a clear could execute,
     * and the second is architecturally transient. */
    lea probe_rflags_poison(%rip), %rsp
    popfq
    jmp tarwin_soft_reboot_x64_enter

/* What an application processor runs after its start-up message: real mode
 * at 0x8000, counting at 0x9000 for as long as it runs. */
.code16
probe_ap_code:
1:  lock incl %cs:0x1000
    pause
    jmp 1b
probe_ap_code_end:
.code64

.section .rodata,"a",@progbits
.balign 8
/* The positive pre-jump RFLAGS image: the architectural always-one bit,
 * alignment check, direction, interrupt enable, both I/O-privilege bits and
 * nested task. */
probe_rflags_poison:
    .quad 0x47602
.balign 4096
#include "train.inc"
#endif

.section .data,"aw",@progbits
.balign 64
probe_evidence_words: .zero 8192
.balign 64
probe_vector_poison:
    .quad -1, -1, -1, -1, -1, -1, -1, -1
/* Two KiB is enough for the architectural standard-format MPX component
 * offsets with their 64-byte payloads; CPUID's exact offset evidence is
 * checked before every use.  The image starts zero, so BNDSTATUS and every
 * byte not explicitly poisoned is the architectural zero initial state. */
.balign 64
probe_mpx_poison_image: .zero 2048
.balign 4
probe_x87_poison_control: .word 0x77f
probe_mxcsr_poison: .long 0x3f
.balign 64
probe_amx_poison_config:
    .byte 1, 0                      /* palette one, start row zero */
    .zero 14
    .short 1                        /* tmm0: one column byte */
    .zero 14                        /* tmm1...tmm7 column bytes zero */
    .zero 16                        /* reserved bytes 32...47 */
    .byte 1                         /* tmm0: one row */
    .zero 7                         /* tmm1...tmm7 rows zero */
    .zero 8                         /* reserved bytes 56...63 */
probe_gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
#ifdef PROBE_OLD
    .quad 0x00cf9b000000ffff      /* 0x18: flat 32-bit compatibility code */
probe_gdtr:
    .word 31
    .quad probe_gdt
/* The memory far pointers of the LA57 mode transition. Their offsets are
 * 32-bit because compatibility mode cannot consume more; every target is in
 * the probe's low fixed image. */
.balign 8
probe_far32:
    .long probe_la57_compatibility
    .word 0x18
    .word 0
probe_far64:
    .long probe_la57_64
    .word 0x08
    .word 0
/* Aligned user-interrupt memory objects for the positive poison.  The UPID
 * is the architectural 64-byte posted-notification descriptor; eight initially
 * empty 16-byte entries make the target table legally sized for the MISC value
 * written above before entry zero is made valid. */
.balign 64
probe_uintr_upid: .zero 64
.balign 64
probe_uintr_uitt: .zero 128
/* A valid page-aligned hardware-feedback table for the positive HFI
 * poison.  Its contents are deliberately unimportant: hardware may write
 * capability feedback there while the old kernel still owns the machine. */
.balign 4096
probe_hfi_area: .zero 4096
/* A valid page-aligned debug-store area for the PEBS positive-poison
 * composition.  Counter zero is rewound before any enable, so this memory
 * proves ownership without depending on a record actually being written. */
.balign 4096
probe_pebs_area: .zero 4096
/* The boot identity map: the low 4 GiB with 2 MiB pages. probe_l5 reuses
 * probe_l4 as its first child when the old kernel enters five-level mode. */
.balign 4096
probe_l5:
    .quad probe_l4 + 3
    .zero 4096 - 8
.balign 4096
probe_l4:
    .quad probe_l3 + 3
    .zero 4096 - 8
.balign 4096
probe_l3:
    .quad probe_l2 + 3
    .quad probe_l2 + 4096 + 3
    .quad probe_l2 + 8192 + 3
    .quad probe_l2 + 12288 + 3
    .zero 4096 - 32
.balign 4096
probe_l2:
.set frame, 0
.rept 2048
    .quad frame + 0x83
    .set frame, frame + 0x200000
.endr
#endif
.balign 16
probe_stack_bottom: .zero 262144
probe_stack_top:
#ifndef PROBE_OLD
.section .data.rel.ro,"aw",@progbits
.balign 8
probe_slot_word: .quad _start
#endif
