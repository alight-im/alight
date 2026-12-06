/*
 * Bare-metal harness for Tarwin's rv64 instruction-meter counter probe.
 *
 * The firmware (Monitor.S) enters `_start` on hart 0 in S-mode with
 * satp = 0, as section 6.6 hands the kernel a hart. The image is linked in
 * the upper half and loaded at physical addresses. `_start` maps the
 * gigabyte the image is in at its physical address and at the kernel's
 * upper-half address and continues in Probe.swift at its linked address.
 *
 * The trap vector here is the harness's own, not the kernel's trap entry:
 * what the probe proves is counter ownership, direct hpmcounter reading and
 * exact user-mode inhibition, not trap routing. One fast path completes the
 * user workload's ecall; every other trap is fatal evidence. The SBI console
 * and reset calls are the harness's reporting path, not kernel
 * functionality.
 */
.option norelax

.equ PROBE_OFFSET, 0xffff800000000000
.equ MEMORY_BASE, 0x80000000
.equ STACK_BYTES, 32768
.equ FRAME_BYTES, 128

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
.type _start,@function
_start:
    csrw sie, zero
    lla t0, probe_early_trap
    csrw stvec, t0
    /* Sv48: root entries 0 and 256 name one table of gigabyte leaves. */
    lla t0, boot_root
    lla t1, boot_gigabytes
    srli t2, t1, 12
    slli t2, t2, 10
    ori t2, t2, 1
    sd t2, 0(t0)
    li t3, 256 * 8
    add t3, t3, t0
    sd t2, 0(t3)
    li t2, ((MEMORY_BASE >> 12) << 10) | 0xdf     /* V R W X U A D */
    sd t2, (MEMORY_BASE >> 30) * 8(t1)
    srli t0, t0, 12
    li t2, 9 << 60
    or t0, t0, t2
    csrw satp, t0
    sfence.vma
    lla t0, high_entry_address
    ld t0, 0(t0)
    jr t0

.balign 4
high_entry:
    lla t0, probe_early_trap
    csrw stvec, t0
    lla sp, probe_stack
    li t0, STACK_BYTES
    add sp, sp, t0
    mv fp, zero
    /* The probe's own vector, before any interrupt can be enabled. */
    lla t0, probe_vector
    csrw stvec, t0
    call probe_main
    bnez a0, probe_fail_code
    lla a0, pass_message
    call probe_write
    j probe_shutdown

/* The harness vector: an interrupt or exception in the probe's single
   thread of execution. Exceptions are fatal evidence; the counter-overflow
   interrupt is reported to Probe.swift with the interrupt entirely masked
   (the trap clears sstatus.SIE), which is exactly the context a lockup
   handler claims in. The frame is the caller-saved registers, so
   probe_trap may use the compiler's ordinary calling convention. */
.balign 4
probe_vector:
    /* The user workload ends in a user ecall. Complete it in the harness:
       resume after the ecall and make the return supervisor-mode, where the
       helper's ret rejoins its caller. Every other trap uses the full frame
       and is reported as fatal evidence by Probe.swift. */
    csrr t0, scause
    li t1, 8
    bne t0, t1, 1f
    csrr t0, sepc
    addi t0, t0, 4
    csrw sepc, t0
    li t0, 1 << 8
    csrs sstatus, t0
    sret
1:
    addi sp, sp, -FRAME_BYTES
    sd ra, 0(sp)
    sd t0, 8(sp)
    sd t1, 16(sp)
    sd t2, 24(sp)
    sd a0, 32(sp)
    sd a1, 40(sp)
    sd a2, 48(sp)
    sd a3, 56(sp)
    sd a4, 64(sp)
    sd a5, 72(sp)
    sd a6, 80(sp)
    sd a7, 88(sp)
    sd t3, 96(sp)
    sd t4, 104(sp)
    sd t5, 112(sp)
    sd t6, 120(sp)
    csrr a0, scause
    csrr a1, sepc
    call probe_trap
    ld ra, 0(sp)
    ld t0, 8(sp)
    ld t1, 16(sp)
    ld t2, 24(sp)
    ld a0, 32(sp)
    ld a1, 40(sp)
    ld a2, 48(sp)
    ld a3, 56(sp)
    ld a4, 64(sp)
    ld a5, 72(sp)
    ld a6, 80(sp)
    ld a7, 88(sp)
    ld t3, 96(sp)
    ld t4, 104(sp)
    ld t5, 112(sp)
    ld t6, 120(sp)
    addi sp, sp, FRAME_BYTES
    sret

/* A trap before the vector is installed. */
.balign 4
probe_early_trap:
    csrr a0, scause
    csrr a1, sepc
    j probe_unexpected

/* void probe_unexpected(cause, pc): print "TRAP cc pppppppppppppppp". */
.globl probe_unexpected
.type probe_unexpected,@function
probe_unexpected:
    mv s0, a0
    mv s1, a1
    lla a0, trap_message
    call probe_write
    mv a0, s0
    li a1, 2
    call probe_hex
    li a0, ' '
    li a7, 1
    ecall
    mv a0, s1
    li a1, 16
    call probe_hex
    li a0, '\n'
    li a7, 1
    ecall
    j probe_shutdown

/* a0 = value, a1 = digits. */
probe_hex:
    mv t3, a0
    slli t4, a1, 2
1:  addi t4, t4, -4
    srl a0, t3, t4
    andi a0, a0, 15
    li t0, 10
    blt a0, t0, 2f
    addi a0, a0, 'a' - 10 - '0'
2:  addi a0, a0, '0'
    li a7, 1
    ecall
    bnez t4, 1b
    ret

/* Print "FAIL xy": x and y are the high and low four bits of a0 as letters
   from 'a'. */
.globl probe_fail
.type probe_fail,@function
probe_fail:
probe_fail_code:
    csrci sstatus, 2
    mv s0, a0
    lla a0, fail_message
    call probe_write
    srli a0, s0, 4
    andi a0, a0, 15
    addi a0, a0, 'a'
    li a7, 1
    ecall
    andi a0, s0, 15
    addi a0, a0, 'a'
    li a7, 1
    ecall
    li a0, '\n'
    li a7, 1
    ecall
    j probe_shutdown

/* void probe_user_work(uint64_t iterations): enter user mode, retire a
   long counted loop there and end in the ecall fast path above. The helper
   itself is harness code, not a kernel user-transition implementation. The
   one gigabyte probe mapping carries the user bit so this tiny transition
   can execute; nothing confidential exists in the probe image. */
.globl probe_user_work
.type probe_user_work,@function
probe_user_work:
    lla t0, 1f
    csrw sepc, t0
    li t0, 1 << 8
    csrc sstatus, t0
    sret
1:
    beqz a0, 2f
    addi a0, a0, -1
    nop
    nop
    nop
    nop
    j 1b
2:
    ecall
    ret

probe_write:
    mv t3, a0
1:  lbu a0, 0(t3)
    beqz a0, 2f
    li a7, 1
    ecall
    addi t3, t3, 1
    j 1b
2:  ret

probe_shutdown:
    li a7, 0x53525354             /* SBI system reset: shutdown */
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

.macro address_of name, symbol
.globl \name
.type \name,@function
\name:
    lla a0, \symbol
    ret
.endm
address_of probe_words_address, probe_words

.section .rodata,"a",@progbits
.balign 8
high_entry_address: .quad high_entry
pass_message: .asciz "RV64-INSTRUCTION-METER\n"
fail_message: .asciz "FAIL "
trap_message: .asciz "TRAP "

.section .bss,"aw",@nobits
.balign 4096
boot_root: .zero 4096
boot_gigabytes: .zero 4096
probe_stack: .zero STACK_BYTES
.balign 64
probe_words: .zero 128
