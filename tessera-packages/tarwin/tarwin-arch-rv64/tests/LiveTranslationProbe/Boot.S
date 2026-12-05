/*
 * Bare-metal harness for Tarwin's rv64 live-translation probe.
 *
 * QEMU's firmware enters `_start` in S-mode with satp = 0, as section 6.6
 * hands the kernel a hart. The image is linked in the upper half and loaded
 * at physical addresses, so everything here names symbols relative to the
 * program counter: before translation is on that yields physical addresses,
 * afterwards the linked ones. `probe_boot` and `probe_high` are Probe.swift.
 * Output goes through the SBI console call because no device is mapped once
 * the kernel's tables are in force; that and the SBI reset call are the
 * harness's reporting path, not kernel functionality.
 */
.option norelax

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
.type _start,@function
_start:
    csrw sie, zero
    lla t0, probe_unexpected_trap
    csrw stvec, t0
    lla sp, probe_boot_stack_top
    mv fp, zero
    call probe_boot
    j probe_fail_code

/* The continuation `probe_boot` enters the kernel's tables with: running at
   the linked address on the upper-half alias of the boot stack. */
.balign 4
.globl probe_high_entry
.type probe_high_entry,@function
probe_high_entry:
    lpad 0
    lla t0, probe_trap
    csrw stvec, t0
    /* Supervisor access to user pages stays open for the whole probe, which
       reads the user page it edits. It is set once: an emulator may drop
       its cached translations whenever this bit changes, and the probe must
       see exactly the invalidations the kernel code issues. */
    li t0, 0x40000                /* sstatus.SUM */
    csrs sstatus, t0
    call probe_high
    bnez a0, probe_fail_code
    lla a0, pass_message
    call probe_write
    j probe_shutdown

/* A trap nothing asked to recover from. */
.balign 4
.globl probe_unexpected_trap
.type probe_unexpected_trap,@function
probe_unexpected_trap:
    li a0, 1
    j probe_fail_code

/* Print "FAIL xy": x and y are the high and low four bits of a0 as letters
   from 'a'. */
.globl probe_fail_code
.type probe_fail_code,@function
probe_fail_code:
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

.globl probe_fail
.type probe_fail,@function
probe_fail:
    lpad 0
    li a0, 255
    j probe_fail_code

/* void probe_note_asids(void): say on the console that the ASID switches
   run. */
.globl probe_note_asids
.type probe_note_asids,@function
probe_note_asids:
    lla a0, asid_message
    j probe_write

/* void probe_write(const char *text): a NUL-terminated line to the SBI
   console. */
.type probe_write,@function
probe_write:
    mv t3, a0
1:  lbu a0, 0(t3)
    beqz a0, 2f
    li a7, 1
    ecall
    addi t3, t3, 1
    j 1b
2:  ret

.type probe_shutdown,@function
probe_shutdown:
    li a7, 0x53525354             /* SBI system reset: shutdown */
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

/* Addresses of the image's parts as the hart sees them now. */
.macro address_of name, symbol
.globl \name
.type \name,@function
\name:
    lla a0, \symbol
    ret
.endm
address_of probe_text_start_address, probe_text_start
address_of probe_rodata_start_address, probe_rodata_start
address_of probe_data_start_address, probe_data_start
address_of probe_image_end_address, probe_image_end
address_of probe_boot_stack_top_address, probe_boot_stack_top
address_of probe_high_entry_address, probe_high_entry
address_of probe_trampoline_address, tarwin_rv64_enter_translation

/* The recoverable accesses. Each names where the trap vector resumes if the
   access faults, makes the access, and returns 1 when it completed and 0
   when it faulted.

   uint64_t probe_try_read(address, uint64_t *out) */
.globl probe_try_read
.type probe_try_read,@function
probe_try_read:
    lla t1, probe_recovery
    lla t0, probe_recovered
    sd t0, 0(t1)
    ld t3, 0(a0)
    sd zero, 0(t1)
    sd t3, 0(a1)
    li a0, 1
    ret

/* uint64_t probe_try_write(address, value) */
.globl probe_try_write
.type probe_try_write,@function
probe_try_write:
    lla t1, probe_recovery
    lla t0, probe_recovered
    sd t0, 0(t1)
    sd a1, 0(a0)
    sd zero, 0(t1)
    li a0, 1
    ret

.type probe_recovered,@function
probe_recovered:
    lla t1, probe_recovery
    sd zero, 0(t1)
    li a0, 0
    ret

/* uint64_t probe_try_call(address): call the code at `address`. */
.globl probe_try_call
.type probe_try_call,@function
probe_try_call:
    addi sp, sp, -16
    sd ra, 8(sp)
    lla t1, probe_recovery
    lla t0, probe_call_recovered
    sd t0, 0(t1)
    jalr ra, a0, 0
    lla t1, probe_recovery
    sd zero, 0(t1)
    li a0, 1
    ld ra, 8(sp)
    addi sp, sp, 16
    ret
probe_call_recovered:
    lla t1, probe_recovery
    sd zero, 0(t1)
    li a0, 0
    ld ra, 8(sp)
    addi sp, sp, 16
    ret

/* uint64_t probe_last_fault(void): scause of the last recovered trap. */
.globl probe_last_fault
.type probe_last_fault,@function
probe_last_fault:
    lla t1, probe_fault_cause
    ld a0, 0(t1)
    ret

/* The trap vector once the probe runs in the upper half: record the cause
   and resume at the recovery address an access named, or fail. The
   temporaries it uses are dead across every recoverable access. */
.balign 4
.type probe_trap,@function
probe_trap:
    csrr t0, scause
    lla t1, probe_fault_cause
    sd t0, 0(t1)
    lla t1, probe_recovery
    ld t0, 0(t1)
    beqz t0, probe_unexpected_trap
    csrw sepc, t0
    sret

.section .rodata,"a",@progbits
#ifdef RV64_SV57_PROBE
pass_message: .asciz "RV64-SV57-TRANSLATION\n"
#else
pass_message: .asciz "RV64-LIVE-TRANSLATION\n"
#endif
asid_message: .asciz "RV64-ASID-SWITCHES\n"
fail_message: .asciz "FAIL "

.section .bss,"aw",@nobits
.balign 16
probe_recovery: .zero 8
probe_fault_cause: .zero 8
.balign 4096
    .zero 65536
.globl probe_boot_stack_top
probe_boot_stack_top:
