/* Bare-metal execution probe for x64 Protection Keys for Supervisor (PKS).
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * supplies only composition-owned machine state: flat segmentation, long-mode
 * translation with one key-3 supervisor leaf, the per-CPU exception-entry
 * control block and the architectural vector table. The measured instruction
 * paths are Entry.S's real vector entry and frame return around data accesses
 * controlled by IA32_PKRS. The probe proves the key field in the leaf, exact
 * write-disable and access-disable faults, and the gated-writer opening shape
 * that clears only the target key while preserving every other key's policy.
 */

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

.equ FRAME_RIP, 128
.equ FRAME_ERROR, 160
.equ FRAME_FROM_USER, 184

.equ KEYED_BASE, 0x1000000
.equ KEYED_KEY, 3
.equ IA32_PKRS, 0x6e1
.equ CR4_PKS, 0x1000000
.equ PF_PRESENT_READ_KEY, 0x21
.equ PF_PRESENT_WRITE_KEY, 0x23
.equ BASE_VALUE, 0x514b535942415345
.equ OPEN_VALUE, 0x4f50454e45444544
.equ PKRS_KEY3_WRITE_DISABLE, 1 << (KEYED_KEY * 2 + 1)
.equ PKRS_KEY3_BOTH_DISABLE, 3 << (KEYED_KEY * 2)
.equ PKRS_KEY15_ACCESS_DISABLE, 1 << 30
.equ PKRS_MIXED_CLOSED, PKRS_KEY15_ACCESS_DISABLE | PKRS_KEY3_WRITE_DISABLE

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
    orl $0x80010023, %eax         /* PE, MP, NE, WP and PG */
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

    /* PKS is CPUID.(EAX=7,ECX=0):ECX[31]. A simulator without it supplies
       bounded non-evidence rather than executing architectural MSRs or CR4
       state that do not exist. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb absent
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    bt $31, %ecx
    jnc absent

    STEP 1
    /* Zero the fixed physical page while the coarse boot map still treats it
       as ordinary writable memory. */
    mov $KEYED_BASE, %rdi
    xor %eax, %eax
    mov $512, %ecx
    rep stosq

    /* Replace the boot map. The first 16 MiB stay 2 MiB supervisor leaves;
       16...18 MiB is walked in 4 KiB leaves. Every leaf in that high range is
       NX ordinary supervisor memory except the first page, whose key field is
       three. Addresses are identity in this harness. */
    lea cfi_l3(%rip), %rax
    or $7, %rax
    mov %rax, cfi_l4(%rip)
    lea cfi_l2(%rip), %rax
    or $7, %rax
    mov %rax, cfi_l3(%rip)
    lea cfi_l2(%rip), %rdi
    xor %ecx, %ecx
1:  mov %rcx, %rax
    shl $21, %rax
    or $0x83, %rax                /* present, writable, 2 MiB */
    mov %rax, (%rdi,%rcx,8)
    inc %rcx
    cmp $8, %rcx
    jne 1b
    lea high_pt(%rip), %rax
    or $7, %rax
    mov %rax, 64(%rdi)            /* index 8: 16 MiB */
    lea high_pt(%rip), %rdi
    xor %ecx, %ecx
    mov $KEYED_BASE, %rax
    movabs $0x8000000000000003, %r8 /* present, writable, NX */
2:  mov %rax, %rdx
    or %r8, %rdx
    mov %rdx, (%rdi,%rcx,8)
    add $4096, %rax
    inc %rcx
    cmp $512, %rcx
    jne 2b
    movabs $0x9800000000000003, %r8 /* NX, key 3, present and writable */
    mov $KEYED_BASE, %rax
    add %r8, %rax
    mov %rax, 0(%rdi)
    lea cfi_l4(%rip), %rax
    mov %rax, %cr3

    STEP 2
    /* Publish the pinned per-CPU block as kernel GS base and install every
       architectural vector at Entry.S's fixed-stride thunk. */
    lea percpu(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0xc0000101, %ecx           /* IA32_GS_BASE */
    wrmsr
    lea idt(%rip), %rdi
    lea tarwin_x64_vector_stub_base(%rip), %rax
    xor %ecx, %ecx
1:  mov %rcx, %rdx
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

    STEP 3
    /* CR4.PKS is machine state the composition owns. IA32_PKRS starts open;
       the keyed page then behaves exactly as ordinary writable memory. */
    mov %cr4, %rax
    or $CR4_PKS, %eax
    mov %rax, %cr4
    mov %cr4, %rax
    test $CR4_PKS, %eax
    jz fail
    xor %edi, %edi
    call write_pkrs
    call read_pkrs
    test %rax, %rax
    jnz fail
    mov $KEYED_BASE, %r12
    movabs $BASE_VALUE, %rax
    mov %rax, (%r12)
    cmp %rax, (%r12)
    jne fail

    STEP 4
    /* Key 3 write-disabled: reads still succeed, while a write is a present
       protection-key page fault and leaves the memory untouched. */
    mov $PKRS_KEY3_WRITE_DISABLE, %edi
    call write_pkrs
    call read_pkrs
    cmp $PKRS_KEY3_WRITE_DISABLE, %rax
    jne fail
    movabs $BASE_VALUE, %rax
    cmp %rax, (%r12)
    jne fail
    EXPECT 14, PF_PRESENT_WRITE_KEY, .Lresume_write_disabled
    movabs $0x4141414141414141, %rax
    mov %rax, (%r12)
    jmp fail
.balign 16
.Lresume_write_disabled:
    TRAPPED
    movabs $BASE_VALUE, %rax
    cmp %rax, (%r12)
    jne fail

    STEP 5
    /* Access-disable suppresses reads as well as writes. The two faults have
       the same protection-key bit and differ only in the page-fault write bit. */
    mov $PKRS_KEY3_BOTH_DISABLE, %edi
    call write_pkrs
    EXPECT 14, PF_PRESENT_READ_KEY, .Lresume_access_read
    mov (%r12), %rax
    jmp fail
.balign 16
.Lresume_access_read:
    TRAPPED
    EXPECT 14, PF_PRESENT_WRITE_KEY, .Lresume_access_write
    movabs $0x4242424242424242, %rax
    mov %rax, (%r12)
    jmp fail
.balign 16
.Lresume_access_write:
    TRAPPED
    /* Access-disable also closes the verification read. Return the key to
       write-disable before proving that both refused writes stored nothing. */
    mov $PKRS_KEY3_WRITE_DISABLE, %edi
    call write_pkrs
    movabs $BASE_VALUE, %rax
    cmp %rax, (%r12)
    jne fail

    STEP 6
    /* The gated-writer opening shape preserves unrelated key policy exactly.
       Start with key 15 access-disabled and key 3 write-disabled, prove the
       key-3 write still closes, then clear only key 3's pair. The resulting
       write succeeds and key 15's access-disable bit remains in the MSR. */
    movabs $PKRS_MIXED_CLOSED, %rdi
    call write_pkrs
    EXPECT 14, PF_PRESENT_WRITE_KEY, .Lresume_mixed_write
    movabs $0x4343434343434343, %rax
    mov %rax, (%r12)
    jmp fail
.balign 16
.Lresume_mixed_write:
    TRAPPED
    movabs $PKRS_KEY15_ACCESS_DISABLE, %rdi /* opening key 3 clears bits 6...7 */
    call write_pkrs
    call read_pkrs
    cmp $PKRS_KEY15_ACCESS_DISABLE, %rax
    jne fail
    movabs $OPEN_VALUE, %rax
    mov %rax, (%r12)
    cmp %rax, (%r12)
    jne fail

    xor %edi, %edi
    call write_pkrs
    lea pass_string(%rip), %rsi
    call write_serial
    mov $0x10, %eax                 /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* rdi is the complete IA32_PKRS value. */
.balign 16
write_pkrs:
    mov %rdi, %rax
    mov %rdi, %rdx
    shr $32, %rdx
    mov $IA32_PKRS, %ecx
    wrmsr
    ret

.balign 16
read_pkrs:
    mov $IA32_PKRS, %ecx
    rdmsr
    shl $32, %rdx
    or %rdx, %rax
    ret

/* Composition-owned exception dispatch. Entry.S normalizes the frame; this
   probe admits only the one announced protection-key page fault and resumes
   at the announced continuation. Anything else is terminal evidence of
   failure. */
.balign 16
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    cmpq %rsi, expected_vector(%rip)
    jne fail
    cmpq $0, FRAME_FROM_USER(%rdi)
    jne fail
    mov FRAME_ERROR(%rdi), %rax
    cmpq %rax, expected_error(%rip)
    jne fail
    mov expected_resume(%rip), %rax
    test %rax, %rax
    je fail
    mov %rax, FRAME_RIP(%rdi)
    movq $-1, expected_vector(%rip)
    movq $0, expected_error(%rip)
    movq $0, expected_resume(%rip)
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

/* Other composition-owned symbols referenced by the complete architecture
 * object. This probe does not transfer to them; reaching one is terminal. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    jmp fail
.globl tarwin_kernel_thread_exit
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail

.section .rodata,"a",@progbits
pass_string: .asciz "X64-SUPERVISOR-KEYS-PASS\n"
fail_string: .asciz "X64-SUPERVISOR-KEYS-FAIL step "
absent_string: .asciz "X64-SUPERVISOR-KEYS-ABSENT\n"

.balign 8
gdt:
    .quad 0
    .quad 0x00af9a000000ffff      /* 0x08: flat 64-bit kernel code */
    .quad 0x00cf92000000ffff      /* 0x10: flat kernel data */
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
    /* Identity-map the first 18 MiB. The final large page initially covers
       the fixed keyed page so the harness can zero it before replacement. */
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

.balign 8
idtr:
    .word 4095
    .quad idt

.balign 64
percpu:
    .quad exception_stack_top
    .quad 0                         /* exception nesting */
    .quad 0                         /* no syscall entry here */
    .quad 0                         /* user RSP scratch */
    .quad 0                         /* user SS */
    .quad 0                         /* user CS */
    .quad 0                         /* no entry speculation mitigations here */
    .quad 0                         /* no thread work */
    .quad 0                         /* no thread stack */

.balign 8
expected_vector: .quad -1
expected_error: .quad 0
expected_resume: .quad 0
step: .quad 0
digit: .byte 0

.balign 4096
cfi_l4:
    .zero 4096
.balign 4096
cfi_l3:
    .zero 4096
.balign 4096
cfi_l2:
    .zero 4096
.balign 4096
high_pt:
    .zero 4096

.balign 4096
idt:
    .zero 4096

.section .bss,"aw",@nobits
.balign 16
    .zero 8192
harness_stack_top:

.balign 64
    .zero 8192
exception_stack_top:
