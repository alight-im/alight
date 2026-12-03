# Boot stub of the rv64 parity guest: QEMU virt without firmware, machine mode.
        .section .text.boot, "ax"
        .globl _start
_start:
        li      t0, 0x6000
        csrs    mstatus, t0
        la      sp, guest_stack_top
        la      a0, guest_scratch
        call    cpu_aes_guest
        la      a1, pass_text
        beqz    a0, 1f
        la      a1, fail_text
        addi    a0, a0, '0'
        sb      a0, 5(a1)
1:      li      a2, 0x10000000
2:      lbu     a3, 0(a1)
        beqz    a3, 3f
        sb      a3, 0(a2)
        addi    a1, a1, 1
        j       2b
3:      li      a0, 0x100000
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
        la      a1, fail_text
        li      a0, 'S'
        sb      a0, 5(a1)
        j       1b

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
pass_text: .asciz "CPUAES PASS\n"
fail_text: .asciz "FAIL ?\n"
        .balign 8
        .globl __stack_chk_guard
__stack_chk_guard: .quad 0x5d1c9a3be2f40786

        .bss
        .balign 16
guest_scratch: .space (5 + 10 + 256) * 4096
guest_stack: .space 65536
guest_stack_top:
