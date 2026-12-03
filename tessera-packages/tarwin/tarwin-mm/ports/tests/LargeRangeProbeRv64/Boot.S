/*
 * Bare-metal harness for the rv64 large-range probe.
 *
 * QEMU's firmware enters `_start` in S-mode with satp = 0, as section 6.6
 * hands the kernel a hart. The image is linked in the upper half and loaded
 * at physical addresses, so everything here names symbols relative to the
 * program counter: before translation is on that yields physical addresses,
 * afterwards the linked ones. `probe_boot` and `probe_high` are Probe.swift.
 * Output goes through the SBI console call because no device is mapped once
 * the kernel's tables are in force; that and the SBI reset call are the
 * harness's reporting path, not kernel functionality. The harness is
 * UserTranslationsProbeRv64's, whose U-mode entry this probe does not use.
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
   the linked address on the upper-half alias of the boot stack. Supervisor
   access to user pages (sstatus.SUM) stays off: the kernel reaches user
   memory through the direct map, and its own access to a user address is
   the fault the probe's last case expects. */
.balign 4
.globl probe_high_entry
.type probe_high_entry,@function
probe_high_entry:
    lpad 0
    lla t0, probe_trap
    csrw stvec, t0
    li t0, 0x40000                /* sstatus.SUM */
    csrc sstatus, t0
    csrw sscratch, zero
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

/* uint64_t probe_try_read(address, uint64_t *out): 1 when the load
   completed, 0 when it faulted; the fault's scause, stval and sepc are then
   what probe_last_cause, probe_last_value and probe_last_pc return. */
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

.type probe_recovered,@function
probe_recovered:
    lla t1, probe_recovery
    sd zero, 0(t1)
    li a0, 0
    ret

.macro saved_word name, symbol
.globl \name
.type \name,@function
\name:
    lla t1, \symbol
    ld a0, 0(t1)
    ret
.endm
saved_word probe_last_cause, probe_fault_cause
saved_word probe_last_value, probe_fault_value
saved_word probe_last_pc, probe_fault_pc

/* void probe_user_enter(uint64_t frame[5]): run user mode with a0 and a1
   from frame[0] and frame[1] at the program counter in frame[2], until it
   traps. On return frame[0] and frame[1] are user mode's a0 and a1,
   frame[2] is sepc, frame[3] scause and frame[4] stval. The user program
   uses no other register. While user mode runs sscratch holds the address
   of the kernel context saved here; it is zero otherwise, which is how the
   trap vector tells the two kinds of trap apart. */
.globl probe_user_enter
.type probe_user_enter,@function
probe_user_enter:
    addi sp, sp, -128
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    sd s4, 40(sp)
    sd s5, 48(sp)
    sd s6, 56(sp)
    sd s7, 64(sp)
    sd s8, 72(sp)
    sd s9, 80(sp)
    sd s10, 88(sp)
    sd s11, 96(sp)
    sd gp, 104(sp)
    sd tp, 112(sp)
    sd a0, 120(sp)
    csrw sscratch, sp
    ld t0, 16(a0)
    csrw sepc, t0
    li t0, 0x100                  /* sstatus.SPP: return to user mode */
    csrc sstatus, t0
    li t0, 0x20                   /* sstatus.SPIE off: no interrupts there */
    csrc sstatus, t0
    ld a1, 8(a0)
    ld a0, 0(a0)
    sret

/* The trap vector once the probe runs in the upper half. From user mode
   (sscratch nonzero): store the frame and return from probe_user_enter.
   From the kernel: record the trap and resume at the recovery address an
   access named, or fail. The temporaries used on the kernel path are dead
   across every recoverable access. */
.balign 4
.type probe_trap,@function
probe_trap:
    csrrw sp, sscratch, sp
    beqz sp, 1f
    /* sp is the kernel context; sscratch holds user sp, which is dropped. */
    ld t0, 120(sp)                /* frame */
    sd a0, 0(t0)
    sd a1, 8(t0)
    csrr t1, sepc
    sd t1, 16(t0)
    csrr t1, scause
    sd t1, 24(t0)
    csrr t1, stval
    sd t1, 32(t0)
    csrw sscratch, zero
    ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    ld s4, 40(sp)
    ld s5, 48(sp)
    ld s6, 56(sp)
    ld s7, 64(sp)
    ld s8, 72(sp)
    ld s9, 80(sp)
    ld s10, 88(sp)
    ld s11, 96(sp)
    ld gp, 104(sp)
    ld tp, 112(sp)
    addi sp, sp, 128
    ret
1:  csrrw sp, sscratch, sp        /* the kernel's sp back, sscratch zero */
    csrr t0, scause
    lla t1, probe_fault_cause
    sd t0, 0(t1)
    csrr t0, stval
    lla t1, probe_fault_value
    sd t0, 0(t1)
    csrr t0, sepc
    lla t1, probe_fault_pc
    sd t0, 0(t1)
    lla t1, probe_recovery
    ld t0, 0(t1)
    beqz t0, probe_unexpected_trap
    csrw sepc, t0
    sret

.section .rodata,"a",@progbits
pass_message: .asciz "TARWIN-MM-LARGE-RANGE-RV64\n"
fail_message: .asciz "FAIL "

.section .bss,"aw",@nobits
.balign 16
probe_recovery: .zero 8
probe_fault_cause: .zero 8
probe_fault_value: .zero 8
probe_fault_pc: .zero 8
.balign 4096
    .zero 65536
.globl probe_boot_stack_top
probe_boot_stack_top:
