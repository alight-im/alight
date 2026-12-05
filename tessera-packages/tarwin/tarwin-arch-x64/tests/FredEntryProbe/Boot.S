/* Bare-metal execution probe for x64 FRED user entry, syscall delivery,
 * external interrupts and ERETU/ERETS returns. QEMU's PVH entry starts this
 * trusted harness in protected mode. The harness supplies only the machine
 * state a Tarwin composition owns: flat segmentation, long-mode translation,
 * the per-CPU control block, the architectural FRED MSRs, the x2APIC self-IPI
 * source and one first-user frame. The measured paths are Entry.S's real
 * tarwin_x64_iret_frame, FRED event entry and common frame return.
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
.equ FRAME_FRED, 192
.equ FRAME_FRED_EVENT_INFO, 200
.equ FRAME_FRED_EVENT_DATA, 208
.equ FRAME_FRED_CS, 216
.equ FRAME_ALLOC, 1408
.equ SYSCALL_VECTOR, 256
.equ EXTERNAL_VECTOR, 0x30

.equ KERNEL_CODE, 0x08
.equ KERNEL_DATA, 0x10
.equ USER_CODE, 0x1b
.equ USER_DATA, 0x23

.equ ARG_RAX, 0x123456789abcdef0
.equ ARG_RDI, 0xaaaaaaaa00000001
.equ ARG_RSI, 0xaaaaaaaa00000002
.equ ARG_RDX, 0xaaaaaaaa00000003
.equ ARG_R10, 0xaaaaaaaa00000004
.equ ARG_R8,  0xaaaaaaaa00000008
.equ ARG_R9,  0xaaaaaaaa00000009
.equ KEPT_RBX, 0xbbbbbbbb00000001
.equ KEPT_RBP, 0xbbbbbbbb00000002
.equ KEPT_RCX, 0xbbbbbbbb00000003
.equ KEPT_R11, 0xbbbbbbbb00000004
.equ KEPT_R12, 0xbbbbbbbb0000000c
.equ KEPT_R13, 0xbbbbbbbb0000000d
.equ KEPT_R14, 0xbbbbbbbb0000000e
.equ KEPT_R15, 0xbbbbbbbb0000000f
.equ RESULT_RAX, 0x4652454400000001
.equ RESULT_RDX, 0x4652454400000002
.equ RESULT_RSI, 0x4652454400000003
.equ RESULT_RDI, 0x4652454400000004
.equ SECOND_PASS, 0xfeedface00000001
.equ SECOND_FAIL, 0xfeedface00000000

/* USER_DATA, software-event bit, vector one, type OTHER, long mode and a
 * two-byte SYSCALL instruction; STI-shadow state is clear in this probe. The
 * external forms carry the interrupted kernel or user SS selector, vector
 * 0x30, type EXTERNAL and long mode; bit 16 is masked during validation
 * because the kernel-side event is deliberately raised beside an STI. */
