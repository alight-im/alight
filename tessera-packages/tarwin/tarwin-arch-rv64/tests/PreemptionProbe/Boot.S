/*
 * Bare-metal harness for Tarwin's rv64 preemption probe.
 *
 * The firmware (Monitor.S) enters `_start` in S-mode with satp = 0, as
 * section 6.6 hands the kernel a hart. The image is linked in the upper half
 * and loaded at physical addresses. `_start` maps the gigabyte the image is
 * in three times (at its physical address, at the kernel's upper-half
 * address and, user accessible, at USER_BASE) and continues in Probe.swift
 * at its linked address. The mapping at USER_BASE is what the user thread
 * runs in. The SBI console and reset calls are the harness's reporting
 * path, not kernel functionality.
 */
.option norelax

.equ PROBE_OFFSET, 0xffff800000000000
.equ MEMORY_BASE, 0x80000000
.equ USER_BASE, 0x100000000          /* user addresses start at 4 GiB */
.equ USER_MAP_BYTES, 16777216        /* first 16 MiB; the rest is unmapped */
.equ STACK_BYTES, 32768
.equ SHADOW_BYTES, 4096
.equ CONTEXT_SLOT, 1024
.equ USER_COUNT, 20000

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
    /* The user alias is not one whole gigabyte leaf: eight 2 MiB leaves
       cover the image, and every entry after them stays invalid. That makes
       a user-copy fault at the end of the alias a page fault, rather than a
       physical-memory access fault beyond QEMU's smaller RAM. */
    lla t4, boot_user_pages
    li t5, USER_MAP_BYTES >> 21
    li t6, 0
1:  li t2, MEMORY_BASE
    slli t3, t6, 21
    add t2, t2, t3
    srli t2, t2, 12
    slli t2, t2, 10
    ori t2, t2, 0xdf                      /* V R W X A D U */
    slli t3, t6, 3
    add t3, t4, t3
    sd t2, 0(t3)
    addi t6, t6, 1
    blt t6, t5, 1b
    srli t2, t4, 12
    slli t2, t2, 10
    ori t2, t2, 1                         /* user gigabyte's 2 MiB table */
    sd t2, (USER_BASE >> 30) * 8(t1)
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
    /* The worker and user loops hold floating-point registers. */
    li t0, 0x6000
    csrs sstatus, t0
    lla sp, probe_stacks
    li t0, STACK_BYTES
    add sp, sp, t0                /* thread 0 */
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
address_of probe_percpu_address, probe_percpu
address_of probe_exception_stack_top, probe_exception_stack_top_label
address_of probe_exception_shadow_top, probe_exception_shadow_top_label
address_of probe_words_address, probe_words
address_of probe_copy_fault_words_address, probe_copy_fault_words
address_of probe_copy_buffers_address, probe_copy_buffers
address_of probe_worker_address, probe_worker
address_of probe_user_thread_address, probe_user_thread

/* What the user thread is given, at the user addresses of the same memory. */
.macro user_address_of name, symbol
.globl \name
.type \name,@function
\name:
    lla a0, \symbol
    li t0, PROBE_OFFSET + MEMORY_BASE - USER_BASE
    sub a0, a0, t0
    ret
.endm
user_address_of probe_user_code_address, probe_user_code
user_address_of probe_user_stack_top, probe_user_stack_top_label
user_address_of probe_user_words_address, probe_words
user_address_of probe_user_copy_buffers_address, probe_copy_buffers

/* uint64_t probe_user_mapped_bytes(void): bytes mapped at USER_BASE. */
.globl probe_user_mapped_bytes
probe_user_mapped_bytes:
    li a0, USER_MAP_BYTES
    ret

/* uint64_t probe_thread_stack_top(index) */
.globl probe_thread_stack_top
probe_thread_stack_top:
    lla t0, probe_stacks
    addi a0, a0, 1
    slli a0, a0, 15               /* STACK_BYTES */
    add a0, a0, t0
    ret

/* uint64_t probe_shadow_stack_pointer(index): the last word of thread
   `index`'s supervisor shadow stack. */
.globl probe_shadow_stack_pointer
probe_shadow_stack_pointer:
    lla t0, probe_shadow_stacks
    addi a0, a0, 1
    slli a0, a0, 12               /* SHADOW_BYTES */
    add a0, a0, t0
    addi a0, a0, -8
    ret

/* uint64_t probe_context_address(index) */
.globl probe_context_address
probe_context_address:
    lla t0, probe_contexts
    slli a0, a0, 10               /* CONTEXT_SLOT */
    add a0, a0, t0
    ret

.globl probe_stack_pointer
probe_stack_pointer:
    mv a0, sp
    ret

/* A synchronous exception from kernel code: a four-byte breakpoint. */
.globl probe_kernel_trap
probe_kernel_trap:
    .word 0x00100073              /* ebreak */
    ret

/* Registers a loop holds while it counts: ten callee-saved and two
   caller-saved integer registers and four floating-point registers, each
   the seed in a1 plus its own number. */
.macro load_pattern
.irp n,2,3,4,5,6,7,8,9,10,11
    addi s\n, a1, \n
.endr
    addi t3, a1, 20
    addi t4, a1, 21
    addi t0, a1, 30
    fmv.d.x fs0, t0
    addi t0, a1, 31
    fmv.d.x fs1, t0
    addi t0, a1, 32
    fmv.d.x ft8, t0
    addi t0, a1, 33
    fmv.d.x fa0, t0
.endm

.macro check_pattern fail
.irp n,2,3,4,5,6,7,8,9,10,11
    addi t0, a1, \n
    bne s\n, t0, \fail
.endr
    addi t0, a1, 20
    bne t3, t0, \fail
    addi t0, a1, 21
    bne t4, t0, \fail
    addi t0, a1, 30
    fmv.x.d t1, fs0
    bne t1, t0, \fail
    addi t0, a1, 31
    fmv.x.d t1, fs1
    bne t1, t0, \fail
    addi t0, a1, 32
    fmv.x.d t1, ft8
    bne t1, t0, \fail
    addi t0, a1, 33
    fmv.x.d t1, fa0
    bne t1, t0, \fail
.endm

/* uint64_t probe_register_soak(uint64_t *counter, seed, iterations): count
   to `iterations` in *counter with the pattern held; nonzero when a
   register changed. Its Swift caller holds no floating-point register. */
.globl probe_register_soak
.type probe_register_soak,@function
probe_register_soak:
    lpad 0
    addi sp, sp, -96
.irp n,2,3,4,5,6,7,8,9,10,11
    sd s\n, 8*(\n-2)(sp)
.endr
    load_pattern
1:  ld t0, 0(a0)
    addi t0, t0, 1
    sd t0, 0(a0)
    check_pattern 9f
    addi a2, a2, -1
    bnez a2, 1b
    li a0, 0
    j 8f
9:  li a0, 1
8:
.irp n,2,3,4,5,6,7,8,9,10,11
    ld s\n, 8*(\n-2)(sp)
.endr
    addi sp, sp, 96
    ret

/* The user thread: a0 = counter, a1 = seed, a2 = system calls to make.
   Between system calls it counts USER_COUNT times with the pattern held.
   System call 7 returns its argument plus one after every other thread has
   run; 9 ends the thread; 11 reports a register that changed or a wrong
   result. It runs at the user addresses, so it is position independent. */
.balign 4
probe_user_code:
    load_pattern
2:  li t2, USER_COUNT
1:  ld t0, 0(a0)
    addi t0, t0, 1
    sd t0, 0(a0)
    check_pattern 9f
    addi t2, t2, -1
    bnez t2, 1b
    mv s0, a0
    mv a0, a2
    li a7, 7
    ecall
    addi a0, a0, -1
    bne a0, a2, 9f
    mv a0, s0
    addi a2, a2, -1
    bnez a2, 2b
    li a7, 9
    ecall
9:  li a7, 11
    ecall
    j 9b

.section .rodata,"a",@progbits
.balign 8
high_entry_address: .quad high_entry
pass_message: .asciz "RV64-PREEMPTION\n"
fail_message: .asciz "FAIL "
trap_message: .asciz "TRAP "

.section .bss,"aw",@nobits
.balign 4096
boot_root: .zero 4096
boot_gigabytes: .zero 4096
probe_stacks: .zero 4 * STACK_BYTES
    .zero STACK_BYTES
probe_exception_stack_top_label:
probe_shadow_stacks: .zero 4 * SHADOW_BYTES
    .zero SHADOW_BYTES
probe_exception_shadow_top_label:
    .zero 16384
probe_user_stack_top_label:
.balign 64
probe_contexts: .zero 4 * CONTEXT_SLOT
.balign 64
probe_percpu: .zero 128
probe_words: .zero 64
.balign 8
probe_copy_fault_words: .zero 112
probe_copy_buffers: .zero 128
.balign 4096
boot_user_pages: .zero 4096
