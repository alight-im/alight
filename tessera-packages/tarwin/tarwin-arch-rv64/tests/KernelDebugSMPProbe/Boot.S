/*
 * Bare-metal harness for Tarwin's rv64 kernel-debug SMP probe.
 *
 * The firmware (Monitor.S) enters `_start` on hart 0 in S-mode with
 * satp = 0, as section 6.6 hands the kernel a hart. The image is linked in
 * the upper half and loaded at physical addresses. `_start` maps the
 * gigabyte the image is in at its physical address and at the kernel's
 * upper-half address, and the gigabyte that holds the supervisor interrupt
 * files in the upper half, and continues in Probe.swift at its linked
 * address. Hart 1 arrives through the package's own
 * `tarwin_rv64_secondary_entry`, started by Probe.swift. The SBI console and
 * reset calls are the harness's reporting path, not kernel functionality.
 */
.option norelax

.equ PROBE_OFFSET, 0xffff800000000000
.equ MEMORY_BASE, 0x80000000
.equ STACK_BYTES, 32768
.equ SHADOW_BYTES, 4096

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
    add sp, sp, t0                /* hart 0 */
    mv fp, zero
    call probe_main
    bnez a0, probe_fail_code
    lla a0, pass_message
    call probe_write
    j probe_shutdown

/* Where `tarwin_rv64_secondary_entry` continues: hart 1, on the stack and
   with the control block its boot block names. */
.balign 4
.globl probe_secondary_start
.type probe_secondary_start,@function
probe_secondary_start:
    lpad 0
    lla t0, probe_early_trap
    csrw stvec, t0
    call probe_secondary_main
    li a0, 0x8f
    j probe_fail_code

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

/* The two architectural environment-break instructions. Each returns the
   a0 value its debug dispatcher wrote into the interrupted frame. */
.balign 4
.globl probe_standard_break
.type probe_standard_break,@function
probe_standard_break:
    lpad 0
probe_standard_break_instruction:
    .word 0x00100073              /* ebreak */
    ret

.balign 4
.globl probe_compressed_break
.type probe_compressed_break,@function
probe_compressed_break:
    lpad 0
probe_compressed_break_instruction:
    .2byte 0x9002                 /* c.ebreak */
    ret

.macro address_of name, symbol
.globl \name
.type \name,@function
\name:
    lla a0, \symbol
    ret
.endm
address_of probe_trap_entry_address, tarwin_rv64_trap_entry
address_of probe_words_address, probe_words
address_of probe_standard_break_address, probe_standard_break_instruction
address_of probe_compressed_break_address, probe_compressed_break_instruction
address_of probe_boot_block_address, probe_boot_block
address_of probe_secondary_start_address, probe_secondary_start
address_of probe_secondary_entry_address, tarwin_rv64_secondary_entry

/* uint64_t probe_physical(address): where the loader put what the image
   addresses in the upper half. */
.globl probe_physical
probe_physical:
    li t0, PROBE_OFFSET
    sub a0, a0, t0
    ret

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
    slli a0, a0, 8
    add a0, a0, t0
    ret

/* uint64_t probe_this_hart(void): from the control block tp names. */
.globl probe_this_hart
probe_this_hart:
    lla t0, probe_percpu
    sub a0, tp, t0
    srli a0, a0, 8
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

/* uint64_t probe_shadow_stack_pointer(index): the last word of supervisor
   shadow stack `index`: a hart's thread (0, 1) or exception (2, 3) one. */
.globl probe_shadow_stack_pointer
probe_shadow_stack_pointer:
    lla t0, probe_shadow_stacks
    addi a0, a0, 1
    slli a0, a0, 12               /* SHADOW_BYTES */
    add a0, a0, t0
    addi a0, a0, -8
    ret

.globl probe_stack_pointer
probe_stack_pointer:
    mv a0, sp
    ret

.section .rodata,"a",@progbits
.balign 8
high_entry_address: .quad high_entry
pass_message: .asciz "RV64-KERNEL-DEBUG-SMP\n"
fail_message: .asciz "FAIL "
trap_message: .asciz "TRAP "

.section .bss,"aw",@nobits
.balign 4096
boot_root: .zero 4096
boot_gigabytes: .zero 4096
probe_stacks: .zero 2 * STACK_BYTES
probe_exception_stacks: .zero 2 * STACK_BYTES
probe_shadow_stacks: .zero 4 * SHADOW_BYTES
.balign 256
probe_percpu: .zero 2 * 256
.balign 64
probe_boot_block: .zero 64
probe_words: .zero 128
