/* Bare-metal QEMU execution probe for x64 APX machine state across the
 * complete extended context switch.
 *
 * QEMU's PVH entry starts this trusted harness in protected mode. The harness
 * supplies only composition-owned machine state: flat segmentation, long-mode
 * translation and XCR0's baseline-plus-APX component set where the processor
 * enumerates it. The measured objects are Entry.S's real extended context
 * switch and process-boundary form. R16...R31 are seeded and inspected only
 * through architectural standard-format XSAVE/XRSTOR images, so the probe does
 * not depend on assembler support for APX instruction encodings: nonzero
 * register state must survive every switch exactly, and a first-entered thread
 * must see the architectural all-zero initial state rather than stale bytes.
 */

.equ CONTEXT_SIZE, 1152
.equ STACK_SIZE, 8192
/* APX can be placed after the large AMX tile component on machines that
   expose both, so its CPUID offset is not bounded by the 8 KiB sufficient
   for AVX-512. */
.equ XSAVE_IMAGE_SIZE, 65536
.equ XSAVE_APX_MASK, 0x80007       /* x87|SSE|AVX plus component 19 */
.equ XSAVE_APX_COMPONENT_MASK, 0x80000
.equ XSTATE_BV_OFFSET, 512
.equ XCOMP_BV_OFFSET, 520
.equ APX_BYTES, 128
.equ APX_WORDS, 16

.section .text.entry,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld

    /* Positive evidence requires CPUID.(7,1):EDX[21] (APX_F) together with
       CPUID.(D,0):EAX[19], the XCR0 component that preserves R16...R31.
       Absence is bounded non-evidence; malformed component geometry on a CPU
       claiming the feature is a harness failure once long mode is running. */
    xor %edi, %edi
    xor %eax, %eax
    cpuid
    cmp $7, %eax
    jb 1f
    mov $7, %eax
    xor %ecx, %ecx
    cpuid
    test %eax, %eax               /* leaf 7 has subleaf 1 */
    je 1f
    mov $7, %eax
    mov $1, %ecx
    cpuid
    test $0x200000, %edx          /* CPUID.(7,1).EDX bit 21: APX_F */
    je 1f
    xor %eax, %eax
    cpuid
    cmp $0xd, %eax
    jb 1f
    mov $0xd, %eax
    xor %ecx, %ecx
    cpuid
    test $XSAVE_APX_COMPONENT_MASK, %eax
    je 1f
    mov $0xd, %eax
    mov $19, %ecx
    cpuid
    /* These stores execute in protected mode, where the byte encoding of
       RIP-relative addressing instead means an absolute disp32 operand. */
    mov %eax, apx_size
    mov %ebx, apx_offset
    jmp 2f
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
    xorl %ecx, %ecx               /* XCR0: x87, SSE, AVX and R16...R31 */
    movl $XSAVE_APX_MASK, %eax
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

/* Validate the callee-owned integer state of one side of a ping-pong. */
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

    /* CPUID.(D,19):EAX is the component size and EBX its standard-format
       offset. Tarwin's implementation is exact: 16 64-bit registers in one
       64-byte-aligned component after the fixed 832-byte baseline prefix and
       inside this probe's pinned images. */
    cmpl $APX_BYTES, apx_size(%rip)
    jne fail_harness
    mov apx_offset(%rip), %eax
    test $63, %eax
    jne fail_harness
    cmp $832, %eax
    jb fail_harness
    cmp $(XSAVE_IMAGE_SIZE - APX_BYTES), %eax
    ja fail_harness

    /* The incoming extended images are zero except for reset MXCSR at legacy
       byte 24. A zero XSTATE_BV makes standard-form XRSTOR initialize every
       requested component, including R16...R31. */
    movl $0x1f80, xsave_b+24(%rip)
    movl $0x1f80, xsave_c+24(%rip)
    lea context_b(%rip), %rdi
    lea stack_b_top(%rip), %rsi
    lea probe_thread(%rip), %rdx
    mov $0x61707831, %ecx
    xor %r8d, %r8d
    call tarwin_x64_context_init
    cmp $1, %eax
    jne fail_harness

    lea seed_apx_a(%rip), %rdi
    call seed_apx_state
    seed_integer_state 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555, 0x66666666

    lea context_a(%rip), %rdi
    lea context_b(%rip), %rsi
    lea xsave_a(%rip), %rdx
    lea xsave_b(%rip), %rcx
    mov $XSAVE_APX_MASK, %r8d
    call tarwin_x64_context_switch_xsave

    /* B's first switch back lands here. A's integer state and every one of
       R16...R31 must be exactly as they were before the first handoff. */
    cmpl $2, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555, 0x66666666
    lea seed_apx_a(%rip), %rdi
    call validate_apx_state

    movl $3, phase(%rip)
    lea context_a(%rip), %rdi
    lea context_b(%rip), %rsi
    lea xsave_a(%rip), %rdx
    lea xsave_b(%rip), %rcx
    mov $XSAVE_APX_MASK, %r8d
    call tarwin_x64_context_switch_xsave

    cmpl $4, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555, 0x66666666
    lea seed_apx_a(%rip), %rdi
    call validate_apx_state

    /* The complete APX handoff is proven before the privileged
       process-boundary experiment starts. */
    lea pass_message(%rip), %rsi
    call write_serial

    /* xsave_c's reset MXCSR was seeded before the ordinary experiment; only
       the integer machine context is initialized here. */
    lea context_c(%rip), %rdi
    lea stack_c_top(%rip), %rsi
    lea process_thread(%rip), %rdx
    mov $0x61707832, %ecx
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

    lea seed_apx_a(%rip), %rdi
    call seed_apx_state
    seed_integer_state 0x21212121, 0x23232323, 0x25252525, 0x27272727, 0x29292929, 0x2b2b2b2b

    lea context_a(%rip), %rdi
    lea context_c(%rip), %rsi
    lea xsave_a(%rip), %rdx
    lea xsave_c(%rip), %rcx
    mov $XSAVE_APX_MASK, %r8d
    call tarwin_x64_context_switch_process_xsave

    cmpl $6, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x21212121, 0x23232323, 0x25252525, 0x27272727, 0x29292929, 0x2b2b2b2b
    lea seed_apx_a(%rip), %rdi
    call validate_apx_state

    movl $7, phase(%rip)
    lea context_a(%rip), %rdi
    lea context_c(%rip), %rsi
    lea xsave_a(%rip), %rdx
    lea xsave_c(%rip), %rcx
    mov $XSAVE_APX_MASK, %r8d
    call tarwin_x64_context_switch_process_xsave

    cmpl $8, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x21212121, 0x23232323, 0x25252525, 0x27272727, 0x29292929, 0x2b2b2b2b
    lea seed_apx_a(%rip), %rdi
    call validate_apx_state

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
 * must produce all-zero R16...R31 state, not stale harness or image bytes. */
.balign 16
probe_thread:
    endbr64
    mov $0x61707831, %eax
    cmp %rax, %rdi
    jne fail_mismatch
    lea zero_apx(%rip), %rdi
    call validate_apx_state

    movl $2, phase(%rip)
    seed_integer_state 0x77777777, 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555
    lea seed_apx_b(%rip), %rdi
    call seed_apx_state

    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    lea xsave_b(%rip), %rdx
    lea xsave_a(%rip), %rcx
    mov $XSAVE_APX_MASK, %r8d
    call tarwin_x64_context_switch_xsave

    /* B resumes here after A's second switch. Every independently seeded
       extended register must survive the complete round trip. */
    cmpl $3, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x77777777, 0x11111111, 0x22222222, 0x33333333, 0x44444444, 0x55555555
    lea seed_apx_b(%rip), %rdi
    call validate_apx_state

    movl $4, phase(%rip)
    lea context_b(%rip), %rdi
    lea context_a(%rip), %rsi
    lea xsave_b(%rip), %rdx
    lea xsave_a(%rip), %rcx
    mov $XSAVE_APX_MASK, %r8d
    call tarwin_x64_context_switch_xsave
    jmp fail_mismatch              /* probe_thread is never resumed twice */

/* First entry for the process-boundary extended primitive. The IBPB and
 * return-stack overwrite prefix must leave the same complete APX handoff
 * exact. */
.balign 16
process_thread:
    endbr64
    mov $0x61707832, %eax
    cmp %rax, %rdi
    jne fail_mismatch
    lea zero_apx(%rip), %rdi
    call validate_apx_state

    movl $6, phase(%rip)
    seed_integer_state 0x32323232, 0x34343434, 0x36363636, 0x38383838, 0x3a3a3a3a, 0x3c3c3c3c
    lea seed_apx_b(%rip), %rdi
    call seed_apx_state

    lea context_c(%rip), %rdi
    lea context_a(%rip), %rsi
    lea xsave_c(%rip), %rdx
    lea xsave_a(%rip), %rcx
    mov $XSAVE_APX_MASK, %r8d
    call tarwin_x64_context_switch_process_xsave

    cmpl $7, phase(%rip)
    jne fail_mismatch
    validate_integer_state 0x32323232, 0x34343434, 0x36363636, 0x38383838, 0x3a3a3a3a, 0x3c3c3c3c
    lea seed_apx_b(%rip), %rdi
    call validate_apx_state

    movl $8, phase(%rip)
    lea context_c(%rip), %rdi
    lea context_a(%rip), %rsi
    lea xsave_c(%rip), %rdx
    lea xsave_a(%rip), %rcx
    mov $XSAVE_APX_MASK, %r8d
    call tarwin_x64_context_switch_process_xsave
    jmp fail_mismatch              /* process_thread is never resumed twice */

/* rdi names sixteen qwords. Copy them into the APX component of seed_image,
 * mark that component present in XSTATE_BV and make it the live register
 * state with the same standard-form XRSTOR mechanism the measured primitive
 * uses. */
.balign 16
seed_apx_state:
    mov apx_offset(%rip), %r10d
    lea seed_image(%rip), %r11
    lea (%r11,%r10), %rdx
    mov %rdi, %rsi
    mov $APX_WORDS, %ecx
1:  mov (%rsi), %rax
    mov %rax, (%rdx)
    add $8, %rsi
    add $8, %rdx
    dec %ecx
    jne 1b
    movq $0, XCOMP_BV_OFFSET(%r11)
    movq $XSAVE_APX_COMPONENT_MASK, XSTATE_BV_OFFSET(%r11)
    movl $0x1f80, 24(%r11)
    mov $XSAVE_APX_MASK, %eax
    xor %edx, %edx
    xrstor64 (%r11)
    ret

/* rdi names sixteen expected qwords. Save the live baseline-plus-APX state
 * into capture_image and compare exactly the APX component bytes. The capture
 * component is zeroed first because XSAVE's init optimization may omit a
 * component whose architectural value is zero; in that case the architectural
 * comparison is still against zero, never against stale capture bytes. */
.balign 16
validate_apx_state:
    mov apx_offset(%rip), %r10d
    lea capture_image(%rip), %r11
    lea (%r11,%r10), %r9
    xor %eax, %eax
    mov $APX_WORDS, %ecx
    mov %r9, %rdx
1:  mov %rax, (%rdx)
    add $8, %rdx
    dec %ecx
    jne 1b
    movq $0, XSTATE_BV_OFFSET(%r11)
    movq $0, XCOMP_BV_OFFSET(%r11)
    mov $XSAVE_APX_MASK, %eax
    xor %edx, %edx
    xsave64 (%r11)
    mov $APX_WORDS, %ecx
2:  mov (%r9), %rax
    cmp (%rdi), %rax
    jne fail_mismatch
    add $8, %r9
    add $8, %rdi
    dec %ecx
    jne 2b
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
seed_apx_a:
    .quad 0xa010000000000000, 0xa011000000000000, 0xa012000000000000, 0xa013000000000000
    .quad 0xa014000000000000, 0xa015000000000000, 0xa016000000000000, 0xa017000000000000
    .quad 0xa018000000000000, 0xa019000000000000, 0xa01a000000000000, 0xa01b000000000000
    .quad 0xa01c000000000000, 0xa01d000000000000, 0xa01e000000000000, 0xa01f000000000000
seed_apx_b:
    .quad 0xb010000000000000, 0xb011000000000000, 0xb012000000000000, 0xb013000000000000
    .quad 0xb014000000000000, 0xb015000000000000, 0xb016000000000000, 0xb017000000000000
    .quad 0xb018000000000000, 0xb019000000000000, 0xb01a000000000000, 0xb01b000000000000
    .quad 0xb01c000000000000, 0xb01d000000000000, 0xb01e000000000000, 0xb01f000000000000
zero_apx:
    .quad 0, 0, 0, 0, 0, 0, 0, 0
    .quad 0, 0, 0, 0, 0, 0, 0, 0
pass_message: .asciz "X64-APX-CONTEXT-EXACT\n"
process_pass_message: .asciz "X64-PROCESS-APX-CONTEXT-EXACT\n"
process_absent_message: .asciz "X64-PROCESS-APX-CONTEXT-ABSENT\n"
absent_message: .asciz "X64-APX-CONTEXT-ABSENT\n"
mismatch_message: .asciz "X64-APX-CONTEXT-MISMATCH\n"
harness_message: .asciz "X64-APX-CONTEXT-HARNESS-FAILED\n"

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
apx_size:
    .long 0
apx_offset:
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
seed_image: .zero XSAVE_IMAGE_SIZE
.balign 64
capture_image: .zero XSAVE_IMAGE_SIZE
.balign 8
phase: .zero 4
