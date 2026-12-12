/*
 * Bare-metal harness for rv64 kernel-debug trap evidence (Tarwin §28.5),
 * run on QEMU.
 *
 * The machine-mode firmware enters `_start` in S-mode with paging off. The
 * image is linked in the upper half and loaded at physical addresses, so
 * `_start` maps the memory gigabyte at both addresses and continues in
 * Probe.swift at its linked kernel-half address. The only harness-specific
 * exception behavior is the early trap reporter; once Probe.swift installs
 * `tarwin_rv64_trap_entry`, entry, frame construction and restoration are
 * the production architecture object.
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
    /* Floating-point state on: production trap entry saves and restores it. */
    li t0, 0x6000
    csrs sstatus, t0
    lla sp, probe_stack_top_label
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

/* One kernel illegal instruction. At the trapping instruction the caller's
 * return address is ra, and no stack or frame state has changed. */
.balign 4
.globl probe_native_illegal_instruction
.type probe_native_illegal_instruction,@function
probe_native_illegal_instruction:
    lpad 0
    .word 0                       /* architecturally illegal */
    ret

/* Native-probe recovery landing pad. The validated frame repair reaches it
 * through the trap return with its argument in a0 and the interrupted state
 * otherwise restored; record evidence and return as the interrupted call
 * would have. */
.balign 4
.globl probe_native_recovery
.type probe_native_recovery,@function
probe_native_recovery:
    lpad 0
    lla t0, probe_native_state
    sd a0, 0(t0)
    li t1, 1
    sd t1, 8(t0)
    ret

.macro address_of name, symbol
.globl \name
.type \name,@function
\name:
    lla a0, \symbol
    ret
.endm
address_of probe_trap_entry_address, tarwin_rv64_trap_entry
address_of probe_percpu_address, probe_percpu
address_of probe_exception_stack_top, probe_exception_stack_top_label
address_of probe_exception_shadow_top, probe_exception_shadow_top_label
address_of probe_stack_top, probe_stack_top_label
address_of probe_standard_break_address, probe_standard_break_instruction
address_of probe_compressed_break_address, probe_compressed_break_instruction
address_of probe_native_recovery_address, probe_native_recovery
address_of probe_native_state_address, probe_native_state


.section .rodata,"a",@progbits
.balign 8
high_entry_address: .quad high_entry
pass_message: .asciz "RV64-KERNEL-DEBUG-BREAK-INSTRUCTIONS\n"
fail_message: .asciz "FAIL "
trap_message: .asciz "TRAP "

.section .bss,"aw",@nobits
.balign 4096
boot_root: .zero 4096
boot_gigabytes: .zero 4096
    .zero STACK_BYTES
probe_stack_top_label:
probe_exception_stack_bottom_label:
    .zero STACK_BYTES
probe_exception_stack_top_label:
    .zero SHADOW_BYTES
probe_shadow_top_label:
    .zero SHADOW_BYTES
probe_exception_shadow_top_label:
.balign 64
probe_percpu: .zero 128
.balign 8
probe_native_state: .zero 16
