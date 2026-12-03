/* Process half of the aarch64 user-trap probe: the image header the kernel
 * reads, LibTessera's system-call stub, and one stub outside LibTessera.
 */
.section .text.start,"ax"
.globl user_start
user_start:
    b user_main                     /* x0 = first handle name */
    .balign 8
    .quad library_code_begin        /* +8  */
    .quad library_code_end          /* +16 */
user_verdict:
    .quad 0                         /* +24: written by user_report */

.section .text.library,"ax"
/* uint64_t library_call(number, const uint64_t in[8], uint64_t out[4])
 * Issues the call with every register that carries neither an argument nor
 * a result holding a known value, and returns how many of them changed.
 */
.globl library_call
library_call:
    sub sp, sp, #192
    stp x19, x20, [sp, #0]
    stp x21, x22, [sp, #16]
    stp x23, x24, [sp, #32]
    stp x25, x26, [sp, #48]
    stp x27, x28, [sp, #64]
    stp x29, x30, [sp, #80]
    stp d8, d9, [sp, #96]
    stp d10, d11, [sp, #112]
    stp d12, d13, [sp, #128]
    stp d14, d15, [sp, #144]
    stp x2, x0, [sp, #160]          /* out, number */
    str x1, [sp, #176]              /* in */
    mov x16, x0
    mov x17, x1
    /* Known values: x8..x15 and x18..x30 hold their index under a marker,
     * x17 holds the stack pointer, v0..v31 hold index + 1 in every byte. */
    .irp n, 8, 9, 10, 11, 12, 13, 14, 15, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30
    mov x\n, #\n
    movk x\n, #0x5a5a, lsl #48
    .endr
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    movi v\n\().16b, #(\n + 1)
    .endr
    ldp x0, x1, [x17, #0]
    ldp x2, x3, [x17, #16]
    ldp x4, x5, [x17, #32]
    ldp x6, x7, [x17, #48]
    mov x17, sp
    svc #0
    /* Store the four results; x1..x3 are scratch from here on and x0
     * counts the registers that changed. */
    str x0, [sp, #184]
    ldr x0, [sp, #160]
    str x1, [x0, #8]
    stp x2, x3, [x0, #16]
    ldr x1, [sp, #184]
    str x1, [x0, #0]
    mov x0, #0
    mov x1, sp
    cmp x17, x1
    cinc x0, x0, ne
    ldr x1, [sp, #168]
    cmp x16, x1
    cinc x0, x0, ne
    ldr x1, [sp, #176]
    ldp x2, x3, [x1, #32]
    cmp x4, x2
    cinc x0, x0, ne
    cmp x5, x3
    cinc x0, x0, ne
    ldp x2, x3, [x1, #48]
    cmp x6, x2
    cinc x0, x0, ne
    cmp x7, x3
    cinc x0, x0, ne
    .irp n, 8, 9, 10, 11, 12, 13, 14, 15, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30
    mov x1, #\n
    movk x1, #0x5a5a, lsl #48
    cmp x\n, x1
    cinc x0, x0, ne
    .endr
    .irp n, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31
    mov x2, v\n\().d[0]
    mov x3, v\n\().d[1]
    mov x1, #((\n + 1) * 0x0101)
    orr x1, x1, x1, lsl #16
    orr x1, x1, x1, lsl #32
    cmp x2, x1
    cinc x0, x0, ne
    cmp x3, x1
    cinc x0, x0, ne
    .endr
    ldp x19, x20, [sp, #0]
    ldp x21, x22, [sp, #16]
    ldp x23, x24, [sp, #32]
    ldp x25, x26, [sp, #48]
    ldp x27, x28, [sp, #64]
    ldp x29, x30, [sp, #80]
    ldp d8, d9, [sp, #96]
    ldp d10, d11, [sp, #112]
    ldp d12, d13, [sp, #128]
    ldp d14, d15, [sp, #144]
    add sp, sp, #192
    ret

.section .text,"ax"
/* The same instruction outside LibTessera's code. It does not return. */
.globl outside_call
outside_call:
    mov x16, x0
    mov x0, x1
    svc #0
    b .

/* void user_report(uint64_t verdict) */
.globl user_report
user_report:
    adr x9, user_verdict
    str x0, [x9]
    ret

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
