/* Bare-metal execution probe for the section 25.8 user-to-kernel mitigations
 * of the x64 exception-entry object.
 *
 * The harness establishes long mode, a GDT with user segments and a TSS, a
 * per-CPU block and an IDT targeting Entry.S's vector thunks, then runs a
 * ring-3 program. For every form of the entry speculation word the program
 * publishes the word, loads every integer register and executes INT3. The
 * dispatcher checks that the entry came from user mode on the exact
 * exception-stack frame, and, where the CPU has IA32_SPEC_CTRL, that the
 * register holds what the entry or the previous return must have written.
 * Back in ring 3 every register must be intact. The measured entry, the
 * mitigation sequences and the return are the real Entry.S instructions.
 *
 * Harness liberties: the whole identity map is user-accessible so that the
 * ring-3 program can publish the next word without a kernel entry (an entry
 * would itself rewrite the register under test), and SMEP/SMAP are off.
 */

.equ USER_CS, 0x23
.equ USER_SS, 0x1b
.equ FRAME_BYTES, 1408 + 64        /* TARWIN_X64_FRAME_ALLOC + 64 */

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

/* The composition-owned bootstrap entry. */
.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    sub $8, %rsp

    /* IA32_SPEC_CTRL and IA32_PRED_CMD exist with CPUID.(7,0).EDX bit 26. */
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    shr $26, %edx
    and $1, %edx
    je 1f
    /* An emulator may enumerate the register without keeping it: it counts
       only if it holds a value. */
    mov $0x48, %ecx
    mov $1, %eax
    xor %edx, %edx
    wrmsr
    rdmsr
    mov %rax, %rbx
    xor %eax, %eax
    xor %edx, %edx
    wrmsr
    cmp $1, %rbx
    jne 1f
    movq $1, has_spec_ctrl(%rip)
1:
    lea percpu(%rip), %rax
    lea exception_stack_top(%rip), %rcx
    mov %rcx, 0(%rax)
    movq $0, 8(%rax)
    movq $0, 16(%rax)
    movq $0, 24(%rax)
    movq $USER_SS, 32(%rax)
    movq $USER_CS, 40(%rax)
    movq $0, 48(%rax)
    mov %rax, %rdi
    call tarwin_x64_write_gs_base

    /* TSS descriptor at selector 0x28, RSP0 for the ring-3 to ring-0 switch. */
    lea tss(%rip), %rax
    lea ring0_stack_top(%rip), %rcx
    mov %rcx, 4(%rax)
    lea gdt_tss(%rip), %rdi
    mov %ax, 2(%rdi)
    shr $16, %rax
    mov %al, 4(%rdi)
    mov %ah, 7(%rdi)
    shr $16, %rax
    mov %eax, 8(%rdi)
    lgdt gdtr64(%rip)
    mov $0x28, %ax
    ltr %ax

    /* Every gate is a DPL-3 interrupt gate so ring 3 may raise INT3, INT
       0x80 (finished) and INT 0x81 (register mismatch). */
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
    movb $0xee, 5(%rdi)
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

    /* Enter ring 3. SWAPGS leaves the per-CPU base in IA32_KERNEL_GS_BASE,
       where Entry.S's own SWAPGS finds it. */
    pushq $USER_SS
    lea user_stack_top(%rip), %rax
    push %rax
    pushq $2
    pushq $USER_CS
    lea user_program(%rip), %rax
    push %rax
    swapgs
    iretq

/* Ring 3. r15 walks the case table; it is reloaded from memory after every
 * entry because the register check owns every register.
 */
.balign 16
user_program:
    movq $0, case_index(%rip)
1:  mov case_index(%rip), %rax
    lea cases(%rip), %rcx
    mov (%rcx,%rax,8), %rdx
    /* Cases that write the speculation MSRs run only where they exist. */
    test $12, %dl
    je 2f
    cmpq $0, has_spec_ctrl(%rip)
    je 3f
2:  mov %rdx, percpu+48(%rip)
    LOAD_ARCH_STATE
    int3
    CHECK_ARCH_STATE 9f
    incq entered(%rip)
3:  incq case_index(%rip)
    cmpq $CASE_COUNT, case_index(%rip)
    jne 1b
    int $0x80
9:  int $0x81

fail:
    lea fail_string(%rip), %rsi
    call write_serial
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

.balign 16
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    cmp $0x80, %rsi
    je finished
    cmp $3, %rsi
    jne fail
    cmpq $1, 184(%rdi)            /* entry from user mode */
    jne fail
    cmpq $USER_CS, 144(%rdi)
    jne fail
    cmpq $1, %gs:8                /* first-level entry */
    jne fail
    /* The frame is the exact first frame of the exception stack: the
       mitigation sequences left the stack pointer where they found it. */
    lea exception_stack_top - FRAME_BYTES(%rip), %rax
    and $-64, %rax
    cmp %rax, %rdi
    jne fail
    lea 8(%rsp), %rax             /* our caller's stack pointer */
    cmp %rax, %rdi
    jne fail
    incq dispatched(%rip)

    cmpq $0, has_spec_ctrl(%rip)
    je 1f
    mov $0x48, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    mov case_index(%rip), %rcx
    lea expected_control(%rip), %rdx
    cmp (%rdx,%rcx,8), %rax
    jne fail
1:  CLOBBERS_ARCH_STATE
    ret

finished:
    mov entered(%rip), %rax
    cmp dispatched(%rip), %rax
    jne fail
    cmp $CASE_COUNT, %rax
    je 1f
    /* Without the MSRs exactly the cases that need none must have run. */
    cmpq $0, has_spec_ctrl(%rip)
    jne fail
    cmp $PLAIN_CASE_COUNT, %rax
    jne fail
1:  cmpq $1, %gs:8
    jne fail
    lea pass_string(%rip), %rsi
    call write_serial
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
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

/* The remaining composition-owned symbol referenced by Entry.S. */
.globl tarwin_kernel_thread_exit
tarwin_kernel_thread_exit:
    jmp fail

.section .rodata,"a",@progbits
pass_string: .asciz "X64-SPECULATION-ENTRY-EXACT\n"
fail_string: .asciz "X64-SPECULATION-ENTRY-FAIL\n"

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


/* Entry speculation words (X64EntrySpeculationControl) and the value
 * IA32_SPEC_CTRL must hold when the dispatcher runs under each. Bit 3 words
 * carry the kernel's value in bits 47:32 and the user's in bits 63:48: the
 * entry writes the kernel's, the return writes the user's, and a following
 * word without bit 3 writes neither, so it observes what the return wrote.
 */
.balign 8
cases:
    .quad 0                               /* nothing */
    .quad 1                               /* short branch-history sequence */
    .quad 16                              /* long branch-history sequence */
    .quad 2                               /* return stack filling */
    .quad 1 | 2
    .quad 16 | 2
    .quad 8 | (1 << 32)                   /* IBRS: kernel 1, user 0 */
    .quad 0                               /* sees the user's 0 */
    .quad 8 | (1 << 48)                   /* IBRS: kernel 0, user 1 */
    .quad 2                               /* sees the user's 1 */
    .quad 8 | (1 << 32) | 16 | 2          /* every form but the barrier */
    .quad 4 | (1 << 24)                   /* IBPB at entry */
    .quad 4 | (1 << 24) | 8 | (1 << 32) | 16 | 2
    .quad 1                               /* sees the user's 0 */
.equ CASE_COUNT, (. - cases) / 8
.equ PLAIN_CASE_COUNT, 9              /* words with neither bit 2 nor bit 3 */
expected_control:
    .quad 0, 0, 0, 0, 0, 0
    .quad 1, 0, 0, 1, 1, 0, 1, 0

.balign 8
gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: kernel code */
    .quad 0x00cf93000000ffff      /* 0x10: kernel data */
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
    /* Identity-map the first 16 MiB with 2 MiB user-accessible pages. */
    .quad 0x0000000000000087
    .quad 0x0000000000200087
    .quad 0x0000000000400087
    .quad 0x0000000000600087
    .quad 0x0000000000800087
    .quad 0x0000000000a00087
    .quad 0x0000000000c00087
    .quad 0x0000000000e00087
    .zero 4096 - 8 * 8

.balign 4096
tbib:
    .byte 0x54, 0x42, 0x49, 0x42  /* "TBIB" */
    .zero 4092

.balign 8
gdt64:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: kernel code */
    .quad 0x00cf93000000ffff      /* 0x10: kernel data */
    .quad 0x00cff3000000ffff      /* 0x18: user data */
    .quad 0x00affb000000ffff      /* 0x20: user code */
gdt_tss:
    .quad 0x0000890000000067      /* 0x28: TSS, base filled at run time */
    .quad 0
gdtr64:
    .word . - gdt64 - 1
    .quad gdt64
.balign 8
idtr:
    .word 4095
    .quad idt
tss:
    .zero 104

has_spec_ctrl: .quad 0
case_index:    .quad 0
entered:       .quad 0
dispatched:    .quad 0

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
    .zero 16384
ring0_stack_top:
    .zero 16384
user_stack_top:
