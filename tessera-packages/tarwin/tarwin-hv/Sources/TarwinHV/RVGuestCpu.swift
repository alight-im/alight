// §23.2-§23.4 on rv64: one virtual CPU's run path.
//
// `RVGuestCpu.run` is the policy half of an HS/VS world switch. Hardware
// owns the register bank switch, G-stage translation and trap delivery; this
// type owns the machine-independent decisions immediately around entry. It
// completes the exit the VMM answered, publishes htimedelta/vstimecmp and
// the virtual interrupt bits, enters through `RVProcessor`, imports the
// architectural timer state and classifies the synchronous trap exactly.
// The processor port is deliberately narrow so the same policy runs on a
// logical hart in HS-mode and in host tests that replay architectural traps.

/// HS trap state consumed by the rv64 run path. Numeric values are private
/// to the processor port; the test processor uses the same namespace so a
/// replayed trap cannot become a second architectural model.
public enum RVHypervisorField {
  public static let hstatus: UInt32 = 1
  public static let stval: UInt32 = 2
  public static let htval: UInt32 = 3
  public static let htinst: UInt32 = 4
  public static let cause: UInt32 = 5
  public static let sepc: UInt32 = 6
  public static let vsstatus: UInt32 = 7
  public static let vsatp: UInt32 = 8
  public static let timeDelta: UInt32 = 9
  public static let timeCompare: UInt32 = 10
  /// Hypervisor-interrupt-pending state. Bits 2, 6 and 10 are VSSIP, VSTIP
  /// and VSEIP; the run path writes only VSTIP and VSEIP and preserves the
  /// rest of the word exactly.
  public static let interruptPending: UInt32 = 11
  /// The VMID portion of hgatp installed for the next entry. The G-stage
  /// root and mode portions remain machine composition; this field is the
  /// exact translation-context identity leased through `RVVmidAllocator`.
  public static let vmid: UInt32 = 12

  public static let vstip: UInt64 = 1 << 6
  public static let vseip: UInt64 = 1 << 10
}

/// How one attempted VS entry ended at the rv64 hardware boundary.
public enum RVEntryResult: Equatable, Sendable {
  /// A synchronous trap whose cause/stval/htval/htinst fields are valid.
  case trap
  /// The host needs this hart. No guest exit is owed and the stopped state
  /// may be entered again.
  case hostInterrupt
  /// The run was canceled by the vCPU's outer run-control owner.
  case canceled
  /// Entry or architectural-state consistency failed closed.
  case failed
}

/// The rv64 processor boundary used by `RVGuestCpu`.
///
/// `enter` consumes and replaces the x0...x31 image pointed to by
/// `registers`; x0 remains hard-wired zero. Implementations preserve the
/// serialized-vCPU rule: no other actor may mutate that image while entry is
/// live. `.failed` is an entry or consistency failure and quarantines the
/// vCPU, never a guest-visible exit.
public protocol RVProcessor {
  mutating func read(_ field: UInt32) -> UInt64
  mutating func write(_ field: UInt32, _ value: UInt64)
  /// Enter the guest until the next synchronous trap, cancellation or host
  /// event. `.trap` means the architectural trap fields are valid.
  mutating func enter(registers: UnsafeMutablePointer<UInt64>) -> RVEntryResult
  /// The machine time CSR input before htimedelta is applied.
  func machineTime() -> UInt64
  /// Fetch one little-endian instruction half from executable guest virtual
  /// text under the stopped vCPU's own translations. Nil means absent or not
  /// executable; no fallback read of unrelated memory is permitted.
  func fetchInstruction(pc: UInt64) -> UInt16?
  /// The kernel's pinned mapping of a guest record that does not cross a
  /// page, for the paravirtual records the kernel writes.
  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer?
  /// True when the access lies in no guest memory mapping, so it is the
  /// VMM's device access to emulate.
  func isDevice(physical: UInt64, width: UInt64) -> Bool
  /// A G-stage violation on mapped memory the kernel can satisfy itself (a
  /// write-tracked page). True when the access may simply be retried.
  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool
  /// Drop every G-stage translation cache line on this hart that could
  /// survive VMID reuse, with the architecture-required HFENCE.GVMA and
  /// barrier ordering complete before returning. This operation has no
  /// failure result: a machine whose HS port cannot perform it must not
  /// configure VMIDs, because kcore's allocator consumes the flush obligation
  /// when it is reported and a false failure cannot be rolled back safely.
  mutating func invalidateVMIDTranslations()

  /// Capture the stopped vCPU's virtual-supervisor architectural slots zero
  /// through nine plus htimedelta slot fourteen of
  /// `RVExtendedRegisters`. Activity, accounting and guest-registered
  /// steal-time slots are software migration metadata owned by the caller.
  /// False is consistency failure, never a partial architectural image.
  mutating func captureSystem(into words: UnsafeMutableBufferPointer<UInt64>) -> Bool
  /// Install the same previously validated architectural slots atomically.
  /// False means hardware/context inconsistency; malformed input was already
  /// refused before this boundary.
  mutating func loadSystem(from words: UnsafeBufferPointer<UInt64>) -> Bool
  /// Capture or install the complete thirty-four-word floating-point image
  /// of register set six. Lazy FP state is internal to the implementation;
  /// the stopped image is always the architectural register contents.
  mutating func captureVector(into words: UnsafeMutableBufferPointer<UInt64>) -> Bool
  mutating func loadVector(from words: UnsafeBufferPointer<UInt64>) -> Bool
  /// Capture or install the length-variable vector-unit image of register
  /// set seven. `vlenb` is machine evidence supplied by the caller and
  /// `words.count` is its exact `RVVectorUnitState` word count; register
  /// bytes use that surface's little-endian packed lane order. Lazy vector
  /// state is internal to the implementation; the stopped image is always
  /// the architectural register contents. The defaults refuse the surface:
  /// every rv64 machine needs a processor port that implements both
  /// directions before its complete stopped state can be captured.
  mutating func captureVectorUnit(
    into words: UnsafeMutableBufferPointer<UInt64>, vlenb: Int
  ) -> Bool
  mutating func loadVectorUnit(from words: UnsafeBufferPointer<UInt64>, vlenb: Int) -> Bool
}

extension RVProcessor {
  public mutating func captureVectorUnit(
    into words: UnsafeMutableBufferPointer<UInt64>, vlenb: Int
  ) -> Bool { false }
  public mutating func loadVectorUnit(from words: UnsafeBufferPointer<UInt64>, vlenb: Int) -> Bool {
    false
  }
}

private typealias RVFloatingPointImageWords = (
  UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
  UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
  UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
  UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
  UInt64, UInt64
)

private func zeroFloatingPointImage() -> RVFloatingPointImageWords {
  return (
    0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0,
    0, 0
  )
}

extension RVProcessor {
  /// Read one f-register through the complete architectural image. The public
  /// register-set surface deliberately has no narrower port, while MMIO must
  /// never expose a torn or independently ordered partial floating-point
  /// state. Capturing the 34-word stopped image, patching at most one
  /// register, and loading that same image back is the atomic composition
  /// boundary for scalar floating-point device accesses. These helpers are
  /// for the serialized control path only; they are not an invitation for a
  /// caller to mutate state behind the vCPU object.
  mutating func readFloatingRegister(_ index: UInt64) -> UInt64? {
    guard index < 32 else { return nil }
    var image = zeroFloatingPointImage()
    var result: UInt64? = nil
    withUnsafeMutableBytes(of: &image) { raw in
      let words = raw.bindMemory(to: UInt64.self)
      guard words.count == RVVectorState.wordCount, captureVector(into: words) else { return }
      result = words[Int(index)]
    }
    return result
  }

  mutating func writeFloatingRegister(_ index: UInt64, _ value: UInt64) -> Bool {
    guard index < 32 else { return false }
    var image = zeroFloatingPointImage()
    var written = false
    withUnsafeMutableBytes(of: &image) { raw in
      let words = raw.bindMemory(to: UInt64.self)
      guard words.count == RVVectorState.wordCount, captureVector(into: words) else { return }
      words[Int(index)] = value
      written = loadVector(from: UnsafeBufferPointer(words))
    }
    return written
  }
}

/// Immutable machine facts of one rv64 virtual CPU.
public struct RVGuestConfiguration: Sendable {
  /// This vCPU's index in the machine.
  public var index: Int
  /// Total vCPU count used to validate paravirtual processor hints.
  public var cpuCount: Int
  /// Implemented guest physical-address bits, 32 through 57.
  public var physicalBits: UInt8
  /// Frequency of the machine time counter in hertz, used only for the
  /// kernel's steal-time accounting conversion.
  public var timeHz: UInt64
  /// Initial htimedelta bit pattern. Virtual time is machine time plus this
  /// value modulo 2^64.
  public var timeDelta: UInt64
  /// The machine-time value at which scheduling time accounting reads zero.
  public var clockOrigin: UInt64
  /// The instruction-set groups the machine was created with.
  public var features: RVGuestFeatures
  /// Machine-fixed vector-unit evidence. rv64.base includes RVV, so every
  /// rv64 guest has this length-variable register state even when the
  /// optional vector-crypto closure is not offered; the length is host
  /// evidence fixed at machine creation rather than a guest-selectable mode.
  public var vectorUnit: RVVectorUnitConfiguration
  /// Implemented low bits of the architectural ASID field in `vsatp`, the
  /// machine-wide width composed from every hart. Zero means no ASID field:
  /// hardware then reads the field as zero and migration must do likewise
  /// rather than preserving bits a vCPU could never observe.
  public var asidBits: UInt8
  /// True only when machine composition proved by exact readback that every
  /// processor accepts the optional PMLEN=16 pointer-mask mode for this
  /// machine. The RVA23 minimum selectable modes, disabled and PMLEN=7, need
  /// no such optional evidence because Ssnpm is part of the admitted rv64
  /// host profile.
  public var pointerMask16: Bool
  /// True when G-stage translations are tagged with VMIDs. Entry is then
  /// possible only through the allocator-taking `run` overload; the older
  /// overload fails closed rather than inventing a machine-wide translation
  /// context or reusing one without generation evidence.
  public var vmid: Bool

  public init(
    index: Int, cpuCount: Int, physicalBits: UInt8, timeHz: UInt64,
    timeDelta: UInt64, clockOrigin: UInt64, features: RVGuestFeatures = .all,
    vectorUnit: RVVectorUnitConfiguration, asidBits: UInt8 = 0,
    pointerMask16: Bool = false, vmid: Bool = false
  ) {
    self.index = index
    self.cpuCount = cpuCount
    self.physicalBits = physicalBits
    self.timeHz = timeHz
    self.timeDelta = timeDelta
    self.clockOrigin = clockOrigin
    self.features = features
    self.vectorUnit = vectorUnit
    self.asidBits = asidBits
    self.pointerMask16 = pointerMask16
    self.vmid = vmid
  }
}

/// A scheduler or inter-processor effect produced by an rv64 paravirtual
/// call. These are machine-owner hints; the guest-visible register result
/// has already been committed when the effect is reported.
public enum RVGuestEffect: Equatable, Sendable {
  /// Paravirtual hints (HV-019): wake `cpu` from its halt; prefer `cpu`.
  case kick(cpu: Int)
  case yield(cpu: Int)
}

/// The result of one serialized rv64 `run` invocation.
public enum RVRunOutcome {
  /// What `VirtualCpu.run` returns to the VMM.
  case exit(ExitRecord)
  /// The host needs the hart (an interrupt for it arrived, or the slice
  /// ended). Nothing is owed to the VMM; `run` again continues the guest.
  case preempted
  /// A load or CSR-read exit is pending and the VMM supplied no value.
  case incomplete
  /// Processor entry or architectural state failed closed. The vCPU does
  /// not run again.
  case failed
}

/// One complete CSR instruction of the SYSTEM major opcode. `value` and
/// `mask` are the write-side form of the architectural operation: the new
/// CSR value is `(old & ~mask) | (value & mask)`. For CSRRS the mask is the
/// source and the value all ones; for CSRRC the mask is the source and the
/// value zero; CSRRW writes the source through an all-ones mask.
private struct RVCSRAccess {
  let csr: UInt64
  let kind: UInt64
  let destination: Int
  let sourceSelector: UInt64
  let value: UInt64
  let mask: UInt64

  var writes: Bool { mask != 0 }

  /// True when the architectural instruction has both a CSR read the machine
  /// owner must observe and a CSR write. CSRRW needs the read whenever its
  /// destination is architectural state; CSRRS/CSRRC additionally need it
  /// to compute the write even when the destination is x0.
  var needsReadWriteComposition: Bool {
    writes && (destination != 0 || kind & 3 != 1)
  }

  /// The register word of the write half of a composed access. It names a
  /// register only when the emitted datum is exactly that register's value
  /// (the CSRRW register form). Immediate forms have no source register, and
  /// a computed set/clear datum is no longer the source register's value.
  var writeRegisterIndex: UInt64 {
    kind & 3 == 1 && kind < 5 ? sourceSelector : 0
  }

  func writeValue(readValue: UInt64) -> UInt64 {
    (readValue & ~mask) | (value & mask)
  }

  static func decode(_ instruction: UInt64, readGPR: (UInt64) -> UInt64) -> RVCSRAccess? {
    guard instruction >> 32 == 0, instruction & 0x7f == 0x73 else { return nil }
    let kind = (instruction >> 12) & 7
    guard kind != 0 && kind != 4 else { return nil }
    let csr = instruction >> 20
    let destination = Int((instruction >> 7) & 31)
    let sourceSelector = (instruction >> 15) & 31
    let source = kind >= 5 ? sourceSelector : readGPR(sourceSelector)
    let value: UInt64
    let mask: UInt64
    switch kind & 3 {
    case 1:
      value = source
      mask = UInt64.max
    case 2:
      value = UInt64.max
      mask = source
    default:
      value = 0
      mask = source
    }
    return RVCSRAccess(
      csr: csr, kind: kind, destination: destination, sourceSelector: sourceSelector,
      value: value, mask: mask)
  }
}

/// One rv64 virtual CPU's stop/run policy. `registers` is private pinned
/// storage of x0...x31 and outlives the vCPU object.
///
/// The initial program state is VS-mode at zero with `sstatus.SPP` set in
/// the same flags shape register set 1 carries. As on real hardware there is
/// no guest architectural reset vector meaningful before the VMM installs
/// one; machine entry state is a boot-protocol decision, not invented here.
public struct RVGuestCpu {
  public static let registerWords = 32

  public let configuration: RVGuestConfiguration
  private let registers: UnsafeMutablePointer<UInt64>

  /// Register set 1: `sepc` and the privileged flags word of the stopped
  /// guest. Bit 8 of `pstate` is the VS-mode bit used by
  /// `GuestProgramRegisters`.
  public var pc: UInt64 = 0
  public var pstate: UInt64 = 1 << 8
  /// Register set 2.
  public var completion = ExitCompletion()
  /// The explicit htimedelta/vstimecmp state. It is public for the stopped
  /// machine owner's state transfer; transitions inside a run remain
  /// serialized on this vCPU.
  public var timer = RVVirtualTimer()
  public var steal = StealTimeAccount()
  public private(set) var failed = false

  private var access: RVMMIOAccess?
  private var systemRegisterTarget: Int?
  /// The delegated CSR operation currently split into its two ordered
  /// system-register effects. `readValue` is present after the machine owner
  /// has answered the read and before the write half has completed.
  private var systemRegisterOperation: RVCSRAccess?
  private var systemRegisterReadValue: UInt64?
  private var interruptSelector: UInt64 = 0
  private var timerLine = false
  private var stealTimeRecord: UInt64?
  private var kicked = false
  private var halted = false
  /// Halt state installed by a stopped-context restore and consumed by the
  /// next admitted run exactly as halt state reached on this machine is.
  private var resumeHalted = false
  /// The migration-carrying scheduling-time origin, initially the machine
  /// configuration's origin.
  private var clockOrigin: UInt64

  public init?(
    configuration: RVGuestConfiguration,
    registers: UnsafeMutablePointer<UInt64>
  ) {
    guard configuration.index >= 0, configuration.index < configuration.cpuCount,
      configuration.cpuCount <= 512,
      configuration.timeHz != 0,
      configuration.physicalBits >= 32 && configuration.physicalBits <= 57
    else { return nil }
    self.configuration = configuration
    self.registers = registers
    clockOrigin = configuration.clockOrigin
    timer = RVVirtualTimer(timeDelta: configuration.timeDelta, compare: 0)
  }

  // MARK: Register access

  private func register(_ index: UInt64) -> UInt64 {
    index == 0 ? 0 : registers[Int(index)]
  }

  private func setRegister(_ index: UInt64, _ value: UInt64) {
    guard index != 0 else { return }
    registers[Int(index)] = value
  }

  private mutating func advance(_ bytes: UInt64 = 4) {
    pc &+= bytes
  }

  private func nanoseconds(sinceOrigin time: UInt64) -> UInt64 {
    let product = (time &- clockOrigin).multipliedFullWidth(by: 1_000_000_000)
    guard product.high < configuration.timeHz else { return .max }
    return configuration.timeHz.dividingFullWidth(product).quotient
  }

  /// A paravirtual kick addressed to this vCPU: its halt ends.
  public mutating func kick() { kicked = true }

  /// Register or disable the SBI steal-time record. The address was already
  /// validated architecturally by the hypercall decoder.
  private mutating func setStealTimeRecord(_ address: UInt64?) {
    stealTimeRecord = address
  }

  // MARK: Stopped context transfer (register sets 4 and 6)

  /// True when `words` is an extended image this vCPU can install. Sstc and
  /// Ssnpm are mandatory in Tarwin's admitted rv64 host profile, so the
  /// disabled and seven-bit pointer-mask modes are part of the machine's
  /// baseline rather than optional feature-word bits. The wider sixteen-bit
  /// mode remains separate machine readback evidence because RVA23 does not
  /// require it.
  public func validExtended(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    RVExtendedRegisters.valid(
      words, physicalBits: configuration.physicalBits,
      sv57: configuration.features.contains(.sv57), stimecmp: true, pmm: true,
      pmm16: configuration.pointerMask16, asidBits: configuration.asidBits)
  }

  /// Capture register set four. The processor supplies the architectural
  /// CSR slots; this policy supplies the exact kernel-owned timer, activity,
  /// accounting and guest-registered STA facts, so no implementation can
  /// invent a second version of them.
  public mutating func captureExtended<P: RVProcessor>(
    _ p: inout P, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    typealias R = RVExtendedRegisters
    precondition(words.count == R.wordCount)
    guard !completion.owed, !failed, p.captureSystem(into: words) else { return false }
    words[R.timecmp] = timer.compare
    words[R.timeDelta] = timer.timeDelta
    words[R.activity] = halted || resumeHalted ? R.halted : 0
    words[R.clockOrigin] = clockOrigin
    words[12] = 0
    words[R.stealTime] = stealTimeRecord.map { $0 | 1 } ?? 0
    words[15] = 0
    return true
  }

  /// Install a validated extended image atomically. Validation is repeated
  /// here because direct kernel callers share the syscall contract: false
  /// changes neither processor nor software state.
  @discardableResult
  public mutating func loadExtended<P: RVProcessor>(
    _ p: inout P, from words: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    typealias R = RVExtendedRegisters
    precondition(words.count == R.wordCount)
    guard !completion.owed, !failed, validExtended(words), p.loadSystem(from: words)
    else { return false }
    timer.restore(timeDelta: words[R.timeDelta], compare: words[R.timecmp])
    timerLine = false
    halted = false
    resumeHalted = words[R.activity] & R.halted != 0
    kicked = false
    clockOrigin = words[R.clockOrigin]
    stealTimeRecord = words[R.stealTime] & 1 != 0 ? words[R.stealTime] & ~1 : nil
    completion.redirected()
    access = nil
    systemRegisterTarget = nil
    systemRegisterOperation = nil
    systemRegisterReadValue = nil
    return true
  }

  /// Capture register set six, the floating-point state.
  public mutating func captureVector<P: RVProcessor>(
    _ p: inout P, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    precondition(words.count == RVVectorState.wordCount)
    return !completion.owed && !failed && p.captureVector(into: words)
  }

  /// Install a validated floating-point image atomically at the processor
  /// boundary.
  @discardableResult
  public mutating func loadVector<P: RVProcessor>(
    _ p: inout P, from words: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    precondition(words.count == RVVectorState.wordCount)
    guard !completion.owed, !failed, RVVectorState.valid(words) else { return false }
    return p.loadVector(from: words)
  }

  /// True when `words` is a vector-unit image this vCPU can install. The
  /// machine's length and element-width evidence come from creation, never
  /// from the migration stream.
  public func validVectorUnit(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    let unit = configuration.vectorUnit
    return RVVectorUnitState.valid(words, vlenb: unit.vlenb, elen: unit.elen)
  }

  /// Capture register set seven, the length-variable vector-unit state.
  public mutating func captureVectorUnit<P: RVProcessor>(
    _ p: inout P, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    let unit = configuration.vectorUnit
    guard let count = RVVectorUnitState.wordCount(vlenb: unit.vlenb) else { return false }
    precondition(words.count == count)
    return !completion.owed && !failed && p.captureVectorUnit(into: words, vlenb: unit.vlenb)
  }

  /// Install a validated vector-unit image atomically at the processor
  /// boundary. Validation is repeated here because direct kernel callers
  /// share the syscall contract: false changes no architectural state.
  @discardableResult
  public mutating func loadVectorUnit<P: RVProcessor>(
    _ p: inout P, from words: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    let unit = configuration.vectorUnit
    guard let count = RVVectorUnitState.wordCount(vlenb: unit.vlenb) else { return false }
    precondition(words.count == count)
    guard !completion.owed, !failed, validVectorUnit(words) else { return false }
    return p.loadVectorUnit(from: words, vlenb: unit.vlenb)
  }

  /// Resume the stolen-time account from the guest record the restored state
  /// names, after the machine has pinned that record.
  public mutating func resumeSteal<P: RVProcessor>(_ p: inout P) {
    guard let address = stealTimeRecord,
      let record = p.guestRecord(physical: address, length: StealTimeAccount.recordSize)
    else { return }
    steal.resume(from: record.load(fromByteOffset: 8, as: UInt64.self))
  }

  // MARK: Timer and interrupt publication

  private func exportTimer<P: RVProcessor>(_ p: inout P) {
    p.write(RVHypervisorField.timeDelta, timer.timeDelta)
    p.write(RVHypervisorField.timeCompare, timer.compare)
  }

  private func publishInterruptLines<P: RVProcessor>(_ p: inout P, file: GuestInterruptFile) {
    var pending = p.read(RVHypervisorField.interruptPending)
    if timerLine { pending |= RVHypervisorField.vstip }
    else { pending &= ~RVHypervisorField.vstip }
    if file.lineAsserted { pending |= RVHypervisorField.vseip }
    else { pending &= ~RVHypervisorField.vseip }
    p.write(RVHypervisorField.interruptPending, pending)
  }

  /// Import htimedelta and vstimecmp after an entry. Hardware may have
  /// accepted writes while the guest ran. Level publication is the same
  /// atomic transition used for software CSR emulation.
  private mutating func importTimer<P: RVProcessor>(_ p: inout P, at time: UInt64) {
    let delta = p.read(RVHypervisorField.timeDelta)
    let compare = p.read(RVHypervisorField.timeCompare)
    var line = timerLine
    _ = timer.writeTimeDelta(delta, at: time) {
      line = $0
      return true
    }
    _ = timer.writeCompare(compare, at: time) {
      line = $0
      return true
    }
    timerLine = line
  }

  private mutating func serviceTimer<P: RVProcessor>(_ p: inout P, at time: UInt64) {
    var line = timerLine
    _ = timer.update(at: time) {
      line = $0
      return true
    }
    timerLine = line
    exportTimer(&p)
  }

  // MARK: Exits

  private enum Step {
    case resume
    case exit(ExitRecord, length: UInt8)
    case preempted
    case failed
  }

  private func plain(_ kind: GuestExit, _ address: UInt64 = 0, data: UInt64 = 0) -> ExitRecord {
    ExitRecord(reason: kind, address: address, width: 0, write: false, data: data, registerIndex: 0)
  }

  private static let timeCSR: UInt64 = 0xc01
  // A VS guest executes the supervisor CSR numbers; hardware virtualization,
  // not the instruction encoding, makes them htimedelta/vstimecmp and the
  // VS interrupt file. Kernel-owned trap decode therefore uses 0x14d/0x150
  // and their neighbors, never the HS shadow CSR numbers 0x24d/0x250.
  private static let stimecmpCSR: UInt64 = 0x14d
  private static let siselectCSR: UInt64 = 0x150
  private static let siregCSR: UInt64 = 0x151
  private static let stopeiCSR: UInt64 = 0x15c
  private static let stopiCSR: UInt64 = 0xdb0

  private static func kernelCSR(_ csr: UInt64) -> Bool {
    csr == timeCSR || csr == stimecmpCSR || csr == siselectCSR || csr == siregCSR
      || csr == stopeiCSR || csr == stopiCSR
  }

  private func trapInstruction<P: RVProcessor>(_ p: inout P, htinst: UInt64) -> UInt64? {
    // Prefer executable guest text: htinst is a transformed image in which
    // register fields needed for exact CSR emulation may already have been
    // replaced. A virtual-instruction trap means the instruction existed in
    // VS text, so this fetch is evidence rather than a speculative read.
    if pc & 1 == 0, pc <= UInt64.max - 4,
      let low = p.fetchInstruction(pc: pc), low & 3 == 3,
      let high = p.fetchInstruction(pc: pc + 2)
    {
      return UInt64(high) << 16 | UInt64(low)
    }
    guard htinst != 0, htinst >> 32 == 0, htinst & 1 == 1 else { return nil }
    return htinst | 2
  }

  /// Handle the timer and IMSIC registers the kernel owns. Nil means the CSR
  /// is not kernel-owned; false means the access violates the register's
  /// architectural writability or indirect-window shape. True means the
  /// complete CSR operation was consumed exactly.
  private mutating func kernelCSRAccess<P: RVProcessor>(
    _ operation: RVCSRAccess, _ p: inout P, file: inout GuestInterruptFile
  ) -> Bool? {
    guard Self.kernelCSR(operation.csr) else { return nil }
    let time = p.machineTime()
    var old: UInt64
    var writeValue: UInt64?
    switch operation.csr {
    case Self.timeCSR:
      guard !operation.writes else { return false }
      old = timer.virtualTime(at: time)
    case Self.stimecmpCSR:
      old = timer.compare
      let next = (old & ~operation.mask) | (operation.value & operation.mask)
      if operation.writes {
        writeValue = next
      }
    case Self.siselectCSR:
      old = interruptSelector
      let next = (old & ~operation.mask) | (operation.value & operation.mask)
      if operation.writes {
        // The selector is architectural state independent of whether the
        // value currently names an implemented indirect register. The exact
        // failure belongs to the subsequent SIREG access, not to selecting.
        interruptSelector = next
      }
    case Self.siregCSR:
      guard let before = file.readModifyWriteIndirect(
        interruptSelector, value: operation.value, mask: operation.mask)
      else { return false }
      old = before
    case Self.stopeiCSR:
      old = file.writeTopEI(mask: operation.mask)
    case Self.stopiCSR:
      guard !operation.writes else { return false }
      old = file.topEI()
    default:
      return nil
    }

    if operation.csr == Self.stimecmpCSR, let compare = writeValue {
      var line = timerLine
      guard timer.writeCompare(compare, at: time, signal: {
        line = $0
        return true
      }) else { return false }
      timerLine = line
    }
    if operation.destination != 0 {
      setRegister(UInt64(operation.destination), old)
    }
    exportTimer(&p)
    publishInterruptLines(&p, file: file)
    advance()
    return true
  }

  /// An SBI ECALL that is not one of Tarwin's kernel-handled paravirtual
  /// calls is the §23.3 hypercall exit. Kernel-handled calls complete in
  /// registers and never reach the VMM.
  private mutating func hypercall(
    _ record: ExitRecord, effect: (RVGuestEffect) -> Void
  ) -> Step {
    switch rvParavirtualCall(
      a7: register(17), a6: register(16), a0: register(10), a1: register(11),
      a2: register(12), cpuCount: UInt64(configuration.cpuCount),
      physicalBits: configuration.physicalBits)
    {
    case .complete(let first, let second):
      setRegister(10, first)
      setRegister(11, second)
    case .stealTime(let address, let result):
      setStealTimeRecord(address)
      setRegister(10, result)
      setRegister(11, 0)
    case .kick(let target):
      effect(.kick(cpu: Int(target)))
      setRegister(10, 0)
      setRegister(11, 0)
    case .yield(let target):
      effect(.yield(cpu: Int(target)))
      setRegister(10, 0)
      setRegister(11, 0)
      advance()
      return .preempted
    case .stealTimeAddress, .forward:
      return .exit(record, length: 4)
    }
    advance()
    return .resume
  }

  /// A G-stage data fault: write-tracked memory the kernel resolves, or an
  /// explicit scalar VS load/store decoded into one MMIO effect. Other
  /// instruction shapes remain guest exceptions rather than guessed effects.
  private mutating func memory<P: RVProcessor>(cause: UInt64, _ p: inout P) -> Step {
    let stval = p.read(RVHypervisorField.stval)
    let htval = p.read(RVHypervisorField.htval)
    let address = (htval << 2) | (stval & 3)
    if p.resolve(violation: address, write: cause == 23) { return .resume }
    let processor = p
    guard
      let decoded = RVMMIOAccess(
        cause: cause, hstatus: p.read(RVHypervisorField.hstatus),
        stval: stval, htval: htval, htinst: p.read(RVHypervisorField.htinst),
        pc: pc, vsatp: p.read(RVHypervisorField.vsatp),
        readGPR: { register($0) },
        fetch: { processor.fetchInstruction(pc: $0) },
        registered: { processor.isDevice(physical: $0, width: $1) })
    else {
      return .exit(
        ExitRecord(
          reason: .exception, address: address, width: 0, write: cause == 23,
          data: cause, registerIndex: 0), length: 0)
    }
    var floatingStoreData = UInt64(0)
    if decoded.write && decoded.register >= rvMMIOFloatingRegisterBase {
      guard decoded.register < rvMMIOFloatingRegisterBase + 32,
        let word = p.readFloatingRegister(decoded.register - rvMMIOFloatingRegisterBase)
      else {
        failed = true
        return .failed
      }
      floatingStoreData = word
    }
    let record = decoded.exit(
      readGPR: { register($0) }, readFPR: { _ in floatingStoreData })
    access = decoded
    let length = decoded.nextPC &- pc
    guard length == 2 || length == 4 else { return .failed }
    return .exit(record, length: UInt8(length))
  }

  private mutating func handle<P: RVProcessor>(
    cause: UInt64, _ p: inout P, file: inout GuestInterruptFile,
    effect: (RVGuestEffect) -> Void
  ) -> Step {
    if cause == 21 || cause == 23 { return memory(cause: cause, &p) }
    if cause == 20 {
      let address = (p.read(RVHypervisorField.htval) << 2)
        | (p.read(RVHypervisorField.stval) & 3)
      return .exit(
        ExitRecord(
          reason: .exception, address: address, width: 0, write: false,
          data: cause, registerIndex: 0), length: 0)
    }

    let pending = file.lineAsserted || timerLine
    let htinst = p.read(RVHypervisorField.htinst)
    // Cause three is the architectural breakpoint/debug trap. It covers
    // EBREAK and trigger-module matches alike; both are monitor-visible debug
    // events, not ordinary guest exceptions. `htinst` remains the hardware's
    // trap instruction evidence and is zero where the implementation supplies
    // none.
    if cause == 3 { return .exit(plain(.debug, cause, data: htinst), length: 0) }
    let trappedInstruction = cause == 22 ? trapInstruction(&p, htinst: htinst) : nil
    if let record = rvSystemExit(
      cause: cause, hstatus: p.read(RVHypervisorField.hstatus), pc: pc,
      stval: trappedInstruction ?? htinst, interruptPending: pending,
      fetch: { p.fetchInstruction(pc: $0) },
      allow: { csr, _ in !Self.kernelCSR(csr) },
      readGPR: { register($0) })
    {
      switch record.reason {
      case .hypercall:
        return hypercall(record, effect: effect)
      case .wait:
        advance()
        if pending || kicked {
          kicked = false
          return .resume
        }
        halted = true
        return .exit(record, length: 0)
      case .systemRegister:
        systemRegisterTarget = Int(record.registerIndex)
        return .exit(record, length: 4)
      default:
        return .exit(record, length: 4)
      }
    }

    // A delegated CSR operation with both halves is two system-register
    // effects, not one exceptional access. Report the read first and keep the
    // decoded instruction in pinned vCPU state; the read completion produces
    // the ordered write exit before the instruction may retire.
    if cause == 22, p.read(RVHypervisorField.hstatus) & 0x180 == 0x180,
      pc & 1 == 0, pc <= UInt64.max - 4,
      let instruction = trappedInstruction,
      let operation = RVCSRAccess.decode(instruction, readGPR: { register($0) }),
      !Self.kernelCSR(operation.csr), operation.needsReadWriteComposition
    {
      systemRegisterOperation = operation
      systemRegisterReadValue = nil
      let record = ExitRecord(
        reason: .systemRegister, address: operation.csr, width: 8, write: false,
        data: 0, registerIndex: UInt64(operation.destination))
      return .exit(record, length: 4)
    }

    if cause == 22,
      let instruction = trappedInstruction,
      let operation = RVCSRAccess.decode(instruction, readGPR: { register($0) }),
      Self.kernelCSR(operation.csr),
      let handled = kernelCSRAccess(operation, &p, file: &file)
    {
      if handled { return .resume }
      return .exit(plain(.exception, cause, data: htinst), length: 0)
    }

    // WFI with an interrupt already pending completes as a no-op rather
    // than sleeping. `rvSystemExit` deliberately leaves that case here.
    if cause == 22, pending,
      let instruction = trappedInstruction, instruction == 0x1050_0073
    {
      advance()
      return .resume
    }

    // Synchronous traps the kernel does not classify as a §23.3 exit remain
    // exact guest exceptions. The cause is evidence in the data word; the
    // target-register field stays zero because this is neither MMIO nor a
    // system-register exit.
    return .exit(plain(.exception, cause, data: htinst), length: 0)
  }

  // MARK: Running

  private mutating func publishSteal<P: RVProcessor>(_ p: inout P) {
    guard let address = stealTimeRecord,
      let record = p.guestRecord(physical: address, length: StealTimeAccount.recordSize)
    else { return }
    if !steal.publish(to: record, format: .sbi, barrier: {}) { stealTimeRecord = nil }
  }

  /// Run the guest until an exit is owed to the VMM, the host needs the
  /// hart, or `slice` machine-time ticks have passed. The caller armed the
  /// run (`VirtualCpuState.begin`) and passes this vCPU's serialized IMSIC
  /// guest interrupt file.
  ///
  /// On a VMID machine this no-allocator form cannot prove which translation
  /// context hardware will install, so it fails closed before entry.
  public mutating func run<P: RVProcessor>(
    _ p: inout P, interruptFile file: inout GuestInterruptFile, slice: UInt64,
    effect: (RVGuestEffect) -> Void
  ) -> RVRunOutcome {
    guard !configuration.vmid else {
      failed = true
      return .failed
    }
    return runAssigned(&p, interruptFile: &file, slice: slice, effect: effect)
  }

  /// Run after leasing the machine-wide VMID on the hart executing this call.
  /// `lease` belongs to the whole virtual machine, not this vCPU: migration
  /// within a live allocator generation intentionally preserves the
  /// identifier. When the allocator reports a new-generation local obligation,
  /// the processor invalidation completes before the VMID field is written
  /// and before any entry.
  public mutating func run<P: RVProcessor>(
    _ p: inout P, interruptFile file: inout GuestInterruptFile, slice: UInt64,
    vmidLease: borrowing RVVmidLease, allocator: borrowing RVVmidAllocator,
    cpu: Int, pause: () -> Void,
    effect: (RVGuestEffect) -> Void
  ) -> RVRunOutcome {
    let assignment = allocator.assign(vmidLease, cpu: cpu, pause: pause)
    if assignment.flushLocal { p.invalidateVMIDTranslations() }
    p.write(RVHypervisorField.vmid, UInt64(assignment.vmid))
    return runAssigned(&p, interruptFile: &file, slice: slice, effect: effect)
  }

  private mutating func runAssigned<P: RVProcessor>(
    _ p: inout P, interruptFile file: inout GuestInterruptFile, slice: UInt64,
    effect: (RVGuestEffect) -> Void
  ) -> RVRunOutcome {
    guard !failed else { return .failed }
    switch completion.resume() {
    case .incomplete: return .incomplete
    case .enter:
      // A machine-owner redirect can consume the completion outside this
      // type. In that case the split CSR operation is abandoned with the
      // old guest context rather than being allowed to leak into the new one.
      systemRegisterOperation = nil
      systemRegisterReadValue = nil
    case .advance(let length):
      if let operation = systemRegisterOperation {
        guard let readValue = systemRegisterReadValue else {
          failed = true
          return .failed
        }
        // The read and write have both been observed in order. Only now does
        // the architectural destination receive the old CSR value; retiring
        // it earlier would expose a half-completed instruction in stopped
        // integer state.
        setRegister(UInt64(operation.destination), readValue)
        systemRegisterOperation = nil
        systemRegisterReadValue = nil
      }
      if length != 0 { advance(UInt64(length)) }
    case .load(let value, let length):
      if let operation = systemRegisterOperation {
        guard access == nil, systemRegisterTarget == nil, systemRegisterReadValue == nil else {
          failed = true
          return .failed
        }
        systemRegisterReadValue = value
        let record = ExitRecord(
          reason: .systemRegister, address: operation.csr, width: 8, write: true,
          data: operation.writeValue(readValue: value),
          registerIndex: operation.writeRegisterIndex)
        // The same instruction length retires after the write half. Until
        // then the program counter remains on the CSR instruction and its
        // destination register has not changed.
        completion.exited(record, instructionLength: length)
        return .exit(record)
      }
      if let access {
        var floatingWriteFailed = false
        access.completeLoad(value) { register, word in
          if register >= rvMMIOFloatingRegisterBase && register < rvMMIOFloatingRegisterBase + 32 {
            if !p.writeFloatingRegister(register - rvMMIOFloatingRegisterBase, word) {
              floatingWriteFailed = true
            }
          } else {
            setRegister(register, word)
          }
        }
        guard !floatingWriteFailed else {
          failed = true
          return .failed
        }
      } else if let target = systemRegisterTarget {
        setRegister(UInt64(target), value)
      }
      if length != 0 { advance(UInt64(length)) }
    }
    access = nil
    systemRegisterTarget = nil
    publishSteal(&p)
    if halted || resumeHalted {
      halted = false
      resumeHalted = false
      kicked = false
    }

    let start = p.machineTime()
    steal.scheduled(at: nanoseconds(sinceOrigin: start))
    var outcome = RVRunOutcome.preempted
    entryLoop: while true {
      let now = p.machineTime()
      let used = now &- start
      if used >= slice { break }
      serviceTimer(&p, at: now)
      publishInterruptLines(&p, file: file)
      p.write(RVHypervisorField.sepc, pc)
      // Set one carries only sstatus.SPP. The rest of vsstatus is extended
      // architectural state owned by the processor context; overwriting it
      // with the small program-state word would destroy FS/VS, interrupt
      // enables and every other migrated field before entry.
      let stoppedStatus = p.read(RVHypervisorField.vsstatus)
      p.write(
        RVHypervisorField.vsstatus,
        stoppedStatus & ~UInt64(1 << 8) | pstate & UInt64(1 << 8))
      switch p.enter(registers: registers) {
      case .trap:
        break
      case .hostInterrupt:
        break entryLoop
      case .canceled:
        outcome = .exit(canceledExit())
        break entryLoop
      case .failed:
        failed = true
        return .failed
      }
      pc = p.read(RVHypervisorField.sepc)
      // Keep set one's narrow contract. The full architectural status stays
      // in the processor context and is visible through register set four.
      pstate = p.read(RVHypervisorField.vsstatus) & UInt64(1 << 8)
      importTimer(&p, at: p.machineTime())
      let cause = p.read(RVHypervisorField.cause)
      let step = handle(cause: cause, &p, file: &file, effect: effect)
      if case .resume = step { continue }
      switch step {
      case .exit(let record, let length):
        completion.exited(record, instructionLength: length)
        outcome = .exit(record)
      case .failed:
        failed = true
        outcome = .failed
      case .resume, .preempted:
        outcome = .preempted
      }
      break
    }
    let end = p.machineTime()
    // A guest stopped at WFI is idle rather than runnable while its creator
    // waits; every other preempted or exiting vCPU was ready to continue.
    steal.descheduled(at: nanoseconds(sinceOrigin: end), runnable: !halted)
    publishSteal(&p)
    return outcome
  }
}
