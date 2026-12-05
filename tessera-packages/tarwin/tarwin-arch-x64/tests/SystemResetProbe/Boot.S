/*
 * Bare-metal harness for the x64 ACPI system-reset primitive.
 *
 * QEMU enters through PVH in 32-bit protected mode. This file establishes
 * long mode over a small identity map, gives the Embedded Swift probe a
 * stack and provides its serial/failure exits. Any exception before the
 * measured port write is a triple fault, which cannot produce the pass
 * marker. The serial port and isa-debug-exit device are harness reporting,
 * never part of the reset path under test.
 */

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
    orl $0x620, %eax              /* PAE, OSFXSR and OSXMMEXCPT */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x900, %eax              /* LME and NXE */
    wrmsr
    movl %cr0, %eax
    andl $~4, %eax                /* EM clear */
    orl $0x80010003, %eax         /* PE, MP, WP and PG */
    movl %eax, %cr0
    ljmp $8, $long_entry

.code64
.balign 16
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    lea boot_stack_top(%rip), %rsp
    xor %ebp, %ebp
    lidt idtr                     /* empty: an exception is a triple fault */
    call probe_main

    /* Probe.swift has already printed the precise failure when it returns
       nonzero. This fallback covers a harness-contract violation. */
    test %rax, %rax
    jz 1f
    mov $1, %rdi
    jmp probe_fail
1:
    /* Reaching this point means the terminal write returned without a
       failure report. That is impossible in the probe contract, so fail
       rather than letting the machine run on. */
    mov $2, %rdi
    jmp probe_fail

/* void probe_fail(code): report a harness failure and leave through the
 * debug-exit device. The composition symbols unused entry assembly requires
 * are also aliased here; this probe never invokes them. */
.balign 16
.globl probe_fail
probe_fail:
    cli
    lea fail_message(%rip), %rdi
    call probe_write
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* void probe_skip(void): leave with the bounded-absence status after
 * Probe.swift has printed why this machine cannot provide the evidence. */
.balign 16
.globl probe_skip
probe_skip:
    mov $0x12, %eax               /* isa-debug-exit, status 37 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* void probe_write(const char *text): a NUL-terminated line to COM1. */
.globl probe_write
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

.section .rodata,"a",@progbits
fail_message: .asciz "X64-SYSTEM-RESET-FAIL harness\n"

.balign 8
gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
gdtr:
    .word 23
    .long gdt
idtr:
    .word 0
    .quad 0

.section .data,"aw",@progbits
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
    /* Identity-map the whole 128 MiB guest with 2 MiB supervisor pages:
       the image and the firmware tables QEMU places high in memory. */
.set frame, 0
.rept 64
    .quad frame + 0x83
    .set frame, frame + 0x200000
.endr
    .zero 4096 - 64 * 8

.section .bss,"aw",@nobits
.balign 16
    .zero 32768
boot_stack_top:
