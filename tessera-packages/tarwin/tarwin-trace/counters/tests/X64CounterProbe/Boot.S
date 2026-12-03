/*
 * Bare-metal harness for Tarwin's performance counters (Tarwin section
 * 28.3) on one CPU of QEMU's q35 machine.  QEMU enters the image through
 * PVH in 32-bit protected mode; this file establishes long mode with the
 * first 128 MiB mapped at their physical addresses and at the image's
 * linked upper-half addresses, then continues in Probe.swift.
 *
 * Probe.swift is the kernel here.  This file holds what Swift cannot say:
 * the entry, the memory it runs on, a loop of a known number of
 * instructions, the memory routines the compiler calls and the exception,
 * reporting and exit paths.  The debug console and exit device are harness
 * devices, not kernel functionality.
 */
.equ PROBE_OFFSET, 0xffff800000000000
.equ STACK_BYTES, 32768
.equ TABLE_BYTES, 16384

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
    /* Tarwin uses the local APIC only.  The legacy controllers otherwise
     * reset unmasked, with the interval timer on vector 8. */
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
    xor %ecx, %ecx
    mov $3, %eax                  /* XCR0: x87 and SSE state exists */
    xor %edx, %edx
    xsetbv
    movabs $high_entry, %rax
    jmp *%rax

.balign 16
high_entry:
    lea probe_stack_end(%rip), %rsp
    xor %ebp, %ebp
    call probe_fill_vectors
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

/* Every architectural exception reports itself as "TRAP <two letters>
 * <rip>" so a missing PMU register or CPUID leaf is told apart from a
 * wrong count.  Exceptions 8, 10 through 14, 17, 21 and 29 push an error
 * code between the vector the stub pushed and the return address. */
probe_trap_common:
    cli
    pop %rdi                      /* the vector the stub pushed */
    mov $0x20227d00, %r10d
    bt %rdi, %r10
    mov 8(%rsp), %rsi             /* no error code */
    jnc 1f
    mov 16(%rsp), %rsi            /* error code, then the return address */
1:
    lea trap_digits(%rip), %r8
    mov %edi, %eax
    mov %eax, %edx
    and $0xf, %edx
    add $'a', %edx
    mov %dl, 6(%r8)
    shr $4, %eax
    and $0xf, %eax
    add $'a', %eax
    mov %al, 5(%r8)
    lea 8(%r8), %r9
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

/* The vector stubs.  Each pushes its number before joining the common
 * report; the table emitted beside them is what probe_fill_vectors copies
 * into the IDT. */
.pushsection .rodata
.balign 8
trap_stub_table:
.popsection
.set vector, 0
.rept 32
1:  push $vector
    jmp probe_trap_common
    .pushsection .rodata
    .quad 1b
    .popsection
    .set vector, vector + 1
.endr

/* Fill vectors 0 through 31 with interrupt gates on the current stack. */
probe_fill_vectors:
    xor %ecx, %ecx
    lea trap_stub_table(%rip), %rsi
1:  mov (%rsi,%rcx,8), %rdx
    lea probe_idt(%rip), %rax
    mov %ecx, %r8d
    shl $4, %r8
    add %r8, %rax
    movw %dx, (%rax)
    movw $8, 2(%rax)              /* the flat 64-bit code segment */
    movb $0, 4(%rax)
    movb $0x8e, 5(%rax)           /* present interrupt gate */
    shr $16, %rdx
    movw %dx, 6(%rax)
    shr $16, %rdx
    movl %edx, 8(%rax)
    movl $0, 12(%rax)
    inc %ecx
    cmp $32, %ecx
    jne 1b
    ret

/* void probe_write(const char *text): a NUL-terminated line to the debug
 * console device. */
probe_write:
    mov %rdi, %rsi
1:  lodsb
    test %al, %al
    jz 2f
    mov $0xe9, %dx
    out %al, (%dx)
    jmp 1b
2:  ret

/* void probe_spin(uint64_t rounds): exactly two instructions a round;
 * rounds is not zero. */
.balign 16
.globl probe_spin
probe_spin:
    endbr64
1:  sub $1, %rdi
    jne 1b
    ret

/* uint64_t probe_table_address(void), uint64_t probe_table_bytes(void) */
.balign 16
.globl probe_table_address
probe_table_address:
    endbr64
    lea probe_table(%rip), %rax
    ret
.balign 16
.globl probe_table_bytes
probe_table_bytes:
    endbr64
    mov $TABLE_BYTES, %eax
    ret

/* The compiler's memory routines, a byte at a time: the probe moves a few
 * hundred bytes in all. */
.balign 16
.globl memset
memset:
    mov %rdi, %rax
    test %rdx, %rdx
    jz 2f
    mov %rdi, %rcx
1:  mov %sil, (%rcx)
    inc %rcx
    dec %rdx
    jne 1b
2:  ret
.balign 16
.globl memcpy
.globl memmove
memcpy:
memmove:
    mov %rdi, %rax
    test %rdx, %rdx
    jz 4f
    cmp %rsi, %rdi
    jb 2f
    lea -1(%rdi,%rdx), %rcx
    lea -1(%rsi,%rdx), %r8
1:  mov (%r8), %r9b
    mov %r9b, (%rcx)
    dec %rcx
    dec %r8
    dec %rdx
    jne 1b
    ret
2:  mov %rdi, %rcx
3:  mov (%rsi), %r9b
    mov %r9b, (%rcx)
    inc %rsi
    inc %rcx
    dec %rdx
    jne 3b
4:  ret

.section .rodata,"a",@progbits
pass_message: .asciz "X64-COUNTERS\n"
hex_digits: .ascii "0123456789abcdef"
.balign 8
boot_gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
boot_gdtr:
    .word 23
    .long boot_gdt - PROBE_OFFSET
probe_idtr:
    .word 32 * 16 - 1
    .quad probe_idt

.section .data,"aw",@progbits
.balign 8
fail_digits: .asciz "FAIL aa\n"
trap_digits: .asciz "TRAP aa 0000000000000000\n"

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
.balign 4096
probe_idt: .zero 4096
.balign 64
probe_table: .zero TABLE_BYTES
