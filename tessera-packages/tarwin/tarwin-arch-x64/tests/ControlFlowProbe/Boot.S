/* Bare-metal execution probe for x64 CET indirect-branch tracking and
 * supervisor shadow stacks (Tarwin sections 5.1, 8.3 and 25.2).
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * establishes the boot-contract machine state and transfers to the real
 * Entry.S kernel entry. On a processor with both CET features the probe then:
 *
 *   1. installs the real vector entry and activates a supervisor shadow stack
 *      through the real tarwin_x64_activate_shadow_stack primitive;
 *   2. proves an indirect jump to a non-ENDBR target is #CP/ENDBR while an
 *      indirect jump to ENDBR64 enters;
 *   3. proves a forged ordinary-stack return address is #CP/NEAR-RET;
 *   4. proves Write=0/Dirty=1 shadow-stack pages refuse an ordinary store
 *      with a shadow-stack page fault, admit WRSS and stay readable.
 *
 * On a processor or emulator without CET shadow stacks and IBT the probe
 * prints X64-CONTROL-FLOW-ABSENT rather than claiming evidence.
 */

.equ SHADOW_BASE, 0x1000000
.equ SHADOW_A_TOP, 0x1001000
.equ SHADOW_B_TOP, 0x1002000
.equ CP_END_BRANCH, 3
.equ CP_NEAR_RET, 1
.equ PF_PRESENT_WRITE_SHADOW, 0x43

.macro STEP n
    movq $\n, step(%rip)
.endm

/* Announce the next trap's vector, error word and continuation. */
.macro EXPECT vector, error, resume
    movq $\vector, expected_vector(%rip)
    movq $\error, expected_error(%rip)
    lea \resume(%rip), %rax
    mov %rax, expected_resume(%rip)
.endm

.macro TRAPPED
    cmpq $-1, expected_vector(%rip)
    jne fail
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
    /* x87/SSE/AVX are the eager baseline the Entry.S XSAVE paths use. */
    mov $7, %eax
    xor %edx, %edx
    xor %ecx, %ecx
    xsetbv
    lea tbib(%rip), %rdi
    jmp tarwin_x64_kernel_entry

.balign 16
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    sub $8, %rsp                  /* ordinary ABI alignment for calls below */
    lea tbib(%rip), %rax
    cmp %rax, %rdi
    jne fail
    test %rbp, %rbp
    jne fail

    /* This probe is evidence only on a processor enumerating both mandatory
       x64 CET mechanisms. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb absent
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    bt $7, %ecx                   /* supervisor shadow stacks */
    jnc absent
    bt $20, %edx                  /* indirect-branch tracking */
    jnc absent

    /* Publish the pinned per-CPU block through kernel GS base. */
    lea percpu(%rip), %rax
    lea exception_stack_top(%rip), %rcx
    mov %rcx, 0(%rax)
    movq $0, 8(%rax)
    movq $0, 16(%rax)
    movq $0, 24(%rax)
    movq $0, 32(%rax)
    movq $0, 40(%rax)
    mov %rax, %rdi
    call tarwin_x64_write_gs_base

    /* Every vector enters Entry.S's fixed-stride thunk. */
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

    STEP 1
    /* Zero the two fixed physical pages before they become shadow memory. */
    mov $SHADOW_BASE, %rdi
    xor %eax, %eax
    mov $1024, %ecx
    rep stosq

    /* Replace the boot loader's coarse identity map: the first 16 MiB stay
       2 MiB leaves, while 16...18 MiB is walked to 4 KiB leaves so the two
       shadow-stack pages can carry Write=0/Dirty=1. Addresses are identity,
       so these linked virtual addresses are also the physical addresses. */
    lea cfi_l3(%rip), %rax
    or $7, %rax
    mov %rax, cfi_l4(%rip)
    lea cfi_l2(%rip), %rax
    or $7, %rax
    mov %rax, cfi_l3(%rip)
    lea cfi_l2(%rip), %rdi
    xor %ecx, %ecx
2:  mov %rcx, %rax
    shl $21, %rax
    or $0x83, %rax                /* present, writable, 2 MiB */
    mov %rax, (%rdi,%rcx,8)
    inc %rcx
    cmp $8, %rcx
    jne 2b
    lea high_pt(%rip), %rax
    or $7, %rax
    mov %rax, 64(%rdi)            /* index 8: 16 MiB */
    lea high_pt(%rip), %rdi
    xor %ecx, %ecx
    mov $SHADOW_BASE, %rax
    movabs $0x8000000000000003, %r8 /* present, writable, NX */
3:  mov %rax, %rdx
    or %r8, %rdx
    mov %rdx, (%rdi,%rcx,8)
    add $4096, %rax
    inc %rcx
    cmp $512, %rcx
    jne 3b
    movabs $0x8000000000000041, %r8 /* present, dirty, NX: shadow stack */
    mov $SHADOW_BASE, %rax
    add %r8, %rax
    mov %rax, 0(%rdi)
    mov $SHADOW_BASE + 4096, %rax
    add %r8, %rax
    mov %rax, 8(%rdi)
    lea cfi_l4(%rip), %rax
    mov %rax, %cr3

    STEP 2
    /* Activate the boot shadow stack. The kernel run state is shadow stack
       plus WRSS construction plus indirect-branch tracking. */
    mov $SHADOW_A_TOP - 8, %rdi
    mov $7, %rsi
    call tarwin_x64_activate_shadow_stack
    mov $1, %eax
    rdsspq %rax
    cmp $1, %rax
    je fail
    test $7, %rax
    jnz fail

    STEP 3
    EXPECT 21, CP_END_BRANCH, .Lresume_endbr
    lea no_pad(%rip), %rax
    jmp *%rax
.balign 16
.Lresume_endbr:
    TRAPPED
    lea landing(%rip), %rax
    jmp *%rax
.balign 16
landing:
    endbr64

    STEP 4
    EXPECT 21, CP_NEAR_RET, .Lresume_ret
    call return_target
.balign 16
.Lresume_ret:
    TRAPPED

    STEP 5
    EXPECT 14, PF_PRESENT_WRITE_SHADOW, .Lresume_store
    movabs $0x4141414141414141, %rax
    mov %rax, SHADOW_BASE
    jmp fail
.balign 16
.Lresume_store:
    TRAPPED
    mov SHADOW_BASE, %rax
    test %rax, %rax
    jnz fail
    mov $SHADOW_BASE, %rdi
    movabs $0x5ca1ab1e5ca1ab1e, %rsi
    call tarwin_x64_wrss
    mov SHADOW_BASE, %rax
    movabs $0x5ca1ab1e5ca1ab1e, %rcx
    cmp %rcx, %rax
    jne fail

    lea pass_string(%rip), %rsi
    call write_serial
    mov $0x10, %eax
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

.balign 16
no_pad:
    jmp fail
.balign 16
return_target:
    lea forged(%rip), %rax
    mov %rax, (%rsp)              /* ordinary stack forged; shadow word is not */
    ret
.balign 16
forged:
    jmp fail

/* Composition-owned exception dispatch. Entry.S normalizes the frame; this
   probe admits only the one announced #CP or #PF and resumes at the announced
   continuation. Anything else is terminal evidence of failure. */
.balign 16
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    cmpq %rsi, expected_vector(%rip)
    jne 9f
    cmpq $0, 184(%rdi)            /* kernel entry, not user */
    jne 9f
    mov 160(%rdi), %rax           /* normalized error word */
    cmpq %rax, expected_error(%rip)
    jne 9f
    mov expected_resume(%rip), %rax
    test %rax, %rax
    je 9f
    mov %rax, 128(%rdi)           /* interrupted RIP */
    movq $-1, expected_vector(%rip)
    movq $0, expected_error(%rip)
    movq $0, expected_resume(%rip)
    ret
9:  incq dispatch_bad(%rip)
    ret

absent:
    lea absent_string(%rip), %rsi
    call write_serial
    mov $0x10, %eax               /* pass-shaped exit; output says NOT RUN */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail:
    lea fail_string(%rip), %rsi
    call write_serial
    mov step(%rip), %rdi
    call write_hex
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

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

write_hex:
    mov $60, %ecx
1:  mov %rdi, %rax
    shr %cl, %rax
    and $15, %eax
    add $'0', %eax
    cmp $'9', %eax
    jbe 2f
    add $'a' - '0' - 10, %eax
2:  mov %al, digit(%rip)
    mov $0x3fd, %dx
3:  in (%dx), %al
    test $0x20, %al
    jz 3b
    mov digit(%rip), %al
    mov $0x3f8, %dx
    out %al, (%dx)
    sub $4, %ecx
    jge 1b
    mov $0x3fd, %dx
4:  in (%dx), %al
    test $0x20, %al
    jz 4b
    mov $'\n', %al
    mov $0x3f8, %dx
    out %al, (%dx)
    ret

.globl tarwin_kernel_thread_exit
/* No thread work is ever requested here. */
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail

.section .rodata,"a",@progbits
pass_string: .asciz "X64-CONTROL-FLOW-INTEGRITY\n"
absent_string: .asciz "X64-CONTROL-FLOW-ABSENT\n"
fail_string: .asciz "X64-CONTROL-FLOW-FAIL step "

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
    .quad 0x0000000000000083
    .quad 0x0000000000200083
    .quad 0x0000000000400083
    .quad 0x0000000000600083
    .quad 0x0000000000800083
    .quad 0x0000000000a00083
    .quad 0x0000000000c00083
    .quad 0x0000000000e00083
    .quad 0x0000000001000083
    .zero 4096 - 8 * 9

.balign 4096
tbib:
    .byte 0x54, 0x42, 0x49, 0x42
    .zero 4092

.balign 8
idtr:
    .word 4095
    .quad idt

expected_vector: .quad -1
expected_error: .quad 0
expected_resume: .quad 0
step: .quad 0
dispatch_bad: .quad 0
digit: .byte 0

.balign 4096
idt:
    .zero 4096

.section .bss,"aw",@nobits
.balign 4096
cfi_l4: .zero 4096
cfi_l3: .zero 4096
cfi_l2: .zero 4096
high_pt: .zero 4096
.balign 64
percpu: .zero 4096
.balign 64
    .zero 24576
exception_stack_top:
.balign 16
    .zero 16384
harness_stack_top:
