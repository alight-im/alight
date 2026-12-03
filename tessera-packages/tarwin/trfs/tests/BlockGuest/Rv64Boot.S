# Boot stub of the rv64 block guest: QEMU virt without firmware, machine mode.
        .section .text.boot, "ax"
        .globl _start
_start:
        li      t0, 0x6000
        csrs    mstatus, t0
        la      sp, guest_stack_top
        la      a0, guest_scratch
        call    block_guest
        li      a0, 0x100000
        li      a1, 0x5555
        sw      a1, 0(a0)
4:      wfi
        j       4b

        # The guest hashes nothing; the standard library only links this.
        .globl arc4random_buf
arc4random_buf:
        ret

        .globl __stack_chk_fail
__stack_chk_fail:
        li      a2, 0x10000000
        li      a3, 'S'
        sb      a3, 0(a2)
        li      a0, 0x100000
        li      a1, 0x5555
        sw      a1, 0(a0)
5:      wfi
        j       5b

        .globl memset
memset: mv      a3, a0
1:      beqz    a2, 2f
        sb      a1, 0(a3)
        addi    a3, a3, 1
        addi    a2, a2, -1
        j       1b
2:      ret

        .globl memcpy
        .globl memmove
memmove:
        bleu    a0, a1, memcpy
        add     a3, a0, a2
        add     a4, a1, a2
1:      beqz    a2, 2f
        addi    a3, a3, -1
        addi    a4, a4, -1
        lbu     a5, 0(a4)
        sb      a5, 0(a3)
        addi    a2, a2, -1
        j       1b
2:      ret
memcpy: mv      a3, a0
1:      beqz    a2, 2f
        lbu     a4, 0(a1)
        sb      a4, 0(a3)
        addi    a1, a1, 1
        addi    a3, a3, 1
        addi    a2, a2, -1
        j       1b
2:      ret

        .data
        .balign 8
        .globl __stack_chk_guard
__stack_chk_guard: .quad 0x5d1c9a3be2f40786

        .bss
        .balign 4096
guest_scratch: .space 36 * 4096
guest_stack: .space 65536
guest_stack_top:
