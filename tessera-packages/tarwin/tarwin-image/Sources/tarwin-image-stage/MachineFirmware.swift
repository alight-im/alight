// The rv64 machine-mode stand-in of `tarwin-image-stage --machine-entry`:
// what runs between an emulator's reset and the kernel's entry when no
// supervisor firmware is loaded, and what answers the kernel's SBI calls
// afterwards. It is data assembled here, not source the image build
// compiles, so the staging tool needs no cross toolchain.
//
// Every hart enters at the first word in M-mode (a0 its identifier) and
// opens the supervisor's machine: physical memory protection, trap
// delegation, landing pads, shadow stacks, cache-block operations, the
// timer comparator, counters and state-enable. Hart 0 then enters the
// kernel in S-mode. Every other hart is stopped, in the SBI sense, and
// waits for a machine software interrupt.
//
// SBI calls answered (everything else is SBI_ERR_NOT_SUPPORTED):
//
//   base    get_spec_version, get_impl_id, get_impl_version,
//           probe_extension, get_mvendorid, get_marchid, get_mimpid
//   HSM     hart_start, hart_stop, hart_get_status, hart_suspend (with a
//           CLINT address: the software interrupt that wakes a stopped or
//           suspended hart for firmware delivery is its `msip`)
//   sPI     send_ipi (with the same CLINT: an `msip` reaches M-mode on the
//           target, which clears it and raises that hart's supervisor SSIP)
//   RFNC    remote_fence_i, remote_sfence_vma and remote_sfence_vma_asid
//           (through the same delivery: the receiving hart executes FENCE.I
//           or whole-address-space SFENCE.VMA in M-mode before returning;
//           the broader SFENCE covers every range and ASID, while the
//           hypervisor HFENCE forms remain unsupported because this stand-in
//           exposes no hypervisor guest mode)
//   TIME    set_timer (through the hart's CLINT `mtimecmp`; expiry reaches
//           M-mode, which retires that machine event and raises supervisor
//           STIP before returning)
//   SRST    system_reset (with a test finisher address: shutdown writes its
//           power-down command and cold or warm reboot its reset command)
//
// The stand-in keeps one 64-byte slot per hart at `slotsAt` in its own
// page, for the first `hartLimit` harts; a hart beyond them never runs.

/// A few RV64 instructions, with labels resolved once the code is complete.
struct RvCode {
  enum Fixup { case branch, jump, address }

  private(set) var words: [UInt32] = []
  private var labels: [String: Int] = [:]
  private var fixups: [(at: Int, label: String, kind: Fixup)] = []

  static let zero: UInt32 = 0, t0: UInt32 = 5, t1: UInt32 = 6, t2: UInt32 = 7
  static let a0: UInt32 = 10, a1: UInt32 = 11, a2: UInt32 = 12, a3: UInt32 = 13
  static let a6: UInt32 = 16, a7: UInt32 = 17

  var byteCount: Int { words.count * 4 }

  mutating func label(_ name: String) {
    precondition(labels[name] == nil, "label \(name) defined twice")
    labels[name] = words.count
  }

  mutating func word(_ value: UInt32) { words.append(value) }

  private static func immediate(_ value: Int32) -> UInt32 {
    precondition(value >= -2048 && value < 2048, "immediate \(value) does not fit 12 bits")
    return UInt32(bitPattern: value) & 0xfff
  }

  mutating func lui(_ rd: UInt32, _ upper: UInt32) { word((upper & 0xfffff) << 12 | rd << 7 | 0x37) }
  mutating func addi(_ rd: UInt32, _ rs: UInt32, _ value: Int32) {
    word(Self.immediate(value) << 20 | rs << 15 | rd << 7 | 0x13)
  }
  mutating func andi(_ rd: UInt32, _ rs: UInt32, _ value: Int32) {
    word(Self.immediate(value) << 20 | rs << 15 | 7 << 12 | rd << 7 | 0x13)
  }
  mutating func slli(_ rd: UInt32, _ rs: UInt32, _ shift: UInt32) {
    precondition(shift < 64)
    word(shift << 20 | rs << 15 | 1 << 12 | rd << 7 | 0x13)
  }
  mutating func srli(_ rd: UInt32, _ rs: UInt32, _ shift: UInt32) {
    precondition(shift < 64)
    word(shift << 20 | rs << 15 | 5 << 12 | rd << 7 | 0x13)
  }
  mutating func add(_ rd: UInt32, _ rs1: UInt32, _ rs2: UInt32) {
    word(rs2 << 20 | rs1 << 15 | rd << 7 | 0x33)
  }
  mutating func srl(_ rd: UInt32, _ rs1: UInt32, _ rs2: UInt32) {
    word(rs2 << 20 | rs1 << 15 | 5 << 12 | rd << 7 | 0x33)
  }
  mutating func ld(_ rd: UInt32, _ offset: Int32, _ base: UInt32) {
    word(Self.immediate(offset) << 20 | base << 15 | 3 << 12 | rd << 7 | 0x03)
  }
  mutating func lbu(_ rd: UInt32, _ offset: Int32, _ base: UInt32) {
    word(Self.immediate(offset) << 20 | base << 15 | 4 << 12 | rd << 7 | 0x03)
  }
  private mutating func store(_ rs: UInt32, _ offset: Int32, _ base: UInt32, width: UInt32) {
    let bits = Self.immediate(offset)
    word((bits >> 5) << 25 | rs << 20 | base << 15 | width << 12 | (bits & 31) << 7 | 0x23)
  }
  mutating func sd(_ rs: UInt32, _ offset: Int32, _ base: UInt32) { store(rs, offset, base, width: 3) }
  mutating func sw(_ rs: UInt32, _ offset: Int32, _ base: UInt32) { store(rs, offset, base, width: 2) }
  mutating func sb(_ rs: UInt32, _ offset: Int32, _ base: UInt32) { store(rs, offset, base, width: 0) }
  mutating func fenceI() { word(0x100f) }
  /// Whole-address-space supervisor translation invalidation. TLB contents
  /// are not architectural memory state, so this one instruction is a correct
  /// remote fence for every SBI SFENCE.VMA range and ASID even when it is
  /// broader than the caller's minimum range.
  mutating func sfenceVma() { word(0x1200_0073) }
  /// Full read/write ordering. The firmware uses it around the MMIO interrupt
  /// write that publishes producer memory to another hart.
  mutating func fenceRwRw() { word(3 << 24 | 3 << 20 | 0x0f) }
  /// Read-side ordering after observing a state word and before consuming the
  /// memory that state publication made visible.
  mutating func fenceRR() { word(2 << 24 | 2 << 20 | 0x0f) }
  /// The doubleword LR/SC pair used for HSM state acquisition. LR carries
  /// acquire ordering; a successful SC is the state transition's ownership
  /// edge. AMOSWAP with both orderings publishes the completed transition.
  mutating func lrDAq(_ rd: UInt32, _ base: UInt32) {
    word(2 << 27 | 1 << 26 | base << 15 | 3 << 12 | rd << 7 | 0x2f)
  }
  mutating func scD(_ rd: UInt32, _ rs: UInt32, _ base: UInt32) {
    word(3 << 27 | rs << 20 | base << 15 | 3 << 12 | rd << 7 | 0x2f)
  }
  mutating func amoSwapDAqRl(_ rd: UInt32, _ rs: UInt32, _ base: UInt32) {
    word(1 << 27 | 1 << 26 | 1 << 25 | rs << 20 | base << 15 | 3 << 12 | rd << 7 | 0x2f)
  }

  /// A value of 32 bits, sign-extended as `lui` leaves it.
  mutating func li(_ rd: UInt32, _ value: Int64) {
    precondition(value >= Int64(Int32.min) && value <= Int64(Int32.max), "li \(value)")
    if value >= -2048 && value < 2048 { return addi(rd, Self.zero, Int32(value)) }
    let low = Int32(truncatingIfNeeded: (value & 0xfff) ^ 0x800) - 0x800
    lui(rd, UInt32(truncatingIfNeeded: (value - Int64(low)) >> 12))
    if low != 0 { addi(rd, rd, low) }
  }

  /// Add one unsigned twelve-bit chunk using only positive 12-bit-signed
  /// immediate pieces. Splitting at 2,047 keeps every encoded ADDI positive;
  /// the additions are modulo 2^64, while a chunk never exceeds 4,095 and
  /// therefore has no net carry into the constant's higher chunks.
  private mutating func addChunk(_ rd: UInt32, _ chunk: UInt64) {
    precondition(chunk < 4096)
    var remaining = chunk
    while remaining != 0 {
      let amount = min(remaining, 2047)
      addi(rd, rd, Int32(amount))
      remaining -= amount
    }
  }

  /// A complete 64-bit constant. Small sign-extended 32-bit values keep the
  /// compact LUI/ADDI form above. Larger machine addresses are built as one
  /// four-bit chunk and five twelve-bit chunks, shifting left between them;
  /// the register need not be zero beforehand and no scratch register is
  /// consumed. Physical machine addresses are input evidence, so truncating
  /// or trapping past bit 31 would make valid staging input fail inside the
  /// assembler rather than produce the exact firmware contract.
  mutating func li64(_ rd: UInt32, _ value: UInt64) {
    if value <= UInt64(Int32.max) || value >= UInt64(bitPattern: Int64(Int32.min)) {
      li(rd, Int64(bitPattern: value))
      return
    }
    addi(rd, Self.zero, Int32(value >> 60))
    var position = 48
    while position >= 0 {
      slli(rd, rd, 12)
      addChunk(rd, (value >> UInt64(position)) & 0xfff)
      position -= 12
    }
  }

  // Control and status registers: read-write, read-set, read-clear.
  mutating func csrrw(_ rd: UInt32, _ csr: UInt32, _ rs: UInt32) {
    word(csr << 20 | rs << 15 | 1 << 12 | rd << 7 | 0x73)
  }
  mutating func csrw(_ csr: UInt32, _ rs: UInt32) { csrrw(Self.zero, csr, rs) }
  mutating func csrs(_ csr: UInt32, _ rs: UInt32) { word(csr << 20 | rs << 15 | 2 << 12 | 0x73) }
  mutating func csrc(_ csr: UInt32, _ rs: UInt32) { word(csr << 20 | rs << 15 | 3 << 12 | 0x73) }
  mutating func csrr(_ rd: UInt32, _ csr: UInt32) { word(csr << 20 | 2 << 12 | rd << 7 | 0x73) }

  mutating func mret() { word(0x3020_0073) }
  mutating func wfi() { word(0x1050_0073) }

  private mutating func branch(_ rs1: UInt32, _ rs2: UInt32, _ condition: UInt32, _ label: String) {
    fixups.append((words.count, label, .branch))
    word(rs2 << 20 | rs1 << 15 | condition << 12 | 0x63)
  }
  mutating func beq(_ rs1: UInt32, _ rs2: UInt32, _ label: String) { branch(rs1, rs2, 0, label) }
  mutating func bne(_ rs1: UInt32, _ rs2: UInt32, _ label: String) { branch(rs1, rs2, 1, label) }
  mutating func bltu(_ rs1: UInt32, _ rs2: UInt32, _ label: String) { branch(rs1, rs2, 6, label) }
  mutating func bgeu(_ rs1: UInt32, _ rs2: UInt32, _ label: String) { branch(rs1, rs2, 7, label) }
  mutating func beqz(_ rs: UInt32, _ label: String) { beq(rs, Self.zero, label) }
  mutating func bnez(_ rs: UInt32, _ label: String) { bne(rs, Self.zero, label) }
  mutating func j(_ label: String) {
    fixups.append((words.count, label, .jump))
    word(0x6f)
  }
  /// The address of `label`, relative to this instruction.
  mutating func la(_ rd: UInt32, _ label: String) {
    fixups.append((words.count, label, .address))
    word(rd << 7 | 0x17)
    word(rd << 15 | rd << 7 | 0x13)
  }

  /// The code with every label reference filled in. `extra` names places
  /// outside the code, as byte offsets from its first word.
  func resolved(extra: [String: Int] = [:]) -> [UInt32] {
    var result = words
    for fixup in fixups {
      let target: Int
      if let index = labels[fixup.label] {
        target = index * 4
      } else if let offset = extra[fixup.label] {
        target = offset
      } else {
        preconditionFailure("label \(fixup.label) is not defined")
      }
      let distance = target - fixup.at * 4
      let bits = UInt32(truncatingIfNeeded: distance)
      switch fixup.kind {
      case .branch:
        precondition(distance >= -4096 && distance < 4096 && distance & 1 == 0)
        result[fixup.at] |=
          (bits >> 12 & 1) << 31 | (bits >> 5 & 0x3f) << 25 | (bits >> 1 & 0xf) << 8
          | (bits >> 11 & 1) << 7
      case .jump:
        precondition(distance >= -(1 << 20) && distance < 1 << 20 && distance & 1 == 0)
        result[fixup.at] |=
          (bits >> 20 & 1) << 31 | (bits >> 1 & 0x3ff) << 21 | (bits >> 11 & 1) << 20
          | (bits >> 12 & 0xff) << 12
      case .address:
        let low = Int32(truncatingIfNeeded: (distance & 0xfff) ^ 0x800) - 0x800
        result[fixup.at] |= UInt32(truncatingIfNeeded: (distance - Int(low)) >> 12) << 12
        result[fixup.at + 1] |= (UInt32(bitPattern: low) & 0xfff) << 20
      }
    }
    return result
  }
}

/// The machine-mode stand-in, as the words placed at the start of the
/// staged image.
struct MachineFirmware {
  /// Byte offset in the stand-in's page of its per-hart slots.
  static let slotsAt = 0xc00
  static let slotBytes = 64
  /// Harts the stand-in keeps a slot for.
  static let hartLimit = (4096 - slotsAt) / slotBytes

  /// The inclusive start and exclusive end of the physical RAM the staged
  /// machine actually has. HSM cannot call a start or resume address outside
  /// that extent valid merely because it fits in a 64-bit register.
  var memoryStart, memoryEnd: UInt64
  /// Address of a SiFive test finisher, for SBI system reset.
  var reset: UInt64?
  /// Address of a CLINT (`msip` of hart h at 4 * h), for SBI HSM.
  var clint: UInt64?

  // A slot: the hart's state, the start address and opaque word of a
  // pending start, one byte each of pending supervisor-IPI, remote-FENCE.I
  // and remote-SFENCE.VMA evidence, and the registers the trap handler borrows.
  private enum Slot {
    static let state: Int32 = 0
    static let start: Int32 = 8
    static let opaque: Int32 = 16
    static let savedT0: Int32 = 24
    static let savedT1: Int32 = 32
    static let savedA3: Int32 = 40
    static let ipi: Int32 = 48
    static let instructionFence: Int32 = 49
    static let addressFence: Int32 = 50
    static let savedA2: Int32 = 56
  }
  // The state word is the SBI hart state plus one; zero is "no such hart".
  private enum State {
    static let started: Int64 = 1
    static let stopped: Int64 = 2
    static let startPending: Int64 = 3
    static let suspended: Int64 = 5
    /// Firmware-internal ownership of a start transition. It is never one of
    /// the architectural states: status publication maps it to START_PENDING,
    /// and the waiting hart cannot consume half-written start operands because
    /// it still waits for the exact public START_PENDING value.
    static let starting: Int64 = 100
  }
  private enum Extension {
    static let base: Int64 = 0x10
    static let hsm: Int64 = 0x48_534d
    static let ipi: Int64 = 0x73_5049
    static let rfence: Int64 = 0x5246_4e43
    static let time: Int64 = 0x5449_4d45
    static let reset: Int64 = 0x5352_5354
  }
  private enum Failure {
    static let notSupported: Int64 = -2
    static let invalidParameter: Int64 = -3
    static let invalidAddress: Int64 = -5
    static let alreadyAvailable: Int64 = -6
  }
  private enum Register {
    static let mstatus: UInt32 = 0x300, medeleg: UInt32 = 0x302, mideleg: UInt32 = 0x303
    static let mie: UInt32 = 0x304, mtvec: UInt32 = 0x305, mcounteren: UInt32 = 0x306
    static let menvcfg: UInt32 = 0x30a, mstateen0: UInt32 = 0x30c, mscratch: UInt32 = 0x340
    static let mepc: UInt32 = 0x341, mcause: UInt32 = 0x342, mip: UInt32 = 0x344, satp: UInt32 = 0x180
    static let pmpcfg0: UInt32 = 0x3a0, pmpaddr0: UInt32 = 0x3b0
    static let mvendorid: UInt32 = 0xf11, marchid: UInt32 = 0xf12, mimpid: UInt32 = 0xf13
    static let mhartid: UInt32 = 0xf14
  }

  /// The stand-in's code. `supervisorEntry` is appended by the caller at
  /// the label `supervisor`: the first instruction hart 0 runs in S-mode.
  func assemble(supervisorEntry: (inout RvCode) -> Void) -> [UInt32] {
    typealias R = RvCode
    typealias C = Register
    var code = RvCode()
    // Machine input addresses live in the stand-in's data words rather than
    // in variable-length immediate streams. That keeps worst-case full-width
    // firmware input inside the fixed page instead of making code generation
    // depend on how many nonzero chunks an address happened to have.
    func machineConstant(_ rd: UInt32, _ label: String) {
      code.la(rd, label)
      code.ld(rd, 0, rd)
    }

    // The CLINT's doubleword timer comparator of this hart in `a3`, with
    // t1 as its scratch register. The comparator base is 0x4000 bytes into
    // the device and each hart's register is eight bytes above the previous
    // one, matching the same architectural CLINT statement as `msip`.
    func timerCompareAddress() {
      code.csrr(R.a3, C.mhartid)
      code.slli(R.a3, R.a3, 3)
      machineConstant(R.t1, "machine-clint-value")
      code.add(R.a3, R.a3, R.t1)
      code.li(R.t1, 0x4000)
      code.add(R.a3, R.a3, R.t1)
    }

    // The CLINT's doubleword time counter in `a3`, with t1 as its scratch
    // register. In the SiFive-compatible register map the counter is a
    // single register at 0xbff8, separate from the per-hart comparator
    // stride.
    func timeAddress() {
      machineConstant(R.a3, "machine-clint-value")
      code.li(R.t1, 0xbff8)
      code.add(R.a3, R.a3, R.t1)
    }

    // Retire one machine-timer event and publish its supervisor evidence.
    // The comparator is moved infinitely far into the future because MTIP is
    // level evidence of `mtimecmp <= mtime`: merely setting STIP while the
    // comparator remains expired would make the machine event immediately
    // repeat after MRET. STIP is the timer bit SBI delegates to the
    // supervisor; it remains pending there until the supervisor clears or
    // reprograms it.
    func retireMachineTimerAsSupervisorTimer() {
      timerCompareAddress()
      code.li(R.t1, -1)
      code.sd(R.t1, 0, R.a3)
      code.li(R.t1, 0x20)
      code.csrs(C.mip, R.t1)
    }

    // Every hart: the supervisor's machine. A reset leaves satp as it was;
    // the kernel is entered untranslated.
    code.csrw(C.satp, R.zero)
    code.li(R.t0, -1)
    code.csrw(C.pmpaddr0, R.t0)
    code.li(R.t0, 0x1f)
    code.csrw(C.pmpcfg0, R.t0)
    code.li(R.t0, 0x4b1ff)
    code.csrw(C.medeleg, R.t0)
    code.li(R.t0, 0x222)
    code.csrw(C.mideleg, R.t0)
    // menvcfg: LPE, SSE, CBIE, CBCFE, CBZE; then STCE, the supervisor's
    // own timer comparator (Sstc).
    code.li(R.t0, 0xfc)
    code.csrs(C.menvcfg, R.t0)
    code.li(R.t0, 1)
    code.slli(R.t0, R.t0, 63)
    code.csrs(C.menvcfg, R.t0)
    // mstatus: previous privilege S, floating point and vectors on.
    code.li(R.t0, 0x1800)
    code.csrc(C.mstatus, R.t0)
    code.li(R.t0, 0x6e00)
    code.csrs(C.mstatus, R.t0)
    code.li(R.t0, -1)
    code.csrw(C.mcounteren, R.t0)
    code.csrw(C.mstateen0, R.t0)
    code.csrw(C.mie, R.zero)
    code.la(R.t0, "handler")
    code.csrw(C.mtvec, R.t0)
    // mscratch names the hart's slot from here on.
    code.csrr(R.t0, C.mhartid)
    code.li(R.t1, Int64(Self.hartLimit))
    code.bgeu(R.t0, R.t1, "dead")
    code.slli(R.t1, R.t0, 6)
    code.la(R.t2, "slots")
    code.add(R.t2, R.t2, R.t1)
    code.csrw(C.mscratch, R.t2)
    if clint != nil {
      // MTIMECMP is unknown after machine reset. Before any hart enables
      // MTIE, put its own comparator into the architectural infinite future;
      // otherwise reset residue rather than a supervisor's set_timer call
      // could manufacture the first timer interrupt.
      timerCompareAddress()
      code.li(R.t1, -1)
      code.sd(R.t1, 0, R.a3)
    }
    code.bnez(R.t0, "park")
    code.li(R.t1, State.started)
    code.sd(R.t1, Slot.state, R.t2)
    if clint != nil {
      // A running hart receives the machine software interrupt that carries
      // an IPI and the machine timer interrupt that carries timer expiry to
      // its M-mode handler. A stopped hart uses only the software interrupt
      // to end its wait, with machine interrupts not taken in mstatus.
      code.li(R.t1, 0x88)
      code.csrw(C.mie, R.t1)
    }
    code.la(R.t0, "supervisor")
    code.csrw(C.mepc, R.t0)
    code.mret()

    // A stopped hart. Machine interrupts are off in mstatus, so the
    // software interrupt only ends the wait; a start is pending when the
    // slot says so.
    code.label("park")
    code.csrr(R.t2, C.mscratch)
    code.li(R.t1, State.stopped)
    code.sd(R.t1, Slot.state, R.t2)
    if clint != nil {
      code.li(R.t1, 8)
      code.csrw(C.mie, R.t1)
      code.label("wait")
      code.wfi()
      // Every wake clears this hart's msip before examining why it woke. If
      // the wake carried an IPI rather than a start, convert that mark into
      // the hart's pending SSIP even while it remains stopped: the interrupt
      // is then architectural hart state and is still pending when a later
      // hart_start enters the supervisor. Without this consumption a stopped
      // hart's uncleared msip would merely wake every following WFI at once.
      code.csrr(R.t0, C.mhartid)
      code.slli(R.t0, R.t0, 2)
      machineConstant(R.t1, "machine-clint-value")
      code.add(R.t0, R.t0, R.t1)
      code.sw(R.zero, 0, R.t0)
      // The interrupt is only the delivery edge. Order its observation before
      // reading the producer's event bytes and state word.
      code.fenceRwRw()
      code.lbu(R.t1, Slot.ipi, R.t2)
      code.beqz(R.t1, "wait-no-ipi")
      code.sb(R.zero, Slot.ipi, R.t2)
      code.li(R.t1, 2)
      code.csrs(C.mip, R.t1)
      code.label("wait-no-ipi")
      code.lbu(R.t1, Slot.instructionFence, R.t2)
      code.beqz(R.t1, "wait-no-fence")
      code.sb(R.zero, Slot.instructionFence, R.t2)
      code.fenceI()
      code.label("wait-no-fence")
      code.lbu(R.t1, Slot.addressFence, R.t2)
      code.beqz(R.t1, "wait-no-address-fence")
      code.sb(R.zero, Slot.addressFence, R.t2)
      code.sfenceVma()
      code.label("wait-no-address-fence")
      code.ld(R.t1, Slot.state, R.t2)
      code.li(R.t0, State.startPending)
      code.bne(R.t1, R.t0, "wait")
      // START_PENDING is the release edge that publishes the start address
      // and opaque word; consume neither operand before this read-side fence.
      code.fenceRR()
      // Non-retentive suspend resumes through exactly the hart-start entry
      // discipline: start and opaque are already in the slot, t2 names the
      // slot, satp is cleared and a0/a1 are the architectural pair.
      code.label("enter-started")
      code.li(R.t1, State.started)
      code.sd(R.t1, Slot.state, R.t2)
      code.ld(R.t0, Slot.start, R.t2)
      code.csrw(C.mepc, R.t0)
      // S-mode, its interrupts off. M-mode software and timer interrupts
      // remain in mie: they are the firmware's IPI and timer delivery
      // mechanisms while the hart runs, not interrupt evidence the
      // supervisor ever sees directly.
      code.li(R.t0, 0x1882)
      code.csrc(C.mstatus, R.t0)
      code.li(R.t0, 0x800)
      code.csrs(C.mstatus, R.t0)
      code.csrw(C.satp, R.zero)
      code.li(R.t1, 0x88)
      code.csrw(C.mie, R.t1)
      code.csrr(R.a0, C.mhartid)
      code.ld(R.a1, Slot.opaque, R.t2)
      code.mret()
    }
    code.label("dead")
    code.wfi()
    code.j("dead")

    // Traps. A supervisor's environment call, the CLINT software interrupt
    // that carries an IPI or remote fence, and the CLINT timer interrupt are
    // answered; t0 names the slot and the other scratch registers are
    // restored on return.
    while code.byteCount % 4 != 0 { code.word(0) }
    code.label("handler")
    code.csrrw(R.t0, C.mscratch, R.t0)
    code.sd(R.t1, Slot.savedT1, R.t0)
    code.csrrw(R.t1, C.mscratch, R.t0)
    code.sd(R.t1, Slot.savedT0, R.t0)
    code.sd(R.a2, Slot.savedA2, R.t0)
    code.sd(R.a3, Slot.savedA3, R.t0)
    code.csrr(R.t1, C.mcause)
    if clint != nil {
      code.li64(R.a3, 0x8000_0000_0000_0003)
      code.beq(R.t1, R.a3, "machine-software")
      code.li64(R.a3, 0x8000_0000_0000_0007)
      code.beq(R.t1, R.a3, "machine-timer")
    }
    code.addi(R.t1, R.t1, -9)
    code.bnez(R.t1, "dead")
    code.csrr(R.t1, C.mepc)
    code.addi(R.t1, R.t1, 4)
    code.csrw(C.mepc, R.t1)
    code.li(R.t1, Extension.base)
    code.beq(R.a7, R.t1, "base")
    if clint != nil {
      code.li(R.t1, Extension.hsm)
      code.beq(R.a7, R.t1, "hsm")
      code.li(R.t1, Extension.ipi)
      code.beq(R.a7, R.t1, "ipi")
      code.li(R.t1, Extension.rfence)
      code.beq(R.a7, R.t1, "rfence")
      code.li(R.t1, Extension.time)
      code.beq(R.a7, R.t1, "time")
    }
    if reset != nil {
      code.li(R.t1, Extension.reset)
      code.beq(R.a7, R.t1, "reset")
    }
    code.label("unsupported")
    code.li(R.a0, Failure.notSupported)
    code.label("return")
    code.ld(R.a2, Slot.savedA2, R.t0)
    code.ld(R.a3, Slot.savedA3, R.t0)
    code.ld(R.t1, Slot.savedT1, R.t0)
    code.ld(R.t0, Slot.savedT0, R.t0)
    code.mret()
    code.label("invalid")
    code.li(R.a0, Failure.invalidParameter)
    code.j("return")
    code.label("invalid-address")
    code.li(R.a0, Failure.invalidAddress)
    code.j("return")

    code.label("base")
    code.beqz(R.a6, "base-spec-version")
    code.li(R.t1, 1)
    code.beq(R.a6, R.t1, "base-implementation-id")
    code.li(R.t1, 2)
    code.beq(R.a6, R.t1, "base-implementation-version")
    code.li(R.t1, 3)
    code.beq(R.a6, R.t1, "probe")
    code.li(R.t1, 4)
    code.beq(R.a6, R.t1, "base-mvendorid")
    code.li(R.t1, 5)
    code.beq(R.a6, R.t1, "base-marchid")
    code.li(R.t1, 6)
    code.bne(R.a6, R.t1, "unsupported")
    code.csrr(R.a1, C.mimpid)
    code.li(R.a0, 0)
    code.j("return")
    code.label("base-spec-version")
    code.li(R.a1, 0x200_0000)  // SBI 2.0
    code.li(R.a0, 0)
    code.j("return")
    code.label("base-implementation-id")
    // The stand-in is neither OpenSBI nor one of the small registered legacy
    // implementation identities. Its implementation-specific high ASCII
    // identity is `TSBI`; version one is this exact call set.
    code.li(R.a1, 0x5453_4249)
    code.li(R.a0, 0)
    code.j("return")
    code.label("base-implementation-version")
    code.li(R.a1, 1)
    code.li(R.a0, 0)
    code.j("return")
    code.label("base-mvendorid")
    code.csrr(R.a1, C.mvendorid)
    code.li(R.a0, 0)
    code.j("return")
    code.label("base-marchid")
    code.csrr(R.a1, C.marchid)
    code.li(R.a0, 0)
    code.j("return")
    code.label("probe")
    code.li(R.t1, Extension.base)
    code.beq(R.a0, R.t1, "probed")
    if clint != nil {
      code.li(R.t1, Extension.hsm)
      code.beq(R.a0, R.t1, "probed")
      code.li(R.t1, Extension.ipi)
      code.beq(R.a0, R.t1, "probed")
      code.li(R.t1, Extension.rfence)
      code.beq(R.a0, R.t1, "probed")
      code.li(R.t1, Extension.time)
      code.beq(R.a0, R.t1, "probed")
    }
    if reset != nil {
      code.li(R.t1, Extension.reset)
      code.beq(R.a0, R.t1, "probed")
    }
    code.li(R.a1, 0)
    code.li(R.a0, 0)
    code.j("return")
    code.label("probed")
    code.li(R.a1, 1)
    code.li(R.a0, 0)
    code.j("return")

    if clint != nil {
      // A machine software interrupt is delivery evidence, not an SBI call.
      // The target hart clears its own msip so the interrupt does not repeat,
      // then turns one pending firmware IPI mark into its own SSIP. Multiple
      // sends to one hart coalesce exactly as pending interrupt bits do.
      code.label("machine-software")
      code.csrr(R.a3, C.mhartid)
      code.slli(R.a3, R.a3, 2)
      machineConstant(R.t1, "machine-clint-value")
      code.add(R.a3, R.a3, R.t1)
      code.sw(R.zero, 0, R.a3)
      code.fenceRwRw()
      code.lbu(R.t1, Slot.ipi, R.t0)
      code.beqz(R.t1, "machine-no-ipi")
      code.sb(R.zero, Slot.ipi, R.t0)
      code.li(R.t1, 2)
      code.csrs(C.mip, R.t1)
      code.label("machine-no-ipi")
      code.lbu(R.t1, Slot.instructionFence, R.t0)
      code.beqz(R.t1, "machine-no-instruction-fence")
      code.sb(R.zero, Slot.instructionFence, R.t0)
      code.fenceI()
      code.label("machine-no-instruction-fence")
      code.lbu(R.t1, Slot.addressFence, R.t0)
      code.beqz(R.t1, "return")
      code.sb(R.zero, Slot.addressFence, R.t0)
      code.sfenceVma()
      code.j("return")

      // A machine timer interrupt is expiry evidence, not an SBI call.
      // Retire the level comparator evidence before publishing STIP; otherwise
      // returning with MTIE still enabled would repeatedly spend the hart in
      // this handler instead of letting the supervisor consume its interrupt.
      code.label("machine-timer")
      retireMachineTimerAsSupervisorTimer()
      code.j("return")

      // set_timer(a0 stime_value). The comparator is absolute machine time;
      // writing UINT64_MAX is the architectural infinitely-future cancellation
      // form. SBI requires a future replacement deadline to clear the older
      // supervisor pending bit, while a present-or-past deadline must leave
      // whatever timer evidence is already pending for the machine expiry
      // path to publish. Programming precedes the comparison so a concurrent
      // observer never sees the old comparator as the call's result.
      code.label("time")
      code.bnez(R.a6, "unsupported")
      timerCompareAddress()
      code.sd(R.a0, 0, R.a3)
      timeAddress()
      code.ld(R.t0, 0, R.a3)
      code.bgeu(R.t0, R.a0, "time-success")
      code.li(R.t1, 0x20)
      code.csrc(C.mip, R.t1)
      code.label("time-success")
      code.li(R.a1, 0)
      code.li(R.a0, 0)
      code.j("return")

      // send_ipi(a0 hart_mask, a1 hart_mask_base). Validate every selected
      // hart before any msip is written, so an invalid call sends no partial
      // interruption. A base of all ones is the architectural all-harts form;
      // it is equivalent here to a mask of ones at base zero. The delivery
      // pass still bounds every target because the all-harts mask names bits
      // beyond the stand-in's slots as well as the harts it has.
      code.label("ipi")
      code.bnez(R.a6, "unsupported")
      code.li(R.t1, -1)
      code.bne(R.a1, R.t1, "ipi-explicit-base")
      code.addi(R.a1, R.zero, 0)
      code.addi(R.a0, R.zero, -1)
      code.j("ipi-deliver-start")
      code.label("ipi-explicit-base")
      code.li(R.t1, Int64(Self.hartLimit))
      code.bgeu(R.a1, R.t1, "ipi-high-base")
      code.addi(R.a2, R.zero, 0)
      code.label("ipi-validate")
      code.srl(R.a3, R.a0, R.a2)
      code.andi(R.a3, R.a3, 1)
      code.beqz(R.a3, "ipi-validate-next")
      code.add(R.a3, R.a1, R.a2)
      code.li(R.t1, Int64(Self.hartLimit))
      code.bgeu(R.a3, R.t1, "invalid")
      code.slli(R.t1, R.a3, 6)
      code.la(R.a3, "slots")
      code.add(R.t1, R.t1, R.a3)
      code.ld(R.a3, Slot.state, R.t1)
      code.beqz(R.a3, "invalid")
      code.label("ipi-validate-next")
      code.addi(R.a2, R.a2, 1)
      code.li(R.t1, 64)
      code.bne(R.a2, R.t1, "ipi-validate")
      code.j("ipi-deliver-start")
      code.label("ipi-high-base")
      code.bnez(R.a0, "invalid")
      code.j("ipi-success")

      code.label("ipi-deliver-start")
      code.add(R.a3, R.a0, R.zero)
      code.addi(R.a2, R.zero, 0)
      code.label("ipi-deliver")
      code.andi(R.t1, R.a3, 1)
      code.beqz(R.t1, "ipi-deliver-next")
      code.add(R.t1, R.a1, R.a2)
      code.li(R.a0, Int64(Self.hartLimit))
      code.bgeu(R.t1, R.a0, "ipi-deliver-next")
      code.slli(R.t1, R.t1, 6)
      code.la(R.a0, "slots")
      code.add(R.t1, R.t1, R.a0)
      code.ld(R.a0, Slot.state, R.t1)
      code.beqz(R.a0, "ipi-deliver-next")
      code.li(R.a0, 1)
      code.sb(R.a0, Slot.ipi, R.t1)
      // The event byte is the message and msip only its delivery edge.
      code.fenceRwRw()
      code.add(R.t1, R.a1, R.a2)
      code.slli(R.t1, R.t1, 2)
      machineConstant(R.a0, "machine-clint-value")
      code.add(R.t1, R.t1, R.a0)
      code.li(R.a0, 1)
      code.sw(R.a0, 0, R.t1)
      code.label("ipi-deliver-next")
      code.srli(R.a3, R.a3, 1)
      code.addi(R.a2, R.a2, 1)
      code.li(R.t1, 64)
      code.bne(R.a2, R.t1, "ipi-deliver")
      code.label("ipi-success")
      code.li(R.a0, 0)
      code.j("return")

      // remote_fence_i, remote_sfence_vma and remote_sfence_vma_asid have
      // the same hart-list contract and the same no-partial-delivery evidence
      // as send_ipi. Their event bytes are distinct from the IPI byte and
      // from one another, so one kind of request never overwrites the other
      // when a target has several kinds of delivery outstanding. The SFENCE
      // forms deliberately execute the whole-address-space instruction: TLB
      // invalidation has no architectural memory contents to overwrite, and
      // that broader fence covers every supplied range and ASID without
      // trusting a virtual-address encoding in M-mode.
      code.label("rfence")
      code.li(R.t1, 3)
      code.bgeu(R.a6, R.t1, "unsupported")
      code.li(R.t1, -1)
      code.bne(R.a1, R.t1, "rfence-explicit-base")
      code.addi(R.a1, R.zero, 0)
      code.addi(R.a0, R.zero, -1)
      code.j("rfence-deliver-start")
      code.label("rfence-explicit-base")
      code.li(R.t1, Int64(Self.hartLimit))
      code.bgeu(R.a1, R.t1, "rfence-high-base")
      code.addi(R.a2, R.zero, 0)
      code.label("rfence-validate")
      code.srl(R.a3, R.a0, R.a2)
      code.andi(R.a3, R.a3, 1)
      code.beqz(R.a3, "rfence-validate-next")
      code.add(R.a3, R.a1, R.a2)
      code.li(R.t1, Int64(Self.hartLimit))
      code.bgeu(R.a3, R.t1, "invalid")
      code.slli(R.t1, R.a3, 6)
      code.la(R.a3, "slots")
      code.add(R.t1, R.t1, R.a3)
      code.ld(R.a3, Slot.state, R.t1)
      code.beqz(R.a3, "invalid")
      code.label("rfence-validate-next")
      code.addi(R.a2, R.a2, 1)
      code.li(R.t1, 64)
      code.bne(R.a2, R.t1, "rfence-validate")
      code.j("rfence-deliver-start")
      code.label("rfence-high-base")
      code.bnez(R.a0, "invalid")
      code.j("rfence-success")

      code.label("rfence-deliver-start")
      code.add(R.a3, R.a0, R.zero)
      code.addi(R.a2, R.zero, 0)
      code.label("rfence-deliver")
      code.andi(R.t1, R.a3, 1)
      code.beqz(R.t1, "rfence-deliver-next")
      code.add(R.t1, R.a1, R.a2)
      code.li(R.a0, Int64(Self.hartLimit))
      code.bgeu(R.t1, R.a0, "rfence-deliver-next")
      code.slli(R.t1, R.t1, 6)
      code.la(R.a0, "slots")
      code.add(R.t1, R.t1, R.a0)
      code.ld(R.a0, Slot.state, R.t1)
      code.beqz(R.a0, "rfence-deliver-next")
      code.li(R.a0, 1)
      code.beqz(R.a6, "rfence-store-instruction-mark")
      code.sb(R.a0, Slot.addressFence, R.t1)
      code.j("rfence-mark-published")
      code.label("rfence-store-instruction-mark")
      code.sb(R.a0, Slot.instructionFence, R.t1)
      code.label("rfence-mark-published")
      // The event byte is the message and msip only its delivery edge.
      code.fenceRwRw()
      code.add(R.t1, R.a1, R.a2)
      code.slli(R.t1, R.t1, 2)
      machineConstant(R.a0, "machine-clint-value")
      code.add(R.t1, R.t1, R.a0)
      code.li(R.a0, 1)
      code.sw(R.a0, 0, R.t1)
      code.label("rfence-deliver-next")
      code.srli(R.a3, R.a3, 1)
      code.addi(R.a2, R.a2, 1)
      code.li(R.t1, 64)
      code.bne(R.a2, R.t1, "rfence-deliver")
      code.label("rfence-success")
      code.li(R.a0, 0)
      code.j("return")

      code.label("hsm")
      code.beqz(R.a6, "start")
      code.li(R.t1, 2)
      code.beq(R.a6, R.t1, "status")
      code.li(R.t1, 3)
      code.beq(R.a6, R.t1, "suspend")
      code.li(R.t1, 1)
      code.bne(R.a6, R.t1, "unsupported")
      // hart_stop does not return: the hart waits to be started again.
      code.j("park")

      // hart_suspend(a0 uint32 type, a1 resume address, a2 opaque). The
      // stand-in implements the two default states and rejects every reserved
      // or platform-specific value. Both waits use the architectural WFI wake
      // rule rather than polling: machine software carries the firmware's own
      // events, while the supervisor software, timer and external pending
      // bits are also enabled in mie so an already-architectural interrupt
      // ends the suspended wait even though it remains delegated to S-mode.
      code.label("suspend")
      code.slli(R.a0, R.a0, 32)
      code.srli(R.a0, R.a0, 32)
      code.beqz(R.a0, "suspend-retentive")
      code.li(R.t1, 1)
      code.slli(R.t1, R.t1, 31)
      code.beq(R.a0, R.t1, "suspend-nonretentive")
      code.j("invalid")

      code.label("suspend-retentive")
      code.li(R.t1, State.suspended)
      code.sd(R.t1, Slot.state, R.t0)
      code.li(R.t1, 0x2aa)
      code.csrw(C.mie, R.t1)
      code.label("suspend-retentive-wait")
      code.wfi()
      // WFI may legally be a NOP or wake for an implementation-specific
      // reason. Suspend ends only once one locally enabled interrupt bit is
      // actually pending; otherwise the hart re-enters the wait.
      code.csrr(R.t1, C.mip)
      code.andi(R.t1, R.t1, 0x2aa)
      code.beqz(R.t1, "suspend-retentive-wait")
      code.csrr(R.a3, C.mhartid)
      code.slli(R.a3, R.a3, 2)
      machineConstant(R.t1, "machine-clint-value")
      code.add(R.a3, R.a3, R.t1)
      code.sw(R.zero, 0, R.a3)
      code.fenceRwRw()
      // A suspended hart wakes on the machine-timer level too. Retire that
      // comparator exactly as the trapped running-hart path does, publishing
      // the corresponding supervisor timer bit before the suspended wait ends.
      code.csrr(R.a3, C.mip)
      code.andi(R.a3, R.a3, 0x80)
      code.beqz(R.a3, "suspend-retentive-no-machine-timer")
      retireMachineTimerAsSupervisorTimer()
      code.label("suspend-retentive-no-machine-timer")
      code.lbu(R.t1, Slot.ipi, R.t0)
      code.beqz(R.t1, "suspend-retentive-no-ipi")
      code.sb(R.zero, Slot.ipi, R.t0)
      code.li(R.t1, 2)
      code.csrs(C.mip, R.t1)
      code.label("suspend-retentive-no-ipi")
      code.lbu(R.t1, Slot.instructionFence, R.t0)
      code.beqz(R.t1, "suspend-retentive-no-fence")
      code.sb(R.zero, Slot.instructionFence, R.t0)
      code.fenceI()
      code.label("suspend-retentive-no-fence")
      code.lbu(R.t1, Slot.addressFence, R.t0)
      code.beqz(R.t1, "suspend-retentive-no-address-fence")
      code.sb(R.zero, Slot.addressFence, R.t0)
      code.sfenceVma()
      code.label("suspend-retentive-no-address-fence")
      code.li(R.t1, State.started)
      code.sd(R.t1, Slot.state, R.t0)
      code.li(R.t1, 0x88)
      code.csrw(C.mie, R.t1)
      code.li(R.a1, 0)
      code.li(R.a0, 0)
      code.j("return")

      // Non-retentive suspend discards this trap-frame continuation. On any
      // wake it resumes at the supplied physical address through the same
      // satp-off, interrupts-off register state as hart_start. The address is
      // architectural input only in this form; retentive suspend ignores it
      // exactly as the specification requires.
      code.label("suspend-nonretentive")
      machineConstant(R.t1, "machine-memory-start")
      code.bltu(R.a1, R.t1, "invalid-address")
      machineConstant(R.t1, "machine-memory-end")
      code.bgeu(R.a1, R.t1, "invalid-address")
      code.sd(R.a1, Slot.start, R.t0)
      code.sd(R.a2, Slot.opaque, R.t0)
      code.li(R.t1, State.suspended)
      code.sd(R.t1, Slot.state, R.t0)
      code.li(R.t1, 0x2aa)
      code.csrw(C.mie, R.t1)
      code.label("suspend-nonretentive-wait")
      code.wfi()
      code.csrr(R.t1, C.mip)
      code.andi(R.t1, R.t1, 0x2aa)
      code.beqz(R.t1, "suspend-nonretentive-wait")
      code.csrr(R.a3, C.mhartid)
      code.slli(R.a3, R.a3, 2)
      machineConstant(R.t1, "machine-clint-value")
      code.add(R.a3, R.a3, R.t1)
      code.sw(R.zero, 0, R.a3)
      code.fenceRwRw()
      code.csrr(R.a3, C.mip)
      code.andi(R.a3, R.a3, 0x80)
      code.beqz(R.a3, "suspend-nonretentive-no-machine-timer")
      retireMachineTimerAsSupervisorTimer()
      code.label("suspend-nonretentive-no-machine-timer")
      code.lbu(R.t1, Slot.ipi, R.t0)
      code.beqz(R.t1, "suspend-nonretentive-no-ipi")
      code.sb(R.zero, Slot.ipi, R.t0)
      code.li(R.t1, 2)
      code.csrs(C.mip, R.t1)
      code.label("suspend-nonretentive-no-ipi")
      code.lbu(R.t1, Slot.instructionFence, R.t0)
      code.beqz(R.t1, "suspend-nonretentive-no-fence")
      code.sb(R.zero, Slot.instructionFence, R.t0)
      code.fenceI()
      code.label("suspend-nonretentive-no-fence")
      code.lbu(R.t1, Slot.addressFence, R.t0)
      code.beqz(R.t1, "suspend-nonretentive-no-address-fence")
      code.sb(R.zero, Slot.addressFence, R.t0)
      code.sfenceVma()
      code.label("suspend-nonretentive-no-address-fence")
      code.li(R.t1, 0x88)
      code.csrw(C.mie, R.t1)
      code.add(R.t2, R.t0, R.zero)
      code.j("enter-started")

      code.label("status")
      code.li(R.t1, Int64(Self.hartLimit))
      code.bgeu(R.a0, R.t1, "invalid")
      code.slli(R.t1, R.a0, 6)
      code.la(R.a1, "slots")
      code.add(R.t1, R.t1, R.a1)
      code.ld(R.a1, Slot.state, R.t1)
      code.beqz(R.a1, "invalid")
      // The internal transition-ownership word is the start operation in
      // progress. No architectural observer may learn an implementation
      // number: for status it is exactly START_PENDING.
      code.li(R.t1, State.starting)
      code.bgeu(R.a1, R.t1, "status-starting")
      code.label("status-decode")
      code.addi(R.a1, R.a1, -1)
      code.li(R.a0, 0)
      code.j("return")
      code.label("status-starting")
      code.li(R.a1, State.startPending)
      code.j("status-decode")

      // hart_start(a0 hart, a1 address, a2 opaque): only a stopped hart.
      // A start outside the machine's physical RAM is invalid-address input
      // before any state transition or target-hart interrupt can depend on it.
      code.label("start")
      machineConstant(R.t1, "machine-memory-start")
      code.bltu(R.a1, R.t1, "invalid-address")
      machineConstant(R.t1, "machine-memory-end")
      code.bgeu(R.a1, R.t1, "invalid-address")
      code.li(R.t1, Int64(Self.hartLimit))
      code.bgeu(R.a0, R.t1, "invalid")
      code.slli(R.t1, R.a0, 6)
      code.la(R.a3, "slots")
      code.add(R.t1, R.t1, R.a3)
      // Acquire the start transition before writing its operands. LR/SC is
      // the ownership edge: simultaneous starters cannot both observe STOPPED,
      // and the internal `starting` word keeps either one from overwriting
      // operands after the winner has published them. The waiting hart still
      // sees only the architectural START_PENDING state after both operands
      // are complete.
      code.label("start-state")
      code.lrDAq(R.a3, R.t1)
      code.beqz(R.a3, "absent")
      code.addi(R.a3, R.a3, Int32(-State.stopped))
      code.beqz(R.a3, "start-acquire")
      // In the stored state-plus-one encoding a STARTED hart is one below
      // STOPPED. Every other non-stopped state is invalid start input rather
      // than evidence that the hart is already started.
      code.addi(R.a3, R.a3, Int32(State.stopped - State.started))
      code.beqz(R.a3, "running")
      code.j("invalid")
      code.label("start-acquire")
      code.li(R.a3, State.starting)
      code.scD(R.a3, R.a3, R.t1)
      code.bnez(R.a3, "start-state")
      code.sd(R.a1, Slot.start, R.t1)
      code.sd(R.a2, Slot.opaque, R.t1)
      code.li(R.a3, State.startPending)
      code.amoSwapDAqRl(R.a3, R.a3, R.t1)
      // START_PENDING and its operands must precede the interrupt that makes
      // the target observe them.
      code.fenceRwRw()
      code.slli(R.a3, R.a0, 2)
      machineConstant(R.t1, "machine-clint-value")
      code.add(R.a3, R.a3, R.t1)
      code.li(R.t1, 1)
      code.sw(R.t1, 0, R.a3)
      code.li(R.a0, 0)
      code.j("return")
      code.label("absent")
      code.j("invalid")
      code.label("running")
      code.li(R.a0, Failure.alreadyAvailable)
      code.j("return")
    }

    if reset != nil {
      // SRST has exactly one function: system_reset is FID zero. An unknown
      // SRST function remains unsupported rather than resetting the machine.
      code.label("reset")
      code.bnez(R.a6, "unsupported")
      // Both system_reset parameters are architectural uint32 values: the
      // upper halves of a0/a1 are calling-convention padding, never part of
      // the reset type or reason. Their defined spaces stop at two and one
      // respectively; platform-specific values are unimplemented here and
      // therefore invalid. The finisher distinguishes system shutdown from
      // reset exactly, while cold and warm reboot share its one reset command
      // because the stand-in has no board-management power domain to spare.
      code.slli(R.a0, R.a0, 32)
      code.srli(R.a0, R.a0, 32)
      code.slli(R.a1, R.a1, 32)
      code.srli(R.a1, R.a1, 32)
      code.li(R.t1, 3)
      code.bgeu(R.a0, R.t1, "invalid")
      code.li(R.t1, 2)
      code.bgeu(R.a1, R.t1, "invalid")
      machineConstant(R.t0, "machine-reset-value")
      code.li(R.a1, 0x5555)
      code.beqz(R.a0, "finisher-write")
      code.li(R.a1, 0x7777)
      code.label("finisher-write")
      code.sw(R.a1, 0, R.t0)
      code.j("dead")
    }

    code.label("supervisor")
    supervisorEntry(&code)

    // Input-address data. The supervisor entry never falls through here: it
    // ends in the kernel jump. Keep every doubleword naturally aligned for
    // the LD used by machineConstant.
    while code.byteCount % 8 != 0 { code.word(0) }
    func machineData64(_ label: String, _ value: UInt64) {
      code.label(label)
      code.word(UInt32(truncatingIfNeeded: value))
      code.word(UInt32(truncatingIfNeeded: value >> 32))
    }
    machineData64("machine-memory-start", memoryStart)
    machineData64("machine-memory-end", memoryEnd)
    if let clint { machineData64("machine-clint-value", clint) }
    if let reset { machineData64("machine-reset-value", reset) }
    precondition(code.byteCount <= Self.slotsAt, "the machine-mode stand-in outgrew its page")
    return code.resolved(extra: ["slots": Self.slotsAt])
  }
}
