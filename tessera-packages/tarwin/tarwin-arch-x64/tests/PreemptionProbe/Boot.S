/*
 * Bare-metal harness for Tarwin's x64 preemption path (Tarwin sections 8.3,
 * 12.9 and 18), run on QEMU.
 *
 * The image is linked in the upper half and loaded at physical addresses.
 * QEMU enters through PVH in 32-bit protected mode; this file establishes
 * long mode with the first 128 MiB mapped at their physical addresses, at the
 * kernel's upper-half addresses and at 4 GiB, turns on the processor state
 * the kernel's exception path saves, and continues in Probe.swift at its
 * linked address.  The mapping at 4 GiB is what the user thread runs in.  The serial
 * port and the debug exit device are the harness's reporting path, not kernel
 * functionality.
 */
.equ PROBE_OFFSET, 0xffff800000000000
.equ USER_OFFSET, 0x100000000       /* user addresses start at 4 GiB */
.equ STACK_BYTES, 32768
.equ CONTEXT_SLOT, 1152
.equ USER_COUNT, 200000        /* counts between two system calls */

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
    mov $7, %eax                  /* XCR0: x87, SSE and AVX */
    xor %edx, %edx
    xsetbv
    movabs $high_entry, %rax
    jmp *%rax

.balign 16
high_entry:
    lea probe_stacks + STACK_BYTES(%rip), %rsp    /* thread 0's kernel stack */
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
address_of probe_syscall_entry_address, tarwin_x64_syscall_entry
address_of probe_percpu_address, probe_percpu
address_of probe_exception_stack_top, probe_exception_stack_end
address_of probe_words_address, probe_words
address_of probe_worker_address, probe_worker
address_of probe_user_thread_address, probe_user_thread
address_of probe_gdt_address, probe_gdt
address_of probe_tss_address, probe_tss
address_of probe_idt_address, probe_idt
address_of probe_pointer_address, probe_pointer

/* What the user thread is given, at the user addresses of the same memory. */
.macro user_address_of name, symbol
.balign 16
.globl \name
\name:
    endbr64
    lea \symbol(%rip), %rax
    movabs $(PROBE_OFFSET - USER_OFFSET), %rdx
    sub %rdx, %rax
    ret
.endm
user_address_of probe_user_code_address, probe_user_code
user_address_of probe_user_stack_top, probe_user_stack_end
user_address_of probe_user_words_address, probe_words

/* uint64_t probe_thread_stack_top(index) */
.balign 16
.globl probe_thread_stack_top
probe_thread_stack_top:
    endbr64
    lea probe_stacks(%rip), %rax
    inc %rdi
    shl $15, %rdi                 /* STACK_BYTES */
    add %rdi, %rax
    ret

/* uint64_t probe_context_address(index) */
.balign 16
.globl probe_context_address
probe_context_address:
    endbr64
    lea probe_contexts(%rip), %rax
    imul $CONTEXT_SLOT, %rdi, %rdi
    add %rdi, %rax
    ret

.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    endbr64
    mov %rsp, %rax
    ret

/* void probe_kernel_trap(void): an exception taken from kernel code. */
.balign 16
.globl probe_kernel_trap
probe_kernel_trap:
    endbr64
    int $0x41
    ret

/* Load every register the loops hold with a value derived from the seed in
 * rsi, and check them all.  rax is scratch. */
.macro load_pattern
    lea 1(%rsi), %rbx
    lea 2(%rsi), %rbp
    lea 3(%rsi), %r8
    lea 4(%rsi), %r9
    lea 5(%rsi), %r10
    lea 6(%rsi), %r12
    lea 7(%rsi), %r13
    lea 8(%rsi), %r14
    lea 9(%rsi), %r15
    movq %rsi, %xmm15
    vpbroadcastq %xmm15, %ymm14
.endm
.macro check_register offset, register, mismatch
    lea \offset(%rsi), %rax
    cmp %rax, \register
    jne \mismatch
.endm
.macro check_pattern mismatch
    check_register 1, %rbx, \mismatch
    check_register 2, %rbp, \mismatch
    check_register 3, %r8, \mismatch
    check_register 4, %r9, \mismatch
    check_register 5, %r10, \mismatch
    check_register 6, %r12, \mismatch
    check_register 7, %r13, \mismatch
    check_register 8, %r14, \mismatch
    check_register 9, %r15, \mismatch
    movq %xmm15, %rax
    cmp %rax, %rsi
    jne \mismatch
    vextracti128 $1, %ymm14, %xmm13
    vpextrq $1, %xmm13, %rax       /* the top quarter of the AVX register */
    cmp %rax, %rsi
    jne \mismatch
.endm

/* uint64_t probe_register_soak(uint64_t *counter, seed, iterations): count
 * `iterations` in *counter, checking every held register each time.  Returns
 * 0, or 1 as soon as a register differs from what was loaded. */
.balign 16
.globl probe_register_soak
probe_register_soak:
    endbr64
    push %rbx
    push %rbp
    push %r12
    push %r13
    push %r14
    push %r15
    load_pattern
1:  incq (%rdi)
    check_pattern 9f
    dec %rdx
    jnz 1b
    xor %eax, %eax
    jmp 8f
9:  mov $1, %eax
8:  pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbp
    pop %rbx
    ret

/* The user program, entered at privilege level 3 with rdi = counter,
 * rsi = seed and rdx = the number of system calls to make.  Between system
 * calls it counts in *counter, checking every held register each time.
 * System call 7 returns its argument plus one; 9 ends the program; 11 reports
 * a register that changed or a wrong result.  SYSCALL itself replaces rcx
 * and r11.  It runs at the user addresses, so it is position independent. */
.balign 16
.globl probe_user_code
probe_user_code:
    load_pattern
2:  mov $USER_COUNT, %ecx
1:  incq (%rdi)
    check_pattern 9f
    dec %ecx
    jnz 1b
    push %rdi
    mov %rdx, %rdi
    mov $7, %eax
    syscall
    pop %rdi
    dec %rax
    cmp %rax, %rdx
    jne 9f
    dec %rdx
    jnz 2b
    mov $9, %eax
    syscall
0:  jmp 0b
9:  mov $11, %eax
    syscall
0:  jmp 0b

.section .rodata,"a",@progbits
pass_message: .asciz "X64-PREEMPTION\n"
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
/* The first 128 MiB with 2 MiB pages, user accessible because the user
 * thread's code, stack and counter are in the image, at virtual address
 * zero, at USER_OFFSET and at PROBE_OFFSET. */
.balign 4096
boot_l4:
    .quad boot_l3 - PROBE_OFFSET + 7
    .zero 255 * 8
    .quad boot_l3 - PROBE_OFFSET + 7
    .zero 255 * 8
.balign 4096
boot_l3:
    .quad boot_l2 - PROBE_OFFSET + 7
    .zero 3 * 8
    .quad boot_l2 - PROBE_OFFSET + 7      /* USER_OFFSET */
    .zero 4096 - 5 * 8
.balign 4096
boot_l2:
.set frame, 0
.rept 64
    .quad frame + 0x87
    .set frame, frame + 0x200000
.endr
    .zero 4096 - 64 * 8

.section .bss,"aw",@nobits
.balign 4096
probe_stacks: .zero 4 * STACK_BYTES
probe_exception_stack: .zero STACK_BYTES
probe_exception_stack_end:
probe_user_stack: .zero 16384
probe_user_stack_end:
.balign 64
probe_contexts: .zero 4 * CONTEXT_SLOT
.balign 4096
probe_idt: .zero 4096
.balign 64
probe_percpu: .zero 128
probe_gdt: .zero 64
probe_tss: .zero 128
probe_pointer: .zero 16
probe_words: .zero 8 * 8
