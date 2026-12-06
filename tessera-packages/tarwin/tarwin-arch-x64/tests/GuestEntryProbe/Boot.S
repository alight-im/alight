/*
 * Bare-metal execution probe for Tarwin's x64 guest entry (Entry.S:
 * tarwin_x64_svm_run and tarwin_x64_vmx_run).
 *
 * QEMU enters through PVH; this file establishes long mode over an identity
 * map, then builds the smallest guest the processor accepts: 64-bit code at
 * ring 0 on the host's own page tables, with no stack and no interrupts.
 * The processor's own virtualization extension decides which routine runs:
 * SVM (QEMU's emulated AMD CPU) or VMX (an Intel host through KVM).
 *
 * The guest checks that every integer register arrived with the value the
 * spill bank and the RAX word held, changes all of them, and makes a
 * hypercall; the host checks what came back, that its own callee-saved
 * registers, stack pointer and interrupt flag are as they were, and enters
 * again.  The SVM run also checks the state VMRUN does not switch
 * (KernelGSBase stands for it) in both directions, and the VMX run the two
 * failed-entry results.  Any exception in the host is a triple fault, which
 * fails the run.  The serial port and the debug exit device are the
 * harness's reporting path, not kernel functionality.
 */

.equ SPECULATION_NONE, 0
.equ SPECULATION_ALL, 0x22        /* buffers before entry, return stack after exit */

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

.section .text.entry,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld
    lgdt gdtr
    movl $host_l4, %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x20, %eax               /* PAE */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x900, %eax              /* LME and NXE */
    wrmsr
    movl %cr0, %eax
    orl $0x80010021, %eax         /* PE, NE, WP and PG */
    movl %eax, %cr0
    ljmp $8, $long_entry

.code64

.macro FAIL code
    mov $\code, %edi
    jmp fail
.endm

/* The host's callee-saved registers get values a correct routine returns. */
.macro SET_SENTINELS
    mov $0x5e01, %ebx
    mov $0x5e02, %ebp
    mov $0x5e03, %r12d
    mov $0x5e04, %r13d
    mov $0x5e05, %r14d
    mov $0x5e06, %r15d
    mov %rsp, saved_rsp(%rip)
.endm

.macro CHECK_SENTINELS code
    cmp $0x5e01, %rbx
    jne 90f
    cmp $0x5e02, %rbp
    jne 90f
    cmp $0x5e03, %r12
    jne 90f
    cmp $0x5e04, %r13
    jne 90f
    cmp $0x5e05, %r14
    jne 90f
    cmp $0x5e06, %r15
    jne 90f
    cmp saved_rsp(%rip), %rsp
    jne 90f
    pushfq
    pop %rcx
    test $0x200, %ecx             /* interrupts stay disabled */
    jz 91f
90: FAIL \code
91:
.endm

/* spills[i] = base + i, guest RAX word = base + 0x100. */
.macro SET_GUEST base
    lea spills(%rip), %rdi
    mov $\base, %eax
    mov $14, %ecx
92: mov %rax, (%rdi)
    add $8, %rdi
    inc %eax
    dec %ecx
    jnz 92b
    movq $(\base + 0x100), guest_rax(%rip)
.endm

/* Every spill is transform(base + i); rax holds the expected first value
 * and \step what separates neighbours. */
.macro CHECK_SPILLS first, step, code
    lea spills(%rip), %rdi
    mov $\first, %rax
    mov $14, %ecx
93: cmp %rax, (%rdi)
    jne 94f
    add $8, %rdi
    add $\step, %rax
    dec %ecx
    jnz 93b
    jmp 95f
94: FAIL \code
95:
.endm

/* The guest's check of one generation of register values. */
.macro GUEST_CHECK base
    .set guest_index, 0
    .irp register, rbx, rcx, rdx, rsi, rdi, rbp, r8, r9, r10, r11, r12, r13, r14, r15
    cmp $(\base + guest_index), %\register
    jne 99f
    .set guest_index, guest_index + 1
    .endr
    cmp $(\base + 0x100), %rax
    jne 99f
.endm

.macro GUEST_EACH operation
    .irp register, rax, rbx, rcx, rdx, rsi, rdi, rbp, r8, r9, r10, r11, r12, r13, r14, r15
    \operation %\register
    .endr
.endm

.balign 16
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    xor %eax, %eax
    movw %ax, %fs
    movw %ax, %gs
    lea boot_stack_top(%rip), %rsp
    xor %ebp, %ebp
    lidt idtr                     /* empty: any exception is a triple fault */

    /* A task register: VMX refuses a host or a guest without one. */
    lea tss(%rip), %rax
    lea gdt_tss(%rip), %rdi
    mov %ax, 2(%rdi)
    shr $16, %rax
    mov %al, 4(%rdi)
    mov %ah, 7(%rdi)
    shr $16, %rax
    mov %eax, 8(%rdi)
    mov $24, %eax
    ltr %ax

    mov $0x80000001, %eax
    cpuid
    test $4, %ecx                 /* SVM */
    jnz svm_probe
    mov $1, %eax
    cpuid
    test $0x20, %ecx              /* VMX */
    jnz vmx_probe
    FAIL 0x01

/* ---------------------------------------------------------------- SVM */

.equ VMCB_EXIT_CODE, 0x70
.equ VMCB_RIP, 0x578
.equ VMCB_RAX, 0x5f8
.equ VMCB_KERNEL_GS_BASE, 0x620
.equ MSR_KERNEL_GS_BASE, 0xc0000102
.equ HOST_KERNEL_GS_BASE, 0x0000111122223333
.equ GUEST_KERNEL_GS_BASE, 0x0000444455556666
.equ GUEST_KERNEL_GS_BASE_WRITTEN, 0x0000777788889999
.equ SVM_EXIT_VMMCALL, 0x81

.macro SVM_RUN speculation
    lea vmcb(%rip), %rdi
    lea spills(%rip), %rsi
    lea svm_host_state(%rip), %rdx
    mov $\speculation, %ecx
    call tarwin_x64_svm_run
.endm

/* Fails unless the host's KernelGSBase is the value it set. */
.macro CHECK_HOST_KERNEL_GS code
    mov $MSR_KERNEL_GS_BASE, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov $HOST_KERNEL_GS_BASE, %rcx
    cmp %rcx, %rax
    je 96f
    FAIL \code
96:
.endm

svm_probe:
    /* Match production activation's cold-start proof and order: no earlier
       host-state owner, then publish and prove VM_HSAVE_PA before EFER.SVME
       makes VMRUN available. */
    mov $0xc0010117, %ecx         /* VM_HSAVE_PA */
    rdmsr
    or %rdx, %rax
    jz 1f
    FAIL 0x2b
1:  mov $0xc0000080, %ecx         /* IA32_EFER */
    rdmsr
    test $0x1000, %eax
    jz 1f
    FAIL 0x2d
1:  lea svm_host_save(%rip), %r8
    mov %r8, %rax
    mov %r8, %rdx
    shr $32, %rdx
    mov $0xc0010117, %ecx         /* VM_HSAVE_PA */
    wrmsr
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    cmp %r8, %rax
    je 1f
    FAIL 0x27
1:  mov $0xc0000080, %ecx         /* IA32_EFER */
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    or $0x1000, %rax              /* EFER.SVME */
    mov %rax, %r9                 /* exact image the write must publish */
    mov %rax, %rdx
    shr $32, %rdx
    wrmsr
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    cmp %r9, %rax
    je 1f
    FAIL 0x29
1:  mov $HOST_KERNEL_GS_BASE, %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $MSR_KERNEL_GS_BASE, %ecx
    wrmsr

    lea vmcb(%rip), %rdi
    movl $0xffffffff, 0x08(%rdi)  /* every exception */
    movl $0x80000000, 0x0c(%rdi)  /* shutdown */
    movl $3, 0x10(%rdi)           /* VMRUN and VMMCALL */
    movl $1, 0x58(%rdi)           /* ASID */
    movw $16, 0x400(%rdi)         /* ES */
    movw $0xc93, 0x402(%rdi)
    movl $0xffffffff, 0x404(%rdi)
    movw $8, 0x410(%rdi)          /* CS: 64-bit code */
    movw $0xa9b, 0x412(%rdi)
    movl $0xffffffff, 0x414(%rdi)
    movw $16, 0x420(%rdi)         /* SS */
    movw $0xc93, 0x422(%rdi)
    movl $0xffffffff, 0x424(%rdi)
    movw $16, 0x430(%rdi)         /* DS */
    movw $0xc93, 0x432(%rdi)
    movl $0xffffffff, 0x434(%rdi)
    mov $0xc0000080, %ecx
    rdmsr
    mov %eax, 0x4d0(%rdi)         /* EFER, with SVME as the guest must have */
    mov %cr4, %rax
    mov %rax, 0x548(%rdi)
    mov %cr3, %rax
    mov %rax, 0x550(%rdi)
    mov %cr0, %rax
    mov %rax, 0x558(%rdi)
    movq $0x400, 0x560(%rdi)      /* DR7 */
    movl $0xffff0ff0, 0x568(%rdi) /* DR6 */
    movq $2, 0x570(%rdi)          /* RFLAGS */
    lea svm_guest(%rip), %rax
    mov %rax, VMCB_RIP(%rdi)
    mov $GUEST_KERNEL_GS_BASE, %rax
    mov %rax, VMCB_KERNEL_GS_BASE(%rdi)

    /* First run. */
    SET_GUEST 0x1000
    mov guest_rax(%rip), %rax
    mov %rax, vmcb + VMCB_RAX(%rip)
    SET_SENTINELS
    SVM_RUN SPECULATION_NONE
    CHECK_SENTINELS 0x10
    cmpq $SVM_EXIT_VMMCALL, vmcb + VMCB_EXIT_CODE(%rip)
    je 1f
    FAIL 0x11
1:  CHECK_SPILLS ~0x1000, -1, 0x12
    mov $~0x1100, %rax
    cmp %rax, vmcb + VMCB_RAX(%rip)
    je 1f
    FAIL 0x13
1:  CHECK_HOST_KERNEL_GS 0x14

    /* Second run, measured: the guest resumes after its hypercall. */
    addq $3, vmcb + VMCB_RIP(%rip)
    SET_GUEST 0x3000
    mov guest_rax(%rip), %rax
    mov %rax, vmcb + VMCB_RAX(%rip)
    SET_SENTINELS
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, cost_start(%rip)
    SVM_RUN SPECULATION_NONE
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    sub cost_start(%rip), %rax
    mov %rax, cost(%rip)
    CHECK_SENTINELS 0x20
    cmpq $SVM_EXIT_VMMCALL, vmcb + VMCB_EXIT_CODE(%rip)
    je 1f
    FAIL 0x21
1:  CHECK_SPILLS 0x3001, 1, 0x22
    cmpq $0x3101, vmcb + VMCB_RAX(%rip)
    je 1f
    FAIL 0x23
1:  CHECK_HOST_KERNEL_GS 0x24
    /* What the guest wrote to its KernelGSBase is in its VMCB. */
    mov $GUEST_KERNEL_GS_BASE_WRITTEN, %rax
    cmp %rax, vmcb + VMCB_KERNEL_GS_BASE(%rip)
    je 1f
    FAIL 0x25
1:
    /* Third run, with the mitigations on both sides of it. */
    addq $3, vmcb + VMCB_RIP(%rip)
    SET_SENTINELS
    SVM_RUN SPECULATION_ALL
    CHECK_SENTINELS 0x30
    cmpq $SVM_EXIT_VMMCALL, vmcb + VMCB_EXIT_CODE(%rip)
    je 1f
    FAIL 0x31
1:  CHECK_SPILLS 0x3001, 1, 0x32
    CHECK_HOST_KERNEL_GS 0x34

    /* One entry, the guest's 60 instructions and one exit.  run.sh counts
     * instructions through the time-stamp counter. */
    lea cost_message(%rip), %rdi
    call probe_write
    mov cost(%rip), %rdi
    call probe_write_decimal
    cmpq $256, cost(%rip)
    jbe 1f
    FAIL 0x35
1:  lea svm_pass_message(%rip), %rdi
    jmp pass

.balign 16
svm_guest:
    GUEST_CHECK 0x1000
    GUEST_EACH not
    vmmcall
    GUEST_CHECK 0x3000
    /* The guest's own KernelGSBase is what VMLOAD brought in. */
    mov $MSR_KERNEL_GS_BASE, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov $GUEST_KERNEL_GS_BASE, %rcx
    cmp %rcx, %rax
    jne 99f
    mov $GUEST_KERNEL_GS_BASE_WRITTEN, %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $MSR_KERNEL_GS_BASE, %ecx
    wrmsr
    mov $0x3100, %eax
    mov $0x3001, %ecx
    mov $0x3002, %edx
    GUEST_EACH inc
    vmmcall
    vmmcall
99: mov $0xbad, %eax
    vmmcall
    jmp 99b

/* ---------------------------------------------------------------- VMX */

.equ VMCS_EXIT_REASON, 0x4402
.equ VMCS_GUEST_RIP, 0x681e
.equ VMX_EXIT_VMCALL, 18

.macro VMWRITE field, value
    mov \value, %rax
    mov $\field, %edx
    vmwrite %rax, %rdx
    jbe vmwrite_failed
.endm

/* eax = the control word for capability MSR ecx with ebx requested: the
 * bits the processor requires set, plus those requested that it allows. */
vmx_control:
    rdmsr
    or %ebx, %eax
    and %edx, %eax
    ret

.macro VMX_CONTROL field, msr, wanted
    mov $\msr, %ecx
    add %r12d, %ecx
    mov $\wanted, %ebx
    call vmx_control
    VMWRITE \field, %rax
.endm

.macro VMX_RUN launched, speculation
    lea spills(%rip), %rdi
    lea guest_rax(%rip), %rsi
    mov $\launched, %edx
    mov $\speculation, %ecx
    call tarwin_x64_vmx_run
.endm

.macro CHECK_VMCALL_EXIT code
    mov $VMCS_EXIT_REASON, %edx
    vmread %rdx, %rax
    cmp $VMX_EXIT_VMCALL, %eax
    je 97f
    FAIL \code
97:
.endm

.macro SKIP_VMCALL
    mov $VMCS_GUEST_RIP, %edx
    vmread %rdx, %rax
    add $3, %rax
    vmwrite %rax, %rdx
    jbe vmwrite_failed
.endm

vmwrite_failed:
    FAIL 0x4f

vmx_probe:
    mov %cr4, %rax
    or $0x2000, %rax              /* CR4.VMXE */
    mov %rax, %cr4
    mov $0x3a, %ecx               /* IA32_FEATURE_CONTROL */
    rdmsr
    test $1, %eax
    jnz 1f
    or $5, %eax                   /* lock, VMXON outside SMX */
    wrmsr
1:  rdmsr
    test $4, %eax
    jnz 1f
    FAIL 0x40
1:  mov $0x480, %ecx              /* IA32_VMX_BASIC */
    rdmsr
    and $0x7fffffff, %eax         /* ordinary regions use the 31-bit revision identifier */
    mov %eax, vmxon_region(%rip)
    mov %eax, vmcs_region(%rip)
    xor %r12d, %r12d
    test $0x800000, %edx          /* bit 55: the TRUE capability MSRs exist */
    jz 1f
    mov $0xc, %r12d               /* 0x48d-0x490 instead of 0x481-0x484 */
1:  lea vmxon_region(%rip), %rdi
    call tarwin_x64_vmxon
    test %rax, %rax
    jz 1f
    FAIL 0x41
1:  lea vmcs_region(%rip), %rax
    mov %rax, region_pointer(%rip)
    vmclear region_pointer(%rip)
    jnbe 1f
    FAIL 0x42
1:  vmptrld region_pointer(%rip)
    jnbe 1f
    FAIL 0x43
1:
    VMX_CONTROL 0x4000, 0x481, 0          /* pin-based */
    VMX_CONTROL 0x4002, 0x482, 0          /* processor-based */
    VMX_CONTROL 0x400c, 0x483, 0x200      /* exit: host is 64-bit */
    VMX_CONTROL 0x4012, 0x484, 0x200      /* entry: guest is 64-bit */
    VMWRITE 0x4004, $0xffffffff           /* every exception exits */
    .irp field, 0x4006, 0x4008, 0x400a, 0x400e, 0x4010, 0x4014, 0x4016
    VMWRITE \field, $0
    .endr
    VMWRITE 0x2800, $-1                   /* VMCS link pointer */
    VMWRITE 0x2802, $0                    /* guest IA32_DEBUGCTL */

    /* Host state, except the three fields the routine owns. */
    VMWRITE 0x6c00, %cr0
    VMWRITE 0x6c02, %cr3
    VMWRITE 0x6c04, %cr4
    VMWRITE 0x0c00, $16
    VMWRITE 0x0c02, $8
    VMWRITE 0x0c04, $16
    VMWRITE 0x0c06, $16
    VMWRITE 0x0c08, $0
    VMWRITE 0x0c0a, $0
    VMWRITE 0x0c0c, $24
    VMWRITE 0x6c06, $0
    VMWRITE 0x6c08, $0
    lea tss(%rip), %rcx
    VMWRITE 0x6c0a, %rcx
    lea gdt(%rip), %rcx
    VMWRITE 0x6c0c, %rcx
    VMWRITE 0x6c0e, $0
    VMWRITE 0x6c10, $0
    VMWRITE 0x6c12, $0
    VMWRITE 0x4c00, $0

    /* Guest state: the host's own paging and segments. */
    VMWRITE 0x6800, %cr0
    VMWRITE 0x6802, %cr3
    VMWRITE 0x6804, %cr4
    VMWRITE 0x681a, $0x400                /* DR7 */
    VMWRITE 0x681c, $0                    /* RSP */
    lea vmx_guest(%rip), %rcx
    VMWRITE VMCS_GUEST_RIP, %rcx
    VMWRITE 0x6820, $2                    /* RFLAGS */
    VMWRITE 0x0800, $16                   /* ES */
    VMWRITE 0x0802, $8                    /* CS */
    VMWRITE 0x0804, $16                   /* SS */
    VMWRITE 0x0806, $16                   /* DS */
    VMWRITE 0x0808, $0                    /* FS */
    VMWRITE 0x080a, $0                    /* GS */
    VMWRITE 0x080c, $0                    /* LDTR */
    VMWRITE 0x080e, $24                   /* TR */
    .irp field, 0x4800, 0x4802, 0x4804, 0x4806, 0x4808, 0x480a
    VMWRITE \field, $0xffffffff
    .endr
    VMWRITE 0x480c, $0
    VMWRITE 0x480e, $0x67
    VMWRITE 0x4810, $(gdt_end - gdt - 1)
    VMWRITE 0x4812, $0
    VMWRITE 0x4814, $0xc093
    VMWRITE 0x4816, $0xa09b               /* 64-bit code */
    VMWRITE 0x4818, $0xc093
    VMWRITE 0x481a, $0xc093
    VMWRITE 0x481c, $0x10000              /* unusable */
    VMWRITE 0x481e, $0x10000
    VMWRITE 0x4820, $0x10000
    VMWRITE 0x4822, $0x8b                 /* busy 64-bit TSS */
    .irp field, 0x4824, 0x4826, 0x482a, 0x6806, 0x6808, 0x680a, 0x680c, 0x680e, 0x6810, 0x6812, 0x6818, 0x6822, 0x6824, 0x6826
    VMWRITE \field, $0
    .endr
    lea tss(%rip), %rcx
    VMWRITE 0x6814, %rcx
    lea gdt(%rip), %rcx
    VMWRITE 0x6816, %rcx

    /* A resume of a VMCS that was never launched fails with an error
     * number, and neither enters the guest nor touches its registers. */
    SET_GUEST 0x1000
    SET_SENTINELS
    VMX_RUN 1, SPECULATION_NONE
    cmp $2, %rax
    je 1f
    FAIL 0x50
1:  CHECK_SENTINELS 0x51
    CHECK_SPILLS 0x1000, 1, 0x52

    /* First entry. */
    SET_SENTINELS
    VMX_RUN 0, SPECULATION_NONE
    test %rax, %rax
    jz 1f
    FAIL 0x60
1:  CHECK_SENTINELS 0x61
    CHECK_VMCALL_EXIT 0x62
    CHECK_SPILLS ~0x1000, -1, 0x63
    mov $~0x1100, %rax
    cmp %rax, guest_rax(%rip)
    je 1f
    FAIL 0x64
1:
    /* Second entry resumes the guest after its hypercall, with the
     * mitigations on both sides of it. */
    SKIP_VMCALL
    SET_GUEST 0x3000
    SET_SENTINELS
    VMX_RUN 1, SPECULATION_ALL
    test %rax, %rax
    jz 1f
    FAIL 0x70
1:  CHECK_SENTINELS 0x71
    CHECK_VMCALL_EXIT 0x72
    CHECK_SPILLS 0x3001, 1, 0x73
    cmpq $0x3101, guest_rax(%rip)
    je 1f
    FAIL 0x74
1:
    /* A launch of a VMCS that is already launched fails the same way. */
    SET_SENTINELS
    VMX_RUN 0, SPECULATION_NONE
    cmp $2, %rax
    je 1f
    FAIL 0x80
1:  CHECK_SENTINELS 0x81
    CHECK_SPILLS 0x3001, 1, 0x82

    /* With no current VMCS the entry fails without an error number. */
    lea vmcs_region(%rip), %rax
    mov %rax, region_pointer(%rip)
    vmclear region_pointer(%rip)
    jnbe 1f
    FAIL 0x83
1:  SET_SENTINELS
    VMX_RUN 0, SPECULATION_NONE
    cmp $1, %rax
    je 1f
    FAIL 0x84
1:  CHECK_SENTINELS 0x85
    call tarwin_x64_vmxoff
    test %rax, %rax
    jz 1f
    FAIL 0x86
1:  lea vmx_pass_message(%rip), %rdi
    jmp pass

.balign 16
vmx_guest:
    GUEST_CHECK 0x1000
    GUEST_EACH not
    vmcall
    GUEST_CHECK 0x3000
    GUEST_EACH inc
    vmcall
99: mov $0xbad, %eax
    vmcall
    jmp 99b

/* ---------------------------------------------------------- reporting */

pass:
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* edi: which check failed. */
fail:
    lea boot_stack_top(%rip), %rsp
    mov %edi, %ebx
    lea failure_message(%rip), %rdi
    call probe_write
    mov %ebx, %edi
    call probe_write_decimal
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* void probe_write(const char *text): NUL-terminated text to COM1. */
probe_write:
    mov %rdi, %rsi
1:  mov $0x3fd, %dx
2:  in (%dx), %al
    test $0x20, %al
    jz 2b
    lodsb
    test %al, %al
    jz 3f
    mov $0x3f8, %dx
    out %al, (%dx)
    jmp 1b
3:  ret

/* void probe_write_decimal(uint64_t value): the number and a newline. */
probe_write_decimal:
    lea decimal_end(%rip), %rsi
    mov %rdi, %rax
    mov $10, %ecx
1:  xor %edx, %edx
    div %rcx
    add $'0', %dl
    dec %rsi
    mov %dl, (%rsi)
    test %rax, %rax
    jnz 1b
    mov %rsi, %rdi
    jmp probe_write

/* Composition symbols Entry.S references and this probe never reaches. */
.globl tarwin_kernel_bootstrap, tarwin_x64_exception_dispatch, tarwin_kernel_thread_exit
tarwin_kernel_bootstrap:
/* No thread work is ever requested here. */
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
tarwin_x64_exception_dispatch:
    FAIL 0x02

.section .rodata,"a",@progbits
svm_pass_message: .asciz "X64-GUEST-ENTRY-SVM\n"
vmx_pass_message: .asciz "X64-GUEST-ENTRY-VMX\n"
failure_message: .asciz "X64-GUEST-ENTRY-FAILED check "
cost_message: .asciz "svm round trip instructions: "
.balign 8
gdtr:
    .word gdt_end - gdt - 1
    .long gdt
idtr:
    .word 0
    .quad 0

.section .data,"aw",@progbits
.balign 8
gdt:
    .quad 0
    .quad 0x00af9a000000ffff      /* 64-bit kernel code */
    .quad 0x00cf92000000ffff      /* data */
gdt_tss:
    .quad 0x0000890000000067      /* available 64-bit TSS; base set at start */
    .quad 0
gdt_end:
decimal_buffer:
    .zero 24
decimal_end:
    .byte '\n', 0

.balign 4096
host_l4:
    .quad host_l3 + 3
    .zero 4096 - 8
.balign 4096
host_l3:
    .quad host_l2 + 3
    .zero 4096 - 8
.balign 4096
host_l2:
    /* Identity-map the first 16 MiB with 2 MiB supervisor pages. */
    .quad 0x0000000000000083
    .quad 0x0000000000200083
    .quad 0x0000000000400083
    .quad 0x0000000000600083
    .quad 0x0000000000800083
    .quad 0x0000000000a00083
    .quad 0x0000000000c00083
    .quad 0x0000000000e00083
    .zero 4096 - 8 * 8

.section .bss,"aw",@nobits
.balign 4096
vmcb: .zero 4096
svm_host_state: .zero 4096
svm_host_save: .zero 4096
vmxon_region: .zero 4096
vmcs_region: .zero 4096
tss: .zero 4096
.balign 16
spills: .zero 14 * 8
guest_rax: .zero 8
saved_rsp: .zero 8
region_pointer: .zero 8
cost_start: .zero 8
cost: .zero 8
.balign 16
    .zero 32768
boot_stack_top:
