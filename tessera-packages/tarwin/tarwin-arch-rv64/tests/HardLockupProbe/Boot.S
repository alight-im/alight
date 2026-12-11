/*
 * Bare-metal harness for Tarwin's rv64 hard-lockup counter probe.
 *
 * The firmware (Monitor.S) enters `_start` on hart 0 in S-mode with
 * satp = 0, as section 6.6 hands the kernel a hart. The image is linked in
 * the upper half and loaded at physical addresses. `_start` maps the
 * gigabyte the image is in at its physical address and at the kernel's
 * upper-half address and continues in Probe.swift at its linked address.
 *
 * The trap vector here is the harness's own, not the kernel's trap entry:
 * what the probe proves is the counter, the overflow interrupt, profiling
 * sample capture and the claim ordering of the hard-lockup source, not
 * trap routing. The vector saves the integer registers in the production
 * trap-frame layout, reports the trap to Probe.swift and resumes exactly
 * where the overflow interrupt arrived. The floating-point slots are zero
 * because this probe is compiled for integer registers only. The SBI
 * console and reset calls are the harness's reporting path, not kernel
 * functionality.
 */
.option norelax

.equ PROBE_OFFSET, 0xffff800000000000
.equ MEMORY_BASE, 0x80000000
.equ STACK_BYTES, 32768
.equ FRAME_BYTES, 576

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
    li t2, ((MEMORY_BASE >> 12) << 10) | 0xcf     /* V R W X A D */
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
   handler claims in. The integer frame uses Rv64TrapLayout's offsets so
   the performance-overflow router exercises its production frame evidence;
   the control and scalar extension slots it cannot consume are zero. */
.balign 4
probe_vector:
    addi sp, sp, -FRAME_BYTES
    /* x5 is needed as scratch before the original stack pointer can be
       written, so save t0 first and never overwrite that slot. */
    sd t0, 32(sp)
    addi t0, sp, FRAME_BYTES
    sd t0, 8(sp)              /* interrupted x2/sp */
    sd ra, 0(sp)
    sd gp, 16(sp)
    sd tp, 24(sp)
    sd t1, 40(sp)
    sd t2, 48(sp)
    sd s0, 56(sp)
    sd s1, 64(sp)
    sd a0, 72(sp)
    sd a1, 80(sp)
    sd a2, 88(sp)
    sd a3, 96(sp)
    sd a4, 104(sp)
    sd a5, 112(sp)
    sd a6, 120(sp)
    sd a7, 128(sp)
    sd s2, 136(sp)
    sd s3, 144(sp)
    sd s4, 152(sp)
    sd s5, 160(sp)
    sd s6, 168(sp)
    sd s7, 176(sp)
    sd s8, 184(sp)
    sd s9, 192(sp)
    sd s10, 200(sp)
    sd s11, 208(sp)
    sd t3, 216(sp)
    sd t4, 224(sp)
    sd t5, 232(sp)
    sd t6, 240(sp)
    csrr t0, sepc
    sd t0, 248(sp)
    csrr t0, sstatus
    sd t0, 256(sp)
    csrr t0, scause
    sd t0, 264(sp)
    csrr t0, stval
    sd t0, 272(sp)
    /* fcsr, the kernel-entry marker and every floating-point slot are zero:
       this harness is compiled for integer registers only. */
    li t0, 280
1:  add t1, sp, t0
    sd zero, 0(t1)
    addi t0, t0, 8
    li t2, 552
    blt t0, t2, 1b
    sd zero, 552(sp)          /* no user SSP in a kernel frame */
    sd zero, 560(sp)          /* this integer harness has no shadow stack */

    csrr a0, scause
    csrr a1, sepc
    ld a2, 56(sp)             /* interrupted frame pointer */
    csrr a3, sstatus
    mv a4, sp                 /* production-layout frame storage */
    call probe_trap

    ld ra, 0(sp)
    ld gp, 16(sp)
    ld tp, 24(sp)
    ld t0, 32(sp)
    ld t1, 40(sp)
    ld t2, 48(sp)
    ld s0, 56(sp)
    ld s1, 64(sp)
    ld a0, 72(sp)
    ld a1, 80(sp)
    ld a2, 88(sp)
    ld a3, 96(sp)
    ld a4, 104(sp)
    ld a5, 112(sp)
    ld a6, 120(sp)
    ld a7, 128(sp)
    ld s2, 136(sp)
    ld s3, 144(sp)
    ld s4, 152(sp)
    ld s5, 160(sp)
    ld s6, 168(sp)
    ld s7, 176(sp)
    ld s8, 184(sp)
    ld s9, 192(sp)
    ld s10, 200(sp)
    ld s11, 208(sp)
    ld t3, 216(sp)
    ld t4, 224(sp)
    ld t5, 232(sp)
    ld t6, 240(sp)
    ld sp, 8(sp)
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
address_of probe_stack_start_address, probe_stack
address_of probe_stack_end_address, probe_stack_end

.section .rodata,"a",@progbits
.balign 8
high_entry_address: .quad high_entry
pass_message: .asciz "RV64-HARD-LOCKUP\n"
fail_message: .asciz "FAIL "
trap_message: .asciz "TRAP "

.section .bss,"aw",@nobits
.balign 4096
boot_root: .zero 4096
boot_gigabytes: .zero 4096
probe_stack: .zero STACK_BYTES
probe_stack_end:
.balign 64
probe_words: .zero 192
