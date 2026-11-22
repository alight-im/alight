/* Kernel half of the aarch64 user-trap probe: EL1 with the MMU on, one
 * process image mapped for EL0, the lower-EL synchronous vector, and the
 * unprivileged copy accessors with their fault fixup.
 *
 * Address map (identity, 2 MiB blocks; everything else is unmapped):
 *   0x40200000..0x40600000  kernel, EL1 read/write, never EL0
 *   0x40600000..0x40800000  process image, EL0 read/write/execute
 */
.equ USER_BASE, 0x40600000
.equ USER_END,  0x40800000
.equ BLOCK_KERNEL, 0x0040000000000701 /* UXN, AF, inner shareable, EL1 RW */
.equ BLOCK_USER,   0x0020000000000741 /* PXN, AF, inner shareable, EL0 RW */

.section .text.boot,"ax"
.globl _start
_start:
    msr daifset, #0xf
    adrp x9, kernel_stack_top
    add x9, x9, :lo12:kernel_stack_top
    mov sp, x9
    mov x9, #(3 << 20)              /* FP and SIMD usable at EL1 and EL0 */
    msr cpacr_el1, x9
    adrp x9, vectors
    add x9, x9, :lo12:vectors
    msr vbar_el1, x9

    /* Level 1 entry 1 covers 0x40000000..0x80000000 through one level 2 table. */
    adrp x10, table_l1
    add x10, x10, :lo12:table_l1
    adrp x11, table_l2
    add x11, x11, :lo12:table_l2
    orr x12, x11, #3
    str x12, [x10, #8]
    ldr x12, =(0x40200000 | BLOCK_KERNEL)
    str x12, [x11, #(1 * 8)]
    ldr x12, =(0x40400000 | BLOCK_KERNEL)
    str x12, [x11, #(2 * 8)]
    ldr x12, =(USER_BASE | BLOCK_USER)
    str x12, [x11, #(3 * 8)]
    mov x12, #0xff                  /* attribute 0: normal write-back memory */
    msr mair_el1, x12
    /* 39-bit TTBR0 space, 4 KiB granule, TTBR1 walks disabled, 40-bit PA. */
    ldr x12, =((25) | (1 << 8) | (1 << 10) | (3 << 12) | (1 << 23) | (2 << 32))
    msr tcr_el1, x12
    msr ttbr0_el1, x10
    isb
    mrs x12, sctlr_el1
    orr x12, x12, #1                /* M */
    bic x12, x12, #(1 << 19)        /* WXN off: the process block is RWX */
    msr sctlr_el1, x12
    isb

    bl probe_kernel_start           /* x0 = the process's first handle name */
    adrp x1, kernel_memory          /* an address only the kernel may touch */
    add x1, x1, :lo12:kernel_memory
    ldr x2, =0x50000000             /* in the user range, nothing mapped */
    ldr x9, =USER_BASE
    msr elr_el1, x9
    msr spsr_el1, xzr               /* EL0t, interrupts as they are */
    ldr x9, =USER_END
    msr sp_el0, x9
    eret

/* void probe_finish(const char *line, uint64_t failed): print, then leave QEMU. */
.globl probe_finish
probe_finish:
    mov x19, x1
    mov x1, x0
    mov x0, #4                      /* SYS_WRITE0 */
    hlt #0xf000
    adr x1, exit_block
    cbz x19, 1f
    adr x1, exit_block_failed
1:  mov x0, #0x20                   /* SYS_EXIT_EXTENDED */
    hlt #0xf000
    b .
.balign 8
exit_block: .quad 0x20026, 0
exit_block_failed: .quad 0x20026, 1

/* Unprivileged accessors (Tarwin §10.3). Each returns 0, or 1 through
 * user_access_fixup when its access faulted. Only the ldtr/sttr instructions
 * in this window touch user memory, so a current-EL synchronous exception
 * whose ELR lies inside it is a user fault.
 */
.balign 16
user_access_begin:
.globl probe_user_load8
probe_user_load8:                   /* (address, uint8_t *out) */
    ldtrb w9, [x0]
    strb w9, [x1]
    mov x0, #0
    ret
.globl probe_user_store8
probe_user_store8:                  /* (address, value) */
    sttrb w1, [x0]
    mov x0, #0
    ret
.globl probe_user_load64
probe_user_load64:                  /* (address, uint64_t *out) */
    ldtr x9, [x0]
    str x9, [x1]
    mov x0, #0
    ret
.globl probe_user_store64
probe_user_store64:                 /* (address, value) */
    sttr x1, [x0]
    mov x0, #0
    ret
user_access_end:
user_access_fixup:
    mov x0, #1
    ret

.globl probe_image_base
probe_image_base:
    ldr x0, =USER_BASE
    ret
.globl probe_range_begin
probe_range_begin:
    ldr x0, =0x40000000
    ret
.globl probe_range_end
probe_range_end:
    ldr x0, =0x80000000
    ret
.globl probe_kernel_memory
probe_kernel_memory:
    adrp x0, kernel_memory
    add x0, x0, :lo12:kernel_memory
    ret
    .ltorg

/* The freestanding memory routines the compiler may call. */
.globl memset
memset:
    mov x9, x0
1:  cbz x2, 2f
    strb w1, [x9], #1
    sub x2, x2, #1
    b 1b
2:  ret
.globl memcpy
.globl memmove
memcpy:
memmove:
    cmp x0, x1
    b.hi 3f
    mov x9, x0
1:  cbz x2, 2f
    ldrb w10, [x1], #1
    strb w10, [x9], #1
    sub x2, x2, #1
    b 1b
2:  ret
3:  cbz x2, 2b
    sub x2, x2, #1
    ldrb w10, [x1, x2]
    strb w10, [x0, x2]
    b 3b

kernel_fault:
    adr x0, kernel_fault_line
    mov x1, #1
    b probe_finish

lower_sync:
    /* Frame: x0..x30 at [sp, #0..#240], then ELR and SPSR, which a fault
     * taken inside a copy accessor overwrites. The kernel never touches FP
     * or vector registers, so they pass through unchanged. */
    sub sp, sp, #272
    stp x0, x1, [sp, #0]
    stp x2, x3, [sp, #16]
    stp x4, x5, [sp, #32]
    stp x6, x7, [sp, #48]
    stp x8, x9, [sp, #64]
    stp x10, x11, [sp, #80]
    stp x12, x13, [sp, #96]
    stp x14, x15, [sp, #112]
    stp x16, x17, [sp, #128]
    stp x18, x19, [sp, #144]
    stp x20, x21, [sp, #160]
    stp x22, x23, [sp, #176]
    stp x24, x25, [sp, #192]
    stp x26, x27, [sp, #208]
    stp x28, x29, [sp, #224]
    str x30, [sp, #240]
    mov x0, sp
    mrs x1, esr_el1
    mrs x2, spsr_el1
    mrs x3, elr_el1
    stp x3, x2, [sp, #248]
    bl probe_trap                   /* returns only to resume the caller */
    ldp x3, x2, [sp, #248]
    msr elr_el1, x3
    msr spsr_el1, x2
    ldp x0, x1, [sp, #0]
    ldp x2, x3, [sp, #16]
    ldp x4, x5, [sp, #32]
    ldp x6, x7, [sp, #48]
    ldp x8, x9, [sp, #64]
    ldp x10, x11, [sp, #80]
    ldp x12, x13, [sp, #96]
    ldp x14, x15, [sp, #112]
    ldp x16, x17, [sp, #128]
    ldp x18, x19, [sp, #144]
    ldp x20, x21, [sp, #160]
    ldp x22, x23, [sp, #176]
    ldp x24, x25, [sp, #192]
    ldp x26, x27, [sp, #208]
    ldp x28, x29, [sp, #224]
    ldr x30, [sp, #240]
    add sp, sp, #272
    eret

current_sync:
    /* x9..x11 are scratch in the leaf accessors, the only code allowed to
     * fault here. */
    mrs x9, elr_el1
    adr x10, user_access_begin
    adr x11, user_access_end
    cmp x9, x10
    b.lo kernel_fault
    cmp x9, x11
    b.hs kernel_fault
    adr x9, user_access_fixup
    msr elr_el1, x9
    eret

.balign 2048
vectors:
    .rept 4                         /* current EL, SP_EL0: not used */
    b kernel_fault
    .balign 128
    .endr
    b current_sync                  /* current EL, SP_ELx: synchronous */
    .balign 128
    .rept 3
    b kernel_fault
    .balign 128
    .endr
    b lower_sync                    /* lower EL, AArch64: synchronous */
    .balign 128
    .rept 7
    b kernel_fault
    .balign 128
    .endr

.section .rodata,"a",%progbits
kernel_fault_line: .asciz "USER-TRAP-PROBE-FAILED kernel fault\n"

.section .bss,"aw",%nobits
.balign 4096
table_l1: .space 4096
table_l2: .space 4096
kernel_memory: .space 16384
.space 65536
kernel_stack_top:

/* The separately linked process image, at the address it was linked for. */
.section .user,"awx",%progbits
.incbin USER_IMAGE
