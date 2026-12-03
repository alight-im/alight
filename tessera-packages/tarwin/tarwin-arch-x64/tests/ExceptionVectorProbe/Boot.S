/* Bare-metal execution probe for the x64 exception-entry object.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * establishes long mode, one flat kernel GDT, a pinned per-CPU block and IDT
 * entries targeting Entry.S's fixed-stride vector thunks, then executes a
 * nested INT3 sequence. The measured entry, nesting, save, restore and IRET
 * paths are the real Entry.S instructions; the serial port is harness output.
 */

/* Every integer register the frame owns is loaded with one distinctive value,
 * checked without a temporary and then deliberately destroyed in dispatch.
 * Memory-form comparisons are intentional: using a scratch register would make
 * that register's own restoration unobservable.
 */
.macro LOAD_ARCH_STATE
    mov state_rax(%rip), %rax
    mov state_rbx(%rip), %rbx
    mov state_rcx(%rip), %rcx
    mov state_rdx(%rip), %rdx
    mov state_rsi(%rip), %rsi
    mov state_rdi(%rip), %rdi
    mov state_rbp(%rip), %rbp
    mov state_r8(%rip), %r8
    mov state_r9(%rip), %r9
    mov state_r10(%rip), %r10
    mov state_r11(%rip), %r11
    mov state_r12(%rip), %r12
    mov state_r13(%rip), %r13
    mov state_r14(%rip), %r14
    mov state_r15(%rip), %r15
.endm

.macro CHECK_ARCH_STATE target
    cmpq state_rax(%rip), %rax
    jne \target
    cmpq state_rbx(%rip), %rbx
    jne \target
    cmpq state_rcx(%rip), %rcx
    jne \target
    cmpq state_rdx(%rip), %rdx
    jne \target
    cmpq state_rsi(%rip), %rsi
    jne \target
    cmpq state_rdi(%rip), %rdi
    jne \target
    cmpq state_rbp(%rip), %rbp
    jne \target
    cmpq state_r8(%rip), %r8
    jne \target
    cmpq state_r9(%rip), %r9
    jne \target
    cmpq state_r10(%rip), %r10
    jne \target
    cmpq state_r11(%rip), %r11
    jne \target
    cmpq state_r12(%rip), %r12
    jne \target
    cmpq state_r13(%rip), %r13
    jne \target
    cmpq state_r14(%rip), %r14
    jne \target
    cmpq state_r15(%rip), %r15
    jne \target
.endm

.macro CLOBBERS_ARCH_STATE
    mov $0x6f6f6f6f6f6f6f6f, %rax
    mov $0x6f6f6f6f6f6f6f6f, %rbx
    mov $0x6f6f6f6f6f6f6f6f, %rcx
    mov $0x6f6f6f6f6f6f6f6f, %rdx
    mov $0x6f6f6f6f6f6f6f6f, %rsi
    mov $0x6f6f6f6f6f6f6f6f, %rdi
    mov $0x6f6f6f6f6f6f6f6f, %rbp
    mov $0x6f6f6f6f6f6f6f6f, %r8
    mov $0x6f6f6f6f6f6f6f6f, %r9
    mov $0x6f6f6f6f6f6f6f6f, %r10
    mov $0x6f6f6f6f6f6f6f6f, %r11
    mov $0x6f6f6f6f6f6f6f6f, %r12
    mov $0x6f6f6f6f6f6f6f6f, %r13
    mov $0x6f6f6f6f6f6f6f6f, %r14
    mov $0x6f6f6f6f6f6f6f6f, %r15
.endm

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
    orl $0x40620, %eax            /* PAE, OSFXSR, OSXMMEXCPT and OSXSAVE */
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

    /* Tarwin's x64.v3 baseline includes x87, SSE and AVX as eager ordinary
       state. Enable all three before any Entry.S XSAVE path executes. */
    mov $7, %eax
    xor %edx, %edx
    xor %ecx, %ecx
    xsetbv

    lea tbib(%rip), %rdi
    jmp tarwin_x64_kernel_entry

/* The composition-owned bootstrap entry. Install the machine facts the
 * architecture contract says composition owns, then execute one outer INT3
 * whose dispatcher intentionally raises one nested INT3.
 */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    sub $8, %rsp                  /* ordinary ABI alignment for calls below */
    lea tbib(%rip), %rax
    cmp %rax, %rdi
    jne fail
    test %rbp, %rbp
    jne fail

    /* Publish the pinned per-CPU block through kernel GS base. */
    lea percpu(%rip), %rax
    lea exception_stack_top(%rip), %rcx
    mov %rcx, 0(%rax)             /* exception stack top */
    movq $0, 8(%rax)              /* nesting count */
    movq $0, 16(%rax)             /* syscall stack is outside this probe */
    movq $0, 24(%rax)
    movq $0, 32(%rax)
    movq $0, 40(%rax)
    mov %rax, %rdi
    call tarwin_x64_write_gs_base

    /* Construct every IDT entry at vector_stub_base + vector * 16. Selector
       8 is this harness's flat kernel code selector; type 0x8e is a present
       64-bit interrupt gate with IST zero. */
    lea idt(%rip), %rdi
    lea tarwin_x64_vector_stub_base(%rip), %rax
    xor %ecx, %ecx
1:
    mov %rcx, %rdx
    shl $4, %rdx
    add %rax, %rdx
    mov %dx, 0(%rdi)
    movw $8, 2(%rdi)
    movw $0, 4(%rdi)
    movb $0x8e, 5(%rdi)
    shr $16, %rdx
    mov %dx, 6(%rdi)
    shr $16, %rdx
    mov %edx, 8(%rdi)
    movl $0, 12(%rdi)
    add $16, %rdi
    inc %rcx
    cmp $256, %rcx
    jne 1b

    lea idtr(%rip), %rdi
    call tarwin_x64_lidt

    /* Distinctive values in every frame-owned integer register prove exact
       whole-register restoration across both nested entries. */
    LOAD_ARCH_STATE

    int3
first_int3_return:
    CHECK_ARCH_STATE fail

    cmpq $1, outer_dispatch_count(%rip)
    jne fail
    cmpq $1, inner_dispatch_count(%rip)
    jne fail
    cmpq $0, dispatch_bad(%rip)
    jne fail
    cmpq $0, percpu+8(%rip)       /* entry/exit nesting is balanced */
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

/* Composition-owned exception dispatch for this probe. It validates the
 * normalized frame shape and distinguishes the outer depth (nesting count 1)
 * from the deliberate nested depth (count 2). The nested INT3 is taken only
 * once, in the outer dispatcher.
 */
.balign 16
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    cmp $3, %rsi
    jne 9f
    cmpq $3, 168(%rdi)            /* frame vector */
    jne 9f
    cmpq $0, 160(%rdi)            /* normalized error word */
    jne 9f
    cmpq $0, 184(%rdi)            /* kernel entry, not user */
    jne 9f
    cmpq $8, 144(%rdi)            /* harness kernel CS */
    jne 9f

    mov 128(%rdi), %rax           /* interrupted RIP */
    mov %gs:8, %rdx               /* active exception nesting depth */
    cmp $1, %rdx
    je 1f
    cmp $2, %rdx
    je 2f
    jmp 9f

1:  lea first_int3_return(%rip), %rcx
    cmp %rcx, %rax
    jne 9f
    incq outer_dispatch_count(%rip)
    LOAD_ARCH_STATE
    int3
nested_int3_return:
    CHECK_ARCH_STATE 9f
    CLOBBERS_ARCH_STATE
    ret

2:  lea nested_int3_return(%rip), %rcx
    cmp %rcx, %rax
    jne 9f
    incq inner_dispatch_count(%rip)
    CLOBBERS_ARCH_STATE
    ret

9:  incq dispatch_bad(%rip)
    ret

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

/* The remaining composition-owned symbol referenced by Entry.S. */
.globl tarwin_kernel_thread_exit
/* No thread work is ever requested here. */
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail

.section .rodata,"a",@progbits
pass_string: .asciz "X64-EXCEPTION-VECTOR-NESTED\n"
fail_string: .asciz "X64-EXCEPTION-VECTOR-FAIL\n"

.balign 8
state_rax: .quad 0x1111111111111111
state_rbx: .quad 0x1122334455667788
state_rcx: .quad 0x2222222222222222
state_rdx: .quad 0x3333333333333333
state_rsi: .quad 0x4444444444444444
state_rdi: .quad 0x5555555555555555
state_rbp: .quad 0x2233445566778899
state_r8:  .quad 0x1818181818181818
state_r9:  .quad 0x2929292929292929
state_r10: .quad 0x3a3a3a3a3a3a3a3a
state_r11: .quad 0x4b4b4b4b4b4b4b4b
state_r12: .quad 0x33445566778899aa
state_r13: .quad 0x445566778899aabb
state_r14: .quad 0x5566778899aabbcc
state_r15: .quad 0x66778899aabbccdd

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

.balign 8
idtr:
    .word 4095
    .quad idt

outer_dispatch_count: .quad 0
inner_dispatch_count: .quad 0
dispatch_bad:         .quad 0

.balign 4096
idt:
    .zero 4096

.section .bss,"aw",@nobits
.balign 64
percpu:
    .zero 4096
.balign 64
    .zero 24576
exception_stack_top:
.balign 16
    .zero 16384
harness_stack_top:
