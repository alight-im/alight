/*
 * Bare-metal harness for live x64 processor admission (Tarwin section 5.1),
 * run on QEMU.
 *
 * The image is linked in the upper half and loaded at physical addresses.
 * QEMU enters the boot CPU through PVH in 32-bit protected mode; this file
 * establishes long mode with the first 128 MiB mapped at their physical
 * addresses and at the kernel's upper-half addresses and continues in
 * Probe.swift at its linked address.
 *
 * What the probe measures lives in Probe.swift and the package's own code:
 * the production CPUID and MSR reader primitives, the production admission
 * decoder and the cross-CPU accumulator, all over evidence captured live on
 * the executing processor.  This file supplies only the machine state a
 * composition owns, the serial reporting path and two independent witness
 * routines: a CPUID reader and an MSR reader written here, separately from
 * the package's entry assembly, so the production primitives are compared
 * against a second implementation rather than trusted.
 */
.equ PROBE_OFFSET, 0xffff800000000000
.equ STACK_BYTES, 32768

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start - PROBE_OFFSET

.section .text.boot,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld
    /* The machine's legacy interrupt controllers reset unmasked, with the
     * interval timer on vector 8.  Tarwin uses the local APIC only. */
    movb $0xff, %al
    outb %al, $0x21
    outb %al, $0xa1
    movl $(long_entry - PROBE_OFFSET), %esi

/* esi = physical address to continue at in long mode. */
enter_long_mode:
    lgdt boot_gdtr - PROBE_OFFSET
    movl $(boot_l4 - PROBE_OFFSET), %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x406a0, %eax            /* PAE, PGE, OSFXSR, OSXMMEXCPT and OSXSAVE */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x900, %eax              /* LME and NXE */
    wrmsr
    movl %cr0, %eax
    andl $0x9ffffff3, %eax        /* no CD, no NW, no EM, no TS */
    orl $0x80010023, %eax         /* PE, MP, NE, WP and PG */
    movl %eax, %cr0
    movl %esi, long_target - PROBE_OFFSET
    ljmp *(long_target - PROBE_OFFSET)

.code64
.balign 16
long_entry:
    lea 1f(%rip), %rbx
    jmp long_mode_state
1:
    lea probe_stack + STACK_BYTES(%rip), %rsp
    xor %ebp, %ebp
    call probe_main
    test %rax, %rax
    jnz probe_fail_code
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp probe_exit

/* Data segments, the vector state the exception path saves, and the linked
 * address: returns to its caller at the caller's upper-half address.  There
 * is no stack yet, so the return address is passed in rbx. */
long_mode_state:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    /* The image is x64.v3 code.  A processor model without XSAVE and AVX
     * cannot run it: say so and leave with a status of its own instead of
     * faulting on the first such instruction. */
    mov %rbx, %r8
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    mov %r8, %rbx
    and $0x14000000, %ecx         /* XSAVE (26) and AVX (28) */
    cmp $0x14000000, %ecx
    je 1f
    lea no_avx_message(%rip), %rsi
    mov $0x3f8, %dx
2:  lodsb
    test %al, %al
    jz 3f
    outb %al, %dx
    jmp 2b
3:  mov $0x20, %eax               /* QEMU exits with (0x20 << 1) | 1 */
    mov $0xf4, %dx
    outl %eax, %dx
4:  hlt
    jmp 4b
1:
    xor %ecx, %ecx
    mov $7, %eax                  /* XCR0: x87, SSE and AVX */
    xor %edx, %edx
    xsetbv
    lidt empty_idtr(%rip)         /* an exception before the kernel's IDT is a triple fault */
    movabs $PROBE_OFFSET, %rax
    add %rax, %rbx
    jmp *%rbx

/* void probe_fail(code): report a failure from anywhere and stop. */
.balign 16
.globl probe_fail
probe_fail:
    endbr64
    cli
    mov %rdi, %rax
/* rax = failure number: report "FAIL <two letters>" and stop. */
probe_fail_code:
    lea fail_digits(%rip), %rdi
    mov %eax, %edx
    and $0xf, %edx
    add $'a', %edx
    mov %dl, 6(%rdi)
    shr $4, %eax
    and $0xf, %eax
    add $'a', %eax
    mov %al, 5(%rdi)
    call probe_write
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
probe_exit:
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* void probe_write(const char *text): a NUL-terminated line to COM1. */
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

/* void probe_note_complete(void), probe_note_incomplete(void),
 * probe_note_vmx(void), probe_note_svm(void), probe_note_no_hypervisor(void):
 * informational lines about the live machine's own verdict.  None of them is
 * the pass line; the pass line is written only after every check below. */
.macro note_writer name, message
.balign 16
.globl \name
\name:
    endbr64
    lea \message(%rip), %rdi
    jmp probe_write
.endm
note_writer probe_note_complete, complete_message
note_writer probe_note_incomplete, incomplete_message
note_writer probe_note_vmx, vmx_message
note_writer probe_note_svm, svm_message
note_writer probe_note_no_hypervisor, no_hypervisor_message

/* void probe_cpuid_independent(leaf, subleaf, out):
 * the harness's own CPUID reader, written independently of the package's
 * entry assembly.  Reads leaf rdi, subleaf rsi and stores eax, ebx, ecx and
 * edx in that order at rdx. */
.balign 16
.globl probe_cpuid_independent
probe_cpuid_independent:
    endbr64
    push %rbx
    mov %rdx, %r8
    mov %rdi, %rax
    mov %rsi, %rcx
    cpuid
    mov %eax, (%r8)
    mov %ebx, 4(%r8)
    mov %ecx, 8(%r8)
    mov %edx, 12(%r8)
    pop %rbx
    ret

/* uint64_t probe_rdmsr_independent(number): the harness's own MSR reader.
 * rdi is the MSR number; the answer is edx:eax combined. */
.balign 16
.globl probe_rdmsr_independent
probe_rdmsr_independent:
    endbr64
    mov %edi, %ecx
    rdmsr
    shl $32, %rdx
    mov %eax, %eax
    or %rdx, %rax
    ret

.section .rodata,"a",@progbits
pass_message: .asciz "X64-PROCESSOR-ADMISSION\n"
no_avx_message: .asciz "X64-PROCESSOR-ADMISSION-NO-AVX\n"
complete_message: .asciz "X64-ADMISSION-MACHINE-COMPLETE\n"
incomplete_message: .asciz "X64-ADMISSION-MACHINE-INCOMPLETE\n"
vmx_message: .asciz "X64-ADMISSION-VMX\n"
svm_message: .asciz "X64-ADMISSION-SVM\n"
no_hypervisor_message: .asciz "X64-ADMISSION-NO-HYPERVISOR\n"
.balign 8
boot_gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
boot_gdtr:
    .word 23
    .long boot_gdt - PROBE_OFFSET
empty_idtr:
    .word 0
    .quad 0

.section .data,"aw",@progbits
.balign 8
fail_digits: .asciz "FAIL aa\n"
.balign 8
/* Where the boot CPU continues in long mode. */
long_target:
    .long 0
    .word 8
/* The first 128 MiB with 2 MiB pages at virtual address zero and at
 * PROBE_OFFSET. */
.balign 4096
boot_l4:
    .quad boot_l3 - PROBE_OFFSET + 3
    .zero 255 * 8
    .quad boot_l3 - PROBE_OFFSET + 3
    .zero 255 * 8
.balign 4096
boot_l3:
    .quad boot_l2 - PROBE_OFFSET + 3
    .zero 4096 - 8
.balign 4096
boot_l2:
.set frame, 0
.rept 64
    .quad frame + 0x83
    .set frame, frame + 0x200000
.endr
    .zero 4096 - 64 * 8

.section .bss,"aw",@nobits
.balign 4096
probe_stack: .zero STACK_BYTES
