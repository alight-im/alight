/*
 * Bare-metal harness for the loader execution probe on x64.
 *
 * QEMU enters through PVH; this file establishes long mode over an identity
 * map of the first 64 MiB and gives the probe a stack.  Any exception is a
 * triple fault, which fails the run.  The serial port and the debug exit
 * device are the harness's reporting path, not kernel functionality.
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
    lidt idtr                     /* empty: any exception is a triple fault */
    lea probe_image(%rip), %rdi
    mov probe_image_bytes(%rip), %rsi
    lea probe_arena(%rip), %rdx
    mov $0x1000000, %ecx
    lea probe_root(%rip), %r8
    mov probe_root_bytes(%rip), %r9
    mov probe_closure_root_bytes(%rip), %rax
    push %rax                      /* argument twelve */
    lea probe_closure_root(%rip), %rax
    push %rax                      /* argument eleven */
    mov probe_closure_image_bytes(%rip), %rax
    push %rax                      /* argument ten */
    lea probe_closure_image(%rip), %rax
    push %rax                      /* argument nine */
    mov probe_library_bytes(%rip), %rax
    push %rax                      /* argument eight */
    lea probe_library(%rip), %rax
    push %rax                      /* argument seven */
    call probe_main
    add $48, %rsp
    test %rax, %rax
    jnz fail
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b
fail:
    lea fail_message(%rip), %rdi
    call probe_write
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* uint64_t probe_instructions(void): instructions executed so far.  run.sh
 * starts QEMU with -icount shift=0, which advances the time-stamp counter
 * by one per instruction. */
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
pass_message: .asciz "LOADER-EXECUTION-PROBE x64\n"
fail_message: .asciz "FAIL loader execution probe\n"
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
    /* Identity-map the first 64 MiB with 2 MiB supervisor pages. */
    .set page, 0
    .rept 32
    .quad page + 0x83
    .set page, page + 0x200000
    .endr
    .zero 4096 - 32 * 8

.section .bss,"aw",@nobits
.balign 16
    .zero 1048576
boot_stack_top:
.balign 4096
.globl probe_arena
probe_arena: .zero 16777216
