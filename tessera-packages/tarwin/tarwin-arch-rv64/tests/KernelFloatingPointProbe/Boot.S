/*
 * Bare-metal harness for Tarwin's rv64 kernel floating-point bracket (Tarwin
 * sections 8.1 rule 2 and 12.10 rule 2), run on QEMU.
 *
 * The firmware (the preemption probe's Monitor.S) enters `_start` in S-mode
 * with satp = 0, as section 6.6 hands the kernel a hart. The image is linked
 * in the upper half and loaded at physical addresses. `_start` maps the
 * gigabyte the image is in twice (at its physical address and at the
 * kernel's upper-half address) and continues in Probe.swift at its linked
 * address. The vector code below is the only code of the image that touches
 * a floating-point or vector register besides the port's own save and
 * restore; it moves whole vector registers only, the forms the firmware can
 * perform for an emulator without the vector extension. The SBI console and
 * reset calls are the harness's reporting path, not kernel functionality.
 */
.option norelax

.equ PROBE_OFFSET, 0xffff800000000000
.equ MEMORY_BASE, 0x80000000
.equ STACK_BYTES, 32768
.equ SHADOW_BYTES, 4096
.equ LANE_FRAMES, 4
.equ FRAME_BYTES, 8192          /* a frame of a hart with 128-byte registers */
.equ IMAGE_BYTES, 4096          /* thirty-two such registers */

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
    /* Floating-point and vector state on, as the kernel's entry leaves
       them. */
    li t0, 0x6600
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
address_of probe_shadow_top, probe_shadow_top_label
address_of probe_lane_address, probe_lane
address_of probe_scratch_address, probe_scratch

.globl probe_stack_pointer
probe_stack_pointer:
    mv a0, sp
    ret

/* An image of v0 to v31 for the running context: the exception stack's
   handler and the thread it interrupted each have their own, because the
   handler runs this code while the thread is in the middle of it.
   t6 = the image. */
.macro image_address
    lla t6, probe_image
    lla t5, probe_exception_stack_bottom_label
    bltu sp, t5, 1f
    lla t5, probe_exception_stack_top_label
    bgeu sp, t5, 1f
    li t5, IMAGE_BYTES
    add t6, t6, t5
1:
.endm

/* void probe_vector_load(seed, fcsr, vcsr): a recognizable state in every
   register a bracket covers. f(n) holds seed + n; word k of the v0..v31
   image holds seed + 64 + k; fcsr and vcsr are the ones given; vl is bits 12 to 14 of the
   seed and vtype names 16-bit elements, tail and mask agnostic. */
.globl probe_vector_load
.type probe_vector_load,@function
probe_vector_load:
    lpad 0
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    addi t0, a0, \n
    fmv.d.x f\n, t0
.endr
    fscsr a1
    image_address
    csrr t2, vlenb
    slli t2, t2, 2                /* words in the image: 32 * vlenb / 8 */
    addi t0, a0, 64
    mv t1, t6
2:  sd t0, 0(t1)
    addi t0, t0, 1
    addi t1, t1, 8
    addi t2, t2, -1
    bnez t2, 2b
    csrr t2, vlenb
    slli t2, t2, 3                /* bytes in a group of eight registers */
    vl8re8.v v0, (t6)
    add t6, t6, t2
    vl8re8.v v8, (t6)
    add t6, t6, t2
    vl8re8.v v16, (t6)
    add t6, t6, t2
    vl8re8.v v24, (t6)
    li t0, 0xc1                   /* e16, m2, ta, ma */
    srli t1, a0, 12
    andi t1, t1, 7
    vsetvl zero, t1, t0
    csrw vcsr, a2
    ret

/* uint64_t probe_vector_check(seed): 0 when f0 to f31, v0 to v31, vl and
   vtype hold what probe_vector_load(seed, ...) left; otherwise 1 for a
   floating-point register, 2 for a vector register, 3 for vl or vtype. */
.globl probe_vector_check
.type probe_vector_check,@function
probe_vector_check:
    lpad 0
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    addi t0, a0, \n
    fmv.x.d t1, f\n
    bne t0, t1, 7f
.endr
    image_address
    mv t1, t6
    csrr t2, vlenb
    slli t2, t2, 3
    vs8r.v v0, (t6)
    add t6, t6, t2
    vs8r.v v8, (t6)
    add t6, t6, t2
    vs8r.v v16, (t6)
    add t6, t6, t2
    vs8r.v v24, (t6)
    srli t2, t2, 1                /* words in the image */
    addi t0, a0, 64
2:  ld t3, 0(t1)
    bne t3, t0, 8f
    addi t0, t0, 1
    addi t1, t1, 8
    addi t2, t2, -1
    bnez t2, 2b
    csrr t0, vl
    srli t1, a0, 12
    andi t1, t1, 7
    bne t0, t1, 9f
    csrr t0, vtype
    li t1, 0xc1
    bne t0, t1, 9f
    li a0, 0
    ret
7:  li a0, 1
    ret
8:  li a0, 2
    ret
9:  li a0, 3
    ret

/* uint64_t probe_fcsr(void), probe_vcsr(void), probe_vstart(void) */
.globl probe_fcsr
probe_fcsr:
    frcsr a0
    ret
.globl probe_vcsr
probe_vcsr:
    csrr a0, vcsr
    ret
.globl probe_vstart
probe_vstart:
    csrr a0, vstart
    ret

/* uint64_t probe_vector_soak(seed, fcsr, vcsr, iterations): kernel
   floating-point code. Loads the pattern and then, `iterations` times, adds
   one to every floating-point register through its bits and takes it off
   again, checking the pattern, fcsr and vcsr each time. 0, or nonzero as
   soon as anything differs from what this code left there. */
.globl probe_vector_soak
.type probe_vector_soak,@function
probe_vector_soak:
    lpad 0
    addi sp, sp, -48
    sd ra, 0(sp)
    sd s0, 8(sp)
    sd s1, 16(sp)
    sd s2, 24(sp)
    sd s3, 32(sp)
    mv s0, a0
    mv s1, a1
    mv s2, a2
    mv s3, a3
    call probe_vector_load
1:
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.x.d t0, f\n
    addi t0, t0, 1
    fmv.d.x f\n, t0
.endr
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.x.d t0, f\n
    addi t0, t0, -1
    fmv.d.x f\n, t0
.endr
    mv a0, s0
    call probe_vector_check
    bnez a0, 9f
    frcsr t0
    bne t0, s1, 8f
    csrr t0, vcsr
    bne t0, s2, 8f
    addi s3, s3, -1
    bnez s3, 1b
    li a0, 0
    j 9f
8:  li a0, 64
9:  ld ra, 0(sp)
    ld s0, 8(sp)
    ld s1, 16(sp)
    ld s2, 24(sp)
    ld s3, 32(sp)
    addi sp, sp, 48
    ret

.section .rodata,"a",@progbits
.balign 8
high_entry_address: .quad high_entry
pass_message: .asciz "RV64-KERNEL-FLOATING-POINT\n"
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
/* The lane's frames, two more for the probe's own snapshots, and the two
   register images of the vector code. */
.balign 64
probe_lane: .zero LANE_FRAMES * FRAME_BYTES
probe_scratch: .zero 2 * FRAME_BYTES
probe_image: .zero 2 * IMAGE_BYTES
