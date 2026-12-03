/*
 * Bare-metal harness for Tarwin's panic, lockup and watchdog code on QEMU's
 * sbsa-ref machine: four CPUs entered at EL3 with the MMU off, a GICv3, the
 * secure physical timer and the Arm generic watchdog.  Everything the
 * subsystem decides is in Probe.swift and the packages it links; this file
 * is the CPU entry, the interrupt frame, the system-register accessors and
 * the semihosting exit, which is the harness's way out and not kernel
 * functionality.
 */
.arch armv8-a

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    mrs x19, mpidr_el1
    and x19, x19, #0xff
    cmp x19, #4
    b.hs probe_park
    adrp x1, probe_stacks
    add x1, x1, :lo12:probe_stacks
    add x2, x19, #1
    add x1, x1, x2, lsl #16
    mov sp, x1
    adrp x0, probe_vectors
    add x0, x0, :lo12:probe_vectors
    msr vbar_el3, x0
    /* SCR_EL3: group 0 interrupts (FIQ) are taken to EL3; lower levels AArch64. */
    mov x0, #0x30
    orr x0, x0, #(1 << 2)
    orr x0, x0, #(1 << 10)
    msr scr_el3, x0
    msr cptr_el3, xzr
    mrs x0, ICC_SRE_EL3
    orr x0, x0, #0xf
    msr ICC_SRE_EL3, x0
    isb
    mov x29, #0
    mov x30, #0
    cbnz x19, 2f
    /* The first CPU clears the image's zero-initialized data, which holds
     * the other CPUs' stacks; they push nothing before they are released. */
    adrp x0, probe_bss_start
    add x0, x0, :lo12:probe_bss_start
    adrp x1, probe_bss_end
    add x1, x1, :lo12:probe_bss_end
1:  cmp x0, x1
    b.hs 1f
    str xzr, [x0], #8
    b 1b
1:  bl probe_primary
    b probe_park
2:  adrp x1, probe_go
    ldr w2, [x1, :lo12:probe_go]
    cbnz w2, 3f
    yield
    b 2b
3:  mov x0, x19
    bl probe_secondary

/* void probe_park(void): this CPU is done for good. */
.globl probe_park
probe_park:
    msr daifset, #0xf
1:  wfi
    b 1b

/* void probe_release_secondaries(void) */
.globl probe_release_secondaries
probe_release_secondaries:
    adrp x1, probe_go
    mov w2, #1
    str w2, [x1, :lo12:probe_go]
    ret

/* The interrupt frame: a frame record (the interrupted frame pointer and
 * program counter, so a backtrace from the handler continues into what was
 * interrupted), then x0-x30, SP, PC and PSTATE of the interrupted context. */
probe_fiq:
    sub sp, sp, #288
    stp x0, x1, [sp, #16]
    stp x2, x3, [sp, #32]
    stp x4, x5, [sp, #48]
    stp x6, x7, [sp, #64]
    stp x8, x9, [sp, #80]
    stp x10, x11, [sp, #96]
    stp x12, x13, [sp, #112]
    stp x14, x15, [sp, #128]
    stp x16, x17, [sp, #144]
    stp x18, x19, [sp, #160]
    stp x20, x21, [sp, #176]
    stp x22, x23, [sp, #192]
    stp x24, x25, [sp, #208]
    stp x26, x27, [sp, #224]
    stp x28, x29, [sp, #240]
    str x30, [sp, #256]
    add x0, sp, #288
    str x0, [sp, #264]
    mrs x0, elr_el3
    str x0, [sp, #272]
    mrs x1, spsr_el3
    str x1, [sp, #280]
    stp x29, x0, [sp]
    mov x29, sp
    add x0, sp, #16
    bl probe_interrupt
    ldr x0, [sp, #272]
    msr elr_el3, x0
    ldr x1, [sp, #280]
    msr spsr_el3, x1
    ldp x0, x1, [sp, #16]
    ldp x2, x3, [sp, #32]
    ldp x4, x5, [sp, #48]
    ldp x6, x7, [sp, #64]
    ldp x8, x9, [sp, #80]
    ldp x10, x11, [sp, #96]
    ldp x12, x13, [sp, #112]
    ldp x14, x15, [sp, #128]
    ldp x16, x17, [sp, #144]
    ldp x18, x19, [sp, #160]
    ldp x20, x21, [sp, #176]
    ldp x22, x23, [sp, #192]
    ldp x24, x25, [sp, #208]
    ldp x26, x27, [sp, #224]
    ldp x28, x29, [sp, #240]
    ldr x30, [sp, #256]
    add sp, sp, #288
    eret

/* void probe_stall(void): a CPU that stops taking interrupts the way a
 * kernel using pseudo-NMIs masks them: the priority mask admits only the
 * NMI priority.  It marks x19 so the panic record can be tied to this CPU,
 * and never returns. */
.balign 16
.globl probe_stall
probe_stall:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    movz x19, #0x0002
    movk x19, #0x4e49, lsl #16
    movk x19, #0x5257, lsl #32
    movk x19, #0x5441, lsl #48
    mov x0, #0x80
    msr ICC_PMR_EL1, x0
    isb
1:  b 1b
.globl probe_stall_end
probe_stall_end:

/* void probe_hang(void): a CPU that neither schedules nor takes any
 * interrupt.  Never returns.  Its timer is turned off and it waits rather
 * than spins: under instruction counting a spinning CPU is handed the whole
 * of the time to the machine's next timer deadline, so the clock would leap
 * for the CPUs still running. */
.balign 16
.globl probe_hang
probe_hang:
    msr daifset, #0xf
    msr CNTPS_CTL_EL1, xzr
    isb
1:  wfi
    b 1b

.macro accessor name
.balign 16
.globl \name
\name:
.endm

accessor probe_stall_start_address
    adrp x0, probe_stall
    add x0, x0, :lo12:probe_stall
    ret
accessor probe_stall_end_address
    adrp x0, probe_stall_end
    add x0, x0, :lo12:probe_stall_end
    ret
accessor probe_stacks_address
    adrp x0, probe_stacks
    add x0, x0, :lo12:probe_stacks
    ret
accessor probe_stack_pointer
    mov x0, sp
    ret
/* void probe_snapshot(uint64_t frame[34]): the calling context in the
 * interrupt frame's layout: x0-x30 as they are on entry (x0 is the frame),
 * SP, the return address as the program counter, and PSTATE. */
accessor probe_snapshot
    stp x0, x1, [x0]
    stp x2, x3, [x0, #16]
    stp x4, x5, [x0, #32]
    stp x6, x7, [x0, #48]
    stp x8, x9, [x0, #64]
    stp x10, x11, [x0, #80]
    stp x12, x13, [x0, #96]
    stp x14, x15, [x0, #112]
    stp x16, x17, [x0, #128]
    stp x18, x19, [x0, #144]
    stp x20, x21, [x0, #160]
    stp x22, x23, [x0, #176]
    stp x24, x25, [x0, #192]
    stp x26, x27, [x0, #208]
    stp x28, x29, [x0, #224]
    mov x1, sp
    stp x30, x1, [x0, #240]
    mrs x1, nzcv
    mrs x2, daif
    orr x1, x1, x2
    mrs x2, CurrentEL
    orr x1, x1, x2
    stp x30, x1, [x0, #256]
    ret
accessor probe_read32
    ldr w0, [x0]
    ret
accessor probe_write32
    str w1, [x0]
    ret
accessor probe_counter
    isb
    mrs x0, cntpct_el0
    ret
accessor probe_counter_hertz
    mrs x0, cntfrq_el0
    ret
accessor probe_timer_arm                /* (ticks) */
    msr CNTPS_TVAL_EL1, x0
    mov x0, #1
    msr CNTPS_CTL_EL1, x0
    isb
    ret
accessor probe_interface_enable         /* (priority mask) */
    msr ICC_PMR_EL1, x0
    mov x0, #1
    msr ICC_IGRPEN0_EL1, x0
    isb
    ret
accessor probe_acknowledge
    mrs x0, ICC_IAR0_EL1
    ret
accessor probe_end_interrupt
    msr ICC_EOIR0_EL1, x0
    isb
    ret
accessor probe_send_sgi
    msr ICC_SGI0R_EL1, x0
    isb
    ret
accessor probe_mask_all
    msr daifset, #0xf
    ret
accessor probe_unmask_fiq
    msr daifclr, #1
    ret
accessor probe_relax
    yield
    ret
accessor probe_wait
    wfi
    ret
accessor probe_putc
    sub sp, sp, #16
    strb w0, [sp]
    mov x1, sp
    mov x0, #3
    hlt #0xf000
    add sp, sp, #16
    ret
accessor probe_exit                     /* (status) */
    adrp x1, exit_block
    add x1, x1, :lo12:exit_block
    str x0, [x1, #8]
    mov x0, #0x20
    hlt #0xf000
    b probe_park

accessor memset
    mov x3, x0
1:  cbz x2, 2f
    strb w1, [x3], #1
    sub x2, x2, #1
    b 1b
2:  ret
accessor memcpy
    mov x3, x0
1:  cbz x2, 2f
    ldrb w4, [x1], #1
    strb w4, [x3], #1
    sub x2, x2, #1
    b 1b
2:  ret
accessor memmove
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

accessor memcmp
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

probe_unexpected:
    mov x0, #'X'
    bl probe_putc
    mov x0, #'\n'
    bl probe_putc
    mov x0, #2
    b probe_exit

.balign 2048
probe_vectors:
    .rept 6
    .balign 128
    b probe_unexpected
    .endr
    .balign 128
    b probe_fiq                 /* current EL, SP_ELx, FIQ */
    .rept 9
    .balign 128
    b probe_unexpected
    .endr

.section .data
.balign 8
exit_block: .quad 0x20026, 0
probe_go: .long 0

.section .bss,"aw",%nobits
.balign 16
.globl probe_stacks
probe_stacks: .skip 4 * 65536
