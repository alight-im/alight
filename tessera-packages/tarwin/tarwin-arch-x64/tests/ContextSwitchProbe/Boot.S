/* Bare-metal QEMU execution probe for the exact x64 machine-context primitive.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * supplies only the boot machine state a composition owns — flat segmentation,
 * long-mode translation and the baseline XCR0 — then performs the same exact
 * two-context ping-pong as the host probe. The measured object is Entry.S's
 * real context initialization, thread entry, integer callee-state save,
 * XSAVE/XRSTOR transition, stack continuation and repeated machine-context
 * switch. Where the processor enumerates IBPB, the same harness then executes
 * the real process-boundary form: its IBPB write, return-stack overwrite and
 * unchanged machine-state handoff. No privileged entry path is replaced with
 * a model.
 */

.equ CONTEXT_SIZE, 1152
.equ STACK_SIZE, 8192

/* The complete eager ordinary-vector file is sixteen architectural YMM
 * registers plus the x87/SSE control words. Storing and reloading every lane
 * in the harness is deliberate: the measured XSAVE transition must preserve
 * the whole file, not merely the low half of XMM0. */
.macro store_vector_file dst
    vmovdqu %ymm0, \dst+0(%rip)
    vmovdqu %ymm1, \dst+32(%rip)
    vmovdqu %ymm2, \dst+64(%rip)
    vmovdqu %ymm3, \dst+96(%rip)
    vmovdqu %ymm4, \dst+128(%rip)
    vmovdqu %ymm5, \dst+160(%rip)
    vmovdqu %ymm6, \dst+192(%rip)
    vmovdqu %ymm7, \dst+224(%rip)
    vmovdqu %ymm8, \dst+256(%rip)
    vmovdqu %ymm9, \dst+288(%rip)
    vmovdqu %ymm10, \dst+320(%rip)
    vmovdqu %ymm11, \dst+352(%rip)
    vmovdqu %ymm12, \dst+384(%rip)
    vmovdqu %ymm13, \dst+416(%rip)
    vmovdqu %ymm14, \dst+448(%rip)
    vmovdqu %ymm15, \dst+480(%rip)
.endm

.macro load_vector_file src
    vmovdqu \src+0(%rip), %ymm0
    vmovdqu \src+32(%rip), %ymm1
    vmovdqu \src+64(%rip), %ymm2
    vmovdqu \src+96(%rip), %ymm3
    vmovdqu \src+128(%rip), %ymm4
    vmovdqu \src+160(%rip), %ymm5
    vmovdqu \src+192(%rip), %ymm6
    vmovdqu \src+224(%rip), %ymm7
    vmovdqu \src+256(%rip), %ymm8
    vmovdqu \src+288(%rip), %ymm9
    vmovdqu \src+320(%rip), %ymm10
    vmovdqu \src+352(%rip), %ymm11
    vmovdqu \src+384(%rip), %ymm12
    vmovdqu \src+416(%rip), %ymm13
    vmovdqu \src+448(%rip), %ymm14
    vmovdqu \src+480(%rip), %ymm15
.endm

.macro seed_vector_state prefix
    load_vector_file \prefix\()_vector
    fldcw \prefix\()_fcw(%rip)
    ldmxcsr \prefix\()_mxcsr(%rip)
.endm

.macro validate_vector_state prefix
    store_vector_file actual_vector
    lea actual_vector(%rip), %rsi
    lea \prefix\()_vector(%rip), %rdi
    mov $64, %ecx
    call check_quadwords
    fnstcw actual_fcw(%rip)
    movzwl actual_fcw(%rip), %eax
    movzwl \prefix\()_fcw(%rip), %ecx
    cmp %ecx, %eax
    jne fail_mismatch
    stmxcsr actual_mxcsr(%rip)
    mov actual_mxcsr(%rip), %eax
    mov \prefix\()_mxcsr(%rip), %ecx
    cmp %ecx, %eax
    jne fail_mismatch
.endm

.macro validate_initial_vector_state
    store_vector_file actual_vector
    lea actual_vector(%rip), %rsi
    lea zero_vector(%rip), %rdi
    mov $64, %ecx
    call check_quadwords
    fnstcw actual_fcw(%rip)
    cmpw $0x37f, actual_fcw(%rip)
    jne fail_mismatch
    stmxcsr actual_mxcsr(%rip)
    cmpl $0x1f80, actual_mxcsr(%rip)
    jne fail_mismatch
.endm

/* Validate the callee-owned integer state and complete eager vector state
 * seeded by the first context before either of its continuations. */
.macro validate_a_state
    cmp $0x11111111, %rbx
    jne fail_mismatch
    cmp $0x22222222, %rbp
    jne fail_mismatch
    cmp $0x33333333, %r12
    jne fail_mismatch
    cmp $0x44444444, %r13
    jne fail_mismatch
    cmp $0x55555555, %r14
    jne fail_mismatch
    cmp $0x66666666, %r15
    jne fail_mismatch
    validate_vector_state seed
.endm

.macro validate_process_a_state
    cmp $0x21212121, %rbx
    jne fail_mismatch
    cmp $0x23232323, %rbp
    jne fail_mismatch
    cmp $0x25252525, %r12
    jne fail_mismatch
    cmp $0x27272727, %r13
    jne fail_mismatch
    cmp $0x29292929, %r14
    jne fail_mismatch
    cmp $0x2b2b2b2b, %r15
    jne fail_mismatch
    validate_vector_state process_a
.endm

.macro validate_process_c_state
    cmp $0x32323232, %rbx
    jne fail_mismatch
    cmp $0x34343434, %rbp
    jne fail_mismatch
    cmp $0x36363636, %r12
    jne fail_mismatch
    cmp $0x38383838, %r13
    jne fail_mismatch
    cmp $0x3a3a3a3a, %r14
    jne fail_mismatch
    cmp $0x3c3c3c3c, %r15
    jne fail_mismatch
    validate_vector_state process_c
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

    /* Initialize the incoming context with this probe's entry function and
       exact argument. A zero token is the architectural non-CET handoff. */
    lea context_b(%rip), %rdi
    lea stack_b_top(%rip), %rsi
    lea probe_thread(%rip), %rdx
    mov $0x5f3759df, %ecx
    xor %r8d, %r8d
    call tarwin_x64_context_init
    cmp $1, %eax
    jne fail_harness

    seed_vector_state seed
    mov $0x11111111, %ebx
    mov $0x22222222, %ebp
    mov $0x33333333, %r12d
    mov $0x44444444, %r13d
    mov $0x55555555, %r14d
    mov $0x66666666, %r15d

    lea context_a(%rip), %rdi
    lea context_b(%rip), %rsi
    call tarwin_x64_context_switch

    /* This continuation is reached only by the second exact primitive call
       in probe_thread. The first thread must have run, the outgoing integer
       state must return exactly, and XSAVE must restore the seeded vector. */
    cmpl $2, phase(%rip)
    jne fail_mismatch
    validate_a_state

    /* Resume B once. Its continuation must preserve B's independently seeded
       state and switch back a second time, proving this is a repeatable
       machine-context primitive rather than a one-way entry trampoline. */
    movl $3, phase(%rip)
    lea context_a(%rip), %rdi
    lea context_b(%rip), %rsi
    call tarwin_x64_context_switch

    cmpl $4, phase(%rip)
    jne fail_mismatch
    validate_a_state

    /* Ordinary machine-context execution is proven before the privileged
       process-boundary experiment starts. */
    lea pass_message(%rip), %rsi
    call write_serial

    /* Initialize a third thread for the process-boundary form. Its entry is
       independent of the completed ordinary ping-pong because B's final
       continuation deliberately remains a never-resume fault. */
    lea context_c(%rip), %rdi
    lea stack_c_top(%rip), %rsi
    lea process_thread(%rip), %rdx
    mov $0x5f3759e0, %ecx
    xor %r8d, %r8d
    call tarwin_x64_context_init
    cmp $1, %eax
    jne fail_harness

    /* IBPB is architectural conditional evidence: Intel enumerates it in
       CPUID.(7,0):EDX[26], AMD in CPUID.80000008:EBX[12]. Absence is bounded
       non-evidence; executing WRMSR without enumeration would be a harness
       fault rather than a machine-state test. */
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 10f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $(1 << 26), %edx
    jne 11f
10: mov $0x80000000, %eax
    cpuid
    cmp $0x80000008, %eax
    jb process_absent
    mov $0x80000008, %eax
    cpuid
    test $(1 << 12), %ebx
    je process_absent
11:

    seed_vector_state process_a
    mov $0x21212121, %ebx
    mov $0x23232323, %ebp
    mov $0x25252525, %r12d
    mov $0x27272727, %r13d
    mov $0x29292929, %r14d
    mov $0x2b2b2b2b, %r15d

    lea context_a(%rip), %rdi
    lea context_c(%rip), %rsi
    call tarwin_x64_context_switch_process

    cmpl $6, phase(%rip)
    jne fail_mismatch
    validate_process_a_state

    movl $7, phase(%rip)
    lea context_a(%rip), %rdi
    lea context_c(%rip), %rsi
    call tarwin_x64_context_switch_process

    cmpl $8, phase(%rip)
    jne fail_mismatch
    validate_process_a_state

    lea process_pass_message(%rip), %rsi
    call write_serial
    jmp finish_success

process_absent:
    lea process_absent_message(%rip), %rsi
    call write_serial

finish_success:
    mov $0x10, %eax                 /* isa-debug-exit, status 33 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* First entry through tarwin_x64_thread_entry. The architecture primitive
 * passes the initialized argument in rdi, starts from initialized vector
 * state, and must be able to switch back while its callee registers differ. */
.balign 16
probe_thread:
    endbr64
    mov $0x5f3759df, %eax
    cmp %rax, %rdi
    jne fail_mismatch
    validate_initial_vector_state

    movl $2, phase(%rip)
    mov $0x77777777, %ebx
    mov $0x11111111, %ebp
    mov $0x22222222, %r12d
    mov $0x33333333, %r13d
    mov $0x44444444, %r14d
    mov $0x55555555, %r15d
    seed_vector_state replacement

    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    call tarwin_x64_context_switch

    /* B resumes here after A's second switch. The state saved above must be
       exact even though it differs from A's state in every checked lane. */
    cmpl $3, phase(%rip)
    jne fail_mismatch
    cmp $0x77777777, %rbx
    jne fail_mismatch
    cmp $0x11111111, %rbp
    jne fail_mismatch
    cmp $0x22222222, %r12
    jne fail_mismatch
    cmp $0x33333333, %r13
    jne fail_mismatch
    cmp $0x44444444, %r14
    jne fail_mismatch
    cmp $0x55555555, %r15
    jne fail_mismatch
    validate_vector_state replacement

    movl $4, phase(%rip)
    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    call tarwin_x64_context_switch
    jmp fail_mismatch              /* probe_thread is never resumed twice */

/* First entry for the process-boundary primitive. The same exact machine
 * state must survive the IBPB and return-stack overwrite prefix; neither
 * predictor operation is allowed to disturb integer, vector, stack or
 * continuation state. */
.balign 16
process_thread:
    endbr64
    mov $0x5f3759e0, %eax
    cmp %rax, %rdi
    jne fail_mismatch
    validate_initial_vector_state

    movl $6, phase(%rip)
    mov $0x32323232, %ebx
    mov $0x34343434, %ebp
    mov $0x36363636, %r12d
    mov $0x38383838, %r13d
    mov $0x3a3a3a3a, %r14d
    mov $0x3c3c3c3c, %r15d
    seed_vector_state process_c

    lea context_c(%rip), %rdi
    lea context_a(%rip), %rsi
    call tarwin_x64_context_switch_process

    cmpl $7, phase(%rip)
    jne fail_mismatch
    validate_process_c_state

    movl $8, phase(%rip)
    lea context_c(%rip), %rdi
    lea context_a(%rip), %rsi
    call tarwin_x64_context_switch_process
    jmp fail_mismatch              /* process_thread is never resumed twice */

fail_mismatch:
    lea mismatch_message(%rip), %rsi
    call write_serial
    mov phase(%rip), %eax
    cmp $9, %eax
    ja 1f
    add $'0', %al
    jmp 2f
1:  mov $'?', %al
2:  mov %al, phase_digit(%rip)
    lea phase_message(%rip), %rsi
    call write_serial
    mov $0x11, %eax                 /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail_harness:
    lea harness_message(%rip), %rsi
    call write_serial
    mov $0x11, %eax                 /* isa-debug-exit, status 35 */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

/* rsi names ecx qwords to compare against rdi. Only caller-owned integer
 * registers are scratch here; vector state remains live evidence. */
check_quadwords:
    mov (%rsi), %rax
    cmp (%rdi), %rax
    jne fail_mismatch
    add $8, %rsi
    add $8, %rdi
    dec %ecx
    jne check_quadwords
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

/* Composition-owned symbols referenced by the complete privileged object.
   Thread exit is unreachable because this probe switches away permanently;
   every such path is still a harness fault if reached. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    jmp fail_harness
.globl tarwin_kernel_thread_exit
.globl tarwin_x64_thread_work
tarwin_x64_thread_work:
tarwin_kernel_thread_exit:
    jmp fail_harness
.globl tarwin_x64_exception_dispatch
tarwin_x64_exception_dispatch:
    jmp fail_harness

.section .rodata,"a",@progbits
.balign 32
/* Every register carries the same nonzero pattern so omission of any one
 * architectural register is observable; the two contexts differ in every
 * lane. The upper two qwords are the AVX-only high lanes. */
seed_vector:
    .rept 16
    .quad 0x1357246801020304, 0x2468135705060708
    .quad 0x91a2b3c4090a0b0c, 0xa1b2c3d40d0e0f10
    .endr
replacement_vector:
    .rept 16
    .quad 0xcafe010213572468, 0xcafe030424681357
    .quad 0xcafe050691a2b3c4, 0xcafe0708a1b2c3d4
    .endr
process_a_vector:
    .rept 16
    .quad 0x2a2b010213572468, 0x2c2d030424681357
    .quad 0x2e2f050691a2b3c4, 0x30310708a1b2c3d4
    .endr
process_c_vector:
    .rept 16
    .quad 0x4a4b010213572468, 0x4c4d030424681357
    .quad 0x4e4f050691a2b3c4, 0x50510708a1b2c3d4
    .endr
zero_vector:
    .zero 512
.balign 4
seed_mxcsr: .long 0x7f80
replacement_mxcsr: .long 0x5f80
process_a_mxcsr: .long 0x3f80
process_c_mxcsr: .long 0x7f80
seed_fcw: .word 0x027f
replacement_fcw: .word 0x017f
process_a_fcw: .word 0x037f
process_c_fcw: .word 0x007f
pass_message: .asciz "X64-CONTEXT-SWITCH-EXACT\n"
process_pass_message: .asciz "X64-PROCESS-CONTEXT-EXACT\n"
process_absent_message: .asciz "X64-PROCESS-CONTEXT-ABSENT\n"
mismatch_message: .asciz "X64-CONTEXT-SWITCH-MISMATCH\n"
harness_message: .asciz "X64-CONTEXT-SWITCH-HARNESS-FAILED\n"

.section .data,"aw",@progbits
.balign 8
phase_message: .ascii "X64-CONTEXT-SWITCH-PHASE-"
phase_digit: .byte '0'
    .byte 10, 0
.balign 8
gdt:
    .quad 0
    .quad 0x00af9a000000ffff      /* 0x08: flat 64-bit kernel code */
    .quad 0x00cf92000000ffff      /* 0x10: flat kernel data */
gdtr:
    .word 23
    .long gdt

.balign 4096
host_l4:
    .quad host_l3 + 0x3
    .zero 4096 - 8
.balign 4096
host_l3:
    .quad host_l2 + 0x3
    .zero 4096 - 8
.balign 4096
host_l2:
    /* Identity-map the first 16 MiB with writable 2 MiB pages. */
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
.balign 16
    .zero 8192
harness_stack_top:

.balign 64
context_a: .zero CONTEXT_SIZE
.balign 64
context_b: .zero CONTEXT_SIZE
.balign 64
context_c: .zero CONTEXT_SIZE
.balign 16
stack_b: .zero STACK_SIZE
stack_b_top:
.balign 16
stack_c: .zero STACK_SIZE
stack_c_top:
.balign 32
actual_vector: .zero 512
actual_mxcsr: .zero 4
actual_fcw: .zero 2
.balign 8
phase: .zero 4
