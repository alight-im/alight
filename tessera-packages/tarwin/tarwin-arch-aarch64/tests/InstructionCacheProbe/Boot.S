/*
 * Bare-metal harness for written-instruction cache synchronization on
 * Tarwin's aarch64 port, on QEMU's virt machine at EL2 in the host regime.
 *
 * Probe.swift writes replacement instruction bytes into probe_code and calls
 * them through probe_call_code. This file supplies the host-regime setup, a
 * cacheable identity translation, the stack and the semihosting exit path.
 * Semihosting is harness I/O, not kernel functionality.
 */
.arch armv8.5-a

.section .text.boot,"ax"
.balign 16
.globl _start
_start:
    msr daifset, #0xf
    msr spsel, #1
    mrs x9, CurrentEL
    cmp x9, #0x8
    b.ne fail_wrong_el
    adrp x9, probe_stack_top
    add x9, x9, :lo12:probe_stack_top
    mov sp, x9
    mov fp, xzr

    /* EL2 is the host: E2H, TGE and AArch64 lower state. */
    mov x0, #(1 << 34)
    orr x0, x0, #(1 << 31)
    orr x0, x0, #(1 << 27)
    msr hcr_el2, x0
    isb

    /* Identity-map QEMU's 1 to 8 GiB RAM blocks with the mandatory 16 KiB
     * granule as inner-shareable normal write-back memory (MAIR index zero).
     * The image and probe_code are in block 32. Writable executable identity
     * translation is probe-local: the production kernel's separate protected
     * mapping transition is not under test here, while cacheable translation
     * is exactly what the instruction-cache primitive needs.
     */
    adrp x23, probe_tables
    add x23, x23, :lo12:probe_tables
    mov x1, x23
    mov x2, #(3 * 16384 / 8)
1:  str xzr, [x1], #8
    subs x2, x2, #1
    b.ne 1b
    add x1, x23, #16384
    orr x2, x1, #3
    str x2, [x23]
    add x24, x23, #32768
    orr x2, x24, #3
    str x2, [x1]
    mov x1, #32
    mov x3, #(0x400 | 0x300 | 1)
1:  orr x2, x3, x1, lsl #25
    str x2, [x24, x1, lsl #3]
    add x1, x1, #1
    cmp x1, #256
    b.lo 1b

    /* MAIR index zero is normal write-back. The other indices are not used
     * by this probe. */
    mov x9, #0xff
    msr mair_el1, x9
    mrs x9, id_aa64mmfr0_el1
    and x22, x9, #0xf
    mov x10, #5
    cmp x22, x10
    csel x22, x22, x10, lo
    mov x9, #0xb510
    movk x9, #0x7510, lsl #16
    orr x9, x9, x22, lsl #32
    msr tcr_el1, x9
    msr ttbr0_el1, x23
    isb
    tlbi vmalle1
    tlbi alle2
    dsb sy
    isb

    /* Enable translation, the data cache and the instruction cache before
     * any instruction bytes are rewritten. Preserve the reset/architectural
     * control values and set only the three controls this probe needs. */
    mrs x9, sctlr_el1
    orr x9, x9, #1
    orr x9, x9, #(1 << 2)
    orr x9, x9, #(1 << 12)
    msr sctlr_el1, x9
    isb

    bl probe_main
    cbnz x0, probe_fail
    adrp x1, pass_message
    add x1, x1, :lo12:pass_message
    b report

fail_wrong_el:
    mov x0, #0x20
    /* fall through */

/* void probe_fail(code): report "FAIL <code>" as two letters ('a' is 0),
 * the high and low four bits of the code, and stop. */
.balign 16
.globl probe_fail
probe_fail:
    msr daifset, #0xf
    adrp x1, fail_digits
    add x1, x1, :lo12:fail_digits
    and x2, x0, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #6]
    lsr x2, x0, #4
    and x2, x2, #0xf
    add x2, x2, #'a'
    strb w2, [x1, #5]
report:
    mov x0, #4
    hlt #0xf000
    adrp x1, exit_block
    add x1, x1, :lo12:exit_block
    mov x0, #0x20
    hlt #0xf000
    b .

/* uint64_t probe_call_code(uint64_t address): enter the generated code. */
.balign 16
.globl probe_call_code
probe_call_code:
    bti c
    blr x0
    ret

/* uint64_t probe_code_address(void) */
.balign 16
.globl probe_code_address
probe_code_address:
    bti c
    adrp x0, probe_code
    add x0, x0, :lo12:probe_code
    ret

.section .rodata
.balign 8
exit_block: .quad 0x20026, 0
pass_message: .asciz "AARCH64-INSTRUCTION-CACHE\n"

.section .data
.balign 8
fail_digits: .asciz "FAIL aa\n"

.section .bss,"aw",%nobits
.balign 16384
probe_tables: .skip (3 * 16384)
.balign 4096
.globl probe_code
probe_code: .skip 8192
.balign 16
probe_stack: .skip 32768
probe_stack_top:
