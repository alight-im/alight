/*
 * Bare-metal harness for the scheduler running real threads on four rv64
 * harts (Tarwin sections 12 and 17.2), on QEMU's virt machine.
 *
 * The machine-mode firmware beside this file (Monitor.S) enters `_start` on
 * the boot hart in S-mode with satp = 0, as section 6.6 hands the kernel a
 * hart, and `probe_secondary_start` on each hart the kernel starts. The
 * image is linked in the upper half and loaded at physical addresses. The
 * boot hart maps the gigabyte the image is in at its physical address and
 * at the kernel's upper-half address; every hart turns that translation on
 * and continues at its linked address.
 *
 * Platform.swift and ../SMPSchedulingProbe/Scenario.swift are the kernel
 * here. This file holds what Swift cannot say: the reset code, the memory
 * the threads run on and the harness's own calls to the firmware (console,
 * reset, the interprocessor interrupt and the emulator's turn), which are
 * not kernel functionality.
 */
.option norelax

.equ PROBE_OFFSET, 0xffff800000000000
.equ MEMORY_BASE, 0x80000000
/* Where run.sh has the emulator store the timebase frequency it reports in
   its device tree: the last page below the image. */
.equ FREQUENCY_WORD, PROBE_OFFSET + 0x801ff000
.equ STACK_BYTES, 32768
.equ IDLE_STACK_BYTES, 262144
.equ SHADOW_BYTES, 4096
.equ CONTEXT_SLOT, 1024
.equ THREADS, 16
.equ CPUS, 4
.equ PERCPU_BYTES, 128
.equ ARENA_BYTES, 4194304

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
    li s0, 0
    j enter_translation

/* Where the firmware starts another hart: a0 is the hart and a1 the word
   the boot hart passed, the processor's number. */
.balign 4
probe_secondary_start:
    csrw sie, zero
    lla t0, probe_early_trap
    csrw stvec, t0
    mv s0, a1

enter_translation:
    lla t0, boot_root
    srli t0, t0, 12
    li t2, 9 << 60
    or t0, t0, t2
    csrw satp, t0
    sfence.vma
    lla t0, high_entry_address
    ld t0, 0(t0)
    jr t0

/* Processor s0 at its linked address: its idle stack, then Swift. */
.balign 4
high_entry:
    lla t0, probe_early_trap
    csrw stvec, t0
    /* The context switch saves the floating-point registers. */
    li t0, 0x6000
    csrs sstatus, t0
    lla sp, probe_idle_stacks
    addi t0, s0, 1
    slli t0, t0, 18               /* IDLE_STACK_BYTES */
    add sp, sp, t0
    mv a0, s0
    mv fp, zero
    bnez a0, 1f
    call probe_main
    j probe_fail_code
1:  call probe_secondary_main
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

/* uint64_t probe_send_interrupt(hart): raise the supervisor software
   interrupt of one hart (SBI IPI extension, send_ipi). Zero is success. */
.globl probe_send_interrupt
.type probe_send_interrupt,@function
probe_send_interrupt:
    lpad 0
    mv a1, a0
    li a0, 1
    li a7, 0x735049
    li a6, 0
    ecall
    ret

/* void probe_clear_software_interrupt(void): sip.SSIP. */
.globl probe_clear_software_interrupt
.type probe_clear_software_interrupt,@function
probe_clear_software_interrupt:
    lpad 0
    csrci sip, 2
    ret

/* void probe_yield(void): let the emulator run its other harts. With time
   counted in instructions it runs one hart at a time and changes hart only
   when one waits; the firmware waits on this hart's behalf for an interrupt
   that is already pending. */
.globl probe_yield
.type probe_yield,@function
probe_yield:
    lpad 0
    li a7, 0x0a000001
    li a6, 0
    ecall
    ret

/* uint64_t probe_current_cpu(void): the processor whose per-CPU block tp
   names. */
.globl probe_current_cpu
.type probe_current_cpu,@function
probe_current_cpu:
    lpad 0
    lla t0, probe_percpu
    sub a0, tp, t0
    srli a0, a0, 7                /* PERCPU_BYTES */
    ret

.macro address_of name, symbol
.globl \name
.type \name,@function
\name:
    lpad 0
    lla a0, \symbol
    ret
.endm
address_of probe_trap_entry_address, tarwin_rv64_trap_entry
address_of probe_words_address, probe_words
address_of probe_text_address, probe_text
address_of probe_arena_address, probe_arena
address_of probe_thread_entry_address, probe_thread_entry

/* uint64_t probe_secondary_entry_address(void): the physical address a hart
   is started at. */
.globl probe_secondary_entry_address
.type probe_secondary_entry_address,@function
probe_secondary_entry_address:
    lpad 0
    lla a0, probe_secondary_start
    li t0, PROBE_OFFSET
    sub a0, a0, t0
    ret

/* uint64_t probe_arena_bytes(void) */
.globl probe_arena_bytes
.type probe_arena_bytes,@function
probe_arena_bytes:
    lpad 0
    li a0, ARENA_BYTES
    ret

/* uint64_t probe_timebase_frequency(void): the 32-bit device tree cell
   run.sh stored. */
.globl probe_timebase_frequency
.type probe_timebase_frequency,@function
probe_timebase_frequency:
    lpad 0
    li t0, FREQUENCY_WORD
    lwu a0, 0(t0)
    ret

/* uint64_t probe_percpu_address(cpu): processor `cpu`'s 128-byte per-CPU
   block. */
.globl probe_percpu_address
.type probe_percpu_address,@function
probe_percpu_address:
    lpad 0
    lla t0, probe_percpu
    slli a0, a0, 7                /* PERCPU_BYTES */
    add a0, a0, t0
    ret

/* uint64_t probe_exception_stack_top(cpu) */
.globl probe_exception_stack_top
.type probe_exception_stack_top,@function
probe_exception_stack_top:
    lpad 0
    lla t0, probe_exception_stacks
    addi a0, a0, 1
    slli a0, a0, 15               /* STACK_BYTES */
    add a0, a0, t0
    ret

/* uint64_t probe_idle_stack_top(cpu): top of the 256 KiB stack processor
   `cpu` boots and idles on. */
.globl probe_idle_stack_top
.type probe_idle_stack_top,@function
probe_idle_stack_top:
    lpad 0
    lla t0, probe_idle_stacks
    addi a0, a0, 1
    slli a0, a0, 18               /* IDLE_STACK_BYTES */
    add a0, a0, t0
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

/* uint64_t probe_shadow_stack_pointer(index): the last word of supervisor
   shadow stack `index`. Threads have their own number; processor `cpu`
   idles on THREADS + cpu and takes traps from user mode on
   THREADS + CPUS + cpu. */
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

/* uint64_t probe_context_address(index): context `index`. Threads have
   their own number; processor `cpu` idles in context THREADS + cpu. */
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
probe_idle_stacks: .zero CPUS * IDLE_STACK_BYTES
probe_exception_stacks: .zero CPUS * STACK_BYTES
probe_shadow_stacks: .zero (THREADS + 2 * CPUS) * SHADOW_BYTES
.balign 64
probe_contexts: .zero (THREADS + CPUS) * CONTEXT_SLOT
.balign 64
probe_percpu: .zero CPUS * PERCPU_BYTES
probe_words: .zero THREADS * 16 * 8
probe_text: .zero 128
.balign 4096
probe_arena: .zero ARENA_BYTES
