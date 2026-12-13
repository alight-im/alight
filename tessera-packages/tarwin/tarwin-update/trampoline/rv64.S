/*
 * Tarwin section 29.3 step 3: the reserved trampoline, rv64.
 *
 * void tarwin_soft_reboot_trampoline(entry, block, hart, interruptLastIdentity)
 *
 * Entered in S-mode with every other hart stopped through SBI HSM and the
 * page holding this code mapped at its physical address.  It leaves the hart
 * in the kernel entry state of section 6.6: S-mode, satp = 0, interrupts
 * disabled, a0 = hart identifier, a1 = physical address of the boot
 * information block.  Trap-vector, supervisor-scratch, trap-frame,
 * countdown, interrupt-enable, control-flow, live hypervisor trap-evidence
 * and dormant virtual-supervisor system state,
 * state-enable, memory-access/endianness, cache-maintenance/I/O-fence and
 * supervisor-access control of the kernel being replaced is neutralized
 * before the branch, scalar floating-point and vector lane state is erased,
 * the FS/VS fields are restored to tarboot's exact eager Dirty handoff, and
 * the branch history and return-stack predictions trained before the jump
 * are overwritten by the trampoline's own bounded instruction sequence.  The
 * jump is made through t2, the software-guarded register, so it needs no
 * landing pad at the new kernel's entry.
 *
 * The code is position independent and uses no stack or data, so the kernel
 * copies [tarwin_soft_reboot_trampoline, tarwin_soft_reboot_trampoline_end)
 * to the reserved trampoline page and jumps to the copy.
 */
.option norelax
.option norvc
#include "rv64-predictor.inc"

.section .text.tarwin_soft_reboot,"ax",@progbits
.balign 4
.globl tarwin_soft_reboot_trampoline
.type tarwin_soft_reboot_trampoline,@function
tarwin_soft_reboot_trampoline:
    .4byte 0x00000017             /* lpad 0 */
    csrci sstatus, 2              /* SIE */
    csrw sie, zero
    /* The trap vector, supervisor scratch and interrupt-enable file are
     * execution-control residue of the kernel being replaced.  sstatus.SIE
     * alone does not make sie inert: its nonzero bits are the old kernel's
     * policy over which pending interrupt becomes deliverable first, while
     * stvec chooses where every synchronous exception transfers control even
     * with interrupts globally disabled.  sscratch is the trap entry's
     * user/kernel per-CPU ownership word: Tarwin's invariant is zero while
     * kernel text can trap, and a nonzero residue would make the first later
     * trap exchange context with memory the handoff has released.  Clear all
     * three before any later copied instruction can trap.  A zero vector is
     * fail-closed rather than serviceable state: an unexpected exception
     * before the entered kernel publishes its own trap composition cannot
     * meaningfully resume and must never enter memory the handoff has
     * released.  sip is not control state and is owned at its device or
     * timer source by quiesce. */
    csrw stvec, zero
    csrw sscratch, zero
    /* sepc, scause and stval are the live supervisor trap-frame evidence of
     * the kernel or stopped thread being replaced.  They do not choose the
     * next trap the way stvec does, but until another trap overwrites them
     * they still name an interrupted instruction, its cause and the memory
     * or instruction evidence attributed to it.  No trap of the entered
     * kernel has occurred yet, so exact zero is the only boot-equivalent
     * handoff; every later trap is reported by that kernel's own exception
     * composition.  Clear them with the trap-control state before any later
     * copied instruction can trap. */
    csrw sepc, zero
    csrw scause, zero
    csrw stval, zero
    /* stimecmp is the live supervisor countdown cursor: an inherited
     * compare is a deadline chosen by the replaced kernel and becomes live
     * again if a later timer interrupt is enabled before the replacement
     * publishes its own timer composition.  Sstc has no separate enable bit
     * and zero is itself an already reached compare once time has advanced;
     * the architecture's fail-closed cursor is the maximum unsigned word.
     * Write it while sie remains zero, leaving every later deadline to the
     * entered kernel's own timer composition. */
    li t3, -1
    csrw stimecmp, t3
    /* senvcfg bits 33...32 (PMM), 7 (CBZE), 6 (CBCFE), 5...4 (CBIE),
     * 3 (SSE), 2 (LPE) and 0 (FIOM) are the user pointer-masking,
     * cache-maintenance access, control-flow and memory-ordering enables of
     * the kernel being replaced.  sstatus.SUM is its supervisor access to
     * user memory, MXR its permission to read executable memory as data,
     * UBE its user-memory endianness policy, SPELP its dormant
     * expected-landing-pad state and SDT its armed double-trap edge.  Clear
     * them before the jump: the entered kernel proves pointer masking and
     * cache-maintenance access disabled, and enables and proves its own
     * access, endianness and Zicfiss/Zicfilp state before kernel code runs.
     * A call made with the old control-flow state would push onto the old
     * kernel's shadow stack, while inherited SUM, MXR, UBE or PMM would
     * change the meaning of the first user-memory access, instruction data
     * read or address proof.  An inherited nonzero CBIE/CBCFE/CBZE grant
     * would expose cache block invalidate, clean/flush or zero instructions
     * to a user population the entered kernel has not admitted, and FIOM
     * would make later user-mode I/O fence ordering obey the old kernel's
     * memory-ordering policy.  A nonzero SPELP is not made inert by
     * clearing LPE: it is the replaced kernel's expectation state and
     * becomes live again when the entered kernel republishes
     * landing pads.  A nonzero SDT is worse than an inert residue: the
     * first trap of the replacement kernel would escalate as a machine-mode
     * double trap instead of reaching the trap composition that kernel
     * publishes.  Tarwin's rv64 profile is little-endian and makes the CSR
     * and control-flow mechanisms mandatory; PMM, UBE and the cache-access
     * fields are WARL, and writing zero is architecturally legal whether or
     * not the machine implements the wider mode or instruction group. */
    li t3, 0x18c0040              /* UBE, SUM, MXR, SPELP and SDT */
    csrc sstatus, t3
    li t3, 0x3000000fd            /* PMM, CBZE/CBCFE/CBIE, SSE, LPE and FIOM */
    csrc senvcfg, t3
    /* sstatus.FS and VS are exact boot state rather than residue to erase:
     * tarboot hands a kernel to its entry with both fields Dirty, making
     * ordinary floating-point and vector state eager rather than inheriting
     * a lazy-availability policy or unknown initial machine state.  The
     * entered kernel's architecture entry can set the same fields again, but
     * that is too late to make the handoff equivalent: its first instruction
     * must already observe the boot contract.  Set both fields before the
     * lane erasure below so an inherited Off field cannot make that erasure
     * impossible. */
    li t3, 0x6600
    csrs sstatus, t3
    /* The floating-point and vector register lanes are stopped-thread state
     * of the same ownership class as the integer registers erased below.
     * Closing or changing their enablement does not erase data: an Off or
     * narrowed lane still physically carries the replaced machine's bits and
     * becomes observable when the entered kernel publishes its first thread.
     * Use e8m1 at full VLMAX so one byte-element write covers every physical
     * bit of each architectural vector register independent of the machine's
     * VLEN, then return vector control to the exact reset image: e8m1 with
     * tail/mask undisturbed, vl zero, vstart zero and vcsr zero.  Scalar
     * double-width moves cover the complete architectural f register file,
     * with fcsr's rounding and accrued-exception control returned to zero.
     * No thread of the replaced machine survives whose lane this state could
     * still belong to.  vstart must be empty before the first data write: an
     * inherited nonzero element cursor would otherwise make exactly those
     * leading lane bytes escape erasure. */
    csrw vstart, zero
    li t3, -1
    li t4, 0                      /* vtype zero: e8m1, tail/mask undisturbed */
    vsetvl t3, t3, t4
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    vmv.v.x v\n, zero
.endr
    li t3, 0
    vsetvl x0, t3, t3             /* vl zero, vtype zero */
    csrw vstart, zero
    csrw vcsr, zero
.irp n,0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    fmv.d.x f\n, zero
.endr
    csrw fcsr, zero
    /* Tarwin's rv64 profile requires the H extension and runs in HS-mode, so
     * there is no VMXON-like enable to remove.  The residue is instead the
     * replaced kernel's hypervisor control state.  Write hstatus exactly as
     * a 64-bit virtual-supervisor baseline (VSXL = 2) with SPV, SPVP, GVA
     * and every trap, access and endianness control clear: inherited SPV
     * alone would make the entered kernel's first sret continue toward
     * virtual-supervisor state it never installed.  Turn guest second-stage
     * translation and its VMID off, invalidate the replaced machine's guest
     * translations, and clear the delegation, interrupt, counter,
     * environment, state-enable, guest-external, time-delta and
     * interrupt-pending controls before the entered kernel can
     * mistake them for state it installed itself. Numeric state-enable CSR
     * addresses keep this security boundary independent of assembler
     * extension spelling. */
    li t3, 0x200000000
    csrw hstatus, t3
    hfence.vvma zero, zero
    csrw hgatp, zero
    /* HFENCE.VVMA applies only to the VMID current when it executes.  The
     * first fence evicts the outgoing virtual machine's VS-stage entries;
     * this second fence is required independently because installing VMID
     * zero can otherwise expose entries left by an earlier use of that VMID.
     * HFENCE.GVMA does not architecturally guarantee removal from a separate
     * VS-stage translation cache. */
    hfence.vvma zero, zero
    hfence.gvma zero, zero
    csrw hedeleg, zero
    csrw hideleg, zero
    csrw hvip, zero
    csrw hie, zero
    /* hvien, hvictl and hviprio1/2 are the AIA's virtual interrupt enable,
     * trap-injection control and priority policy, machine composition
     * independent of the pending bits already erased.  hvien zero clears
     * every writable enable; bits the architecture makes read-only one are
     * fixed hardware policy rather than residue and are distinguished by the
     * entered kernel's rediscovery proof.  hvictl zero selects no
     * virtual-trap injection; every priority byte zero is representable
     * whether a field is writable or read-only zero.  Numeric addresses keep
     * this boundary independent of assembler AIA extension spelling. */
    csrw 0x608, zero              /* hvien */
    csrw 0x609, zero              /* hvictl */
    csrw 0x646, zero              /* hviprio1 */
    csrw 0x647, zero              /* hviprio2 */
    csrw hcounteren, zero
    csrw henvcfg, zero
    csrw 0x60c, zero              /* hstateen0...3 */
    csrw 0x60d, zero
    csrw 0x60e, zero
    csrw 0x60f, zero
    csrw hgeie, zero
    csrw htimedelta, zero
    /* hscratch is the live hypervisor context-exchange ownership word: a
     * residue still names trap-handler memory of the machine being replaced
     * and becomes live again with the first hypervisor trap after entry.
     * The entered kernel has installed no such context, so zero is the
     * fail-closed boundary until it publishes its own trap composition. */
    csrw hscratch, zero
    /* htval and htinst are the live hypervisor trap-specific evidence bank:
     * the first can still name guest memory or a faulting access of the
     * replaced machine and the second its instruction evidence.  They are not
     * virtual-supervisor bank state erased below and they are not made inert
     * by closing interrupt or delegation control.  No hypervisor trap of the
     * entered kernel has occurred, so exact zero is the boot-equivalent
     * boundary; every later trap is reported through that kernel's own
     * hypervisor composition. */
    csrw htval, zero
    csrw htinst, zero
    /* The virtual-supervisor register bank is dormant machine composition,
     * not per-guest memory that ceased to exist when hypervisor quiesce
     * stopped the last vCPU.  vstvec and the trap-frame words choose or
     * describe a later guest's first exception, vsscratch is that machine's
     * context-exchange ownership word, vsatp names its first-stage root and
     * ASID, vsie/vsip are its interrupt-enable and pending composition,
     * vstimecmp is its architectural timer cursor and vsiselect is the cursor
     * of its indirect interrupt-file window.  A surviving image is not
     * initial machine state: it becomes live again when the entered kernel
     * publishes a virtual machine, exactly like the dormant non-host bank of
     * the other reference architectures.  hvip/hie are already closed above,
     * so no injected or timer interrupt can be delivered while the compare
     * and pending words are erased.  Their write order is the architecture's
     * guest-state publication order.  The exact handoff is the architectural
     * reset image used for a new rv64 vCPU: UXL=2 in vsstatus, translation
     * Bare, no interrupt or trap residue and no timer compare.  Tarwin's
     * admitted machine profile makes the H extension and Sstc mandatory, so
     * these accesses are unconditional rather than feature-probed here. */
    csrw vstimecmp, zero
    csrw vsatp, zero
    csrw vsip, zero
    csrw vstval, zero
    csrw vscause, zero
    csrw vsepc, zero
    csrw vsscratch, zero
    csrw vstvec, zero
    csrw 0x250, zero              /* vsiselect: no inherited indirect cursor */
    csrw vsie, zero
    li t3, 0x200000000            /* UXL = 2: the mandatory 64-bit reset image */
    csrw vsstatus, t3
    /* scounteren is the supervisor half of counter-access policy, distinct
     * from hcounteren's hypervisor half above: its time/cycle/instret grants
     * belong to the kernel being replaced.  Zero fails closed until the
     * entered kernel publishes its own grant. */
    csrw scounteren, zero
    /* The supervisor IMSIC interrupt file is interrupt-execution and
     * message state of the kernel being replaced.  Stop delivery first,
     * erase every enable bit and then erase every pending edge; only after
     * both arrays are empty restore the threshold-one composition in which
     * no valid interrupt identity is below the priority threshold.  Even if
     * a WARL implementation cannot hold eidelivery at zero, that final
     * threshold is independently closed because implemented identities begin
     * at one.
     * rv64 uses only the even-numbered 64-bit array registers.  Indirect
     * array banks above the file's implemented identities need not exist,
     * so a fixed maximum-width sweep could trap.  a3 is therefore the
     * firmware-attested last implemented identity: valid values are 63
     * modulo 64 from 63 through 2047, making the bank count
     * (lastIdentity + 1) / 64.  Refuse an impossible machine fact rather
     * than carry partially erased interrupt state into the next kernel.
     * Each array-loop body retires exactly five instructions. One iteration
     * of each loop is already counted in the copied instruction stream, so
     * retired-instruction evidence adds five per additional bank in each
     * array and remains exact for the same attested
     * width.  Numeric indirect CSR addresses keep the boundary independent
     * of assembler extension spelling, and the admitted Ssaia/IMSIC/APLIC
     * machine profile makes the supervisor file unconditional. */
    li t0, 63
    bltu a3, t0, .Lpredictor_return_landing
    li t0, 2047
    bltu t0, a3, .Lpredictor_return_landing
    andi t0, a3, 63
    li t1, 63
    bne t0, t1, .Lpredictor_return_landing
    srli t5, a3, 6
    addi t5, t5, 1               /* implemented 64-bit bank count */
    li t0, 0x70                   /* eidelivery */
    csrw 0x150, t0                /* siselect */
    csrw 0x151, zero              /* sireg */
    li t0, 0xc0                   /* eie0 */
    mv t4, t5
1:  csrw 0x150, t0
    csrw 0x151, zero
    addi t0, t0, 2
    addi t4, t4, -1
    bnez t4, 1b
    li t0, 0x80                   /* eip0 */
    mv t4, t5
2:  csrw 0x150, t0
    csrw 0x151, zero
    addi t0, t0, 2
    addi t4, t4, -1
    bnez t4, 2b
    li t0, 0x72                   /* eithreshold */
    csrw 0x150, t0
    csrwi 0x151, 1                /* no implemented identity is below one */
    csrw 0x150, zero              /* siselect: no inherited indirect cursor */
    /* sstateen0...3 are the supervisor state-enable boundary.  A nonzero
     * grant can expose custom state, Zcmt's jvt or future extension state
     * which has no sstatus.XS field and which Tarwin does not context-switch.
     * The admitted rv64 machine profile requires these CSRs because every
     * Tarwin hart entry already writes and proves them, so the copied
     * trampoline need not invent a feature probe for a machine that could
     * never have run the kernel being replaced. */
    csrw 0x10c, zero              /* sstateen0...3 */
    csrw 0x10d, zero
    csrw 0x10e, zero
    csrw 0x10f, zero
    csrw satp, zero
    sfence.vma
    /* RISC-V has no predictor-barrier instruction or persistent control
     * register whose value the entered kernel could prove.  Predictions
     * trained by the old system's user and kernel execution would otherwise
     * steer the indirect branch into the entered kernel and its first
     * returns, something a boot through firmware does not carry.  Overwrite
     * the two predictor structures with this trampoline's own bounded
     * history instead.  The counts are the conservative unidentified-model
     * form of the architecture package's train-versioned section 25.8
     * table: 256 iterations of two taken branches for branch history and 64
     * calls never returned from for the return stack.  Every model the
     * train admits either needs no overwrite or is covered by that longest
     * form; models whose indirect-target prediction cannot be overwritten
     * are not admitted.  Each branch-loop iteration retires its jump, its
     * decrement and its loop branch.  Each call-loop iteration links to the
     * decrement rather than returning, so the predicted return address left
     * in the stack is the self-contained tight loop at `.Lpredictor_return_landing`.  No memory,
     * stack or model-specific input is needed, and ra/t5 are cleared with
     * the other integer registers below. */
    li t5, TARWIN_RV64_SOFT_REBOOT_BRANCH_HISTORY
1:  j 2f
2:  addi t5, t5, -1
    bnez t5, 1b
    li t5, TARWIN_RV64_SOFT_REBOOT_RETURN_STACK
3:  jal ra, 5f
.Lpredictor_return_landing:
    j .Lpredictor_return_landing
5:  addi t5, t5, -1
    bnez t5, 3b
    mv t2, a0
    mv a0, a2
    mv ra, zero
    mv sp, zero
    mv gp, zero
    mv tp, zero
    mv t0, zero
    mv t1, zero
    mv a2, zero
    mv a3, zero
    mv a4, zero
    mv a5, zero
    mv a6, zero
    mv a7, zero
    mv s0, zero
    mv s1, zero
    mv s2, zero
    mv s3, zero
    mv s4, zero
    mv s5, zero
    mv s6, zero
    mv s7, zero
    mv s8, zero
    mv s9, zero
    mv s10, zero
    mv s11, zero
    mv t3, zero
    mv t4, zero
    mv t5, zero
    mv t6, zero
    jr t2
.globl tarwin_soft_reboot_trampoline_end
tarwin_soft_reboot_trampoline_end:
.size tarwin_soft_reboot_trampoline, . - tarwin_soft_reboot_trampoline

/* void tarwin_soft_reboot_install(linear, physical): copy the trampoline
 * through `linear` to the reserved page that executes at `physical`.
 * This architecture needs no copy-dependent relocation, so `physical` is
 * not used by the copy routine itself. The instruction stream is then synchronized. */
.balign 4
.globl tarwin_soft_reboot_install
.type tarwin_soft_reboot_install,@function
tarwin_soft_reboot_install:
    .4byte 0x00000017             /* lpad 0 */
    lla t0, tarwin_soft_reboot_trampoline
    lla t1, tarwin_soft_reboot_trampoline_end
1:  lw t3, 0(t0)
    sw t3, 0(a0)
    addi t0, t0, 4
    addi a0, a0, 4
    bltu t0, t1, 1b
    .4byte 0x0000100f             /* fence.i */
    ret
.size tarwin_soft_reboot_install, . - tarwin_soft_reboot_install
