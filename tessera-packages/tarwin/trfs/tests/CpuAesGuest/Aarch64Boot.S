// Boot stub of the aarch64 parity guest: QEMU virt, entered at EL1.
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
        bl      cpu_aes_guest
        adr     x1, pass_text
        cbz     x0, 1f
        adr     x1, fail_text
        add     w0, w0, #'0'
        strb    w0, [x1, #5]
1:      mov     x2, #0x09000000
2:      ldrb    w3, [x1], #1
        cbz     w3, 3f
        strb    w3, [x2]
        b       2b
3:      mov     x0, #0x84000000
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
        mov     x0, #('S' - '0')
        adr     x1, fail_text
        add     w0, w0, #'0'
        strb    w0, [x1, #5]
        b       1b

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
