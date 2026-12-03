// Entry of the Tarwin conformance guest on QEMU's rv64 `virt` machine.
//
// OpenSBI enters the ELF `-kernel` in supervisor mode with a0 = hart id and
// a1 = device tree. Firmware that implements hart-state management enters
// on one hart and leaves the rest stopped until the guest starts them; older
// firmware releases every hart at this entry, so the first to take the boot
// lottery runs the suites and the others park. The stub only
// establishes a stack, zeroed .bss, enabled floating-point state and a trap
// vector that reports instead of hanging. It is conformance scaffolding, not
// the kernel's entry path (tarwin-arch-rv64).
    .section .text.boot, "ax"
    .global _start
_start:
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop
    csrw    sie, zero
    la      t0, guest_boot_lottery
    li      t1, 1
    amoswap.w t1, t1, (t0)
    bnez    t1, 3f
    la      sp, __stack_top
    la      t0, guest_trap_entry
    csrw    stvec, t0
    li      t0, (3 << 13)
    csrs    sstatus, t0
    la      t0, __bss_start
    la      t1, __bss_end
1:  bgeu    t0, t1, 2f
    sd      zero, 0(t0)
    addi    t0, t0, 8
    j       1b
2:  call    guest_main
3:  wfi
    j       3b

    // Entry of a hart started with the SBI hart-state-management extension:
    // a1 is the context the boot hart passed, the top of this hart's stack,
    // with its actor index stored just below.
    .balign 4
    .global guest_secondary_entry
guest_secondary_entry:
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop
    csrw    sie, zero
    mv      sp, a1
    la      t0, guest_trap_entry
    csrw    stvec, t0
    li      t0, (3 << 13)
    csrs    sstatus, t0
    ld      a0, -16(sp)
    addi    sp, sp, -16
    call    guest_secondary
5:  wfi
    j       5b

    // The trap report runs on the stack of the hart that trapped.
    .balign 4
guest_trap_entry:
    li      a0, 0
    csrr    a1, scause
    csrr    a2, sepc
    csrr    a3, stval
    andi    sp, sp, -16
    call    guest_trap
4:  wfi
    j       4b

    // a0..a2 = arguments, a3 = function id, a4 = extension id.
    .global guest_sbi
guest_sbi:
    mv      a6, a3
    mv      a7, a4
    ecall
    ret

    // A hosted world for the doorbell case (GpuDoorbellRv64.swift,
    // `gpu.doorbell-revocation`): the image, in HS-mode on a hart with the
    // hypervisor extension, is the hosting machine of a kernel in VS-mode and
    // a client in VU-mode that run under its G-stage translation.
    // `guest_world_enter` runs the world from the register file at a0 until it
    // traps to HS-mode, stores the registers and the trap back, and returns.
    // Word offsets in the file: x1..x31 at 1..31, PC 32, the level 33 (0 the
    // client, 1 the kernel), scause 34, stval 35, htval 36, the host stack 37,
    // htinst 38, hstatus 39. The hypervisor CSRs are written by number: the
    // assembler of the boot stub is not asked for the extension.
    .section .text.world, "ax"
    .option push
    .option norvc
    .balign 4
    .global guest_world_enter
guest_world_enter:
    addi    sp, sp, -128
    sd      ra, 0(sp)
    sd      s0, 8(sp)
    sd      s1, 16(sp)
    sd      s2, 24(sp)
    sd      s3, 32(sp)
    sd      s4, 40(sp)
    sd      s5, 48(sp)
    sd      s6, 56(sp)
    sd      s7, 64(sp)
    sd      s8, 72(sp)
    sd      s9, 80(sp)
    sd      s10, 88(sp)
    sd      s11, 96(sp)
    sd      gp, 104(sp)
    sd      tp, 112(sp)
    sd      sp, 296(a0)
    csrw    sscratch, a0
    la      t0, guest_world_trap
    csrw    stvec, t0
    ld      t0, 256(a0)
    csrw    sepc, t0
    ld      t0, 264(a0)
    li      t1, 0x100               // sstatus.SPP and hstatus.SPVP: the level
    csrc    sstatus, t1
    csrc    0x600, t1
    beqz    t0, 1f
    csrs    sstatus, t1
    csrs    0x600, t1
1:  li      t1, 0x80                // hstatus.SPV: return into the world
    csrs    0x600, t1
    mv      x31, a0
    ld      x1, 8(x31)
    ld      x2, 16(x31)
    ld      x3, 24(x31)
    ld      x4, 32(x31)
    ld      x5, 40(x31)
    ld      x6, 48(x31)
    ld      x7, 56(x31)
    ld      x8, 64(x31)
    ld      x9, 72(x31)
    ld      x10, 80(x31)
    ld      x11, 88(x31)
    ld      x12, 96(x31)
    ld      x13, 104(x31)
    ld      x14, 112(x31)
    ld      x15, 120(x31)
    ld      x16, 128(x31)
    ld      x17, 136(x31)
    ld      x18, 144(x31)
    ld      x19, 152(x31)
    ld      x20, 160(x31)
    ld      x21, 168(x31)
    ld      x22, 176(x31)
    ld      x23, 184(x31)
    ld      x24, 192(x31)
    ld      x25, 200(x31)
    ld      x26, 208(x31)
    ld      x27, 216(x31)
    ld      x28, 224(x31)
    ld      x29, 232(x31)
    ld      x30, 240(x31)
    ld      x31, 248(x31)
    sret

    .balign 4
guest_world_trap:
    csrrw   x31, sscratch, x31
    sd      x1, 8(x31)
    sd      x2, 16(x31)
    sd      x3, 24(x31)
    sd      x4, 32(x31)
    sd      x5, 40(x31)
    sd      x6, 48(x31)
    sd      x7, 56(x31)
    sd      x8, 64(x31)
    sd      x9, 72(x31)
    sd      x10, 80(x31)
    sd      x11, 88(x31)
    sd      x12, 96(x31)
    sd      x13, 104(x31)
    sd      x14, 112(x31)
    sd      x15, 120(x31)
    sd      x16, 128(x31)
    sd      x17, 136(x31)
    sd      x18, 144(x31)
    sd      x19, 152(x31)
    sd      x20, 160(x31)
    sd      x21, 168(x31)
    sd      x22, 176(x31)
    sd      x23, 184(x31)
    sd      x24, 192(x31)
    sd      x25, 200(x31)
    sd      x26, 208(x31)
    sd      x27, 216(x31)
    sd      x28, 224(x31)
    sd      x29, 232(x31)
    sd      x30, 240(x31)
    csrr    t0, sscratch
    sd      t0, 248(x31)
    mv      a0, x31
    csrr    t0, sepc
    sd      t0, 256(a0)
    csrr    t0, sstatus
    srli    t0, t0, 8
    andi    t0, t0, 1
    sd      t0, 264(a0)
    csrr    t0, scause
    sd      t0, 272(a0)
    csrr    t0, stval
    sd      t0, 280(a0)
    csrr    t0, 0x643               // htval
    sd      t0, 288(a0)
    csrr    t0, 0x64a               // htinst
    sd      t0, 304(a0)
    csrr    t0, 0x600               // hstatus
    sd      t0, 312(a0)
    la      t0, guest_trap_entry
    csrw    stvec, t0
    ld      sp, 296(a0)
    ld      ra, 0(sp)
    ld      s0, 8(sp)
    ld      s1, 16(sp)
    ld      s2, 24(sp)
    ld      s3, 32(sp)
    ld      s4, 40(sp)
    ld      s5, 48(sp)
    ld      s6, 56(sp)
    ld      s7, 64(sp)
    ld      s8, 72(sp)
    ld      s9, 80(sp)
    ld      s10, 88(sp)
    ld      s11, 96(sp)
    ld      gp, 104(sp)
    ld      tp, 112(sp)
    addi    sp, sp, 128
    ret

    // Whether this hart has the hypervisor extension: reading hgatp is an
    // illegal instruction without it, which lands on the local vector.
    .global guest_world_present
guest_world_present:
    la      t0, 1f
    csrrw   t1, stvec, t0
    li      a0, 0
    csrr    t2, 0x680
    li      a0, 1
    .balign 4
1:  csrw    stvec, t1
    ret

    // Install the world: a0 points at hgatp, vsatp, vstvec and hedeleg. No
    // interrupt is delegated and none is taken while the world runs; the
    // interrupt enables the image had are returned for `guest_world_restore`.
    .global guest_world_configure
guest_world_configure:
    csrr    t1, sie
    csrw    sie, zero
    ld      t0, 0(a0)
    csrw    0x680, t0               // hgatp
    ld      t0, 8(a0)
    csrw    0x280, t0               // vsatp
    ld      t0, 16(a0)
    csrw    0x205, t0               // vstvec
    ld      t0, 24(a0)
    csrw    0x602, t0               // hedeleg
    csrw    0x603, zero             // hideleg
    li      t0, 0xc0122             // vsstatus: SIE, SPIE, SPP, SUM, MXR off,
    csrc    0x200, t0
    li      t0, 1
    slli    t0, t0, 32              // and a 64-bit client (UXL = 2), which
    csrc    0x200, t0               // a hart that implements the field as
    slli    t0, t0, 1               // writable resets to no width at all
    csrs    0x200, t0
    .word   0x22000073              // hfence.vvma
    .word   0x62000073              // hfence.gvma
    mv      a0, t1
    ret

    // Leave the world: no G-stage translation, the image's interrupt enables
    // back.
    .global guest_world_restore
guest_world_restore:
    csrw    0x680, zero
    csrw    0x280, zero
    csrw    0x602, zero
    li      t0, 0x180
    csrc    0x600, t0
    .word   0x22000073
    .word   0x62000073
    csrs    sie, a0
    ret

    // Every VS-stage and G-stage translation of the world on this hart, the
    // only one the world runs on.
    .global guest_world_invalidate
guest_world_invalidate:
    .word   0x22000073
    .word   0x62000073
    ret

    // The world kernel's trap registers, to four words at a0: vscause,
    // vstval, vsepc, vsstatus.
    .global guest_world_kernel_exception
guest_world_kernel_exception:
    csrr    t0, 0x242
    sd      t0, 0(a0)
    csrr    t0, 0x243
    sd      t0, 8(a0)
    csrr    t0, 0x241
    sd      t0, 16(a0)
    csrr    t0, 0x200
    sd      t0, 24(a0)
    ret

    // What the hosting machine sets to deliver a synchronous trap to the
    // world's kernel: a0 = vscause, a1 = vstval, a2 = vsepc, a3 = the level
    // the trap came from (vsstatus.SPP). The kernel's interrupts go off as
    // they do on a trap it takes itself.
    .global guest_world_deliver
guest_world_deliver:
    csrw    0x242, a0
    csrw    0x243, a1
    csrw    0x241, a2
    li      t0, 0x122               // SPP, SPIE, SIE
    csrc    0x200, t0
    beqz    a3, 1f
    li      t0, 0x100
    csrs    0x200, t0
1:  ret

    .global guest_world_kernel_page
guest_world_kernel_page:
    la      a0, guest_world_kernel_vector
    ret
    .global guest_world_client_page
guest_world_client_page:
    la      a0, guest_world_client
    ret

    // The world kernel's trap vector, on a translation page of its own. It
    // reports to the hosting machine that a trap was taken; the case reads
    // the kernel's trap registers there and never resumes it.
    .balign 0x1000
guest_world_kernel_vector:
    ecall
1:  j       1b

    // The client, on a page of its own: one access to the address in a0,
    // then a system call that names the routine in a7. Routines are 16 bytes
    // apart.
    .balign 0x1000
guest_world_client:
    sw      a1, 0(a0)               // 0: the notification store
    li      a7, 0
    ecall
1:  j       1b
    lw      a1, 0(a0)               // 1: a load
    li      a7, 1
    ecall
1:  j       1b
    sw      a1, 8(a0)               // 2: a store beside the notification bytes
    li      a7, 2
    ecall
1:  j       1b
    sb      a1, 0(a0)               // 3: a store of the wrong width
    li      a7, 3
    ecall
1:  j       1b
    jr      a0                      // 4: a fetch
    li      a7, 4
    ecall
1:  j       1b
    .balign 0x1000
    .option pop

    .section .data
    .balign 4
guest_boot_lottery:
    .word   0

    // Low-power idle and its wake sources, for the power cases. Supervisor
    // interrupts stay globally disabled: WFI still returns when an interrupt
    // enabled in sie is pending, and the caller reads sip instead of trapping.
    .section .text.idle, "ax"
    .balign 4
    .global guest_idle_wait
guest_idle_wait:
    wfi
    ret
    // guest_sbi_value(argument, function, extension): the value an SBI call
    // returns, or -1 when the call failed.
    .global guest_sbi_value
guest_sbi_value:
    mv      a6, a1
    mv      a7, a2
    ecall
    bnez    a0, 1f
    mv      a0, a1
    ret
1:  li      a0, -1
    ret
    .global guest_counter
guest_counter:
    rdtime  a0
    ret
    .global guest_interrupt_enable_set
guest_interrupt_enable_set:
    csrs    sie, a0
    ret
    .global guest_interrupt_enable_clear
guest_interrupt_enable_clear:
    csrc    sie, a0
    ret
    .global guest_interrupt_pending
guest_interrupt_pending:
    csrr    a0, sip
    ret
    .global guest_interrupt_pending_clear
guest_interrupt_pending_clear:
    csrc    sip, a0
    ret
