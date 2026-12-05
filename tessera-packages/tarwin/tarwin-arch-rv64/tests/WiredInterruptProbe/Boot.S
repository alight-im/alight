/*
 * Bare-metal harness for Tarwin's rv64 wired-interrupt probe.
 *
 * The firmware (Firmware.S) enters `_start` in S-mode with satp = 0, as
 * section 6.6 hands the kernel a hart. The image is linked in the upper
 * half and loaded at physical addresses. `_start` maps the gigabyte the
 * image is in at its physical address and at the kernel's upper-half
 * address, and the gigabyte that holds the interrupt controller, the
 * supervisor interrupt files and the real-time clock in the upper half,
 * and continues in Probe.swift at its linked address. The console and
 * reset environment calls are the harness's reporting path, not kernel
 * functionality.
 */
.option norelax

.equ PROBE_OFFSET, 0xffff800000000000
.equ MEMORY_BASE, 0x80000000
.equ STACK_BYTES, 32768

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
    li t2, 0xc7                                   /* devices: V R W A D */
    sd t2, 0(t1)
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
    lla sp, probe_stacks
    li t0, STACK_BYTES
    add sp, sp, t0
    mv fp, zero
    call probe_main
    bnez a0, probe_fail_code
    lla a0, pass_message
    call probe_write
    j probe_shutdown

/* A trap before the kernel's vector is installed. */
.balign 4
probe_early_trap:
    csrr a0, scause
    csrr a1, sepc
    j probe_unexpected

/* void probe_unexpected(cause, pc): print "TRAP cc pppppppppppppppp". */
.globl probe_unexpected
.type probe_unexpected,@function
probe_unexpected:
    lpad 0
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
    lpad 0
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
address_of probe_trap_entry_address, tarwin_rv64_trap_entry
address_of probe_words_address, probe_words

/* uint64_t probe_device_address(physical): a device register in the upper
   half. */
.globl probe_device_address
probe_device_address:
    li t0, PROBE_OFFSET
    add a0, a0, t0
    ret

/* uint64_t probe_percpu_address(hart) */
.globl probe_percpu_address
probe_percpu_address:
    lla t0, probe_percpu
    slli a0, a0, 7
    add a0, a0, t0
    ret

/* uint64_t probe_thread_stack_top(hart), probe_exception_stack_top(hart) */
.globl probe_thread_stack_top
probe_thread_stack_top:
    lla t0, probe_stacks
    addi a0, a0, 1
    slli a0, a0, 15               /* STACK_BYTES */
    add a0, a0, t0
    ret
.globl probe_exception_stack_top
probe_exception_stack_top:
    lla t0, probe_exception_stacks
    addi a0, a0, 1
    slli a0, a0, 15
    add a0, a0, t0
    ret

.globl probe_stack_pointer
probe_stack_pointer:
    mv a0, sp
    ret

.section .rodata,"a",@progbits
.balign 8
high_entry_address: .quad high_entry
pass_message: .asciz "RV64-WIRED-INTERRUPT\n"
fail_message: .asciz "FAIL "
trap_message: .asciz "TRAP "

.section .bss,"aw",@nobits
.balign 4096
boot_root: .zero 4096
boot_gigabytes: .zero 4096
probe_stacks: .zero STACK_BYTES
probe_exception_stacks: .zero STACK_BYTES
.balign 128
probe_percpu: .zero 128
probe_words: .zero 256
