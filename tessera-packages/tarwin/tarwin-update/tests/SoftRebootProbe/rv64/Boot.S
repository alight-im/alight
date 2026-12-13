/*
 * Soft-reboot probe, rv64: entry and machine primitives of the old and the
 * new kernel.  The old kernel (PROBE_OLD) is entered by the machine's SBI
 * firmware in S-mode with satp = 0; the new kernel is entered by the
 * reserved trampoline and records the state it was entered in before it
 * changes anything.  The SBI console and reset calls are the harness's
 * reporting path.
 */
.option norelax
#include "../../../trampoline/rv64-predictor.inc"

/* QEMU virt wires VIRT_IRQCHIP_NUM_MSIS = 255: identities 1...255 occupy
 * four rv64 IMSIC array banks.  run.sh fixes that machine profile, so the
 * probe samples exactly the implemented banks rather than reserved numbers
 * whose indirect access can trap. */
.equ PROBE_RV64_IMSIC_BANKS, 4

.section .text.boot,"ax",@progbits
.globl _start
_start:
    /* t2 is the trampoline's one permitted branch-register residue, so use
     * it as the evidence base and record every non-argument register before
     * any is otherwise disturbed. */
    lla t2, probe_evidence_words
    /* t1 is the scratch the instruction counter needs, so its inherited
     * residue is recorded before the sample overwrites the register.  The
     * extra pre-sample store is part of the fixed transfer count Arch.swift
     * subtracts. */
    sd t1, 80(t2)
    rdinstret t1
    sd t1, 384(t2)
    sd ra, 40(t2)
    sd sp, 48(t2)
    sd gp, 56(t2)
    sd tp, 64(t2)
    sd t0, 72(t2)
    sd a2, 88(t2)
    sd a3, 96(t2)
    sd a4, 104(t2)
    sd a5, 112(t2)
    sd a6, 120(t2)
    sd a7, 128(t2)
    sd s0, 136(t2)
    sd s1, 144(t2)
    sd s2, 152(t2)
    sd s3, 160(t2)
    sd s4, 168(t2)
    sd s5, 176(t2)
    sd s6, 184(t2)
    sd s7, 192(t2)
    sd s8, 200(t2)
    sd s9, 208(t2)
    sd s10, 216(t2)
    sd s11, 224(t2)
    sd t3, 232(t2)
    sd t4, 240(t2)
    sd t5, 248(t2)
    sd t6, 256(t2)
    mv t0, t2
    sd a0, 0(t0)
    sd a1, 8(t0)
    csrr t1, satp
    sd t1, 16(t0)
    csrr t1, sstatus
    sd t1, 24(t0)
    /* The environment configuration the entered kernel inherited; bits
     * 33...32 (PMM), 7 (CBZE), 6 (CBCFE), 5...4 (CBIE), 3 (SSE), 2 (LPE)
     * and 0 (FIOM) must be clear after the reserved trampoline, as must
     * sstatus.UBE, SUM, MXR, SPELP and SDT in the sample above.  The same
     * sample must carry FS and VS Dirty, tarboot's eager vector boot
     * contract. */
    csrr t1, senvcfg
    sd t1, 32(t0)
    /* The hypervisor controls the entered kernel inherited.  These are
     * recorded before stvec or any other kernel state is installed so they
     * are trampoline evidence rather than probe composition. */
    csrr t1, hstatus
    sd t1, 264(t0)
    csrr t1, hgatp
    sd t1, 272(t0)
    csrr t1, hedeleg
    sd t1, 280(t0)
    csrr t1, hideleg
    sd t1, 288(t0)
    csrr t1, hvip
    sd t1, 296(t0)
    csrr t1, hie
    sd t1, 304(t0)
    csrr t1, hcounteren
    sd t1, 312(t0)
    csrr t1, henvcfg
    sd t1, 320(t0)
    csrr t1, hgeie
    sd t1, 328(t0)
    csrr t1, htimedelta
    sd t1, 336(t0)
    /* The live hypervisor context-exchange ownership word at the same first
     * instruction.  It is not interrupt control: a residue still names trap
     * memory of the replaced hypervisor and becomes live with the first
     * hypervisor trap after entry.  It occupies evidence index 87. */
    csrr t1, hscratch
    sd t1, 696(t0)
    /* The AIA virtual interrupt enable word at the same first instruction.
     * A one is not yet proof of residue because the architecture permits
     * read-only-one enable bits; the rediscovery sample at index 89 below
     * separates that fixed hardware policy from writable ownership. */
    csrr t1, 0x608                /* hvien */
    sd t1, 704(t0)
    /* The AIA virtual trap-injection control and priority policy at the
     * same first instruction.  These are hypervisor composition independent
     * of the pending and enable files: hvictl can redirect or reshape later
     * guest interrupt evidence and the two priority words order it.  They
     * occupy evidence indexes 84 through 86. */
    csrr t1, 0x609                /* hvictl */
    sd t1, 672(t0)
    csrr t1, 0x646                /* hviprio1 */
    sd t1, 680(t0)
    csrr t1, 0x647                /* hviprio2 */
    sd t1, 688(t0)
    /* The live hypervisor trap-specific evidence at the same first
     * instruction.  These two words are not part of the dormant
     * virtual-supervisor bank: htval can still attribute a guest-memory or
     * access address of the replaced machine and htinst its trapped-instruction
     * evidence.  They occupy evidence indexes 81 and 82. */
    csrr t1, htval
    sd t1, 648(t0)
    csrr t1, htinst
    sd t1, 656(t0)
    /* The dormant virtual-supervisor register bank at the same first
     * instruction.  These ten words are sampled before the entered image
     * installs any trap or virtual-machine composition: their exact reset
     * boundary is UXL=2 alone in vsstatus and zero elsewhere, because a bank
     * left by the replaced hypervisor becomes live again with a later guest
     * publication rather than ceasing to exist when the last vCPU stops. */
    csrr t1, vsstatus
    sd t1, 544(t0)
    csrr t1, vsie
    sd t1, 552(t0)
    csrr t1, vstvec
    sd t1, 560(t0)
    csrr t1, vsscratch
    sd t1, 568(t0)
    csrr t1, vsepc
    sd t1, 576(t0)
    csrr t1, vscause
    sd t1, 584(t0)
    csrr t1, vstval
    sd t1, 592(t0)
    csrr t1, vsip
    sd t1, 600(t0)
    csrr t1, vsatp
    sd t1, 608(t0)
    csrr t1, vstimecmp
    sd t1, 616(t0)
    csrr t1, 0x250                /* vsiselect: dormant indirect-window cursor */
    sd t1, 720(t0)                /* evidence index 90 */
    /* The trap vector and supervisor interrupt-enable file at the same
     * first instruction.  They are recorded before this image installs its
     * own trap composition below. */
    csrr t1, stvec
    sd t1, 344(t0)
    csrr t1, sie
    sd t1, 352(t0)
    csrr t1, scounteren
    sd t1, 360(t0)
    /* The supervisor scratch word at the same first instruction.  It is
     * sampled before this image installs trap composition because Tarwin's
     * kernel-mode invariant is sscratch zero; a residue would become live
     * context-exchange ownership when the entered kernel later published a
     * vector.  Offset 376 remains padding already reserved in the evidence
     * page.  The supervisor and hypervisor state-enable files are sampled at
     * the same boundary; their eight words occupy 392 through 448 so the
     * instruction-counter sample keeps its existing index. */
    csrr t1, sscratch
    sd t1, 368(t0)
    /* The live supervisor trap frame at the same first instruction.  These
     * are evidence rather than control of the next trap, but until a later
     * trap overwrites them they still attribute an interrupted instruction,
     * cause and trap-specific memory or instruction value to a machine the
     * handoff replaced.  The entered kernel has had no trap yet, so all
     * three must be zero.  They occupy evidence indexes 78 through 80 in the
     * formerly unused fixed-width tail before the vector-reduction window. */
    csrr t1, sepc
    sd t1, 624(t0)
    csrr t1, scause
    sd t1, 632(t0)
    csrr t1, stval
    sd t1, 640(t0)
    /* The live supervisor countdown cursor at the same first instruction.
     * Sstc has no separate enable bit: even with timer delivery masked, an
     * inherited nonzero compare is a deadline chosen by the machine being
     * replaced rather than entered-kernel composition.  It occupies evidence
     * index 83. */
    csrr t1, stimecmp
    sd t1, 664(t0)
    csrr t1, 0x10c                /* sstateen0...3 */
    sd t1, 392(t0)
    csrr t1, 0x10d
    sd t1, 400(t0)
    csrr t1, 0x10e
    sd t1, 408(t0)
    csrr t1, 0x10f
    sd t1, 416(t0)
    csrr t1, 0x60c                /* hstateen0...3 */
    sd t1, 424(t0)
    csrr t1, 0x60d
    sd t1, 432(t0)
    csrr t1, 0x60e
    sd t1, 440(t0)
    csrr t1, 0x60f
    sd t1, 448(t0)
    /* The supervisor interrupt file at the same first instruction.  The
     * selector is control of the indirect window rather than file contents:
     * it decides which register the next sireg access names, so exact zero
     * is required before the entered kernel publishes a cursor.  Delivery
     * and threshold are
     * individual control words.  The pending and enable arrays are OR-reduced
     * across the machine's four implemented even rv64 banks; one surviving
     * bit anywhere in either implemented array is fixed-width residue. */
    csrr t1, 0x150                /* siselect */
    sd t1, 728(t0)                /* evidence index 91 */
    li t2, 0x70                   /* eidelivery */
    csrw 0x150, t2                /* siselect */
    csrr t1, 0x151                /* sireg */
    sd t1, 456(t0)
    li t2, 0x72                   /* eithreshold */
    csrw 0x150, t2
    csrr t1, 0x151
    sd t1, 464(t0)
    xor t3, t3, t3
    li t2, 0x80                   /* eip0 */
    li t4, PROBE_RV64_IMSIC_BANKS
1:
    csrw 0x150, t2
    csrr t1, 0x151
    or t3, t3, t1
    addi t2, t2, 2
    addi t4, t4, -1
    bnez t4, 1b
    sd t3, 472(t0)
    xor t3, t3, t3
    li t2, 0xc0                   /* eie0 */
    li t4, PROBE_RV64_IMSIC_BANKS
2:
    csrw 0x150, t2
    csrr t1, 0x151
    or t3, t3, t1
    addi t2, t2, 2
    addi t4, t4, -1
    bnez t4, 2b
    sd t3, 480(t0)
    /* Scalar floating-point and vector lane evidence at the same first
     * instruction.  Publish all-one failure evidence first: if the entered
     * baseline does not carry both FS and VS Dirty, touching either unit
     * would trap before the wider host-control failure could be reported.
     * The control words are sampled before this image deliberately changes
     * vector configuration for its whole-register reduction. */
    li t1, -1
    sd t1, 488(t0)
    sd t1, 496(t0)
    sd t1, 504(t0)
    sd t1, 512(t0)
    sd t1, 520(t0)
    sd t1, 528(t0)
    sd t1, 536(t0)
    ld t1, 24(t0)                 /* entered sstatus */
    li t2, 0x6600                 /* FS=Dirty and VS=Dirty together */
    and t1, t1, t2
    bne t1, t2, .Lprobe_vector_entry_done
    csrr t1, fcsr
    sd t1, 496(t0)
    csrr t1, vtype
    sd t1, 512(t0)
    csrr t1, vl
    sd t1, 520(t0)
    csrr t1, vstart
    sd t1, 528(t0)
    csrr t1, vcsr
    sd t1, 536(t0)
    xor t2, t2, t2
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.x.d t3, f\n
    or t2, t2, t3
.endr
    sd t2, 488(t0)
    /* Configure e8m1 at full VLMAX after sampling the inherited controls.
     * v0 is a sound accumulator without clearing it first: bitwise OR is
     * monotonic, so its original bits remain represented while every other
     * architectural vector register is folded in.  At e8m1 VLMAX is exactly
     * vlenb byte elements, so the following store covers every physical bit
     * of the architectural register independent of the hart's VLEN. */
    li t3, -1
    xor t4, t4, t4                /* vtype zero: e8m1, tail/mask undisturbed */
    vsetvl t3, t3, t4
.irp n,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    vor.vv v0, v0, v\n
.endr
    addi t4, t0, 1024
    vse8.v v0, (t4)
    xor t2, t2, t2
    mv t5, t3
    addi t4, t0, 1024
1:  lbu t6, 0(t4)
    or t2, t2, t6
    addi t4, t4, 1
    addi t5, t5, -1
    bnez t5, 1b
    sd t2, 504(t0)
.Lprobe_vector_entry_done:
    /* Rediscover hvien's read-only-one hardware policy after every inherited
     * first-instruction word above has been captured.  hvip is already zero,
     * so the transient all-ones write cannot inject an interrupt.  Changing
     * an enable from zero to one can make the matching independent vsie bit
     * unspecified; restore that dormant bank to the zero image already
     * sampled before reporting either word. */
    li t1, -1
    csrw 0x608, t1                /* hvien: expose writable and fixed-one bits */
    csrw 0x608, zero              /* hvien: clear every writable bit again */
    csrr t1, 0x608
    sd t1, 712(t0)
    csrw vsie, zero
    csrw sie, zero
    lla t1, probe_trap
    csrw stvec, t1
    lla sp, probe_stack_top
    mv fp, zero
    call probe_main
0:  j 0b

.section .text,"ax",@progbits
.macro function name
.balign 4
.globl \name
.type \name,@function
\name:
.endm

/* A trap is never expected. */
function probe_trap
    li a0, 1
    j probe_exit

function probe_putc
    li a7, 1                      /* legacy console putchar */
    ecall
    ret

/* Never returns: SBI system reset, shutdown, reason = status. */
function probe_exit
    snez a1, a0
    li a0, 0
    li a6, 0
    li a7, 0x53525354
    ecall
0:  j 0b

function probe_ticks
    rdtime a0
    ret

function probe_evidence
    lla t0, probe_evidence_words
    slli a0, a0, 3
    add t0, t0, a0
    ld a0, 0(t0)
    ret

.macro address_of name, symbol
function \name
    lla a0, \symbol
    ret
.endm
#ifdef PROBE_OLD
address_of probe_image_start, probe_image_start_symbol
#else
/* kernel.ld asserts _start is 0x4000 above the image's base. */
function probe_image_start
    lla a0, _start
    li t0, 0x4000
    sub a0, a0, t0
    ret
/* The one relocated word: the address the image was relocated to run at. */
function probe_slot
    lla a0, probe_slot_word
    ld a0, 0(a0)
    ret
#endif
address_of probe_image_end, probe_image_end_symbol

/* int64 probe_sbi(extension, function, a, b, c): the value, or -1 on error. */
function probe_sbi
    mv a7, a0
    mv a6, a1
    mv a0, a2
    mv a1, a3
    mv a2, a4
    ecall
    bnez a0, 1f
    mv a0, a1
    ret
1:  li a0, -1
    ret

/* Masks every interrupt and returns the state it found: sstatus.SIE in
   bit 1 and sie above it. */
function probe_mask
    csrrci a0, sstatus, 2
    andi a0, a0, 2
    csrrw a1, sie, zero
    slli a1, a1, 2
    or a0, a0, a1
    ret

function probe_unmask
    srli a1, a0, 2
    csrw sie, a1
    andi a0, a0, 2
    csrs sstatus, a0
    ret

#ifdef PROBE_OLD
address_of probe_table, probe_table_page
address_of probe_secondary_entry, probe_secondary
address_of probe_train, probe_train_table

/* void probe_enter_trampoline(entry, block, hart, interruptLastIdentity,
 * trampoline, state): enter the copied trampoline with clearable register
 * residue in place. a0 through a3 carry its inputs, a4 carries the nonzero
 * copied entry address, a5 carries the machine state page and every other
 * clearable register is poisoned. The wrapper first opens supervisor
 * user-memory access, executable-memory data reads, user big-endian mode,
 * expected-landing-pad state and the double-trap edge where each WARL
 * control is writable, requests the PMM mode that masks sixteen bits,
 * grants every user cache-maintenance operation and selects the nonzero
 * I/O-fence ordering control where each field is implemented, and poisons
 * the hypervisor and state-enable controls with architecturally writable
 * nonzero state, so the entered kernel's clear or exact-baseline evidence
 * is positive where each WARL field is implemented rather than observation
 * of reset state.
 * Apart from the machine-state evidence words written through a5, it uses
 * no memory and never returns, so poisoning sp cannot corrupt the kernel
 * that made the jump. */
function probe_enter_trampoline
    /* Leave the exact copied instruction count in the machine state page,
     * which neither kernel owns and which therefore survives at the same
     * physical address across the jump. a5 still carries that page; it is
     * left nonzero below as the register's positive residue. */
    lla t0, tarwin_soft_reboot_trampoline
    lla t1, tarwin_soft_reboot_trampoline_end
    sub t0, t1, t0
    srli t0, t0, 2
    sd t0, 56(a5)
    li t0, TARWIN_RV64_SOFT_REBOOT_BRANCH_HISTORY
    sd t0, 112(a5)
    li t0, TARWIN_RV64_SOFT_REBOOT_RETURN_STACK
    sd t0, 120(a5)
    li t1, 0x18c0040              /* UBE, SUM, MXR, SPELP and SDT */
    csrs sstatus, t1
    li t1, 0x6600
    csrc sstatus, t1                /* FS/VS off: positive lazy-state residue */
    li t1, 0x80
    csrw 0x150, t1                /* positive siselect indirect-cursor residue */
    li t1, 0x3000000f1            /* PMM=11, cache access and FIOM */
    csrs senvcfg, t1
    li t1, 0x2007010e0             /* VSXL=2 with trap/access/SPV residue */
    csrw hstatus, t1
    li t1, 0x9000100000000000      /* Sv48x4 with VMID 1 */
    csrw hgatp, t1
    li t1, 1
    csrw hedeleg, t1
    li t1, 0x444                  /* delegate the three virtual interrupt causes */
    csrw hideleg, t1
    li t1, 4
    csrw hvip, t1
    csrw hie, t1
    /* Positive AIA virtual interrupt injection and priority residue.  The
     * hvictl value sets VTI, a nonzero local interrupt identity, default
     * priority rank, priority mode and priority number; the priority words
     * are all-ones WARL poison.  Pending and enable control remain armed
     * separately above, so these writes prove control and priority erasure
     * rather than observing reset state. */
    li t1, -1
    csrw 0x608, t1                /* hvien: positive writable-enable residue */
    li t1, 0x40100301
    csrw 0x609, t1                /* hvictl */
    li t1, -1
    csrw 0x646, t1                /* hviprio1 */
    csrw 0x647, t1                /* hviprio2 */
    li t1, 1
    csrw hcounteren, t1
    slli t1, t1, 63
    ori t1, t1, 1                 /* STCE and FIOM */
    csrw henvcfg, t1
    /* Positive guest state-enable residue in architectural control bits.
     * These words are WARL: a control the machine does not implement reads
     * zero, while every implemented grant must be closed by the copied
     * trampoline before entry.  hstateen0 uses its defined custom/fcsr/Zcmt,
     * control-transfer-record, debug-context, interrupt-file, indirect-CSR,
     * environment-configuration and next-level state-enable positions;
     * hstateen1...3 currently define only their bit-63 access control. */
    li t1, 0xde40000000000007
    csrw 0x60c, t1                /* hstateen0 */
    li t1, 1
    slli t1, t1, 63
    csrw 0x60d, t1                /* hstateen1...3 */
    csrw 0x60e, t1
    csrw 0x60f, t1
    li t1, 2
    csrw hgeie, t1
    li t1, 0x1000
    csrw htimedelta, t1
    csrw hscratch, t1              /* positive live hypervisor context ownership */
    /* Positive live hypervisor trap evidence.  htval's nonzero aligned value
     * is the attribution shape of a guest-memory or access fault; htinst is
     * armed with the architectural addi-zero instruction bit pattern.  Both
     * registers are WARL, so positive evidence exists where the machine
     * retains the write, while every implementation must still observe exact
     * zero after the copied trampoline. */
    li t1, 0x1000
    csrw htval, t1
    li t1, 0x13                  /* addi zero, zero, 0 */
    csrw htinst, t1
    /* Positive dormant virtual-supervisor bank residue.  None of these
     * controls executes while V=0, so the old kernel can arm the complete
     * architectural image without changing the few instructions before the
     * jump.  vsstatus keeps the mandatory UXL baseline beside dirty FS/VS,
     * SIE/SPP and SUM residue; the vector is aligned direct mode, vsepc has
     * IALIGN=16 form, vsie/vsip use the three defined supervisor interrupt
     * positions, and vsatp is a valid Sv39 image.  The nonzero timer compare
     * is deliberately in the past so pending timer evidence is positive too.
     * Every word must be restored by the copied trampoline rather than
     * inherited as a stopped guest that no quiesce operation can erase. */
    li t1, 0x200046702            /* UXL=2, FS/VS dirty, SIE, SPP and SUM */
    csrw vsstatus, t1
    li t1, 0x222                  /* SSIE, STIE and SEIE */
    csrw vsie, t1
    li t1, 0x80
    csrw 0x250, t1                /* vsiselect positive indirect-cursor residue */
    lla t1, probe_trap
    andi t1, t1, -4               /* direct mode */
    csrw vstvec, t1
    li t1, 0x1000
    csrw vsscratch, t1
    li t1, 0x4000
    csrw vsepc, t1
    li t1, 1
    slli t1, t1, 63
    addi t1, t1, 9                /* interrupt bit with supervisor external cause */
    csrw vscause, t1
    li t1, 0x5a5a5a5a
    csrw vstval, t1
    li t1, 1
    csrw vstimecmp, t1
    li t1, 0x222                  /* SSIP, STIP and SEIP where writable */
    csrw vsip, t1
    li t1, 8
    slli t1, t1, 60               /* Sv39 */
    csrw vsatp, t1
    /* Positive trap-control residue.  Interrupts remain globally disabled
     * and no supervisor pending source is armed, so these bits cannot fire
     * in the jump; they prove the copied trampoline removed the old kernel's
     * vector and interrupt-enable policy rather than observing reset state.
     * The live kernel stack pointer in sscratch is positive trap-context
     * ownership: a first trap in the replacement kernel would otherwise
     * exchange tp with memory whose ownership ended at the jump. */
    lla t1, probe_trap
    csrw stvec, t1
    csrw sscratch, sp
    /* Positive live trap-frame evidence.  No trap is taken after these
     * writes, so the words are dormant attribution residue rather than
     * execution control; they can survive only if the copied trampoline
     * fails to erase them.  sepc uses the IALIGN=16 form already used for
     * the dormant guest bank, scause carries the interrupt bit with a
     * supervisor external cause and stval is a nonzero memory value. */
    li t1, 0x4000
    csrw sepc, t1
    li t1, 1
    slli t1, t1, 63
    addi t1, t1, 9
    csrw scause, t1
    li t1, 0x5a5a5a5a
    csrw stval, t1
    /* Positive live countdown ownership.  The compare is deliberately in
     * the past while global interrupts remain disabled and the copied
     * trampoline closes sie before entry; it proves the inherited cursor is
     * erased rather than merely masked. */
    li t1, 1
    csrw stimecmp, t1
    li t1, 0x222                  /* SSIE, STIE and SEIE */
    csrw sie, t1
    /* Positive supervisor counter-access residue: time, cycle and instret
     * are enabled for lower privilege levels until the copied trampoline
     * closes the grant. */
    li t1, 7
    csrw scounteren, t1
    /* Positive user state-enable residue in sstateen0's defined custom,
     * floating-point-CSR and Zcmt positions.  Tarwin's entry contract is
     * exact zero because these grants reach extension state outside the
     * FS/VS context contract.  sstateen1...3 currently define no positive
     * residue the probe can write architecturally; they are still sampled
     * because any future implemented grant must not cross the jump. */
    li t1, 7
    csrw 0x10c, t1                /* sstateen0 */
    /* Positive supervisor interrupt-file residue, held dormant by the
     * threshold so the old kernel cannot take the enabled external interrupt
     * before the jump.  Identity 63 exists in even the minimum architectural
     * file; bit 63 of eip0/eie0 is its pending and enable bit.  The eip2/eie2
     * writes use identity 64, the first identity of the second implemented
     * bank in this machine's 255-identity file, so the copied trampoline's
     * width-aware whole-array writes are positive rather than reset
     * observation.  The threshold value 63 blocks identities 63 and higher,
     * so none of this composition can fire through the nonzero SEIE poison
     * above. */
    li t2, 0xc0                   /* eie0 */
    csrw 0x150, t2
    li t1, 1
    slli t1, t1, 63
    csrw 0x151, t1
    li t2, 0x80                   /* eip0 */
    csrw 0x150, t2
    csrw 0x151, t1
    li t2, 0xc2                   /* eie2 */
    csrw 0x150, t2
    li t1, 1
    csrw 0x151, t1
    li t2, 0x82                   /* eip2 */
    csrw 0x150, t2
    csrw 0x151, t1
    li t2, 0x72                   /* eithreshold */
    csrw 0x150, t2
    li t1, 63
    csrw 0x151, t1
    li t2, 0x70                   /* eidelivery */
    csrw 0x150, t2
    li t1, 1
    csrw 0x151, t1
    /* Positive scalar floating-point and vector lane residue.  Open both
     * units only long enough to poison them, fill every architectural lane,
     * leave valid nonzero vector controls and then close FS/VS again.  The
     * closed fields remain the positive lazy-state residue above while the
     * physical register bits survive underneath them; only lane erasure by
     * the copied trampoline can produce the entered kernel's zero image.
     * e8m1 at full VLMAX covers every byte of each vector register on every
     * admitted VLEN.  fcsr's nonzero value keeps rounding mode four and all
     * accrued exception flags valid rather than relying on WARL padding. */
    li t1, 0x6600
    csrs sstatus, t1                /* FS/VS Dirty: lane access open */
    li t1, -1
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.d.x f\n, t1
.endr
    li t1, 0x9f                   /* frm=4 plus all accrued exception flags */
    csrw fcsr, t1
    li t1, -1
    xor t3, t3, t3                /* vtype zero: e8m1, tail/mask undisturbed */
    vsetvl t3, t1, t3
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    vmv.v.x v\n, t1
.endr
    li t1, -1
    li t3, 0xc9                   /* vtype: e16m2, tail/mask agnostic */
    vsetvl t3, t1, t3             /* valid nonzero type and length */
    li t1, 7                      /* vxsat plus every vxrm encoding bit */
    csrw vcsr, t1
    li t1, 1
    csrw vstart, t1
    li t1, 0x6600
    csrc sstatus, t1                /* FS/VS off across the jump */
    li t1, 0x5a5a
    mv ra, t1
    mv sp, t1
    mv gp, t1
    mv tp, t1
    mv t0, t1
    mv t2, t1
    mv t3, t1
    mv t4, t1
    mv t5, t1
    mv t6, t1
    mv a6, t1
    mv a7, t1
    mv s0, t1
    mv s1, t1
    mv s2, t1
    mv s3, t1
    mv s4, t1
    mv s5, t1
    mv s6, t1
    mv s7, t1
    mv s8, t1
    mv s9, t1
    mv s10, t1
    mv s11, t1
    /* Sample the retired counter immediately before the jump. The state
     * page write is evidence machinery outside both kernels and neither the
     * handoff nor the trampoline page; it lets the entered kernel
     * distinguish the overwrite loops executing from predictor control
     * merely being asserted in source. t0 remains nonzero clearable residue
     * and the copied trampoline zeroes it like the registers above. */
    rdinstret t0
    sd t0, 64(a5)
    jr a4

/* void probe_mmu_on(table): Sv39. */
function probe_mmu_on
    srli a0, a0, 12
    li t0, 8
    slli t0, t0, 60
    or a0, a0, t0
    csrw satp, a0
    sfence.vma
    ret

/* A second hart, started through SBI HSM with a1 = the state page: it
 * reports that it runs, then waits for the park request and stops itself. */
.balign 4
probe_secondary:
    li t0, 1
    sd t0, 80(a1)
1:  ld t0, 72(a1)
    beqz t0, 1b
    li a7, 0x48534d
    li a6, 1                      /* hart_stop */
    ecall
0:  j 0b

.section .rodata,"a",@progbits
.balign 4096
#include "train.inc"
#endif

.section .data,"aw",@progbits
.balign 8
probe_evidence_words: .zero 9216
.balign 4096
probe_table_page: .zero 4096
.balign 16
probe_stack_bottom: .zero 262144
probe_stack_top:
#ifndef PROBE_OLD
.section .data.rel.ro,"aw",@progbits
.balign 8
probe_slot_word: .quad _start
#endif
