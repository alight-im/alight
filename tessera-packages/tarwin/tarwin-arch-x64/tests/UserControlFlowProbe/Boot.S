/* Bare-metal execution probe for x64 user control-flow state across the real
 * SYSCALL entry and IRET user return.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * supplies only composition-owned machine state: flat segmentation, long-mode
 * translation with exact user/supervisor shadow-stack leaf shapes, the per-CPU
 * control block, architectural SYSCALL MSRs, mandatory CET activation and one
 * first-user frame. The measured instruction paths are Entry.S's real
 * tarwin_x64_activate_shadow_stack, tarwin_x64_iret_frame,
 * tarwin_x64_syscall_entry and common frame return. User execution proves a
 * live shadow-stack CALL/RET, a legal ENDBR indirect target, exact PL3_SSP and
 * IA32_U_CET capture, and their exact restoration across two system calls.
 */

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

.equ FRAME_RAX, 0
.equ FRAME_RBX, 8
.equ FRAME_RCX, 16
.equ FRAME_RDX, 24
.equ FRAME_RSI, 32
.equ FRAME_RDI, 40
.equ FRAME_RBP, 48
.equ FRAME_RSP, 56
.equ FRAME_R8, 64
.equ FRAME_R9, 72
.equ FRAME_R10, 80
.equ FRAME_R11, 88
.equ FRAME_R12, 96
.equ FRAME_R13, 104
.equ FRAME_R14, 112
.equ FRAME_R15, 120
.equ FRAME_RIP, 128
.equ FRAME_RFLAGS, 136
.equ FRAME_CS, 144
.equ FRAME_SS, 152
.equ FRAME_ERROR, 160
.equ FRAME_VECTOR, 168
.equ FRAME_FROM_USER, 184
.equ FRAME_ALLOC, 1408
.equ SYSCALL_VECTOR, 256

.equ USER_CODE, 0x1b
.equ USER_DATA, 0x23
.equ FRAME_USER_CET, 224
.equ FRAME_USER_SSP, 232
.equ SUPERVISOR_SHADOW_BASE, 0x1000000
.equ THREAD_SHADOW_BASE, 0x1001000
.equ THREAD_SHADOW_TOP, THREAD_SHADOW_BASE + 4096
.equ USER_SHADOW_BASE, 0x1002000
.equ USER_SHADOW_BYTES, 16384
.equ USER_SHADOW_TOP, USER_SHADOW_BASE + USER_SHADOW_BYTES

.equ ARG_RAX, 0x123456789abcdef0
.equ ARG_RDI, 0xaaaaaaaa00000001
.equ ARG_RSI, 0xaaaaaaaa00000002
.equ ARG_RDX, 0xaaaaaaaa00000003
.equ ARG_R10, 0xaaaaaaaa00000004
.equ ARG_R8,  0xaaaaaaaa00000008
.equ ARG_R9,  0xaaaaaaaa00000009
.equ KEPT_RBX, 0xbbbbbbbb00000001
.equ KEPT_RBP, 0xbbbbbbbb00000002
.equ KEPT_R12, 0xbbbbbbbb0000000c
.equ KEPT_R13, 0xbbbbbbbb0000000d
.equ KEPT_R14, 0xbbbbbbbb0000000e
.equ KEPT_R15, 0xbbbbbbbb0000000f
.equ RESULT_RAX, 0x5354145400000001
.equ RESULT_RDX, 0x5354145400000002
.equ RESULT_RSI, 0x5354145400000003
.equ RESULT_RDI, 0x5354145400000004
.equ SECOND_PASS, 0xfeedface00000001
.equ SECOND_FAIL, 0xfeedface00000000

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

    /* This probe is evidence only on a machine enumerating both mandatory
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

    /* Zero six fixed physical pages while they are still ordinary memory:
       the boot supervisor stack, the first thread's syscall-entry supervisor
       stack and the four pages of the first user's 16 KiB shadow stack. */
    mov $SUPERVISOR_SHADOW_BASE, %rdi
    xor %eax, %eax
    mov $3072, %ecx
    rep stosq

    /* Replace the coarse boot map. The first 16 MiB remain user-accessible
       2 MiB leaves for this harness; 16...18 MiB is walked in 4 KiB leaves so
       shadow memory carries the architectural Write=0/Dirty=1 form. Ordinary
       high-memory leaves are user writable and non-executable, the two
       supervisor shadow pages have no user bit and the four user shadow
       leaves do. */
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
    or $0x87, %rax                /* present, writable, user, 2 MiB */
    mov %rax, (%rdi,%rcx,8)
    inc %rcx
    cmp $8, %rcx
    jne 1b
    lea high_pt(%rip), %rax
    or $7, %rax
    mov %rax, 64(%rdi)            /* index 8: 16 MiB */
    lea high_pt(%rip), %rdi
    xor %ecx, %ecx
    mov $SUPERVISOR_SHADOW_BASE, %rax
    movabs $0x8000000000000007, %r8 /* present, writable, user, NX */
2:  mov %rax, %rdx
    or %r8, %rdx
    mov %rdx, (%rdi,%rcx,8)
    add $4096, %rax
    inc %rcx
    cmp $512, %rcx
    jne 2b
    movabs $0x8000000000000041, %r8 /* present, dirty, NX: supervisor shadow */
    mov $SUPERVISOR_SHADOW_BASE, %rax
    add %r8, %rax
    mov %rax, 0(%rdi)
    mov $THREAD_SHADOW_BASE, %rax
    add %r8, %rax
    mov %rax, 8(%rdi)
    movabs $0x8000000000000045, %r8 /* present, user, dirty, NX: user shadow */
    mov $USER_SHADOW_BASE, %rax
    xor %ecx, %ecx
3:  mov %rax, %rdx
    add %r8, %rdx
    mov %rdx, 16(%rdi,%rcx,8)
    add $4096, %rax
    inc %rcx
    cmp $4, %rcx
    jne 3b
    lea cfi_l4(%rip), %rax
    mov %rax, %cr3

    /* CR4.CET is machine state a composition owns. The measured activation
       primitive then constructs and enters the supervisor shadow stack with
       shadow-stack, WRSS-construction and IBT enforcement live. */
    mov %cr4, %rax
    or $0x800000, %eax
    mov %rax, %cr4
    mov $SUPERVISOR_SHADOW_BASE + 4096 - 8, %rdi
    mov $7, %rsi
    call tarwin_x64_activate_shadow_stack
    mov $1, %eax
    rdsspq %rax
    cmp $1, %rax
    je fail
    test $7, %rax
    jnz fail

    /* A user thread enters the kernel on its own inactive supervisor shadow
       stack. Construct its free restore token with WRSS and publish the token
       address exactly as x64PublishThreadStack does in IA32_PL0_SSP. */
    mov $THREAD_SHADOW_TOP - 8, %rdi
    lea 8(%rdi), %rax
    or $1, %rax
    wrssq %rax, (%rdi)
    mov %rdi, %rax
    mov %rdi, %rdx
    shr $32, %rdx
    mov $0x6a4, %ecx                /* IA32_PL0_SSP */
    wrmsr

    /* Publish the per-CPU block as the kernel GS base. iret_frame's return
       swapgs moves it into the kernel-GS MSR, where syscall entry recovers it. */
    lea percpu(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0xc0000101, %ecx           /* IA32_GS_BASE */
    wrmsr

    /* Architectural SYSCALL entry. Tarwin returns with IRET, but STAR still
       carries the architectural kernel/user selector facts. */
    xor %eax, %eax
    mov $0x001b0008, %edx           /* user CS bits 48...63, kernel CS 32...47 */
    mov $0xc0000081, %ecx           /* IA32_STAR */
    wrmsr
    lea tarwin_x64_syscall_entry(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0xc0000082, %ecx           /* IA32_LSTAR */
    wrmsr
    mov $0x44700, %eax              /* TF, IF, DF, NT and AC */
    xor %edx, %edx
    mov $0xc0000084, %ecx           /* IA32_FMASK/SFMASK */
    wrmsr

    /* First-user frame in the exact X64TrapLayout form. The zeroed XSAVE
       image starts the architecture's reset floating-point state. */
    lea initial_frame(%rip), %rdi
    lea user_entry(%rip), %rax
    mov %rax, FRAME_RIP(%rdi)
    movq $0x2, FRAME_RFLAGS(%rdi)   /* user interrupts stay masked in this probe */
    movq $USER_CODE, FRAME_CS(%rdi)
    movq $USER_DATA, FRAME_SS(%rdi)
    lea user_stack_top(%rip), %rax
    mov %rax, FRAME_RSP(%rdi)
    movq $SYSCALL_VECTOR, FRAME_VECTOR(%rdi)
    movq $1, FRAME_FROM_USER(%rdi)

    lea syscall_stack_top(%rip), %rsi
    mov $user_tcb, %edx
    mov $USER_SHADOW_TOP, %ecx
    jmp tarwin_x64_iret_frame

/* First-level user execution. The first syscall carries distinctive values in
 * every register the x64 native-call contract uses. After return, user code
 * checks the four result registers and representative XMM state, then makes a
 * second syscall whose argument says whether those checks passed. The second
 * entry's frame is the exact evidence for preservation of the non-result
 * integer registers across the complete round trip.
 */
.balign 16
user_entry:
    endbr64
    mov $1, %eax
    rdsspq %rax
    movabs $USER_SHADOW_TOP, %rcx
    cmp %rcx, %rax
    jne user_bad
    call user_shadow_callee
user_shadow_return:
    mov $1, %eax
    rdsspq %rax
    movabs $USER_SHADOW_TOP, %rcx
    cmp %rcx, %rax
    jne user_bad
    lea ibt_landing(%rip), %rax
    jmp *%rax
.balign 16
ibt_landing:
    endbr64
    movabs $ARG_RAX, %rax
    movabs $ARG_RDI, %rdi
    movabs $ARG_RSI, %rsi
    movabs $ARG_RDX, %rdx
    movabs $ARG_R10, %r10
    movabs $ARG_R8, %r8
    movabs $ARG_R9, %r9
    movabs $KEPT_RBX, %rbx
    movabs $KEPT_RBP, %rbp
    movabs $KEPT_R12, %r12
    movabs $KEPT_R13, %r13
    movabs $KEPT_R14, %r14
    movabs $KEPT_R15, %r15
    movdqa xmm0_before(%rip), %xmm0
    movdqa xmm7_before(%rip), %xmm7
    movdqa xmm15_before(%rip), %xmm15
    pushfq
    pop first_expected_flags(%rip)
    syscall
after_first_syscall:
    movabs $RESULT_RAX, %rcx
    cmp %rcx, %rax
    jne user_bad
    movabs $RESULT_RDX, %rcx
    cmp %rcx, %rdx
    jne user_bad
    movabs $RESULT_RSI, %rcx
    cmp %rcx, %rsi
    jne user_bad
    movabs $RESULT_RDI, %rcx
    cmp %rcx, %rdi
    jne user_bad
    mov $1, %eax
    rdsspq %rax
    movabs $USER_SHADOW_TOP, %rcx
    cmp %rcx, %rax
    jne user_bad

    movdqu %xmm0, xmm0_after(%rip)
    movdqu %xmm7, xmm7_after(%rip)
    movdqu %xmm15, xmm15_after(%rip)
    mov xmm0_after(%rip), %rax
    mov xmm0_before(%rip), %rcx
    cmp %rcx, %rax
    jne user_bad
    mov xmm0_after+8(%rip), %rax
    mov xmm0_before+8(%rip), %rcx
    cmp %rcx, %rax
    jne user_bad
    mov xmm7_after(%rip), %rax
    mov xmm7_before(%rip), %rcx
    cmp %rcx, %rax
    jne user_bad
    mov xmm7_after+8(%rip), %rax
    mov xmm7_before+8(%rip), %rcx
    cmp %rcx, %rax
    jne user_bad
    mov xmm15_after(%rip), %rax
    mov xmm15_before(%rip), %rcx
    cmp %rcx, %rax
    jne user_bad
    mov xmm15_after+8(%rip), %rax
    mov xmm15_before+8(%rip), %rcx
    cmp %rcx, %rax
    jne user_bad

    movabs $SECOND_PASS, %rdi
    jmp second_call
user_bad:
    movabs $SECOND_FAIL, %rdi
second_call:
    pushfq
    pop second_expected_flags(%rip)
    syscall
after_second_syscall:
0:  hlt
    jmp 0b

.balign 16
user_shadow_callee:
    endbr64
    mov $1, %eax
    rdsspq %rax
    movabs $(USER_SHADOW_TOP - 8), %rcx
    cmp %rcx, %rax
    jne user_bad
    mov (%rax), %rdx
    lea user_shadow_return(%rip), %rcx
    cmp %rcx, %rdx
    jne user_bad
    ret

/* Composition-owned synchronous dispatch for this probe. It validates the
 * architectural frame the real entry built, publishes the four syscall result
 * registers for the first call, and terminates the machine on the second.
 * rbx is the frame pointer here; every register is restored from the frame on
 * a normal return, so dispatch scratch use cannot affect user state.
 */
.balign 16
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    mov %rdi, %rbx
    /* A first-level entry saves its frame on the per-CPU exception stack,
       never on the syscall entry stack it used only as the non-restartable
       landing pad. */
    lea exception_stack_top(%rip), %rax
    cmp %rax, %rbx
    jae fail
    sub $8192, %rax
    cmp %rax, %rbx
    jb fail
    cmpq $1, %gs:8                    /* exception nesting depth */
    jne fail
    cmp $SYSCALL_VECTOR, %rsi
    jne fail
    cmpq $SYSCALL_VECTOR, FRAME_VECTOR(%rbx)
    jne fail
    cmpq $1, FRAME_FROM_USER(%rbx)
    jne fail
    cmpq $USER_CODE, FRAME_CS(%rbx)
    jne fail
    cmpq $USER_DATA, FRAME_SS(%rbx)
    jne fail
    cmpq $0, FRAME_ERROR(%rbx)
    jne fail
    mov FRAME_USER_CET(%rbx), %rax
    mov %rax, %rcx
    and $5, %rcx                    /* shadow stack and IBT stay mandatory */
    cmp $5, %rcx
    jne fail
    test $26, %rax                  /* never a WRSS/legacy/NOTRACK bypass */
    jnz fail
    movabs $0xfffffffffffff0c0, %rcx
    test %rcx, %rax                 /* only architectural control/state bits */
    jnz fail
    movabs $USER_SHADOW_TOP, %rax
    cmp %rax, FRAME_USER_SSP(%rbx)
    jne fail
    lea user_stack_top(%rip), %rax
    cmp %rax, FRAME_RSP(%rbx)
    jne fail
    mov FRAME_RIP(%rbx), %rax
    cmp FRAME_RCX(%rbx), %rax       /* SYSCALL's RCX is the next user RIP */
    jne fail
    mov FRAME_RFLAGS(%rbx), %rax
    cmp FRAME_R11(%rbx), %rax       /* R11 is the pre-SFMASK user flags */
    jne fail

    lea after_first_syscall(%rip), %rax
    cmp %rax, FRAME_RIP(%rbx)
    je first_call
    lea after_second_syscall(%rip), %rax
    cmp %rax, FRAME_RIP(%rbx)
    je second_call_frame
    jmp fail

.macro CHECKFRAMEQ value, offset
    movabs $\value, %rax
    cmp %rax, \offset(%rbx)
    jne fail
.endm

first_call:
    mov first_expected_flags(%rip), %rax
    cmp %rax, FRAME_RFLAGS(%rbx)        /* exact live user flags at SYSCALL */
    jne fail
    CHECKFRAMEQ ARG_RAX, FRAME_RAX
    CHECKFRAMEQ ARG_RDI, FRAME_RDI
    CHECKFRAMEQ ARG_RSI, FRAME_RSI
    CHECKFRAMEQ ARG_RDX, FRAME_RDX
    CHECKFRAMEQ ARG_R10, FRAME_R10
    CHECKFRAMEQ ARG_R8, FRAME_R8
    CHECKFRAMEQ ARG_R9, FRAME_R9
    CHECKFRAMEQ KEPT_RBX, FRAME_RBX
    CHECKFRAMEQ KEPT_RBP, FRAME_RBP
    CHECKFRAMEQ KEPT_R12, FRAME_R12
    CHECKFRAMEQ KEPT_R13, FRAME_R13
    CHECKFRAMEQ KEPT_R14, FRAME_R14
    CHECKFRAMEQ KEPT_R15, FRAME_R15
    movabs $RESULT_RAX, %rax
    mov %rax, FRAME_RAX(%rbx)
    movabs $RESULT_RDX, %rax
    mov %rax, FRAME_RDX(%rbx)
    movabs $RESULT_RSI, %rax
    mov %rax, FRAME_RSI(%rbx)
    movabs $RESULT_RDI, %rax
    mov %rax, FRAME_RDI(%rbx)
    ret

second_call_frame:
    mov second_expected_flags(%rip), %rax
    cmp %rax, FRAME_RFLAGS(%rbx)        /* exact live user flags at the second SYSCALL */
    jne fail
    CHECKFRAMEQ SECOND_PASS, FRAME_RDI
    CHECKFRAMEQ KEPT_RBX, FRAME_RBX
    CHECKFRAMEQ KEPT_RBP, FRAME_RBP
    CHECKFRAMEQ ARG_R10, FRAME_R10
    CHECKFRAMEQ ARG_R8, FRAME_R8
    CHECKFRAMEQ ARG_R9, FRAME_R9
    CHECKFRAMEQ KEPT_R12, FRAME_R12
    CHECKFRAMEQ KEPT_R13, FRAME_R13
    CHECKFRAMEQ KEPT_R14, FRAME_R14
    CHECKFRAMEQ KEPT_R15, FRAME_R15
    lea pass_string(%rip), %rsi
    call write_serial
    mov $0x10, %eax                 /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

absent:
    lea absent_string(%rip), %rsi
    call write_serial
    mov $0x10, %eax                 /* pass-shaped exit; output says NOT RUN */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail:
    lea fail_string(%rip), %rsi
    call write_serial
    mov $0x11, %eax                 /* isa-debug-exit, status 35 */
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
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    jmp fail
.globl tarwin_kernel_thread_exit
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail

.section .rodata,"a",@progbits
pass_string: .asciz "X64-USER-CONTROL-FLOW-SYSCALL-ROUNDTRIP\n"
fail_string: .asciz "X64-USER-CONTROL-FLOW-FAIL\n"
absent_string: .asciz "X64-USER-CONTROL-FLOW-ABSENT\n"

.balign 16
xmm0_before:  .quad 0x0123456789abcdef, 0xfedcba9876543210
xmm7_before:  .quad 0x1122334455667788, 0x8877665544332211
xmm15_before: .quad 0xa5a5a5a5a5a5a5a5, 0x5a5a5a5a5a5a5a5a

.balign 8
gdt:
    .quad 0
    .quad 0x00af9a000000ffff      /* 0x08: flat 64-bit kernel code */
    .quad 0x00cf92000000ffff      /* 0x10: flat kernel data */
    .quad 0x00affa000000ffff      /* 0x18: flat 64-bit user code */
    .quad 0x00cff2000000ffff      /* 0x20: flat user data */
    .quad 0
    .quad 0
gdtr:
    .word 55
    .long gdt

.section .data,"aw",@progbits
.balign 4096
host_l4:
    .quad host_l3 + 0x7
    .zero 4096 - 8
.balign 4096
host_l3:
    .quad host_l2 + 0x7
    .zero 4096 - 8
.balign 4096
host_l2:
    /* Identity-map the first 18 MiB with user-accessible 2 MiB pages. The
       final large page initially covers the fixed shadow memory so the harness
       can zero it before replacing that span with exact 4 KiB leaves. */
    .quad 0x0000000000000087
    .quad 0x0000000000200087
    .quad 0x0000000000400087
    .quad 0x0000000000600087
    .quad 0x0000000000800087
    .quad 0x0000000000a00087
    .quad 0x0000000000c00087
    .quad 0x0000000000e00087
    .quad 0x0000000001000087
    .zero 4096 - 8 * 9

.balign 64
percpu:
    .quad exception_stack_top
    .quad 0                         /* exception nesting */
    .quad syscall_stack_top
    .quad 0                         /* user RSP scratch */
    .quad USER_DATA
    .quad USER_CODE
    .quad 0                         /* no entry speculation mitigations here */
    .quad 0                         /* no thread work */
    .quad syscall_stack_top

xmm0_after:  .quad 0, 0
xmm7_after:  .quad 0, 0
xmm15_after: .quad 0, 0
first_expected_flags: .quad 0
second_expected_flags: .quad 0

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

.balign 16
    .zero 8192
user_stack_top:

.balign 64
initial_frame:
    .zero FRAME_ALLOC

.balign 64
user_tcb:
    .zero 64
