/*
 * Bare-metal harness for the kernel floating-point bracket on aarch64
 * (Tarwin sections 8.1 rule 2 and 12.10 rule 2), run on QEMU's virt machine
 * at EL2 in the host regime (HCR_EL2.E2H and TGE), translation off.
 *
 * Probe.swift is the kernel here, compiled for general-purpose registers
 * only as kernel code is.  This file holds what such code cannot say: the
 * reset code, the memory, and the routines that put patterns in the vector
 * registers and read them back.  Semihosting is the harness exit path, not
 * kernel functionality.
 */
.arch armv8.5-a

.equ STACK_BYTES, 32768

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adrp x0, probe_stack_end
    add x0, x0, :lo12:probe_stack_end
    mov sp, x0
    mov x29, xzr
    /* HCR_EL2 = E2H | TGE | RW. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    isb
    /* CPTR_EL2 in its E2H form: FPEN = 0b11. */
    mov x0, #(3 << 20)
    msr cptr_el2, x0
    isb
    bl probe_main
    cbnz x0, probe_fail
    adrp x1, pass_message
    add x1, x1, :lo12:pass_message
    b report

/* void probe_fail(code): report "FAIL <code>" as two letters ('a' is 0),
 * the high and low four bits of the code, and stop. */
.balign 16
.globl probe_fail
probe_fail:
    msr daifset, #0xf
    adrp x1, fail_digits
    add x1, x1, :lo12:fail_digits
    and x2, x0, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #6]
    lsr x2, x0, #4
    and x2, x2, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #5]
report:
    mov x0, #4
    hlt #0xf000
    adrp x1, exit_block
    add x1, x1, :lo12:exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

.macro address_of name, symbol
.balign 16
.globl \name
\name:
    adrp x0, \symbol
    add x0, x0, :lo12:\symbol
    ret
.endm
address_of probe_vectors_address, tarwin_aarch64_vectors
address_of probe_percpu_address, probe_percpu
address_of probe_exception_stack_top, probe_exception_stack_end
address_of probe_stack_top, probe_stack_end
address_of probe_lane_address, probe_lane
address_of probe_scratch_address, probe_scratch

/* uint64_t probe_stack_pointer(void) */
.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    mov x0, sp
    ret


/* void probe_vector_load(seed, fpcr, fpsr): register n holds seed + n in
 * its low half and the complement in its high half; the control and status
 * registers hold what is given. */
.balign 16
.globl probe_vector_load
probe_vector_load:
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    add x9, x0, #\n
    mvn x10, x9
    fmov d\n, x9
    mov v\n\().d[1], x10
    .endr
    msr fpcr, x1
    msr fpsr, x2
    ret

/* uint64_t probe_vector_check(seed): 0 when every register holds what
 * probe_vector_load(seed, ...) put there, else one more than the number of
 * the first register that does not.  Changes no vector register. */
.balign 16
.globl probe_vector_check
probe_vector_check:
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    add x9, x0, #\n
    mvn x10, x9
    fmov x11, d\n
    mov x12, v\n\().d[1]
    mov x13, #(\n + 1)
    cmp x11, x9
    b.ne 9f
    cmp x12, x10
    b.ne 9f
    .endr
    mov x13, #0
9:  mov x0, x13
    ret

/* uint64_t probe_fpcr(void), probe_fpsr(void) */
.balign 16
.globl probe_fpcr
probe_fpcr:
    mrs x0, fpcr
    ret
.balign 16
.globl probe_fpsr
probe_fpsr:
    mrs x0, fpsr
    ret

/* uint64_t probe_vector_soak(seed, fpcr, fpsr, iterations): kernel vector
 * code.  Loads the pattern and then, `iterations` times, adds one to every
 * lane of every register and takes it off again, checking the pattern and
 * the control and status registers each time.  0, or nonzero as soon as
 * anything differs from what this code left there. */
.balign 16
.globl probe_vector_soak
probe_vector_soak:
    stp x29, x30, [sp, #-48]!
    mov x29, sp
    stp x19, x20, [sp, #16]
    stp x21, x22, [sp, #32]
    mov x19, x0
    mov x20, x1
    mov x21, x2
    mov x22, x3
    bl probe_vector_load
1:  mov x9, #1
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    fmov x10, d\n
    add x10, x10, x9
    mov v\n\().d[0], x10
    .endr
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    fmov x10, d\n
    sub x10, x10, x9
    mov v\n\().d[0], x10
    .endr
    mov x0, x19
    bl probe_vector_check
    cbnz x0, 9f
    mrs x9, fpcr
    cmp x9, x20
    b.ne 8f
    mrs x9, fpsr
    cmp x9, x21
    b.ne 8f
    subs x22, x22, #1
    b.ne 1b
    mov x0, #0
    b 9f
8:  mov x0, #64
9:  ldp x19, x20, [sp, #16]
    ldp x21, x22, [sp, #32]
    ldp x29, x30, [sp], #48
    ret

.section .rodata
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-KERNEL-FLOATING-POINT\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16384
probe_stack: .skip STACK_BYTES
probe_stack_end:
probe_exception_stack: .skip STACK_BYTES
probe_exception_stack_end:
.balign 16
probe_lane: .skip 4 * 528
probe_scratch: .skip 2 * 528
probe_percpu: .skip 128
