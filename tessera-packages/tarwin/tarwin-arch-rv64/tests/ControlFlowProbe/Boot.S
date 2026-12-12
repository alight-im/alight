/* Zicfilp and Zicfiss executed, on a hart that implements them, through the
 * package's real Entry.S. Firmware.S starts this image in S-mode with both
 * features off; everything below follows from what the kernel entry does.
 *
 *   1. the kernel entry asks firmware for landing pads and shadow stacks,
 *      locked, and loads the boot shadow stack;
 *   2. tarwin_rv64_supervisor_cfi_state observes both in force;
 *   3. forward edge: an indirect jump to an instruction that is not a
 *      landing pad, and to a pad with the wrong label, is software-check
 *      exception 18 with stval 2; a pad is entered;
 *   4. backward edge: a return address that differs from the shadow stack's
 *      is exception 18 with stval 3;
 *   5. under Sv48, shadow-stack pages (write-only encoding) refuse ordinary
 *      stores and ssamoswap.d is the store that works;
 *   6. fp_save/fp_restore and context_init/context_switch preserve the
 *      complete legal vector state, including a nonzero interrupted element
 *      index, across a ping-pong; the instructions 2048 such switches
 *      retire are printed (benchmark);
 *   7. a context block whose return address was overwritten is caught by
 *      the switch before anything returns through it.
 *
 * Not asserted: that a shadow-stack instruction faults on an ordinary
 * writable page. Zicfiss requires it; QEMU 10.1 does not implement it (it
 * faults only on a read-only page), so the assertion could not be seen to
 * hold.
 */
.equ FWFT, 0x46574654
.equ UART, 0x10000000
.equ CONTEXT_RA, 96
.equ CONTEXT_SHADOW, 120
.equ CONTEXT_VTYPE, 384
.equ CONTEXT_VL, 392
.equ CONTEXT_VSTART, 400
.equ CONTEXT_VCSR, 408
.equ CONTEXT_VLENB, 416
.equ CONTEXT_VECTOR, 448
.equ SPELP, 1 << 23

/* VLEN=128 legal vector-control evidence. 0xc9 is e16/m2 with both
   agnostic bits; 0xd1 is e32/m2 with both agnostic bits. The vstart values
   are inside their vl values deliberately: this is live state a preempted
   vector instruction may carry, not an encoding error. */
.equ VECTOR_A_VTYPE, 0xc9
.equ VECTOR_A_VL, 13
.equ VECTOR_A_VSTART, 3
.equ VECTOR_A_VCSR, 5
.equ VECTOR_B_VTYPE, 0xd1
.equ VECTOR_B_VL, 7
.equ VECTOR_B_VSTART, 1
.equ VECTOR_B_VCSR, 2

/* Virtual addresses of the shadow stacks: one page each with an unmapped
   page above. */
.equ SHADOW_A_TOP, 0xc0001000
.equ SHADOW_B_TOP, 0xc0003000

.macro STEP n
    li t0, \n
    la t1, step
    sd t0, 0(t1)
.endm

/* The next trap must have this cause and stval (-1: any) and continues at
   \resume. */
.macro EXPECT cause, value, resume
    li t0, \cause
    la t1, expected_cause
    sd t0, 0(t1)
    li t0, \value
    sd t0, 8(t1)
    la t0, \resume
    sd t0, 16(t1)
.endm

/* The expected trap happened, at \where if given. */
.macro TRAPPED
    la t1, expected_cause
    ld t0, 0(t1)
    bgez t0, fail
.endm

.macro FWFT_CALL function, feature, value, flags
    li a7, FWFT
    li a6, \function
    li a0, \feature
    li a1, \value
    li a2, \flags
    ecall
.endm

/* Fill all thirty-two vector registers with sixty-four distinct qwords and
   then establish the legal control state. The whole-register loads are the
   architectural VLEN form, so the values do not depend on the control state
   they precede. */
.macro SET_VECTOR_STATE base, vtype, avl, vstart, vcsr
    la t0, vector_image
    li t1, \base + 300
    li t2, 64
1:  sd t1, 0(t0)
    addi t0, t0, 8
    addi t1, t1, 1
    addi t2, t2, -1
    bnez t2, 1b
    /* Establishing a new state starts the whole-register loads from zero;
       the state being replaced may itself have a nonzero interrupted index. */
    csrw vstart, zero
    la t0, vector_image
    vl8re8.v v0, (t0)
    addi t0, t0, 128
    vl8re8.v v8, (t0)
    addi t0, t0, 128
    vl8re8.v v16, (t0)
    addi t0, t0, 128
    vl8re8.v v24, (t0)
    li t0, \vtype
    li t1, \avl
    vsetvl t3, t1, t0
    li t0, \vstart
    csrw vstart, t0
    li t0, \vcsr
    csrw vcsr, t0
.endm

/* Check exactly the state SET_VECTOR_STATE establishes. */
.macro CHECK_VECTOR_STATE base, vtype, avl, vstart, vcsr
    csrr t0, vtype
    li t1, \vtype
    bne t0, t1, fail
    csrr t0, vl
    li t1, \avl
    bne t0, t1, fail
    csrr t0, vstart
    li t1, \vstart
    bne t0, t1, fail
    csrr t0, vcsr
    li t1, \vcsr
    bne t0, t1, fail
    /* Whole-register stores honour vstart themselves. Verify the live
       interrupted index above, then move the complete registers from zero
       and put the live index back. */
    csrw vstart, zero
    la t0, vector_check
    vs8r.v v0, (t0)
    addi t0, t0, 128
    vs8r.v v8, (t0)
    addi t0, t0, 128
    vs8r.v v16, (t0)
    addi t0, t0, 128
    vs8r.v v24, (t0)
    li t0, \vstart
    csrw vstart, t0
    la t0, vector_check
    li t1, \base + 300
    li t2, 64
1:  ld t3, 0(t0)
    bne t3, t1, fail
    addi t0, t0, 8
    addi t1, t1, 1
    addi t2, t2, -1
    bnez t2, 1b
.endm

/* A newly initialised context is the zero vector state: zero control words
   and zero bits in every architectural vector register. */
.macro CHECK_VECTOR_ZERO
    csrr t0, vtype
    bnez t0, fail
    csrr t0, vl
    bnez t0, fail
    csrr t0, vstart
    bnez t0, fail
    csrr t0, vcsr
    bnez t0, fail
    la t0, vector_check
    vs8r.v v0, (t0)
    addi t0, t0, 128
    vs8r.v v8, (t0)
    addi t0, t0, 128
    vs8r.v v16, (t0)
    addi t0, t0, 128
    vs8r.v v24, (t0)
    la t0, vector_check
    li t2, 64
1:  ld t3, 0(t0)
    bnez t3, fail
    addi t0, t0, 8
    addi t2, t2, -1
    bnez t2, 1b
.endm

.option arch, +zicfiss, +zicfilp, +v

.section .text.boot,"ax",@progbits
.balign 4
.globl supervisor_start
supervisor_start:
    la t0, probe_trap
    csrw stvec, t0
    la sp, probe_stack_top
    STEP 0
    /* Firmware starts the hart with neither feature. */
    FWFT_CALL 1, 1, 0, 0
    bnez a0, fail
    bnez a1, fail
    FWFT_CALL 1, 2, 0, 0
    bnez a0, fail
    bnez a1, fail
    li a0, 0
    la a1, boot_block
    j tarwin_rv64_kernel_entry

.balign 4
.globl tarwin_kernel_bootstrap
tarwin_kernel_bootstrap:
    STEP 1
    bnez a0, fail
    la t0, boot_block
    bne a1, t0, fail
    la t0, probe_trap
    csrw stvec, t0
    /* The entry asked for both and locked them: firmware reports them on
       and refuses to turn them off again. */
    FWFT_CALL 1, 1, 0, 0
    bnez a0, fail
    beqz a1, fail
    FWFT_CALL 1, 2, 0, 0
    bnez a0, fail
    beqz a1, fail
    FWFT_CALL 0, 1, 0, 0
    li t0, -13
    bne a0, t0, fail
    FWFT_CALL 0, 2, 0, 0
    li t0, -13
    bne a0, t0, fail
    /* The boot shadow stack is loaded. */
    csrr t0, ssp
    la t1, tarwin_rv64_boot_shadow_stack_top
    bne t0, t1, fail

    STEP 2
    li s4, 0x51525354
    csrw stval, s4
    call tarwin_rv64_supervisor_cfi_state
    li t0, 3
    bne a0, t0, fail
    csrr t1, stval
    bne t1, s4, fail
    csrr t0, stvec
    la t1, probe_trap
    bne t0, t1, fail
    csrr t0, sstatus
    li t1, SPELP
    and t0, t0, t1
    bnez t0, fail
    /* Refused with interrupts on. */
    csrsi sstatus, 2
    call tarwin_rv64_supervisor_cfi_state
    csrci sstatus, 2
    li t0, -1
    bne a0, t0, fail

    STEP 3
    EXPECT 18, 2, 1f
    la t1, no_pad
    jr t1
.balign 4
1:  TRAPPED
    ld t0, trap_sepc
    la t1, no_pad
    bne t0, t1, fail
    la t1, pad
    jr t1
.balign 4
pad:
    lpad 0
    /* A labelled pad takes only its own label (in x7's upper bits). */
    lui t2, 5
    la t1, labelled_pad
    jr t1
.balign 4
labelled_pad:
    lpad 5
    EXPECT 18, 2, 1f
    lui t2, 6
    la t1, labelled_pad
    jr t1
.balign 4
1:  TRAPPED
    /* A return (jalr through ra) needs no pad. */
    call leaf

    STEP 4
    csrr s1, ssp
    la s2, forged
    la s3, genuine
    mv ra, s3
    sspush ra
    csrr t0, ssp
    addi t1, s1, -8
    bne t0, t1, fail
    EXPECT 18, 3, 1f
    mv ra, s2
    sspopchk ra
    j fail
.balign 4
1:  TRAPPED
    csrr t0, ssp                  /* the failed check popped nothing */
    addi t1, s1, -8
    bne t0, t1, fail
    mv ra, s3
    sspopchk ra
    csrr t0, ssp
    bne t0, s1, fail

    STEP 5
    call build_tables
    la a0, root_table
    srli a0, a0, 12
    li t0, 9 << 60
    or a0, a0, t0
    call tarwin_rv64_write_satp
    sfence.vma
    csrr t0, satp
    beqz t0, fail
    li a0, SHADOW_A_TOP
    call tarwin_rv64_write_ssp
    la ra, genuine
    sspush ra
    li s1, SHADOW_A_TOP - 8
    csrr t0, ssp
    bne t0, s1, fail
    ld t0, 0(s1)                  /* shadow-stack pages are readable */
    la t1, genuine
    bne t0, t1, fail
    /* An ordinary store cannot change a return address. */
    EXPECT 7, -1, 1f
    la t0, forged
    sd t0, 0(s1)
    j fail
.balign 4
1:  TRAPPED
    ld t0, 0(s1)
    la t1, genuine
    bne t0, t1, fail
    la ra, genuine
    sspopchk ra
    /* ssamoswap.d is the store that reaches a shadow-stack page. */
    li a0, SHADOW_A_TOP - 16
    li a1, 0x1234
    call tarwin_rv64_ssamoswapd
    bnez a0, fail
    li a0, SHADOW_A_TOP - 16
    li a1, 0
    call tarwin_rv64_ssamoswapd
    li t0, 0x1234
    bne a0, t0, fail
    /* The page above a shadow stack is not mapped. */
    EXPECT 15, -1, 1f
    li a0, SHADOW_A_TOP
    li a1, 1
    call tarwin_rv64_ssamoswapd
    j fail
.balign 4
1:  TRAPPED

    STEP 0x5f
    /* The standalone floating-point/vector copies have the same complete-
       register obligation. Dirty their storage so a whole-register move
       that wrongly skips the prestart leaves visible evidence. */
    csrr t0, vlenb
    li t1, 16
    bne t0, t1, fail
    SET_VECTOR_STATE 0x1000, VECTOR_A_VTYPE, VECTOR_A_VL, VECTOR_A_VSTART, VECTOR_A_VCSR
    la t0, fp_storage
    li t1, -1
    li t2, 128
1:  sd t1, 0(t0)
    addi t0, t0, 8
    addi t2, t2, -1
    bnez t2, 1b
    la a0, fp_storage
    li a1, 16
    call tarwin_rv64_fp_save
    /* Capture itself is non-destructive: the interrupted element index must
       still be live before the test deliberately replaces the state. */
    CHECK_VECTOR_STATE 0x1000, VECTOR_A_VTYPE, VECTOR_A_VL, VECTOR_A_VSTART, VECTOR_A_VCSR
    SET_VECTOR_STATE 0x2000, VECTOR_B_VTYPE, VECTOR_B_VL, VECTOR_B_VSTART, VECTOR_B_VCSR
    la a0, fp_storage
    li a1, 16
    call tarwin_rv64_fp_restore
    CHECK_VECTOR_STATE 0x1000, VECTOR_A_VTYPE, VECTOR_A_VL, VECTOR_A_VSTART, VECTOR_A_VCSR

    STEP 0x60
    /* The run names vlen=128 explicitly. Never let a different emulator
       silently overrun the 1 KiB context evidence storage. */
    csrr t0, vlenb
    li t1, 16
    bne t0, t1, fail
    STEP 0x61
    la a0, context_b
    la a1, b_stack_top
    la a2, thread_b
    li a3, 0x5ca1ab1e
    li a4, SHADOW_B_TOP - 8
    call tarwin_rv64_context_init
    /* The word at the new thread's shadow-stack pointer is the return
       address its context starts with. */
    li t0, SHADOW_B_TOP - 8
    ld t0, 0(t0)
    beqz t0, fail
    la t1, context_b
    ld t2, CONTEXT_RA(t1)
    bne t0, t2, fail
    ld t2, CONTEXT_SHADOW(t1)
    li t0, SHADOW_B_TOP - 8
    bne t0, t2, fail
    STEP 0x62
    la a0, context_a
    la a1, probe_stack_top
    la a2, fail
    li a3, 0
    li a4, SHADOW_A_TOP - 64
    call tarwin_rv64_context_init
    la t0, saved_sp
    sd sp, 0(t0)
    STEP 0x63
    SET_VECTOR_STATE 0x1000, VECTOR_A_VTYPE, VECTOR_A_VL, VECTOR_A_VSTART, VECTOR_A_VCSR
    la a0, context_a
    la a1, context_b
    call tarwin_rv64_context_switch
a_first_resume:
    /* Back from B's first run, on A's shadow stack with the pushed word
       consumed. */
    csrr t0, ssp
    li t1, SHADOW_A_TOP
    bne t0, t1, fail
    ld t0, saved_sp
    bne sp, t0, fail
    STEP 0x66
    /* B's saved pointer names the return address B's switch pushed. */
    la t0, context_b
    ld t1, CONTEXT_SHADOW(t0)
    li t2, SHADOW_B_TOP - 8
    bne t1, t2, fail
    ld t1, 0(t1)
    la t2, b_first_resume
    bne t1, t2, fail
    STEP 0x67
    /* B's suspended block also carries its complete vector-control state
       and the final qword of its thirty-two architectural registers. STEP
       is diagnostic scratch and clobbers t0, so name the block again. */
    la t0, context_b
    ld t1, CONTEXT_VTYPE(t0)
    li t2, VECTOR_B_VTYPE
    bne t1, t2, fail
    ld t1, CONTEXT_VL(t0)
    li t2, VECTOR_B_VL
    bne t1, t2, fail
    ld t1, CONTEXT_VSTART(t0)
    li t2, VECTOR_B_VSTART
    bne t1, t2, fail
    ld t1, CONTEXT_VCSR(t0)
    li t2, VECTOR_B_VCSR
    bne t1, t2, fail
    ld t1, CONTEXT_VLENB(t0)
    li t2, 16
    bne t1, t2, fail
    ld t1, CONTEXT_VECTOR + 8*63(t0)
    li t2, 0x2000 + 300 + 63
    bne t1, t2, fail
    STEP 0x68
    /* A's own live state returned bit-exact through the same round trip. */
    CHECK_VECTOR_STATE 0x1000, VECTOR_A_VTYPE, VECTOR_A_VL, VECTOR_A_VSTART, VECTOR_A_VCSR
    la a0, context_a
    la a1, context_b
    call tarwin_rv64_context_switch
    csrr t0, ssp
    li t1, SHADOW_A_TOP
    bne t0, t1, fail
    ld t0, b_resumed
    li t1, 1
    bne t0, t1, fail

    STEP 0x69
    /* Benchmark: instructions retired by 1024 round trips, which is 2048
       checked switches with their vector state and the two loops around
       them. The run is under -icount, so the count is exact; it is printed,
       not compared. */
    li s4, 1024
    rdinstret s5
2:  la a0, context_a
    la a1, context_b
    call tarwin_rv64_context_switch
    addi s4, s4, -1
    bnez s4, 2b
    rdinstret s6
    sub s6, s6, s5
    beqz s6, fail
    csrr t0, ssp
    li t1, SHADOW_A_TOP
    bne t0, t1, fail
    ld t0, b_resumed
    li t1, 1025
    bne t0, t1, fail
    STEP 0x6a
    /* The benchmark itself was run with live vector state on both sides;
       after its 2048 switches A still owns exactly its original state. */
    CHECK_VECTOR_STATE 0x1000, VECTOR_A_VTYPE, VECTOR_A_VL, VECTOR_A_VSTART, VECTOR_A_VCSR
    la a0, benchmark_message
    call write_uart
    mv a0, s6
    call write_hex

    STEP 7
    /* B is suspended inside its second switch. Its context block is
       ordinary memory: redirect its return address. */
    la t0, context_b
    la t1, forged
    sd t1, CONTEXT_RA(t0)
    EXPECT 18, 3, 1f
    la a0, context_a
    la a1, context_b
    call tarwin_rv64_context_switch
    j fail
.balign 4
1:  TRAPPED
    ld sp, saved_sp
    ld t0, forged_reached
    bnez t0, fail
    /* The check that refused it is inside the switch. (QEMU 10.1 reports
       the start of the translated block holding the sspopchk rather than
       the instruction, so the exact sepc is not asserted.) */
    ld t0, trap_sepc
    la t1, tarwin_rv64_context_switch
    bltu t0, t1, fail
    la t1, tarwin_rv64_context_switch_process   /* the function after it */
    bgeu t0, t1, fail

    la a0, pass_message
    call write_uart
    j shutdown

/* The new thread: reached from the thread entry by an indirect call, so it
   starts with a landing pad. */
.balign 4
thread_b:
    lpad 0
    STEP 0x64
    li t0, 0x5ca1ab1e
    bne a0, t0, fail
    la t0, b_stack_top
    bne sp, t0, fail
    csrr t0, ssp                  /* the published word was popped */
    li t1, SHADOW_B_TOP
    bne t0, t1, fail
    CHECK_VECTOR_ZERO
    STEP 0x65
    SET_VECTOR_STATE 0x2000, VECTOR_B_VTYPE, VECTOR_B_VL, VECTOR_B_VSTART, VECTOR_B_VCSR
    la a0, context_b
    la a1, context_a
    call tarwin_rv64_context_switch
b_first_resume:
    STEP 0x6b
    csrr t0, ssp
    li t1, SHADOW_B_TOP
    bne t0, t1, fail
    CHECK_VECTOR_STATE 0x2000, VECTOR_B_VTYPE, VECTOR_B_VL, VECTOR_B_VSTART, VECTOR_B_VCSR
1:  la t0, b_resumed
    ld t1, 0(t0)
    addi t1, t1, 1
    sd t1, 0(t0)
    la a0, context_b
    la a1, context_a
    call tarwin_rv64_context_switch
    j 1b

.balign 4
no_pad:
    j fail
.balign 4
leaf:
    ret
.balign 4
genuine:
    j fail
.balign 4
forged:
    la t0, forged_reached
    li t1, 1
    sd t1, 0(t0)
    j fail

/* Sv48, identity: devices and RAM as two gigabyte leaves, and one table of
   4 KiB pages at 0xc0000000 holding the two shadow stacks. */
build_tables:
    la t0, root_table
    la t1, gigabyte_table
    srli t2, t1, 2
    ori t2, t2, 1
    sd t2, 0(t0)
    li t2, 0xc7                   /* 0x0: devices, read and write */
    sd t2, 0(t1)
    li t2, (0x80000000 >> 2) | 0xcf
    sd t2, 16(t1)
    la t0, megabyte_table
    srli t2, t0, 2
    ori t2, t2, 1
    sd t2, 24(t1)
    la t1, page_table
    srli t2, t1, 2
    ori t2, t2, 1
    sd t2, 0(t0)
    la t0, shadow_a_page
    srli t2, t0, 2
    ori t2, t2, 0xc5              /* valid, write only: a shadow-stack page */
    sd t2, 0(t1)
    la t0, shadow_b_page
    srli t2, t0, 2
    ori t2, t2, 0xc5
    sd t2, 16(t1)
    ret

/* Every trap the probe takes is one it announced. */
.balign 4
probe_trap:
    la t1, expected_cause
    csrr t0, scause
    ld t2, 0(t1)
    bne t0, t2, unexpected
    ld t2, 8(t1)
    li t3, -1
    beq t2, t3, 1f
    csrr t0, stval
    bne t0, t2, unexpected
1:  li t0, -1
    sd t0, 0(t1)
    csrr t0, sepc
    la t2, trap_sepc
    sd t0, 0(t2)
    ld t0, 16(t1)
    csrw sepc, t0
    li t0, SPELP
    csrc sstatus, t0
    li t0, 0x100                  /* back to supervisor mode */
    csrs sstatus, t0
    sret

unexpected:
    la sp, probe_stack_top
    la a0, trap_message
    call write_uart
    csrr a0, scause
    call write_hex
    csrr a0, sepc
    call write_hex
    csrr a0, stval
    call write_hex
fail:
    la sp, probe_stack_top
    la a0, fail_message
    call write_uart
    ld a0, step
    call write_hex
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 1
    ecall
0:  j 0b

shutdown:
    li a7, 0x53525354
    li a6, 0
    li a0, 0
    li a1, 0
    ecall
0:  j 0b

write_uart:
    li t1, UART
1:  lbu t0, 0(a0)
    beqz t0, 2f
    sb t0, 0(t1)
    addi a0, a0, 1
    j 1b
2:  ret

/* a0 as sixteen hexadecimal digits and a newline. */
write_hex:
    li t1, UART
    li t2, 60
1:  srl t0, a0, t2
    andi t0, t0, 15
    addi t0, t0, '0'
    li t3, '9'
    bleu t0, t3, 2f
    addi t0, t0, 'a' - '0' - 10
2:  sb t0, 0(t1)
    addi t2, t2, -4
    bgez t2, 1b
    li t0, '\n'
    sb t0, 0(t1)
    ret

/* Nothing here takes a trap through the kernel's vector. */
.globl tarwin_rv64_thread_work
tarwin_rv64_thread_work:
.globl tarwin_rv64_exception_dispatch
tarwin_rv64_exception_dispatch:
    j fail

.section .rodata,"a",@progbits
pass_message: .asciz "RV64-CONTROL-FLOW-INTEGRITY\n"
benchmark_message: .asciz "instructions for 2048 context switches: 0x"
fail_message: .asciz "RV64-CONTROL-FLOW-FAIL step "
trap_message: .asciz "unexpected trap: scause, sepc, stval\n"

.section .data
.balign 8
expected_cause: .quad -1
expected_stval: .quad -1
resume: .quad 0
trap_sepc: .quad 0
step: .quad 0
saved_sp: .quad 0
b_resumed: .quad 0
forged_reached: .quad 0
boot_block: .quad 0x5442494254424954

.section .bss
.balign 4096
root_table: .zero 4096
gigabyte_table: .zero 4096
megabyte_table: .zero 4096
page_table: .zero 4096
shadow_a_page: .zero 4096
shadow_b_page: .zero 4096
.balign 64
vector_image: .zero 512
vector_check: .zero 512
fp_storage: .zero 1024
context_a: .zero 1024
context_b: .zero 1024
.balign 16
    .zero 16384
probe_stack_top:
    .zero 16384
b_stack_top:
