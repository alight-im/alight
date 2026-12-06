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
    /* Where the processor implements each supervisor control this low-half
     * probe can arm, make it the old kernel's inherited security state so the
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
7:  mov %rax, %cr4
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
 * helper uses memory or returns, so poisoning rsp cannot corrupt the kernel
 * that made the jump. */
function probe_enter_trampoline
    /* Preserve the four helper inputs while CPUID uses rcx and rdx.  The
     * shuffles use only registers: this transition may access no memory. */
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
3:  mov %r8, %rdi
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
probe_evidence_words: .zero 216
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