.equ FRED_SYSCALL_INFO, 0x2207000100020023
.equ FRED_KERNEL_EXTERNAL_INFO, 0x0200003000000010
.equ FRED_USER_EXTERNAL_INFO, 0x0200003000000023
.equ FRED_NO_STI_MASK, 0xfffffffffffeffff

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

    /* FRED is enumerated by CPUID.(EAX=7,ECX=1):EAX[17].  A simulator that
       cannot implement it must skip rather than fault CR4 or spin forever. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb no_fred
    mov $7, %eax
    mov $1, %ecx
    cpuid
    bt $17, %eax
    jnc no_fred

    /* The probe's only asynchronous interrupt source is the architectural
       x2APIC self-IPI MSR. x2APIC is mandatory for Tarwin and is part of the
       machine evidence this harness assembles before enabling FRED. */
    mov $1, %eax
    xor %ecx, %ecx
    cpuid
    bt $21, %ecx                  /* CPUID.1:ECX.x2APIC */
    jnc no_fred
    mov $0x1b, %ecx               /* IA32_APIC_BASE */
    rdmsr
    orl $0xc00, %eax              /* global enable and x2APIC enable */
    wrmsr
    mov $0x80f, %ecx              /* x2APIC spurious-vector register */
    mov $0x1ff, %eax              /* software enable, architecturally valid vector */
    xor %edx, %edx
    wrmsr

    /* Publish the per-CPU block as the kernel GS base. FRED event delivery
       performs the ring-3 GS transition itself; the initial ERETU moves this
       value into the kernel-GS MSR exactly as the legacy return does. */
    lea percpu(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0xc0000101, %ecx           /* IA32_GS_BASE */
    wrmsr

    /* Architectural FRED delivery. User events enter at the page-aligned
       user entry point on stack level zero; Entry.S keeps the kernel entry
       exactly 256 bytes later. This probe uses no redzone and no vector-
       specific kernel stack levels. */
    lea tarwin_x64_fred_entrypoint_user(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0x1d4, %ecx                /* IA32_FRED_CONFIG */
    wrmsr
    xor %eax, %eax
    xor %edx, %edx
    mov $0x1d0, %ecx                /* IA32_FRED_STKLVLS */
    wrmsr
    lea exception_stack_top(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0x1cc, %ecx                /* IA32_FRED_RSP0 */
    wrmsr
    xor %eax, %eax
    xor %edx, %edx
    mov $0x1cd, %ecx                /* IA32_FRED_RSP1 */
    wrmsr
    mov $0x1ce, %ecx                /* IA32_FRED_RSP2 */
    wrmsr
    mov $0x1cf, %ecx                /* IA32_FRED_RSP3 */
    wrmsr

    /* Keep the legacy SYSCALL facts architecturally coherent as composition
       state even though the measured syscall is FRED-delivered. */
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

    mov %cr4, %rax
    movabs $0x100000000, %rcx       /* CR4.FRED */
    or %rcx, %rax
    mov %rax, %cr4

    /* First-user frame in the exact X64TrapLayout form. The zeroed XSAVE
       image starts the architecture's reset floating-point state. */
    lea initial_frame(%rip), %rdi
    lea user_entry(%rip), %rax
    mov %rax, FRAME_RIP(%rdi)
    movq $0x202, FRAME_RFLAGS(%rdi) /* user IF admits the second external interrupt */
    movq $USER_CODE, FRAME_CS(%rdi)
    movq $USER_DATA, FRAME_SS(%rdi)
    lea user_stack_top(%rip), %rax
    mov %rax, FRAME_RSP(%rdi)
    movq $SYSCALL_VECTOR, FRAME_VECTOR(%rdi)
    movq $1, FRAME_FROM_USER(%rdi)

    lea syscall_stack_top(%rip), %rsi
    mov $user_tcb, %edx
    mov $user_shadow, %ecx
    jmp tarwin_x64_iret_frame

/* First-level user execution. The first syscall carries distinctive values in
 * every register the x64 native-call contract uses. After return, user code
 * checks the four result registers and representative vector state, then makes
 * a second syscall whose argument says whether those checks passed.
 */
.balign 16
user_entry:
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
    movabs $KEPT_RCX, %rcx
    movabs $KEPT_R11, %r11
    movabs $KEPT_R12, %r12
    movabs $KEPT_R13, %r13
    movabs $KEPT_R14, %r14
    movabs $KEPT_R15, %r15
    movdqa xmm0_before(%rip), %xmm0
    syscall
after_first_syscall:
    /* FRED delivery of SYSCALL does not inherit legacy SYSCALL's RCX/R11
       side effects: both are ordinary user registers and must round trip. */
    mov %rax, first_result_rax(%rip)
    movabs $KEPT_RCX, %rax
    cmp %rax, %rcx
    jne user_bad
    movabs $KEPT_R11, %rax
    cmp %rax, %r11
    jne user_bad
    movabs $RESULT_RAX, %rax
    cmp %rax, first_result_rax(%rip)
    jne user_bad
    movabs $RESULT_RDX, %rax
    cmp %rax, %rdx
    jne user_bad
    movabs $RESULT_RSI, %rax
    cmp %rax, %rsi
    jne user_bad
    movabs $RESULT_RDI, %rax
    cmp %rax, %rdi
    jne user_bad
    movdqu %xmm0, xmm0_after(%rip)
    mov xmm0_after(%rip), %rax
    mov xmm0_before(%rip), %rcx
    cmp %rcx, %rax
    jne user_bad
    mov xmm0_after+8(%rip), %rax
    mov xmm0_before+8(%rip), %rcx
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

/* The simulator lacks architectural FRED support. Status 37 is the probe's
 * skip result, distinct from both pass (33) and failure (35). */
.balign 16
no_fred:
    lea skip_string(%rip), %rsi
    call write_serial
    mov $0x12, %eax
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* Composition-owned synchronous dispatch for this probe. It validates the
 * architectural frame and FRED evidence the real entry built, publishes the
 * four syscall result registers for the first call, and terminates the
 * machine on the second. rbx is the frame pointer here; every register is
 * restored from the frame on a normal return.
 */
.balign 16
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    mov %rdi, %rbx
    lea exception_stack_top(%rip), %rax
    cmp %rax, %rbx
    jae fail
    sub $8192, %rax
    cmp %rax, %rbx
    jb fail
    cmp $EXTERNAL_VECTOR, %rsi
    je external_event
    cmpq $1, %gs:8                    /* a syscall itself is first-level */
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
    lea user_stack_top(%rip), %rax
    cmp %rax, FRAME_RSP(%rbx)
    jne fail

    /* FRED evidence is retained beside the normalized legacy-shaped frame. */
    cmpq $1, FRAME_FRED(%rbx)
    jne fail
    movabs $FRED_SYSCALL_INFO, %rax
    cmp %rax, FRAME_FRED_EVENT_INFO(%rbx)
    jne fail
    cmpq $0, FRAME_FRED_EVENT_DATA(%rbx)
    jne fail
    mov FRAME_FRED_CS(%rbx), %rax
    movzwl %ax, %ecx
    cmp $USER_CODE, %ecx
    jne fail
    shr $16, %rax
    and $3, %eax
    jne fail                         /* user events arrive at stack level zero */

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
    cmpq $0x202, FRAME_RFLAGS(%rbx)     /* initial user flags before any arithmetic */
    jne fail
    CHECKFRAMEQ ARG_RAX, FRAME_RAX
    CHECKFRAMEQ ARG_RDI, FRAME_RDI
    CHECKFRAMEQ ARG_RSI, FRAME_RSI
    CHECKFRAMEQ ARG_RDX, FRAME_RDX
    CHECKFRAMEQ KEPT_RCX, FRAME_RCX
    CHECKFRAMEQ KEPT_R11, FRAME_R11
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

    /* Raise vector 0x30 once with interrupts enabled in kernel context. This
       nested event must enter through the kernel FRED entry point and return
       with ERETS before this outer syscall dispatch continues. Then arm one
       second self-IPI while IF is clear; it stays pending in the local APIC
       until ERETU restores user RFLAGS.IF and must reenter through the user
       FRED entry/ERETU path without disturbing the user state being checked. */
    mov $0x83f, %ecx              /* x2APIC self-IPI */
    mov $EXTERNAL_VECTOR, %eax
    xor %edx, %edx
    wrmsr
    sti
1:  cmpq $1, kernel_external_seen(%rip)
    je 2f
    pause
    jmp 1b                         /* self-IPI latency is architectural, not one NOP */
2:  cli
    mov $0x83f, %ecx
    mov $EXTERNAL_VECTOR, %eax
    xor %edx, %edx
    wrmsr
    ret

/* One external interrupt, either nested in the kernel-side syscall dispatch
 * or delivered to user context after the second self-IPI is armed. In both
 * cases the frame must retain FRED's exact event type, vector, event data,
 * privilege evidence and integer state; the user-side round trip is proven by
 * the unaltered user checks reaching the final syscall. */
external_event:
    cmpq $EXTERNAL_VECTOR, FRAME_VECTOR(%rbx)
    jne fail
    cmpq $1, FRAME_FRED(%rbx)
    jne fail
    cmpq $0, FRAME_ERROR(%rbx)
    jne fail
    cmpq $0, FRAME_FRED_EVENT_DATA(%rbx)
    jne fail
    testq $0x200, FRAME_RFLAGS(%rbx)  /* maskable delivery requires interrupted IF */
    je fail
    cmpq $1, FRAME_FROM_USER(%rbx)
    je external_from_user
    cmpq $0, FRAME_FROM_USER(%rbx)
    jne fail
    cmpq $KERNEL_CODE, FRAME_CS(%rbx)
    jne fail
    cmpq $KERNEL_DATA, FRAME_SS(%rbx)
    jne fail
    cmpq $2, %gs:8                    /* nested below the first syscall entry */
    jne fail
    mov FRAME_FRED_EVENT_INFO(%rbx), %rax
    movabs $FRED_NO_STI_MASK, %rcx
    and %rcx, %rax
    movabs $FRED_KERNEL_EXTERNAL_INFO, %rcx
    cmp %rcx, %rax
    jne fail
    mov FRAME_FRED_CS(%rbx), %rax
    movzwl %ax, %ecx
    cmp $KERNEL_CODE, %ecx
    jne fail
    shr $16, %rax
    and $3, %eax
    jne fail
    cmpq $0, kernel_external_seen(%rip)
    jne fail
    movq $1, kernel_external_seen(%rip)
    jmp external_done

external_from_user:
    cmpq $USER_CODE, FRAME_CS(%rbx)
    jne fail
    cmpq $USER_DATA, FRAME_SS(%rbx)
    jne fail
    cmpq $1, %gs:8                    /* user delivery is a first-level event */
    jne fail
    mov FRAME_FRED_EVENT_INFO(%rbx), %rax
    movabs $FRED_NO_STI_MASK, %rcx
    and %rcx, %rax
    movabs $FRED_USER_EXTERNAL_INFO, %rcx
    cmp %rcx, %rax
    jne fail
    mov FRAME_FRED_CS(%rbx), %rax
    movzwl %ax, %ecx
    cmp $USER_CODE, %ecx
    jne fail
    shr $16, %rax
    and $3, %eax
    jne fail
    cmpq $1, kernel_external_seen(%rip)
    jne fail
    cmpq $0, user_external_seen(%rip)
    jne fail
    movq $1, user_external_seen(%rip)

external_done:
    xor %eax, %eax
    xor %edx, %edx
    mov $0x80b, %ecx              /* x2APIC EOI */
    wrmsr
    ret

second_call_frame:
    cmpq $1, kernel_external_seen(%rip)
    jne fail
    cmpq $1, user_external_seen(%rip)
    jne fail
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
pass_string: .asciz "X64-FRED-ENTRY-USER-ROUNDTRIP\n"
fail_string: .asciz "X64-FRED-ENTRY-FAIL\n"
skip_string: .asciz "X64-FRED-ENTRY-UNSUPPORTED\n"

.balign 16
xmm0_before:  .quad 0x0123456789abcdef, 0xfedcba9876543210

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
    /* Identity-map the first 16 MiB with user-accessible 2 MiB pages. The
       harness runs before SMEP/SMAP composition; the user bit is what lets
       ring 3 execute and touch its own low-memory code and stack. */
    .quad 0x0000000000000087
    .quad 0x0000000000200087
    .quad 0x0000000000400087
    .quad 0x0000000000600087
    .quad 0x0000000000800087
    .quad 0x0000000000a00087
    .quad 0x0000000000c00087
    .quad 0x0000000000e00087
    .zero 4096 - 8 * 8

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
first_result_rax: .quad 0
second_expected_flags: .quad 0
kernel_external_seen: .quad 0
user_external_seen: .quad 0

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
user_shadow:
    .zero 8
