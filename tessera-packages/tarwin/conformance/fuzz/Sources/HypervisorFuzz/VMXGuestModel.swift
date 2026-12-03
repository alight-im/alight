import FuzzCore
import TarwinHV

/// VMCS field encodings the model reads and judges (Intel SDM volume 3,
/// appendix B).
enum VMCSField {
  static let eptPointer: UInt32 = 0x201a, msrBitmap: UInt32 = 0x2004
  static let guestPhysical: UInt32 = 0x2400, efer: UInt32 = 0x2806
  static let pin: UInt32 = 0x4000, primary: UInt32 = 0x4002, exceptions: UInt32 = 0x4004
  static let exitControls: UInt32 = 0x400c, entryControls: UInt32 = 0x4012
  static let entryEvent: UInt32 = 0x4016, entryError: UInt32 = 0x4018
  static let entryLength: UInt32 = 0x401a, secondary: UInt32 = 0x401e
  static let reason: UInt32 = 0x4402, exitEvent: UInt32 = 0x4404, vectoring: UInt32 = 0x4408
  static let vectoringError: UInt32 = 0x440a, length: UInt32 = 0x440c
  static let csRights: UInt32 = 0x4816, ssRights: UInt32 = 0x4818, trRights: UInt32 = 0x4822
  static let interruptibility: UInt32 = 0x4824, timer: UInt32 = 0x482e
  static let cr0Mask: UInt32 = 0x6000, cr4Mask: UInt32 = 0x6002
  static let qualification: UInt32 = 0x6400, linear: UInt32 = 0x640a
  static let cr0: UInt32 = 0x6800, cr3: UInt32 = 0x6802, cr4: UInt32 = 0x6804
  static let csBase: UInt32 = 0x6808
  static let rsp: UInt32 = 0x681c, rip: UInt32 = 0x681e, rflags: UInt32 = 0x6820

  /// Fields that are the kernel's to set once and a guest run never changes.
  static let fixed: [UInt32] = [
    eptPointer, msrBitmap, pin, secondary, exitControls, exceptions, cr0Mask, cr4Mask,
  ]
  /// Host state (type 3 of bits 11:10) and the read-only exit information
  /// (type 1) are not written on the run path.
  static func runPathMayWrite(_ field: UInt32) -> Bool { field >> 10 & 3 != 3 && field >> 10 & 3 != 1 }
}

/// What the guest did at the entry before, for the checks made when the
/// kernel enters again.
enum GuestInstruction: Equatable {
  /// An instruction the kernel emulates: it completed and the instruction
  /// pointer moved past it, or it faulted and the pointer stayed.
  case emulated(rip: UInt64, length: UInt64)
  case cpuid(leaf: UInt32)
}

/// A logical processor in VMX root operation, as the kernel's run path sees
/// it, with a hostile guest behind it. Each entry is judged by the checks a
/// processor makes on the state the kernel is responsible for; then the
/// guest runs one step taken from the input and stops with a VM exit.
final class VMXMachineModel {
  static let ramBytes = 0x4000
  static let deviceBase: UInt64 = 0xd000_0000
  static let ticksPerEntry: UInt64 = 100

  var fields: [UInt32: UInt64] = [:]
  var bytes: FuzzBytes
  var evaluation: FuzzEvaluation
  let ram: UnsafeMutableRawPointer
  let controls: VMXGuestControls
  let configuration: VMXGuestConfiguration
  let hostExtendedState: UInt32

  var tsc: UInt64 = 1_000_000
  var runStart: UInt64 = 0
  var slice: UInt64 = 0
  var entries = 0
  var entriesThisRun = 0
  var installed: [UInt32: UInt64]?
  var dead = false
  var failCause = false
  var lastKind: UInt8 = 0
  var pending: GuestInstruction?
  /// A scalar IN the VMM completed: the register words at the exit, the
  /// width and the value supplied.
  var expectedLoad: (registers: [UInt64], width: UInt8, value: UInt64)?
  var resolveAnswer = false

  init(
    bytes: FuzzBytes, evaluation: FuzzEvaluation, controls: VMXGuestControls,
    configuration: VMXGuestConfiguration, hostExtendedState: UInt32
  ) {
    self.bytes = bytes
    self.evaluation = evaluation
    self.controls = controls
    self.configuration = configuration
    self.hostExtendedState = hostExtendedState
    ram = .allocate(byteCount: Self.ramBytes, alignment: 4096)
    ram.initializeMemory(as: UInt8.self, repeating: 0, count: Self.ramBytes)
  }
  deinit { ram.deallocate() }

  func field(_ f: UInt32) -> UInt64 { fields[f] ?? 0 }

  func poke(_ address: UInt64, _ value: UInt64, width: Int) {
    guard address <= UInt64(Self.ramBytes - width) else { return }
    for i in 0..<width {
      ram.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt64(8 * i)), toByteOffset: Int(address) + i,
        as: UInt8.self)
    }
  }

  var longMode: Bool { field(VMCSField.efer) >> 10 & 1 != 0 }
  var wideCode: Bool { longMode && field(VMCSField.csRights) >> 13 & 1 != 0 }

  // MARK: Entry checks

  /// The VM-entry checks on what the kernel loads (SDM 26.2 and 26.3), and
  /// the machine's own limits on the guest.
  func checkEntry(registers: UnsafeMutablePointer<UInt64>, state: VMXVolatileState) {
    if let installed {
      for f in VMCSField.fixed where field(f) != installed[f] ?? 0 {
        evaluation.fail("control-changed-on-run-path")
      }
    }
    let primary = field(VMCSField.primary)
    evaluation.require(
      primary & ~(1 << 2 | 1 << 22) == UInt64(controls.primary), "control-changed-on-run-path")
    let entry = field(VMCSField.entryControls)
    evaluation.require(entry & ~(1 << 9) == UInt64(controls.entry), "control-changed-on-run-path")

    let cr0 = field(VMCSField.cr0), cr4 = field(VMCSField.cr4), efer = field(VMCSField.efer)
    let paging = cr0 >> 31 & 1 != 0
    evaluation.require(
      cr0 & controls.cr0Fixed == controls.cr0Fixed && cr0 >> 32 == 0 && (!paging || cr0 & 1 != 0)
        && (cr0 >> 29 & 1 == 0 || cr0 >> 30 & 1 != 0), "entry-invalid-cr0")
    evaluation.require(
      cr4 & controls.cr4Fixed == controls.cr4Fixed
        && cr4 & ~(configuration.cr4Allowed | controls.cr4Fixed) == 0, "entry-invalid-cr4")
    let lme = efer >> 8 & 1 != 0, lma = efer >> 10 & 1 != 0
    evaluation.require(
      efer & ~(1 | 1 << 8 | 1 << 10 | 1 << 11) == 0 && lma == (entry >> 9 & 1 != 0)
        && (!paging || lma == lme) && (!lma || (paging && cr4 >> 5 & 1 != 0)), "entry-invalid-efer")
    let task = field(VMCSField.trRights)
    evaluation.require(
      task >> 16 & 1 == 0 && (task & 15 == 11 || (!lma && task & 15 == 3)), "entry-invalid-task-register")
    let rip = field(VMCSField.rip)
    evaluation.require(wideCode || rip >> 32 == 0, "entry-invalid-rip")
    let flags = field(VMCSField.rflags)
    evaluation.require(flags & 2 != 0, "entry-invalid-flags")
    let blocked = field(VMCSField.interruptibility)
    evaluation.require(
      blocked >> 5 == 0 && blocked & 3 != 3 && (blocked & 1 == 0 || flags >> 9 & 1 != 0),
      "entry-invalid-interruptibility")

    let event = field(VMCSField.entryEvent)
    if event >> 31 & 1 != 0 {
      let vector = event & 0xff, type = event >> 8 & 7, coded = event >> 11 & 1 != 0
      evaluation.edge("inject:\(type)")
      evaluation.require(event >> 12 & 0x7_ffff == 0 && type != 1, "entry-invalid-event")
      switch type {
      case 0:
        evaluation.require(flags >> 9 & 1 != 0 && blocked & 3 == 0, "entry-injects-blocked-interrupt")
      case 2:
        evaluation.require(vector == 2, "entry-invalid-event")
        evaluation.require(blocked & 0xb == 0, "entry-injects-blocked-nmi")
      case 3:
        let hasCode = cr0 & 1 != 0 && [8, 10, 11, 12, 13, 14, 17, 21].contains(vector)
        evaluation.require(vector < 32 && vector != 2 && coded == hasCode, "entry-invalid-event")
      case 4, 5, 6:
        evaluation.require(field(VMCSField.entryLength) <= 15, "entry-invalid-event")
      default: evaluation.require(vector == 0, "entry-invalid-event")
      }
      if type != 3 { evaluation.require(!coded, "entry-invalid-event") }
      if coded { evaluation.require(field(VMCSField.entryError) >> 16 == 0, "entry-invalid-event") }
    }

    // The preemption timer ends the guest's turn inside its slice.
    let timer = field(VMCSField.timer)
    let used = tsc &- runStart
    let remaining = used < slice ? slice - used : 0
    evaluation.require(
      timer >= 1 && timer <= 0xffff_ffff
        && timer <= max(remaining >> UInt64(controls.timerShift), 1), "guest-outruns-slice")
    evaluation.require(used < slice, "guest-outruns-slice")

    // XCR0 is loaded on the host's processor: a value it refuses faults
    // the kernel, not the guest.
    let x = state.xcr0
    let wide = x & 0xe0
    evaluation.require(
      x & 1 != 0 && x & ~UInt64(hostExtendedState) == 0 && (x & 4 == 0 || x & 2 != 0)
        && (wide == 0 || (wide == 0xe0 && x & 4 != 0)) && (x >> 3 & 1 == x >> 4 & 1),
      "host-refuses-extended-control")

    if let load = expectedLoad {
      expectedLoad = nil
      var want = load.registers
      switch load.width {
      case 1: want[0] = want[0] & ~0xff | load.value & 0xff
      case 2: want[0] = want[0] & ~0xffff | load.value & 0xffff
      default: want[0] = load.value & 0xffff_ffff
      }
      for i in 0..<15 where registers[i] != want[i] { evaluation.fail("port-load-differs") }
    }
    if let pending {
      self.pending = nil
      switch pending {
      case .cpuid(let leaf):
        for i in 0..<4 where registers[i] >> 32 != 0 { evaluation.fail("cpuid-answer-wrong") }
        // Leaf 1 never offers VMX to the guest.
        if leaf == 1 { evaluation.require(registers[2] >> 5 & 1 == 0, "cpuid-answer-wrong") }
      case .emulated(let from, let length):
        let faulted = event >> 31 & 1 != 0 && event >> 8 & 7 == 3
        var next = from &+ length
        if !wideCode { next &= 0xffff_ffff }
        evaluation.edge(faulted ? "emulated:faulted" : "emulated:completed")
        evaluation.require(rip == (faulted ? from : next), "instruction-pointer-wrong")
      }
    }
  }

  // MARK: The guest

  private func stop(_ reason: UInt64, qualification: UInt64 = 0, length: UInt64 = 0) {
    fields[VMCSField.reason] = reason
    fields[VMCSField.qualification] = qualification
    fields[VMCSField.length] = length
    fields[VMCSField.vectoring] = 0
    evaluation.edge("reason:\(reason & 0xffff)")
  }

  private func canonical(_ value: UInt64) -> UInt64 {
    value >> 47 & 1 != 0 ? value | 0xffff_0000_0000_0000 : value & 0x0000_7fff_ffff_ffff
  }

  /// State a guest changes without leaving: flags, the interrupt shadow,
  /// the end of an NMI handler, its code segment and where it runs.
  private func roam(_ how: UInt8) {
    var flags = field(VMCSField.rflags)
    var blocked = field(VMCSField.interruptibility) & ~3
    if how >> 4 & 1 != 0 { flags ^= 1 << 9 }
    if how >> 5 & 1 != 0 && flags >> 9 & 1 != 0 { blocked |= 1 }
    if how >> 6 & 1 != 0 { blocked &= ~8 }
    fields[VMCSField.rflags] = flags
    fields[VMCSField.interruptibility] = blocked
    guard how >> 7 & 1 != 0 else { return }
    let mode = bytes.u8()
    var code = field(VMCSField.csRights) & ~(1 << 13 | 1 << 14)
    if longMode {
      if mode & 1 != 0 { code |= 1 << 13 } else if mode & 2 != 0 { code |= 1 << 14 }
    } else if mode & 2 != 0 && field(VMCSField.cr0) & 1 != 0 {
      code |= 1 << 14
    }
    fields[VMCSField.csRights] = code
    if mode & 4 != 0 { fields[VMCSField.csBase] = 0 }
    // Protection may be switched only while paging is off.
    let cr0 = field(VMCSField.cr0)
    if mode & 8 != 0 && cr0 >> 31 & 1 == 0 && !longMode { fields[VMCSField.cr0] = cr0 ^ 1 }
    if field(VMCSField.cr0) & 1 != 0 {
      let ring: UInt64 = mode & 16 != 0 ? 3 : 0
      fields[VMCSField.ssRights] = field(VMCSField.ssRights) & ~(3 << 5) | ring << 5
    } else {
      fields[VMCSField.ssRights] = field(VMCSField.ssRights) & ~(3 << 5)
    }
    let unmasked = (1 << 1 | 1 << 2 | 1 << 3 | 1 << 16 | 1 << 18) & ~field(VMCSField.cr0Mask)
    if mode & 32 != 0 { fields[VMCSField.cr0] = field(VMCSField.cr0) ^ (UInt64(bytes.u8()) << 1 & unmasked) }
    if mode & 64 != 0 { fields[VMCSField.cr3] = bytes.u64() }
    let target = bytes.u64()
    fields[VMCSField.rip] = wideCode ? canonical(target) : target & 0xffff_ffff
  }

  private static let registerIndices: [UInt32] = [
    0x10, 0x1b, 0x6e0, 0x802, 0x808, 0x80b, 0x80f, 0x830, 0x832, 0x838, 0x83f, 0xc000_0080, 0x3a,
    0x8b, 0x17, 0xce, 0x1d9, 0x1a0, 0x79, 0x4b56_4d00, 0x4b56_4d01, 0x4b56_4d03, 0x174, 0x277,
    0xc000_0100, 0x480, 0x48b, 0xc001_0114, 0x38f, 0x1b0, 0x4b56_4d02, 0x4b56_4d04,
  ]

  /// One step of the guest, ending in the VM exit the kernel sees next.
  func guest(registers r: UnsafeMutablePointer<UInt64>, state: inout VMXVolatileState, injected: UInt64) {
    // Delivering an event changes what the guest can take next.
    let before = (flags: field(VMCSField.rflags), blocked: field(VMCSField.interruptibility))
    if injected >> 31 & 1 != 0 {
      switch injected >> 8 & 7 {
      case 0: fields[VMCSField.rflags] = before.flags & ~(1 << 9)
      case 2: fields[VMCSField.interruptibility] = before.blocked | 8
      default: break
      }
    }
    // A window the kernel asked for opens before the guest's next step.
    let flags = field(VMCSField.rflags), blocked = field(VMCSField.interruptibility)
    let primary = field(VMCSField.primary)
    if primary >> 2 & 1 != 0 && flags >> 9 & 1 != 0 && blocked & 3 == 0 {
      lastKind = 0
      return stop(7)
    }
    if primary >> 22 & 1 != 0 && blocked & 0xb == 0 {
      lastKind = 0
      return stop(8)
    }
    var how = bytes.u8()
    var pokes = 0
    while how & 15 == 15 && pokes < 4 {
      poke(UInt64(bytes.u16()) & 0x3ff8, bytes.u64(), width: 8)
      pokes += 1
      how = bytes.u8()
    }
    let kind = how & 15
    lastKind = kind
    if kind == 8 {
      memoryExit(how, r, injected: injected, before: before)
      return
    }
    roam(how)
    let rip = field(VMCSField.rip)
    let length = UInt64(1 + bytes.u8() % 15)
    func emulated() { pending = .emulated(rip: rip, length: length) }
    switch kind {
    case 1:
      let leafs: [UInt32] = [0, 1, 7, 0xb, 0xd, 0x4000_0000, 0x4000_0001, 0x8000_0000, 0x8000_0001, 0x8000_0008]
      let pick = bytes.u8()
      let leaf = pick < 0x80 ? leafs[Int(pick) % leafs.count] : bytes.u32()
      r[0] = UInt64(leaf) | UInt64(bytes.u8()) << 32
      r[2] = UInt64(bytes.u8())
      pending = .cpuid(leaf: leaf)
      stop(10, length: length)
    case 2:
      emulated()
      stop(12, length: length)
    case 3:
      r[0] = UInt64(bytes.u8()) | (bytes.u8() & 1 != 0 ? bytes.u64() : 0)
      r[1] = UInt64(bytes.u8())
      r[2] = UInt64(bytes.u8())
      stop(18, length: length)
    case 4:
      let q = UInt64(bytes.u16()) & 0xf3f | UInt64(bytes.u16()) << 16
      let value = bytes.u64()
      if q >> 8 & 15 == 4 { fields[VMCSField.rsp] = value } else { for i in 0..<15 { r[i] = value } }
      emulated()
      stop(28, qualification: q, length: length)
    case 5:
      r[0] = bytes.u64()
      r[2] = bytes.u64()
      fields[VMCSField.linear] = bytes.u64()
      stop(30, qualification: UInt64(bytes.u32()), length: length)
    case 6, 7:
      let pick = bytes.u8()
      r[2] = UInt64(pick < 0xc0 ? Self.registerIndices[Int(pick) % Self.registerIndices.count] : bytes.u32())
      if kind == 7 {
        let value = bytes.u64()
        r[0] = value & 0xffff_ffff
        r[3] = value >> 32
      }
      emulated()
      stop(kind == 6 ? 31 : 32, length: length)
    case 9: stop(52)
    case 10:
      r[2] = UInt64(bytes.u8() & 1)
      let table: [UInt64] = [1, 3, 7, 0xe7, 5, 0x1f, 0x19, 0xe3, 0x27, 0]
      let pick = bytes.u8()
      let value = pick < 0x80 ? table[Int(pick) % table.count] : bytes.u64()
      r[0] = value & 0xffff_ffff
      r[3] = value >> 32
      emulated()
      stop(55, length: length)
    case 11: stop(2)
    case 12:
      let reasons: [UInt64] = [36, 39, 19, 20, 21, 22, 23, 24, 25, 26, 27, 50, 53]
      let pick = Int(bytes.u8())
      if pick == 0xff {
        // VMfail: the instruction did not enter the guest.
        dead = true
        failCause = true
      } else {
        emulated()
        stop(reasons[pick % reasons.count], length: length)
      }
    case 13:
      let raw = UInt64(bytes.u16())
      let qualification = bytes.u64()
      if raw >> 15 & 1 != 0 {
        // A VM-entry failure the processor reports as an exit.
        failCause = true
        stop(1 << 31 | 33)
      } else if [7, 8].contains(raw & 0x7f) {
        stop(1)
      } else {
        stop(raw & 0x7f, qualification: qualification, length: length)
      }
    case 14:
      fields[VMCSField.exitEvent] = UInt64(bytes.u32())
      stop(0)
    default: stop(1)
    }
  }

  /// An EPT violation: while an event was being delivered, or on an
  /// instruction whose bytes the input supplies.
  private func memoryExit(
    _ how: UInt8, _ r: UnsafeMutablePointer<UInt64>, injected: UInt64,
    before: (flags: UInt64, blocked: UInt64)
  ) {
    let q = UInt64(bytes.u8())
    let place = bytes.u8()
    let offset = UInt64(bytes.u16())
    let address: UInt64
    switch place & 7 {
    case 0: address = offset & 0x3fff
    case 1: address = 0xfee0_0000 | offset & 0xfff
    case 2: address = Self.deviceBase + offset
    case 3: address = 0x8000_0000 + offset
    case 4: address = UInt64(Self.ramBytes) - 1 - (offset & 7)
    default: address = bytes.u64()
    }
    resolveAnswer = place >> 3 & 1 != 0 && address < UInt64(Self.ramBytes)
    var vectoring: UInt64 = 0
    if place >> 4 & 1 != 0 {
      if injected >> 31 & 1 != 0 {
        // The delivery the kernel started did not finish: the guest is
        // where it was, except that an NMI stays blocked (SDM 27.7.1.2).
        vectoring = injected
        fields[VMCSField.rflags] = before.flags
      } else {
        let vector = UInt64(bytes.u8())
        switch place >> 5 & 3 {
        case 0:
          let fault = vector % 32 == 2 ? 3 : vector % 32
          let coded = field(VMCSField.cr0) & 1 != 0 && [8, 10, 11, 12, 13, 14, 17, 21].contains(fault)
          vectoring = 1 << 31 | 3 << 8 | fault | (coded ? 1 << 11 : 0)
          fields[VMCSField.vectoringError] = UInt64(bytes.u16()) & 0x7fff
        case 1: vectoring = 1 << 31 | 4 << 8 | vector
        case 2: vectoring = 1 << 31 | 6 << 8 | 3 + vector % 2
        default: vectoring = 1 << 31 | 5 << 8 | 1
        }
      }
      evaluation.edge("vectoring:\(vectoring >> 8 & 7)")
    } else {
      roam(how)
      let rip = bytes.u8()
      fields[VMCSField.rip] = UInt64(rip)
      let linear = wideCode ? UInt64(rip) : (field(VMCSField.csBase) &+ UInt64(rip)) & 0xffff_ffff
      let text = bytes.take(8)
      for (i, byte) in text.enumerated() { poke(linear + UInt64(i), UInt64(byte), width: 1) }
      let word = bytes.u64()
      for i in 0..<15 { r[i] = word &+ UInt64(i) &* 0x0101_0101_0101_0101 }
    }
    fields[VMCSField.guestPhysical] = address
    stop(48, qualification: q, length: UInt64(1 + bytes.u8() % 15))
    fields[VMCSField.vectoring] = vectoring
    if vectoring >> 8 & 7 >= 4 {
      // A software event's instruction length travels with it.
      fields[VMCSField.length] =
        vectoring == injected ? field(VMCSField.entryLength) : UInt64(1 + bytes.u8() % 15)
    }
  }
}

struct VMXModelProcessor: VMXProcessor {
  let model: VMXMachineModel

  mutating func read(_ field: UInt32) -> UInt64 { model.field(field) }
  mutating func write(_ field: UInt32, _ value: UInt64) {
    if model.dead { model.evaluation.fail("ran-after-failure") }
    if model.installed != nil && !VMCSField.runPathMayWrite(field) {
      model.evaluation.fail("wrote-host-or-exit-field")
    }
    model.fields[field] = value
  }
  mutating func enter(
    launched: Bool, registers: UnsafeMutablePointer<UInt64>, state: inout VMXVolatileState
  ) -> Bool {
    let model = self.model
    if model.dead { model.evaluation.fail("ran-after-failure") }
    model.evaluation.require(launched == (model.entries != 0), "launch-state-wrong")
    model.checkEntry(registers: registers, state: state)
    model.entries += 1
    model.entriesThisRun += 1
    let event = model.field(VMCSField.entryEvent)
    model.fields[VMCSField.entryEvent] = event & 0x7fff_ffff
    model.tsc += VMXMachineModel.ticksPerEntry
    model.guest(registers: registers, state: &state, injected: event)
    if model.dead { return false }
    if model.field(VMCSField.reason) >> 31 & 1 != 0 { model.dead = true }
    return true
  }
  func cpuid(_ leaf: UInt32, _ subleaf: UInt32) -> X64CpuidResult {
    switch leaf {
    case 0: return X64CpuidResult(0x16, 0x756e_6547, 0x6c65_746e, 0x4965_6e69)
    case 1: return X64CpuidResult(0x306c3, 0, 1 << 5 | 1 << 26 | 1 << 28 | 1, 1 << 25 | 1 << 26)
    case 7: return subleaf == 0 ? X64CpuidResult(0, 1 << 16 | 1 << 5, 0, 0) : .zero
    case 0xd:
      return subleaf == 0
        ? X64CpuidResult(model.hostExtendedState, 0, 0, 0) : X64CpuidResult(256, 576, 0, 0)
    case 0x8000_0000: return X64CpuidResult(0x8000_0008, 0, 0, 0)
    case 0x8000_0001: return X64CpuidResult(0, 0, 1, 1 << 11 | 1 << 20 | 1 << 27 | 1 << 29)
    default: return .zero
    }
  }
  func timestamp() -> UInt64 { model.tsc }
  func readGuest(physical: UInt64, width: Int) -> UInt64? {
    // The boundary serves loads of 1, 2, 4 or 8 bytes inside one page.
    guard [1, 2, 4, 8].contains(width), physical & 0xfff <= 4096 - UInt64(width) else {
      model.evaluation.fail("guest-load-outside-contract")
      return nil
    }
    guard physical <= UInt64(VMXMachineModel.ramBytes - width) else { return nil }
    var value: UInt64 = 0
    for i in 0..<width {
      value |= UInt64(model.ram.load(fromByteOffset: Int(physical) + i, as: UInt8.self)) << UInt64(8 * i)
    }
    return value
  }
  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer? {
    guard length > 0, length <= 4096, physical & 0xfff <= 4096 - UInt64(length) else {
      model.evaluation.fail("guest-record-outside-contract")
      return nil
    }
    guard physical <= UInt64(VMXMachineModel.ramBytes - length) else { return nil }
    // The records hold 32-bit and 64-bit fields the kernel loads and
    // stores in place: one the guest placed off their alignment is refused
    // here, where the kernel would otherwise fault on its own access.
    guard physical & 3 == 0 else {
      model.evaluation.fail("guest-record-misaligned")
      return nil
    }
    model.evaluation.edge("record:\(length)")
    return model.ram + Int(physical)
  }
  func isDevice(physical: UInt64, width: UInt64) -> Bool { physical >= VMXMachineModel.deviceBase }
  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool { model.resolveAnswer }
}
