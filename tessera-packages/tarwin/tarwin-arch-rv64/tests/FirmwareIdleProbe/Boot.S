/*
 * Bare-metal harness for Tarwin's rv64 firmware-idle probe.
 *
 * Firmware.S enters `_start` in S-mode with satp = 0, as section 6.6 hands
 * the kernel a hart. The image is linked in the upper half and loaded at
 * physical addresses, so everything here names symbols relative to the
 * program counter. `probe_boot` and `probe_high` are Probe.swift. Output
 * goes through the SBI console call because no device is mapped once the
 * kernel's tables are in force.
 */
.option norelax

.equ SHADOW_TOP, 0xffffa00000001000   /* Probe.swift maps the page below */
.equ PATTERN, 0x7061747465726e00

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
    /* Landing pads and shadow stacks, locked, as the kernel entry asks. */
    li a7, 0x46574654
    li a6, 0
    li a0, 1
    li a1, 1
    li a2, 1
    ecall
    bnez a0, probe_unexpected_trap
    li a7, 0x46574654
    li a6, 0
    li a0, 2
    li a1, 1
    li a2, 1
    ecall
    bnez a0, probe_unexpected_trap
    li t0, 0xc
    csrs senvcfg, t0
    li t0, 0x6600                 /* FS and VS, as the kernel entry leaves them */
    csrs sstatus, t0
    call probe_boot
    j probe_fail_code

/* The continuation `probe_boot` enters the transition root with: running at
   the linked address on the upper-half alias of the boot stack. The hart
   stays on the transition root, as a kernel that keeps it for idle does not
   need to: the routine under test restores whatever satp it found. */
.balign 4
.globl probe_high_entry
.type probe_high_entry,@function
probe_high_entry:
    lpad 0
    lla t0, probe_unexpected_trap
    csrw stvec, t0
    li t0, SHADOW_TOP
    csrw 0x011, t0                /* ssp */
    call probe_high
    bnez a0, probe_fail_code
    lla a0, pass_message
    call probe_write
    j probe_shutdown

/* A trap nothing asked for. */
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
    li a7, 0x53525354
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
address_of probe_block_address, probe_block
address_of probe_words_address, probe_words

/* The routine under test, reached by every caller through this (the image
   is linked with --wrap): the callee-saved registers, gp and tp hold known
   values across the call and any that comes back different is recorded in
   probe_damage as a bit (s0...s11 are bits 0...11, gp 12, tp 13). The
   routine's own result is returned untouched. */
.globl __wrap_tarwin_rv64_hart_suspend
.type __wrap_tarwin_rv64_hart_suspend,@function
__wrap_tarwin_rv64_hart_suspend:
    lpad 0
    addi sp, sp, -128
    sd ra, 0(sp)
.irp n,0,1,2,3,4,5,6,7,8,9,10,11
    sd s\n, 8 + 8*\n(sp)
.endr
    sd gp, 104(sp)
    sd tp, 112(sp)
    li t0, PATTERN
.irp n,0,1,2,3,4,5,6,7,8,9,10,11
    addi s\n, t0, \n
.endr
    addi gp, t0, 12
    addi tp, t0, 13
    call __real_tarwin_rv64_hart_suspend
    li t0, PATTERN
    li t1, 0
.irp n,0,1,2,3,4,5,6,7,8,9,10,11
    addi t2, t0, \n
    xor t2, t2, s\n
    snez t2, t2
    slli t2, t2, \n
    or t1, t1, t2
.endr
    addi t2, t0, 12
    xor t2, t2, gp
    snez t2, t2
    slli t2, t2, 12
    or t1, t1, t2
    addi t2, t0, 13
    xor t2, t2, tp
    snez t2, t2
    slli t2, t2, 13
    or t1, t1, t2
    lla t0, probe_damage
    ld t2, 0(t0)
    or t2, t2, t1
    sd t2, 0(t0)
    ld ra, 0(sp)
.irp n,0,1,2,3,4,5,6,7,8,9,10,11
    ld s\n, 8 + 8*\n(sp)
.endr
    ld gp, 104(sp)
    ld tp, 112(sp)
    addi sp, sp, 128
    ret

.globl probe_damage_word
.type probe_damage_word,@function
probe_damage_word:
    lla t0, probe_damage
    ld a0, 0(t0)
    ret

/* Give every register the suspend block can hold a value the firmware's
   scrub does not leave behind. Interrupts are off. */
.globl probe_seed_state
.type probe_seed_state,@function
probe_seed_state:
    li t0, 0x5c5c5c5c5c5c5c5c
    csrw sscratch, t0
    li t0, 5
    csrw scounteren, t0
    li t0, 1
    csrs senvcfg, t0              /* FIOM */
    li t0, 0x40000
    csrs sstatus, t0              /* SUM */
    li t0, 0x200000
    csrs 0x600, t0                /* hstatus.VTW */
    li t0, 0x100
    csrw 0x602, t0                /* hedeleg */
    li t0, 0x444
    csrw 0x603, t0                /* hideleg */
    li t0, 0x444
    csrw 0x604, t0                /* hie */
    li t0, 7
    csrw 0x606, t0                /* hcounteren */
    li t0, -1
    csrw 0x607, t0                /* hgeie: whatever the hart has */
    li t0, 1
    csrw 0x60a, t0                /* henvcfg.FIOM */
    li t0, 1
    slli t0, t0, 62
    csrw 0x60c, t0                /* hstateen0.ENVCFG */
    li t0, 1
    slli t0, t0, 63
    csrw 0x60d, t0                /* hstateen1.SE0 */
    csrw 0x60e, t0                /* hstateen2.SE0 */
    csrw 0x60f, t0                /* hstateen3.SE0 */
    li t0, 0x72
    csrw 0x150, t0
    li t0, 5
    csrw 0x151, t0                /* eithreshold */
    li t0, 0xc0
    csrw 0x150, t0
    li t0, 0xff00
    csrw 0x151, t0
    li t0, 0xc2
    csrw 0x150, t0
    li t0, 0xf0f0f0f0
    csrw 0x151, t0
    li t0, 0xc6
    csrw 0x150, t0
    li t0, 1
    slli t0, t0, 62
    csrw 0x151, t0
    li t0, 0x70
    csrw 0x150, t0
    li t0, 1
    csrw 0x151, t0                /* eidelivery */
    csrw 0x150, zero
    ret

/* void probe_snapshot(uint64_t words[26]): the same registers, read. */
.globl probe_snapshot
.type probe_snapshot,@function
probe_snapshot:
    csrr t0, satp
    sd t0, 0(a0)
    csrr t0, stvec
    sd t0, 8(a0)
    csrr t0, sscratch
    sd t0, 16(a0)
    csrr t0, sie
    sd t0, 24(a0)
    csrr t0, sstatus
    sd t0, 32(a0)
    csrr t0, senvcfg
    sd t0, 40(a0)
    csrr t0, scounteren
    sd t0, 48(a0)
    csrr t0, 0x14d
    sd t0, 56(a0)
    csrr t0, 0x011
    sd t0, 64(a0)
    csrr t0, 0x600
    sd t0, 72(a0)
    csrr t0, 0x602
    sd t0, 80(a0)
    csrr t0, 0x603
    sd t0, 88(a0)
    csrr t0, 0x604
    sd t0, 96(a0)
    csrr t0, 0x606
    sd t0, 104(a0)
    csrr t0, 0x60a
    sd t0, 112(a0)
    csrr t0, 0x607
    sd t0, 120(a0)
    csrr t0, 0x60c
    sd t0, 176(a0)
    csrr t0, 0x60d
    sd t0, 184(a0)
    csrr t0, 0x60e
    sd t0, 192(a0)
    csrr t0, 0x60f
    sd t0, 200(a0)
    csrr t3, 0x150
    li t0, 0x70
    csrw 0x150, t0
    csrr t0, 0x151
    sd t0, 128(a0)
    li t0, 0x72
    csrw 0x150, t0
    csrr t0, 0x151
    sd t0, 136(a0)
.irp n,0,1,2,3
    li t0, 0xc0 + 2*\n
    csrw 0x150, t0
    csrr t0, 0x151
    sd t0, 144 + 8*\n(a0)
.endr
    csrw 0x150, t3
    ret

/* uint64_t probe_pending(void): sip. */
.globl probe_pending
.type probe_pending,@function
probe_pending:
    csrr a0, sip
    ret

/* uint64_t probe_firmware_facts(which): 0 hart_suspend calls firmware
   received, 1 how many lost the hart, 2 the last suspend type. */
.globl probe_firmware_facts
.type probe_firmware_facts,@function
probe_firmware_facts:
    mv t0, a0
    li a7, 0x0a000000
    li t1, 2
    bne t0, t1, 1f
    li a6, 1
    ecall
    mv a0, a1
    ret
1:  li a6, 0
    ecall
    beqz t0, 2f
    mv a0, a1
2:  ret

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-FIRMWARE-IDLE\n"
fail_message: .asciz "FAIL "

.section .bss,"aw",@nobits
.balign 64
.globl probe_block
probe_block: .zero 640
.balign 64
probe_words: .zero 64
probe_damage: .zero 8
.balign 4096
    .zero 65536
.globl probe_boot_stack_top
probe_boot_stack_top:
