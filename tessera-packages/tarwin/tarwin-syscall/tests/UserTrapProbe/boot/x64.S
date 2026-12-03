/* Kernel half of the x64 user-trap probe: long mode with SMEP and SMAP on,
 * one process image mapped for ring 3, the SYSCALL entry, and the user copy
 * accessors with their fault fixup. QEMU's PVH entry starts it in protected
 * mode.
 *
 * Address map (identity, 2 MiB pages; everything else is unmapped):
 *   0x000000..0x600000  kernel, supervisor only
 *   0x600000..0x800000  process image, user read/write/execute
 */
.equ USER_BASE, 0x600000
.equ USER_END,  0x800000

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
    movl $table_l4, %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x300620, %eax           /* PAE, OSFXSR, OSXMMEXCPT, SMEP, SMAP */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x901, %eax              /* SCE, LME, NXE */
    wrmsr
    movl %cr0, %eax
    andl $~4, %eax                /* EM clear */
    orl $0x80010003, %eax         /* PE, MP, WP, PG */
    movl %eax, %cr0
    ljmp $8, $long_entry

.code64
.balign 16
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    xor %eax, %eax
    movw %ax, %fs
    movw %ax, %gs
    lea kernel_stack_top(%rip), %rsp
    xor %ebp, %ebp

    /* Task state: the stack a fault from ring 3 arrives on. */
    lea tss(%rip), %rax
    lea kernel_stack_top(%rip), %rcx
    mov %rcx, 4(%rax)
    lea gdt_tss(%rip), %rdx
    mov %ax, 2(%rdx)
    shr $16, %rax
    mov %al, 4(%rdx)
    mov %ah, 7(%rdx)
    shr $16, %rax
    mov %eax, 8(%rdx)
    mov $0x28, %ax
    ltr %ax

    /* Exceptions 0..31: all fatal except a page fault inside an accessor. */
    lea idt(%rip), %rdi
    lea kernel_fault(%rip), %rax
    mov $32, %ecx
1:  call set_gate
    add $16, %rdi
    dec %ecx
    jnz 1b
    lea idt + 14 * 16(%rip), %rdi
    lea page_fault(%rip), %rax
    call set_gate
    lidt idtr(%rip)

    /* SYSCALL: kernel CS 0x08/SS 0x10; SYSRET: user CS 0x23/SS 0x1b. */
    mov $0xc0000081, %ecx         /* IA32_STAR */
    xor %eax, %eax
    mov $0x00100008, %edx
    wrmsr
    mov $0xc0000082, %ecx         /* IA32_LSTAR */
    lea syscall_entry(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    wrmsr
    mov $0xc0000084, %ecx         /* IA32_FMASK: clear IF, DF, TF, AC */
    mov $0x40700, %eax
    xor %edx, %edx
    wrmsr

    call probe_kernel_start       /* rax = the process's first handle name */
    mov %rax, %rdi
    mov $0x200000, %esi           /* outside the user range */
    mov $0x10000000, %edx         /* in the user range, nothing mapped */
    pushq $0x1b                   /* SS */
    pushq $USER_END               /* RSP */
    pushq $0x2                    /* RFLAGS */
    pushq $0x23                   /* CS */
    pushq $USER_BASE              /* RIP */
    iretq

/* rdi = gate, rax = handler: a present 64-bit interrupt gate in ring 0. */
set_gate:
    mov %rax, %rdx
    mov %dx, 0(%rdi)
    movw $8, 2(%rdi)
    movw $0x8e00, 4(%rdi)
    shr $16, %rdx
    mov %dx, 6(%rdi)
    shr $16, %rdx
    mov %edx, 8(%rdi)
    movl $0, 12(%rdi)
    ret

/* void probe_finish(const char *line, uint64_t failed): print, then leave QEMU. */
.globl probe_finish
probe_finish:
    mov %rsi, %rcx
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
3:  mov $0x3fd, %dx               /* let the last byte leave */
    in (%dx), %al
    test $0x40, %al
    jz 3b
    mov $0x10, %eax               /* isa-debug-exit: status 33, or 35 failed */
    test %rcx, %rcx
    jz 4f
    mov $0x11, %eax
4:  mov $0xf4, %dx
    out %eax, (%dx)
5:  hlt
    jmp 5b

/* User copy accessors (Tarwin §10.3): the caller has checked the address
 * against the user range; EFLAGS.AC is set only around the one access.
 * Each returns 0, or 1 through user_access_fixup when the access faulted.
 */
.balign 16
user_access_begin:
.globl probe_user_load8
probe_user_load8:
    stac
    movzbl (%rdi), %eax
    clac
    mov %al, (%rsi)
    xor %eax, %eax
    ret
.globl probe_user_store8
probe_user_store8:
    stac
    mov %sil, (%rdi)
    clac
    xor %eax, %eax
    ret
.globl probe_user_load64
probe_user_load64:
    stac
    mov (%rdi), %rax
    clac
    mov %rax, (%rsi)
    xor %eax, %eax
    ret
.globl probe_user_store64
probe_user_store64:
    stac
    mov %rsi, (%rdi)
    clac
    xor %eax, %eax
    ret
user_access_end:
user_access_fixup:
    clac
    mov $1, %eax
    ret

.globl probe_image_base
.globl probe_range_begin
probe_image_base:
probe_range_begin:
    mov $USER_BASE, %eax
    ret
.globl probe_range_end
probe_range_end:
    mov $0x40000000, %eax
    ret
.globl probe_kernel_memory
probe_kernel_memory:
    lea kernel_memory(%rip), %rax
    ret

/* The freestanding memory routines the compiler may call. */
.globl memset
memset:
    mov %rdi, %r8
    mov %esi, %eax
    mov %rdx, %rcx
    rep stosb
    mov %r8, %rax
    ret
.globl memcpy
.globl memmove
memcpy:
memmove:
    mov %rdi, %rax
    mov %rdx, %rcx
    cmp %rsi, %rdi
    ja 1f
    rep movsb
    ret
1:  lea -1(%rsi, %rcx), %rsi
    lea -1(%rdi, %rcx), %rdi
    std
    rep movsb
    cld
    ret

kernel_fault:
    lea kernel_fault_line(%rip), %rdi
    mov $1, %esi
    jmp probe_finish

/* Error code at 0(%rsp), the faulting RIP at 8(%rsp). rax is scratch in the
 * leaf accessors, the only code allowed to fault here. */
page_fault:
    mov 8(%rsp), %rax
    lea user_access_begin(%rip), %rdx
    cmp %rdx, %rax
    jb kernel_fault
    lea user_access_end(%rip), %rdx
    cmp %rdx, %rax
    jae kernel_fault
    lea user_access_fixup(%rip), %rax
    mov %rax, 8(%rsp)
    add $8, %rsp
    iretq

/* SYSCALL arrives on the process's stack with rcx = its next RIP and r11 =
 * its RFLAGS. The frame is X64SyscallFrame: rax, rbx, rcx, rdx, rsi, rdi,
 * rbp, rsp, r8..r15. Compiled kernel code on this target uses the SSE
 * registers, so the entry saves and restores the process's x87/SSE state
 * around it. One CPU, no interrupts: a global holds the user rsp.
 */
.balign 16
syscall_entry:
    mov %rsp, user_stack(%rip)
    lea kernel_stack_top(%rip), %rsp
    push %r15
    push %r14
    push %r13
    push %r12
    push %r11
    push %r10
    push %r9
    push %r8
    pushq user_stack(%rip)
    push %rbp
    push %rdi
    push %rsi
    push %rdx
    push %rcx
    push %rbx
    push %rax
    lea (%rsp), %rdi
    sub $512, %rsp
    fxsave64 (%rsp)
    call probe_trap               /* returns only to resume the caller */
    fxrstor64 (%rsp)
    add $512, %rsp
    pop %rax
    pop %rbx
    pop %rcx
    pop %rdx
    pop %rsi
    pop %rdi
    pop %rbp
    popq user_stack(%rip)
    pop %r8
    pop %r9
    pop %r10
    pop %r11
    pop %r12
    pop %r13
    pop %r14
    pop %r15
    mov user_stack(%rip), %rsp
    sysretq

.section .rodata,"a",@progbits
kernel_fault_line: .asciz "USER-TRAP-PROBE-FAILED kernel fault\n"
idtr:
    .word 32 * 16 - 1
    .quad idt

.section .data,"aw",@progbits
.balign 8
gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: kernel 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: kernel data */
    .quad 0x00cff3000000ffff      /* 0x18: user data */
    .quad 0x00affb000000ffff      /* 0x20: user 64-bit code */
gdt_tss:
    .quad 0x0000890000000067      /* 0x28: task state, base filled at boot */
    .quad 0
gdtr:
    .word gdtr - gdt - 1
    .long gdt
.balign 4096
table_l4:
    .quad table_l3 + 7
    .zero 4096 - 8
table_l3:
    .quad table_l2 + 7
    .zero 4096 - 8
table_l2:
    .quad 0x0000000000000083      /* kernel: present, writable, 2 MiB */
    .quad 0x0000000000200083
    .quad 0x0000000000400083
    .quad USER_BASE + 0x87        /* process image: and user */
    .zero 4096 - 4 * 8

.section .bss,"aw",@nobits
.balign 4096
kernel_memory: .space 16384
idt: .space 32 * 16
tss: .space 104
.balign 8
user_stack: .space 8
.space 65536
.balign 16
kernel_stack_top:

/* The separately linked process image, at the address it was linked for. */
.section .user,"awx",@progbits
.incbin USER_IMAGE
