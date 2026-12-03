// Boot stub of the aarch64 block guest: QEMU virt, entered at EL1.
        .section .text.boot, "ax"
        .globl _start
_start:
        mov     x0, #(3 << 20)
        msr     cpacr_el1, x0
        isb
        adrp    x0, guest_stack_top
        add     x0, x0, :lo12:guest_stack_top
        mov     sp, x0
        adrp    x0, guest_scratch
        add     x0, x0, :lo12:guest_scratch
        bl      block_guest
        mov     x0, #0x84000000
        add     x0, x0, #8
        hvc     #0
4:      wfi
        b       4b

        // The guest hashes nothing; the standard library only links this.
        .globl arc4random_buf
arc4random_buf:
        ret

        .globl __stack_chk_fail
__stack_chk_fail:
        mov     x2, #0x09000000
        mov     w3, #'S'
        strb    w3, [x2]
        mov     x0, #0x84000000
        add     x0, x0, #8
        hvc     #0
5:      wfi
        b       5b

        .globl memset
memset: mov     x3, x0
1:      cbz     x2, 2f
        strb    w1, [x3], #1
        sub     x2, x2, #1
        b       1b
2:      ret

        .globl memcpy
        .globl memmove
memmove:
        cmp     x0, x1
        b.ls    memcpy
        add     x3, x0, x2
        add     x4, x1, x2
1:      cbz     x2, 2f
        ldrb    w5, [x4, #-1]!
        strb    w5, [x3, #-1]!
        sub     x2, x2, #1
        b       1b
2:      ret
memcpy: mov     x3, x0
1:      cbz     x2, 2f
        ldrb    w4, [x1], #1
        strb    w4, [x3], #1
        sub     x2, x2, #1
        b       1b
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
