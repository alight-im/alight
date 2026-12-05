/*
 * Bare-metal harness for the x64 MONITOR/MWAIT power idle port (Tarwin
 * sections 12.7 and 26.1; decisions PW-095 and PW-096), run on QEMU.
 *
 * The image is linked in the upper half and loaded at physical addresses.
 * QEMU enters through PVH in 32-bit protected mode; this file establishes
 * long mode with the first 128 MiB mapped at their physical addresses and
 * at the kernel's upper-half addresses, turns on the processor state the
 * kernel's exception path saves, and continues in Probe.swift at its linked
 * address.  The serial port and the debug exit device are the harness's
 * reporting path, not kernel functionality.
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
    movl %ebx, probe_start_info - PROBE_OFFSET    /* PVH: the start information */
    /* The machine's legacy interrupt controllers reset unmasked, with the
     * interval timer on vector 8.  Tarwin uses the local APIC only. */
    movb $0xff, %al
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
    orl $0x900, %eax              /* LME and NXE; the kernel's code sets SCE */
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
    mov $3, %eax                  /* XCR0: x87 and SSE; nothing here uses more */
    xor %edx, %edx
    xsetbv
    movabs $high_entry, %rax
    jmp *%rax

.balign 16
high_entry:
    lea probe_stack_end(%rip), %rsp
    xor %ebp, %ebp
    lidt empty_idtr(%rip)         /* an exception before the kernel's IDT is a triple fault */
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

/* void probe_unexpected(vector, rip): an exception the probe has no use
 * for.  Reports "TRAP <vector> <rip>" in hexadecimal and stops. */
.balign 16
.globl probe_unexpected
probe_unexpected:
    endbr64
    cli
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

.macro address_of name, symbol
.balign 16
.globl \name
\name:
    endbr64
    lea \symbol(%rip), %rax
    ret
.endm
address_of probe_vector_stubs_address, tarwin_x64_vector_stub_base
address_of probe_percpu_address, probe_percpu
address_of probe_exception_stack_top, probe_exception_stack_end
address_of probe_wake_block_address, probe_wake_block
address_of probe_tables_address, probe_tables
address_of probe_stack_top, probe_stack_end
address_of probe_gdt_address, probe_gdt
address_of probe_tss_address, probe_tss
address_of probe_idt_address, probe_idt
address_of probe_pointer_address, probe_pointer

/* void probe_absent(void): the processor model has no MONITOR and MWAIT;
 * say so and stop without a failure. */
.balign 16
.globl probe_absent
probe_absent:
    endbr64
    cli
    lea absent_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp probe_exit

/* uint64_t probe_now(void): the time-stamp counter, the probe's clock. */
.balign 16
.globl probe_now
probe_now:
    endbr64
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    ret

/* uint64_t probe_held_pending_enabled(void): whether the command line the
 * image was started with (`-append`) begins with 'h'. The start information
 * is in the first 128 MiB, mapped at its physical address; its command-line
 * address is at offset 24. */
.balign 16
.globl probe_held_pending_enabled
probe_held_pending_enabled:
    endbr64
    xor %eax, %eax
    mov probe_start_info(%rip), %edx
    test %edx, %edx
    jz 1f
    mov 24(%rdx), %rdx
    test %rdx, %rdx
    jz 1f
    cmpb $'h', (%rdx)
    sete %al
1:  ret

/* Linked in place of the kernel's wait routine (`--wrap`): calls it with
 * every register a caller may hold across a call loaded with a pattern and
 * fails the probe (number 0x3f) if one comes back changed. */
.balign 16
.globl __wrap_tarwin_x64_monitor_wait
__wrap_tarwin_x64_monitor_wait:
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
    call __real_tarwin_x64_monitor_wait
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
    jmp 8f
9:  mov $0x3f, %edi
    jmp probe_fail
8:  pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbp
    pop %rbx
    ret

.section .rodata,"a",@progbits
pass_message: .asciz "X64-MWAIT-IDLE-PORT\n"
absent_message: .asciz "X64-MWAIT-IDLE-PORT-ABSENT\n"
hex_digits: .ascii "0123456789abcdef"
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
trap_digits: .asciz "TRAP 0000 0000000000000000\n"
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
probe_exception_stack: .zero STACK_BYTES
probe_exception_stack_end:
.balign 4096
probe_idt: .zero 4096
.balign 64
probe_percpu: .zero 128
probe_gdt: .zero 64
probe_tss: .zero 128
probe_pointer: .zero 16
/* Four monitored lines of the largest size a processor reports here, with
 * nothing else in them. */
.balign 256
probe_wake_block: .zero 1024
/* The idle state table, the CPU's range, the residency book and the
 * withdrawals of the entry-path step. */
.balign 64
probe_tables: .zero 4096
