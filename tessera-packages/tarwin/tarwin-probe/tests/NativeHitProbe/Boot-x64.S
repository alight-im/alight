/*
 * Bare-metal harness for the native hit probe on x64.
 *
 * QEMU enters through PVH; this file reaches long mode over an identity map
 * of the first 64 MiB. Probe.swift is the kernel here. This file holds what
 * Swift cannot say: the reset code, the exception stubs that play the
 * architecture port's trap handler, and hand-written probe texts that do
 * what no verified probe does. The serial port and the debug exit device
 * are the harness's reporting path.
 */
.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

.section .text.boot,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld
    lgdt gdtr
    movl $boot_l4, %eax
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
    lea harness_stack_top(%rip), %rsp
    xor %ebp, %ebp

    /* Every vector reaches `trap` with its number and an error code. */
    lea stubs(%rip), %rsi
    lea idt(%rip), %rdi
    mov $32, %ecx
1:  mov %rsi, %rax
    movw %ax, (%rdi)
    movw $8, 2(%rdi)
    movw $0x8e00, 4(%rdi)         /* present 64-bit interrupt gate */
    shr $16, %rax
    movw %ax, 6(%rdi)
    shr $16, %rax
    movl %eax, 8(%rdi)
    movl $0, 12(%rdi)
    add $16, %rsi
    add $16, %rdi
    dec %ecx
    jnz 1b
    lidt idtr

    call probe_main
    test %rax, %rax
    jnz fail
    lea pass_message(%rip), %rdi
    call harness_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp leave
fail:
    lea fail_message(%rip), %rdi
    call harness_write
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
leave:
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* void harness_write(const char *text): a NUL-terminated line to COM1. */
.globl harness_write
harness_write:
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

/* void harness_sync_text(start, bytes): nothing to do on x64. */
.globl harness_sync_text
harness_sync_text:
    ret

/* Shadow-stack machine evidence is rv64-only in this harness: answer absent
 * here so the shared kernel never enters hits in shadow mode. */
.globl harness_shadow_stack
harness_shadow_stack:
    xor %eax, %eax
    ret
.globl harness_ssp
harness_ssp:
    ud2

/* uint64_t harness_foreign_trap(void): kernel code that traps. The handler
 * steps over the instruction, so it returns 9. Also copied as an image. */
.balign 16
.globl harness_foreign_trap
.globl harness_foreign_trap_end
harness_foreign_trap:
    ud2
    mov $9, %eax
    ret
harness_foreign_trap_end:

/* The probe texts. Each is position independent. */
.balign 16
.globl blob_returns
.globl blob_returns_end
blob_returns:
    mov $7, %eax
    ret
blob_returns_end:

/* Clobber every callee-saved register, move the stack pointer, trap. */
.balign 16
.globl blob_traps
.globl blob_traps_end
blob_traps:
    xor %ebx, %ebx
    xor %ebp, %ebp
    xor %r12d, %r12d
    xor %r13d, %r13d
    xor %r14d, %r14d
    xor %r15d, %r15d
    sub $0x40, %rsp
    ud2
blob_traps_end:

/* A store to an address that is not canonical. */
.balign 16
.globl blob_stores
.globl blob_stores_end
blob_stores:
    movabs $0x900000000000, %rax
    mov %rax, (%rax)
    ret
blob_stores_end:

/* Call the function the trace record's first word names (lane 1), return
 * its second (lane 2); lane zero is the record's word count. */
.balign 16
.globl blob_calls
.globl blob_calls_end
blob_calls:
    push %rbx
    mov %rdi, %rbx
    call *8(%rdi)
    mov 16(%rbx), %rax
    pop %rbx
    ret
blob_calls_end:

.balign 16
.globl blob_calls_then_traps
.globl blob_calls_then_traps_end
blob_calls_then_traps:
    push %rbx
    mov %rdi, %rbx
    call *8(%rdi)
    ud2
blob_calls_then_traps_end:

/* Each vector's stub: an error code of zero where the CPU pushes none, then
 * the vector number. */
.balign 16
stubs:
    .set vector, 0
    .rept 32
    .balign 16
    .if (vector == 8) || ((vector >= 10) && (vector <= 14)) || (vector == 17) || (vector == 21) || (vector == 29) || (vector == 30)
    .else
    push $0
    .endif
    push $vector
    jmp trap
    .set vector, vector + 1
    .endr

/* The trap handler: ask Probe.swift (which asks the probe package) what the
 * trap is. 1: resume at the given program counter with the given first
 * argument. 0: not a probe's; step over the two-byte instruction. Otherwise
 * stop. The probe stays in ring 0, so the frame is on the trapped stack. */
trap:
    push %rax
    push %rcx
    push %rdx
    push %rsi
    push %rdi
    push %r8
    push %r9
    push %r10
    push %r11
    sub $16, %rsp
    mov 104(%rsp), %rdi           /* the trapped program counter */
    mov %rsp, %rsi
    cld
    call harness_trap
    cmp $1, %rax
    je 1f
    test %rax, %rax
    jnz unexpected
    addq $2, 104(%rsp)
    jmp 2f
1:  mov (%rsp), %rcx
    mov %rcx, 104(%rsp)
    mov 8(%rsp), %rcx
    mov %rcx, 48(%rsp)            /* the first argument register */
2:  add $16, %rsp
    pop %r11
    pop %r10
    pop %r9
    pop %r8
    pop %rdi
    pop %rsi
    pop %rdx
    pop %rcx
    pop %rax
    add $16, %rsp
    iretq
unexpected:
    lea trap_message(%rip), %rdi
    call harness_write
    mov $0x11, %eax
    jmp leave

.section .rodata,"a",@progbits
pass_message: .asciz "NATIVE-HIT-PROBE x64\n"
fail_message: .asciz "FAIL native hit probe\n"
trap_message: .asciz "FAIL unexpected exception\n"
.balign 8
gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
gdtr:
    .word 23
    .long gdt
idtr:
    .word 32 * 16 - 1
    .quad idt

.section .data,"aw",@progbits
.balign 4096
boot_l4:
    .quad boot_l3 + 3
    .zero 4096 - 8
.balign 4096
boot_l3:
    .quad boot_l2 + 3
    .zero 4096 - 8
.balign 4096
boot_l2:
    /* Identity-map the first 64 MiB with 2 MiB supervisor pages. */
    .set page, 0
    .rept 32
    .quad page + 0x83
    .set page, page + 0x200000
    .endr
    .zero 4096 - 32 * 8

.section .bss,"aw",@nobits
.balign 16
idt: .zero 32 * 16
.balign 16
    .zero 262144
harness_stack_top:
