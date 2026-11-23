/*
 * Bare-metal harness for the scheduler running real threads on rv64
 * (Tarwin sections 12 and 17.2), on QEMU's virt machine.
 *
 * The machine-mode firmware of the architecture package's preemption probe
 * enters `_start` in S-mode with satp = 0, as section 6.6 hands the kernel
 * a hart. The image is linked in the upper half and loaded at physical
 * addresses. `_start` maps the gigabyte the image is in at its physical
 * address and at the kernel's upper-half address and continues at its
 * linked address.
 *
 * Platform.swift and ../SchedulingProbe/Scenario.swift are the kernel here.
 * This file holds what Swift cannot say: the reset code, the memory the
 * threads run on and the harness's reporting path (the SBI console and
 * reset calls, which are not kernel functionality).
 */
.option norelax

.equ PROBE_OFFSET, 0xffff800000000000
.equ MEMORY_BASE, 0x80000000
/* Where run.sh has the emulator store the timebase frequency it reports in
   its device tree: the last page below the image. */
.equ FREQUENCY_WORD, PROBE_OFFSET + 0x801ff000
.equ STACK_BYTES, 32768
.equ BOOT_STACK_BYTES, 131072
.equ SHADOW_BYTES, 4096
.equ CONTEXT_SLOT, 1024
.equ THREADS, 16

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
    /* The context switch saves the floating-point registers. */
    li t0, 0x6000
    csrs sstatus, t0
    lla sp, probe_boot_stack_end
    mv fp, zero
    call probe_main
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
    csrci sstatus, 2
    mv s0, a0
    mv s1, a1
    lla a0, trap_message
    call probe_write_text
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

/* void probe_fail(code): print "FAIL xy", the high and low four bits of the
   code as letters from 'a', and stop. */
.globl probe_fail
.type probe_fail,@function
probe_fail:
    lpad 0
probe_fail_code:
    csrci sstatus, 2
    mv s0, a0
    lla a0, fail_message
    call probe_write_text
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

/* void probe_write(const char *text): write a NUL-terminated string. The
   console call is the firmware's, so interrupts stay as the caller has
   them. */
.globl probe_write
.type probe_write,@function
probe_write:
    lpad 0
probe_write_text:
    mv t3, a0
1:  lbu a0, 0(t3)
    beqz a0, 2f
    li a7, 1
    ecall
    addi t3, t3, 1
    j 1b
2:  ret

/* void probe_exit(void): end the run. */
.globl probe_exit
.type probe_exit,@function
probe_exit:
    lpad 0
    csrci sstatus, 2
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
    lpad 0
    lla a0, \symbol
    ret
.endm
address_of probe_trap_entry_address, tarwin_rv64_trap_entry
address_of probe_percpu_address, probe_percpu
address_of probe_exception_stack_top, probe_exception_stack_end
address_of probe_exception_shadow_top, probe_exception_shadow_end
address_of probe_boot_stack_top, probe_boot_stack_end
address_of probe_words_address, probe_words
address_of probe_text_address, probe_text
address_of probe_timer_storage_address, probe_timer_storage
address_of probe_meter_storage_address, probe_meter_storage
address_of probe_thread_entry_address, probe_thread_entry

/* uint64_t probe_timebase_frequency(void): the 32-bit device tree cell
   run.sh stored. */
.globl probe_timebase_frequency
.type probe_timebase_frequency,@function
probe_timebase_frequency:
    lpad 0
    li t0, FREQUENCY_WORD
    lwu a0, 0(t0)
    ret

/* uint64_t probe_thread_stack_top(index): top of thread `index`'s 32 KiB
   kernel stack, index 1 and up. */
.globl probe_thread_stack_top
.type probe_thread_stack_top,@function
probe_thread_stack_top:
    lpad 0
    lla t0, probe_stacks
    slli a0, a0, 15               /* STACK_BYTES */
    add a0, a0, t0
    ret

/* uint64_t probe_shadow_stack_pointer(index): the last word of thread
   `index`'s supervisor shadow stack; zero is the boot thread. */
.globl probe_shadow_stack_pointer
.type probe_shadow_stack_pointer,@function
probe_shadow_stack_pointer:
    lpad 0
    lla t0, probe_shadow_stacks
    addi a0, a0, 1
    slli a0, a0, 12               /* SHADOW_BYTES */
    add a0, a0, t0
    addi a0, a0, -8
    ret

/* uint64_t probe_context_address(index): context `index`; zero is the idle
   context. */
.globl probe_context_address
.type probe_context_address,@function
probe_context_address:
    lpad 0
    lla t0, probe_contexts
    slli a0, a0, 10               /* CONTEXT_SLOT */
    add a0, a0, t0
    ret

/* uint64_t probe_stack_pointer(void) */
.globl probe_stack_pointer
.type probe_stack_pointer,@function
probe_stack_pointer:
    lpad 0
    mv a0, sp
    ret

.section .rodata,"a",@progbits
.balign 8
high_entry_address: .quad high_entry
fail_message: .asciz "FAIL "
trap_message: .asciz "TRAP "

.section .bss,"aw",@nobits
.balign 4096
boot_root: .zero 4096
boot_gigabytes: .zero 4096
probe_stacks: .zero THREADS * STACK_BYTES
probe_boot_stack: .zero BOOT_STACK_BYTES
probe_boot_stack_end:
probe_exception_stack: .zero STACK_BYTES
probe_exception_stack_end:
probe_shadow_stacks: .zero (THREADS + 1) * SHADOW_BYTES
probe_exception_shadow_end:
.balign 64
probe_contexts: .zero THREADS * CONTEXT_SLOT
.balign 64
probe_percpu: .zero 128
probe_words: .zero THREADS * 16 * 8
probe_timer_storage: .zero 4096
probe_meter_storage: .zero 16384
probe_text: .zero 128
