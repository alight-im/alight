/* Bare-metal execution probe for the rv64 kernel-trap entry object.
 *
 * QEMU/OpenSBI enters in S-mode. The harness installs the real Entry.S trap
 * vector, publishes one pinned per-CPU block and executes one outer EBREAK
 * whose dispatcher intentionally raises one nested EBREAK. The measured entry,
 * nesting, whole-integer-frame save/restore, frame mutation and SRET paths are
 * the real architecture object. User-mode sscratch/SSP transitions are outside
 * this kernel-entry probe.
 */

.macro LOAD_ARCH_STATE
    li ra, 4352
    li gp, 4625
    li t0, 4898
    li t1, 5171
    li t2, 5444
    li s0, 5717
    li s1, 5990
    li a0, 6263
    li a1, 6536
    li a2, 6809
    li a3, 7082
    li a4, 7355
    li a5, 7628
    li a6, 7901
    li a7, 8174
    li s2, 8447
    li s3, 8720
    li s4, 8993
    li s5, 9266
    li s6, 9539
    li s7, 9812
    li s8, 10085
    li s9, 10358
    li s10, 10631
    li s11, 10904
    li t3, 11177
    li t4, 11450
    li t5, 11723
    li t6, 11996
.endm

.macro STORE_STATE_BEFORE
    sd ra, 0(sp)
    sd gp, 8(sp)
    sd t0, 16(sp)
    sd t1, 24(sp)
    sd t2, 32(sp)
    sd s0, 40(sp)
    sd s1, 48(sp)
    sd a0, 56(sp)
    sd a1, 64(sp)
    sd a2, 72(sp)
    sd a3, 80(sp)
    sd a4, 88(sp)
    sd a5, 96(sp)
    sd a6, 104(sp)
    sd a7, 112(sp)
    sd s2, 120(sp)
    sd s3, 128(sp)
    sd s4, 136(sp)
    sd s5, 144(sp)
    sd s6, 152(sp)
    sd s7, 160(sp)
    sd s8, 168(sp)
    sd s9, 176(sp)
    sd s10, 184(sp)
    sd s11, 192(sp)
    sd t3, 200(sp)
    sd t4, 208(sp)
    sd t5, 216(sp)
    sd t6, 224(sp)
.endm

.macro STORE_STATE_AFTER
    sd ra, 256(sp)
    sd gp, 264(sp)
    sd t0, 272(sp)
    sd t1, 280(sp)
    sd t2, 288(sp)
    sd s0, 296(sp)
    sd s1, 304(sp)
    sd a0, 312(sp)
    sd a1, 320(sp)
    sd a2, 328(sp)
    sd a3, 336(sp)
    sd a4, 344(sp)
    sd a5, 352(sp)
    sd a6, 360(sp)
    sd a7, 368(sp)
    sd s2, 376(sp)
    sd s3, 384(sp)
    sd s4, 392(sp)
    sd s5, 400(sp)
    sd s6, 408(sp)
    sd s7, 416(sp)
    sd s8, 424(sp)
    sd s9, 432(sp)
    sd s10, 440(sp)
    sd s11, 448(sp)
    sd t3, 456(sp)
    sd t4, 464(sp)
    sd t5, 472(sp)
    sd t6, 480(sp)
.endm

.macro CLOBBERS_ARCH_STATE
    li ra, 0x6666
    li gp, 0x6666
    li t0, 0x6666
    li t1, 0x6666
    li t2, 0x6666
    li s0, 0x6666
    li s1, 0x6666
    li a0, 0x6666
    li a1, 0x6666
    li a2, 0x6666
    li a3, 0x6666
    li a4, 0x6666
    li a5, 0x6666
    li a6, 0x6666
    li a7, 0x6666
    li s2, 0x6666
    li s3, 0x6666
    li s4, 0x6666
    li s5, 0x6666
    li s6, 0x6666
    li s7, 0x6666
    li s8, 0x6666
    li s9, 0x6666
    li s10, 0x6666
    li s11, 0x6666
    li t3, 0x6666
    li t4, 0x6666
    li t5, 0x6666
    li t6, 0x6666
.endm

.section .text.boot,"ax",@progbits
.balign 4
.globl _start
_start:
    csrw sie, zero
    csrw sscratch, zero
    la sp, boot_stack_top
    mv fp, zero

    /* While in the kernel, tp is the pinned per-CPU base and sscratch zero. */
    la tp, percpu
    la t0, exception_stack_top
    sd t0, 0(tp)                  /* exception stack top */
    sd zero, 8(tp)                /* nesting count */
    sd zero, 16(tp)
    sd zero, 24(tp)
    sd zero, 32(tp)
    sd zero, 40(tp)
    sd zero, 48(tp)
    sd zero, 56(tp)
    sd zero, 64(tp)

    la t0, tarwin_rv64_trap_entry
    csrw stvec, t0                /* direct mode: low two bits are zero */

    addi sp, sp, -512
    LOAD_ARCH_STATE
    STORE_STATE_BEFORE
first_ebreak:
    .word 0x00100073              /* ebreak */
first_ebreak_return:
    STORE_STATE_AFTER
    call compare_state
    li t0, 1
    bne a0, t0, fail_copy

    ld t0, outer_dispatch_count
    li t1, 1
    bne t0, t1, fail_copy
    ld t0, inner_dispatch_count
    li t1, 1
    bne t0, t1, fail_copy
    ld t0, dispatch_bad
    bnez t0, fail_copy
    ld t0, 8(tp)                  /* entry/exit nesting is balanced */
    bnez t0, fail_copy

    la a0, pass_message
    call write_uart
    j shutdown

fail_copy:
    la a0, failure_message
    call write_uart
    j shutdown

/* Compare the 29 qwords at 0(sp) with the post-exception image at 256(sp).
 * This routine runs only after the live state has already been stored, so its
 * register use cannot hide a restoration error.
 */
.balign 4
compare_state:
    li t0, 0
    li t4, 232                    /* 29 qwords */
1:
    add t1, sp, t0
    ld t2, 0(t1)
    ld t3, 256(t1)
    bne t2, t3, 9f
    addi t0, t0, 8
    bne t0, t4, 1b
    li a0, 1
    ret
9:  li a0, 0
    ret

/* Composition-owned exception dispatch. Validate the normalized frame shape,
 * use EBREAK once at the outer depth, verify the inner round trip, and then
 * destroy every frame-owned integer register before returning. ra survives on
 * the dispatcher's own stack only so control can reach the real restore path;
 * tp remains the architectural per-CPU invariant.
 */
.balign 4
/* No thread work is ever requested here. */
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    addi sp, sp, -528
    sd ra, 512(sp)

    ld t0, 264(a0)                /* scause */
    li t1, 3                      /* breakpoint */
    bne t0, t1, 9f
    ld t0, 288(a0)                /* from-user flag */
    bnez t0, 9f
    ld t0, 256(a0)                /* sstatus */
    andi t0, t0, 0x100            /* SPP: previous privilege supervisor */
    beqz t0, 9f

    ld t1, 248(a0)                /* sepc */
    ld t2, 8(tp)                  /* active exception nesting depth */
    li t3, 1
    beq t2, t3, 1f
    li t3, 2
    beq t2, t3, 2f
    j 9f

1:  la t3, first_ebreak
    bne t1, t3, 9f
    addi t1, t1, 4
    sd t1, 248(a0)                /* resume after the four-byte EBREAK */
    la t3, outer_dispatch_count
    ld t4, 0(t3)
    addi t4, t4, 1
    sd t4, 0(t3)

    /* Prove the nested round trip with the same complete integer state. */
    LOAD_ARCH_STATE
    STORE_STATE_BEFORE
nested_ebreak:
    .word 0x00100073              /* ebreak */
nested_ebreak_return:
    STORE_STATE_AFTER
    call compare_state
    li t0, 1
    beq a0, t0, 3f
    j 9f
3:  CLOBBERS_ARCH_STATE
    j 8f

2:  la t3, nested_ebreak
    bne t1, t3, 9f
    addi t1, t1, 4
    sd t1, 248(a0)                /* resume after the four-byte EBREAK */
    la t3, inner_dispatch_count
    ld t4, 0(t3)
    addi t4, t4, 1
    sd t4, 0(t3)
    CLOBBERS_ARCH_STATE
    j 8f

9:  la t3, dispatch_bad
    ld t4, 0(t3)
    addi t4, t4, 1
    sd t4, 0(t3)

8:  ld ra, 512(sp)
    addi sp, sp, 528
    ret


/* a0 names a NUL-terminated harness message. UART0 is polling-only here. */
write_uart:
    li t1, 0x10000000
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

shutdown:
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  wfi
    j 0b

/* Composition symbols referenced by Entry.S but unreachable in this probe. */
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    j fail_copy

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-EXCEPTION-VECTOR-NESTED\n"
failure_message: .asciz "RV64-EXCEPTION-VECTOR-FAILED\n"

.section .data,"aw",@progbits
.balign 8
outer_dispatch_count: .quad 0
inner_dispatch_count: .quad 0
dispatch_bad:         .quad 0

.section .bss,"aw",@nobits
.balign 16
percpu:
    .zero 4096
.balign 16
    .zero 24576
exception_stack_top:
.balign 16
    .zero 16384
boot_stack_top:
