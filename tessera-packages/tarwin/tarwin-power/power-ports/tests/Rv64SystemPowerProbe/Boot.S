/*
 * Bare-metal harness for TarwinPowerPorts' rv64 terminal-power probe.
 *
 * Firmware.S enters `_start` in S-mode with satp = 0. The probe runs at
 * physical addresses because the boundary under test is the SBI ECALL, not
 * translation. Output goes through the legacy SBI console call. Failure
 * uses QEMU's virt test device directly: the SRST firmware under test may
 * be in its refusal or malformed-return mode, so SRST itself is not a
 * dependable failure exit.
 */
.option norelax

.equ FWFT, 0x46574654
.equ FACTS, 0x0a000000
.equ TEST_DEVICE, 0x100000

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
    li a7, FWFT
    li a6, 0
    li a0, 1
    li a1, 1
    li a2, 1
    ecall
    bnez a0, probe_unexpected_trap
    li a7, FWFT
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
    call probe_main
    bnez a0, probe_fail_code
    li a0, 8                      /* terminal power returned without a failure code */
    j probe_fail_code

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

/* The failure exit. 0x13333 is the virt test device's failure exit, not an
 * SRST request: the mode of the SRST implementation being tested is irrelevant. */
.type probe_shutdown,@function
probe_shutdown:
    li t0, TEST_DEVICE
    li t1, 0x13333
    sw t1, 0(t0)
0:  wfi
    j 0b

/* uint64_t probe_firmware_facts(which): terminal-call facts in firmware's
 * a1 answer. The indexes are Firmware.S's: 0 calls, 1 bad operands,
 * 2 last reset type, 3 last reset reason. */
.globl probe_firmware_facts
.type probe_firmware_facts,@function
probe_firmware_facts:
    mv t0, a0
    li a7, FACTS
    li a6, 0
    mv a0, t0
    ecall
    mv a0, a1
    ret

/* void probe_firmware_set_mode(mode): refuse, malformed-return or accept. */
.globl probe_firmware_set_mode
.type probe_firmware_set_mode,@function
probe_firmware_set_mode:
    mv t0, a0
    li a7, FACTS
    li a6, 1
    mv a0, t0
    ecall
    ret

.section .rodata,"a",@progbits
fail_message: .asciz "FAIL "

.section .bss,"aw",@nobits
.balign 4096
    .zero 65536
.globl probe_boot_stack_top
probe_boot_stack_top:
