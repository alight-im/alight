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
//   base    get_spec_version, probe_extension
//   HSM     hart_start, hart_stop, hart_get_status (with a CLINT address:
//           the software interrupt that wakes a stopped hart is its `msip`)
//   SRST    system_reset (with a test finisher address: any reset writes
//           the finisher's reset command)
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
  mutating func ld(_ rd: UInt32, _ offset: Int32, _ base: UInt32) {
    word(Self.immediate(offset) << 20 | base << 15 | 3 << 12 | rd << 7 | 0x03)
  }
  private mutating func store(_ rs: UInt32, _ offset: Int32, _ base: UInt32, width: UInt32) {
    let bits = Self.immediate(offset)
    word((bits >> 5) << 25 | rs << 20 | base << 15 | width << 12 | (bits & 31) << 7 | 0x23)
  }
  mutating func sd(_ rs: UInt32, _ offset: Int32, _ base: UInt32) { store(rs, offset, base, width: 3) }
  mutating func sw(_ rs: UInt32, _ offset: Int32, _ base: UInt32) { store(rs, offset, base, width: 2) }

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

  /// Address of a SiFive test finisher, for SBI system reset.
  var reset: UInt64?
  /// Address of a CLINT (`msip` of hart h at 4 * h), for SBI HSM.
  var clint: UInt64?

  // A slot: the hart's state, the start address and opaque word of a
  // pending start, and three registers the trap handler borrows.
  private enum Slot {
    static let state: Int32 = 0
    static let start: Int32 = 8
    static let opaque: Int32 = 16
    static let savedT0: Int32 = 24
    static let savedT1: Int32 = 32
    static let savedA3: Int32 = 40
  }
  // The state word is the SBI hart state plus one; zero is "no such hart".
  private enum State {
    static let started: Int64 = 1
    static let stopped: Int64 = 2
    static let startPending: Int64 = 3
  }
  private enum Extension {
    static let base: Int64 = 0x10
    static let hsm: Int64 = 0x48_534d
    static let reset: Int64 = 0x5352_5354
  }
  private enum Failure {
    static let notSupported: Int64 = -2
    static let invalidParameter: Int64 = -3
    static let alreadyAvailable: Int64 = -6
  }
  private enum Register {
    static let mstatus: UInt32 = 0x300, medeleg: UInt32 = 0x302, mideleg: UInt32 = 0x303
    static let mie: UInt32 = 0x304, mtvec: UInt32 = 0x305, mcounteren: UInt32 = 0x306
    static let menvcfg: UInt32 = 0x30a, mstateen0: UInt32 = 0x30c, mscratch: UInt32 = 0x340
    static let mepc: UInt32 = 0x341, mcause: UInt32 = 0x342, satp: UInt32 = 0x180
    static let pmpcfg0: UInt32 = 0x3a0, pmpaddr0: UInt32 = 0x3b0, mhartid: UInt32 = 0xf14
  }

  /// The stand-in's code. `supervisorEntry` is appended by the caller at
  /// the label `supervisor`: the first instruction hart 0 runs in S-mode.
  func assemble(supervisorEntry: (inout RvCode) -> Void) -> [UInt32] {
    typealias R = RvCode
    typealias C = Register
    var code = RvCode()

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
    code.bnez(R.t0, "park")
    code.li(R.t1, State.started)
    code.sd(R.t1, Slot.state, R.t2)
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
    if let clint {
      code.li(R.t1, 8)
      code.csrw(C.mie, R.t1)
      code.label("wait")
      code.wfi()
      code.ld(R.t1, Slot.state, R.t2)
      code.li(R.t0, State.startPending)
      code.bne(R.t1, R.t0, "wait")
      code.csrr(R.t0, C.mhartid)
      code.slli(R.t0, R.t0, 2)
      code.li64(R.t1, clint)
      code.add(R.t0, R.t0, R.t1)
      code.sw(R.zero, 0, R.t0)
      code.csrw(C.mie, R.zero)
      code.li(R.t1, State.started)
      code.sd(R.t1, Slot.state, R.t2)
      code.ld(R.t0, Slot.start, R.t2)
      code.csrw(C.mepc, R.t0)
      // S-mode, its interrupts off, machine interrupts as they were: off.
      code.li(R.t0, 0x1882)
      code.csrc(C.mstatus, R.t0)
      code.li(R.t0, 0x800)
      code.csrs(C.mstatus, R.t0)
      code.csrw(C.satp, R.zero)
      code.csrr(R.a0, C.mhartid)
      code.ld(R.a1, Slot.opaque, R.t2)
      code.mret()
    }
    code.label("dead")
    code.wfi()
    code.j("dead")

    // Traps. Only a supervisor's environment call is answered; t0 names
    // the slot, t1 is free, both are restored on return.
    while code.byteCount % 4 != 0 { code.word(0) }
    code.label("handler")
    code.csrrw(R.t0, C.mscratch, R.t0)
    code.sd(R.t1, Slot.savedT1, R.t0)
    code.csrrw(R.t1, C.mscratch, R.t0)
    code.sd(R.t1, Slot.savedT0, R.t0)
    code.csrr(R.t1, C.mcause)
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
    }
    if reset != nil {
      code.li(R.t1, Extension.reset)
      code.beq(R.a7, R.t1, "reset")
    }
    code.label("unsupported")
    code.li(R.a0, Failure.notSupported)
    code.label("return")
    code.ld(R.t1, Slot.savedT1, R.t0)
    code.ld(R.t0, Slot.savedT0, R.t0)
    code.mret()
    code.label("invalid")
    code.li(R.a0, Failure.invalidParameter)
    code.j("return")

    code.label("base")
    code.li(R.t1, 3)
    code.beq(R.a6, R.t1, "probe")
    code.bnez(R.a6, "unsupported")
    code.li(R.a1, 0x200_0000)  // SBI 2.0
    code.li(R.a0, 0)
    code.j("return")
    code.label("probe")
    code.li(R.t1, Extension.base)
    code.beq(R.a0, R.t1, "probed")
    if clint != nil {
      code.li(R.t1, Extension.hsm)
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

    if let clint {
      code.label("hsm")
      code.beqz(R.a6, "start")
      code.li(R.t1, 2)
      code.beq(R.a6, R.t1, "status")
      code.li(R.t1, 1)
      code.bne(R.a6, R.t1, "unsupported")
      // hart_stop does not return: the hart waits to be started again.
      code.j("park")

      code.label("status")
      code.li(R.t1, Int64(Self.hartLimit))
      code.bgeu(R.a0, R.t1, "invalid")
      code.slli(R.t1, R.a0, 6)
      code.la(R.a1, "slots")
      code.add(R.t1, R.t1, R.a1)
      code.ld(R.a1, Slot.state, R.t1)
      code.beqz(R.a1, "invalid")
      code.addi(R.a1, R.a1, -1)
      code.li(R.a0, 0)
      code.j("return")

      // hart_start(a0 hart, a1 address, a2 opaque): only a stopped hart.
      code.label("start")
      code.li(R.t1, Int64(Self.hartLimit))
      code.bgeu(R.a0, R.t1, "invalid")
      code.sd(R.a3, Slot.savedA3, R.t0)
      code.slli(R.t1, R.a0, 6)
      code.la(R.a3, "slots")
      code.add(R.t1, R.t1, R.a3)
      code.ld(R.a3, Slot.state, R.t1)
      code.beqz(R.a3, "absent")
      code.addi(R.a3, R.a3, Int32(-State.stopped))
      code.bnez(R.a3, "running")
      code.sd(R.a1, Slot.start, R.t1)
      code.sd(R.a2, Slot.opaque, R.t1)
      code.li(R.a3, State.startPending)
      code.sd(R.a3, Slot.state, R.t1)
      code.slli(R.a3, R.a0, 2)
      code.li64(R.t1, clint)
      code.add(R.a3, R.a3, R.t1)
      code.li(R.t1, 1)
      code.sw(R.t1, 0, R.a3)
      code.ld(R.a3, Slot.savedA3, R.t0)
      code.li(R.a0, 0)
      code.j("return")
      code.label("absent")
      code.ld(R.a3, Slot.savedA3, R.t0)
      code.j("invalid")
      code.label("running")
      code.ld(R.a3, Slot.savedA3, R.t0)
      code.li(R.a0, Failure.alreadyAvailable)
      code.j("return")
    }

    if let reset {
      // SRST has exactly one function: system_reset is FID zero. Its type
      // and reason do not change what this finisher can do, but an unknown
      // SRST function remains unsupported rather than resetting the machine.
      code.label("reset")
      code.bnez(R.a6, "unsupported")
      // Both system_reset parameters are architectural uint32 values: the
      // upper halves of a0/a1 are calling-convention padding, never part of
      // the reset type or reason. Their defined spaces stop at two and one
      // respectively; platform-specific values are unimplemented here and
      // therefore invalid, while every valid type collapses to the
      // finisher's one reset command.
      code.slli(R.a0, R.a0, 32)
      code.srli(R.a0, R.a0, 32)
      code.slli(R.a1, R.a1, 32)
      code.srli(R.a1, R.a1, 32)
      code.li(R.t1, 3)
      code.bgeu(R.a0, R.t1, "invalid")
      code.li(R.t1, 2)
      code.bgeu(R.a1, R.t1, "invalid")
      code.li64(R.t0, reset)
      code.li(R.a0, 0x7777)
      code.sw(R.a0, 0, R.t0)
      code.j("dead")
    }

    code.label("supervisor")
    supervisorEntry(&code)
    precondition(code.byteCount <= Self.slotsAt, "the machine-mode stand-in outgrew its page")
    return code.resolved(extra: ["slots": Self.slotsAt])
  }
}
