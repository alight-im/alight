/* Bare-metal execution probe for x64 user protection keys.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * supplies only composition-owned machine state: flat segmentation with a TSS,
 * long-mode translation, the per-CPU control block, the architectural IDT and
 * one first-user frame. The measured Tarwin objects are Entry.S's machine
 * context initialization/switch, user entry, vector frame construction and
 * user return. The probe first proves that PKRU is preserved exactly in both
 * directions of a two-context ping-pong, then enters ring 3 and proves keyed
 * leaf read, write and access-disable faults, reopening
 * through WRPKRU and the architectural fact that PKRU does not restrict
 * instruction fetches.
 */

.equ FRAME_RAX, 0
.equ FRAME_RSP, 56
.equ FRAME_RIP, 128
.equ FRAME_RFLAGS, 136
.equ FRAME_CS, 144
.equ FRAME_SS, 152
.equ FRAME_ERROR, 160
.equ FRAME_VECTOR, 168
.equ FRAME_CR2, 176
.equ FRAME_FROM_USER, 184
.equ FRAME_FRED, 192
.equ FRAME_ALLOC, 1408

.equ USER_CODE, 0x1b
.equ USER_DATA, 0x23
.equ TSS_SELECTOR, 0x28

.equ CR4_PKE, 0x400000
.equ XCR0_PKRU, 0x200
.equ KEY3_BITS, 0x1800000000000000
.equ KEY4_BITS, 0x2000000000000000
.equ PKU_KEY3_VA, 0x100000000
.equ PKU_EXEC_VA, 0x100002000
.equ CONTEXT_SIZE, 1152
.equ STACK_SIZE, 8192

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

/* Record the exact architectural evidence a deliberate protection-key page
 * fault must carry. The user thread programs these before the access; the
 * real vector-entry frame is what dispatch compares against them. */
.macro EXPECT_FAULT faultlabel, resumelabel, error, address
    lea \faultlabel(%rip), %rax
    mov %rax, expected_rip(%rip)
    lea \resumelabel(%rip), %rax
    mov %rax, resume_rip(%rip)
    movq $\error, expected_error(%rip)
    movabs $\address, %rax
    mov %rax, expected_cr2(%rip)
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

    /* PKU is required evidence for this probe. The fixed machine-context
       XSAVE image does not include component 9: Entry.S preserves PKRU
       explicitly, so the probe enables the architectural user-key control
       without widening the unrelated baseline XCR0 state. */
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x8, %ecx               /* CPUID.(7,0):ECX[3], PKU */
    je fail_harness
    mov %cr4, %rax
    or $CR4_PKE, %rax
    mov %rax, %cr4

    /* Prove the real machine-context primitive before entering ring 3. The
       outgoing context begins with PKRU 0xc00; the freshly initialized context
       architecturally begins with zero, installs 0xc0, and must receive that
       same value back on its second entry. */
    lea context_b(%rip), %rdi
    lea stack_b_top(%rip), %rsi
    lea pkru_thread(%rip), %rdx
    mov $0x706b7275, %ecx
    xor %r8d, %r8d
    call tarwin_x64_context_init
    cmp $1, %eax
    jne fail_harness

    mov $0xc00, %eax
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru
    lea context_a(%rip), %rdi
    lea context_b(%rip), %rsi
    call tarwin_x64_context_switch

    xor %ecx, %ecx
    xor %edx, %edx
    rdpkru
    cmp $0xc00, %eax
    jne fail_mismatch
    lea context_a(%rip), %rdi
    lea context_b(%rip), %rsi
    call tarwin_x64_context_switch

    xor %ecx, %ecx
    xor %edx, %edx
    rdpkru
    cmp $0xc00, %eax
    jne fail_mismatch
    lea context_pass_string(%rip), %rsi
    call write_serial
    xor %eax, %eax                  /* the first user image starts all-open */
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru

    /* Publish the per-CPU block as the kernel GS base. iret_frame's return
       swapgs moves it into the kernel-GS MSR, where vector entry recovers it. */
    lea percpu(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0xc0000101, %ecx           /* IA32_GS_BASE */
    wrmsr

    /* Load the TSS used by ring-3 exceptions before Entry.S switches to the
       per-CPU exception stack. */
    lea entry_stack_top(%rip), %rcx
    mov %rcx, tss+4(%rip)           /* RSP0 is the qword at TSS offset 4 */
    lea tss(%rip), %rax
    mov $103, %rdx
    mov %rax, %rcx
    and $0xffff, %rcx
    shl $16, %rcx
    or %rcx, %rdx
    mov %rax, %rcx
    shr $16, %rcx
    and $0xff, %rcx
    shl $32, %rcx
    or %rcx, %rdx
    mov $0x89, %rcx
    shl $40, %rcx
    or %rcx, %rdx
    mov %rax, %rcx
    shr $24, %rcx
    and $0xff, %rcx
    shl $56, %rcx
    or %rcx, %rdx
    mov %rdx, gdt+40(%rip)
    shr $32, %rax
    mov %rax, gdt+48(%rip)
    mov $TSS_SELECTOR, %ax
    ltr %ax

    /* Construct every IDT entry at vector_stub_base + vector * 16. */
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

    /* First-user frame in the exact X64TrapLayout form. */
    lea initial_frame(%rip), %rdi
    lea user_entry(%rip), %rax
    mov %rax, FRAME_RIP(%rdi)
    movq $0x2, FRAME_RFLAGS(%rdi)   /* user interrupts stay masked */
    movq $USER_CODE, FRAME_CS(%rdi)
    movq $USER_DATA, FRAME_SS(%rdi)
    lea user_stack_top(%rip), %rax
    mov %rax, FRAME_RSP(%rdi)
    movq $1, FRAME_FROM_USER(%rdi)

    lea syscall_stack_top(%rip), %rsi
    mov $user_tcb, %edx
    mov $user_shadow, %ecx
    jmp tarwin_x64_iret_frame

/* First entry through tarwin_x64_thread_entry in the context-switch proof. */
.balign 16
pkru_thread:
    endbr64
    cmp $0x706b7275, %rdi
    jne fail_mismatch
    xor %ecx, %ecx
    xor %edx, %edx
    rdpkru
    test %eax, %eax
    jne fail_mismatch
    mov $0xc0, %eax
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru
    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    call tarwin_x64_context_switch

    xor %ecx, %ecx
    xor %edx, %edx
    rdpkru
    cmp $0xc0, %eax
    jne fail_mismatch
    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    call tarwin_x64_context_switch
    jmp fail_mismatch              /* the thread is never resumed twice */

/* Ring-3 PKU execution sequence. r12 carries the keyed data address through
 * each real exception round trip; Entry.S restores it from the frame. */
.balign 16
user_entry:
    xor %ecx, %ecx
    xor %edx, %edx
    rdpkru
    test %eax, %eax
    jne user_bad

    movabs $PKU_KEY3_VA, %r12
    movq $0x1357, (%r12)
    cmpq $0x1357, (%r12)
    jne user_bad

    /* Write-disable key 3. Reads remain open while the keyed write faults. */
    mov $0x80, %eax                 /* WD for key 3 at bit 7 */
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru
    cmpq $0x1357, (%r12)
    jne user_bad
    EXPECT_FAULT key3_write,after_key3_write,0x27,PKU_KEY3_VA
key3_write:
    movq $0x2468, (%r12)
after_key3_write:
    cmpq $0x1357, (%r12)
    jne user_bad

    /* Access-disable closes reads as well as writes on the same key. */
    mov $0xc0, %eax                 /* AD|WD for key 3 */
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru
    EXPECT_FAULT key3_read,after_key3_read,0x25,PKU_KEY3_VA
key3_read:
    movq (%r12), %rax
after_key3_read:
    EXPECT_FAULT key3_access_write,after_key3_access_write,0x27,PKU_KEY3_VA
key3_access_write:
    movq $0x2468, (%r12)
after_key3_access_write:
    xor %eax, %eax                  /* reopen every key */
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru
    movq $0x2468, (%r12)
    cmpq $0x2468, (%r12)
    jne user_bad

    /* Key 4 is access-disabled, yet the keyed executable page still runs:
       protection keys constrain data accesses, never instruction fetches. */
    mov $0x100, %eax                /* AD for key 4 */
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru
    movabs $PKU_EXEC_VA, %rax
    call *%rax
    cmp $0x5aa5, %eax
    jne user_bad
    xor %eax, %eax
    xor %ecx, %ecx
    xor %edx, %edx
    wrpkru

    cmpq $3, faults_seen(%rip)
    jne user_bad
    movabs $0x70726f7465637469, %rax
    mov %rax, completion(%rip)
    ud2                             /* completion trap inspected by dispatch */
0:  hlt
    jmp 0b

user_bad:
    movq $0, completion(%rip)
    ud2
0:  hlt
    jmp 0b

/* Composition-owned synchronous dispatch. rdi is the complete trap frame and
 * rsi the vector supplied by the real vector thunk. Deliberate page faults
 * must carry exactly the preprogrammed user RIP, CR2 and protection-key error
 * bits; dispatch redirects the frame to the access's continuation. */
.balign 16
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    mov %rdi, %rbx
    cmpq $1, FRAME_FROM_USER(%rbx)
    jne fail
    cmpq $0, FRAME_FRED(%rbx)
    jne fail
    cmpq $USER_CODE, FRAME_CS(%rbx)
    jne fail
    cmpq $USER_DATA, FRAME_SS(%rbx)
    jne fail

    cmpq $14, FRAME_VECTOR(%rbx)
    jne completion_vector
    mov expected_rip(%rip), %rax
    cmp %rax, FRAME_RIP(%rbx)
    jne fail
    mov expected_error(%rip), %rax
    cmp %rax, FRAME_ERROR(%rbx)
    jne fail
    mov expected_cr2(%rip), %rax
    cmp %rax, FRAME_CR2(%rbx)
    jne fail
    incq faults_seen(%rip)
    mov resume_rip(%rip), %rax
    mov %rax, FRAME_RIP(%rbx)
    ret

completion_vector:
    cmpq $6, FRAME_VECTOR(%rbx)
    jne fail
    movabs $0x70726f7465637469, %rax
    cmp %rax, completion(%rip)
    jne fail
    cmpq $3, faults_seen(%rip)
    jne fail
    lea pass_string(%rip), %rsi
    call write_serial
    mov $0x10, %eax                 /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail_mismatch:
fail:
    lea fail_string(%rip), %rsi
    call write_serial
    mov $0x11, %eax                 /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail_harness:
    lea harness_string(%rip), %rsi
    call write_serial
    mov $0x11, %eax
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

/* Composition-owned symbols referenced by the complete architecture object. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    jmp fail
.globl tarwin_kernel_thread_exit
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail

.section .rodata,"a",@progbits
context_pass_string: .asciz "X64-USER-PKRU-CONTEXT-EXACT\n"
pass_string: .asciz "X64-USER-PKU-EXACT\n"
fail_string: .asciz "X64-USER-PKU-FAIL\n"
harness_string: .asciz "X64-USER-PKU-HARNESS-FAILED\n"

.section .data,"aw",@progbits
/* This page is also mapped executable at PKU_EXEC_VA with key 4. It uses no
 * data memory, so only the instruction-fetch property is measured. */
.balign 4096
pku_exec_code:
    mov $0x5aa5, %eax
    ret

.balign 8
gdt:
    .quad 0
    .quad 0x00af9a000000ffff      /* 0x08: flat 64-bit kernel code */
    .quad 0x00cf92000000ffff      /* 0x10: flat kernel data */
    .quad 0x00affa000000ffff      /* 0x18: flat 64-bit user code */
    .quad 0x00cff2000000ffff      /* 0x20: flat user data */
    .quad 0                       /* 0x28: TSS low, patched before ltr */
    .quad 0                       /* 0x30: TSS high */
gdtr:
    .word 55
    .long gdt

.balign 4096
host_l4:
    .quad host_l3 + 0x7
    .zero 4096 - 8
.balign 4096
host_l3:
    .quad host_l2 + 0x7
    .zero 8 * 3
    .quad pku_l2 + 0x7            /* index 4: 4 GiB user test window */
    .zero 4096 - 8 * 5
.balign 4096
host_l2:
    /* Identity-map the first 16 MiB with user-accessible 2 MiB pages. The
       harness does not enable SMEP/SMAP; this is the ring transition medium. */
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
pku_l2:
    .quad pku_l1 + 0x7
    .zero 4096 - 8
.balign 4096
pku_l1:
    .quad pku_key3_page + 0x7 + KEY3_BITS
    .quad 0
    .quad pku_exec_code + 0x7 + KEY4_BITS
    .zero 4096 - 8 * 3

.balign 8
idtr:
    .word 4095
    .quad idt
expected_rip: .quad 0
resume_rip: .quad 0
expected_error: .quad 0
expected_cr2: .quad 0
faults_seen: .quad 0
completion: .quad 0

.balign 4096
pku_key3_page:
    .zero 4096
.balign 4096
idt:
    .zero 4096

.balign 64
percpu:
    .quad exception_stack_top
    .quad 0                         /* exception nesting */
    .quad syscall_stack_top
    .quad 0                         /* user RSP scratch */
    .quad USER_DATA
    .quad USER_CODE
    .quad 0                         /* no entry speculation mitigations */
    .quad 0                         /* no thread work */
    .quad syscall_stack_top

.section .bss,"aw",@nobits
.balign 16
    .zero 8192
harness_stack_top:
.balign 64
    .zero 8192
exception_stack_top:
.balign 64
    .zero 8192
syscall_stack_top:
.balign 64
    .zero 4096
entry_stack_top:
.balign 16
    .zero 8192
user_stack_top:
.balign 64
tss:
    .zero 104
.balign 64
initial_frame:
    .zero FRAME_ALLOC
.balign 64
user_tcb:
    .zero 64
user_shadow:
.balign 64
context_a:
    .zero CONTEXT_SIZE
.balign 64
context_b:
    .zero CONTEXT_SIZE
.balign 16
stack_b:
    .zero STACK_SIZE
stack_b_top:
