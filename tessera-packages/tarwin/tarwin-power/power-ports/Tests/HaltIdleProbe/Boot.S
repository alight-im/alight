/*
 * Bare-metal harness for the x64 idle ports that wait for an interrupt
 * (Tarwin sections 12.7 and 26.1; decisions PW-095 and PW-096), run on QEMU.
 *
 * The image is linked in the upper half and loaded at physical addresses.
 * QEMU enters through PVH in 32-bit protected mode; this file establishes
 * long mode with the first 128 MiB mapped at their physical addresses and
 * at the kernel's upper-half addresses, installs an interrupt table of its
 * own, and continues in Probe.swift at its linked address.  The wake source
 * is the interval timer through the legacy interrupt controller, which
 * every QEMU processor model delivers.  The timer, the controller, the
 * serial port and the debug exit device are the harness's, not kernel
 * functionality.
 */
.equ PROBE_OFFSET, 0xffff800000000000
.equ STACK_BYTES, 32768
.equ TIMER_VECTOR, 0x20
.equ VECTORS, 48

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
    /* The legacy interrupt controllers: vectors 0x20 to 0x2f, everything
     * masked until the probe starts its timer. */
    movb $0x11, %al
    outb %al, $0x20
    outb %al, $0xa0
    movb $TIMER_VECTOR, %al
    outb %al, $0x21
    movb $(TIMER_VECTOR + 8), %al
    outb %al, $0xa1
    movb $4, %al
    outb %al, $0x21
    movb $2, %al
    outb %al, $0xa1
    movb $1, %al
    outb %al, $0x21
    outb %al, $0xa1
    movb $0xff, %al
    outb %al, $0x21
    outb %al, $0xa1
    lgdt boot_gdtr - PROBE_OFFSET
    movl $(boot_l4 - PROBE_OFFSET), %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x620, %eax              /* PAE, OSFXSR and OSXMMEXCPT */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x900, %eax              /* LME and NXE */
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
    movabs $high_entry, %rax
    jmp *%rax

.balign 16
high_entry:
    lea probe_stack_end(%rip), %rsp
    xor %ebp, %ebp
    /* One interrupt gate for each vector the machine can raise here. */
    lea probe_vector_stubs(%rip), %rsi
    lea probe_idt(%rip), %rdi
    mov $VECTORS, %ecx
1:  mov %rsi, %rax
    mov %ax, (%rdi)
    movw $8, 2(%rdi)
    movw $0x8e00, 4(%rdi)
    shr $16, %rax
    mov %ax, 6(%rdi)
    shr $16, %rax
    mov %eax, 8(%rdi)
    movl $0, 12(%rdi)
    add $16, %rsi
    add $16, %rdi
    dec %ecx
    jnz 1b
    lea probe_timer_vector(%rip), %rax
    lea probe_idt + TIMER_VECTOR * 16(%rip), %rdi
    mov %ax, (%rdi)
    shr $16, %rax
    mov %ax, 6(%rdi)
    shr $16, %rax
    mov %eax, 8(%rdi)
    lidt probe_idtr(%rip)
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

/* edi = vector: an exception or interrupt the probe has no use for.
 * Reports "TRAP <vector> <rip>" in hexadecimal and stops.  The interrupted
 * RIP is above the error code for the exceptions that push one (8, 10 to
 * 14, 17 and 21). */
probe_unexpected:
    mov (%rsp), %rsi
    mov $0x227d00, %eax
    bt %edi, %eax
    jnc 1f
    mov 8(%rsp), %rsi
1:
    lea trap_digits(%rip), %r8
    lea 5(%r8), %r9
    mov %rdi, %rax
    mov $4, %ecx
    call 5f
    lea 10(%r8), %r9
    mov %rsi, %rax
    mov $16, %ecx
    call 5f
    mov %r8, %rdi
    call probe_write
    mov $0x11, %eax
    jmp probe_exit
/* The low `ecx` hexadecimal digits of rax, most significant first, at r9. */
5:  lea hex_digits(%rip), %r10
6:  dec %ecx
    mov %rax, %rdx
    and $0xf, %edx
    mov (%r10,%rdx), %dl
    mov %dl, (%r9,%rcx)
    shr $4, %rax
    test %ecx, %ecx
    jnz 6b
    ret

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

/* The timer's interrupt: count it and tell the controller it was handled. */
.balign 16
probe_timer_vector:
    push %rax
    incq probe_ticks(%rip)
    mov $0x20, %al
    out %al, $0x20
    pop %rax
    iretq

/* Every other vector stops the probe: 16 bytes of code each, so the table
 * of gates is filled by position. */
.balign 16
probe_vector_stubs:
.set number, 0
.rept VECTORS
    .balign 16
    mov $number, %edi
    jmp probe_unexpected
    .set number, number + 1
.endr

/* void probe_timer_start(count): one interrupt after `count` periods of the
 * interval timer's 1.193182 MHz input (mode 0), the controller letting only
 * it through. */
.balign 16
.globl probe_timer_start
probe_timer_start:
    endbr64
    mov $0x30, %al
    out %al, $0x43
    mov %edi, %eax
    out %al, $0x40
    mov %ah, %al
    out %al, $0x40
    mov $0xfe, %al
    out %al, $0x21
    ret

/* uint64_t probe_timer_pending(void): whether the controller holds the
 * timer's interrupt request, not yet delivered. */
.balign 16
.globl probe_timer_pending
probe_timer_pending:
    endbr64
    mov $0x0a, %al                /* read the request register */
    out %al, $0x20
    in $0x20, %al
    and $1, %eax
    ret

/* uint64_t probe_ticks_now(void): timer interrupts handled so far. */
.balign 16
.globl probe_ticks_now
probe_ticks_now:
    endbr64
    mov probe_ticks(%rip), %rax
    ret

/* uint64_t probe_now(void): the time-stamp counter, the probe's clock. */
.balign 16
.globl probe_now
probe_now:
    endbr64
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    ret

.macro address_of name, symbol
.balign 16
.globl \name
\name:
    endbr64
    lea \symbol(%rip), %rax
    ret
.endm
address_of probe_wake_address, probe_wake
address_of probe_tables_address, probe_tables

/* Linked in place of an idle routine (`--wrap`): calls it with every
 * register a caller may hold across a call loaded with a pattern and fails
 * the probe (number 0x3f) if one comes back changed. */
.macro preserving routine
.balign 16
.globl __wrap_\routine
__wrap_\routine:
    endbr64
    push %rbx
    push %rbp
    push %r12
    push %r13
    push %r14
    push %r15
    movabs $0x7061747465726e00, %rax
    lea 1(%rax), %rbx
    lea 2(%rax), %rbp
    lea 3(%rax), %r12
    lea 4(%rax), %r13
    lea 5(%rax), %r14
    lea 6(%rax), %r15
    sub $8, %rsp                  /* the callee is entered 16-byte aligned */
    call __real_\routine
    add $8, %rsp
    movabs $0x7061747465726e00, %rdx
    lea 1(%rdx), %rcx
    cmp %rcx, %rbx
    jne 9f
    lea 2(%rdx), %rcx
    cmp %rcx, %rbp
    jne 9f
    lea 3(%rdx), %rcx
    cmp %rcx, %r12
    jne 9f
    lea 4(%rdx), %rcx
    cmp %rcx, %r13
    jne 9f
    lea 5(%rdx), %rcx
    cmp %rcx, %r14
    jne 9f
    lea 6(%rdx), %rcx
    cmp %rcx, %r15
    jne 9f
    pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbp
    pop %rbx
    ret
9:  mov $0x3f, %edi
    jmp probe_fail
.endm
preserving tarwin_power_x64_halt
preserving tarwin_power_x64_port_idle

.section .rodata,"a",@progbits
pass_message: .asciz "X64-HALT-IDLE\n"
hex_digits: .ascii "0123456789abcdef"
.balign 8
boot_gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
boot_gdtr:
    .word 23
    .long boot_gdt - PROBE_OFFSET
.balign 8
probe_idtr:
    .word VECTORS * 16 - 1
    .quad probe_idt

.section .data,"aw",@progbits
.balign 8
fail_digits: .asciz "FAIL aa\n"
trap_digits: .asciz "TRAP 0000 0000000000000000\n"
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
.balign 16
probe_idt: .zero VECTORS * 16
probe_ticks: .zero 8
/* The wake's two words, and a spare pair for a misplaced one. */
.balign 64
probe_wake: .zero 64
/* The idle state table, the CPU's range, the residency book and the
 * withdrawals of the entry-path step. */
.balign 64
probe_tables: .zero 4096
