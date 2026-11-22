/* Kernel half of the rv64 user-trap probe: S-mode (entered through OpenSBI)
 * with Sv39 translation on, one process image mapped for U-mode, the trap
 * vector, and the user copy accessors with their fault fixup.
 *
 * Address map (identity; everything else is unmapped):
 *   0x00000000..0x40000000  devices (the UART), S-mode read/write
 *   0x80200000..0x80600000  kernel, S-mode only
 *   0x80600000..0x80800000  process image, U-mode read/write/execute
 */
.equ USER_BASE, 0x80600000
.equ USER_END,  0x80800000
.equ SUM, 0x40000
.equ FRAME, 272

.section .text.boot,"ax",@progbits
.globl _start
_start:
    la sp, kernel_stack_top
    la t0, trap_entry
    csrw stvec, t0
    csrw sscratch, zero             /* zero while the kernel runs */
    csrw sie, zero
    li t0, 0x6000                   /* FS: floating point usable in U-mode */
    csrs sstatus, t0

    la t0, table_root
    li t1, 0xc7                     /* V R W A D: devices, one gigapage at 0 */
    sd t1, 0(t0)
    la t1, table_l2
    srli t2, t1, 12
    slli t2, t2, 10
    ori t2, t2, 1
    sd t2, 16(t0)                   /* 0x80000000..0xc0000000 */
    li t2, ((0x80200000 >> 12) << 10) | 0xcf  /* V R W X A D */
    sd t2, 8(t1)
    li t2, ((0x80400000 >> 12) << 10) | 0xcf
    sd t2, 16(t1)
    li t2, ((USER_BASE >> 12) << 10) | 0xdf   /* and U */
    sd t2, 24(t1)
    srli t0, t0, 12
    li t1, 8 << 60                  /* Sv39 */
    or t0, t0, t1
    csrw satp, t0
    sfence.vma

    call probe_kernel_start         /* a0 = the process's first handle name */
    li a1, 0x80200000               /* outside the user range */
    li a2, 0x90000000               /* in the user range, nothing mapped */
    li t0, 0x100                    /* SPP: return to U-mode */
    csrc sstatus, t0
    li t0, USER_BASE
    csrw sepc, t0
    la t0, kernel_stack_top
    csrw sscratch, t0
    li sp, USER_END
    sret

/* void probe_finish(const char *line, uint64_t failed): print, then shut down. */
.globl probe_finish
probe_finish:
    li t1, 0x10000000
1:  lbu t0, 0(a0)
    beqz t0, 3f
2:  lbu t2, 5(t1)
    andi t2, t2, 0x20
    beqz t2, 2b
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
3:  lbu t2, 5(t1)                   /* let the last byte leave */
    andi t2, t2, 0x40
    beqz t2, 3b
    li a7, 8                        /* SBI legacy shutdown */
    ecall
4:  j 4b

/* User copy accessors (Tarwin §10.3): the caller has checked the address
 * against the user range; sstatus.SUM is open only around the one access.
 * Each returns 0, or 1 through user_access_fixup when the access faulted.
 */
.balign 4
user_access_begin:
.globl probe_user_load8
probe_user_load8:
    li t0, SUM
    csrs sstatus, t0
    lbu t1, 0(a0)
    csrc sstatus, t0
    sb t1, 0(a1)
    li a0, 0
    ret
.globl probe_user_store8
probe_user_store8:
    li t0, SUM
    csrs sstatus, t0
    sb a1, 0(a0)
    csrc sstatus, t0
    li a0, 0
    ret
.globl probe_user_load64
probe_user_load64:
    li t0, SUM
    csrs sstatus, t0
    ld t1, 0(a0)
    csrc sstatus, t0
    sd t1, 0(a1)
    li a0, 0
    ret
.globl probe_user_store64
probe_user_store64:
    li t0, SUM
    csrs sstatus, t0
    sd a1, 0(a0)
    csrc sstatus, t0
    li a0, 0
    ret
user_access_end:
user_access_fixup:
    li t0, SUM
    csrc sstatus, t0
    li a0, 1
    ret

.globl probe_image_base
.globl probe_range_begin
probe_image_base:
probe_range_begin:
    li a0, USER_BASE
    ret
.globl probe_range_end
probe_range_end:
    li a0, 0xc0000000
    ret
.globl probe_kernel_memory
probe_kernel_memory:
    la a0, kernel_memory
    ret

/* The freestanding memory routines the compiler may call. */
.globl memset
memset:
    mv t0, a0
1:  beqz a2, 2f
    sb a1, 0(t0)
    addi t0, t0, 1
    addi a2, a2, -1
    j 1b
2:  ret
.globl memcpy
.globl memmove
memcpy:
memmove:
    bgtu a0, a1, 3f
    mv t0, a0
1:  beqz a2, 2f
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a1, a1, 1
    addi t0, t0, 1
    addi a2, a2, -1
    j 1b
2:  ret
3:  beqz a2, 2b
    addi a2, a2, -1
    add t0, a1, a2
    lbu t1, 0(t0)
    add t0, a0, a2
    sb t1, 0(t0)
    j 3b

kernel_fault:
    la a0, kernel_fault_line
    li a1, 1
    j probe_finish

.balign 4
trap_entry:
    csrrw sp, sscratch, sp
    bnez sp, from_user
    /* From the kernel: t0..t2 are scratch in the leaf accessors, the only
     * code allowed to fault here. */
    csrrw sp, sscratch, sp
    csrr t0, sepc
    la t1, user_access_begin
    bltu t0, t1, kernel_fault
    la t1, user_access_end
    bgeu t0, t1, kernel_fault
    la t0, user_access_fixup
    csrw sepc, t0
    sret

from_user:
    /* Frame: x0..x31 at 0..248, then sepc and sstatus, which a fault taken
     * inside a copy accessor overwrites. The kernel never touches the
     * floating-point registers, so they pass through unchanged. */
    addi sp, sp, -FRAME
    sd x1, 8(sp)
    .irp n, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    sd x\n, (\n * 8)(sp)
    .endr
    csrrw t0, sscratch, zero        /* the process's sp; zero: in the kernel */
    sd t0, 16(sp)
    sd zero, 0(sp)
    csrr a1, scause
    csrr a2, sstatus
    csrr a3, sepc
    sd a3, 256(sp)
    sd a2, 264(sp)
    mv a0, sp
    call probe_trap                 /* returns only to resume the caller */
    ld t0, 256(sp)
    ld t1, 264(sp)
    addi t0, t0, 4                  /* resume after the ecall */
    csrw sepc, t0
    csrw sstatus, t1
    addi t0, sp, FRAME
    csrw sscratch, t0
    ld x1, 8(sp)
    .irp n, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    ld x\n, (\n * 8)(sp)
    .endr
    ld sp, 16(sp)
    sret

.section .rodata,"a",@progbits
kernel_fault_line: .asciz "USER-TRAP-PROBE-FAILED kernel fault\n"

.section .bss,"aw",@nobits
.balign 4096
table_root: .space 4096
table_l2: .space 4096
kernel_memory: .space 32768
.space 65536
kernel_stack_top:

/* The separately linked process image, at the address it was linked for. */
.section .user,"awx",@progbits
.incbin USER_IMAGE
