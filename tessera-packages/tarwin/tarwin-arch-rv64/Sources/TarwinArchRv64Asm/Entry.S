/* Tarwin rv64 privileged entry and context primitives.
 *
 * Contract boundary: this file exports architecture primitives only. Thread
 * creation, trap interpretation, shadow-stack publication, Sv48 root activation
 * and scheduling policy belong to the kernel composition.
 */
#if defined(__riscv) && (__riscv_xlen == 64) && !defined(__linux__) && !defined(__APPLE__) && !defined(_WIN32)
.option push
.option arch, +zicfiss, +zicfilp, +h, +svinval, +v, +zkr

.equ TARWIN_RV64_CONTEXT_S0, 0
.equ TARWIN_RV64_CONTEXT_S1, 8
.equ TARWIN_RV64_CONTEXT_S2, 16
.equ TARWIN_RV64_CONTEXT_S3, 24
.equ TARWIN_RV64_CONTEXT_S4, 32
.equ TARWIN_RV64_CONTEXT_S5, 40
.equ TARWIN_RV64_CONTEXT_S6, 48
.equ TARWIN_RV64_CONTEXT_S7, 56
.equ TARWIN_RV64_CONTEXT_S8, 64
.equ TARWIN_RV64_CONTEXT_S9, 72
.equ TARWIN_RV64_CONTEXT_S10, 80
.equ TARWIN_RV64_CONTEXT_S11, 88
.equ TARWIN_RV64_CONTEXT_RA, 96
.equ TARWIN_RV64_CONTEXT_SP, 104
.equ TARWIN_RV64_CONTEXT_FCSR, 112
.equ TARWIN_RV64_CONTEXT_SHADOW, 120
.equ TARWIN_RV64_CONTEXT_F0, 128
.equ TARWIN_RV64_CONTEXT_VTYPE, 384
.equ TARWIN_RV64_CONTEXT_VL, 392
.equ TARWIN_RV64_CONTEXT_VSTART, 400
.equ TARWIN_RV64_CONTEXT_VCSR, 408
.equ TARWIN_RV64_CONTEXT_VLENB, 416
.equ TARWIN_RV64_CONTEXT_VECTOR, 448
.equ TARWIN_RV64_CONTEXT_FIXED_SIZE, 448
.equ TARWIN_RV64_CONTEXT_ALIGN, 64

/* x1..x31 are stored in register order at (xN - 1) * 8. */
.equ TARWIN_RV64_FRAME_RA, 0
.equ TARWIN_RV64_FRAME_SP, 8
.equ TARWIN_RV64_FRAME_GP, 16
.equ TARWIN_RV64_FRAME_TP, 24
.equ TARWIN_RV64_FRAME_T0, 32
.equ TARWIN_RV64_FRAME_T1, 40
.equ TARWIN_RV64_FRAME_T2, 48
.equ TARWIN_RV64_FRAME_S0, 56
.equ TARWIN_RV64_FRAME_S1, 64
.equ TARWIN_RV64_FRAME_A0, 72
.equ TARWIN_RV64_FRAME_A1, 80
.equ TARWIN_RV64_FRAME_A2, 88
.equ TARWIN_RV64_FRAME_A3, 96
.equ TARWIN_RV64_FRAME_A4, 104
.equ TARWIN_RV64_FRAME_A5, 112
.equ TARWIN_RV64_FRAME_A6, 120
.equ TARWIN_RV64_FRAME_A7, 128
.equ TARWIN_RV64_FRAME_S2, 136
.equ TARWIN_RV64_FRAME_S3, 144
.equ TARWIN_RV64_FRAME_S4, 152
.equ TARWIN_RV64_FRAME_S5, 160
.equ TARWIN_RV64_FRAME_S6, 168
.equ TARWIN_RV64_FRAME_S7, 176
.equ TARWIN_RV64_FRAME_S8, 184
.equ TARWIN_RV64_FRAME_S9, 192
.equ TARWIN_RV64_FRAME_S10, 200
.equ TARWIN_RV64_FRAME_S11, 208
.equ TARWIN_RV64_FRAME_T3, 216
.equ TARWIN_RV64_FRAME_T4, 224
.equ TARWIN_RV64_FRAME_T5, 232
.equ TARWIN_RV64_FRAME_T6, 240
.equ TARWIN_RV64_FRAME_SEPC, 248
.equ TARWIN_RV64_FRAME_SSTATUS, 256
.equ TARWIN_RV64_FRAME_SCAUSE, 264
.equ TARWIN_RV64_FRAME_STVAL, 272
.equ TARWIN_RV64_FRAME_FCSR, 280
.equ TARWIN_RV64_FRAME_FROM_USER, 288
.equ TARWIN_RV64_FRAME_F0, 296
.equ TARWIN_RV64_FRAME_USER_SSP, 552
.equ TARWIN_RV64_FRAME_KERNEL_SSP, 560
.equ TARWIN_RV64_FRAME_SIZE, 568
.equ TARWIN_RV64_FRAME_ALLOC, 576
.equ TARWIN_RV64_FRAME_ALIGN, 16

.equ TARWIN_RV64_PERCPU_EXCEPTION_TOP, 0
.equ TARWIN_RV64_PERCPU_EXCEPTION_NESTING, 8
.equ TARWIN_RV64_PERCPU_ENTRY_T6, 16
.equ TARWIN_RV64_PERCPU_ENTRY_SP, 24
.equ TARWIN_RV64_PERCPU_USER_TP, 32
.equ TARWIN_RV64_PERCPU_ENTRY_T4, 40
.equ TARWIN_RV64_PERCPU_ENTRY_T5, 48
.equ TARWIN_RV64_PERCPU_ENTRY_USER_SSP, 56
.equ TARWIN_RV64_PERCPU_KERNEL_SSP, 64
.equ TARWIN_RV64_PERCPU_THREAD_WORK, 72
.equ TARWIN_RV64_PERCPU_THREAD_STACK_TOP, 80
.equ TARWIN_RV64_PERCPU_SPECULATION, 88
.equ TARWIN_RV64_PERCPU_PROCESSOR, 96
.equ TARWIN_RV64_PERCPU_PROBE_FRAME_TABLE, 104
.equ TARWIN_RV64_PERCPU_PROBE_FRAME_SLOTS, 112
.equ TARWIN_RV64_PERCPU_PROBE_FRAME_SLOT, 120
.equ TARWIN_RV64_PERCPU_CONTROL_SIZE, 128

/* Tarwin sections 18.4 and 25.8: overwrite the branch predictor state that
   code on the other side of a protection boundary trained, as the word at
   TARWIN_RV64_PERCPU_SPECULATION says (RvEntrySpeculationControl: bits 15:0
   branch-history iterations, bits 31:16 return-stack depth, zero for a hart
   that needs nothing). RISC-V has no predictor barrier instruction, so both
   forms are instruction sequences (decision AR-056).

   Branch history: each iteration takes two branches, the jump and the loop
   branch, and so shifts two entries of this code's own into the history.

   Return stack: each iteration is a call that is never returned from, so
   every return prediction the other side left is replaced by the address
   after the call, which holds a jump to itself: a return that mispredicts
   through a stale entry runs nothing else until it resolves. The call links
   through ra and pushes nothing on the Zicfiss shadow stack, which only
   sspush writes.

   tp is the per-CPU base. Clobbers ra, t4 and t5. */
.macro TARWIN_RV64_PREDICTOR_OVERWRITE
    ld t4, TARWIN_RV64_PERCPU_SPECULATION(tp)
    beqz t4, 96f
    slli t5, t4, 48
    srli t5, t5, 48
    beqz t5, 92f
90: j 91f
91: addi t5, t5, -1
    bnez t5, 90b
92: slli t5, t4, 32
    srli t5, t5, 48
    beqz t5, 96f
93: jal ra, 95f
94: j 94b
95: addi t5, t5, -1
    bnez t5, 93b
96:
.endm

/* User pointer masking starts disabled on every hart entry. senvcfg is
   firmware-inherited state, so an arbitrary tag interpretation must never
   become the first user ABI. This is initialization, not a refusal of Supm:
   after boot composition publishes each thread's exact mode through the
   senvcfg read/modify/write/readback primitive before that thread returns to
   user mode. The copy boundary then applies the architectural ignore
   transformation itself because supervisor SUM accesses do not use the user
   mode's mask. Bits 33...32 are PMM: encoding 01 is reserved, 10 masks seven
   bits and 11 masks sixteen. Zero is the only state this boot edge owns.

   Straight-line code: a0 and a1 are preserved. Clobbers t0 and t1. */
.macro TARWIN_RV64_DISABLE_USER_POINTER_MASKING
    li t0, 0x300000000
    csrc senvcfg, t0
    csrr t1, senvcfg
    and t1, t1, t0
    bnez t1, tarwin_rv64_bad_boot
.endm

/* Smstateen/Ssstateen: user mode starts with no access to extension state
   outside the FS/VS contract. sstateen0...3 are written zero at every hart
   entry and read back exactly. A read-only one bit means user mode can reach
   custom, Zcmt or future extension state that Tarwin neither contexts nor
   admits, so the hart is bad boot evidence rather than a weaker machine.
   Numeric CSR addresses keep this contract independent of assembler extension
   spelling: 0x10c...0x10f are sstateen0...sstateen3.

   Straight-line code. Preserves a0/a1 and clobbers t0...t2. */
.macro TARWIN_RV64_INITIALIZE_USER_STATE_ENABLES
    csrw 0x10c, zero
    csrw 0x10d, zero
    csrw 0x10e, zero
    csrw 0x10f, zero
    csrr t0, 0x10c
    csrr t1, 0x10d
    or t0, t0, t1
    csrr t1, 0x10e
    or t0, t0, t1
    csrr t1, 0x10f
    or t0, t0, t1
    bnez t0, tarwin_rv64_bad_boot
.endm

/* Tarwin section 6.7: each hart turns its control-flow integrity on before
   it runs any other kernel code. For user mode that is senvcfg.LPE and
   senvcfg.SSE. For supervisor mode it is menvcfg.LPE and menvcfg.SSE, which
   only machine mode writes: either firmware set them before it entered the
   kernel, or the hart asks through the SBI firmware-features extension
   (FWFT: set(feature, 1, LOCK) for LANDING_PAD and SHADOW_STACK) and locks
   the answer.

   senvcfg.SSE holds a one only where menvcfg.SSE is set, so a hart whose
   firmware has already configured it is recognised without a trap and makes
   no SBI call (a machine entered without supervisor firmware has none to
   call). Nothing here trusts a return value: the composition proves what is
   in force with tarwin_rv64_supervisor_cfi_state (decision AR-057).

   Straight-line code: a0 and a1 are preserved. Clobbers a2, a6, a7, t0, s2
   and s3. */
.macro TARWIN_RV64_ENABLE_SUPERVISOR_CFI
    li t0, 0xc
    csrs senvcfg, t0
    csrr t0, senvcfg
    andi t0, t0, 8
    bnez t0, 99f
    mv s2, a0
    mv s3, a1
    li a7, 0x10                    /* SBI base */
    li a6, 3                       /* probe_extension */
    li a0, 0x46574654              /* FWFT */
    ecall
    bnez a0, 98f
    beqz a1, 98f
    li a7, 0x46574654
    li a6, 0                       /* set */
    li a0, 1                       /* LANDING_PAD */
    li a1, 1
    li a2, 1                       /* LOCK */
    ecall
    li a7, 0x46574654
    li a6, 0
    li a0, 2                       /* SHADOW_STACK */
    li a1, 1
    li a2, 1
    ecall
98: mv a0, s2
    mv a1, s3
    li t0, 0xc                     /* SSE takes now if firmware agreed */
    csrs senvcfg, t0
99:
.endm

/* Section 5.1 makes both supervisor CFI mechanisms mandatory hardware, not
   optional conveniences: after the enable request the entry itself proves
   them before any kernel code that a missing enforcement could endanger.
   The observer is architecture code in this same object, needs no stack and
   restores the trap controls it borrows. a0 and a1 (the architectural boot
   or handoff arguments) survive in s2/s3; failure is terminal before the
   hart has a kernel stack. */
.macro TARWIN_RV64_REQUIRE_SUPERVISOR_CFI
    mv s2, a0
    mv s3, a1
    call tarwin_rv64_supervisor_cfi_state
    mv t0, a0
    mv a0, s2
    mv a1, s3
    li t1, 3
    bne t0, t1, tarwin_rv64_bad_boot
.endm

.section .text.tarwin_rv64_entry,"ax",@progbits
.balign 16
.globl tarwin_rv64_kernel_entry
.type tarwin_rv64_kernel_entry,@function
tarwin_rv64_kernel_entry:
    lpad 0
    csrw sie, zero
    csrw sip, zero
    /* sstatus.FS=Dirty and VS=Dirty: ordinary floating-point and vector
       state is eager, never lazily enabled or carried as an unknown initial
       machine state. */
    li t0, 0x6600
    csrs sstatus, t0
    /* Section 6.7: supervisor access to user memory is closed (SUM=0)
       before any other kernel code; only the user-copy primitives open it. */
    li t0, 0x40000
    csrc sstatus, t0
    TARWIN_RV64_DISABLE_USER_POINTER_MASKING
    TARWIN_RV64_INITIALIZE_USER_STATE_ENABLES
    TARWIN_RV64_ENABLE_SUPERVISOR_CFI
    TARWIN_RV64_REQUIRE_SUPERVISOR_CFI
    /* With shadow stacks in force the hart has one before the first
       function that could push: ssp is a register of this mode exactly
       when senvcfg.SSE reads one. */
    csrr t0, senvcfg
    andi t0, t0, 8
    beqz t0, 1f
    la t0, tarwin_rv64_boot_shadow_stack_top
    csrw ssp, t0
1:
    csrr t0, satp
    bnez t0, tarwin_rv64_bad_boot
    la sp, tarwin_rv64_boot_stack_top
    andi sp, sp, -16
    mv fp, zero
    /* a0 is the boot hart id and a1 the physical TBIB address, exactly as
       supplied by the boot environment. */
    call tarwin_kernel_bootstrap
0:  wfi
    j 0b

.globl tarwin_rv64_bad_boot
tarwin_rv64_bad_boot:
0:  wfi
    j 0b

/* Secondary-hart entry through SBI HSM hart_start (Tarwin §6.7).  The
 * composition passes this symbol's physical address as start_addr and the
 * physical address of one 64-byte-aligned boot block as opaque.  HSM enters
 * in S-mode with a0 the hart identifier, a1 the opaque value, interrupts
 * masked and satp bare.
 *
 * Boot block layout (qwords, physical addressing; decision AR-027):
 *   0  satp value for the kernel secondary root in its active Sv48/Sv57 mode
 *   8  this hart's kernel-virtual boot stack top, 16-byte aligned
 *   16 this hart's kernel-virtual per-CPU block base
 *   24 kernel-virtual secondary bootstrap entry, noreturn, a0 = hart id
 *   32 expected vlenb, or zero when the composition checks uniformity itself
 *
 * The secondary root MUST identity-map the pages holding this veneer and the
 * boot block: instruction fetches between the satp write and the final
 * virtual jump execute at their physical addresses.  Every other mapping is
 * the kernel's ordinary higher half.  Security state comes first exactly as
 * on the boot hart — no kernel code may run on this hart before eager FP /
 * vector state and the control-flow-integrity enables are in
 * effect.
 */
.balign 16
.globl tarwin_rv64_secondary_entry
.type tarwin_rv64_secondary_entry,@function
tarwin_rv64_secondary_entry:
    lpad 0
    csrw sie, zero
    csrw sip, zero
    li t0, 0x6600
    csrs sstatus, t0
    /* Section 6.7: supervisor access to user memory is closed (SUM=0)
       before any other kernel code; only the user-copy primitives open it. */
    li t0, 0x40000
    csrc sstatus, t0
    TARWIN_RV64_DISABLE_USER_POINTER_MASKING
    TARWIN_RV64_INITIALIZE_USER_STATE_ENABLES
    TARWIN_RV64_ENABLE_SUPERVISOR_CFI
    TARWIN_RV64_REQUIRE_SUPERVISOR_CFI
    csrr t0, satp
    bnez t0, tarwin_rv64_bad_boot
    beqz a1, tarwin_rv64_bad_boot
    andi t0, a1, 63
    bnez t0, tarwin_rv64_bad_boot
    mv t3, a0                      /* hart id survives the translation switch */
    ld t0, 0(a1)                   /* satp value */
    ld t1, 8(a1)                   /* kernel-virtual boot stack top */
    ld t2, 16(a1)                  /* kernel-virtual per-CPU base */
    ld t4, 24(a1)                  /* kernel-virtual bootstrap entry */
    ld t5, 32(a1)                  /* expected vlenb, zero unchecked */
    beqz t0, tarwin_rv64_bad_boot  /* a bare root can never be the kernel's */
    beqz t1, tarwin_rv64_bad_boot
    beqz t2, tarwin_rv64_bad_boot
    beqz t4, tarwin_rv64_bad_boot
    andi t6, t1, 15
    bnez t6, tarwin_rv64_bad_boot
    beqz t5, 1f
    csrr t6, vlenb
    bne t6, t5, tarwin_rv64_bad_boot  /* heterogeneous VLEN is terminal */
1:
    csrw satp, t0
    sfence.vma
    /* Identity-mapped tail: registers alone carry the kernel-virtual state. */
    mv sp, t1
    mv fp, zero
    mv tp, t2
    csrw sscratch, zero
    /* ssp is not loaded here: nothing after the fence reads memory, and the
       continuation is compiled code that pushes nothing on a shadow stack
       before it installs this hart's (rv64WriteShadowStackPointer). */
    mv a0, t3
    jr t4

/* context_init(context, stackTop, entry, argument, initialShadowSP)
 * The vector extension is mandatory in rv64.base, so the context has a
 * machine-dependent size: the fixed 448-byte integer/FP/control header plus
 * 32 * vlenb bytes for v0...v31. The primitive reads vlenb itself rather
 * than trusting a size argument, and stores it in the context. Context
 * switch compares this fact on both sides so a heterogeneous-VLEN migration
 * is terminal instead of silent vector-state corruption; Tarwin platforms
 * must present one VLEN across every hart (decision AR-022).
 */
.globl tarwin_rv64_context_init
.type tarwin_rv64_context_init,@function
tarwin_rv64_context_init:
    lpad 0
    beqz a0, 8f
    andi t0, a0, TARWIN_RV64_CONTEXT_ALIGN - 1
    bnez t0, 8f
    andi t0, a1, 15
    bnez t0, 8f
    beqz a2, 8f
    beqz a4, 8f
    andi t0, a4, 7
    bnez t0, 8f
    csrr t2, vlenb
    beqz t2, 8f
    addi t0, t2, -1
    and t0, t0, t2
    bnez t0, 8f                     /* vlenb is architectural power-of-two */
    slli t3, t2, 5                  /* 32 vector registers */
    addi t3, t3, TARWIN_RV64_CONTEXT_FIXED_SIZE
    srli t3, t3, 3                  /* the complete size is a qword count */
    mv t4, a0
1:  sd zero, 0(t4)
    addi t4, t4, 8
    addi t3, t3, -1
    bnez t3, 1b
    sd a1, TARWIN_RV64_CONTEXT_SP(a0)
    sd a2, TARWIN_RV64_CONTEXT_S0(a0)
    sd a3, TARWIN_RV64_CONTEXT_S1(a0)
    sd a4, TARWIN_RV64_CONTEXT_SHADOW(a0)
    sd t2, TARWIN_RV64_CONTEXT_VLENB(a0)
    la t1, tarwin_rv64_thread_entry
    sd t1, TARWIN_RV64_CONTEXT_RA(a0)
    /* The word at the initial SSP is the one the first switch to this
       context pops and checks against the return address above. Shadow-stack
       memory takes no ordinary store. */
    ssamoswap.d t0, t1, (a4)
    ret
8:  unimp

/* Thread entries are kernel function pointers supplied by composition. The
   ABI entry receives its argument in a0; a return is a bug and is terminal. */
.type tarwin_rv64_thread_entry,@function
tarwin_rv64_thread_entry:
    mv a0, s1
    jalr ra, s0, 0
0:  unimp
    j 0b

/* context_switch(save, restore). Kernel preemption is disabled by the caller,
   so callee-saved integer state, FCSR and f0...f31, the complete scalable
   vector state, and the supervisor shadow-stack pointer are the ordinary
   execution state. Saving every vector register is deliberate: unlike SVE,
   SME or AMX, RVV is rv64.base ordinary vector state and Tarwin §12.10 makes
   it eager at every switch. The shadow field is the suspended stack's SSP
   itself, naming the word that holds the context's return address: the
   switch pushes it when it suspends a thread, context_init publishes the
   thread entry there for a new one, and the switch pops and checks it
   against the block's return address when it resumes (decision AR-058).
   Unlike x64 CET, Zicfiss exposes a writable supervisor SSP CSR. */
.globl tarwin_rv64_context_switch
.type tarwin_rv64_context_switch,@function
tarwin_rv64_context_switch:
    lpad 0
    andi t0, a0, TARWIN_RV64_CONTEXT_ALIGN - 1
    bnez t0, 8f
    andi t0, a1, TARWIN_RV64_CONTEXT_ALIGN - 1
    bnez t0, 8f
    csrr t2, vlenb
    ld t3, TARWIN_RV64_CONTEXT_VLENB(a0)
    bne t2, t3, 8f
    ld t3, TARWIN_RV64_CONTEXT_VLENB(a1)
    bne t2, t3, 8f
    sd s0, TARWIN_RV64_CONTEXT_S0(a0)
    sd s1, TARWIN_RV64_CONTEXT_S1(a0)
    sd s2, TARWIN_RV64_CONTEXT_S2(a0)
    sd s3, TARWIN_RV64_CONTEXT_S3(a0)
    sd s4, TARWIN_RV64_CONTEXT_S4(a0)
    sd s5, TARWIN_RV64_CONTEXT_S5(a0)
    sd s6, TARWIN_RV64_CONTEXT_S6(a0)
    sd s7, TARWIN_RV64_CONTEXT_S7(a0)
    sd s8, TARWIN_RV64_CONTEXT_S8(a0)
    sd s9, TARWIN_RV64_CONTEXT_S9(a0)
    sd s10, TARWIN_RV64_CONTEXT_S10(a0)
    sd s11, TARWIN_RV64_CONTEXT_S11(a0)
    sd ra, TARWIN_RV64_CONTEXT_RA(a0)
    sd sp, TARWIN_RV64_CONTEXT_SP(a0)
    frcsr t0
    sd t0, TARWIN_RV64_CONTEXT_FCSR(a0)
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fsd f\n, TARWIN_RV64_CONTEXT_F0 + 8*\n(a0)
.endr
    csrr t0, vtype
    sd t0, TARWIN_RV64_CONTEXT_VTYPE(a0)
    csrr t0, vl
    sd t0, TARWIN_RV64_CONTEXT_VL(a0)
    csrr t0, vstart
    sd t0, TARWIN_RV64_CONTEXT_VSTART(a0)
    /* Whole-register vector moves have their own effective length and
       still honour vstart: a nonzero interrupted element index would make
       them skip the prestart part of every register. The interrupted index
       is now safely in the context, so the moves below run from zero. */
    csrw vstart, zero
    csrr t0, vcsr
    sd t0, TARWIN_RV64_CONTEXT_VCSR(a0)
    slli t2, t2, 3                  /* bytes covered by one eight-register group */
    addi t3, a0, TARWIN_RV64_CONTEXT_VECTOR
    vs8r.v v0, (t3)
    add t3, t3, t2
    vs8r.v v8, (t3)
    add t3, t3, t2
    vs8r.v v16, (t3)
    add t3, t3, t2
    vs8r.v v24, (t3)
    /* The return address this thread resumes at goes on its shadow stack:
       the context block is ordinary writable memory, the shadow stack is
       not, and the switch back pops and checks it. */
    sspush ra
    csrr t0, ssp
    sd t0, TARWIN_RV64_CONTEXT_SHADOW(a0)

    ld t0, TARWIN_RV64_CONTEXT_SHADOW(a1)
    beqz t0, 8f
    andi t1, t0, 7
    bnez t1, 8f
    csrw ssp, t0
    csrr t2, vlenb
    slli t2, t2, 3
    addi t3, a1, TARWIN_RV64_CONTEXT_VECTOR
    vl8re8.v v0, (t3)
    add t3, t3, t2
    vl8re8.v v8, (t3)
    add t3, t3, t2
    vl8re8.v v16, (t3)
    add t3, t3, t2
    vl8re8.v v24, (t3)
    ld t0, TARWIN_RV64_CONTEXT_VTYPE(a1)
    ld t1, TARWIN_RV64_CONTEXT_VL(a1)
    vsetvl x0, t1, t0               /* also resets vstart */
    ld t0, TARWIN_RV64_CONTEXT_VSTART(a1)
    csrw vstart, t0
    ld t0, TARWIN_RV64_CONTEXT_VCSR(a1)
    csrw vcsr, t0
    ld s0, TARWIN_RV64_CONTEXT_S0(a1)
    ld s1, TARWIN_RV64_CONTEXT_S1(a1)
    ld s2, TARWIN_RV64_CONTEXT_S2(a1)
    ld s3, TARWIN_RV64_CONTEXT_S3(a1)
    ld s4, TARWIN_RV64_CONTEXT_S4(a1)
    ld s5, TARWIN_RV64_CONTEXT_S5(a1)
    ld s6, TARWIN_RV64_CONTEXT_S6(a1)
    ld s7, TARWIN_RV64_CONTEXT_S7(a1)
    ld s8, TARWIN_RV64_CONTEXT_S8(a1)
    ld s9, TARWIN_RV64_CONTEXT_S9(a1)
    ld s10, TARWIN_RV64_CONTEXT_S10(a1)
    ld s11, TARWIN_RV64_CONTEXT_S11(a1)
    ld ra, TARWIN_RV64_CONTEXT_RA(a1)
    /* A return address that is not the one this context was suspended with
       (or, for a new thread, the thread entry context_init published) is a
       software-check exception here, before anything returns through it. */
    sspopchk ra
    ld sp, TARWIN_RV64_CONTEXT_SP(a1)
    ld t0, TARWIN_RV64_CONTEXT_FCSR(a1)
    fscsr t0
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fld f\n, TARWIN_RV64_CONTEXT_F0 + 8*\n(a1)
.endr
    ret
8:  unimp

/* context_switch_process(save, restore): the context switch between threads
   of processes that do not share a job (Tarwin section 25.8). The outgoing
   process trained this hart's predictors; they are overwritten as at an
   entry from user mode before any state of the incoming thread is loaded,
   and the return that ends the switch then predicts through an entry this
   code wrote. tp is the per-CPU base, as everywhere in the kernel. */
.globl tarwin_rv64_context_switch_process
.type tarwin_rv64_context_switch_process,@function
tarwin_rv64_context_switch_process:
    lpad 0
    mv t6, ra
    TARWIN_RV64_PREDICTOR_OVERWRITE
    mv ra, t6
    j tarwin_rv64_context_switch
.size tarwin_rv64_context_switch_process, . - tarwin_rv64_context_switch_process

/* Direct-vector trap entry. stvec points here with vector mode zero. The
   per-CPU invariant is tp=per-CPU base and sscratch=0 while in the kernel;
   while user runs sscratch is the per-CPU base. */
.globl tarwin_rv64_trap_entry
.type tarwin_rv64_trap_entry,@function
.balign 4
tarwin_rv64_trap_entry:
    csrrw tp, sscratch, tp
    beqz tp, 1f
    sd t6, TARWIN_RV64_PERCPU_ENTRY_T6(tp)
    sd sp, TARWIN_RV64_PERCPU_ENTRY_SP(tp)
    sd t4, TARWIN_RV64_PERCPU_ENTRY_T4(tp)
    sd t5, TARWIN_RV64_PERCPU_ENTRY_T5(tp)
    csrr t6, sscratch
    sd t6, TARWIN_RV64_PERCPU_USER_TP(tp)
    csrw sscratch, zero
    /* User and supervisor shadow stacks share the architectural ssp CSR.
       Capture the user value, then restore this kernel thread's supervisor
       SSP before any kernel call or return can consume shadow state. */
    csrrw t5, ssp, zero
    sd t5, TARWIN_RV64_PERCPU_ENTRY_USER_SSP(tp)
    ld t5, TARWIN_RV64_PERCPU_KERNEL_SSP(tp)
    csrw ssp, t5
    li t6, 1
    j 2f
1:  csrrw tp, sscratch, tp
    sd t6, TARWIN_RV64_PERCPU_ENTRY_T6(tp)
    sd sp, TARWIN_RV64_PERCPU_ENTRY_SP(tp)
    sd t4, TARWIN_RV64_PERCPU_ENTRY_T4(tp)
    sd t5, TARWIN_RV64_PERCPU_ENTRY_T5(tp)
    /* A kernel entry keeps the interrupted context's exact SSP before the
       dispatcher's first call can push another return edge. The per-CPU
       user-SSP scratch carries it only until the frame exists below. */
    csrr t5, ssp
    sd t5, TARWIN_RV64_PERCPU_ENTRY_USER_SSP(tp)
    li t6, 0
2:
    /* t6 is the user flag. Increment the nesting count atomically. */
    li t5, 1
    addi t4, tp, TARWIN_RV64_PERCPU_EXCEPTION_NESTING
    amoadd.d t5, t5, (t4)
    bnez t5, 3f
    ld sp, TARWIN_RV64_PERCPU_EXCEPTION_TOP(tp)
    beqz sp, tarwin_rv64_bad_percpu
    andi t4, sp, 15
    bnez t4, tarwin_rv64_bad_percpu
3:
    li t4, TARWIN_RV64_FRAME_ALLOC
    sub sp, sp, t4
    andi sp, sp, -16
    sd ra, TARWIN_RV64_FRAME_RA(sp)
    sd gp, TARWIN_RV64_FRAME_GP(sp)
    sd t0, TARWIN_RV64_FRAME_T0(sp)
    sd t1, TARWIN_RV64_FRAME_T1(sp)
    sd t2, TARWIN_RV64_FRAME_T2(sp)
    sd s0, TARWIN_RV64_FRAME_S0(sp)
    sd s1, TARWIN_RV64_FRAME_S1(sp)
    sd a0, TARWIN_RV64_FRAME_A0(sp)
    sd a1, TARWIN_RV64_FRAME_A1(sp)
    sd a2, TARWIN_RV64_FRAME_A2(sp)
    sd a3, TARWIN_RV64_FRAME_A3(sp)
    sd a4, TARWIN_RV64_FRAME_A4(sp)
    sd a5, TARWIN_RV64_FRAME_A5(sp)
    sd a6, TARWIN_RV64_FRAME_A6(sp)
    sd a7, TARWIN_RV64_FRAME_A7(sp)
    sd s2, TARWIN_RV64_FRAME_S2(sp)
    sd s3, TARWIN_RV64_FRAME_S3(sp)
    sd s4, TARWIN_RV64_FRAME_S4(sp)
    sd s5, TARWIN_RV64_FRAME_S5(sp)
    sd s6, TARWIN_RV64_FRAME_S6(sp)
    sd s7, TARWIN_RV64_FRAME_S7(sp)
    sd s8, TARWIN_RV64_FRAME_S8(sp)
    sd s9, TARWIN_RV64_FRAME_S9(sp)
    sd s10, TARWIN_RV64_FRAME_S10(sp)
    sd s11, TARWIN_RV64_FRAME_S11(sp)
    sd t3, TARWIN_RV64_FRAME_T3(sp)
    ld t5, TARWIN_RV64_PERCPU_ENTRY_T4(tp)
    sd t5, TARWIN_RV64_FRAME_T4(sp)
    ld t5, TARWIN_RV64_PERCPU_ENTRY_T5(tp)
    sd t5, TARWIN_RV64_FRAME_T5(sp)
    sd t6, TARWIN_RV64_FRAME_FROM_USER(sp)
    ld t5, TARWIN_RV64_PERCPU_ENTRY_T6(tp)
    sd t5, TARWIN_RV64_FRAME_T6(sp)
    ld t5, TARWIN_RV64_PERCPU_ENTRY_SP(tp)
    sd t5, TARWIN_RV64_FRAME_SP(sp)
    /* Save tp as observed in the interrupted context. In a user frame it is
       the user thread pointer captured from sscratch; in kernel it is the
       per-CPU base already resident in tp. */
    beqz t6, 4f
    ld t5, TARWIN_RV64_PERCPU_USER_TP(tp)
    j 5f
4:  mv t5, tp
5:  sd t5, TARWIN_RV64_FRAME_TP(sp)
    csrr t5, sepc
    sd t5, TARWIN_RV64_FRAME_SEPC(sp)
    csrr t5, sstatus
    sd t5, TARWIN_RV64_FRAME_SSTATUS(sp)
    csrr t5, scause
    sd t5, TARWIN_RV64_FRAME_SCAUSE(sp)
    csrr t5, stval
    sd t5, TARWIN_RV64_FRAME_STVAL(sp)
    ld t5, TARWIN_RV64_PERCPU_ENTRY_USER_SSP(tp)
    beqz t6, 90f
    sd t5, TARWIN_RV64_FRAME_USER_SSP(sp)
    sd zero, TARWIN_RV64_FRAME_KERNEL_SSP(sp)
    j 91f
90: sd zero, TARWIN_RV64_FRAME_USER_SSP(sp)
    sd t5, TARWIN_RV64_FRAME_KERNEL_SSP(sp)
91:
    /* The frame above preserves the interrupted sstatus before the kernel
       touches it. Supervisor trap and switch code must be able to save the
       mandatory ordinary FP/vector state even if a malformed frame or a
       kernel path left FS/VS clear; user enablement remains the frame's own
       restored sstatus, not this temporary supervisor permission. */
    li t5, 0x6600
    csrs sstatus, t5
    frcsr t5
    sd t5, TARWIN_RV64_FRAME_FCSR(sp)
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fsd f\n, TARWIN_RV64_FRAME_F0 + 8*\n(sp)
.endr
    /* An entry from user mode overwrites what user code trained before the
       first indirect branch or return of the kernel: everything above is
       straight-line code and direct branches. ra, t4 and t5 are in the
       frame; t6 is still the user flag. */
    beqz t6, 97f
    TARWIN_RV64_PREDICTOR_OVERWRITE
97:
    mv a0, sp
    call tarwin_rv64_exception_dispatch

    csrci sstatus, 2             /* SIE=0: restoration is non-restartable */
    /* Leave the exception level while tp still names the per-CPU block.  t5
       is the depth this exit leaves: one for the outermost. */
    li t5, -1
    addi t4, tp, TARWIN_RV64_PERCPU_EXCEPTION_NESTING
    amoadd.d t5, t5, (t4)
    /* Tarwin section 12.9: the kernel is fully preemptible, and section 8.3
       runs exceptions on this per-CPU stack, where nothing may sleep or
       switch threads: the hart's next first-level entry overwrites the
       frame.  When the outermost exception returns with thread work
       requested, move the frame to the interrupted thread's own kernel
       stack and call the composition there.  Kernel code interrupted with
       interrupts off (SPIE clear) gets none: the request stays set for the
       code that turns them back on.  The shadow stack does not move: the
       trap entry already loaded this thread's supervisor SSP. */
    li t4, 1
    bne t5, t4, 8f
    ld t5, TARWIN_RV64_PERCPU_THREAD_WORK(tp)
    beqz t5, 8f
    ld t5, TARWIN_RV64_FRAME_FROM_USER(sp)
    bnez t5, 6f
    ld t5, TARWIN_RV64_FRAME_SSTATUS(sp)
    andi t5, t5, 0x20            /* SPIE */
    beqz t5, 8f
    ld t6, TARWIN_RV64_FRAME_SP(sp)   /* below the interrupted kernel frame */
    j 7f
6:  ld t6, TARWIN_RV64_PERCPU_THREAD_STACK_TOP(tp)
    beqz t6, tarwin_rv64_bad_percpu
7:  li t4, TARWIN_RV64_FRAME_ALLOC
    sub t6, t6, t4
    andi t6, t6, -TARWIN_RV64_FRAME_ALIGN
    /* Every register is free here: the frame holds the interrupted ones. */
    mv t3, t6
    mv a1, sp
    add t4, sp, t4
0:  ld t5, 0(a1)
    sd t5, 0(t3)
    addi a1, a1, 8
    addi t3, t3, 8
    bne a1, t4, 0b
    /* The exception stack is free from here: the nesting count is zero and
       the frame no longer lives on it. */
    mv sp, t6
    mv a0, sp
    call tarwin_rv64_thread_work
    /* The work may return with interrupts on, and on another hart; tp is
       that hart's block, because no context switch changes tp. */
    csrci sstatus, 2
8:
    ld t5, TARWIN_RV64_FRAME_SEPC(sp)
    csrw sepc, t5
    /* Restore floating-point state while supervisor FS/VS permission is
       explicitly enabled.  The interrupted frame's sstatus is published only
       after the FP loads below; a user frame with FS/VS clear must not
       disable the restoration instructions themselves. */
    li t5, 0x6600
    csrs sstatus, t5
    ld t5, TARWIN_RV64_FRAME_FCSR(sp)
    fscsr t5
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fld f\n, TARWIN_RV64_FRAME_F0 + 8*\n(sp)
.endr
    /* Publish sscratch and the user SSP for a user return before restoring
       tp. Save the live supervisor SSP first: ssp is one architectural CSR
       shared across privilege transitions, so the next user trap needs this
       exact kernel value. */
    ld t5, TARWIN_RV64_FRAME_SSTATUS(sp)
    andi t5, t5, 0x100
    bnez t5, 6f
    csrr t5, ssp
    sd t5, TARWIN_RV64_PERCPU_KERNEL_SSP(tp)
    ld t5, TARWIN_RV64_FRAME_USER_SSP(sp)
    csrw ssp, t5
    csrw sscratch, tp
    ld tp, TARWIN_RV64_FRAME_TP(sp)
6:
    ld t5, TARWIN_RV64_FRAME_SSTATUS(sp)
    li t4, -3                  /* keep current SIE clear; sret restores it from SPIE */
    and t5, t5, t4
    csrw sstatus, t5
    ld ra, TARWIN_RV64_FRAME_RA(sp)
    ld gp, TARWIN_RV64_FRAME_GP(sp)
    ld t0, TARWIN_RV64_FRAME_T0(sp)
    ld t1, TARWIN_RV64_FRAME_T1(sp)
    ld t2, TARWIN_RV64_FRAME_T2(sp)
    ld s0, TARWIN_RV64_FRAME_S0(sp)
    ld s1, TARWIN_RV64_FRAME_S1(sp)
    ld a0, TARWIN_RV64_FRAME_A0(sp)
    ld a1, TARWIN_RV64_FRAME_A1(sp)
    ld a2, TARWIN_RV64_FRAME_A2(sp)
    ld a3, TARWIN_RV64_FRAME_A3(sp)
    ld a4, TARWIN_RV64_FRAME_A4(sp)
    ld a5, TARWIN_RV64_FRAME_A5(sp)
    ld a6, TARWIN_RV64_FRAME_A6(sp)
    ld a7, TARWIN_RV64_FRAME_A7(sp)
    ld s2, TARWIN_RV64_FRAME_S2(sp)
    ld s3, TARWIN_RV64_FRAME_S3(sp)
    ld s4, TARWIN_RV64_FRAME_S4(sp)
    ld s5, TARWIN_RV64_FRAME_S5(sp)
    ld s6, TARWIN_RV64_FRAME_S6(sp)
    ld s7, TARWIN_RV64_FRAME_S7(sp)
    ld s8, TARWIN_RV64_FRAME_S8(sp)
    ld s9, TARWIN_RV64_FRAME_S9(sp)
    ld s10, TARWIN_RV64_FRAME_S10(sp)
    ld s11, TARWIN_RV64_FRAME_S11(sp)
    ld t3, TARWIN_RV64_FRAME_T3(sp)
    ld t4, TARWIN_RV64_FRAME_T4(sp)
    ld t5, TARWIN_RV64_FRAME_T5(sp)
    ld t6, TARWIN_RV64_FRAME_T6(sp)
    ld sp, TARWIN_RV64_FRAME_SP(sp)
    sret

/* Initial entry into a user frame. Composition passes the frame base and a
   kernel exception top; the frame must be complete, aligned and represent a
   user context. This primitive never returns. */
.globl tarwin_rv64_sret_frame
.type tarwin_rv64_sret_frame,@function
tarwin_rv64_sret_frame:
    lpad 0
    /* The transition is non-restartable.  Enforce the primitive's masked-
     * interrupt boundary here exactly as the trap-return path does before it
     * republishes sepc, sstatus, sscratch and the user/kernel SSP pair.
     */
    csrci sstatus, 2             /* SIE=0 */
    andi t0, a0, TARWIN_RV64_FRAME_ALIGN - 1
    bnez t0, tarwin_rv64_bad_percpu
    andi t0, a1, 15
    bnez t0, tarwin_rv64_bad_percpu
    sd a1, TARWIN_RV64_PERCPU_EXCEPTION_TOP(tp)
    li t0, 0
    sd t0, TARWIN_RV64_PERCPU_EXCEPTION_NESTING(tp)
    ld t0, TARWIN_RV64_FRAME_SSTATUS(a0)
    andi t0, t0, 0x100
    bnez t0, tarwin_rv64_bad_percpu
    ld t0, TARWIN_RV64_FRAME_USER_SSP(a0)
    beqz t0, tarwin_rv64_bad_percpu
    andi t1, t0, 7
    bnez t1, tarwin_rv64_bad_percpu
    csrr t1, ssp
    sd t1, TARWIN_RV64_PERCPU_KERNEL_SSP(tp)
    csrw ssp, t0
    csrw sscratch, tp
    mv sp, a0
    ld t5, TARWIN_RV64_FRAME_SEPC(sp)
    csrw sepc, t5
    /* Restore floating-point state while supervisor FS/VS permission is
       explicitly enabled.  The interrupted frame's sstatus is published only
       after the FP loads below; a user frame with FS/VS clear must not
       disable the restoration instructions themselves. */
    li t5, 0x6600
    csrs sstatus, t5
    /* This primitive is first user entry, so its vector state is the initial
       zero state even when the composition entered the kernel thread without
       passing through a machine-context restore first. Set AVL to e8/m8
       VLMAX (eight times vlenb) and write each eight-register group; RVV is
       mandatory, so this is exact state initialization rather than optional
       cleanup. */
    csrr t4, vlenb
    slli t4, t4, 3
    li t5, 0xc3                  /* vtype: e8, m8, tail/mask agnostic */
    vsetvl t4, t4, t5
    vmv.v.i v0, 0
    vmv.v.i v8, 0
    vmv.v.i v16, 0
    vmv.v.i v24, 0
    li t5, 0
    vsetvl x0, t5, t5            /* initial vl=0, vtype=0 */
    csrw vstart, zero
    csrw vcsr, zero
    ld t5, TARWIN_RV64_FRAME_FCSR(sp)
    fscsr t5
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fld f\n, TARWIN_RV64_FRAME_F0 + 8*\n(sp)
.endr
    ld t5, TARWIN_RV64_FRAME_SSTATUS(sp)
    li t4, -3                  /* keep current SIE clear; sret restores it from SPIE */
    and t5, t5, t4
    csrw sstatus, t5
    ld tp, TARWIN_RV64_FRAME_TP(sp)
    ld ra, TARWIN_RV64_FRAME_RA(sp)
    ld gp, TARWIN_RV64_FRAME_GP(sp)
    ld t0, TARWIN_RV64_FRAME_T0(sp)
    ld t1, TARWIN_RV64_FRAME_T1(sp)
    ld t2, TARWIN_RV64_FRAME_T2(sp)
    ld s0, TARWIN_RV64_FRAME_S0(sp)
    ld s1, TARWIN_RV64_FRAME_S1(sp)
    ld a0, TARWIN_RV64_FRAME_A0(sp)
    ld a1, TARWIN_RV64_FRAME_A1(sp)
    ld a2, TARWIN_RV64_FRAME_A2(sp)
    ld a3, TARWIN_RV64_FRAME_A3(sp)
    ld a4, TARWIN_RV64_FRAME_A4(sp)
    ld a5, TARWIN_RV64_FRAME_A5(sp)
    ld a6, TARWIN_RV64_FRAME_A6(sp)
    ld a7, TARWIN_RV64_FRAME_A7(sp)
    ld s2, TARWIN_RV64_FRAME_S2(sp)
    ld s3, TARWIN_RV64_FRAME_S3(sp)
    ld s4, TARWIN_RV64_FRAME_S4(sp)
    ld s5, TARWIN_RV64_FRAME_S5(sp)
    ld s6, TARWIN_RV64_FRAME_S6(sp)
    ld s7, TARWIN_RV64_FRAME_S7(sp)
    ld s8, TARWIN_RV64_FRAME_S8(sp)
    ld s9, TARWIN_RV64_FRAME_S9(sp)
    ld s10, TARWIN_RV64_FRAME_S10(sp)
    ld s11, TARWIN_RV64_FRAME_S11(sp)
    ld t3, TARWIN_RV64_FRAME_T3(sp)
    ld t4, TARWIN_RV64_FRAME_T4(sp)
    ld t5, TARWIN_RV64_FRAME_T5(sp)
    ld t6, TARWIN_RV64_FRAME_T6(sp)
    ld sp, TARWIN_RV64_FRAME_SP(sp)
    sret

.globl tarwin_rv64_bad_percpu
tarwin_rv64_bad_percpu:
0:  unimp
    j 0b

/* Standalone ordinary floating-point/vector copies for the scheduler's
 * @KernelFloatingPoint bracket. Storage layout (qwords unless noted):
 * f0...f31 at 0...248, fcsr 256, vtype 264, vl 272, vstart 280, vcsr 288,
 * vlenb 296, then v0...v31 as four whole eight-register groups at byte 320.
 * The complete allocation is 320 + 32*vlenb bytes and 64-byte aligned.  This
 * is an exact copy primitive only: interrupt ownership, nesting and the lane
 * whose state is being borrowed remain scheduler composition invariants.
 */
.equ TARWIN_RV64_FP_FCSR, 256
.equ TARWIN_RV64_FP_VTYPE, 264
.equ TARWIN_RV64_FP_VL, 272
.equ TARWIN_RV64_FP_VSTART, 280
.equ TARWIN_RV64_FP_VCSR, 288
.equ TARWIN_RV64_FP_VLENB, 296
.equ TARWIN_RV64_FP_VECTOR, 320

.balign 16
.globl tarwin_rv64_fp_save
.type tarwin_rv64_fp_save,@function
tarwin_rv64_fp_save:
    lpad 0
    andi t0, a0, 63
    bnez t0, 9f
    csrr t2, vlenb
    bne t2, a1, 9f                /* storage width evidence must match */
    beqz t2, 9f
    addi t0, t2, -1
    and t0, t0, t2
    bnez t0, 9f
    frcsr t0
    sd t0, TARWIN_RV64_FP_FCSR(a0)
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fsd f\n, 8*\n(a0)
.endr
    csrr t0, vtype
    sd t0, TARWIN_RV64_FP_VTYPE(a0)
    csrr t0, vl
    sd t0, TARWIN_RV64_FP_VL(a0)
    csrr t0, vstart
    sd t0, TARWIN_RV64_FP_VSTART(a0)
    /* As in the machine-context switch: whole-register vector moves honour
       vstart, so an interrupted nonzero index must be in storage and zero
       in the CSR before they move the complete registers. */
    csrw vstart, zero
    csrr t0, vcsr
    sd t0, TARWIN_RV64_FP_VCSR(a0)
    sd t2, TARWIN_RV64_FP_VLENB(a0)
    slli t2, t2, 3                  /* bytes in one eight-register group */
    addi t3, a0, TARWIN_RV64_FP_VECTOR
    vs8r.v v0, (t3)
    add t3, t3, t2
    vs8r.v v8, (t3)
    add t3, t3, t2
    vs8r.v v16, (t3)
    add t3, t3, t2
    vs8r.v v24, (t3)
    /* The copy is exact rather than destructive: once the whole-register
       stores no longer depend on a zero prestart, the interrupted element
       index captured above is live again.  Kernel floating-point brackets
       still replace it with their reset control state themselves. */
    ld t0, TARWIN_RV64_FP_VSTART(a0)
    csrw vstart, t0
    ret
9:  unimp

.balign 16
.globl tarwin_rv64_fp_restore
.type tarwin_rv64_fp_restore,@function
tarwin_rv64_fp_restore:
    lpad 0
    andi t0, a0, 63
    bnez t0, 9f
    csrr t2, vlenb
    bne t2, a1, 9f                /* storage width evidence must match */
    ld t3, TARWIN_RV64_FP_VLENB(a0)
    bne t2, t3, 9f                /* heterogeneous VLEN cannot receive state */
    /* Restore calls are exact even when entered outside their matching
       save: whole-register loads must not skip a prestart left live here. */
    csrw vstart, zero
    slli t2, t2, 3
    addi t3, a0, TARWIN_RV64_FP_VECTOR
    vl8re8.v v0, (t3)
    add t3, t3, t2
    vl8re8.v v8, (t3)
    add t3, t3, t2
    vl8re8.v v16, (t3)
    add t3, t3, t2
    vl8re8.v v24, (t3)
    ld t0, TARWIN_RV64_FP_VTYPE(a0)
    ld t1, TARWIN_RV64_FP_VL(a0)
    vsetvl x0, t1, t0              /* also resets vstart */
    ld t0, TARWIN_RV64_FP_VSTART(a0)
    csrw vstart, t0
    ld t0, TARWIN_RV64_FP_VCSR(a0)
    csrw vcsr, t0
    ld t0, TARWIN_RV64_FP_FCSR(a0)
    fscsr t0
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fld f\n, 8*\n(a0)
.endr
    ret
9:  unimp

/* void tarwin_rv64_fp_kernel_defaults(void): the control state kernel
 * floating-point code starts from inside a @KernelFloatingPoint bracket,
 * after the bracket has saved the interrupted state: fcsr zero (round to
 * nearest, no accrued exception), vcsr zero (round to nearest up, no
 * saturation) and vstart zero.  vl and vtype stay as they were: vector code
 * sets both before its first operation, and the bracket's end puts back the
 * ones it found.  No floating-point or vector register changes.
 */
.balign 16
.globl tarwin_rv64_fp_kernel_defaults
.type tarwin_rv64_fp_kernel_defaults,@function
tarwin_rv64_fp_kernel_defaults:
    lpad 0
    fscsr zero
    csrw vcsr, zero
    csrw vstart, zero
    ret

/* User-copy primitives. sstatus.SUM is set only around the single user access;
   fixup symbols are exact fault redirection targets supplied by composition. */
.globl tarwin_rv64_user_load8
.type tarwin_rv64_user_load8,@function
tarwin_rv64_user_load8:
    lpad 0
    li t2, 0x40000
    csrrs t0, sstatus, t2
.globl tarwin_rv64_user_load8_access
tarwin_rv64_user_load8_access:
    ld t1, 0(a0)
    li t2, 0x40000
    csrc sstatus, t2
    sd t1, 0(a1)
    li a0, 1
    ret
.globl tarwin_rv64_user_load8_fixup
tarwin_rv64_user_load8_fixup:
    li t2, 0x40000
    csrc sstatus, t2
    li a0, 0
    ret

.globl tarwin_rv64_user_store8
.type tarwin_rv64_user_store8,@function
tarwin_rv64_user_store8:
    lpad 0
    li t2, 0x40000
    csrrs t0, sstatus, t2
.globl tarwin_rv64_user_store8_access
tarwin_rv64_user_store8_access:
    sd a1, 0(a0)
    li t2, 0x40000
    csrc sstatus, t2
    li a0, 1
    ret
.globl tarwin_rv64_user_store8_fixup
tarwin_rv64_user_store8_fixup:
    li t2, 0x40000
    csrc sstatus, t2
    li a0, 0
    ret

/* Fault-recoverable byte copies through user permissions. a0 is the kernel
 * destination and a1 the user source for copyin; a0 is the user destination
 * and a1 the kernel source for copyout. a2 is the byte count. The caller has
 * already proven that the user span is inside the current process's valid user
 * range and that the kernel span is private kernel memory. These routines
 * enforce fail-closed zero/null/overflow shape and keep sstatus.SUM set only
 * for the copy body. A user fault redirects sepc to the function's fixup, which
 * clears SUM and returns zero. Kernel-side faults are not at an exported access
 * label and are deliberately not recoverable.
 *
 * When source and destination have the same low three address bits, the copy
 * first aligns both to eight bytes and then uses one user doubleword access per
 * eight bytes. Otherwise it remains byte granular: an unaligned rv64 load or
 * store may trap or be emulated, so relying on it would violate the port's
 * exact fault boundary (decision AR-031).
 */
.balign 16
.globl tarwin_rv64_copyin
tarwin_rv64_copyin:
    lpad 0
    beqz a2, 8f
    beqz a0, 9f
    beqz a1, 9f
    add t0, a0, a2
    bltu t0, a0, 9f
    add t0, a1, a2
    bltu t0, a1, 9f
    li t2, 0x40000
    csrs sstatus, t2
    xor t0, a0, a1
    andi t0, t0, 7
    bnez t0, 4f

1:  andi t0, a1, 7
    beqz t0, 2f
.globl tarwin_rv64_copyin_head_access
tarwin_rv64_copyin_head_access:
    lbu t1, 0(a1)
    sb t1, 0(a0)
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    bnez a2, 1b
    j 7f

2:  li t0, 8
    bltu a2, t0, 3f
.globl tarwin_rv64_copyin_chunk_access
tarwin_rv64_copyin_chunk_access:
    ld t1, 0(a1)
    sd t1, 0(a0)
    addi a0, a0, 8
    addi a1, a1, 8
    addi a2, a2, -8
    li t0, 8
    bgeu a2, t0, 2b

3:  beqz a2, 7f
.globl tarwin_rv64_copyin_tail_access
tarwin_rv64_copyin_tail_access:
    lbu t1, 0(a1)
    sb t1, 0(a0)
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    bnez a2, 3b
    j 7f

4:  /* The relative alignment differs; no number of common leading bytes can
     * align both sides, so every user access stays byte granular.
     */
.globl tarwin_rv64_copyin_byte_access
tarwin_rv64_copyin_byte_access:
    lbu t1, 0(a1)
    sb t1, 0(a0)
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    bnez a2, 4b

7:  li t2, 0x40000
    csrc sstatus, t2
8:  li a0, 1
    ret
9:  li a0, 0
    ret
.globl tarwin_rv64_copyin_fixup
tarwin_rv64_copyin_fixup:
    li t2, 0x40000
    csrc sstatus, t2
    li a0, 0
    ret

.balign 16
.globl tarwin_rv64_copyout
tarwin_rv64_copyout:
    lpad 0
    beqz a2, 8f
    beqz a0, 9f
    beqz a1, 9f
    add t0, a0, a2
    bltu t0, a0, 9f
    add t0, a1, a2
    bltu t0, a1, 9f
    li t2, 0x40000
    csrs sstatus, t2
    xor t0, a0, a1
    andi t0, t0, 7
    bnez t0, 4f

1:  andi t0, a0, 7
    beqz t0, 2f
    lbu t1, 0(a1)
.globl tarwin_rv64_copyout_head_access
tarwin_rv64_copyout_head_access:
    sb t1, 0(a0)
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    bnez a2, 1b
    j 7f

2:  li t0, 8
    bltu a2, t0, 3f
    ld t1, 0(a1)
.globl tarwin_rv64_copyout_chunk_access
tarwin_rv64_copyout_chunk_access:
    sd t1, 0(a0)
    addi a0, a0, 8
    addi a1, a1, 8
    addi a2, a2, -8
    li t0, 8
    bgeu a2, t0, 2b

3:  beqz a2, 7f
    lbu t1, 0(a1)
.globl tarwin_rv64_copyout_tail_access
tarwin_rv64_copyout_tail_access:
    sb t1, 0(a0)
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    bnez a2, 3b
    j 7f

4:  /* See copyin: byte granularity is the exact conservative form when the
     * two sides can never become doubleword-aligned together.
     */
    lbu t1, 0(a1)
.globl tarwin_rv64_copyout_byte_access
tarwin_rv64_copyout_byte_access:
    sb t1, 0(a0)
    addi a0, a0, 1
    addi a1, a1, 1
    addi a2, a2, -1
    bnez a2, 4b

7:  li t2, 0x40000
    csrc sstatus, t2
8:  li a0, 1
    ret
9:  li a0, 0
    ret
.globl tarwin_rv64_copyout_fixup
tarwin_rv64_copyout_fixup:
    li t2, 0x40000
    csrc sstatus, t2
    li a0, 0
    ret

/* Publish the exact link addresses expected by the exception dispatcher. a0
 * is caller-owned storage for fourteen UInt64 words in the order defined by
 * RvExpectedUserCopyFaults.
 */
.balign 16
.globl tarwin_rv64_populate_user_copy_faults
tarwin_rv64_populate_user_copy_faults:
    lpad 0
    la t0, tarwin_rv64_user_load8_access
    sd t0, 0(a0)
    la t0, tarwin_rv64_user_load8_fixup
    sd t0, 8(a0)
    la t0, tarwin_rv64_user_store8_access
    sd t0, 16(a0)
    la t0, tarwin_rv64_user_store8_fixup
    sd t0, 24(a0)
    la t0, tarwin_rv64_copyin_head_access
    sd t0, 32(a0)
    la t0, tarwin_rv64_copyin_chunk_access
    sd t0, 40(a0)
    la t0, tarwin_rv64_copyin_tail_access
    sd t0, 48(a0)
    la t0, tarwin_rv64_copyin_byte_access
    sd t0, 56(a0)
    la t0, tarwin_rv64_copyin_fixup
    sd t0, 64(a0)
    la t0, tarwin_rv64_copyout_head_access
    sd t0, 72(a0)
    la t0, tarwin_rv64_copyout_chunk_access
    sd t0, 80(a0)
    la t0, tarwin_rv64_copyout_tail_access
    sd t0, 88(a0)
    la t0, tarwin_rv64_copyout_byte_access
    sd t0, 96(a0)
    la t0, tarwin_rv64_copyout_fixup
    sd t0, 104(a0)
    ret

/* Translation and ordering primitives. */
/* The fences select "every address" and "every address space" by naming
   register x0, not by a register that holds zero: `sfence.vma a0, a1` with
   a0 = 0 fences only the page at address zero, and with any rs2 register
   it leaves global translations alone. Each routine therefore branches to
   the instruction form its operands mean.

   sfence_vma(va, asid, every_asid): va = 0 is every address; a nonzero
   every_asid ignores asid and also removes global translations. */
.globl tarwin_rv64_sfence_vma
tarwin_rv64_sfence_vma:
    bnez a2, 2f
    beqz a0, 1f
    sfence.vma a0, a1
    ret
1:  sfence.vma zero, a1
    ret
2:  beqz a0, 3f
    sfence.vma a0, zero
    ret
3:  sfence.vma zero, zero
    ret
/* sinval_vma(va, asid, every_asid): one leaf translation at a nonzero va.
   Svinval orders nothing by itself; SFENCE.W.INVAL before and
   SFENCE.INVAL.IR after are what make earlier stores visible to the
   invalidation and the invalidation visible to later instructions. */
.globl tarwin_rv64_sinval_vma
tarwin_rv64_sinval_vma:
    sfence.w.inval
    bnez a2, 1f
    sinval.vma a0, a1
    j 2f
1:  sinval.vma a0, zero
2:  sfence.inval.ir
    ret
/* The hypervisor fences select "every address" and "every context" by
   naming register x0, exactly as SFENCE.VMA does: a general register that
   holds zero still makes rs1 or rs2 nonzero in the instruction operand
   encoding, so it names page zero, ASID zero or VMID zero rather than the
   architectural wildcard. Each routine therefore selects among the four
   instruction forms before it executes.

   hfence_gvma(gpa >> 2, vmid): the first operand is already in the
   architecture's right-shifted guest-physical form. Zero means every guest
   physical address; zero VMID means every VM.
   hfence_vvma(va, asid): the first operand is the unshifted guest virtual
   address. Zero means every such address of the VMID installed in hgatp;
   zero ASID means every guest ASID. */
.globl tarwin_rv64_hfence_gvma
tarwin_rv64_hfence_gvma:
    beqz a0, 1f
    beqz a1, 2f
    hfence.gvma a0, a1
    ret
2:  hfence.gvma a0, zero
    ret
1:  beqz a1, 3f
    hfence.gvma zero, a1
    ret
3:  hfence.gvma zero, zero
    ret
.globl tarwin_rv64_hfence_vvma
tarwin_rv64_hfence_vvma:
    beqz a0, 1f
    beqz a1, 2f
    hfence.vvma a0, a1
    ret
2:  hfence.vvma a0, zero
    ret
1:  beqz a1, 3f
    hfence.vvma zero, a1
    ret
3:  hfence.vvma zero, zero
    ret
.globl tarwin_rv64_read_satp
tarwin_rv64_read_satp:
    csrr a0, satp
    ret

/* uint64_t tarwin_rv64_enter_translation(transition_satp, continuation,
 *                                         stack_top, argument)
 *
 * Move the boot hart from satp = 0 (section 6.6) to the kernel's own
 * tables. `transition_satp` names a root that maps this routine's pages at
 * the physical addresses they run at now and holds the kernel half, so the
 * instructions after the satp write are fetched at the same addresses
 * through the new root. The routine then moves to `stack_top` and jumps to
 * `continuation`, which begins with a landing pad, with `argument` in a0
 * and ra and fp zero: the continuation never returns.
 *
 * Nothing is changed and 0 is returned when interrupts are enabled, satp
 * is not zero, the mode is neither Sv48 nor Sv57, the continuation or the
 * stack is not in the upper half, the stack is not 16-byte aligned, or the
 * hart does not take the value (a mode it lacks leaves satp unchanged). It
 * does not return otherwise.
 */
.balign 16
.globl tarwin_rv64_enter_translation
.type tarwin_rv64_enter_translation,@function
tarwin_rv64_enter_translation:
    lpad 0
    csrr t0, sstatus
    andi t0, t0, 2                /* SIE */
    bnez t0, 9f
    csrr t0, satp
    bnez t0, 9f
    srli t0, a0, 60
    addi t0, t0, -9               /* 0 is Sv48, 1 is Sv57 */
    sltiu t0, t0, 2
    beqz t0, 9f
    bgez a1, 9f
    bgez a2, 9f
    andi t0, a2, 15
    bnez t0, 9f
    csrw satp, a0
    csrr t0, satp
    bne t0, a0, 8f
    sfence.vma zero, zero
    mv sp, a2
    mv a0, a3
    mv ra, zero
    mv fp, zero
    jr a1
8:  csrw satp, zero
9:  mv a0, zero
    ret
.globl tarwin_rv64_enter_translation_end
tarwin_rv64_enter_translation_end:
.size tarwin_rv64_enter_translation, . - tarwin_rv64_enter_translation

/* The addresses the routine occupies, as the hart executing this sees
   them: physical before translation is on. */
.globl tarwin_rv64_enter_translation_start_address
tarwin_rv64_enter_translation_start_address:
    lla a0, tarwin_rv64_enter_translation
    ret
.globl tarwin_rv64_enter_translation_end_address
tarwin_rv64_enter_translation_end_address:
    lla a0, tarwin_rv64_enter_translation_end
    ret

/* uint64_t tarwin_rv64_retire_transition_root(kernel_satp, transition_satp)
 *
 * Replace the transition root with the kernel root, which has no identity
 * mapping, and remove every cached translation. Returns 1 when done. 0,
 * with nothing changed, unless satp is `transition_satp`, the kernel value
 * differs from it and selects the same mode, and this code, the stack, the
 * return address and the trap vector are all in the upper half: nothing the
 * hart needs next may be reached through the identity mapping.
 */
.balign 16
.globl tarwin_rv64_retire_transition_root
.type tarwin_rv64_retire_transition_root,@function
tarwin_rv64_retire_transition_root:
    lpad 0
    csrr t0, satp
    bne t0, a1, 9f
    beq a0, a1, 9f
    xor t0, a0, a1
    srli t0, t0, 60
    bnez t0, 9f
    auipc t0, 0
    bgez t0, 9f
    bgez sp, 9f
    bgez ra, 9f
    csrr t0, stvec
    bgez t0, 9f
    csrw satp, a0
    sfence.vma zero, zero
    li a0, 1
    ret
9:  mv a0, zero
    ret
.size tarwin_rv64_retire_transition_root, . - tarwin_rv64_retire_transition_root
/* SATP replacement is exactly the CSR write. ASID-aware root switches must
   not pay a whole-context TLB flush: the memory composition performs
   SFENCE.VMA only when it reuses an ASID, changes translation mode, or
   otherwise lacks uniqueness evidence. */
.globl tarwin_rv64_write_satp
tarwin_rv64_write_satp:
    csrw satp, a0
    ret
.globl tarwin_rv64_write_stvec
tarwin_rv64_write_stvec:
    csrw stvec, a0
    ret
/* Kernel-mode per-CPU installation is one atomic architectural transition:
   tp carries the per-CPU base and sscratch is zero. Publishing a nonzero
   sscratch while kernel text can trap would make the next entry look like a
   user entry, so no standalone write-ssscratch primitive is exported. */
.globl tarwin_rv64_install_percpu_base
tarwin_rv64_install_percpu_base:
    mv tp, a0
    csrw sscratch, zero
    ret
.globl tarwin_rv64_read_tp
tarwin_rv64_read_tp:
    mv a0, tp
    ret
/* sstatus.SIE and sie.  The mask routine returns the SIE bit it found, which
   is all the restore routine sets again. */
.globl tarwin_rv64_mask_interrupts
tarwin_rv64_mask_interrupts:
    csrrci a0, sstatus, 2
    andi a0, a0, 2
    ret
.globl tarwin_rv64_restore_interrupts
tarwin_rv64_restore_interrupts:
    andi a0, a0, 2
    csrs sstatus, a0
    ret
.globl tarwin_rv64_read_sstatus
tarwin_rv64_read_sstatus:
    csrr a0, sstatus
    ret
.globl tarwin_rv64_set_sie
tarwin_rv64_set_sie:
    csrs sie, a0
    ret
.globl tarwin_rv64_clear_sie
tarwin_rv64_clear_sie:
    csrc sie, a0
    ret
.globl tarwin_rv64_read_sip
tarwin_rv64_read_sip:
    csrr a0, sip
    ret
.globl tarwin_rv64_clear_sip
tarwin_rv64_clear_sip:
    csrc sip, a0
    ret
/* Sscofpmf's supervisor overflow summary. The counter enables that make an
 * hpmcounter visible also make its scountovf bit visible; composition refuses
 * a firmware PMU that cannot produce the architected evidence. */
.globl tarwin_rv64_read_scountovf
tarwin_rv64_read_scountovf:
    csrr a0, scountovf
    ret
/* uint64_t tarwin_rv64_read_hpmcounter(uint64_t hpm): hpmcounter3...31.
   A CSR number is part of its instruction, so the read is a constant-entry
   jump table. Every entry is twelve bytes in norvc mode: LPAD, CSR read and
   return. LPAD is both the Zicfilp target marker and otherwise the harmless
   architectural auipc-x0 form. Inputs outside 3...31 return zero; the Swift
   port never makes one for an admitted meter. The computed target stays
   inside this function and is annotated for the stack-depth checker. */
.balign 4
.globl tarwin_rv64_read_hpmcounter
.type tarwin_rv64_read_hpmcounter, @function
tarwin_rv64_read_hpmcounter:
.option push
.option norvc
    li t0, 3
    sub t0, a0, t0
    li t1, 29
    bgeu t0, t1, 9f
    slli t1, t0, 3
    slli t0, t0, 2
    add t0, t0, t1
    la t2, 1f
    add t2, t2, t0
    jr t2
.balign 4
1:
.set number, 0xc03
.rept 29
    lpad 0
    csrr a0, number
    ret
.set number, number + 1
.endr
9:
    li a0, 0
    ret
.option pop
.size tarwin_rv64_read_hpmcounter, . - tarwin_rv64_read_hpmcounter
/* Clear the sie bits in a0 and return sie as it was, in one instruction, so
   an interrupt between a read and a clear cannot change what is restored. */
.globl tarwin_rv64_take_sie
tarwin_rv64_take_sie:
    csrrc a0, sie, a0
    ret
/* WFI resumes when an interrupt enabled in sie is pending, whatever
   sstatus.SIE says. */
.globl tarwin_rv64_wfi
tarwin_rv64_wfi:
    wfi
    ret
/* Zawrs wake-word primitives. The load forms the reservation with acquire
   ordering. Signal is one release/acquire atomic increment, so the store
   both publishes the generation and invalidates every reservation covering
   it. Wait repeats the load because a generation that already differs means
   no wait may begin; when it matches, the reservation closes the race with
   a signal sent before WRS executes. The architecture itself is permitted
   to end either wait early, so completion is only a prompt to inspect the
   generation and run conditions again. The encodings are written as words
   so assembling the primitive does not depend on the host assembler's
   Zawrs mnemonic support; the admission closure proves the hart implements
   the instructions. */
.globl tarwin_rv64_store_wait_load
tarwin_rv64_store_wait_load:
    lr.d.aq a0, (a0)
    ret
.globl tarwin_rv64_store_wait_signal
tarwin_rv64_store_wait_signal:
    li t0, 1
    amoadd.d.aqrl a0, t0, (a0)
    addi a0, a0, 1
    ret
.globl tarwin_rv64_store_wait
tarwin_rv64_store_wait:
    lr.d.aq t0, (a0)
    bne t0, a1, 1f
    beqz a2, 2f
    .word 0x00d00073              /* wrs.nto */
    j 3f
2:  .word 0x01d00073              /* wrs.sto */
3:  li a0, 2
    ret
1:  li a0, 1
    ret
.globl tarwin_rv64_pause
tarwin_rv64_pause:
    .word 0x0100000f              /* Zihintpause: pause */
    ret
/* Local written-instruction synchronization. The caller has already made
   the byte-range proof; FENCE.I is intentionally the whole hart operation
   the architecture defines rather than an invented cache-line operation. */
.globl tarwin_rv64_fence_i
tarwin_rv64_fence_i:
    fence.i
    ret
.globl tarwin_rv64_write_stimecmp
tarwin_rv64_write_stimecmp:
    csrw stimecmp, a0
    ret
/* Readback of the whole comparator. Sstc makes stimecmp exact read-write
   state on rv64, so composition can prove a deadline write instead of
   trusting firmware's extension evidence. */
.globl tarwin_rv64_read_stimecmp
tarwin_rv64_read_stimecmp:
    csrr a0, stimecmp
    ret
.globl tarwin_rv64_read_time
tarwin_rv64_read_time:
    csrr a0, time
    ret
/* scounteren access for the user counter grant of sections 10.4 and 17.1.
   The register is writable without a trap exactly because Sscounterenw is in
   the mandatory admission closure; the write itself carries no policy. */
.globl tarwin_rv64_read_scounteren
tarwin_rv64_read_scounteren:
    csrr a0, scounteren
    ret
.globl tarwin_rv64_write_scounteren
tarwin_rv64_write_scounteren:
    csrw scounteren, a0
    ret
/* senvcfg access for exact user pointer-mask publication. The portable
   wrapper preserves every unrelated field, performs one CSR write and relies
   on the architecture's immediate-effect rule rather than a translation
   fence. The register is present because Ssnpm is mandatory admission
   evidence; WARL acceptance is proven by the wrapper's readback. */
.globl tarwin_rv64_read_senvcfg
tarwin_rv64_read_senvcfg:
    csrr a0, senvcfg
    ret
.globl tarwin_rv64_write_senvcfg
tarwin_rv64_write_senvcfg:
    csrw senvcfg, a0
    ret
/* Byte length of one architectural vector register on this hart. The boot
   composition reads it on every hart and requires one uniform value before
   SMP publication; machine contexts carry the value as migration evidence. */
.globl tarwin_rv64_read_vlenb
tarwin_rv64_read_vlenb:
    csrr a0, vlenb
    ret

/* Zkr seed-CSR poll. The architecture requires a read-write access; CSRRS
   with rs1=x0 (the CSRR pseudo-instruction) is explicitly illegal because a
   poll also flushes the wipe-on-read entropy word. The raw architectural value
   is returned without retry or interpretation. Execute only after machine-wide
   Zkr evidence and the platform's supervisor-access delegation are proved. */
.globl tarwin_rv64_seed_csr
tarwin_rv64_seed_csr:
    csrrw a0, seed, zero
    ret

/* Zicfiss/Zicfilp primitives. They fault if the corresponding supervisor
   control is disabled; composition makes that a machine-feature failure. */
.globl tarwin_rv64_ssrdp
tarwin_rv64_ssrdp:
    ssrdp a0
    ret
.globl tarwin_rv64_write_ssp
tarwin_rv64_write_ssp:
    csrw ssp, a0
    ret
.globl tarwin_rv64_sspush
tarwin_rv64_sspush:
    mv t0, a0
    sspush t0
    ret
.globl tarwin_rv64_sspopchk
tarwin_rv64_sspopchk:
    mv t0, a0
    sspopchk t0
    ret
.globl tarwin_rv64_ssamoswapd
tarwin_rv64_ssamoswapd:
    mv t0, a0
    ssamoswap.d a0, a1, (t0)
    ret

/* supervisor_cfi_state() -> bit 0: landing pads are enforced in supervisor
   mode; bit 1: shadow stacks are; all ones: refused, interrupts are on.

   menvcfg is not readable here, so both answers are observed. Landing pads:
   an indirect jump through t1 to an instruction that is not a landing pad
   is a software-check exception (cause 18, stval 2) exactly when they are
   enforced; stvec points at this routine for those two instructions.
   Shadow stacks: senvcfg.SSE holds a one only when menvcfg.SSE is set.
   sstatus, stvec, sepc, scause, stval and senvcfg are left as found. */
.globl tarwin_rv64_supervisor_cfi_state
.type tarwin_rv64_supervisor_cfi_state,@function
tarwin_rv64_supervisor_cfi_state:
    lpad 0
    csrr t0, sstatus
    andi t1, t0, 2
    bnez t1, 9f
    csrr t3, stvec
    csrr t5, sepc
    csrr t6, scause
    csrr t2, stval
    la t1, 2f
    csrw stvec, t1
    li a0, 0
    la t1, 1f
    jr t1
.balign 4
1:  j 3f                           /* reached only when nothing is enforced */
.balign 4
2:  csrr t1, scause
    li t4, 18
    bne t1, t4, 3f
    csrr t1, stval
    li t4, 2
    bne t1, t4, 3f
    li a0, 1
3:  csrw stvec, t3
    csrw sepc, t5
    csrw scause, t6
    csrw stval, t2
    csrw sstatus, t0               /* also clears the expected-landing-pad state the trap saved */
    csrr t1, senvcfg
    li t4, 8
    csrs senvcfg, t4
    csrr t4, senvcfg
    csrw senvcfg, t1
    andi t4, t4, 8
    srli t4, t4, 2
    or a0, a0, t4
    ret
9:  li a0, -1
    ret
.size tarwin_rv64_supervisor_cfi_state, . - tarwin_rv64_supervisor_cfi_state


/* SBI 2.0 BASE/HSM and AIA IMSIC primitives. The caller never interprets a
   value when the SBI error word is nonzero. HSM state transitions are
   firmware-owned; these wrappers only issue exact ordered calls. */

/* Read mvendorid, marchid and mimpid through BASE extension function IDs
 * 4...6. a0 addresses three aligned qwords of caller-pinned memory in the
 * current supervisor translation context. The result is one only when every
 * SBI call succeeds; output is written only in that complete-success case.
 * A partial machine identity must never be interpreted as a CPU table key.
 * BASE calls follow the ordinary SBI calling convention, so live output
 * values are carried in callee-saved registers across the three ECALLs.
 */
.globl tarwin_sbi_model_identity
tarwin_sbi_model_identity:
    beqz a0, 1f
    andi t0, a0, 7
    bnez t0, 1f
    addi sp, sp, -48
    sd s0, 0(sp)
    sd s1, 8(sp)
    sd s2, 16(sp)
    sd s3, 24(sp)
    mv s0, a0
    li a7, 16
    li a6, 4
    ecall
    bnez a0, 2f
    mv s1, a1
    li a7, 16
    li a6, 5
    ecall
    bnez a0, 2f
    mv s2, a1
    li a7, 16
    li a6, 6
    ecall
    bnez a0, 2f
    mv s3, a1
    sd s1, 0(s0)
    sd s2, 8(s0)
    sd s3, 16(s0)
    li a0, 1
    j 3f
2:  li a0, 0
3:  ld s0, 0(sp)
    ld s1, 8(sp)
    ld s2, 16(sp)
    ld s3, 24(sp)
    addi sp, sp, 48
    ret
1:  li a0, 0
    ret

/* Read the SBI specification version through BASE function 0. The value
 * half of the SBI result is returned on complete success; zero denotes a
 * transport failure or a pre-2.0 firmware version, both outside Tarwin's
 * admission closure. */
.globl tarwin_sbi_spec_version
tarwin_sbi_spec_version:
    li a7, 16
    li a6, 0
    ecall
    bnez a0, 1f
    mv a0, a1
    ret
1:  li a0, 0
    ret

/* RFENCE extension presence through BASE probe_extension. The result is one
 * only when the probe succeeds and firmware reports the extension nonzero. */
.globl tarwin_sbi_rfence_present
tarwin_sbi_rfence_present:
    li a0, 0x52464e43             /* RFNC */
    li a7, 16                     /* SBI base */
    li a6, 3                      /* probe_extension */
    ecall
    seqz a0, a0
    snez a1, a1
    and a0, a0, a1
    ret

/* sbi_remote_fence_i(hart_mask, hart_mask_base): the exact RFENCE FID 0
 * transition, with the caller's hart-list words already in a0 and a1. The
 * SBI error word is returned unchanged; success means firmware sent the
 * instruction-fence request to every targeted hart. */
.globl tarwin_sbi_remote_fence_i
tarwin_sbi_remote_fence_i:
    li a7, 0x52464e43             /* RFNC */
    li a6, 0                      /* sbi_remote_fence_i */
    ecall
    ret

/* SBI PMU wrappers for the hard-lockup counter. Functions whose value half
 * matters return that value on complete success and a fixed failure value
 * otherwise; start and stop return the SBI error word unchanged. The value
 * failures are unambiguous here: counter_info zero names no counter CSR, and
 * no hart has logical counter index or counter count -1. */
.globl tarwin_sbi_pmu_present
tarwin_sbi_pmu_present:
    li a0, 0x504d55              /* PMU */
    li a7, 16                    /* SBI base */
    li a6, 3                     /* probe_extension */
    ecall
    seqz a0, a0
    snez a1, a1
    and a0, a0, a1
    ret

.globl tarwin_sbi_pmu_num_counters
tarwin_sbi_pmu_num_counters:
    li a7, 0x504d55
    li a6, 0
    ecall
    bnez a0, 1f
    mv a0, a1
    ret
1:  li a0, -1
    ret

.globl tarwin_sbi_pmu_counter_info
tarwin_sbi_pmu_counter_info:
    li a7, 0x504d55
    li a6, 1
    ecall
    bnez a0, 1f
    mv a0, a1
    ret
1:  li a0, 0
    ret

.globl tarwin_sbi_pmu_config_matching
tarwin_sbi_pmu_config_matching:
    li a7, 0x504d55
    li a6, 2
    ecall
    bnez a0, 1f
    mv a0, a1
    ret
1:  li a0, -1
    ret

.globl tarwin_sbi_pmu_counter_start
tarwin_sbi_pmu_counter_start:
    li a7, 0x504d55
    li a6, 3
    ecall
    ret

.globl tarwin_sbi_pmu_counter_stop
tarwin_sbi_pmu_counter_stop:
    li a7, 0x504d55
    li a6, 4
    ecall
    ret

.globl tarwin_sbi_hsm_present
tarwin_sbi_hsm_present:
    li a0, 0x48534d
    li a7, 16
    li a6, 3
    ecall
    seqz a0, a0
    snez a1, a1
    and a0, a0, a1
    ret
.globl tarwin_sbi_hsm_status
tarwin_sbi_hsm_status:
    li a7, 0x48534d
    li a6, 2
    ecall
    bnez a0, 1f
    mv a0, a1
    ret
1:  li a0, -1
    ret
.globl tarwin_sbi_hsm_start
tarwin_sbi_hsm_start:
    fence rw, rw
    li a7, 0x48534d
    li a6, 0
    ecall
    ret
.globl tarwin_sbi_hsm_stop
tarwin_sbi_hsm_stop:
    fence rw, rw
    li a7, 0x48534d
    li a6, 1
    ecall
    ret

/* SBI 2.0 SRST, the machine's terminal shutdown/reset transition. The
 * probe is BASE probe_extension for the ASCII extension word SRST. The
 * reset call itself is intentionally a thin exact ECALL: a successful
 * shutdown or reboot does not return to this kernel instance, while a
 * failure returns the SBI error word unchanged for the power machine's
 * recovery path. The fence makes the caller's device-quiescing stores
 * visible to firmware before the request; dependency ordering and hart
 * stopping are power-composition work. */
.globl tarwin_sbi_srst_present
tarwin_sbi_srst_present:
    li a0, 0x53525354             /* SRST */
    li a7, 16                     /* SBI base */
    li a6, 3                      /* probe_extension */
    ecall
    seqz a0, a0
    snez a1, a1
    and a0, a0, a1
    ret

.globl tarwin_sbi_system_reset
tarwin_sbi_system_reset:
    fence rw, rw
    li a7, 0x53525354             /* SRST */
    li a6, 0                      /* sbi_system_reset */
    ecall
    ret


/* Generic SBI probe and exact six-argument call primitives used by optional
 * extensions whose operation matrix is validated in Swift. probe_extension
 * returns one only when firmware reports success and nonzero availability.
 * tarwin_sbi_call6 consumes a ten-word caller-owned record: extension,
 * packed function, a0...a5 inputs, then error/value outputs. s0 is saved
 * because the SBI ECALL follows the platform calling convention and only
 * a0/a1 are architecturally defined result registers. */
.globl tarwin_sbi_probe_extension
tarwin_sbi_probe_extension:
    mv t0, a0
    li a7, 16                     /* SBI base */
    li a6, 3                      /* probe_extension */
    mv a0, t0
    ecall
    seqz a0, a0
    snez a1, a1
    and a0, a0, a1
    ret

.globl tarwin_sbi_call6
tarwin_sbi_call6:
    addi sp, sp, -16
    sd s0, 0(sp)
    mv s0, a0
    ld a7, 0(s0)
    ld a6, 8(s0)
    ld a0, 16(s0)
    ld a1, 24(s0)
    ld a2, 32(s0)
    ld a3, 40(s0)
    ld a4, 48(s0)
    ld a5, 56(s0)
    ecall
    sd a0, 64(s0)
    sd a1, 72(s0)
    li a0, 1
    ld s0, 0(sp)
    addi sp, sp, 16
    ret

/* Firmware idle states (Tarwin sections 12.7 and 26.1; decision AR-061).
 *
 * SBI HSM hart_suspend puts the calling hart in a state the platform
 * defines. A retentive state keeps the hart's registers and the call
 * returns on a wake event. A non-retentive state does not: firmware starts
 * the hart again at a physical address in S-mode with satp = 0, interrupts
 * off, a1 the opaque word and everything else undefined, as hart_start
 * does. tarwin_rv64_hart_suspend keeps what the kernel needs back in a
 * per-hart block and returns to its caller either way.
 *
 * The block (RvSuspendContextLayout). The first seven words are the
 * caller's; the rest belong to the routine while the block is in use. */
.equ TARWIN_RV64_SUSPEND_STATE, 0          /* zero idle, the mark while armed */
.equ TARWIN_RV64_SUSPEND_RESULT, 8         /* firmware's a0 when the call returned */
.equ TARWIN_RV64_SUSPEND_ENTRY, 16         /* physical tarwin_rv64_suspend_resume_entry */
.equ TARWIN_RV64_SUSPEND_PHYSICAL, 24      /* physical address of the block */
.equ TARWIN_RV64_SUSPEND_TRANSITION, 32    /* satp of the transition root */
.equ TARWIN_RV64_SUSPEND_BANKS, 40         /* 1 stimecmp, 2 hypervisor, 4 interrupt file */
.equ TARWIN_RV64_SUSPEND_ENABLE_WORDS, 48  /* eie registers of the interrupt file */
.equ TARWIN_RV64_SUSPEND_VIRTUAL, 56
.equ TARWIN_RV64_SUSPEND_CONTINUATION, 64
.equ TARWIN_RV64_SUSPEND_S0, 72            /* s0...s11 */
.equ TARWIN_RV64_SUSPEND_RA, 168
.equ TARWIN_RV64_SUSPEND_SP, 176
.equ TARWIN_RV64_SUSPEND_GP, 184
.equ TARWIN_RV64_SUSPEND_TP, 192
.equ TARWIN_RV64_SUSPEND_SATP, 200
.equ TARWIN_RV64_SUSPEND_STVEC, 208
.equ TARWIN_RV64_SUSPEND_SSCRATCH, 216
.equ TARWIN_RV64_SUSPEND_SIE, 224
.equ TARWIN_RV64_SUSPEND_SSTATUS, 232
.equ TARWIN_RV64_SUSPEND_SENVCFG, 240
.equ TARWIN_RV64_SUSPEND_SCOUNTEREN, 248
.equ TARWIN_RV64_SUSPEND_STIMECMP, 256
.equ TARWIN_RV64_SUSPEND_SSP, 264
.equ TARWIN_RV64_SUSPEND_HSTATUS, 272
.equ TARWIN_RV64_SUSPEND_HEDELEG, 280
.equ TARWIN_RV64_SUSPEND_HIDELEG, 288
.equ TARWIN_RV64_SUSPEND_HIE, 296
.equ TARWIN_RV64_SUSPEND_HCOUNTEREN, 304
.equ TARWIN_RV64_SUSPEND_HENVCFG, 312
.equ TARWIN_RV64_SUSPEND_HGEIE, 320
.equ TARWIN_RV64_SUSPEND_EIDELIVERY, 328
.equ TARWIN_RV64_SUSPEND_EITHRESHOLD, 336
.equ TARWIN_RV64_SUSPEND_EIE, 344          /* up to 32 registers, ending at 600 */
.equ TARWIN_RV64_SUSPEND_HSTATEEN0, 600
.equ TARWIN_RV64_SUSPEND_HSTATEEN1, 608
.equ TARWIN_RV64_SUSPEND_HSTATEEN2, 616
.equ TARWIN_RV64_SUSPEND_HSTATEEN3, 624
.equ TARWIN_RV64_SUSPEND_SIZE, 640
.equ TARWIN_RV64_SUSPEND_ARMED, 0x5441525749444c45

/* uint64_t tarwin_rv64_hart_suspend(suspend_type, block)
 *
 * Returns 1 when firmware returned from the call, with its error word in
 * the block's result: the hart idled in a retentive state and woke, or
 * firmware refused or abandoned the request. Returns 2 when firmware
 * restarted the hart at the resume entry and the registers came back from
 * the block. Returns 0, having called nothing and changed nothing, unless
 * supervisor interrupts are off, translation is on (Sv48 or Sv57), this
 * code, the return address, the stack, the trap vector and the block are in
 * the upper half, the stack and the block are aligned, the block is not
 * armed and, for a non-retentive type (bit 31), the block's caller words
 * are well formed and its transition root is of the live mode.
 *
 * A retentive type stores nothing but the result. A non-retentive one keeps
 * s0...s11, ra, sp, gp, tp, satp, stvec, sscratch, sie, sstatus, senvcfg,
 * scounteren, ssp when shadow stacks are in force, and the banks the block
 * names: stimecmp; hstatus, hedeleg, hideleg, hie, hcounteren, henvcfg,
 * hgeie and hstateen0...3; eidelivery, eithreshold and the eie registers of the hart's
 * supervisor interrupt file. The return address also goes on the shadow
 * stack and is checked against the block's when the hart wakes, so a
 * rewritten block cannot choose where the wake returns. */
.balign 16
.globl tarwin_rv64_hart_suspend
.type tarwin_rv64_hart_suspend,@function
tarwin_rv64_hart_suspend:
    lpad 0
    csrr t0, sstatus
    andi t0, t0, 2
    bnez t0, 9f
    csrr t3, satp
    srli t0, t3, 60
    addi t0, t0, -9               /* 0 is Sv48, 1 is Sv57 */
    sltiu t0, t0, 2
    beqz t0, 9f
    auipc t0, 0
    bgez t0, 9f
    bgez ra, 9f
    bgez sp, 9f
    andi t0, sp, 15
    bnez t0, 9f
    csrr t0, stvec
    bgez t0, 9f
    bgez a1, 9f
    andi t0, a1, 63
    bnez t0, 9f
    srli t0, a0, 32
    bnez t0, 9f
    ld t0, TARWIN_RV64_SUSPEND_STATE(a1)
    bnez t0, 9f
    mv a5, a1
    srli t0, a0, 31
    bnez t0, 2f
    /* Retentive: every register but a0 and a1 survives the call. */
    li a7, 0x48534d
    li a6, 3
    li a1, 0
    li a2, 0
    ecall
    sd a0, TARWIN_RV64_SUSPEND_RESULT(a5)
    li a0, 1
    ret

2:  ld t0, TARWIN_RV64_SUSPEND_PHYSICAL(a5)
    blez t0, 9f
    andi t1, t0, 63
    bnez t1, 9f
    ld t0, TARWIN_RV64_SUSPEND_ENTRY(a5)
    blez t0, 9f
    andi t1, t0, 3
    bnez t1, 9f
    ld t0, TARWIN_RV64_SUSPEND_TRANSITION(a5)
    xor t1, t0, t3
    srli t1, t1, 60
    bnez t1, 9f                   /* the mode translation is on in */
    slli t1, t0, 20
    beqz t1, 9f                   /* a null root */
    ld t3, TARWIN_RV64_SUSPEND_BANKS(a5)
    srli t0, t3, 3
    bnez t0, 9f
    ld t1, TARWIN_RV64_SUSPEND_ENABLE_WORDS(a5)
    li t0, 32
    bgtu t1, t0, 9f

.irp n,0,1,2,3,4,5,6,7,8,9,10,11
    sd s\n, TARWIN_RV64_SUSPEND_S0 + 8*\n(a5)
.endr
    sd ra, TARWIN_RV64_SUSPEND_RA(a5)
    sd sp, TARWIN_RV64_SUSPEND_SP(a5)
    sd gp, TARWIN_RV64_SUSPEND_GP(a5)
    sd tp, TARWIN_RV64_SUSPEND_TP(a5)
    sd a5, TARWIN_RV64_SUSPEND_VIRTUAL(a5)
    lla t0, tarwin_rv64_suspend_resume_upper
    sd t0, TARWIN_RV64_SUSPEND_CONTINUATION(a5)
    csrr t0, satp
    sd t0, TARWIN_RV64_SUSPEND_SATP(a5)
    csrr t0, stvec
    sd t0, TARWIN_RV64_SUSPEND_STVEC(a5)
    csrr t0, sscratch
    sd t0, TARWIN_RV64_SUSPEND_SSCRATCH(a5)
    csrr t0, sie
    sd t0, TARWIN_RV64_SUSPEND_SIE(a5)
    csrr t0, sstatus
    sd t0, TARWIN_RV64_SUSPEND_SSTATUS(a5)
    csrr t0, senvcfg
    sd t0, TARWIN_RV64_SUSPEND_SENVCFG(a5)
    csrr t0, scounteren
    sd t0, TARWIN_RV64_SUSPEND_SCOUNTEREN(a5)
    andi t0, t3, 1
    beqz t0, 3f
    csrr t0, stimecmp
    sd t0, TARWIN_RV64_SUSPEND_STIMECMP(a5)
3:  andi t0, t3, 2
    beqz t0, 4f
    csrr t0, hstatus
    sd t0, TARWIN_RV64_SUSPEND_HSTATUS(a5)
    csrr t0, hedeleg
    sd t0, TARWIN_RV64_SUSPEND_HEDELEG(a5)
    csrr t0, hideleg
    sd t0, TARWIN_RV64_SUSPEND_HIDELEG(a5)
    csrr t0, hie
    sd t0, TARWIN_RV64_SUSPEND_HIE(a5)
    csrr t0, hcounteren
    sd t0, TARWIN_RV64_SUSPEND_HCOUNTEREN(a5)
    csrr t0, henvcfg
    sd t0, TARWIN_RV64_SUSPEND_HENVCFG(a5)
    csrr t0, hgeie
    sd t0, TARWIN_RV64_SUSPEND_HGEIE(a5)
    csrr t0, 0x60c
    sd t0, TARWIN_RV64_SUSPEND_HSTATEEN0(a5)
    csrr t0, 0x60d
    sd t0, TARWIN_RV64_SUSPEND_HSTATEEN1(a5)
    csrr t0, 0x60e
    sd t0, TARWIN_RV64_SUSPEND_HSTATEEN2(a5)
    csrr t0, 0x60f
    sd t0, TARWIN_RV64_SUSPEND_HSTATEEN3(a5)
4:  andi t0, t3, 4
    beqz t0, 6f
    /* The interrupt file through siselect/sireg; interrupts are off, so
       nothing else borrows the window. The select is put back. */
    li t0, 0x70
    csrrw t5, 0x150, t0
    csrr t0, 0x151
    sd t0, TARWIN_RV64_SUSPEND_EIDELIVERY(a5)
    li t0, 0x72
    csrw 0x150, t0
    csrr t0, 0x151
    sd t0, TARWIN_RV64_SUSPEND_EITHRESHOLD(a5)
    addi t2, a5, TARWIN_RV64_SUSPEND_EIE
    li t4, 0xc0
5:  beqz t1, 5f
    csrw 0x150, t4
    csrr t0, 0x151
    sd t0, 0(t2)
    addi t2, t2, 8
    addi t4, t4, 2                /* rv64 has the even-numbered registers */
    addi t1, t1, -1
    j 5b
5:  csrw 0x150, t5
6:  csrr t0, senvcfg
    andi t0, t0, 8
    beqz t0, 7f
    sspush ra
    csrr t0, ssp
    sd t0, TARWIN_RV64_SUSPEND_SSP(a5)
7:  li t0, TARWIN_RV64_SUSPEND_ARMED
    sd t0, TARWIN_RV64_SUSPEND_STATE(a5)
    fence rw, rw
    ld a1, TARWIN_RV64_SUSPEND_ENTRY(a5)
    ld a2, TARWIN_RV64_SUSPEND_PHYSICAL(a5)
    li a7, 0x48534d
    li a6, 3
    ecall
    /* Firmware returned: it refused, or a wake event arrived before it
       removed power. Nothing was lost. */
    sd a0, TARWIN_RV64_SUSPEND_RESULT(a5)
    sd zero, TARWIN_RV64_SUSPEND_STATE(a5)
    csrr t0, senvcfg
    andi t0, t0, 8
    beqz t0, 8f
    sspopchk ra
8:  li a0, 1
    ret
9:  li a0, 0
    ret
.size tarwin_rv64_hart_suspend, . - tarwin_rv64_hart_suspend

/* Where firmware restarts a hart that was in a non-retentive state: S-mode,
 * satp = 0, interrupts off, a1 the physical address of the hart's suspend
 * block. The security state comes first, as at every hart entry. Only a
 * block tarwin_rv64_hart_suspend armed, at the address it names for itself,
 * is accepted; anything else parks the hart. The hart goes back to the
 * upper half through tarwin_rv64_enter_translation on the transition root
 * (decision AR-051), on the stack it suspended on. */
.balign 16
.globl tarwin_rv64_suspend_resume_entry
.type tarwin_rv64_suspend_resume_entry,@function
tarwin_rv64_suspend_resume_entry:
    lpad 0
    csrci sstatus, 2
    csrw sie, zero
    li t0, 0x6600
    csrs sstatus, t0
    li t0, 0x40000
    csrc sstatus, t0
    TARWIN_RV64_DISABLE_USER_POINTER_MASKING
    TARWIN_RV64_INITIALIZE_USER_STATE_ENABLES
    TARWIN_RV64_ENABLE_SUPERVISOR_CFI
    TARWIN_RV64_REQUIRE_SUPERVISOR_CFI
    csrr t0, satp
    bnez t0, tarwin_rv64_bad_boot
    beqz a1, tarwin_rv64_bad_boot
    andi t0, a1, 63
    bnez t0, tarwin_rv64_bad_boot
    ld t0, TARWIN_RV64_SUSPEND_STATE(a1)
    li t1, TARWIN_RV64_SUSPEND_ARMED
    bne t0, t1, tarwin_rv64_bad_boot
    ld t0, TARWIN_RV64_SUSPEND_PHYSICAL(a1)
    bne t0, a1, tarwin_rv64_bad_boot
    mv t1, a1
    ld a0, TARWIN_RV64_SUSPEND_TRANSITION(t1)
    ld a1, TARWIN_RV64_SUSPEND_CONTINUATION(t1)
    ld a2, TARWIN_RV64_SUSPEND_SP(t1)
    ld a3, TARWIN_RV64_SUSPEND_VIRTUAL(t1)
    /* The trampoline returns only when it refuses. */
    lla ra, tarwin_rv64_bad_boot
    j tarwin_rv64_enter_translation
.size tarwin_rv64_suspend_resume_entry, . - tarwin_rv64_suspend_resume_entry

/* The addresses of the resume entry, as the hart executing this sees it:
   physical before translation is on. */
.globl tarwin_rv64_suspend_resume_entry_address
tarwin_rv64_suspend_resume_entry_address:
    lla a0, tarwin_rv64_suspend_resume_entry
    ret

/* The upper-half continuation of the resume entry: a0 is the block, sp the
   suspended stack, satp the transition root. The trap vector and the
   kernel's own root come first; sie comes last, so nothing can be taken
   against a half-restored hart even by a wait. */
.balign 16
.type tarwin_rv64_suspend_resume_upper,@function
tarwin_rv64_suspend_resume_upper:
    lpad 0
    mv a5, a0
    ld t0, TARWIN_RV64_SUSPEND_STATE(a5)
    li t1, TARWIN_RV64_SUSPEND_ARMED
    bne t0, t1, tarwin_rv64_bad_boot
    ld t0, TARWIN_RV64_SUSPEND_STVEC(a5)
    csrw stvec, t0
    ld t0, TARWIN_RV64_SUSPEND_SATP(a5)
    csrw satp, t0
    sfence.vma zero, zero
    ld sp, TARWIN_RV64_SUSPEND_SP(a5)
    ld gp, TARWIN_RV64_SUSPEND_GP(a5)
    ld tp, TARWIN_RV64_SUSPEND_TP(a5)
    ld t0, TARWIN_RV64_SUSPEND_SSCRATCH(a5)
    csrw sscratch, t0
    ld t0, TARWIN_RV64_SUSPEND_SENVCFG(a5)
    csrw senvcfg, t0
    /* Control-flow integrity the hart suspended with is in force again, or
       the hart does not run: firmware that no longer grants it would leave
       the return below unchecked. */
    csrr t1, senvcfg
    xor t1, t1, t0
    andi t1, t1, 0xc
    bnez t1, tarwin_rv64_bad_boot
    ld t0, TARWIN_RV64_SUSPEND_SCOUNTEREN(a5)
    csrw scounteren, t0
    ld t0, TARWIN_RV64_SUSPEND_SSTATUS(a5)
    csrw sstatus, t0              /* SIE was clear when it was read */
    ld t3, TARWIN_RV64_SUSPEND_BANKS(a5)
    andi t0, t3, 1
    beqz t0, 3f
    ld t0, TARWIN_RV64_SUSPEND_STIMECMP(a5)
    csrw stimecmp, t0
3:  andi t0, t3, 2
    beqz t0, 4f
    ld t0, TARWIN_RV64_SUSPEND_HSTATUS(a5)
    csrw hstatus, t0
    ld t0, TARWIN_RV64_SUSPEND_HEDELEG(a5)
    csrw hedeleg, t0
    ld t0, TARWIN_RV64_SUSPEND_HIDELEG(a5)
    csrw hideleg, t0
    ld t0, TARWIN_RV64_SUSPEND_HIE(a5)
    csrw hie, t0
    ld t0, TARWIN_RV64_SUSPEND_HCOUNTEREN(a5)
    csrw hcounteren, t0
    ld t0, TARWIN_RV64_SUSPEND_HENVCFG(a5)
    csrw henvcfg, t0
    ld t0, TARWIN_RV64_SUSPEND_HGEIE(a5)
    csrw hgeie, t0
    ld t0, TARWIN_RV64_SUSPEND_HSTATEEN0(a5)
    csrw 0x60c, t0
    ld t0, TARWIN_RV64_SUSPEND_HSTATEEN1(a5)
    csrw 0x60d, t0
    ld t0, TARWIN_RV64_SUSPEND_HSTATEEN2(a5)
    csrw 0x60e, t0
    ld t0, TARWIN_RV64_SUSPEND_HSTATEEN3(a5)
    csrw 0x60f, t0
4:  andi t0, t3, 4
    beqz t0, 6f
    /* Enables and threshold before delivery, so the file never delivers an
       identity the kernel had masked. */
    li t0, 0x72
    csrrw t5, 0x150, t0
    ld t0, TARWIN_RV64_SUSPEND_EITHRESHOLD(a5)
    csrw 0x151, t0
    ld t1, TARWIN_RV64_SUSPEND_ENABLE_WORDS(a5)
    addi t2, a5, TARWIN_RV64_SUSPEND_EIE
    li t4, 0xc0
5:  beqz t1, 5f
    csrw 0x150, t4
    ld t0, 0(t2)
    csrw 0x151, t0
    addi t2, t2, 8
    addi t4, t4, 2
    addi t1, t1, -1
    j 5b
5:  li t0, 0x70
    csrw 0x150, t0
    ld t0, TARWIN_RV64_SUSPEND_EIDELIVERY(a5)
    csrw 0x151, t0
    csrw 0x150, zero
6:
.irp n,0,1,2,3,4,5,6,7,8,9,10,11
    ld s\n, TARWIN_RV64_SUSPEND_S0 + 8*\n(a5)
.endr
    ld ra, TARWIN_RV64_SUSPEND_RA(a5)
    sd zero, TARWIN_RV64_SUSPEND_STATE(a5)
    csrr t0, senvcfg
    andi t0, t0, 8
    beqz t0, 7f
    ld t0, TARWIN_RV64_SUSPEND_SSP(a5)
    csrw ssp, t0
    /* A return address that is not the one the hart suspended with is a
       software-check exception here, before anything returns through it. */
    sspopchk ra
7:  ld t0, TARWIN_RV64_SUSPEND_SIE(a5)
    csrw sie, t0
    li a0, 2
    ret
.size tarwin_rv64_suspend_resume_upper, . - tarwin_rv64_suspend_resume_upper

.globl tarwin_imsic_read
tarwin_imsic_read:
    /* siselect/sireg are a two-register indirect window.  Mask SIE while the
       window is borrowed so an interrupt handler cannot observe or mutate a
       half-restored select; restore the caller's original SIE state, never
       enable interrupts unconditionally. */
    csrrci t1, sstatus, 2
    andi t1, t1, 2               /* preserve exactly the caller's SIE state */
    csrrw t0, 0x150, a0
    csrr a0, 0x151
    csrw 0x150, t0
    csrs sstatus, t1
    ret
.globl tarwin_imsic_write
tarwin_imsic_write:
    csrrci t1, sstatus, 2
    andi t1, t1, 2               /* preserve exactly the caller's SIE state */
    csrrw t0, 0x150, a0
    csrw 0x151, a1
    csrw 0x150, t0
    csrs sstatus, t1
    ret
/* Claim the highest-priority pending and enabled external interrupt of this
   hart's supervisor interrupt file that the threshold lets through: writing
   stopei clears the pending bit of the identity the same instruction reads.
   Zero when there is none. */
.globl tarwin_imsic_claim
tarwin_imsic_claim:
    csrrw a0, 0x15c, zero
    ret

/* Ssqosid srmcfg (CSR 0x181). Numeric CSR operands keep this primitive
   independent of assembler extension-version spelling; composition calls it
   only after machine-wide Ssqosid and mstateen0.SRMCFG delegation evidence. */
.globl tarwin_rv64_read_srmcfg
tarwin_rv64_read_srmcfg:
    lpad 0
    csrr a0, 0x181
    ret
.globl tarwin_rv64_write_srmcfg
tarwin_rv64_write_srmcfg:
    lpad 0
    csrw 0x181, a0
    ret

/* MMIO scalar accesses carry the minimum architectural cross-domain fences:
   an input access is ordered before dependent/following device input and
   ordinary-memory reads, while prior ordinary-memory writes are ordered before
   an output access. Device-memory attributes order accesses inside one device's
   I/O domain; these directional fences are what connect that domain to normal
   memory without paying a full-machine fence on every register access. */
.globl tarwin_rv64_mmio_load8
tarwin_rv64_mmio_load8:
    lbu a0, 0(a0)
    fence i, ir
    ret
.globl tarwin_rv64_mmio_load16
tarwin_rv64_mmio_load16:
    lhu a0, 0(a0)
    fence i, ir
    ret
.globl tarwin_rv64_mmio_load32
tarwin_rv64_mmio_load32:
    lwu a0, 0(a0)
    fence i, ir
    ret
.globl tarwin_rv64_mmio_load64
tarwin_rv64_mmio_load64:
    ld a0, 0(a0)
    fence i, ir
    ret
.globl tarwin_rv64_mmio_store8
tarwin_rv64_mmio_store8:
    fence w, o
    sb a1, 0(a0)
    ret
.globl tarwin_rv64_mmio_store16
tarwin_rv64_mmio_store16:
    fence w, o
    sh a1, 0(a0)
    ret
.globl tarwin_rv64_mmio_store32
tarwin_rv64_mmio_store32:
    fence w, o
    sw a1, 0(a0)
    ret
.globl tarwin_rv64_mmio_store64
tarwin_rv64_mmio_store64:
    fence w, o
    sd a1, 0(a0)
    ret
.globl tarwin_rv64_mmio_order
tarwin_rv64_mmio_order:
    fence iorw, iorw
    ret

/* Zicbom cache-block span primitives. a0 is the aligned base address of the
 * first block and a1 the nonzero block count; the validated Swift boundary
 * makes both proofs before the call. rv64.base also requires Zic64b, so every
 * step is exactly 64 bytes. A full memory/I/O fence precedes publication or
 * device-completion evidence and follows the last operation, making ordering
 * architectural rather than a pipeline coincidence. The operation encodings
 * are explicit because the baseline cross assembler need not know Zicbom;
 * each is funct3=2, rd=x0, opcode 0x0f and rs1=a0.
 */
.globl tarwin_rv64_cbo_clean_blocks
tarwin_rv64_cbo_clean_blocks:
    fence iorw, iorw
    beqz a1, 2f
1:  .word 0x0015200f              /* cbo.clean (a0) */
    addi a0, a0, 64
    addi a1, a1, -1
    bnez a1, 1b
2:  fence iorw, iorw
    ret
.globl tarwin_rv64_cbo_flush_blocks
tarwin_rv64_cbo_flush_blocks:
    fence iorw, iorw
    beqz a1, 2f
1:  .word 0x0025200f              /* cbo.flush (a0) */
    addi a0, a0, 64
    addi a1, a1, -1
    bnez a1, 1b
2:  fence iorw, iorw
    ret
.globl tarwin_rv64_cbo_inval_blocks
tarwin_rv64_cbo_inval_blocks:
    fence iorw, iorw
    beqz a1, 2f
1:  .word 0x0005200f              /* cbo.inval (a0) */
    addi a0, a0, 64
    addi a1, a1, -1
    bnez a1, 1b
2:  fence iorw, iorw
    ret

/* Zicboz cache-block zeroing. The shape is deliberately the same validated
 * whole-block span loop as Zicbom maintenance above: rs1=a0, one 64-byte
 * ascending step per iteration and full fences around the loop. cbo.zero is
 * a write of zeros to the complete block, not a discard of dirty contents,
 * so the caller's ordinary memory ownership rules apply. The encoding is
 * explicit because the baseline cross assembler need not know Zicboz. */
.globl tarwin_rv64_cbo_zero_blocks
tarwin_rv64_cbo_zero_blocks:
    fence iorw, iorw
    beqz a1, 2f
1:  .word 0x0045200f              /* cbo.zero (a0) */
    addi a0, a0, 64
    addi a1, a1, -1
    bnez a1, 1b
2:  fence iorw, iorw
    ret

/* Guest VS-system register capture and publication (Tarwin section 23).
 *
 * void tarwin_rv64_guest_system_capture(uint64_t *state)
 * void tarwin_rv64_guest_system_publish(const uint64_t *state)
 *
 * The sixteen-word layout is Rv64GuestSystemStateLayout: the first eleven
 * words are vsstatus, vsie, vstvec, vsscratch, vsepc, vscause, vstval, vsip,
 * vsatp, vstimecmp and htimedelta; words eleven through fifteen are zeroed by
 * capture and never interpreted by publication. The caller runs in HS-mode
 * with interrupts disabled, owns the stopped vCPU exclusively, and has proved
 * that the uniform machine contract includes the hypervisor extension and
 * Sstc. These routines are exact register transfers, not policy: validation
 * and WARL/machine-shape admission are the validated Swift state boundary.
 */
.globl tarwin_rv64_guest_system_capture
.type tarwin_rv64_guest_system_capture,@function
tarwin_rv64_guest_system_capture:
    lpad 0
    csrr t0, vsstatus
    sd t0, 0(a0)
    csrr t0, vsie
    sd t0, 8(a0)
    csrr t0, vstvec
    sd t0, 16(a0)
    csrr t0, vsscratch
    sd t0, 24(a0)
    csrr t0, vsepc
    sd t0, 32(a0)
    csrr t0, vscause
    sd t0, 40(a0)
    csrr t0, vstval
    sd t0, 48(a0)
    csrr t0, vsip
    sd t0, 56(a0)
    csrr t0, vsatp
    sd t0, 64(a0)
    csrr t0, vstimecmp
    sd t0, 72(a0)
    csrr t0, htimedelta
    sd t0, 80(a0)
    sd zero, 88(a0)
    sd zero, 96(a0)
    sd zero, 104(a0)
    sd zero, 112(a0)
    sd zero, 120(a0)
    ret

.globl tarwin_rv64_guest_system_publish
.type tarwin_rv64_guest_system_publish,@function
tarwin_rv64_guest_system_publish:
    lpad 0
    ld t0, 80(a0)
    csrw htimedelta, t0
    ld t0, 72(a0)
    csrw vstimecmp, t0
    ld t0, 64(a0)
    csrw vsatp, t0
    ld t0, 56(a0)
    csrw vsip, t0
    ld t0, 48(a0)
    csrw vstval, t0
    ld t0, 40(a0)
    csrw vscause, t0
    ld t0, 32(a0)
    csrw vsepc, t0
    ld t0, 24(a0)
    csrw vsscratch, t0
    ld t0, 16(a0)
    csrw vstvec, t0
    ld t0, 8(a0)
    csrw vsie, t0
    ld t0, 0(a0)
    csrw vsstatus, t0
    ret

/* Guest entry and exit (Tarwin section 23).
 *
 * void tarwin_rv64_guest_run(uint64_t *state)
 *
 * state is 39 words.  Words 0 to 31 are the guest's x0 to x31 (word 0 is
 * never read or written), word 32 its pc, word 33 hstatus and word 34
 * sstatus: all read on entry and written on exit, so after the exit
 * hstatus.SPVP and GVA and sstatus.SPP describe the trap.  Words 35 to 38
 * receive scause, stval, htval and htinst.
 *
 * The caller has interrupts disabled, has written hgatp, the VS CSRs and
 * the interrupt-delegation state, and supplies hstatus with SPV set.  The
 * routine clears sstatus.SIE in the value it installs, so nothing can trap
 * between the stvec swap and the sret.  Once in the guest every enabled
 * host interrupt and every non-delegated guest trap arrives at the private
 * vector below, which is what ends the run.
 *
 * While the guest runs, stvec is that private vector and sscratch is the
 * host stack pointer.  The exit puts back the caller's stvec and sstatus and
 * the kernel invariant sscratch = 0, restores every callee-saved register,
 * gp and tp, and clears the remaining registers that held guest values.
 * Floating-point, vector and shadow-stack state are the hypervisor's to
 * switch around the call.  tp is the per-CPU base: the predictor overwrite
 * its speculation word names (Tarwin section 25.8) runs before the entry's
 * sret and again at the exit.
 */
.equ TARWIN_RV64_GUEST_PC, 256
.equ TARWIN_RV64_GUEST_HSTATUS, 264
.equ TARWIN_RV64_GUEST_SSTATUS, 272
.equ TARWIN_RV64_GUEST_SCAUSE, 280
.equ TARWIN_RV64_GUEST_STVAL, 288
.equ TARWIN_RV64_GUEST_HTVAL, 296
.equ TARWIN_RV64_GUEST_HTINST, 304
.equ TARWIN_RV64_GUEST_FRAME_STATE, 120
.equ TARWIN_RV64_GUEST_FRAME_SSTATUS, 128
.equ TARWIN_RV64_GUEST_FRAME_STVEC, 136
.equ TARWIN_RV64_GUEST_FRAME_SCRATCH, 144
.equ TARWIN_RV64_GUEST_FRAME_SIZE, 160
.equ TARWIN_RV64_CSR_HSTATUS, 0x600
.equ TARWIN_RV64_CSR_HTVAL, 0x643
.equ TARWIN_RV64_CSR_HTINST, 0x64a

.globl tarwin_rv64_guest_run
.type tarwin_rv64_guest_run, @function
tarwin_rv64_guest_run:
    addi sp, sp, -TARWIN_RV64_GUEST_FRAME_SIZE
    sd ra, 0(sp)
    sd gp, 8(sp)
    sd tp, 16(sp)
    sd s0, 24(sp)
    sd s1, 32(sp)
    sd s2, 40(sp)
    sd s3, 48(sp)
    sd s4, 56(sp)
    sd s5, 64(sp)
    sd s6, 72(sp)
    sd s7, 80(sp)
    sd s8, 88(sp)
    sd s9, 96(sp)
    sd s10, 104(sp)
    sd s11, 112(sp)
    sd a0, TARWIN_RV64_GUEST_FRAME_STATE(sp)
    csrr t0, sstatus
    sd t0, TARWIN_RV64_GUEST_FRAME_SSTATUS(sp)
    ld t0, TARWIN_RV64_GUEST_SSTATUS(a0)
    andi t0, t0, -3                     /* SIE stays clear until the sret */
    csrw sstatus, t0
    ld t0, TARWIN_RV64_GUEST_HSTATUS(a0)
    csrw TARWIN_RV64_CSR_HSTATUS, t0
    ld t0, TARWIN_RV64_GUEST_PC(a0)
    csrw sepc, t0
    la t0, .Ltarwin_rv64_guest_exit
    csrrw t0, stvec, t0
    sd t0, TARWIN_RV64_GUEST_FRAME_STVEC(sp)
    csrw sscratch, sp
    /* Section 25.8, host to guest: the guest must not predict through what
       the host's own branches left. ra is in the frame and every register
       the overwrite uses is loaded with the guest's value below. */
    TARWIN_RV64_PREDICTOR_OVERWRITE
    mv t6, a0
    ld x1, 8(t6)
    ld x2, 16(t6)
    ld x3, 24(t6)
    ld x4, 32(t6)
    ld x5, 40(t6)
    ld x6, 48(t6)
    ld x7, 56(t6)
    ld x8, 64(t6)
    ld x9, 72(t6)
    ld x10, 80(t6)
    ld x11, 88(t6)
    ld x12, 96(t6)
    ld x13, 104(t6)
    ld x14, 112(t6)
    ld x15, 120(t6)
    ld x16, 128(t6)
    ld x17, 136(t6)
    ld x18, 144(t6)
    ld x19, 152(t6)
    ld x20, 160(t6)
    ld x21, 168(t6)
    ld x22, 176(t6)
    ld x23, 184(t6)
    ld x24, 192(t6)
    ld x25, 200(t6)
    ld x26, 208(t6)
    ld x27, 216(t6)
    ld x28, 224(t6)
    ld x29, 232(t6)
    ld x30, 240(t6)
    ld t6, 248(t6)
    sret

.balign 4
.Ltarwin_rv64_guest_exit:
    csrrw sp, sscratch, sp              /* host frame; sscratch = guest sp */
    sd t6, TARWIN_RV64_GUEST_FRAME_SCRATCH(sp)
    ld t6, TARWIN_RV64_GUEST_FRAME_STATE(sp)
    sd x1, 8(t6)
    sd x3, 24(t6)
    sd x4, 32(t6)
    sd x5, 40(t6)
    sd x6, 48(t6)
    sd x7, 56(t6)
    sd x8, 64(t6)
    sd x9, 72(t6)
    sd x10, 80(t6)
    sd x11, 88(t6)
    sd x12, 96(t6)
    sd x13, 104(t6)
    sd x14, 112(t6)
    sd x15, 120(t6)
    sd x16, 128(t6)
    sd x17, 136(t6)
    sd x18, 144(t6)
    sd x19, 152(t6)
    sd x20, 160(t6)
    sd x21, 168(t6)
    sd x22, 176(t6)
    sd x23, 184(t6)
    sd x24, 192(t6)
    sd x25, 200(t6)
    sd x26, 208(t6)
    sd x27, 216(t6)
    sd x28, 224(t6)
    sd x29, 232(t6)
    sd x30, 240(t6)
    ld t0, TARWIN_RV64_GUEST_FRAME_SCRATCH(sp)
    sd t0, 248(t6)
    csrrw t0, sscratch, zero            /* the kernel invariant again */
    sd t0, 16(t6)
    csrr t0, sepc
    sd t0, TARWIN_RV64_GUEST_PC(t6)
    csrr t0, TARWIN_RV64_CSR_HSTATUS
    sd t0, TARWIN_RV64_GUEST_HSTATUS(t6)
    csrr t0, sstatus
    sd t0, TARWIN_RV64_GUEST_SSTATUS(t6)
    csrr t0, scause
    sd t0, TARWIN_RV64_GUEST_SCAUSE(t6)
    csrr t0, stval
    sd t0, TARWIN_RV64_GUEST_STVAL(t6)
    csrr t0, TARWIN_RV64_CSR_HTVAL
    sd t0, TARWIN_RV64_GUEST_HTVAL(t6)
    csrr t0, TARWIN_RV64_CSR_HTINST
    sd t0, TARWIN_RV64_GUEST_HTINST(t6)
    ld t0, TARWIN_RV64_GUEST_FRAME_STVEC(sp)
    csrw stvec, t0
    ld t0, TARWIN_RV64_GUEST_FRAME_SSTATUS(sp)
    csrw sstatus, t0
    /* Section 25.8, guest to host: everything since the exit vector is
       straight-line code, so the overwrite precedes the first return or
       indirect branch the host makes after the guest trained the
       predictors. It needs the host's tp and runs before ra is reloaded. */
    ld tp, 16(sp)
    TARWIN_RV64_PREDICTOR_OVERWRITE
    ld ra, 0(sp)
    ld gp, 8(sp)
    ld s0, 24(sp)
    ld s1, 32(sp)
    ld s2, 40(sp)
    ld s3, 48(sp)
    ld s4, 56(sp)
    ld s5, 64(sp)
    ld s6, 72(sp)
    ld s7, 80(sp)
    ld s8, 88(sp)
    ld s9, 96(sp)
    ld s10, 104(sp)
    ld s11, 112(sp)
    li t0, 0
    li t1, 0
    li t2, 0
    li a0, 0
    li a1, 0
    li a2, 0
    li a3, 0
    li a4, 0
    li a5, 0
    li a6, 0
    li a7, 0
    li t3, 0
    li t4, 0
    li t5, 0
    li t6, 0
    addi sp, sp, TARWIN_RV64_GUEST_FRAME_SIZE
    ret
.size tarwin_rv64_guest_run, . - tarwin_rv64_guest_run


/* Hypervisor-control publication and capture.
 *
 * Both functions take a pointer to the fourteen-word
 * Rv64HypervisorControlLayout image. The writer publishes htimedelta,
 * hstatus, delegation, counter, environment, state-enable and guest-external
 * controls before hgatp, then executes full
 * G-stage and VS-stage fences. The G-stage fence is deliberate: changing hgatp may retire one
 * VMID and activate another on the same hart, and no operand pair can name
 * both halves of that transition. The VS-stage fence is required because
 * henvcfg.PBMTE/ADUE change interpretation of the active VMID's stage-one
 * tables. This is an ownership transition, not a hot invalidation path. The caller has interrupts disabled, owns the hart's
 * current guest slot and has validated every word; malformed state must be
 * refused before reaching this primitive.
 *
 * Capture is exact architectural evidence. Readback can differ from the
 * requested control on WARL hardware, so composition compares the capture
 * with the intended validated image instead of assuming publication.
 */
.globl tarwin_rv64_write_hypervisor_control
tarwin_rv64_write_hypervisor_control:
    lpad 0
    ld t0, 72(a0)              /* htimedelta */
    csrw htimedelta, t0
    ld t0, 8(a0)               /* hedeleg */
    csrw hedeleg, t0
    ld t0, 16(a0)              /* hideleg */
    csrw hideleg, t0
    ld t0, 24(a0)              /* hie */
    csrw hie, t0
    ld t0, 32(a0)              /* hvip */
    csrw hvip, t0
    ld t0, 40(a0)              /* hcounteren */
    csrw hcounteren, t0
    ld t0, 48(a0)              /* henvcfg */
    csrw henvcfg, t0
    ld t0, 56(a0)              /* hgeie */
    csrw hgeie, t0
    ld t0, 0(a0)               /* hstatus */
    csrw hstatus, t0
    ld t0, 80(a0)              /* hstateen0 */
    csrw 0x60c, t0
    ld t0, 88(a0)              /* hstateen1 */
    csrw 0x60d, t0
    ld t0, 96(a0)              /* hstateen2 */
    csrw 0x60e, t0
    ld t0, 104(a0)             /* hstateen3 */
    csrw 0x60f, t0
    ld t0, 64(a0)              /* hgatp */
    csrw hgatp, t0
    hfence.gvma zero, zero
    hfence.vvma zero, zero
    ret

.globl tarwin_rv64_read_hypervisor_control
tarwin_rv64_read_hypervisor_control:
    lpad 0
    csrr t0, hstatus
    sd t0, 0(a0)
    csrr t0, hedeleg
    sd t0, 8(a0)
    csrr t0, hideleg
    sd t0, 16(a0)
    csrr t0, hie
    sd t0, 24(a0)
    csrr t0, hvip
    sd t0, 32(a0)
    csrr t0, hcounteren
    sd t0, 40(a0)
    csrr t0, henvcfg
    sd t0, 48(a0)
    csrr t0, hgeie
    sd t0, 56(a0)
    csrr t0, hgatp
    sd t0, 64(a0)
    csrr t0, htimedelta
    sd t0, 72(a0)
    csrr t0, 0x60c
    sd t0, 80(a0)
    csrr t0, 0x60d
    sd t0, 88(a0)
    csrr t0, 0x60e
    sd t0, 96(a0)
    csrr t0, 0x60f
    sd t0, 104(a0)
    ret

.section .bss.tarwin_rv64_boot_stack,"aw",@nobits
.balign 16
.globl tarwin_rv64_boot_stack
tarwin_rv64_boot_stack:
    .zero 24576
.globl tarwin_rv64_boot_stack_top
tarwin_rv64_boot_stack_top:

/* The boot hart's first shadow stack, in force from the entry until the
   bootstrap moves to a thread's. Translation is off while it is used, so
   no page-table encoding marks it. */
.section .bss.tarwin_rv64_boot_shadow_stack,"aw",@nobits
.balign 4096
.globl tarwin_rv64_boot_shadow_stack
tarwin_rv64_boot_shadow_stack:
    .zero 4096
.globl tarwin_rv64_boot_shadow_stack_top
tarwin_rv64_boot_shadow_stack_top:

.option pop
#endif
