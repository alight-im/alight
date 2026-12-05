/* Bare-metal QEMU execution probe for the complete x64 eager-vector
 * machine-context primitive.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * supplies only composition-owned machine state: flat segmentation, long-mode
 * translation and the complete AVX-512 XCR0 component set where the processor
 * enumerates it. The measured object is Entry.S's real extended context
 * initialization-independent switch: integer callee-state handoff, standard
 * XSAVE/XRSTOR of the baseline and AVX-512 component set, first-entry initial
 * vector state, stack continuation and a repeated two-context ping-pong.
 * Where IBPB is enumerated, it then executes the process-boundary extended
 * form, proving the prediction-barrier prefix preserves the same complete
 * machine-state handoff.
 */

.equ CONTEXT_SIZE, 1152
.equ STACK_SIZE, 8192
.equ XSAVE_IMAGE_SIZE, 8192
.equ XSAVE_AVX512_MASK, 0xe7

/* rsi and rdi name two vectors of ecx qwords. Any difference is primitive
 * evidence failure; the exact lane is visible in the serial trace position
 * only while debugging, so all failures share the same externally visible
 * refusal. */
.section .text.entry,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld

    /* The positive half of this probe requires AVX-512F and every XSAVE
       component the extended switch saves. Absence is bounded non-evidence;
       presence with a wrong xsetbv or XSAVE transition must fail loudly. */
    xor %edi, %edi
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 1f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test $0x10000, %ebx           /* CPUID.(7,0).EBX bit 16: AVX512F */
    jz 1f
    mov $0xd, %eax
    xor %ecx, %ecx
    cpuid
    and $XSAVE_AVX512_MASK, %eax
    cmp $XSAVE_AVX512_MASK, %eax
    je 2f
1:  mov $1, %edi
2:  mov %edi, feature_absent

    lgdt gdtr
    movl $host_l4, %eax
    movl %eax, %cr3
    movl %cr4, %eax
    orl $0x40620, %eax            /* PAE, OSFXSR, OSXMMEXCPT and OSXSAVE */
    movl %eax, %cr4
    test %edi, %edi
    jne 3f
    xorl %ecx, %ecx               /* XCR0: x87, SSE, AVX and all AVX-512 state */
    movl $XSAVE_AVX512_MASK, %eax
    xorl %edx, %edx
    xsetbv
3:  movl $0xc0000080, %ecx        /* IA32_EFER */
    rdmsr
    orl $0x901, %eax              /* SCE, LME and NXE */
    wrmsr
    movl %cr0, %eax
    andl $~4, %eax                /* EM clear */
    orl $0x80010023, %eax         /* PE, MP, NE, WP and PG */
    movl %eax, %cr0
    ljmp $8, $long_entry

.code64

/* Validate the callee-owned integer state and complete vector file seeded
 * by one side of the ping-pong. */
.macro validate_integer_state rbxv, rbpv, r12v, r13v, r14v, r15v
    cmp $\rbxv, %rbx
    jne fail_mismatch
    cmp $\rbpv, %rbp
    jne fail_mismatch
    cmp $\r12v, %r12
    jne fail_mismatch
    cmp $\r13v, %r13
    jne fail_mismatch
    cmp $\r14v, %r14
    jne fail_mismatch
    cmp $\r15v, %r15
    jne fail_mismatch
.endm

.macro seed_integer_state rbxv, rbpv, r12v, r13v, r14v, r15v
    mov $\rbxv, %ebx
    mov $\rbpv, %ebp
    mov $\r12v, %r12d
    mov $\r13v, %r13d
    mov $\r14v, %r14d
    mov $\r15v, %r15d
.endm

.macro seed_vector_state z0, z31, kvalue
    vmovdqa64 \z0(%rip), %zmm0
    vmovdqa64 \z31(%rip), %zmm31
    kmovw \kvalue(%rip), %k1
.endm

.macro validate_zmm expected, actual
    lea \actual(%rip), %rsi
    lea \expected(%rip), %rdi
    mov $8, %ecx
    call check_words
.endm

.macro validate_vector_state z0, z31, kvalue
    vmovdqa64 %zmm0, actual_zmm0(%rip)
    vmovdqa64 %zmm31, actual_zmm31(%rip)
    validate_zmm \z0, actual_zmm0
    validate_zmm \z31, actual_zmm31
    kmovw %k1, %eax
    movzwl \kvalue(%rip), %ecx
    cmp %ecx, %eax
    jne fail_mismatch
.endm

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

    cmpl $0, feature_absent(%rip)
    jne feature_absent_exit

    /* Initialize the incoming thread context. The separate extended XSAVE
       images are zero except for reset MXCSR at legacy byte 24: zero
       XSTATE_BV initializes every component, while standard-form XRSTOR still
       consumes MXCSR from memory even when the SSE component bit is clear. */
    movl $0x1f80, xsave_b+24(%rip)
    movl $0x1f80, xsave_c+24(%rip)
    lea context_b(%rip), %rdi
    lea stack_b_top(%rip), %rsi
    lea probe_thread(%rip), %rdx
    mov $0x5f3759df, %ecx
    xor %r8d, %r8d
    call tarwin_x64_context_init
    cmp $1, %eax
    jne fail_harness

    seed_vector_state seed_zmm0_a, seed_zmm31_a, seed_k_a
    seed_integer_state 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555, 0x66666666

    lea context_a(%rip), %rdi
    lea context_b(%rip), %rsi
    lea xsave_a(%rip), %rdx
    lea xsave_b(%rip), %rcx
    mov $XSAVE_AVX512_MASK, %r8d
    call tarwin_x64_context_switch_xsave

    /* B's first switch back lands here. A's callee integer state, ZMM0,
       ZMM31 and opmask state must all be exactly as they were before the
       first extended XSAVE handoff. */
    cmpl $2, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555, 0x66666666
    validate_vector_state seed_zmm0_a, seed_zmm31_a, seed_k_a

    movl $3, phase(%rip)
    lea context_a(%rip), %rdi
    lea context_b(%rip), %rsi
    lea xsave_a(%rip), %rdx
    lea xsave_b(%rip), %rcx
    mov $XSAVE_AVX512_MASK, %r8d
    call tarwin_x64_context_switch_xsave

    cmpl $4, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555, 0x66666666
    validate_vector_state seed_zmm0_a, seed_zmm31_a, seed_k_a

    /* The complete extended primitive is proven before the privileged
       process-boundary experiment starts. */
    lea pass_message(%rip), %rsi
    call write_serial

    /* xsave_c's reset MXCSR was seeded before the ordinary experiment; only
       the integer machine context is initialized here. */
    lea context_c(%rip), %rdi
    lea stack_c_top(%rip), %rsi
    lea process_thread(%rip), %rdx
    mov $0x5f3759e0, %ecx
    xor %r8d, %r8d
    call tarwin_x64_context_init
    cmp $1, %eax
    jne fail_harness

    /* Intel enumerates IBPB in CPUID.(7,0):EDX[26], AMD in
       CPUID.80000008:EBX[12]. Absence is bounded non-evidence. */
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

    seed_vector_state seed_zmm0_a, seed_zmm31_a, seed_k_a
    seed_integer_state 0x21212121, 0x23232323, 0x25252525, 0x27272727, 0x29292929, 0x2b2b2b2b

    lea context_a(%rip), %rdi
    lea context_c(%rip), %rsi
    lea xsave_a(%rip), %rdx
    lea xsave_c(%rip), %rcx
    mov $XSAVE_AVX512_MASK, %r8d
    call tarwin_x64_context_switch_process_xsave

    cmpl $6, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x21212121, 0x23232323, 0x25252525, 0x27272727, 0x29292929, 0x2b2b2b2b
    validate_vector_state seed_zmm0_a, seed_zmm31_a, seed_k_a

    movl $7, phase(%rip)
    lea context_a(%rip), %rdi
    lea context_c(%rip), %rsi
    lea xsave_a(%rip), %rdx
    lea xsave_c(%rip), %rcx
    mov $XSAVE_AVX512_MASK, %r8d
    call tarwin_x64_context_switch_process_xsave

    cmpl $8, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x21212121, 0x23232323, 0x25252525, 0x27272727, 0x29292929, 0x2b2b2b2b
    validate_vector_state seed_zmm0_a, seed_zmm31_a, seed_k_a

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

/* First entry through tarwin_x64_thread_entry. The first complete XRSTOR
 * must produce initial ZMM/opmask state, not stale harness or image bytes. */
.balign 16
probe_thread:
    endbr64
    mov $0x5f3759df, %eax
    cmp %rax, %rdi
    jne fail_mismatch
    validate_vector_state zero_zmm0, zero_zmm31, zero_k

    movl $2, phase(%rip)
    seed_integer_state 0x77777777, 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555
    seed_vector_state seed_zmm0_b, seed_zmm31_b, seed_k_b

    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    lea xsave_b(%rip), %rdx
    lea xsave_a(%rip), %rcx
    mov $XSAVE_AVX512_MASK, %r8d
    call tarwin_x64_context_switch_xsave

    /* B resumes here after A's second switch. Every independently seeded
       lane must survive the complete round trip. */
    cmpl $3, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x77777777, 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555
    validate_vector_state seed_zmm0_b, seed_zmm31_b, seed_k_b

    movl $4, phase(%rip)
    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    lea xsave_b(%rip), %rdx
    lea xsave_a(%rip), %rcx
    mov $XSAVE_AVX512_MASK, %r8d
    call tarwin_x64_context_switch_xsave
    jmp fail_mismatch              /* probe_thread is never resumed twice */

/* First entry for the process-boundary extended primitive. The IBPB and
 * return-stack overwrite prefix must leave the complete integer and eager
 * AVX-512 handoff exact. */
.balign 16
process_thread:
    endbr64
    mov $0x5f3759e0, %eax
    cmp %rax, %rdi
    jne fail_mismatch
    validate_vector_state zero_zmm0, zero_zmm31, zero_k

    movl $6, phase(%rip)
    seed_integer_state 0x32323232, 0x34343434, 0x36363636, 0x38383838, 0x3a3a3a3a, 0x3c3c3c3c
    seed_vector_state seed_zmm0_b, seed_zmm31_b, seed_k_b

    lea context_c(%rip), %rdi
    lea context_a(%rip), %rsi
    lea xsave_c(%rip), %rdx
    lea xsave_a(%rip), %rcx
    mov $XSAVE_AVX512_MASK, %r8d
    call tarwin_x64_context_switch_process_xsave

    cmpl $7, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x32323232, 0x34343434, 0x36363636, 0x38383838, 0x3a3a3a3a, 0x3c3c3c3c
    validate_vector_state seed_zmm0_b, seed_zmm31_b, seed_k_b

    movl $8, phase(%rip)
    lea context_c(%rip), %rdi
    lea context_a(%rip), %rsi
    lea xsave_c(%rip), %rdx
    lea xsave_a(%rip), %rcx
    mov $XSAVE_AVX512_MASK, %r8d
    call tarwin_x64_context_switch_process_xsave
    jmp fail_mismatch              /* process_thread is never resumed twice */

/* ecx qwords at rsi must equal ecx qwords at rdi. */
.balign 16
check_words:
1:  mov (%rsi), %rax
    cmp (%rdi), %rax
    jne fail_mismatch
    add $8, %rsi
    add $8, %rdi
    dec %ecx
    jne 1b
    ret

feature_absent_exit:
    lea absent_message(%rip), %rsi
    call write_serial
    mov $0x10, %eax                 /* same bounded exit; the marker decides */
    mov $0xf4, %dx
    out %eax, (%dx)
0:  hlt
    jmp 0b

fail_mismatch:
    lea mismatch_message(%rip), %rsi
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

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start

.section .rodata,"a",@progbits
.balign 64
seed_zmm0_a:
    .quad 0x1100000000000001, 0x1100000000000002, 0x1100000000000003, 0x1100000000000004
    .quad 0x1100000000000005, 0x1100000000000006, 0x1100000000000007, 0x1100000000000008
seed_zmm31_a:
    .quad 0x3100000000000001, 0x3100000000000002, 0x3100000000000003, 0x3100000000000004
    .quad 0x3100000000000005, 0x3100000000000006, 0x3100000000000007, 0x3100000000000008
seed_zmm0_b:
    .quad 0x1200000000000001, 0x1200000000000002, 0x1200000000000003, 0x1200000000000004
    .quad 0x1200000000000005, 0x1200000000000006, 0x1200000000000007, 0x1200000000000008
seed_zmm31_b:
    .quad 0x3200000000000001, 0x3200000000000002, 0x3200000000000003, 0x3200000000000004
    .quad 0x3200000000000005, 0x3200000000000006, 0x3200000000000007, 0x3200000000000008
zero_zmm0:
    .quad 0, 0, 0, 0, 0, 0, 0, 0
zero_zmm31:
    .quad 0, 0, 0, 0, 0, 0, 0, 0
.balign 8
seed_k_a: .word 0x5aa5
seed_k_b: .word 0xa55a
zero_k: .word 0
pass_message: .asciz "X64-VECTOR-CONTEXT-EXACT\n"
process_pass_message: .asciz "X64-PROCESS-VECTOR-CONTEXT-EXACT\n"
process_absent_message: .asciz "X64-PROCESS-VECTOR-CONTEXT-ABSENT\n"
absent_message: .asciz "X64-VECTOR-CONTEXT-ABSENT\n"
mismatch_message: .asciz "X64-VECTOR-CONTEXT-MISMATCH\n"
harness_message: .asciz "X64-VECTOR-CONTEXT-HARNESS-FAILED\n"

.section .data,"aw",@progbits
.balign 8
gdt:
    .quad 0
    .quad 0x00af9a000000ffff      /* 0x08: flat 64-bit kernel code */
    .quad 0x00cf92000000ffff      /* 0x10: flat kernel data */
gdtr:
    .word 23
    .long gdt
feature_absent:
    .long 0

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
.balign 64
xsave_a: .zero XSAVE_IMAGE_SIZE
.balign 64
xsave_b: .zero XSAVE_IMAGE_SIZE
.balign 64
xsave_c: .zero XSAVE_IMAGE_SIZE
.balign 64
actual_zmm0: .zero 64
.balign 64
actual_zmm31: .zero 64
.balign 8
phase: .zero 4
