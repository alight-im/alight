/*
 * Bare-metal harness for Tarwin's x64 memory routines (Memory.S).
 *
 * The checks themselves are Probe.swift, compiled as Embedded Swift the way
 * kernel code is, so the routines are also exercised by whatever copies and
 * fills the compiler emits for that code.  QEMU enters through PVH; this
 * file establishes long mode over an identity map and gives the probe a
 * stack.  Any exception is a triple fault, which fails the run.  The serial port and the debug
 * exit device are the harness's reporting path, not kernel functionality.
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
    orl $0x620, %eax              /* PAE, OSFXSR and OSXMMEXCPT: Swift may use SSE */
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
    lidt idtr                     /* empty: any exception is a triple fault */

    lea probe_left(%rip), %rdi
    lea probe_right(%rip), %rsi
    lea probe_large(%rip), %rdx
    lea probe_atomic16(%rip), %rcx
    call probe_main
    test %rax, %rax
    jnz fail

    /* The routines never leave the direction flag set. */
    pushfq
    pop %rax
    test $0x400, %eax
    jnz fail_direction

    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail_direction:
    mov $8, %eax
fail:
    shl $5, %rax                  /* 32 bytes per message */
    lea failure_messages(%rip), %rdi
    add %rax, %rdi
    call probe_write
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* uint64_t probe_instructions(void): instructions executed so far.  run.sh
 * starts QEMU with -icount shift=0, which advances the time-stamp counter
 * by one per instruction (one per iteration of a repeated string
 * instruction). */
.globl probe_instructions
probe_instructions:
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    ret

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
.balign 32
failure_messages:
    .balign 32
    .asciz "unused\n"
    .balign 32
    .asciz "FAIL memcpy\n"
    .balign 32
    .asciz "FAIL memmove\n"
    .balign 32
    .asciz "FAIL memset\n"
    .balign 32
    .asciz "FAIL memcmp\n"
    .balign 32
    .asciz "FAIL bcmp\n"
    .balign 32
    .asciz "FAIL compiler-emitted copy\n"
    .balign 32
    .asciz "FAIL benchmark\n"
    .balign 32
    .asciz "FAIL direction flag left set\n"
    .balign 32
    .asciz "FAIL atomic16\n"
pass_message: .asciz "X64-MEMORY-ROUTINES\n"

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
.balign 16
    .zero 32768
boot_stack_top:
.balign 64
.globl probe_left
probe_left: .zero 4096
.globl probe_right
probe_right: .zero 4096
.balign 16
.globl probe_atomic16
probe_atomic16: .zero 32
/* Two 1 MiB halves for the cost measurements. */
.globl probe_large
probe_large: .zero 2097152
