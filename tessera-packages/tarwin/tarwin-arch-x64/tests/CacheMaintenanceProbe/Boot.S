/*
 * Bare-metal harness for Tarwin's x64 cache-line maintenance probe.
 *
 * The image is linked in the upper half and loaded at physical addresses.
 * QEMU enters through PVH in 32-bit protected mode; this file establishes
 * long mode with the first 128 MiB mapped at their physical addresses and at
 * the kernel's upper-half addresses, enables the x87/SSE state the compiled
 * kernel objects may use, and continues in Probe.swift. The serial port and
 * debug-exit device are only the harness's reporting path.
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
    movl %ebx, probe_start_info - PROBE_OFFSET    /* PVH start information */
    movb $0xff, %al               /* no legacy PIC interrupt may surprise the probe */
    outb %al, $0x21
    outb %al, $0xa1
    lgdt boot_gdtr - PROBE_OFFSET
    movl $(boot_l4 - PROBE_OFFSET), %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x40620, %eax            /* PAE, OSFXSR, OSXMMEXCPT and OSXSAVE */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x900, %eax              /* LME and NXE; no system-call path is used */
    wrmsr
    movl %cr0, %eax
    andl $0xfffffff3, %eax        /* no EM, no TS */
    orl $0x80010023, %eax         /* PE, MP, NE, WP and PG */
    movl %eax, %cr0
    ljmp $8, $(long_entry - PROBE_OFFSET)

.code64
.balign 16
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    xor %ecx, %ecx
    mov $3, %eax                  /* XCR0: x87 and SSE baseline state */
    xor %edx, %edx
    xsetbv
    movabs $high_entry, %rax
    jmp *%rax

.balign 16
high_entry:
    lea probe_stack_end(%rip), %rsp
    xor %ebp, %ebp
    lidt empty_idtr(%rip)         /* an unexpected exception is a triple fault */
    call probe_main
    test %rax, %rax
    jnz probe_fail_code
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp probe_exit

/* void probe_fail(code): report a failure from anywhere and stop. */
.balign 16
.globl probe_fail
probe_fail:
    endbr64
    cli
    mov %rdi, %rax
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
.balign 16
.globl probe_write
probe_write:
    endbr64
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

/* void probe_note(uint64_t letter): write one one-letter evidence note. */
.balign 16
.globl probe_note
probe_note:
    endbr64
    lea note_digits(%rip), %rax
    mov %dil, 15(%rax)
    mov %rax, %rdi
    call probe_write
    ret

/* void probe_absent(void): the baseline architectural operation is absent. */
.balign 16
.globl probe_absent
probe_absent:
    endbr64
    cli
    lea absent_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* absent evidence is not a probe failure */
    jmp probe_exit

/* uint64_t probe_memory_address(void): four aligned cache lines plus guard
 * lines, owned by this harness and never shared with another writer. */
.balign 16
.globl probe_memory_address
probe_memory_address:
    endbr64
    lea probe_cache_memory(%rip), %rax
    ret

.section .rodata,"a",@progbits
pass_message: .asciz "X64-CACHE-MAINTENANCE\n"
absent_message: .asciz "X64-CACHE-MAINTENANCE-ABSENT\n"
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
note_digits: .asciz "X64-CACHE-NOTE -\n"
.balign 8
probe_start_info: .quad 0
/* The first 128 MiB with 2 MiB pages, at virtual address zero and at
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
probe_stack_end:
/* Six 64-byte lines: a guard line, four measured lines and a guard line.
 * The maintenance operations are non-destructive cache operations, so lines
 * neighboring the measured span need only be owned by this harness. */
.balign 256
probe_cache_memory: .zero 384
