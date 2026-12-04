/*
 * Bare-metal harness for Tarwin's x64 kernel floating-point bracket (Tarwin
 * sections 8.1 rule 2 and 12.10 rule 2), run on QEMU.
 *
 * The image is linked in the upper half and loaded at physical addresses.
 * QEMU enters through PVH in 32-bit protected mode; this file establishes
 * long mode with the first 128 MiB mapped at their physical addresses and at
 * the kernel's upper-half addresses, turns on the processor state the
 * kernel's exception path saves, and continues in Probe.swift at its linked
 * address.  The vector code below is the only code of the image that touches
 * a vector or x87 register besides the port's own save and restore; the
 * serial port and the debug exit device are the harness's reporting path,
 * not kernel functionality.
 */
.equ PROBE_OFFSET, 0xffff800000000000
.equ STACK_BYTES, 32768
.equ LANE_FRAMES, 4
.equ FRAME_BYTES, 4096            /* room for any frame the machine may need */

.section .note.Xen,"a",@note
.p2align 2
.long 4,4,18
.asciz "Xen"
.long _start - PROBE_OFFSET

.section .text.boot,"ax",@progbits
.code32
.balign 16
.globl _start
_start:
    cli
    cld
    /* The machine's legacy interrupt controllers reset unmasked, with the
     * interval timer on vector 8.  Tarwin uses the local APIC only. */
    movb $0xff, %al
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
    orl $0x900, %eax              /* LME and NXE; the kernel's code sets SCE */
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
    mov $7, %eax                  /* XCR0: x87, SSE and AVX */
    xor %edx, %edx
    xsetbv
    /* And the AVX-512 components on a machine that has all three, so the
     * bracket is held to the wider frame there. */
    mov $0xd, %eax
    xor %ecx, %ecx
    cpuid
    and $0xe0, %eax
    cmp $0xe0, %eax
    jne 1f
    xor %ecx, %ecx
    mov $0xe7, %eax
    xor %edx, %edx
    xsetbv
    movb $1, probe_wide(%rip)
1:
    movabs $high_entry, %rax
    jmp *%rax

.balign 16
high_entry:
    lea probe_stack_end(%rip), %rsp
    xor %ebp, %ebp
    lidt empty_idtr(%rip)         /* an exception before the kernel's IDT is a triple fault */
    call probe_main
    test %rax, %rax
    jnz probe_fail_code
    lea pass_message(%rip), %rdi
    call probe_write
    mov $0x10, %eax               /* isa-debug-exit, status 33 */
    jmp probe_exit

/* void probe_fail(code): report a failure from anywhere and stop. */
.balign 16
.globl probe_fail
probe_fail:
    endbr64
    cli
    mov %rdi, %rax
/* rax = failure number: report "FAIL <two letters>" and stop. */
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

/* void probe_unexpected(vector, rip): an exception the probe has no use
 * for.  Reports "TRAP <vector> <rip>" in hexadecimal and stops. */
.balign 16
.globl probe_unexpected
probe_unexpected:
    endbr64
    cli
    lea trap_digits(%rip), %r8
    lea 5(%r8), %r9
    mov %rdi, %rax
    mov $4, %ecx
    call 5f
    lea 10(%r8), %r9
    mov %rsi, %rax
    mov $16, %ecx
    call 5f
    mov %r8, %rdi
    call probe_write
    mov $0x11, %eax
    jmp probe_exit
/* The low `ecx` hexadecimal digits of rax, most significant first, at r9. */
5:  lea hex_digits(%rip), %r10
6:  dec %ecx
    mov %rax, %rdx
    and $0xf, %edx
    mov (%r10,%rdx), %dl
    mov %dl, (%r9,%rcx)
    shr $4, %rax
    test %ecx, %ecx
    jnz 6b
    ret

/* void probe_write(const char *text): a NUL-terminated line to COM1. */
probe_write:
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

.macro address_of name, symbol
.balign 16
.globl \name
\name:
    endbr64
    lea \symbol(%rip), %rax
    ret
.endm
address_of probe_vector_stubs_address, tarwin_x64_vector_stub_base
address_of probe_syscall_entry_address, tarwin_x64_syscall_entry
address_of probe_percpu_address, probe_percpu
address_of probe_exception_stack_top, probe_exception_stack_end
address_of probe_stack_top, probe_stack_end
address_of probe_gdt_address, probe_gdt
address_of probe_tss_address, probe_tss
address_of probe_idt_address, probe_idt
address_of probe_pointer_address, probe_pointer
address_of probe_lane_address, probe_lane
address_of probe_scratch_address, probe_scratch

/* uint64_t probe_wide_vectors(void): whether the AVX-512 components were
 * enabled at boot. */
.balign 16
.globl probe_wide_vectors
probe_wide_vectors:
    endbr64
    movzbl probe_wide(%rip), %eax
    ret

.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    endbr64
    mov %rsp, %rax
    ret

/* The registers a bracket covers hold a recognizable pattern: quarter k of
 * vector register n holds seed + 8n + k.  On a machine without AVX-512 that
 * is quarters 0 to 3 of YMM0 to YMM15; with it, quarters 0 to 7 of ZMM0 to
 * ZMM31, and mask register n holds the low 16 bits of seed + n.  The wide
 * path uses EVEX encodings only: a VEX instruction would clear the upper
 * half of the register it writes. */
.macro pattern_words n, quarters:vararg
    lea 8 * \n(%rdi), %rax
    .irp k, \quarters
    mov %rax, 8 * \k(%rsp)
    inc %rax
    .endr
.endm
.macro pattern_compare n, mismatch, quarters:vararg
    lea 8 * \n(%rdi), %rax
    .irp k, \quarters
    cmp %rax, 8 * \k(%rsp)
    jne \mismatch
    inc %rax
    .endr
.endm

/* void probe_vector_load(seed, mxcsr, x87 control word): the pattern in
 * every vector register, the seed as the one value of the x87 stack, and
 * MXCSR and the x87 control word as given. */
.balign 16
.globl probe_vector_load
probe_vector_load:
    endbr64
    sub $72, %rsp
    fninit
    mov %rdx, (%rsp)
    fldcw (%rsp)
    mov %rdi, (%rsp)
    fildll (%rsp)
    mov %esi, (%rsp)
    ldmxcsr (%rsp)
    cmpb $0, probe_wide(%rip)
    jne 2f
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    pattern_words \n, 0, 1, 2, 3
    vmovdqu (%rsp), %ymm\n
    .endr
    jmp 3f
2:  .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    pattern_words \n, 0, 1, 2, 3, 4, 5, 6, 7
    vmovdqu64 (%rsp), %zmm\n
    .endr
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7
    lea \n(%rdi), %eax
    kmovw %eax, %k\n
    .endr
3:  add $72, %rsp
    ret

/* uint64_t probe_vector_check(seed): 0 when every vector register and the
 * x87 stack hold what probe_vector_load(seed, ...) left; otherwise the
 * number of the first vector register that differs plus one, 40 for a mask
 * register and 41 for the x87 stack. */
.balign 16
.globl probe_vector_check
probe_vector_check:
    endbr64
    sub $72, %rsp
    cmpb $0, probe_wide(%rip)
    jne 2f
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    mov $\n + 1, %edx
    vmovdqu %ymm\n, (%rsp)
    pattern_compare \n, 9f, 0, 1, 2, 3
    .endr
    jmp 3f
2:  .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    mov $\n + 1, %edx
    vmovdqu64 %zmm\n, (%rsp)
    pattern_compare \n, 9f, 0, 1, 2, 3, 4, 5, 6, 7
    .endr
    mov $40, %edx
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7
    lea \n(%rdi), %eax
    movzwl %ax, %eax
    kmovw %k\n, %ecx
    cmp %eax, %ecx
    jne 9f
    .endr
3:  mov $41, %edx
    fnstsw %ax
    and $0x3800, %eax             /* one value on the stack: TOP is 7 */
    cmp $0x3800, %eax
    jne 9f
    fld %st(0)
    fistpll (%rsp)
    cmp %rdi, (%rsp)
    jne 9f
    xor %edx, %edx
9:  mov %edx, %eax
    add $72, %rsp
    ret

/* uint64_t probe_mxcsr(void) */
.balign 16
.globl probe_mxcsr
probe_mxcsr:
    endbr64
    push $0
    stmxcsr (%rsp)
    pop %rax
    ret

/* uint64_t probe_x87_control(void) */
.balign 16
.globl probe_x87_control
probe_x87_control:
    endbr64
    push $0
    fnstcw (%rsp)
    pop %rax
    ret

/* uint64_t probe_x87_status(void) */
.balign 16
.globl probe_x87_status
probe_x87_status:
    endbr64
    xor %eax, %eax
    fnstsw %ax
    ret

/* uint64_t probe_vector_soak(seed, mxcsr, x87 control word, iterations):
 * kernel vector code.  Loads the pattern and then, `iterations` times, adds
 * one to every quarter of every register and takes it off again, checking
 * the pattern, MXCSR and the x87 control word each time.  0, or nonzero as
 * soon as anything differs from what this code left there. */
.balign 16
.globl probe_vector_soak
probe_vector_soak:
    endbr64
    push %rbx
    push %r12
    push %r13
    push %r14
    push %r15
    mov %rdi, %rbx
    mov %rsi, %r12
    mov %rdx, %r13
    mov %rcx, %r14
    call probe_vector_load
1:  cmpb $0, probe_wide(%rip)
    jne 2f
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    vpaddq probe_ones(%rip), %ymm\n, %ymm\n
    .endr
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15
    vpsubq probe_ones(%rip), %ymm\n, %ymm\n
    .endr
    jmp 3f
2:  .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    vpaddq probe_ones(%rip), %zmm\n, %zmm\n
    .endr
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    vpsubq probe_ones(%rip), %zmm\n, %zmm\n
    .endr
3:
    mov %rbx, %rdi
    call probe_vector_check
    test %rax, %rax
    jnz 9f
    call probe_mxcsr
    cmp %rax, %r12
    jne 8f
    call probe_x87_control
    cmp %rax, %r13
    jne 8f
    dec %r14
    jnz 1b
    xor %eax, %eax
    jmp 9f
8:  mov $64, %eax
9:  pop %r15
    pop %r14
    pop %r13
    pop %r12
    pop %rbx
    ret

.section .rodata,"a",@progbits
pass_message: .asciz "X64-KERNEL-FLOATING-POINT\n"
hex_digits: .ascii "0123456789abcdef"
.balign 64
probe_ones: .quad 1, 1, 1, 1, 1, 1, 1, 1
.balign 8
boot_gdt:
    .quad 0
    .quad 0x00af9b000000ffff      /* 0x08: flat 64-bit code */
    .quad 0x00cf93000000ffff      /* 0x10: flat data */
boot_gdtr:
    .word 23
    .long boot_gdt - PROBE_OFFSET
empty_idtr:
    .word 0
    .quad 0

.section .data,"aw",@progbits
.balign 8
fail_digits: .asciz "FAIL aa\n"
trap_digits: .asciz "TRAP 0000 0000000000000000\n"
probe_wide: .byte 0
/* The first 128 MiB with 2 MiB pages, at virtual address zero and at
 * PROBE_OFFSET. */
.balign 4096
boot_l4:
    .quad boot_l3 - PROBE_OFFSET + 3
    .zero 255 * 8
    .quad boot_l3 - PROBE_OFFSET + 3
    .zero 255 * 8
.balign 4096
boot_l3:
    .quad boot_l2 - PROBE_OFFSET + 3
    .zero 4096 - 8
.balign 4096
boot_l2:
.set frame, 0
.rept 64
    .quad frame + 0x83
    .set frame, frame + 0x200000
.endr
    .zero 4096 - 64 * 8

.section .bss,"aw",@nobits
.balign 4096
probe_stack: .zero STACK_BYTES
probe_stack_end:
probe_exception_stack: .zero STACK_BYTES
probe_exception_stack_end:
.balign 4096
probe_idt: .zero 4096
.balign 64
probe_percpu: .zero 128
probe_gdt: .zero 64
probe_tss: .zero 128
probe_pointer: .zero 16
/* The lane's frames, and two more for the probe's own snapshots. */
.balign 64
probe_lane: .zero LANE_FRAMES * FRAME_BYTES
probe_scratch: .zero 2 * FRAME_BYTES
