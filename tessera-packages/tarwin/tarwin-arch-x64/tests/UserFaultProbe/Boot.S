/* Bare-metal execution probe for x64 ring-3 exception entry and return.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * supplies only the machine state a Tarwin composition owns: flat segmentation
 * with a TSS for the ring transition, long-mode translation, the per-CPU
 * control block, the architectural IDT over Entry.S's vector thunks and one
 * first-user frame. The user thread then raises seven exact faults in order:
 * #DE, #BP, #UD, #GP, a read and a write page fault, and a final #UD whose
 * frame is the completion evidence. The measured paths are Entry.S's real
 * vector entry, frame construction, whole-state restore and IRET user return.
 *
 * Composition-owned dispatch validates every architectural frame word —
 * vector, error code, faulting RIP, CR2, user CS/SS/RSP/RFLAGS and every
 * integer register live at the fault — then advances the frame past the
 * faulting instruction. Resumption correctness is proven twice: dispatch
 * checks the next fault arrives in sequence with its own exact state, and the
 * user thread itself revalidates every preserved register after each resume.
 */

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
.equ FRAME_FRED, 192
.equ FRAME_ALLOC, 1408

.equ USER_CODE, 0x1b
.equ USER_DATA, 0x23
.equ TSS_SELECTOR, 0x28

/* Uniform distinctive values carried in every register the faults do not
 * consume as inputs, so dispatch and the resumed user thread can both prove
 * exact preservation without consulting one another. */
.equ SENT_RAX, 0xaa00000000000001
.equ SENT_RBX, 0xbb00000000000002
.equ SENT_RCX, 0xcc00000000000003
.equ SENT_RDX, 0xdd00000000000004
.equ SENT_RSI, 0x5100000000000005
.equ SENT_RDI, 0xd100000000000006
.equ SENT_RBP, 0xb900000000000007
.equ SENT_R8,  0x0800000000000008
.equ SENT_R9,  0x0900000000000009
.equ SENT_R10, 0x100000000000000a
.equ SENT_R11, 0x110000000000000b
.equ SENT_R12, 0x120000000000000c
.equ SENT_R13, 0x130000000000000d
.equ SENT_R14, 0x140000000000000e

.equ PF_READ_ADDR,  0x100000000       /* unmapped canonical user page */
.equ PF_WRITE_ADDR, 0x100001000

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

/* Compare one frame word against one memory-held constant in dispatch. */
.macro CHECKFRAMEM constant, offset
    mov \constant(%rip), %rax
    cmp %rax, \offset(%rbx)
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

    /* Publish the per-CPU block as the kernel GS base. iret_frame's return
       swapgs moves it into the kernel-GS MSR, where vector entry recovers it. */
    lea percpu(%rip), %rax
    mov %rax, %rdx
    shr $32, %rdx
    mov $0xc0000101, %ecx           /* IA32_GS_BASE */
    wrmsr

    /* Load the TSS. Ring-3 exceptions switch to its RSP0 for the first
       pushes before Entry.S moves onto the per-CPU exception stack. The
       descriptor's base bitfields are runtime arithmetic: cross-section
       link-time bitfield expressions cannot be assembled. */
    lea entry_stack_top(%rip), %rcx
    mov %rcx, tss+4(%rip)           /* RSP0 is the qword at TSS offset 4 */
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
    mov %rdx, gdt+40(%rip)
    shr $32, %rax
    mov %rax, gdt+48(%rip)          /* base bits 32...63, reserved zero */
    /* The GDTR the 32-bit entry loaded already addresses this memory, so the
       patched descriptor is what ltr reads; no table reload is needed. */
    mov $TSS_SELECTOR, %ax
    ltr %ax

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
    cmp $3, %rcx
    jne 2f
    movb $0xee, 5(%rdi)             /* #BP admits user software breakpoints at DPL 3 */
2:  shr $16, %rdx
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
    movq $0, FRAME_RAX(%rdi)
    movq $1, FRAME_FROM_USER(%rdi)

    lea syscall_stack_top(%rip), %rsi
    mov $user_tcb, %edx
    mov $user_shadow, %ecx
    jmp tarwin_x64_iret_frame

/* The user thread. Every fault loads the uniform sentinels, its own sequence
 * tag in r15 and its exact input registers, captures the live flags for
 * dispatch's comparison, faults, and on resumption revalidates the complete
 * preserved state before the next fault. A register compare uses the memory
 * form so no scratch register's own restoration goes unobserved.
 */
.macro LOAD_UNIFORM
    movabs $SENT_RBX, %rbx
    movabs $SENT_RBP, %rbp
    movabs $SENT_RSI, %rsi
    movabs $SENT_RDI, %rdi
    movabs $SENT_R8, %r8
    movabs $SENT_R9, %r9
    movabs $SENT_R10, %r10
    movabs $SENT_R11, %r11
    movabs $SENT_R12, %r12
    movabs $SENT_R13, %r13
    movabs $SENT_R14, %r14
.endm

.macro CHECK_UNIFORM
    cmpq sent_rbx(%rip), %rbx
    jne user_bad
    cmpq sent_rbp(%rip), %rbp
    jne user_bad
    cmpq sent_rsi(%rip), %rsi
    jne user_bad
    cmpq sent_rdi(%rip), %rdi
    jne user_bad
    cmpq sent_r8(%rip), %r8
    jne user_bad
    cmpq sent_r9(%rip), %r9
    jne user_bad
    cmpq sent_r10(%rip), %r10
    jne user_bad
    cmpq sent_r11(%rip), %r11
    jne user_bad
    cmpq sent_r12(%rip), %r12
    jne user_bad
    cmpq sent_r13(%rip), %r13
    jne user_bad
    cmpq sent_r14(%rip), %r14
    jne user_bad
.endm

.macro CHECK_SCRATCH_UNIFORM      /* rax, rcx and rdx carry no fault input */
    cmpq sent_rax(%rip), %rax
    jne user_bad
    cmpq sent_rcx(%rip), %rcx
    jne user_bad
    cmpq sent_rdx(%rip), %rdx
    jne user_bad
.endm

.macro LOAD_SCRATCH_UNIFORM
    movabs $SENT_RAX, %rax
    movabs $SENT_RCX, %rcx
    movabs $SENT_RDX, %rdx
.endm

.balign 16
user_entry:
    /* Fault 1: #DE, a divide by zero. eax/edx/ecx are its exact inputs. */
    movdqa xmm3_before(%rip), %xmm3
    xor %eax, %eax
    xor %edx, %edx
    xor %ecx, %ecx
    LOAD_UNIFORM
    mov $1, %r15
    pushfq
    popq expected_flags_de(%rip)
fault_de_insn:
    div %ecx                        /* 2 bytes: the frame resumes at +2 */
after_de:
    test %rax, %rax
    jne user_bad
    test %rcx, %rcx
    jne user_bad
    test %rdx, %rdx
    jne user_bad
    CHECK_UNIFORM
    cmpq tag_one(%rip), %r15
    jne user_bad
    /* The ordinary vector state survives the complete fault round trip. */
    movdqu %xmm3, xmm3_after(%rip)
    mov xmm3_after(%rip), %rax
    cmp xmm3_before(%rip), %rax
    jne user_bad
    mov xmm3_after+8(%rip), %rax
    cmp xmm3_before+8(%rip), %rax
    jne user_bad

    /* Fault 2: #BP. A trap: the frame RIP already addresses the next
       instruction, so dispatch skips nothing here. */
    LOAD_SCRATCH_UNIFORM
    LOAD_UNIFORM
    mov $2, %r15
    pushfq
    popq expected_flags_bp(%rip)
fault_bp_insn:
    int3
after_bp:
    CHECK_SCRATCH_UNIFORM
    CHECK_UNIFORM
    cmpq tag_two(%rip), %r15
    jne user_bad

    /* Fault 3: #UD. */
    LOAD_SCRATCH_UNIFORM
    LOAD_UNIFORM
    mov $3, %r15
    pushfq
    popq expected_flags_ud(%rip)
fault_ud_insn:
    ud2                             /* 2 bytes */
after_ud:
    CHECK_SCRATCH_UNIFORM
    CHECK_UNIFORM
    cmpq tag_three(%rip), %r15
    jne user_bad

    /* Fault 4: #GP. A control-register read is privileged at every IOPL. */
    LOAD_SCRATCH_UNIFORM
    LOAD_UNIFORM
    mov $4, %r15
    pushfq
    popq expected_flags_gp(%rip)
fault_gp_insn:
    mov %cr0, %rax                  /* 3 bytes; never completes in ring 3 */
after_gp:
    /* rax still carries its sentinel: the faulting read never wrote it. */
    CHECK_SCRATCH_UNIFORM
    CHECK_UNIFORM
    cmpq tag_four(%rip), %r15
    jne user_bad

    /* Fault 5: read page fault on an unmapped canonical user page. */
    movabs $PF_READ_ADDR, %rax
    movabs $SENT_RCX, %rcx
    movabs $SENT_RDX, %rdx
    LOAD_UNIFORM
    mov $5, %r15
    pushfq
    popq expected_flags_pfr(%rip)
fault_pfr_insn:
    movq (%rax), %rbx               /* 3 bytes; faults before writing rbx */
after_pfr:
    cmpq pf_read_constant(%rip), %rax
    jne user_bad
    cmpq sent_rcx(%rip), %rcx
    jne user_bad
    cmpq sent_rdx(%rip), %rdx
    jne user_bad
    CHECK_UNIFORM
    cmpq tag_five(%rip), %r15
    jne user_bad

    /* Fault 6: write page fault on a second unmapped user page. */
    movabs $PF_WRITE_ADDR, %rax
    movabs $SENT_RCX, %rcx
    movabs $SENT_RDX, %rdx
    LOAD_UNIFORM
    mov $6, %r15
    pushfq
    popq expected_flags_pfw(%rip)
fault_pfw_insn:
    movq %rbx, (%rax)               /* 3 bytes */
after_pfw:
    cmpq pf_write_constant(%rip), %rax
    jne user_bad
    cmpq sent_rcx(%rip), %rcx
    jne user_bad
    cmpq sent_rdx(%rip), %rdx
    jne user_bad
    CHECK_UNIFORM
    cmpq tag_six(%rip), %r15
    jne user_bad

    /* Fault 7: the completion token. Reaching this #UD with the end magic
       in every register is itself the proof that all six resumes restored
       the user thread exactly. */
    movabs $0xed0000000000000e, %rbx
    movabs $0xed0000000000000b, %rbp
    movabs $0xed0000000000000c, %r12
    LOAD_SCRATCH_UNIFORM
    movabs $SENT_RSI, %rsi
    movabs $SENT_RDI, %rdi
    movabs $SENT_R8, %r8
    movabs $SENT_R9, %r9
    movabs $SENT_R10, %r10
    movabs $SENT_R11, %r11
    movabs $SENT_R13, %r13
    movabs $SENT_R14, %r14
    mov $7, %r15
    pushfq
    popq expected_flags_end(%rip)
fault_end_insn:
    ud2
0:  hlt                             /* dispatch never resumes this frame */
    jmp 0b

user_bad:
    /* A user-detected mismatch is reported through one final distinctive
       fault: r15 zero is never a valid sequence tag. */
    xor %r15d, %r15d
    ud2
0:  hlt
    jmp 0b

/* Composition-owned synchronous dispatch. rbx is the frame pointer; every
 * register is restored from the frame on return, so scratch use here cannot
 * affect user state. Each fault's frame is validated against the exact
 * architectural evidence the vector carries, then the frame RIP advances
 * past the faulting instruction. The seventh fault is terminal evidence.
 */
.balign 16
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    mov %rdi, %rbx
    /* A first-level entry saves its frame on the per-CPU exception stack. */
    lea exception_stack_top(%rip), %rax
    cmp %rax, %rbx
    jae fail
    sub $8192, %rax
    cmp %rax, %rbx
    jb fail
    cmpq $1, %gs:8                    /* exception nesting depth */
    jne fail

    /* The shape every user fault frame shares. */
    cmpq $1, FRAME_FROM_USER(%rbx)
    jne fail
    cmpq $0, FRAME_FRED(%rbx)
    jne fail
    cmpq $USER_CODE, FRAME_CS(%rbx)
    jne fail
    cmpq $USER_DATA, FRAME_SS(%rbx)
    jne fail
    lea user_stack_top(%rip), %rax
    cmp %rax, FRAME_RSP(%rbx)
    jne fail

    /* Strict sequence: the r15 tag is the fault's ordinal. */
    incq fault_step(%rip)
    mov fault_step(%rip), %rax
    cmp %rax, FRAME_R15(%rbx)
    jne fail

    /* rsi names the same vector the frame carries. */
    mov FRAME_VECTOR(%rbx), %rax
    cmp %rax, %rsi
    jne fail

    cmpq $1, fault_step(%rip)
    je case_de
    cmpq $2, fault_step(%rip)
    je case_bp
    cmpq $3, fault_step(%rip)
    je case_ud
    cmpq $4, fault_step(%rip)
    je case_gp
    cmpq $5, fault_step(%rip)
    je case_pfr
    cmpq $6, fault_step(%rip)
    je case_pfw
    cmpq $7, fault_step(%rip)
    je case_end
    jmp fail

/* The uniform sentinel validation every ordinary fault frame passes. */
.macro CHECK_FRAME_UNIFORM
    CHECKFRAMEM sent_rbx, FRAME_RBX
    CHECKFRAMEM sent_rbp, FRAME_RBP
    CHECKFRAMEM sent_rsi, FRAME_RSI
    CHECKFRAMEM sent_rdi, FRAME_RDI
    CHECKFRAMEM sent_r8, FRAME_R8
    CHECKFRAMEM sent_r9, FRAME_R9
    CHECKFRAMEM sent_r10, FRAME_R10
    CHECKFRAMEM sent_r11, FRAME_R11
    CHECKFRAMEM sent_r12, FRAME_R12
    CHECKFRAMEM sent_r13, FRAME_R13
    CHECKFRAMEM sent_r14, FRAME_R14
.endm

.macro CHECK_FRAME_SCRATCH
    CHECKFRAMEM sent_rax, FRAME_RAX
    CHECKFRAMEM sent_rcx, FRAME_RCX
    CHECKFRAMEM sent_rdx, FRAME_RDX
.endm

/* Validate the frame's saved flags against the thread's own capture. A
 * fault's image carries RF (bit 16) set, the architectural resume evidence;
 * a trap's image is the exact live capture. Anything else is corruption. */
.macro CHECK_FRAME_FLAGS_FAULT slot
    mov \slot(%rip), %rax
    mov FRAME_RFLAGS(%rbx), %rdx
    xor %rdx, %rax
    cmp $0x10000, %rax
    jne fail
.endm
.macro CHECK_FRAME_FLAGS_TRAP slot
    mov \slot(%rip), %rax
    cmp %rax, FRAME_RFLAGS(%rbx)
    jne fail
.endm

.macro CHECK_FRAME_RIP label
    lea \label(%rip), %rax
    cmp %rax, FRAME_RIP(%rbx)
    jne fail
.endm

case_de:
    cmpq $0, FRAME_VECTOR(%rbx)
    jne fail
    cmpq $0, FRAME_ERROR(%rbx)
    jne fail
    CHECK_FRAME_RIP fault_de_insn
    cmpq $0, FRAME_RAX(%rbx)
    jne fail
    cmpq $0, FRAME_RCX(%rbx)
    jne fail
    cmpq $0, FRAME_RDX(%rbx)
    jne fail
    CHECK_FRAME_UNIFORM
    CHECK_FRAME_FLAGS_FAULT expected_flags_de
    addq $2, FRAME_RIP(%rbx)        /* past the div */
    ret

case_bp:
    cmpq $3, FRAME_VECTOR(%rbx)
    jne fail
    cmpq $0, FRAME_ERROR(%rbx)
    jne fail
    /* A trap: the frame RIP already addresses the instruction after int3. */
    CHECK_FRAME_RIP after_bp
    CHECK_FRAME_SCRATCH
    CHECK_FRAME_UNIFORM
    CHECK_FRAME_FLAGS_TRAP expected_flags_bp
    ret

case_ud:
    cmpq $6, FRAME_VECTOR(%rbx)
    jne fail
    cmpq $0, FRAME_ERROR(%rbx)
    jne fail
    CHECK_FRAME_RIP fault_ud_insn
    CHECK_FRAME_SCRATCH
    CHECK_FRAME_UNIFORM
    CHECK_FRAME_FLAGS_FAULT expected_flags_ud
    addq $2, FRAME_RIP(%rbx)        /* past the ud2 */
    ret

case_gp:
    cmpq $13, FRAME_VECTOR(%rbx)
    jne fail
    cmpq $0, FRAME_ERROR(%rbx)
    jne fail
    CHECK_FRAME_RIP fault_gp_insn
    CHECK_FRAME_SCRATCH
    CHECK_FRAME_UNIFORM
    CHECK_FRAME_FLAGS_FAULT expected_flags_gp
    addq $3, FRAME_RIP(%rbx)        /* past the control-register read */
    ret

case_pfr:
    cmpq $14, FRAME_VECTOR(%rbx)
    jne fail
    cmpq $4, FRAME_ERROR(%rbx)      /* not present, read, user */
    jne fail
    CHECK_FRAME_RIP fault_pfr_insn
    CHECKFRAMEM pf_read_constant, FRAME_RAX
    CHECKFRAMEM pf_read_constant, FRAME_CR2
    CHECKFRAMEM sent_rcx, FRAME_RCX
    CHECKFRAMEM sent_rdx, FRAME_RDX
    CHECK_FRAME_UNIFORM
    CHECK_FRAME_FLAGS_FAULT expected_flags_pfr
    addq $3, FRAME_RIP(%rbx)        /* past the faulting load */
    ret

case_pfw:
    cmpq $14, FRAME_VECTOR(%rbx)
    jne fail
    cmpq $6, FRAME_ERROR(%rbx)      /* not present, write, user */
    jne fail
    CHECK_FRAME_RIP fault_pfw_insn
    CHECKFRAMEM pf_write_constant, FRAME_RAX
    CHECKFRAMEM pf_write_constant, FRAME_CR2
    CHECKFRAMEM sent_rcx, FRAME_RCX
    CHECKFRAMEM sent_rdx, FRAME_RDX
    CHECK_FRAME_UNIFORM
    CHECK_FRAME_FLAGS_FAULT expected_flags_pfw
    addq $3, FRAME_RIP(%rbx)        /* past the faulting store */
    ret

case_end:
    cmpq $6, FRAME_VECTOR(%rbx)
    jne fail
    cmpq $0, FRAME_ERROR(%rbx)
    jne fail
    CHECK_FRAME_RIP fault_end_insn
    CHECKFRAMEM end_magic_rbx, FRAME_RBX
    CHECKFRAMEM end_magic_rbp, FRAME_RBP
    CHECKFRAMEM end_magic_r12, FRAME_R12
    CHECK_FRAME_SCRATCH
    CHECKFRAMEM sent_rsi, FRAME_RSI
    CHECKFRAMEM sent_rdi, FRAME_RDI
    CHECKFRAMEM sent_r8, FRAME_R8
    CHECKFRAMEM sent_r9, FRAME_R9
    CHECKFRAMEM sent_r10, FRAME_R10
    CHECKFRAMEM sent_r11, FRAME_R11
    CHECKFRAMEM sent_r13, FRAME_R13
    CHECKFRAMEM sent_r14, FRAME_R14
    CHECK_FRAME_FLAGS_FAULT expected_flags_end
    cmpq $0, %gs:8
    je fail                         /* nesting must still show this entry */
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
pass_string: .asciz "X64-USER-FAULT-ROUNDTRIP\n"
fail_string: .asciz "X64-USER-FAULT-FAIL\n"

.balign 8
sent_rax: .quad SENT_RAX
sent_rbx: .quad SENT_RBX
sent_rcx: .quad SENT_RCX
sent_rdx: .quad SENT_RDX
sent_rsi: .quad SENT_RSI
sent_rdi: .quad SENT_RDI
sent_rbp: .quad SENT_RBP
sent_r8:  .quad SENT_R8
sent_r9:  .quad SENT_R9
sent_r10: .quad SENT_R10
sent_r11: .quad SENT_R11
sent_r12: .quad SENT_R12
sent_r13: .quad SENT_R13
sent_r14: .quad SENT_R14
tag_one:   .quad 1
tag_two:   .quad 2
tag_three: .quad 3
tag_four:  .quad 4
tag_five:  .quad 5
tag_six:   .quad 6
pf_read_constant:  .quad PF_READ_ADDR
pf_write_constant: .quad PF_WRITE_ADDR
end_magic_rbx: .quad 0xed0000000000000e
end_magic_rbp: .quad 0xed0000000000000b
end_magic_r12: .quad 0xed0000000000000c

.balign 16
xmm3_before:  .quad 0x3f3f3f3f3f3f3f3f, 0xc0c0c0c0c0c0c0c0

.section .data,"aw",@progbits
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
    .zero 4096 - 8
.balign 4096
host_l2:
    /* Identity-map the first 16 MiB with user-accessible 2 MiB pages. The
       harness runs before SMEP/SMAP composition; the user bit is what lets
       ring 3 execute and touch its own low-memory code, data and stack. */
    .quad 0x0000000000000087
    .quad 0x0000000000200087
    .quad 0x0000000000400087
    .quad 0x0000000000600087
    .quad 0x0000000000800087
    .quad 0x0000000000a00087
    .quad 0x0000000000c00087
    .quad 0x0000000000e00087
    .zero 4096 - 8 * 8

.balign 8
idtr:
    .word 4095
    .quad idt

fault_step: .quad 0
expected_flags_de:  .quad 0
expected_flags_bp:  .quad 0
expected_flags_ud:  .quad 0
expected_flags_gp:  .quad 0
expected_flags_pfr: .quad 0
expected_flags_pfw: .quad 0
expected_flags_end: .quad 0
xmm3_after: .quad 0, 0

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
    .quad 0                         /* no entry speculation mitigations here */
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
    .zero 8
