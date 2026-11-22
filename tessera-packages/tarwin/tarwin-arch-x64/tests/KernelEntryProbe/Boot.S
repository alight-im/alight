/* Bare-metal execution probe for tarwin_x64_kernel_entry.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * builds the exact architectural state Tarwin's boot contract specifies for a
 * boot loader — long mode, identity paging and interrupts disabled — then
 * transfers directly to the real Entry.S kernel-entry object. The serial port
 * is harness output only, not kernel functionality.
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
    orl $0x901, %eax              /* SCE, LME and NXE */
    wrmsr
    movl %cr0, %eax
    andl $~4, %eax                /* EM clear */
    orl $0x80010001, %eax         /* PE, MP, PG and NE */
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
    /* Arrive with EFLAGS.AC set: the entry, not the loader, closes user
       access when it turns SMAP on. */
    pushfq
    orq $0x40000, (%rsp)
    popfq
    lea tbib(%rip), %rdi
    jmp tarwin_x64_kernel_entry

/* The composition-owned bootstrap entry. Entry.S must hand the TBIB physical
 * address through unchanged, switch to its own boot stack, keep interrupts and
 * the direction flag clear, and enter with the ordinary kernel call frame.
 * Reaching this routine is the first time probe policy runs.
 */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    lea tbib(%rip), %rax
    cmp %rax, %rdi
    jne fail
    test %rbp, %rbp
    jne fail

    pushfq
    pop %rax
    test $0x200, %rax             /* IF */
    jne fail
    test $0x400, %rax             /* DF */
    jne fail

    mov %rsp, %rcx
    and $15, %rcx
    cmp $8, %rcx                  /* call frame: entry rsp+8 is 16-aligned */
    jne fail

    lea tarwin_x64_boot_stack_top(%rip), %rax
    mov %rsp, %rcx
    cmp %rax, %rcx
    jae fail
    sub $24576, %rax
    cmp %rax, %rcx
    jb fail

    /* Section 6.7: every security control this CPU enumerates is already
       on, and none it does not enumerate was written. */
    mov %cr0, %rax
    test $0x10000, %rax           /* WP */
    je fail
    xor %r8d, %r8d                /* expected CR4 controls */
    xor %r9d, %r9d                /* expected IA32_S_CET */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 1f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    bt $7, %ebx                   /* SMEP */
    jnc 2f
    or $0x100000, %r8d
2:  bt $20, %ebx                  /* SMAP */
    jnc 2f
    or $0x200000, %r8d
2:  bt $2, %ecx                   /* UMIP */
    jnc 2f
    or $0x800, %r8d
2:  bt $7, %ecx                   /* CET shadow stacks */
    jnc 2f
    or $0x800000, %r8d
2:  bt $20, %edx                  /* CET indirect branch tracking */
    jnc 1f
    or $0x800000, %r8d
    mov $4, %r9d
1:  mov %cr4, %rax
    and $0xb00800, %eax           /* CET, SMAP, SMEP and UMIP */
    cmp %r8d, %eax
    jne fail
    pushfq
    pop %rax
    test $0x40000, %rax           /* AC: user access closed under SMAP */
    jne fail
    test $0x800000, %r8d
    je 1f
    mov $0x6a2, %ecx              /* IA32_S_CET */
    rdmsr
    cmp %r9d, %eax
    jne fail
    test %edx, %edx
    jne fail
1:  test $0x300000, %r8d
    je fail                       /* a CPU with neither proves nothing here */

    cmpb $0x54, tbib(%rip)        /* TBIB magic byte 0 ('T') */
    jne fail
    cmpb $0x42, tbib+1(%rip)      /* 'B' */
    jne fail
    cmpb $0x49, tbib+2(%rip)      /* 'I' */
    jne fail
    cmpb $0x42, tbib+3(%rip)      /* 'B' */
    jne fail

    lea pass_string(%rip), %rsi
    call write_serial
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail:
    lea fail_string(%rip), %rsi
    call write_serial
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* rsi names a NUL-terminated harness message. COM1 is polling-only here. */
write_serial:
    mov $0x3fd, %dx
1:  in (%dx), %al
    test $0x20, %al
    jz 1b
    lodsb
    test %al, %al
    jz 2f
    mov $0x3f8, %dx
    out %al, (%dx)
    jmp write_serial
2:  ret

/* Other composition-owned symbols referenced by the complete architecture
 * object. This probe does not transfer to them; reaching one is terminal. */
.globl tarwin_kernel_thread_exit
/* No thread work is ever requested here. */
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    jmp fail

.section .rodata,"a",@progbits
pass_string: .asciz "X64-KERNEL-ENTRY-TBIB-AND-BOOT-STACK\n"
fail_string: .asciz "X64-KERNEL-ENTRY-FAIL\n"

.balign 8
gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
gdtr:
    .word 23
    .long gdt

.section .data,"aw",@progbits
.balign 4096
host_l4:
    .quad host_l3 + 7
    .zero 4096 - 8
.balign 4096
host_l3:
    .quad host_l2 + 7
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

.balign 4096
tbib:
    .byte 0x54, 0x42, 0x49, 0x42  /* "TBIB" */
    .zero 4092

.section .bss,"aw",@nobits
.balign 16
    .zero 16384
harness_stack_top:
