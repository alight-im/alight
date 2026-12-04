/*
 * Entry of the recovery kernel on rv64 (Tarwin.md section 6.6): tarboot
 * enters here in HS-mode with satp = 0, interrupts disabled, a0 = hart
 * identifier and a1 = physical address of the boot information block, at
 * the physical placement it chose, after sliding the image's relative
 * relocations to the virtual base it drew. Until that base is mapped every
 * relocated pointer names nothing, so this file maps it before any compiled
 * code runs, under Sv48 (the kernel's positions lie in the top terabyte,
 * which Sv39 cannot name):
 *
 *   upper half   the image at its virtual base, in 4 KiB pages: code
 *                read-only and executable, constants read-only, data
 *                writable; nothing both writable and executable.
 *   lower half   an identity map of the machine's devices and RAM in 1 GiB
 *                pages, never executable once the kernel runs in the upper
 *                half. The recovery program reaches the boot information,
 *                the memory it is told about and the UART through it.
 *
 * Every leaf has its accessed and dirty bits set: the machine may fault
 * instead of setting them (Svade).
 *
 * A chain may have landing pads enforced in supervisor mode, so the entry,
 * the one address this file jumps to through a register and every function
 * compiled code may call begin with a landing pad of label 0; where pads
 * are not enforced it does nothing.
 *
 * The machine is QEMU's `virt`: devices below 2 GiB, RAM from 2 GiB
 * (RECOVERY_RAM_GIGS pages of 1 GiB, 8 unless the build says otherwise).
 */
.equ PAGE, 0x4000                       /* kernel.ld puts _start one PAGE in */
.equ SMALL, 0x1000
.equ DEVICE_GIGS, 2
#ifndef RECOVERY_RAM_GIGS
#define RECOVERY_RAM_GIGS 8
#endif

.equ PTE_TABLE, 0x01                    /* valid, no permission: the next level */
.equ PTE_READ, 0x43                     /* valid, readable, accessed */
.equ PTE_CODE, 0x4b                     /* valid, readable, executable, accessed */
.equ PTE_DATA, 0xc7                     /* valid, readable, writable, accessed, dirty */

.macro lpad0
    .option push
    .option norvc
    auipc zero, 0
    .option pop
.endm

.section .text.startup,"ax"
.balign 4
.globl _start
_start:
    lpad0
    csrw sie, zero
    csrci sstatus, 2
    lla t0, stop
    csrw stvec, t0
    mv s1, a1                           /* the boot information block */
    csrr t0, satp
    bnez t0, stop_refused
    li t3, PAGE
    lla s2, _start
    sub s2, s2, t3                      /* physical base */
    li t4, SMALL - 1
    and t0, s2, t4
    bnez t0, stop_refused
    lla t0, recovery_start_slot
    ld s3, 0(t0)
    sub s3, s3, t3                      /* virtual base: the slot names _start */
    and t0, s3, t4
    bnez t0, stop_refused
    srai t0, s3, 47                     /* an upper-half address of Sv48 */
    addi t0, t0, 1
    bnez t0, stop_refused

    /* The image's zero-initialized memory, which holds the tables below. */
    lla t0, recovery_bss_start
    lla t1, recovery_image_end
1:  bgeu t0, t1, 2f
    sd zero, 0(t0)
    addi t0, t0, 8
    j 1b
2:
    /* Lower half: the root's first entry names a table of 1 GiB pages. */
    lla s4, recovery_root
    lla s5, recovery_low_gigs
    srli t0, s5, 12
    slli t0, t0, 10
    ori t0, t0, PTE_TABLE
    sd t0, 0(s4)
    li t1, 0                            /* page number */
    li t2, DEVICE_GIGS + RECOVERY_RAM_GIGS
3:  slli t0, t1, 28
    ori t0, t0, PTE_DATA
    slli t5, t1, 3
    add t5, t5, s5
    sd t0, 0(t5)
    addi t1, t1, 1
    bltu t1, t2, 3b
    /* The pages holding this image are read-only and executable until the
     * kernel has left them for the upper half. */
    lla s6, recovery_image_end          /* physical end of the image */
    addi t0, s6, -1
    srli s8, t0, 30                     /* last page of the image */
    srli s7, s2, 30                     /* first page of the image */
    bgeu s8, t2, stop_refused
    li t0, DEVICE_GIGS
    bltu s7, t0, stop_refused
    mv t1, s7
4:  slli t0, t1, 28
    ori t0, t0, PTE_CODE
    slli t5, t1, 3
    add t5, t5, s5
    sd t0, 0(t5)
    addi t1, t1, 1
    bleu t1, s8, 4b

    /* Upper half: every page of the image but those before _start, which
     * hold only headers. s9 is the next unused table page. */
    lla s9, recovery_table_pool
    lla s10, recovery_table_pool_end
    lla a2, recovery_text_end
    lla a3, recovery_relro_end
    add a4, s2, t3                      /* physical address of the page */
5:  bgeu a4, s6, 8f
    /* The page's entry by what it holds. */
    li a5, PTE_CODE
    bltu a4, a2, 6f
    li a5, PTE_READ
    bltu a4, a3, 6f
    li a5, PTE_DATA
6:  srli t0, a4, 12
    slli t0, t0, 10
    or a5, a5, t0
    sub a6, a4, s2
    add a6, a6, s3                      /* the page's virtual address */
    /* Walk from the root, making the tables on the way. */
    mv a7, s4
    srli t1, a6, 39
    andi t1, t1, 511
    jal t0, next_table
    srli t1, a6, 30
    andi t1, t1, 511
    jal t0, next_table
    srli t1, a6, 21
    andi t1, t1, 511
    jal t0, next_table
    srli t1, a6, 12
    andi t1, t1, 511
    slli t1, t1, 3
    add t1, t1, a7
    sd a5, 0(t1)
    li t0, SMALL
    add a4, a4, t0
    j 5b
8:
    /* Sv48, or nothing: a hart without it keeps satp as it was. */
    srli t0, s4, 12
    li t1, 9
    slli t1, t1, 60
    or t0, t0, t1
    csrw satp, t0
    csrr t1, satp
    bne t0, t1, stop_refused
    sfence.vma
    lla t1, upper_half
    sub t1, t1, s2
    add t1, t1, s3
    jr t1

/* a7 = table, t1 = index, return address in t0 (a link register, so the
 * return needs no landing pad): a7 becomes the table that entry names, taken
 * from the pool when the entry is empty. Changes t4 and t5. */
next_table:
    slli t5, t1, 3
    add t5, t5, a7
    ld t4, 0(t5)
    andi a7, t4, 1
    bnez a7, 1f
    bgeu s9, s10, stop_refused
    srli t4, s9, 12
    slli t4, t4, 10
    ori t4, t4, PTE_TABLE
    sd t4, 0(t5)
    li a7, SMALL
    add s9, s9, a7
1:  srli a7, t4, 10
    slli a7, a7, 12
    jr t0

.balign 4
upper_half:
    lpad0
    /* Addresses are virtual from here. The image's identity pages become
     * plain RAM again: nothing in the lower half executes. */
    lla s5, recovery_low_gigs
    mv t1, s7
1:  slli t0, t1, 28
    ori t0, t0, PTE_DATA
    slli t5, t1, 3
    add t5, t5, s5
    sd t0, 0(t5)
    addi t1, t1, 1
    bleu t1, s8, 1b
    sfence.vma
    lla t0, fault
    csrw stvec, t0
    li t0, 1 << 13                      /* compiled code may copy through FP registers */
    csrs sstatus, t0
    lla sp, recovery_stack_top
    mv a0, s1
    li fp, 0
    li ra, 0
    call recovery_kernel_main
    /* The program returns only when it cannot serve: its number is kept
     * where the machine's memory can be read. */
    lla t0, recovery_stopped
    li t1, 1
    sd t1, 0(t0)
    sd a0, 8(t0)
    j stop

.balign 4
stop_refused:
stop:
    csrw sie, zero
    csrci sstatus, 2
1:  wfi
    j 1b

.text
/* A trap is a failure of the recovery kernel: what it was is kept (cause,
 * address of the instruction, address touched) and the hart stops. */
.balign 4
fault:
    lla t0, recovery_stopped
    li t1, 2
    sd t1, 0(t0)
    csrr t1, scause
    sd t1, 8(t0)
    csrr t1, sepc
    sd t1, 16(t0)
    csrr t1, stval
    sd t1, 24(t0)
    j stop

/* void recovery_reset(void): reset the machine through firmware (SBI system
 * reset, a cold reboot). */
.globl recovery_reset
recovery_reset:
    lpad0
    li a7, 0x53525354
    li a6, 0
    li a0, 1
    li a1, 0
    ecall
    j stop

/* uint8_t recovery_read8(uintptr_t); void recovery_write8(uintptr_t, uint8_t) */
.globl recovery_read8
recovery_read8:
    lpad0
    lbu a0, 0(a0)
    ret
.globl recovery_write8
recovery_write8:
    lpad0
    sb a1, 0(a0)
    ret

.globl memset
memset:
    lpad0
    mv t0, a0
1:  beqz a2, 2f
    sb a1, 0(t0)
    addi t0, t0, 1
    addi a2, a2, -1
    j 1b
2:  ret

.globl memcpy
memcpy:
    lpad0
    mv t0, a0
    or t1, a0, a1
    andi t1, t1, 7                      /* words only between aligned addresses */
    bnez t1, 2f
    li t2, 8
1:  bltu a2, t2, 2f
    ld t1, 0(a1)
    sd t1, 0(t0)
    addi a1, a1, 8
    addi t0, t0, 8
    addi a2, a2, -8
    j 1b
2:  beqz a2, 3f
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a1, a1, 1
    addi t0, t0, 1
    addi a2, a2, -1
    j 2b
3:  ret

.globl memmove
memmove:
    lpad0
    bleu a0, a1, memcpy
    add t0, a0, a2
    add a1, a1, a2
1:  beqz a2, 2f
    addi a1, a1, -1
    addi t0, t0, -1
    lbu t1, 0(a1)
    sb t1, 0(t0)
    addi a2, a2, -1
    j 1b
2:  ret

.globl memcmp
memcmp:
    lpad0
1:  beqz a2, 2f
    lbu t0, 0(a0)
    lbu t1, 0(a1)
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    beq t0, t1, 1b
    sub a0, t0, t1
    ret
2:  li a0, 0
    ret

/* The one pointer the entry reads before the image is mapped: tarboot slid
 * it to the virtual base it drew. */
.section .data.rel.ro,"aw"
.balign 8
recovery_start_slot:
    .quad _start

.bss
.balign SMALL
recovery_root:
    .skip SMALL
recovery_low_gigs:
    .skip SMALL
recovery_table_pool:
    .skip 32 * SMALL
recovery_table_pool_end:
.globl recovery_stopped
recovery_stopped:
    .skip 32
    .balign 16
    .skip 0x40000
recovery_stack_top:
