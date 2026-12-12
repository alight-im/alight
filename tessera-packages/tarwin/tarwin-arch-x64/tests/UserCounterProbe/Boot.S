/*
 * Bare-metal harness for Tarwin's x64 user timestamp-counter access probe.
 *
 * The image is linked in the upper half and loaded at physical addresses.
 * QEMU enters through PVH in 32-bit protected mode; this file establishes
 * long mode, a user low-memory alias, segmentation with a TSS, the per-CPU
 * control block, the architectural IDT over Entry.S's real vector entries,
 * architectural SYSCALL MSRs and one first-user frame. Probe.swift performs
 * the measured production CPUID evidence decode and CR4.TSD publication;
 * the user thread below executes RDTSC at ring 3 across closed, granted and
 * revoked access states. Dispatch is composition-owned harness evidence: it
 * recognizes the two exact privileged-instruction frames, rewrites those
 * frames to their architectural continuation, publishes state transitions by
 * calling Probe.swift, and proves every publication changes exactly CR4.TSD.
 */

.equ PROBE_OFFSET, 0xffff800000000000
.equ STACK_BYTES, 32768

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
.equ FRAME_CR2, 176
.equ FRAME_FROM_USER, 184
.equ FRAME_ALLOC, 1408
.equ SYSCALL_VECTOR, 256

.equ USER_CODE, 0x1b
.equ USER_DATA, 0x23
.equ TSS_SELECTOR, 0x28
.equ CR4_TSD, 4
.equ PROBE_ABSENT, 77

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start - PROBE_OFFSET

/* A linked upper-half label's low identity-alias address. The image bytes
 * are the same bytes in either half, and RIP-relative references inside the
 * user thread keep their linked displacements because code and data move by
 * the same offset. */
.macro LOW_ADDRESS label, out
    lea \label(%rip), \out
    movabs $PROBE_OFFSET, %r11
    sub %r11, \out
.endm

.section .text.boot,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld
    movb $0xff, %al               /* no legacy PIC interrupt may surprise the probe */
    outb %al, $0x21
    outb %al, $0xa1
    lgdt boot_gdtr - PROBE_OFFSET
    movl $(boot_l4 - PROBE_OFFSET), %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x40620, %eax            /* PAE, OSFXSR, OSXMMEXCPT and OSXSAVE */
    movl %eax, %cr4
    movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x901, %eax              /* SCE, LME and NXE */
    wrmsr
    movl %cr0, %eax
    andl $0xfffffff3, %eax        /* no EM, no TS */
    orl $0x80010023, %eax         /* PE, MP, NE, WP and PG */
    movl %eax, %cr0
    ljmp $8, $(long_entry - PROBE_OFFSET)

.code64
.balign 16
long_entry:
    movw $16, %ax
    movw %ax, %ds
    movw %ax, %es
    movw %ax, %ss
    movw %ax, %fs
    movw %ax, %gs
    xor %ecx, %ecx
    mov $7, %eax                  /* XCR0: x87, SSE and AVX state for Entry.S */
    xor %edx, %edx
    xsetbv
    movabs $high_entry, %rax
    jmp *%rax

.balign 16
high_entry:
    lea probe_stack_end(%rip), %rsp
    xor %ebp, %ebp

    /* Publish the per-CPU block as the kernel GS base. iret_frame's return
       swapgs moves it into the kernel-GS MSR, where syscall and vector entry
       recover it. */
    lea percpu(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0xc0000101, %ecx           /* IA32_GS_BASE */
    wrmsr

    /* Ring-3 exceptions enter through the TSS's RSP0 before Entry.S moves to
       the per-CPU exception stack. Patch the runtime base into the two-word
       64-bit TSS descriptor; the table memory itself was already named by the
       GDTR loaded in protected mode. */
    lea entry_stack_top(%rip), %rcx
    mov %rcx, tss+4(%rip)
    lea tss(%rip), %rax
    mov $103, %rdx                  /* limit: the 104-byte architectural TSS */
    mov %rax, %rcx
    and $0xffff, %rcx
    shl $16, %rcx
    or %rcx, %rdx                   /* base bits 0...15 */
    mov %rax, %rcx
    shr $16, %rcx
    and $0xff, %rcx
    shl $32, %rcx
    or %rcx, %rdx                   /* base bits 16...23 */
    mov $0x89, %rcx
    shl $40, %rcx
    or %rcx, %rdx                   /* present, available 64-bit TSS */
    mov %rax, %rcx
    shr $24, %rcx
    and $0xff, %rcx
    shl $56, %rcx
    or %rcx, %rdx                   /* base bits 24...31 */
    mov %rdx, boot_gdt+40(%rip)
    shr $32, %rax
    mov %rax, boot_gdt+48(%rip)     /* base bits 32...63, reserved zero */
    mov $TSS_SELECTOR, %ax
    ltr %ax

    /* Construct every architectural vector entry over the production vector
       stubs. Only #GP is expected in this probe; every other vector is still
       exact entry evidence and reaches the same failing dispatch boundary. */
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
    movb $0x8e, 5(%rdi)             /* present 64-bit interrupt gate */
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

    /* Decode live feature evidence and start from the production-published
       closed counter state. Result 77 is the probe's bounded absent-machine
       boundary; zero admits the user phase. */
    call probe_main
    cmp $PROBE_ABSENT, %rax
    je machine_absent
    test %rax, %rax
    jnz probe_fail_code

    /* First-user frame in the exact X64TrapLayout form. The user thread runs
       through the low identity alias so its RIP, stack and RIP-relative data
       references are ordinary user addresses; the same physical image remains
       linked and executed as kernel code in the upper half. */
    lea initial_frame(%rip), %rdi
    LOW_ADDRESS user_entry, %rax
    mov %rax, FRAME_RIP(%rdi)
    movq $0x2, FRAME_RFLAGS(%rdi)   /* user interrupts stay masked in this probe */
    movq $USER_CODE, FRAME_CS(%rdi)
    movq $USER_DATA, FRAME_SS(%rdi)
    LOW_ADDRESS user_stack_top, %rax
    mov %rax, FRAME_RSP(%rdi)
    movq $SYSCALL_VECTOR, FRAME_VECTOR(%rdi)
    movq $1, FRAME_FROM_USER(%rdi)

    lea syscall_stack_top(%rip), %rsi
    lea user_tcb(%rip), %rdx
    lea user_shadow(%rip), %rcx
    jmp tarwin_x64_iret_frame

/* The user thread. A closed CR4.TSD state must trap on the first RDTSC. The
 * first syscall asks dispatch for the exact production grant; a successful
 * return means publication readback already matched. Two RDTSC instructions
 * then retire at ring 3 and their raw values are written to harness memory.
 * The second syscall revokes the grant, and the final RDTSC must trap again.
 * If an expected trap does not happen the thread makes a syscall with a bad
 * command, which dispatch treats as terminal failure evidence.
 */
.balign 16
user_entry:
user_first_closed_rdtsc:
    rdtsc
    movabs $0xbad0c0de00000001, %rdi
    syscall
user_after_first_closed_fault:
    mov $1, %rdi                    /* publish the process counter grant */
    syscall
user_after_enable_call:
user_enabled_rdtsc_first:
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, user_tsc_first(%rip)
    movabs $0x5243540000000001, %rcx
    mov %rcx, user_first_retired(%rip)
user_enabled_rdtsc_second:
    rdtsc
    shl $32, %rdx
    or %rdx, %rax
    mov %rax, user_tsc_second(%rip)
    movabs $0x5243540000000002, %rcx
    mov %rcx, user_second_retired(%rip)
    mov $2, %rdi                    /* revoke the process counter grant */
    syscall
user_after_disable_call:
user_second_closed_rdtsc:
    rdtsc
    movabs $0xbad0c0de00000002, %rdi
    syscall
user_after_second_closed_fault:
    mov $3, %rdi                    /* every exact transition completed */
    syscall
user_after_final_call:
0:  hlt
    jmp 0b

/* Composition-owned synchronous dispatch for this probe. rbx names the exact
 * frame the production entry built. Every register is restored from that
 * frame on a normal return, so harness scratch use cannot affect user state.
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
    cmpq $1, %gs:8                    /* exception nesting depth */
    jne fail
    cmpq $1, FRAME_FROM_USER(%rbx)
    jne fail
    cmpq $USER_CODE, FRAME_CS(%rbx)
    jne fail
    cmpq $USER_DATA, FRAME_SS(%rbx)
    jne fail
    cmpq $SYSCALL_VECTOR, FRAME_VECTOR(%rbx)
    je syscall_dispatch
    cmpq $13, FRAME_VECTOR(%rbx)
    je general_protection_dispatch
    jmp fail

general_protection_dispatch:
    cmpq $0, FRAME_ERROR(%rbx)
    jne fail
    LOW_ADDRESS user_first_closed_rdtsc, %rax
    cmp %rax, FRAME_RIP(%rbx)
    je first_closed_fault
    LOW_ADDRESS user_second_closed_rdtsc, %rax
    cmp %rax, FRAME_RIP(%rbx)
    je second_closed_fault
    jmp fail

first_closed_fault:
    LOW_ADDRESS user_after_first_closed_fault, %rax
    mov %rax, FRAME_RIP(%rbx)
    ret

second_closed_fault:
    LOW_ADDRESS user_after_second_closed_fault, %rax
    mov %rax, FRAME_RIP(%rbx)
    ret

syscall_dispatch:
    cmpq $0, FRAME_ERROR(%rbx)
    jne fail
    LOW_ADDRESS user_after_enable_call, %rax
    cmp %rax, FRAME_RIP(%rbx)
    je enable_request
    LOW_ADDRESS user_after_disable_call, %rax
    cmp %rax, FRAME_RIP(%rbx)
    je disable_request
    LOW_ADDRESS user_after_final_call, %rax
    cmp %rax, FRAME_RIP(%rbx)
    je final_request
    jmp fail

enable_request:
    cmpq $1, FRAME_RDI(%rbx)
    jne fail
    mov %cr4, %rax
    mov %rax, before_transition_cr4(%rip)
    call probe_publish_grant
    cmp $1, %rax
    jne fail
    mov before_transition_cr4(%rip), %rcx
    mov %cr4, %rax
    xor %rcx, %rax
    cmp $CR4_TSD, %rax                /* exactly TSD changed; every foreign CR4 owner survived */
    jne fail
    mov %cr4, %rax
    test $CR4_TSD, %eax
    jnz fail                          /* grant means the inverse bit is clear */
    ret

disable_request:
    cmpq $2, FRAME_RDI(%rbx)
    jne fail
    /* Reaching this control transfer is direct execution evidence that both
       ring-3 RDTSC instructions above retired: there is no harness branch
       around them. Exact sideband retirement tokens make that control-flow
       evidence independent of whatever raw counter values the machine happens
       to return; the raw samples themselves are never converted into time. */
    movabs $0x5243540000000001, %rax
    cmp %rax, user_first_retired(%rip)
    jne fail
    movabs $0x5243540000000002, %rax
    cmp %rax, user_second_retired(%rip)
    jne fail
    mov %cr4, %rax
    mov %rax, before_transition_cr4(%rip)
    call probe_publish_disabled
    cmp $1, %rax
    jne fail
    mov before_transition_cr4(%rip), %rcx
    mov %cr4, %rax
    xor %rcx, %rax
    cmp $CR4_TSD, %rax                /* exactly TSD changed back */
    jne fail
    mov %cr4, %rax
    test $CR4_TSD, %eax
    jz fail                           /* closure means the inverse bit is set */
    ret

final_request:
    cmpq $3, FRAME_RDI(%rbx)
    jne fail
    mov %cr4, %rax
    test $CR4_TSD, %eax
    jz fail
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax                 /* isa-debug-exit, status 33 */
    jmp probe_exit

machine_absent:
    lea absent_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax                 /* absent machine evidence is not a failure */
    jmp probe_exit

/* void probe_fail(code): report a failure from anywhere and stop. */
.balign 16
.globl probe_fail
probe_fail:
    endbr64
    cli
    mov %rdi, %rax
probe_fail_code:
    lea fail_digits(%rip), %rdi
    mov %eax, %edx
    and $0xf, %edx
    add $'a', %edx
    mov %dl, 6(%rdi)
    shr $4, %eax
    and $0xf, %eax
    add $'a', %eax
    mov %al, 5(%rdi)
    call probe_write
    mov $0x11, %eax               /* isa-debug-exit, status 35 */
probe_exit:
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail:
    mov $0x40, %rdi
    jmp probe_fail

/* void probe_write(const char *text): a NUL-terminated line to COM1. */
.balign 16
.globl probe_write
probe_write:
    endbr64
    mov %rdi, %rsi
1:  mov $0x3fd, %dx
2:  in (%dx), %al
    test $0x20, %al
    jz 2b
    lodsb
    test %al, %al
    jz 3f
    mov $0x3f8, %dx
    out %al, (%dx)
    jmp 1b
3:  ret

/* Thread work is outside this probe; reaching it is terminal harness failure. */
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
    jmp fail

.section .rodata,"a",@progbits
pass_message: .asciz "X64-USER-COUNTER\n"
absent_message: .asciz "X64-USER-COUNTER-ABSENT\n"
.balign 8
boot_gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit kernel code */
    .quad 0x00cf93000000ffff      /* 0x10: flat kernel data */
    .quad 0x00affa000000ffff      /* 0x18: flat 64-bit user code */
    .quad 0x00cff2000000ffff      /* 0x20: flat user data */
    .quad 0                       /* 0x28/0x30: runtime patched TSS */
    .quad 0
boot_gdtr:
    .word 55
    .long boot_gdt - PROBE_OFFSET

.section .data,"aw",@progbits
.balign 8
fail_digits: .asciz "FAIL aa\n"
.balign 8
idtr:
    .word 4095
    .quad idt
before_transition_cr4:
    .quad 0
user_tsc_first:
    .quad 0
user_tsc_second:
    .quad 0
user_first_retired:
    .quad 0
user_second_retired:
    .quad 0

/* The first 128 MiB are mapped twice: the low half is the user alias and the
 * upper half is the kernel's supervisor image. This mirrors the probe-only
 * user harnesses while keeping the production kernel objects at their linked
 * upper-half addresses. */
.balign 4096
boot_l4:
    .quad low_l3 - PROBE_OFFSET + 3
    .zero 255 * 8
    .quad high_l3 - PROBE_OFFSET + 3
    .zero 255 * 8
.balign 4096
low_l3:
    .quad low_l2 - PROBE_OFFSET + 3
    .zero 4096 - 8
.balign 4096
high_l3:
    .quad high_l2 - PROBE_OFFSET + 3
    .zero 4096 - 8
.balign 4096
low_l2:
.set frame, 0
.rept 64
    .quad frame + 0x87              /* user-accessible 2 MiB identity alias */
    .set frame, frame + 0x200000
.endr
    .zero 4096 - 64 * 8
.balign 4096
high_l2:
.set frame, 0
.rept 64
    .quad frame + 0x83              /* supervisor 2 MiB kernel map */
    .set frame, frame + 0x200000
.endr
    .zero 4096 - 64 * 8

.balign 8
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

.balign 8
tss:
    .zero 104

.section .bss,"aw",@nobits
.balign 4096
probe_stack: .zero STACK_BYTES
probe_stack_end:

.balign 64
    .zero 8192
entry_stack_top:

.balign 64
    .zero 8192
exception_stack_top:

.balign 64
    .zero 8192
syscall_stack_top:

.balign 16
    .zero 8192
user_stack_top:

.balign 16
idt:
    .zero 4096

.balign 64
initial_frame:
    .zero FRAME_ALLOC

.balign 64
user_tcb:
    .zero 64
user_shadow:
    .zero 8
