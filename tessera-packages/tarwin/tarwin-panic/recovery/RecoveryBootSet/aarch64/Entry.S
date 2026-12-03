/*
 * Entry of the recovery kernel on aarch64 (Tarwin.md section 6.6): tarboot
 * enters here at EL2 with the MMU off, interrupts masked and x0 = physical
 * address of the boot information block, at the physical placement it chose,
 * after sliding the image's relative relocations to the virtual base it drew.
 * Until that base is mapped every relocated pointer names nothing, so this
 * file maps it before any compiled code runs:
 *
 *   upper half   the image at its virtual base, in 16 KiB pages: code
 *                read-only and executable, constants read-only, data
 *                writable; nothing both writable and executable.
 *   lower half   an identity map of the machine's devices and RAM in 32 MiB
 *                blocks, never executable once the kernel runs in the upper
 *                half. The recovery program reaches the boot information,
 *                the memory it is told about and the UART through it.
 *
 * The kernel runs at EL2 with HCR_EL2.E2H set, so the EL1 names of the
 * translation registers below are the EL2 registers.
 *
 * The machine is QEMU's `virt`: devices below 1 GiB, RAM from 1 GiB
 * (RECOVERY_RAM_BLOCKS blocks of 32 MiB, 8 GiB unless the build says otherwise).
 */
.arch armv8.1-a

.equ PAGE, 0x4000
.equ DEVICE_BLOCKS, 32
#ifndef RECOVERY_RAM_BLOCKS
#define RECOVERY_RAM_BLOCKS 256
#endif

.equ DESC_TABLE, 0x3
.equ DESC_AF, 1 << 10
.equ DESC_SHARED, 3 << 8
.equ DESC_READ_ONLY, 1 << 7
.equ DESC_DEVICE, 1 << 2
/* Bits 53 (PXN) and 54 (UXN) are set with movk on the top 16 bits. */
.equ TOP_NO_EXECUTE, 0x0060
.equ TOP_NO_USER_EXECUTE, 0x0040

.section .text.startup,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    mov x19, x0                         /* the boot information block */
    mrs x1, CurrentEL
    cmp x1, #(2 << 2)
    b.ne stop_refused
    adr x20, _start
    sub x20, x20, #PAGE                 /* physical base: kernel.ld puts _start one page in */
    tst x20, #(PAGE - 1)
    b.ne stop_refused
    adrp x1, recovery_start_slot
    ldr x21, [x1, :lo12:recovery_start_slot]
    sub x21, x21, #PAGE                 /* virtual base: the slot names _start */
    tst x21, #(PAGE - 1)
    b.ne stop_refused
    asr x1, x21, #48                    /* an upper-half address */
    cmn x1, #1
    b.ne stop_refused
    mrs x1, id_aa64mmfr0_el1
    ubfx x2, x1, #20, #4                /* TGran16 */
    cbz x2, stop_refused
    and x22, x1, #0xf                   /* PARange, at most 48 bits used */
    mov x2, #5
    cmp x22, x2
    csel x22, x22, x2, lo

    /* EL2 as a host: E2H, TGE, RW. */
    mov x1, #(1 << 34)
    orr x1, x1, #(1 << 27)
    orr x1, x1, #(1 << 31)
    msr hcr_el2, x1
    isb
    mov x1, #(3 << 20)                  /* compiled code may copy through vector registers */
    msr cpacr_el1, x1
    isb

    /* The image's zero-initialized memory, which holds the tables below. */
    adrp x1, recovery_bss_start
    add x1, x1, :lo12:recovery_bss_start
    adrp x2, recovery_image_end
    add x2, x2, :lo12:recovery_image_end
1:  cmp x1, x2
    b.hs 2f
    str xzr, [x1], #8
    b 1b
2:
    /* Lower half. */
    adrp x23, recovery_low_tables
    add x23, x23, :lo12:recovery_low_tables     /* level 0, then level 1, then level 2 */
    add x1, x23, #PAGE
    orr x2, x1, #DESC_TABLE
    str x2, [x23]
    add x24, x23, #(2 * PAGE)                   /* the level-2 table */
    orr x2, x24, #DESC_TABLE
    str x2, [x1]
    mov x1, #0                                  /* block number */
    mov x3, #(DESC_AF | DESC_DEVICE | 1)
    movk x3, #TOP_NO_EXECUTE, lsl #48
3:  orr x2, x3, x1, lsl #25
    str x2, [x24, x1, lsl #3]
    add x1, x1, #1
    cmp x1, #DEVICE_BLOCKS
    b.lo 3b
    mov x3, #(DESC_AF | DESC_SHARED | 1)
    movk x3, #TOP_NO_EXECUTE, lsl #48
    mov x26, x3                                 /* a RAM block's attributes, kept for later */
    mov x4, #(DEVICE_BLOCKS + RECOVERY_RAM_BLOCKS)
4:  orr x2, x3, x1, lsl #25
    str x2, [x24, x1, lsl #3]
    add x1, x1, #1
    cmp x1, x4
    b.lo 4b
    /* The blocks holding this image are read-only and executable until the
     * kernel has left them for the upper half. */
    adrp x27, recovery_image_end
    add x27, x27, :lo12:recovery_image_end      /* physical end of the image */
    sub x27, x27, #1
    lsr x27, x27, #25                           /* last block of the image */
    lsr x28, x20, #25                           /* first block of the image */
    cmp x27, x4
    b.hs stop_refused
    cmp x28, #DEVICE_BLOCKS
    b.lo stop_refused
    mov x3, #(DESC_AF | DESC_SHARED | DESC_READ_ONLY | 1)
    movk x3, #TOP_NO_USER_EXECUTE, lsl #48
    mov x1, x28
5:  orr x2, x3, x1, lsl #25
    str x2, [x24, x1, lsl #3]
    add x1, x1, #1
    cmp x1, x27
    b.ls 5b

    /* Upper half: every page of the image but its first, which holds only
     * headers. x25 is the next unused table page. */
    adrp x25, recovery_table_pool
    add x25, x25, :lo12:recovery_table_pool
    adrp x9, recovery_table_pool_end
    add x9, x9, :lo12:recovery_table_pool_end
    adrp x10, recovery_high_root
    add x10, x10, :lo12:recovery_high_root
    adrp x11, recovery_text_end
    add x11, x11, :lo12:recovery_text_end
    adrp x12, recovery_relro_end
    add x12, x12, :lo12:recovery_relro_end
    adrp x13, recovery_image_end
    add x13, x13, :lo12:recovery_image_end
    add x14, x20, #PAGE                         /* physical address of the page */
6:  cmp x14, x13
    b.hs 9f
    /* The page's descriptor by what it holds. */
    mov x15, #(DESC_AF | DESC_SHARED | DESC_TABLE)
    cmp x14, x11
    b.hs 7f
    orr x15, x15, #DESC_READ_ONLY
    movk x15, #TOP_NO_USER_EXECUTE, lsl #48
    b 8f
7:  movk x15, #TOP_NO_EXECUTE, lsl #48
    cmp x14, x12
    b.hs 8f
    orr x15, x15, #DESC_READ_ONLY
8:  orr x15, x15, x14
    sub x16, x14, x20
    add x16, x16, x21                           /* the page's virtual address */
    /* Walk from the root, making the tables on the way. */
    mov x17, x10
    lsr x1, x16, #47
    and x1, x1, #1
    bl next_table
    ubfx x1, x16, #36, #11
    bl next_table
    ubfx x1, x16, #25, #11
    bl next_table
    ubfx x1, x16, #14, #11
    str x15, [x17, x1, lsl #3]
    add x14, x14, #PAGE
    b 6b
9:
    mov x1, #0xff                               /* attribute 0: memory; attribute 1: device */
    msr mair_el1, x1
    /* 48-bit halves, 16 KiB granule, cacheable inner-shareable walks. */
    mov x1, #0xb510
    movk x1, #0x7510, lsl #16
    orr x1, x1, x22, lsl #32
    msr tcr_el1, x1
    msr ttbr0_el1, x23
    msr ttbr1_el1, x10
    isb
    tlbi vmalle1
    tlbi alle2
    dsb nsh
    isb
    /* M, C, SA, I, WXN and the bits that read as one. */
    mov x1, #0x180d
    movk x1, #0x30d8, lsl #16
    msr sctlr_el1, x1
    isb
    adr x1, upper_half
    sub x1, x1, x20
    add x1, x1, x21
    br x1

/* x17 = table, x1 = index: x17 becomes the table that entry names, taken from
 * the pool when the entry is empty. Changes x2 and x3. */
next_table:
    ldr x2, [x17, x1, lsl #3]
    tbnz x2, #0, 1f
    cmp x25, x9
    b.hs stop_refused
    orr x2, x25, #DESC_TABLE
    str x2, [x17, x1, lsl #3]
    add x25, x25, #PAGE
1:  and x17, x2, #0x0000ffffffffc000
    ret

upper_half:
    /* Addresses are virtual from here. The image's identity blocks become
     * plain RAM again: nothing in the lower half executes. */
    adrp x24, recovery_low_tables
    add x24, x24, :lo12:recovery_low_tables
    add x24, x24, #(2 * PAGE)
    mov x1, x28
1:  orr x2, x26, x1, lsl #25
    str x2, [x24, x1, lsl #3]
    add x1, x1, #1
    cmp x1, x27
    b.ls 1b
    dsb ish
    tlbi vmalle1
    tlbi alle2
    dsb nsh
    isb
    adrp x1, recovery_vectors
    add x1, x1, :lo12:recovery_vectors
    msr vbar_el1, x1
    adrp x1, recovery_stack_top
    add x1, x1, :lo12:recovery_stack_top
    mov sp, x1
    isb
    mov x0, x19
    mov x29, #0
    mov x30, #0
    bl recovery_kernel_main
    /* The program returns only when it cannot serve: its number is kept
     * where the machine's memory can be read. */
    adrp x1, recovery_stopped
    add x1, x1, :lo12:recovery_stopped
    mov x2, #1
    stp x2, x0, [x1]
    b stop

stop_refused:
stop:
    msr daifset, #0xf
1:  wfi
    b 1b

.text
/* An exception is a failure of the recovery kernel: what it was is kept
 * (cause, address of the instruction, address touched) and the CPU stops. */
.balign 0x800
recovery_vectors:
.rept 16
    .balign 0x80
    b fault
.endr
fault:
    adrp x1, recovery_stopped
    add x1, x1, :lo12:recovery_stopped
    mov x2, #2
    mrs x3, esr_el1
    stp x2, x3, [x1]
    mrs x2, elr_el1
    mrs x3, far_el1
    stp x2, x3, [x1, #16]
    b stop

/* void recovery_reset(void): reset the machine through firmware (PSCI
 * SYSTEM_RESET; the kernel is at EL2, so the call is an SMC). */
.globl recovery_reset
recovery_reset:
    mov x0, #0x0009
    movk x0, #0x8400, lsl #16
    smc #0
    b stop

/* uint32_t recovery_read32(uintptr_t); void recovery_write32(uintptr_t, uint32_t) */
.globl recovery_read32
recovery_read32:
    ldr w0, [x0]
    ret
.globl recovery_write32
recovery_write32:
    str w1, [x0]
    ret

.globl memset
memset:
    mov x3, x0
1:  cbz x2, 2f
    strb w1, [x3], #1
    sub x2, x2, #1
    b 1b
2:  ret

.globl memcpy
memcpy:
    mov x3, x0
1:  cmp x2, #8
    b.lo 2f
    ldr x4, [x1], #8
    str x4, [x3], #8
    sub x2, x2, #8
    b 1b
2:  cbz x2, 3f
    ldrb w4, [x1], #1
    strb w4, [x3], #1
    sub x2, x2, #1
    b 2b
3:  ret

.globl memmove
memmove:
    cmp x0, x1
    b.ls memcpy
    add x3, x0, x2
    add x1, x1, x2
1:  cbz x2, 2f
    ldrb w4, [x1, #-1]!
    strb w4, [x3, #-1]!
    sub x2, x2, #1
    b 1b
2:  ret

.globl memcmp
memcmp:
1:  cbz x2, 2f
    ldrb w3, [x0], #1
    ldrb w4, [x1], #1
    sub x2, x2, #1
    subs w3, w3, w4
    b.eq 1b
    mov w0, w3
    ret
2:  mov w0, #0
    ret

/* The one pointer the entry reads before the image is mapped: tarboot slid
 * it to the virtual base it drew. */
.section .data.rel.ro,"aw"
.balign 8
recovery_start_slot:
    .quad _start

.bss
.balign PAGE
recovery_low_tables:
    .skip 3 * PAGE
recovery_high_root:
    .skip PAGE
recovery_table_pool:
    .skip 12 * PAGE
recovery_table_pool_end:
.globl recovery_stopped
recovery_stopped:
    .skip 32
    .balign 16
    .skip 0x40000
recovery_stack_top:
