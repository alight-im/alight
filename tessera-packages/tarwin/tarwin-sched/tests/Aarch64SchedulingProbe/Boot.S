/*
 * Bare-metal harness for the scheduler running real threads on aarch64
 * (Tarwin sections 12 and 17.2), on QEMU's virt machine at EL2 in the host
 * regime (HCR_EL2.E2H and TGE), translation off.
 *
 * Probe.swift is the kernel here.  This file holds what Swift cannot say:
 * the reset code, the memory the threads run on and the harness exit path
 * (semihosting, which is not kernel functionality).
 */
.arch armv8.5-a

.equ STACK_BYTES, 32768
.equ BOOT_STACK_BYTES, 131072
.equ CONTEXT_SLOT, 1024
.equ THREADS, 16

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    adrp x0, probe_boot_stack_end
    add x0, x0, :lo12:probe_boot_stack_end
    mov sp, x0
    mov x29, xzr
    /* HCR_EL2 = E2H | TGE | RW: interrupts come to EL2. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    isb
    /* CPTR_EL2 in its E2H form: FPEN = 0b11.  Exception entry and the
     * context switch save the vector registers. */
    mov x0, #(3 << 20)
    msr cptr_el2, x0
    isb
    bl probe_main
    b probe_fail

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
    mov x0, #4
    hlt #0xf000
    b probe_exit

/* void probe_write(const char *text): write a NUL-terminated string. */
.balign 16
.globl probe_write
probe_write:
    mov x1, x0
    mov x0, #4
    hlt #0xf000
    ret

/* void probe_exit(void): end the run. */
.balign 16
.globl probe_exit
probe_exit:
    msr daifset, #0xf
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
address_of probe_boot_stack_top, probe_boot_stack_end
address_of probe_words_address, probe_words
address_of probe_text_address, probe_text
address_of probe_timer_storage_address, probe_timer_storage
address_of probe_meter_storage_address, probe_meter_storage
address_of probe_thread_entry_address, probe_thread_entry

/* uint64_t probe_thread_stack_top(index): top of thread `index`'s 32 KiB
 * kernel stack, index 1 and up. */
.balign 16
.globl probe_thread_stack_top
probe_thread_stack_top:
    adrp x1, probe_stacks
    add x1, x1, :lo12:probe_stacks
    add x0, x1, x0, lsl #15
    ret

/* uint64_t probe_context_address(index): context `index`; zero is the idle
 * context. */
.balign 16
.globl probe_context_address
probe_context_address:
    adrp x1, probe_contexts
    add x1, x1, :lo12:probe_contexts
    add x0, x1, x0, lsl #10
    ret

/* uint64_t probe_shadow_stack_top(index): the address recorded as thread
 * `index`'s initial shadow-stack pointer.  QEMU's CPU has no FEAT_GCS, so
 * the word is carried and never dereferenced. */
.balign 16
.globl probe_shadow_stack_top
probe_shadow_stack_top:
    adrp x1, probe_shadow_stacks
    add x1, x1, :lo12:probe_shadow_stacks
    add x0, x0, #1
    add x0, x1, x0, lsl #8
    ret

/* uint64_t probe_stack_pointer(void) */
.balign 16
.globl probe_stack_pointer
probe_stack_pointer:
    mov x0, sp
    ret

.section .rodata
.balign 8
exit_block: .quad 0x20026, 0

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16384
probe_stacks: .skip THREADS * STACK_BYTES
probe_boot_stack: .skip BOOT_STACK_BYTES
probe_boot_stack_end:
probe_exception_stack: .skip STACK_BYTES
probe_exception_stack_end:
probe_contexts: .skip THREADS * CONTEXT_SLOT
probe_shadow_stacks: .skip (THREADS + 1) * 256
probe_percpu: .skip 64
probe_words: .skip THREADS * 16 * 8
probe_timer_storage: .skip 4096
probe_meter_storage: .skip 16384
probe_text: .skip 128
