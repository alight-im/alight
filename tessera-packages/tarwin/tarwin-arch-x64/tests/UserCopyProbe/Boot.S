/* Bare-metal execution probe for Tarwin's real x64 bulk user-copy loops.
 *
 * QEMU enters through PVH and this harness establishes long mode. The probe
 * validates exact byte order, user-side alignment shapes, zero-length behavior,
 * overflow refusal and the AC-clear completion invariant. Fault redirection
 * through user page-table entries belongs to the exception-dispatcher probes,
 * not to this positive-copy execution test.
 */

.macro CHECK_SUCCESS_AND_AC_CLEAR
    mov %eax, %r10d
    pushfq
    pop %rax
    test $0x40000, %rax             /* EFLAGS.AC */
    jne fail_copy
    cmp $1, %r10d
    jne fail_copy
.endm

.macro TEST_COPYIN dstoff, srcoff, count
    call reset_dest
    lea copy_dest+\dstoff(%rip), %rdi
    lea source_pattern+\srcoff(%rip), %rsi
    mov $\count, %rdx
    call tarwin_x64_copyin
    CHECK_SUCCESS_AND_AC_CLEAR
    lea copy_dest+\dstoff(%rip), %rdi
    lea source_pattern+\srcoff(%rip), %rsi
    mov $\count, %rdx
    call verify_copy
    cmp $1, %rax
    jne fail_copy
.endm

.macro TEST_COPYOUT dstoff, srcoff, count
    call reset_dest
    lea copy_dest+\dstoff(%rip), %rdi
    lea source_pattern+\srcoff(%rip), %rsi
    mov $\count, %rdx
    call tarwin_x64_copyout
    CHECK_SUCCESS_AND_AC_CLEAR
    lea copy_dest+\dstoff(%rip), %rdi
    lea source_pattern+\srcoff(%rip), %rsi
    mov $\count, %rdx
    call verify_copy
    cmp $1, %rax
    jne fail_copy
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
    orl $0x200620, %eax           /* PAE, OSFXSR, OSXMMEXCPT and SMAP */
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
    lea boot_stack_top(%rip), %rsp
    xor %ebp, %ebp

    /* copyin: aligned user head, qword chunks and tails. */
    TEST_COPYIN 0, 0, 1
    TEST_COPYIN 0, 0, 7
    TEST_COPYIN 0, 0, 8
    TEST_COPYIN 0, 0, 15
    TEST_COPYIN 0, 0, 64
    TEST_COPYIN 1, 1, 9
    TEST_COPYIN 3, 3, 31

    /* Incompatible relative alignment is ordinary unaligned x64 kernel-side
       access; only the user side's alignment controls the head shape. */
    TEST_COPYIN 0, 1, 17
    TEST_COPYIN 2, 5, 33

    /* copyout exercises the same shapes in the store-to-user direction. */
    TEST_COPYOUT 0, 0, 1
    TEST_COPYOUT 0, 0, 7
    TEST_COPYOUT 0, 0, 8
    TEST_COPYOUT 0, 0, 15
    TEST_COPYOUT 0, 0, 64
    TEST_COPYOUT 1, 1, 9
    TEST_COPYOUT 0, 1, 17
    TEST_COPYOUT 2, 5, 33

    /* A zero-length copy performs no access and succeeds even with null
       arguments; nonzero null and overflowing spans fail closed. */
    xor %edi, %edi
    xor %esi, %esi
    xor %edx, %edx
    call tarwin_x64_copyin
    cmp $1, %rax
    jne fail_copy
    xor %edi, %edi
    xor %esi, %esi
    xor %edx, %edx
    call tarwin_x64_copyout
    cmp $1, %rax
    jne fail_copy

    xor %edi, %edi
    lea source_pattern(%rip), %rsi
    mov $1, %rdx
    call tarwin_x64_copyin
    test %rax, %rax
    jne fail_copy
    lea copy_dest(%rip), %rdi
    xor %esi, %esi
    mov $1, %rdx
    call tarwin_x64_copyin
    test %rax, %rax
    jne fail_copy

    mov $-8, %rdi
    lea source_pattern(%rip), %rsi
    mov $16, %rdx
    call tarwin_x64_copyin
    test %rax, %rax
    jne fail_copy
    mov $-8, %rdi
    lea source_pattern(%rip), %rsi
    mov $16, %rdx
    call tarwin_x64_copyout
    test %rax, %rax
    jne fail_copy

    /* load8/store8 complete through the same AC bracket and exact result
       contract as the bulk loops. */
    lea source_pattern(%rip), %rdi
    lea word_result(%rip), %rsi
    call tarwin_x64_user_load8
    CHECK_SUCCESS_AND_AC_CLEAR
    mov source_pattern(%rip), %rax
    cmp %rax, word_result(%rip)
    jne fail_copy
    lea word_result(%rip), %rdi
    mov source_pattern+8(%rip), %rsi
    call tarwin_x64_user_store8
    CHECK_SUCCESS_AND_AC_CLEAR
    mov source_pattern+8(%rip), %rax
    cmp %rax, word_result(%rip)
    jne fail_copy

    lea pass_string(%rip), %rsi
    call write_serial
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail_copy:
    lea fail_string(%rip), %rsi
    call write_serial
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* Fill all 96 destination bytes with a guard value. */
.balign 16
reset_dest:
    lea copy_dest(%rip), %rdi
    mov $0xaa, %al
    mov $96, %ecx
1:  mov %al, (%rdi)
    inc %rdi
    dec %ecx
    jne 1b
    ret

/* rdi destination, rsi source, rdx count. Returns eax=1 when exactly those
 * bytes match and the byte after a short copy still has the destination guard.
 */
.balign 16
verify_copy:
    xor %ecx, %ecx
1:  cmp %rdx, %rcx
    jae 2f
    mov (%rdi,%rcx), %al
    cmp (%rsi,%rcx), %al
    jne 9f
    inc %rcx
    jmp 1b
2:  cmp $96, %rdx
    jae 3f
    cmpb $0xaa, (%rdi,%rdx)
    jne 9f
3:  mov $1, %eax
    ret
9:  xor %eax, %eax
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

/* Composition symbols referenced by Entry.S but unreachable in this probe. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    jmp fail_copy
.globl tarwin_kernel_thread_exit
/* No thread work is ever requested here. */
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail_copy
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    jmp fail_copy

.section .rodata,"a",@progbits
pass_string: .asciz "X64-USER-COPY-SHAPES\n"
fail_string: .asciz "X64-USER-COPY-FAILED\n"

.balign 16
source_pattern:
    .quad 0x0706050403020100, 0x0f0e0d0c0b0a0908
    .quad 0x1716151413121110, 0x1f1e1d1c1b1a1918
    .quad 0x2726252423222120, 0x2f2e2d2c2b2a2928
    .quad 0x3736353433323130, 0x3f3e3d3c3b3a3938
    .quad 0x4746454443424140, 0x4f4e4d4c4b4a4948
    .quad 0x5756555453525150, 0x5f5e5d5c5b5a5958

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

.section .bss,"aw",@nobits
.balign 8
word_result: .zero 8
.balign 16
copy_dest: .zero 96
.balign 16
    .zero 16384
boot_stack_top:
