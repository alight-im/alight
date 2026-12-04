// Entry of the boot-path test kernel (see Main.swift). tarboot enters here
// under Tarwin.md section 6.6: on aarch64 at EL2, MMU off, interrupts masked,
// x0 = physical address of the boot information block; on rv64 in HS-mode,
// satp = 0, interrupts disabled, a0 = hart ID, a1 = that address. The state
// is captured before anything can change it and handed to Swift.
//
// The image runs where tarboot placed it, at physical addresses, so all
// code is PC-relative. The one relative relocation in the image is
// boottest_slot: tarboot must have slid it to the randomized virtual base.

#if defined(__aarch64__)
        .section .text.startup, "ax"
        .globl  _start
_start:
        mrs     x1, CurrentEL
        mov     x2, #-1
        cmp     x1, #(2 << 2)
        b.ne    1f
        mrs     x2, sctlr_el2
1:      mrs     x3, daif
        msr     daifset, #0xf
        adrp    x4, boottest_stack_top
        add     x4, x4, :lo12:boottest_stack_top
        mov     sp, x4
        adr     x4, _start
        sub     x4, x4, #0x4000         // kernel.ld asserts _start is at 0x4000
        adrp    x5, boottest_slot
        ldr     x5, [x5, :lo12:boottest_slot]
        sub     x5, x5, #0x4000         // the slot names _start
        mov     x29, #0
        mov     x30, #0
        bl      boottest_main
        .globl  tarboot_stop
tarboot_stop:
        msr     daifset, #0xf
2:      wfe
        b       2b

        .text
// uint64_t boottest_smc(uint64_t function, uint64_t a, uint64_t b, uint64_t c)
        .globl  boottest_smc
boottest_smc:
        smc     #0
        ret

// uint64_t boottest_mpidr(void)
        .globl  boottest_mpidr
boottest_mpidr:
        mrs     x0, mpidr_el1
        ret

// Device register access: one load or store of exactly the stated width.
        .globl  tarboot_read32
tarboot_read32:
        ldr     w0, [x0]
        ret
        .globl  tarboot_write32
tarboot_write32:
        str     w1, [x0]
        ret
        .globl  tarboot_read8
tarboot_read8:
        ldrb    w0, [x0]
        ret
        .globl  tarboot_write8
tarboot_write8:
        strb    w1, [x0]
        ret

        .globl  boottest_write16
boottest_write16:
        strh    w1, [x0]
        ret

#elif defined(__riscv)
        .section .text.startup, "ax"
        .globl  _start
_start:
        .option push
        .option norvc
        auipc   zero, 0                 // lpad 0: tarboot's jump expects one where pads are enforced
        .option pop
        csrr    t0, satp
        csrr    t1, sstatus
        csrw    sie, zero
        csrci   sstatus, 2
        lla     t2, tarboot_stop
        csrw    stvec, t2
        li      t2, 1 << 13             // compiled Swift copies through FP registers
        csrs    sstatus, t2
        mv      a3, a0                  // hart ID
        mv      a0, a1                  // boot information block
        mv      a1, t0
        mv      a2, t1
        lla     sp, boottest_stack_top
        lla     a4, _start
        li      t2, 0x4000              // kernel.ld asserts _start is at 0x4000
        sub     a4, a4, t2
        lla     a5, boottest_slot
        ld      a5, 0(a5)
        sub     a5, a5, t2              // the slot names _start
        li      fp, 0
        li      ra, 0
        call    boottest_main
        .balign 4
        .globl  tarboot_stop
tarboot_stop:
        csrw    sie, zero
        csrci   sstatus, 2
1:      wfi
        j       1b

        .text
// uint64_t boottest_sbi(uint64_t extension, uint64_t function, uint64_t a,
//     uint64_t b): the call's value, or all ones when it reports an error.
        .globl  boottest_sbi
boottest_sbi:
        mv      a7, a0
        mv      a6, a1
        mv      a0, a2
        mv      a1, a3
        ecall
        beqz    a0, 1f
        li      a1, -1
1:      mv      a0, a1
        ret

// uint64_t boottest_hypervisor_mode(void): 1 in HS-mode, where hstatus can
// be read; 0 where reading it traps.
        .globl  boottest_hypervisor_mode
boottest_hypervisor_mode:
        li      a0, 0
        csrr    t2, stvec
        lla     t0, 3f
        csrw    stvec, t0
        .option push
        .option norvc
        csrr    t1, 0x600
        li      a0, 1
        .option pop
2:      csrw    stvec, t2
        ret
        .balign 4
3:      lla     t0, 2b
        csrw    sepc, t0
        sret

// void tarboot_supervisor_integrity(uint64_t words[9]): tarboot's own
// reading of landing pads and shadow stacks in supervisor mode.
#include "../../rv64/Integrity.S"

// Device register access: one load or store of exactly the stated width.
        .globl  tarboot_read32
tarboot_read32:
        lwu     a0, 0(a0)
        ret
        .globl  tarboot_write32
tarboot_write32:
        sw      a1, 0(a0)
        ret
        .globl  tarboot_read8
tarboot_read8:
        lbu     a0, 0(a0)
        ret
        .globl  tarboot_write8
tarboot_write8:
        sb      a1, 0(a0)
        ret

        .globl  boottest_write16
boottest_write16:
        sh      a1, 0(a0)
        ret


#elif defined(__x86_64__)
        .section .text.startup, "ax"
        .globl  _start
_start:
        endbr64
        // Capture the handoff state before anything can change it. The
        // arguments to Swift are: TBIB, CR0, CR4 with EFER.LME/LMA encoded
        // in bits 32/33, RFLAGS, physical base and randomized virtual base.
        mov     %rdi, %r10
        mov     %cr0, %rsi
        mov     %cr4, %r11
        mov     $0xc0000080, %ecx       // IA32_EFER
        rdmsr                           // eax is EFER's low half
        mov     %r11, %rdx
        test    $(1 << 8), %eax         // LME
        jz      1f
        bts     $32, %rdx
1:      test    $(1 << 10), %eax        // LMA
        jz      2f
        bts     $33, %rdx
2:      pushfq
        pop     %rcx
        mov     %r10, %rdi
        lea     boottest_stack_top(%rip), %rsp
        and     $-16, %rsp
        xor     %ebp, %ebp
        lea     _start(%rip), %r8
        sub     $0x4000, %r8            // kernel.ld asserts _start is at 0x4000
        mov     boottest_slot(%rip), %r9
        sub     $0x4000, %r9            // the slot names _start
        cli
        call    boottest_main
        .globl  tarboot_stop
tarboot_stop:
        endbr64
        cli
3:      hlt
        jmp     3b

        .text
// Device register access: one load or store of exactly the stated width.
        .globl  tarboot_read32
tarboot_read32:
        endbr64
        mov     (%rdi), %eax
        ret
        .globl  tarboot_write32
tarboot_write32:
        endbr64
        mov     %esi, (%rdi)
        ret
        .globl  tarboot_read8
tarboot_read8:
        endbr64
        movzbl  (%rdi), %eax
        ret
        .globl  tarboot_write8
tarboot_write8:
        endbr64
        mov     %sil, (%rdi)
        ret

        .globl  boottest_write16
boottest_write16:
        endbr64
        mov     %si, (%rdi)
        ret

// x86 port I/O: one IN or OUT of exactly the stated width.
        .globl  tarboot_in8
tarboot_in8:
        endbr64
        mov     %edi, %edx
        in      %dx, %al
        movzbl  %al, %eax
        ret
        .globl  tarboot_out8
tarboot_out8:
        endbr64
        mov     %edi, %edx
        mov     %esi, %eax
        out     %al, %dx
        ret
        .globl  tarboot_out16
tarboot_out16:
        endbr64
        mov     %edi, %edx
        mov     %esi, %eax
        out     %ax, %dx
        ret

#endif
        .section .data.rel.ro, "aw"
        .balign 8
        .globl  boottest_slot
boottest_slot:
        .quad   _start
