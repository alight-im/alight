/* Bare-metal execution probe for Tarwin's real x64 bulk user-copy loops.
 *
 * QEMU enters through PVH and this harness establishes long mode. The probe
 * validates exact byte order, user-side alignment shapes, zero-length behavior,
 * overflow refusal and the AC-clear completion invariant. It then maps one
 * user page through user-permission leaf entries, proves successful copies
 * through SMAP's AC bracket, and faults every exported user-access label of
 * load8, store8, copyin and copyout. The real vector entry must capture each
 * kernel-mode page fault and the probe dispatcher must redirect exactly that
 * access RIP to its published fixup, so the copy primitive returns failure
 * with AC clear instead of panicking or looping in the faulting access.
 */

.equ USER_BASE, 0x0000001000000000

.equ FRAME_RIP, 128
.equ FRAME_ERROR, 160
.equ FRAME_VECTOR, 168
.equ FRAME_CR2, 176
.equ FRAME_FROM_USER, 184

.equ FAULT_LOAD8_ACCESS, 0
.equ FAULT_LOAD8_FIXUP, 8
.equ FAULT_STORE8_ACCESS, 16
.equ FAULT_STORE8_FIXUP, 24
.equ FAULT_COPYIN_HEAD_ACCESS, 32
.equ FAULT_COPYIN_CHUNK_ACCESS, 40
.equ FAULT_COPYIN_TAIL_ACCESS, 48
.equ FAULT_COPYIN_FIXUP, 56
.equ FAULT_COPYOUT_HEAD_ACCESS, 64
.equ FAULT_COPYOUT_CHUNK_ACCESS, 72
.equ FAULT_COPYOUT_TAIL_ACCESS, 80
.equ FAULT_COPYOUT_FIXUP, 88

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

.macro CHECK_FAILURE_AND_AC_CLEAR
    mov %eax, %r10d
    pushfq
    pop %rax
    test $0x40000, %rax             /* EFLAGS.AC */
    jne fail_copy
    test %r10d, %r10d
    jne fail_copy
.endm

/* rdi and rsi are byte offsets in the published fault table, rdx the exact
 * faulting user address and ecx nonzero for a write access. */
.macro PREPARE_FAULT accessoff, fixupoff, faultva, writeaccess
    mov $\accessoff, %rdi
    mov $\fixupoff, %rsi
    movabs $(\faultva), %rdx
    mov $\writeaccess, %ecx
    call prepare_fault
.endm

.macro TEST_COPYIN_FAULT accessoff, sourceva, faultva, count
    PREPARE_FAULT \accessoff, FAULT_COPYIN_FIXUP, \faultva, 0
    call reset_dest
    lea copy_dest(%rip), %rdi
    movabs $(\sourceva), %rsi
    mov $\count, %rdx
    call tarwin_x64_copyin
    CHECK_FAILURE_AND_AC_CLEAR
.endm

.macro TEST_COPYOUT_FAULT accessoff, destva, faultva, count
    PREPARE_FAULT \accessoff, FAULT_COPYOUT_FIXUP, \faultva, 1
    lea source_pattern(%rip), %rsi
    movabs $(\destva), %rdi
    mov $\count, %rdx
    call tarwin_x64_copyout
    CHECK_FAILURE_AND_AC_CLEAR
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
    orl $0x240620, %eax           /* PAE, OSFXSR, OSXMMEXCPT, OSXSAVE and SMAP */
    movl %eax, %cr4
    xorl %ecx, %ecx               /* XCR0: x87, SSE and AVX state */
    movl $7, %eax
    xorl %edx, %edx
    xsetbv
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

    /* Publish the per-CPU control block the real vector entry requires. The
       probe faults in kernel mode, so no TSS or ring transition is involved;
       the first-level entry moves directly to this exception stack. */
    lea percpu(%rip), %rax
    lea exception_stack_top(%rip), %rcx
    mov %rcx, 0(%rax)
    lea boot_stack_top(%rip), %rcx
    mov %rcx, 16(%rax)
    mov %rcx, 64(%rax)
    mov %rax, %rdx
    shr $32, %rdx
    mov $0xc0000101, %ecx           /* IA32_GS_BASE */
    wrmsr

    /* Every IDT entry names Entry.S's fixed-stride vector thunk. Type 0x8e
       is a present 64-bit interrupt gate with IST zero. */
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
    lea idtr(%rip), %rax
    lidt (%rax)

    /* Materialize the exact access/fixup boundary once, through the same
       assembly publisher the production dispatcher consumes. */
    lea fault_table(%rip), %rdi
    call tarwin_x64_populate_user_copy_faults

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

    /* The high user mapping has one valid page and one unmapped page behind
       it. First prove SMAP itself: with AC clear, a supervisor load of the
       valid user page must fault as a present-page protection violation and
       be skipped by this harness. Without that proof the successful copies
       below would not distinguish user-permission execution from merely
       running with SMAP accidentally off. */
    lea smap_probe_access(%rip), %rax
    mov %rax, expected_access(%rip)
    lea smap_probe_resume(%rip), %rax
    mov %rax, expected_fixup(%rip)
    movabs $USER_BASE, %rax
    mov %rax, expected_cr2(%rip)
    movq $0, expected_write(%rip)
    movq $1, expected_present(%rip)
    movabs $USER_BASE, %rdi
    mov $0x1122, %eax
smap_probe_access:
    mov (%rdi), %al
smap_probe_resume:
    cmp $0x1122, %eax
    jne fail_copy

    /* Successful copies through the first page prove these are genuine
       user-permission accesses under SMAP, not supervisor memory that merely
       exercises the loop shapes. */
    mov source_pattern(%rip), %rax
    mov %rax, user_backing(%rip)
    mov source_pattern+8(%rip), %rax
    mov %rax, user_backing+8(%rip)
    call reset_dest
    lea copy_dest(%rip), %rdi
    movabs $USER_BASE, %rsi
    mov $16, %rdx
    call tarwin_x64_copyin
    CHECK_SUCCESS_AND_AC_CLEAR
    lea copy_dest(%rip), %rdi
    lea source_pattern(%rip), %rsi
    mov $16, %rdx
    call verify_copy
    cmp $1, %rax
    jne fail_copy

    movabs $USER_BASE, %rdi
    lea source_pattern+16(%rip), %rsi
    mov $16, %rdx
    call tarwin_x64_copyout
    CHECK_SUCCESS_AND_AC_CLEAR
    mov source_pattern+16(%rip), %rax
    cmp %rax, user_backing(%rip)
    jne fail_copy
    mov source_pattern+24(%rip), %rax
    cmp %rax, user_backing+8(%rip)
    jne fail_copy

    /* Every exported faulting access is exact evidence. The head cases use
       an unaligned unmapped user address; the chunk and tail cases cross from
       the valid first page into the unmapped second page so their shape is
       selected before the fault. */
    PREPARE_FAULT FAULT_LOAD8_ACCESS, FAULT_LOAD8_FIXUP, USER_BASE + 0x1000, 0
    movabs $USER_BASE + 0x1000, %rdi
    lea word_result(%rip), %rsi
    call tarwin_x64_user_load8
    CHECK_FAILURE_AND_AC_CLEAR

    PREPARE_FAULT FAULT_STORE8_ACCESS, FAULT_STORE8_FIXUP, USER_BASE + 0x1000, 1
    movabs $USER_BASE + 0x1000, %rdi
    mov $0x1122334455667788, %rsi
    call tarwin_x64_user_store8
    CHECK_FAILURE_AND_AC_CLEAR

    TEST_COPYIN_FAULT FAULT_COPYIN_HEAD_ACCESS, USER_BASE + 0x1001, USER_BASE + 0x1001, 9
    TEST_COPYIN_FAULT FAULT_COPYIN_CHUNK_ACCESS, USER_BASE, USER_BASE + 0x1000, 4104
    TEST_COPYIN_FAULT FAULT_COPYIN_TAIL_ACCESS, USER_BASE, USER_BASE + 0x1000, 4097
    TEST_COPYOUT_FAULT FAULT_COPYOUT_HEAD_ACCESS, USER_BASE + 0x1001, USER_BASE + 0x1001, 9
    TEST_COPYOUT_FAULT FAULT_COPYOUT_CHUNK_ACCESS, USER_BASE, USER_BASE + 0x1000, 4104
    TEST_COPYOUT_FAULT FAULT_COPYOUT_TAIL_ACCESS, USER_BASE, USER_BASE + 0x1000, 4097

    cmpq $9, faults_corrected(%rip)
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

/* Record the exact evidence the next page fault must carry. rdi and rsi are
 * byte offsets into the published table, rdx the user fault address and ecx
 * nonzero for a write access. */
.balign 16
prepare_fault:
    lea fault_table(%rip), %rax
    mov (%rax,%rdi), %r8
    mov %r8, expected_access(%rip)
    mov (%rax,%rsi), %r8
    mov %r8, expected_fixup(%rip)
    mov %rdx, expected_cr2(%rip)
    mov %rcx, expected_write(%rip)
    movq $0, expected_present(%rip)
    ret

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
    /* rdi is the complete architectural frame. Only the prepared exact
       kernel user-copy fault may be recovered; anything else is evidence of
       an integration failure, so the probe stops rather than re-entering the
       faulting access forever. */
    cmpq $14, FRAME_VECTOR(%rdi)     /* vector: page fault */
    jne dispatch_bad
    cmpq $0, FRAME_FROM_USER(%rdi)   /* kernel-mode copy access */
    jne dispatch_bad
    mov expected_access(%rip), %rax
    cmp %rax, FRAME_RIP(%rdi)        /* faulting RIP */
    jne dispatch_bad
    mov expected_cr2(%rip), %rax
    cmp %rax, FRAME_CR2(%rdi)        /* faulting user linear address */
    jne dispatch_bad
    mov FRAME_ERROR(%rdi), %rax      /* architectural page-fault error */
    mov %rax, %rcx
    and $1, %rcx
    cmp expected_present(%rip), %rcx
    jne dispatch_bad                 /* exact not-present/protection evidence */
    mov %rax, %rcx
    shr $1, %rcx
    and $1, %rcx
    cmp expected_write(%rip), %rcx
    jne dispatch_bad
    mov expected_fixup(%rip), %rax
    mov %rax, FRAME_RIP(%rdi)
    incq faults_corrected(%rip)
    ret

dispatch_bad:
    lea dispatch_fail_string(%rip), %rsi
    call write_serial
    mov $0x11, %eax
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

.section .rodata,"a",@progbits
pass_string: .asciz "X64-USER-COPY-SHAPES\n"
fail_string: .asciz "X64-USER-COPY-FAILED\n"
dispatch_fail_string: .asciz "X64-USER-COPY-FAULT-DISPATCH-FAILED\n"

.balign 16
idtr:
    .word 4095
    .quad idt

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
    .zero 63 * 8
    .quad user_l2 + 7                 /* 64 GiB: USER_BASE's leaf-3 entry */
    .zero 447 * 8
.balign 4096
user_l2:
    .quad user_l1 + 7
    .zero 4096 - 8
.balign 4096
user_l1:
    .quad user_backing + 7            /* one user-writable page */
    .zero 4096 - 8                    /* the next user page stays unmapped */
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
expected_access: .zero 8
expected_fixup: .zero 8
expected_cr2: .zero 8
expected_write: .zero 8
expected_present: .zero 8
faults_corrected: .zero 8
.balign 16
fault_table: .zero 96
.balign 16
copy_dest: .zero 96
.balign 4096
user_backing: .zero 4096
.balign 16
idt: .zero 4096
.balign 64
percpu: .zero 128
.balign 64
    .zero 8192
exception_stack_top:
.balign 16
    .zero 16384
boot_stack_top:
