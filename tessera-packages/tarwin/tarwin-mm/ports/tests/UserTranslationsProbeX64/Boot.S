/*
 * Bare-metal harness for the x64 user-translations probe.
 *
 * The image is linked in the upper half and loaded at physical addresses.
 * QEMU enters through PVH in 32-bit protected mode; this file establishes
 * what Tarwin section 6.6 hands the kernel: long mode, paging on with an
 * identity map, interrupts disabled.  Probe.swift builds the kernel root
 * and the direct map while running at physical addresses, enters the
 * kernel's tables and continues at its linked upper-half address, where it
 * runs a few instructions in ring 3 through probe_user_enter; every
 * exception ring 3 takes comes back to Probe.swift, which answers it as a
 * trap handler does.  The harness follows the architecture package's
 * LiveTranslationProbe.  The serial port and the debug exit device are the
 * harness's reporting path, not kernel functionality.
 */
.equ PROBE_OFFSET, 0xffff800000000000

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
    lgdt boot_gdtr - PROBE_OFFSET
    movl $(boot_l4 - PROBE_OFFSET), %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x20, %eax               /* PAE */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x100, %eax              /* LME; the kernel's entry sets NXE */
    wrmsr
    movl %cr0, %eax
    orl $0x80010001, %eax         /* PE, WP and PG */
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
    lea probe_boot_stack_top(%rip), %rsp
    xor %ebp, %ebp
    lidt empty_idtr(%rip)         /* any exception before the switch is a triple fault */
    call probe_boot               /* returns only to report a failure */
    jmp probe_fail_code

/* void probe_high_entry(argument): where tarwin_x64_enter_translation
 * continues, at its upper-half address and on the upper-half stack. */
.balign 16
.globl probe_high_entry
probe_high_entry:
    endbr64
    mov %rdi, %r12
    /* The descriptor tables at their linked, upper-half addresses. */
    lea probe_vector_stubs(%rip), %rax
    lea probe_idt(%rip), %rdx
    mov $32, %ecx
1:  mov %ax, (%rdx)
    movw $8, 2(%rdx)
    movw $0x8e00, 4(%rdx)         /* present interrupt gate, no IST */
    mov %rax, %r8
    shr $16, %r8
    mov %r8w, 6(%rdx)
    shr $16, %r8
    mov %r8d, 8(%rdx)
    movl $0, 12(%rdx)
    add $16, %rax
    add $16, %rdx
    dec %ecx
    jnz 1b
    movw $0xee00, probe_idt + 3 * 16 + 4(%rip)   /* #BP from ring 3 */
    /* The task state segment: only RSP0, which probe_user_enter sets. */
    lea probe_tss(%rip), %rax
    lea probe_gdt(%rip), %rdx
    movw $103, 40(%rdx)
    mov %ax, 42(%rdx)
    shr $16, %rax
    mov %al, 44(%rdx)
    movb $0x89, 45(%rdx)          /* present, available 64-bit TSS */
    movb $0, 46(%rdx)
    mov %ah, 47(%rdx)
    shr $16, %rax
    mov %eax, 48(%rdx)
    movl $0, 52(%rdx)
    movw $104, probe_tss + 102(%rip)   /* no I/O permission bitmap */
    lea probe_gdt(%rip), %rax
    mov %rax, high_gdtr + 2(%rip)
    lgdt high_gdtr(%rip)
    mov $40, %ax
    ltr %ax
    lea probe_idt(%rip), %rax
    mov %rax, high_idtr + 2(%rip)
    lidt high_idtr(%rip)
    mov %r12, %rdi
    call probe_high
    test %rax, %rax
    jnz probe_fail_code
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp probe_exit

/* void probe_fail(void): the symbol the link gives every kernel upcall the
 * probe never makes. */
.balign 16
.globl probe_fail
probe_fail:
    endbr64
    mov $0xff, %eax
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

/* Addresses of the image's parts as the CPU sees them now: physical before
 * the switch, upper-half after. */
.macro address_of name, symbol
.balign 16
.globl \name
\name:
    endbr64
    lea \symbol(%rip), %rax
    ret
.endm
address_of probe_text_start_address, probe_text_start
address_of probe_rodata_start_address, probe_rodata_start
address_of probe_data_start_address, probe_data_start
address_of probe_image_end_address, probe_image_end
address_of probe_boot_stack_top_address, probe_boot_stack_top
address_of probe_high_entry_address, probe_high_entry

/* uint64_t probe_features(void): bit 0 is 1 GiB pages
 * (CPUID.80000001H:EDX bit 26), bit 1 PCIDs (CPUID.01H:ECX bit 17), bit 2
 * INVPCID (CPUID.(07H,0):EBX bit 10); bits 8-15 are the physical address
 * width (CPUID.80000008H:EAX bits 7:0). */
.balign 16
.globl probe_features
probe_features:
    endbr64
    push %rbx
    mov $0x80000001, %eax
    cpuid
    shr $26, %edx
    and $1, %edx
    mov %edx, %esi
    mov $1, %eax
    cpuid
    shr $16, %ecx
    and $2, %ecx
    or %ecx, %esi
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    shr $8, %ebx
    and $4, %ebx
    or %ebx, %esi
    mov $0x80000008, %eax
    cpuid
    movzbl %al, %eax
    shl $8, %eax
    or %esi, %eax
    pop %rbx
    ret

/* uint64_t probe_try_read(address, uint64_t *out): 1 when the load
 * completed, 0 when it raised an exception; the handler resumes at the
 * recovery address the access left in probe_recover. */
.balign 16
.globl probe_try_read
probe_try_read:
    endbr64
    lea 9f(%rip), %rax
    mov %rax, probe_recover(%rip)
    mov (%rdi), %rax
    mov %rax, (%rsi)
    movq $0, probe_recover(%rip)
    mov $1, %eax
    ret
9:  xor %eax, %eax
    ret

/* uint64_t probe_last_fault(void): vector << 32 | error code of the last
 * recovered exception. */
.balign 16
.globl probe_last_fault
probe_last_fault:
    endbr64
    mov probe_fault(%rip), %rax
    ret

/* Its CR2 and its instruction pointer. */
.balign 16
.globl probe_last_fault_address
probe_last_fault_address:
    endbr64
    mov probe_fault_address(%rip), %rax
    ret
.balign 16
.globl probe_last_fault_ip
probe_last_fault_ip:
    endbr64
    mov probe_fault_ip(%rip), %rax
    ret

/* void probe_user_enter(uint64_t frame[6]): run ring 3 with rdi and rsi
 * from frame[0] and frame[1] at the instruction pointer in frame[2], until
 * it raises an exception.  On return frame[0] and frame[1] are ring 3's rdi
 * and rsi, frame[2] the exception's instruction pointer, frame[3] its
 * vector, frame[4] its error code and frame[5] CR2.  The user program uses
 * no other register and no stack.  One processor, no nesting: the kernel
 * context is the callee-saved registers pushed here, and RSP0 names the
 * stack below them and the two words that find them again, so the
 * exception's frame lands there. */
.balign 16
.globl probe_user_enter
probe_user_enter:
    endbr64
    push %rbx
    push %rbp
    push %r12
    push %r13
    push %r14
    push %r15
    mov %rsp, %rax
    and $-16, %rsp                /* the CPU aligns RSP0 before it pushes */
    push %rax
    push %rdi
    mov %rsp, probe_tss + 4(%rip)
    push $0x1b                    /* SS: user data */
    push $0                       /* RSP: the program has no stack */
    push $2                       /* RFLAGS: interrupts off */
    push $0x23                    /* CS: user 64-bit code */
    push 16(%rdi)
    mov 8(%rdi), %rsi
    mov (%rdi), %rdi
    iretq

/* One stub per vector, 16 bytes apart.  Vectors 8, 10-14, 17 and 21 push an
 * error code; the others get a zero so the frame is the same. */
.balign 16
probe_vector_stubs:
.set vector, 0
.rept 32
    .balign 16
    endbr64
    .if vector != 8 && (vector < 10 || vector > 14) && vector != 17 && vector != 21
    push $0
    .endif
    push $vector
    jmp probe_exception
    .set vector, vector + 1
.endr

/* From ring 3: store the frame and return from probe_user_enter.  From the
 * kernel an exception is expected only while a recovery address is armed;
 * the handler then runs on the interrupted stack and uses rax, which the
 * accessor above overwrites on its recovery path. */
.balign 16
probe_exception:
    testb $3, 24(%rsp)            /* CS of the interrupted frame */
    jz 1f
    mov 56(%rsp), %rax            /* the frame, pushed above RSP0 */
    mov %rdi, (%rax)
    mov %rsi, 8(%rax)
    mov 16(%rsp), %rdx
    mov %rdx, 16(%rax)
    mov (%rsp), %rdx
    mov %rdx, 24(%rax)
    mov 8(%rsp), %rdx
    mov %rdx, 32(%rax)
    mov %cr2, %rdx
    mov %rdx, 40(%rax)
    mov 64(%rsp), %rsp            /* the stack pointer saved above it */
    pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbp
    pop %rbx
    ret
1:  mov %cr2, %rax
    mov %rax, probe_fault_address(%rip)
    mov 16(%rsp), %rax
    mov %rax, probe_fault_ip(%rip)
    mov probe_recover(%rip), %rax
    test %rax, %rax
    jz probe_unexpected
    movq $0, probe_recover(%rip)
    mov %rax, 16(%rsp)            /* RIP of the interrupted frame */
    mov (%rsp), %rax              /* vector */
    shl $32, %rax
    or 8(%rsp), %rax              /* error code */
    mov %rax, probe_fault(%rip)
    add $16, %rsp
    iretq

probe_unexpected:
    lea trap_message(%rip), %rdi
    call probe_write
    mov $0x11, %eax
    jmp probe_exit

.section .rodata,"a",@progbits
pass_message: .asciz "TARWIN-MM-USER-TRANSLATIONS-X64\n"
trap_message: .asciz "FAIL unexpected exception\n"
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
probe_recover: .quad 0
probe_fault: .quad 0
probe_fault_address: .quad 0
probe_fault_ip: .quad 0
fail_digits: .asciz "FAIL aa\n"
.balign 8
probe_gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: kernel 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: kernel data */
    .quad 0x00cff3000000ffff      /* 0x18: user data */
    .quad 0x00affb000000ffff      /* 0x20: user 64-bit code */
    .quad 0, 0                    /* 0x28: the task state segment */
high_gdtr:
    .word 7 * 8 - 1
    .quad 0
.balign 8
high_idtr:
    .word 32 * 16 - 1
    .quad 0
/* The boot loader's identity map: the first 128 MiB with 2 MiB supervisor
 * pages, which covers the image and the frames the probe builds tables in. */
.balign 4096
boot_l4:
    .quad boot_l3 - PROBE_OFFSET + 3
    .zero 4096 - 8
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
probe_idt: .zero 4096
.balign 16
probe_tss: .zero 104
.balign 4096
probe_boot_stack_bottom: .zero 65536
.globl probe_boot_stack_top
probe_boot_stack_top:
