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
    mov %r8d, %eax
    and $13, %eax                   /* a persistent control exists */
    jz .Lprobe_speculation_done
    mov $0x48, %ecx                 /* IA32_SPEC_CTRL */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, probe_evidence_words + 440(%rip)
.Lprobe_speculation_done:
    lea probe_stack_top(%rip), %rsp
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
 * registers are poisoned. The wrapper first opens the supervisor user-copy
 * aperture with STAC, so the entered kernel's AC-clear evidence is positive
 * rather than observation of reset state. Neither this wrapper nor the
 * helper writes memory or returns, so poisoning rsp cannot corrupt the kernel
 * that made the jump. */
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
    mov $0xc0000080, %ecx         /* IA32_EFER */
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
    /* Leave user timestamp-counter access open as positive residue.  The
     * trampoline owns the inverted control: its entered evidence must have
     * CR4.TSD set, fail closed, before the next kernel publishes a grant. */
    mov %cr4, %rax
    btr $2, %rax
    mov %rax, %cr4
    stac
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
.balign 4096
#include "train.inc"
#endif

.section .data,"aw",@progbits
.balign 8
probe_evidence_words: .zero 456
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
