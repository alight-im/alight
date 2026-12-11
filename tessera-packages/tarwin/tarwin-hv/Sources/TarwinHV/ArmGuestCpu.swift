// §23.2-§23.4 on aarch64: one virtual CPU's run path.
//
// `ArmGuestCpu.run` is the policy half of a VHE/EL2 entry: complete the
// stopped exit the VMM answered, publish the virtual timer and interrupt
// controller state the architecture owns, enter the guest and classify the
// trap that returns control. The processor is reached through
// `ArmProcessor`, so the same code runs on a logical CPU at EL2 and, in the
// host tests, against one that replays architectural traps. Hardware owns
// the world switch, stage-two translation and the list-register doorbell;
// this type owns exactly what section 23 puts in the kernel: the timer,
// vGIC publication, exact trap classification, paravirtual calls and the
// kernel's MMIO/system-register completion contract.

/// EL2 state fields used by the aarch64 run path. Their numeric values are
/// private to the processor port; the test processor uses the same namespace
/// so a replayed trap cannot accidentally become a second semantic model.
public enum ArmEL2Field {
  public static let esr: UInt32 = 1
  public static let far: UInt32 = 2
  public static let hpfar: UInt32 = 3
  public static let elr: UInt32 = 4
  public static let spsr: UInt32 = 5
  public static let spEL1: UInt32 = 6
  public static let counterOffset: UInt32 = 7
  public static let timerCompare: UInt32 = 8
  public static let timerControl: UInt32 = 9
  /// One bit per list register in the architecture's empty-LR status. Bit
  /// zero is list register zero. A set bit means the register may be written.
  public static let emptyListRegisters: UInt32 = 10
  /// The VMID portion of VTTBR_EL2 installed for the next entry. The stage-two
  /// root portion remains machine composition; this field is the exact
  /// translation-context identity leased through `ArmVmidAllocator`.
  public static let vmid: UInt32 = 11

  /// The virtual list-register bank. Valid indices are zero through fifteen;
  /// a machine with fewer list registers never names the upper ones because
  /// its empty-status mask does not select them.
  public static func listRegister(_ index: Int) -> UInt32 {
    0x100 + UInt32(index)
  }
}

/// How one attempted guest entry ended at the aarch64 hardware boundary.
public enum ArmEntryResult: Equatable, Sendable {
  /// A synchronous guest trap whose ESR/FAR/HPFAR fields are valid.
  case trap
  /// The host needs this logical CPU. No guest exit is owed and the same
  /// stopped state may be entered again.
  case hostInterrupt
  /// The run was canceled by the vCPU's outer run-control owner.
  case canceled
  /// Entry or architectural state consistency failed closed.
  case failed
}

/// The aarch64 processor boundary used by `ArmGuestCpu`.
///
/// `enter` consumes and replaces the x0...x30 and SP_EL1 images pointed to
/// by `registers` and `spEL1`. On return the architectural trap syndrome is
/// readable through the EL2 fields. Implementations must preserve the
/// serialized-vCPU rule: no other actor may mutate the register image while
/// this entry is live. `.failed` is an entry/consistency failure and
/// quarantines the vCPU, never a guest-visible exit.
public protocol ArmProcessor {
  mutating func read(_ field: UInt32) -> UInt64
  mutating func write(_ field: UInt32, _ value: UInt64)
  /// Enter the guest until the next synchronous trap, cancellation or host
  /// event. `.trap` means the architectural syndrome fields are valid.
  mutating func enter(
    registers: UnsafeMutablePointer<UInt64>, spEL1: UnsafeMutablePointer<UInt64>
  ) -> ArmEntryResult
  /// The architectural physical counter used by CNTVCT/CNTVOFF.
  func physicalCounter() -> UInt64
  /// A little-endian load of 1, 2, 4 or 8 bytes of guest memory that does
  /// not cross a page; nil where the guest has no memory.
  func readGuest(physical: UInt64, width: Int) -> UInt64?
  /// The kernel's pinned mapping of a guest record that does not cross a
  /// page, for the paravirtual records the kernel writes.
  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer?
  /// True when the access lies in no guest memory mapping, so it is the
  /// VMM's device access to emulate.
  func isDevice(physical: UInt64, width: UInt64) -> Bool
  /// A stage-two violation on mapped memory the kernel can satisfy itself
  /// (a write-tracked page). True when the access may simply be retried.
  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool
  /// Drop every guest-translation cache line on this logical CPU that could
  /// survive VMID reuse, with the architecture-required barriers complete
  /// before returning. This operation has no failure result: a machine whose
  /// EL2 port cannot perform the architectural invalidation must not configure
  /// VMIDs, because kcore's allocator consumes the flush obligation when it is
  /// reported and a false failure cannot be rolled back safely.
  mutating func invalidateVMIDTranslations()

  /// Store the supplied GICR_VPENDBASER value in the redistributor frame
  /// whose base is `redistributor`, completing the architectural ordering
  /// required before guest entry. This is an MMIO publication to machine-
  /// composition-proven redistributor memory, so it has no failure result:
  /// a machine that cannot address that frame must not configure direct
  /// injection for the vCPU.
  mutating func writeVpePendingBase(redistributor: UInt64, value: UInt64)
  /// Make the currently resident vPE non-resident in the redistributor frame
  /// whose base is `redistributor`. The implementation performs the exact
  /// architectural sequence: sample GICR_VPENDBASER, refuse a non-valid or
  /// still-dirty sample, form the read-modify-write transition that clears
  /// Valid while preserving the resident vPE/group fields, choose Doorbell
  /// when `blocking` and PendingLast otherwise, write it, wait with an
  /// implementation-bounded poll until Dirty clears, complete the required
  /// barriers and return the final readback. Nil is any inconsistency or
  /// bounded wait ending without clean quiescence; the run path treats that
  /// as vPE consistency failure because hardware may still own state.
  mutating func parkVpePendingBase(redistributor: UInt64, blocking: Bool) -> UInt64?

  /// Capture the stopped vCPU's EL1 system context into the architectural
  /// slots zero through twenty-two of `words` (`ArmExtendedRegisters`).
  /// Slots twenty-three through thirty-one are software migration metadata
  /// and are the caller's to write. False is consistency failure, never a
  /// partial architectural image the caller may use.
  mutating func captureSystem(into words: UnsafeMutableBufferPointer<UInt64>) -> Bool
  /// Install previously validated architectural slots zero through
  /// twenty-two. The implementation either installs the whole image or
  /// leaves the stopped context unchanged; malformed input has already been
  /// refused, so false is hardware/context inconsistency rather than a guest
  /// validation result.
  mutating func loadSystem(from words: UnsafeBufferPointer<UInt64>) -> Bool
  /// Capture or install the complete 66-word AdvSIMD/floating-point image
  /// of register set six. The implementation may use the hardware's lazy
  /// vector machinery internally, but the stopped image it reports is always
  /// the architectural non-lazy register contents.
  mutating func captureVector(into words: UnsafeMutableBufferPointer<UInt64>) -> Bool
  mutating func loadVector(from words: UnsafeBufferPointer<UInt64>) -> Bool
  /// Capture or install register set seven, the machine-fixed scalable-vector
  /// image. `configuration` carries the machine's exact maximum-length
  /// evidence and `words.count` the machine-fixed word count. Canonical image
  /// bytes use the layout validated by `ArmScalableVectorState`; lazy SVE/SME
  /// storage is internal to the implementation, while the stopped image is always
  /// the architectural register contents. The default refuses the surface:
  /// a machine exposing SVE2 needs both directions before its complete
  /// stopped state can be captured or restored.
  mutating func captureScalableVector(
    into words: UnsafeMutableBufferPointer<UInt64>,
    configuration: ArmScalableVectorConfiguration
  ) -> Bool
  mutating func loadScalableVector(
    from words: UnsafeBufferPointer<UInt64>, configuration: ArmScalableVectorConfiguration
  ) -> Bool
}

extension ArmProcessor {
  public mutating func captureScalableVector(
    into words: UnsafeMutableBufferPointer<UInt64>,
    configuration: ArmScalableVectorConfiguration
  ) -> Bool { false }
  public mutating func loadScalableVector(
    from words: UnsafeBufferPointer<UInt64>, configuration: ArmScalableVectorConfiguration
  ) -> Bool { false }
}

/// Immutable machine facts of one aarch64 virtual CPU.
public struct ArmGuestConfiguration: Sendable {
  /// This vCPU's index in the machine and in its vGIC.
  public var index: Int
  public var cpuCount: Int
  public var physicalBits: UInt8
  /// Number of implemented virtual list registers, one through sixteen.
  public var listRegisterCount: Int
  /// The physical counter's frequency in hertz. It is also the virtual
  /// counter frequency visible through CNTFRQ_EL0.
  public var counterHz: UInt64
  /// The initial CNTVOFF_EL2 value.
  public var counterOffset: UInt64
  /// The physical counter value at which the machine's time accounting reads
  /// zero. Steal time is reported in nanoseconds derived from `counterHz`;
  /// CNTVOFF is guest time and deliberately does not move scheduling time.
  public var clockOrigin: UInt64
  /// Guest physical address of this vCPU's 64-byte Arm PV_TIME steal-time
  /// record, or zero when the machine has none. The address is architectural
  /// input because Arm PV_TIME_ST reports it to the guest.
  public var stealTimeRecord: UInt64
  /// The instruction-set groups the machine was created with.
  public var features: ArmGuestFeatures
  /// Machine-fixed scalable-vector maximum-length evidence. It is present
  /// exactly when `features` offers SVE2; a nonzero streaming maximum is
  /// present exactly when it offers SME2. These bounds size register set
  /// seven; the guest's current ZCR/SMCR lengths are architectural state
  /// inside that register image.
  public var scalableVector: ArmScalableVectorConfiguration?
  /// True when stage-two translations are tagged with VMIDs. Entry is then
  /// possible only through the allocator-taking `run` overload; the older
  /// overload fails closed rather than inventing a machine-wide translation
  /// context or reusing one without generation evidence.
  public var vmid: Bool

  public init(
    index: Int, cpuCount: Int, physicalBits: UInt8, listRegisterCount: Int,
    counterHz: UInt64, counterOffset: UInt64, clockOrigin: UInt64,
    stealTimeRecord: UInt64 = 0, features: ArmGuestFeatures = .all, vmid: Bool = false,
    scalableVector: ArmScalableVectorConfiguration? = nil
  ) {
    self.index = index
    self.cpuCount = cpuCount
    self.physicalBits = physicalBits
    self.listRegisterCount = listRegisterCount
    self.counterHz = counterHz
    self.counterOffset = counterOffset
    self.clockOrigin = clockOrigin
    self.stealTimeRecord = stealTimeRecord
    self.features = features
    self.scalableVector = scalableVector
    self.vmid = vmid
  }
}

public enum ArmGuestEffect: Equatable, Sendable {
  /// Paravirtual hints (HV-019): wake `cpu` from its halt; prefer `cpu`.
  case kick(cpu: Int)
  case yield(cpu: Int)
}

public enum ArmRunOutcome {
  /// What `VirtualCpu.run` returns to the VMM.
  case exit(ExitRecord)
  /// The host needs the CPU (an interrupt for it arrived, or the slice
  /// ended). Nothing is owed to the VMM; `run` again continues the guest.
  case preempted
  /// A load exit is pending and the VMM supplied no value (set 2).
  case incomplete
  /// The processor entry or its architectural state failed closed. The vCPU
  /// does not run again.
  case failed
}

/// One aarch64 virtual CPU's stop/run policy. `registers` is private pinned
/// storage of x0...x30 and `spEL1` one word; both outlive the vCPU object.
///
/// The initial program state is EL1h at zero with interrupts masked. As on
/// real hardware there is no architectural reset vector meaningful before
/// the VMM installs one through register set 1; machine entry state is a
/// boot-protocol decision, not invented here.
public struct ArmGuestCpu {
  public static let registerWords = 31

  public let configuration: ArmGuestConfiguration
  private let registers: UnsafeMutablePointer<UInt64>
  private let spEL1: UnsafeMutablePointer<UInt64>

  /// Register set 1: ELR_EL2/SPSR_EL2 of the stopped guest.
  public var pc: UInt64 = 0
  public var pstate: UInt64 = 0x5 | 0x3c0
  /// Register set 2.
  public var completion = ExitCompletion()
  /// The architectural virtual timer state. It is public for the stopped
  /// machine owner's state transfer; transitions inside a run remain
  /// serialized on this vCPU.
  public var timer = ArmVirtualTimer()
  public var steal = StealTimeAccount()
  public private(set) var failed = false

  private var access: ArmMMIOAccess?
  private var stealRecordEnabled = false
  private var kicked = false
  private var halted = false
  /// Halt/startup facts restored while the vCPU is stopped. They are not
  /// instruction-completion state: the next admitted run consumes them in
  /// the same way as a halt reached on this machine.
  private var resumeHalted = false
  private var awaitingStartup = false
  /// The migration-carrying scheduling-time origin. It starts as the machine
  /// configuration's origin and changes only through validated set 4 restore.
  private var clockOrigin: UInt64

  public init?(
    configuration: ArmGuestConfiguration,
    registers: UnsafeMutablePointer<UInt64>,
    spEL1: UnsafeMutablePointer<UInt64>
  ) {
    guard configuration.index >= 0, configuration.index < configuration.cpuCount,
      configuration.cpuCount <= 512,
      (1...16).contains(configuration.listRegisterCount),
      configuration.counterHz != 0,
      configuration.physicalBits >= 32 && configuration.physicalBits <= 52,
      configuration.stealTimeRecord == 0
        || (configuration.stealTimeRecord & 63 == 0
          && configuration.stealTimeRecord >> UInt64(configuration.physicalBits) == 0)
    else { return nil }
    let scalable = configuration.scalableVector
    guard !configuration.features.contains(.sme2) || configuration.features.contains(.sve2),
      configuration.features.contains(.sve2) == (scalable != nil),
      configuration.features.contains(.sme2) == (scalable?.streaming == true)
    else { return nil }
    self.configuration = configuration
    self.registers = registers
    self.spEL1 = spEL1
    clockOrigin = configuration.clockOrigin
    timer.writeOffset(configuration.counterOffset, at: 0) { _ in true }
    stealRecordEnabled = configuration.stealTimeRecord != 0
  }

  // MARK: Register access

  private func register(_ index: UInt64) -> UInt64 {
    index == 31 ? 0 : registers[Int(index)]
  }

  private func setRegister(_ index: UInt64, _ value: UInt64) {
    guard index != 31 else { return }
    registers[Int(index)] = value
  }

  private mutating func advance(_ bytes: UInt64 = 4) {
    pc &+= bytes
  }

  private func nanoseconds(sinceOrigin counter: UInt64) -> UInt64 {
    let product = (counter &- clockOrigin).multipliedFullWidth(by: 1_000_000_000)
    guard product.high < configuration.counterHz else { return .max }
    return configuration.counterHz.dividingFullWidth(product).quotient
  }

  /// A paravirtual kick addressed to this vCPU: its halt ends.
  public mutating func kick() { kicked = true }

  /// The answer an idle-aware outer run admission needs: whether this vCPU
  /// has any interrupt visible through the serialized software vGIC. Direct
  /// LPIs are not represented there while hardware owns their delivery.
  public func interruptPending(controller: borrowing VGicv3) -> Bool {
    controller.highestInterrupt(for: configuration.index) != nil
  }

  /// Idle admission with a GICv4.1 vPE. A doorbell or a clean non-resident
  /// readback may have established that direct vLPIs are pending even though
  /// they deliberately bypass the software vGIC's pending edges. The vPE is
  /// parked whenever its vCPU is outside `run`, so `pendingWhileParked` is
  /// exact evidence in this serialized query.
  public func interruptPending(controller: borrowing VGicv3, vpe: borrowing GICv4Vpe) -> Bool {
    if vpe.pendingWhileParked { return true }
    return controller.highestInterrupt(for: configuration.index) != nil
  }

  // MARK: Stopped context transfer (register sets 4, 6 and 7)

  /// True when `words` can be installed as this vCPU's extended state. In
  /// addition to the machine-independent architecture validation, the Arm
  /// PV_TIME record is machine-fixed because the guest discovers its address
  /// rather than registering one: a restore may not move that ABI object.
  public func validExtended(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    typealias R = ArmExtendedRegisters
    guard ArmExtendedRegisters.valid(
      words, physicalBits: configuration.physicalBits, features: configuration.features)
    else { return false }
    let encodedSteal = configuration.stealTimeRecord == 0 ? 0 : configuration.stealTimeRecord | 1
    return words[R.stealTime] == encodedSteal
  }

  /// Capture register set four. `counter` is one physical-counter sample
  /// taken by the caller while the vCPU is stopped; it is used only for the
  /// dynamic timer status bit. The machine-independent slots are filled by
  /// this policy after the processor supplies architectural slots zero
  /// through twenty-two. False means no complete image exists.
  public mutating func captureExtended<P: ArmProcessor>(
    _ p: inout P, into words: UnsafeMutableBufferPointer<UInt64>, atCounter counter: UInt64
  ) -> Bool {
    typealias R = ArmExtendedRegisters
    precondition(words.count == R.wordCount)
    guard !completion.owed, !failed, p.captureSystem(into: words) else { return false }
    // The virtual timer is kernel-owned state. Overwrite its slots rather
    // than trusting an implementation to duplicate policy state correctly.
    words[R.cntvCtl] = timer.readControl(at: counter)
    words[R.cntvCval] = timer.readCompare()
    words[R.cntvoff] = timer.readOffset()
    var activity: UInt64 = 0
    if halted || resumeHalted { activity |= R.halted }
    if awaitingStartup { activity |= R.awaitingStartup }
    words[R.activity] = activity
    words[R.clock] = 0
    words[R.stealTime] = configuration.stealTimeRecord == 0 ? 0 : configuration.stealTimeRecord | 1
    words[R.clockOrigin] = clockOrigin
    for index in 27..<R.wordCount { words[index] = 0 }
    return true
  }

  /// Install a validated extended image. Validation is repeated at this
  /// boundary so a direct kernel caller receives the same all-or-nothing
  /// contract as the syscall fixture; false changes neither processor nor
  /// software state. Restore rewrites the stopped instruction boundary, as
  /// every architectural context restore does.
  @discardableResult
  public mutating func loadExtended<P: ArmProcessor>(
    _ p: inout P, from words: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    typealias R = ArmExtendedRegisters
    precondition(words.count == R.wordCount)
    guard !completion.owed, !failed, validExtended(words), p.loadSystem(from: words)
    else { return false }
    timer.restore(
      offset: words[R.cntvoff], compare: words[R.cntvCval], control: words[R.cntvCtl])
    let activity = words[R.activity]
    halted = false
    resumeHalted = activity & R.halted != 0
    awaitingStartup = activity & R.awaitingStartup != 0
    kicked = false
    clockOrigin = words[R.clockOrigin]
    stealRecordEnabled = words[R.stealTime] & 1 != 0
    completion.redirected()
    access = nil
    return true
  }

  /// Capture register set six, the base architectural vector state.
  public mutating func captureVector<P: ArmProcessor>(
    _ p: inout P, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    precondition(words.count == ArmVectorState.wordCount)
    return !completion.owed && !failed && p.captureVector(into: words)
  }

  /// Install a validated vector image atomically at the processor boundary.
  @discardableResult
  public mutating func loadVector<P: ArmProcessor>(
    _ p: inout P, from words: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    precondition(words.count == ArmVectorState.wordCount)
    guard !completion.owed, !failed, ArmVectorState.valid(words) else { return false }
    return p.loadVector(from: words)
  }

  /// True when `words` is this machine's restorable scalable-vector image.
  public func validScalableVector(_ words: UnsafeBufferPointer<UInt64>) -> Bool {
    guard let configuration = configuration.scalableVector else { return false }
    return ArmScalableVectorState.valid(words, configuration: configuration)
  }

  /// Capture register set seven, the machine-fixed scalable-vector state.
  /// The surface is absent on machines without SVE2; a machine with SVE2
  /// whose processor port lacks either direction fails closed rather than
  /// reporting a partial stopped state.
  public mutating func captureScalableVector<P: ArmProcessor>(
    _ p: inout P, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard let configuration = configuration.scalableVector else { return false }
    precondition(words.count == ArmScalableVectorState.wordCount(configuration: configuration))
    return !completion.owed && !failed
      && p.captureScalableVector(into: words, configuration: configuration)
  }

  /// Install a validated scalable-vector image atomically at the processor
  /// boundary. Validation is repeated here because direct kernel callers
  /// share the syscall contract: false changes no architectural state.
  @discardableResult
  public mutating func loadScalableVector<P: ArmProcessor>(
    _ p: inout P, from words: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    guard let configuration = configuration.scalableVector else { return false }
    guard !completion.owed, !failed, validScalableVector(words) else { return false }
    return p.loadScalableVector(from: words, configuration: configuration)
  }

  /// Resume the stolen-time account from the restored guest record once the
  /// machine has pinned it. Arm's record address is machine-fixed, so this
  /// operation has no address argument to disagree with the restored image.
  public mutating func resumeSteal<P: ArmProcessor>(_ p: inout P) {
    guard stealRecordEnabled,
      let record = p.guestRecord(
        physical: configuration.stealTimeRecord, length: StealTimeAccount.recordSize)
    else { return }
    steal.resume(from: record.load(fromByteOffset: 8, as: UInt64.self))
  }

  // MARK: Timer and interrupt publication

  private func exportTimer<P: ArmProcessor>(_ p: inout P) {
    p.write(ArmEL2Field.counterOffset, timer.readOffset())
    p.write(ArmEL2Field.timerCompare, timer.readCompare())
    p.write(ArmEL2Field.timerControl, (timer.enabled ? 1 : 0) | (timer.masked ? 2 : 0))
  }

  /// Import the architectural timer registers after an entry. Hardware may
  /// have accepted CNTV control/compare writes while the guest ran. The
  /// model's level output is updated through the same fail-closed transition
  /// used for software register emulation.
  private mutating func importTimer<P: ArmProcessor>(
    _ p: inout P, at counter: UInt64, controller: inout VGicv3
  ) {
    let cpu = configuration.index
    let control = p.read(ArmEL2Field.timerControl)
    let compare = p.read(ArmEL2Field.timerCompare)
    let offset = p.read(ArmEL2Field.counterOffset)
    // Offset first: the other two writes are judged against the virtual
    // count it defines. Every transition is atomic; the valid fixed PPI
    // publication cannot fail, but using the same contract keeps a future
    // direct-injection backend honest.
    _ = timer.writeOffset(offset, at: counter) {
      controller.signalPPI(cpu, ArmVirtualTimer.interruptID, asserted: $0)
    }
    _ = timer.writeCompare(compare, at: counter) {
      controller.signalPPI(cpu, ArmVirtualTimer.interruptID, asserted: $0)
    }
    _ = timer.writeControl(control & 3, at: counter) {
      controller.signalPPI(cpu, ArmVirtualTimer.interruptID, asserted: $0)
    }
  }

  private mutating func serviceTimer<P: ArmProcessor>(
    _ p: inout P, at counter: UInt64, controller: inout VGicv3
  ) {
    _ = timer.update(at: counter) {
      controller.signalPPI(
        configuration.index, ArmVirtualTimer.interruptID, asserted: $0)
    }
    exportTimer(&p)
  }

  /// Fill every empty list register the controller has a deliverable
  /// interrupt for. Activation and list-register publication are one
  /// controller-side transition; a full bank simply leaves the next pending
  /// interrupt for a later entry.
  private mutating func injectInterrupts<P: ArmProcessor>(
    _ p: inout P, controller: inout VGicv3
  ) {
    while true {
      let empty = p.read(ArmEL2Field.emptyListRegisters)
      guard
        controller.activateForInjection(
          configuration.index, count: configuration.listRegisterCount, empty: empty,
          write: { index, value in
            p.write(ArmEL2Field.listRegister(index), value)
            return true
          }) != nil
      else { return }
    }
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

  private static func systemSelector(_ esr: UInt64) -> UInt64 {
    (esr >> 20 & 3) << 14 | (esr >> 14 & 7) << 11
      | (esr >> 10 & 15) << 7 | (esr >> 1 & 15) << 3 | (esr >> 17 & 7)
  }

  private static func selector(_ op0: UInt64, _ op1: UInt64, _ crn: UInt64, _ crm: UInt64, _ op2: UInt64)
    -> UInt64
  {
    op0 << 14 | op1 << 11 | crn << 7 | crm << 3 | op2
  }

  private static let cntvTval = selector(3, 3, 14, 3, 0)
  private static let cntvCtl = selector(3, 3, 14, 3, 1)
  private static let cntvCval = selector(3, 3, 14, 3, 2)
  private static let cntfrq = selector(3, 3, 14, 0, 0)

  private static func kernelSystemRegister(_ selector: UInt64, write: Bool) -> Bool {
    selector == cntvTval || selector == cntvCtl || selector == cntvCval
      || (selector == cntfrq && !write)
  }

  /// Handle the architectural timer registers the kernel owns. True when the
  /// access was consumed; unknown or malformed accesses remain exits to the
  /// VMM. XZR is architectural register zero, never a memory slot.
  private mutating func timerSystemRegister<P: ArmProcessor>(
    _ esr: UInt64, _ p: inout P, at counter: UInt64, controller: inout VGicv3
  ) -> Bool {
    let selector = Self.systemSelector(esr)
    let write = esr & 1 == 0
    let register = esr >> 5 & 31
    let value = write ? self.register(register) : 0
    let cpu = configuration.index
    func signal(_ level: Bool) -> Bool {
      controller.signalPPI(cpu, ArmVirtualTimer.interruptID, asserted: level)
    }

    switch (selector, write) {
    case (Self.cntvCtl, true):
      guard timer.writeControl(value, at: counter, signal: signal) else { return false }
    case (Self.cntvCval, true):
      guard timer.writeCompare(value, at: counter, signal: signal) else { return false }
    case (Self.cntvTval, true):
      guard timer.writeTimerValue(UInt32(truncatingIfNeeded: value), at: counter, signal: signal)
      else { return false }
    case (Self.cntvCtl, false):
      setRegister(register, timer.readControl(at: counter))
    case (Self.cntvCval, false):
      setRegister(register, timer.readCompare())
    case (Self.cntvTval, false):
      setRegister(register, UInt64(timer.readTimerValue(at: counter)))
    case (Self.cntfrq, false):
      setRegister(register, configuration.counterHz)
    default:
      return false
    }
    exportTimer(&p)
    advance()
    return true
  }

  /// An HVC that is not one of Tarwin's kernel-handled paravirtual calls is
  /// the §23.3 hypercall exit. Kernel-handled calls complete in registers
  /// and never reach the VMM.
  private mutating func hypercall(
    _ record: ExitRecord, effect: (ArmGuestEffect) -> Void
  ) -> Step {
    if let identity = armVendorIdentity(x0: register(0)) {
      for index in 0..<4 { setRegister(UInt64(index), UInt64(identity[index])) }
      advance()
      return .resume
    }

    switch armParavirtualCall(x0: register(0), x1: register(1), cpuCount: UInt64(configuration.cpuCount)) {
    case .complete(let first, let second):
      setRegister(0, first)
      setRegister(1, second)
    case .stealTimeAddress:
      if stealRecordEnabled {
        setRegister(0, configuration.stealTimeRecord)
      } else {
        setRegister(0, ParavirtualABI.smcccNotSupported)
      }
    case .kick(let target):
      effect(.kick(cpu: Int(target)))
      setRegister(0, 0)
    case .yield(let target):
      effect(.yield(cpu: Int(target)))
      setRegister(0, 0)
      advance()
      return .preempted
    case .stealTime(_, _), .forward:
      return .exit(record, length: 4)
    }
    advance()
    return .resume
  }

  /// A stage-two data abort: write-tracked memory the kernel resolves, or a
  /// scalar MMIO access decoded from the architectural syndrome. Other
  /// instruction shapes remain guest exceptions rather than guessed effects.
  private mutating func memory<P: ArmProcessor>(
    esr: UInt64, _ p: inout P
  ) -> Step {
    let far = p.read(ArmEL2Field.far)
    let hpfar = p.read(ArmEL2Field.hpfar)
    let address = ((hpfar & 0xff_ffff_fff0) << 8) | (far & 0xfff)
    if p.resolve(violation: address, write: esr & 0x40 != 0) { return .resume }
    let processor = p
    guard
      let decoded = ArmMMIOAccess(
        esr: esr, far: far, hpfar: hpfar,
        registered: { processor.isDevice(physical: $0, width: $1) })
    else {
      return .exit(
        ExitRecord(
          reason: .exception, address: address, width: 0, write: esr & 0x40 != 0,
          data: esr, registerIndex: 0), length: 0)
    }
    let record = decoded.exit(readGPR: { register($0) })
    access = decoded
    return .exit(record, length: 4)
  }

  private mutating func handle<P: ArmProcessor>(
    _ esr: UInt64, _ p: inout P, controller: inout VGicv3,
    effect: (ArmGuestEffect) -> Void
  ) -> Step {
    let ec = (esr >> 26) & 63
    if ec == 0x24 { return memory(esr: esr, &p) }
    if ec == 0x20 || ec == 0x21 {
      let address = ((p.read(ArmEL2Field.hpfar) & 0xff_ffff_fff0) << 8)
        | (p.read(ArmEL2Field.far) & 0xfff)
      return .exit(
        ExitRecord(
          reason: .exception, address: address, width: 0, write: false,
          data: esr, registerIndex: 0), length: 0)
    }
    // Architectural debug exceptions routed to the hypervisor are debug
    // exits on every implementation: hardware breakpoints and watchpoints,
    // software step, AArch32 BKPT/vector catch and AArch64 BRK. Their ESR is
    // syndrome evidence; the stopped register bank carries the exact program
    // state. They are not guest exceptions merely because aarch64 reports
    // them synchronously.
    if (0x30...0x35).contains(ec) || ec == 0x38 || ec == 0x3a || ec == 0x3c {
      return .exit(plain(.debug, ec, data: esr), length: 0)
    }

    let counter = p.physicalCounter()
    let pending = controller.highestInterrupt(for: configuration.index) != nil
    var kernelSelector: UInt64?
    if let record = armSystemExit(
      esr: esr, interruptPending: pending,
      allow: { selector, write in
        if Self.kernelSystemRegister(selector, write: write) {
          kernelSelector = selector
          return false
        }
        return true
      },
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
      default:
        return .exit(record, length: 4)
      }
    }

    if kernelSelector != nil {
      return timerSystemRegister(esr, &p, at: counter, controller: &controller) ? .resume : .failed
    }
    // WFI with an interrupt already pending completes as a no-op rather
    // than sleeping. `armSystemExit` deliberately leaves that case here.
    if ec == 1, pending {
      advance()
      return .resume
    }

    // Synchronous traps the kernel does not classify as a §23.3 exit remain
    // exact guest exceptions. Their syndrome is evidence in the data word;
    // the target-register field stays zero because this is neither MMIO nor
    // a system-register exit.
    return .exit(plain(.exception, ec, data: esr), length: 0)
  }

  // MARK: Running

  private mutating func publishSteal<P: ArmProcessor>(_ p: inout P) {
    guard stealRecordEnabled,
      let record = p.guestRecord(
        physical: configuration.stealTimeRecord, length: StealTimeAccount.recordSize)
    else { return }
    if !steal.publish(to: record, format: .arm, barrier: {}) { stealRecordEnabled = false }
  }

  /// Run the guest until an exit is owed to the VMM, the host needs the CPU,
  /// or `slice` physical-counter ticks have passed. The caller armed the run
  /// (`VirtualCpuState.begin`) and passes the machine's serialized vGIC.
  ///
  /// On a VMID machine this no-allocator form cannot prove which translation
  /// context hardware will install, so it fails closed before entry.
  public mutating func run<P: ArmProcessor>(
    _ p: inout P, controller: inout VGicv3, slice: UInt64,
    effect: (ArmGuestEffect) -> Void
  ) -> ArmRunOutcome {
    guard !configuration.vmid else {
      failed = true
      return .failed
    }
    return runAssigned(
      &p, controller: &controller, slice: slice, vpe: nil, target: nil,
      moveVpe: { _ in false }, effect: effect)
  }

  /// Run with this vCPU's GICv4.1 vPE resident on the logical CPU executing
  /// the call. `moveVpe` publishes the returned VMOVP and the synchronization
  /// that proves it completed; it is used only when the serialized vCPU has
  /// migrated since the vPE last ran. Direct-injection state never changes
  /// the guest-visible outcome contract: failure to establish or retire it
  /// cleanly is consistency failure, never a fallback while hardware may own
  /// the vPE.
  public mutating func run<P: ArmProcessor>(
    _ p: inout P, controller: inout VGicv3, slice: UInt64,
    vpe: inout GICv4Vpe, target: GICv4VpeTarget, moveVpe: (ItsCommand) -> Bool,
    effect: (ArmGuestEffect) -> Void
  ) -> ArmRunOutcome {
    guard !configuration.vmid else {
      failed = true
      return .failed
    }
    return runAssigned(
      &p, controller: &controller, slice: slice, vpe: &vpe, target: target,
      moveVpe: moveVpe, effect: effect)
  }

  /// Run after leasing the machine-wide VMID on the logical CPU executing
  /// this call. `lease` belongs to the whole virtual machine, not this vCPU:
  /// migration within a live allocator generation intentionally preserves the
  /// identifier. When the allocator reports a new-generation local obligation,
  /// the processor invalidation completes before the VMID field is written and
  /// before any entry.
  public mutating func run<P: ArmProcessor>(
    _ p: inout P, controller: inout VGicv3, slice: UInt64,
    vmidLease: borrowing ArmVmidLease, allocator: borrowing ArmVmidAllocator,
    cpu: Int, pause: () -> Void,
    effect: (ArmGuestEffect) -> Void
  ) -> ArmRunOutcome {
    let assignment = allocator.assign(vmidLease, cpu: cpu, pause: pause)
    if assignment.flushLocal { p.invalidateVMIDTranslations() }
    p.write(ArmEL2Field.vmid, UInt64(assignment.vmid))
    return runAssigned(
      &p, controller: &controller, slice: slice, vpe: nil, target: nil,
      moveVpe: { _ in false }, effect: effect)
  }

  /// The VMID-taking form with GICv4.1 direct injection. `target.cpu` must
  /// name the same logical CPU whose VMID assignment is used; disagreement is
  /// machine-composition corruption and fails closed before entry.
  public mutating func run<P: ArmProcessor>(
    _ p: inout P, controller: inout VGicv3, slice: UInt64,
    vmidLease: borrowing ArmVmidLease, allocator: borrowing ArmVmidAllocator,
    cpu: Int, pause: () -> Void,
    vpe: inout GICv4Vpe, target: GICv4VpeTarget, moveVpe: (ItsCommand) -> Bool,
    effect: (ArmGuestEffect) -> Void
  ) -> ArmRunOutcome {
    guard cpu >= 0 && UInt32(cpu) == target.cpu else {
      failed = true
      return .failed
    }
    let assignment = allocator.assign(vmidLease, cpu: cpu, pause: pause)
    if assignment.flushLocal { p.invalidateVMIDTranslations() }
    p.write(ArmEL2Field.vmid, UInt64(assignment.vmid))
    return runAssigned(
      &p, controller: &controller, slice: slice, vpe: &vpe, target: target,
      moveVpe: moveVpe, effect: effect)
  }

  private mutating func runAssigned<P: ArmProcessor>(
    _ p: inout P, controller: inout VGicv3, slice: UInt64,
    vpe: UnsafeMutablePointer<GICv4Vpe>?, target: GICv4VpeTarget?,
    moveVpe: (ItsCommand) -> Bool,
    effect: (ArmGuestEffect) -> Void
  ) -> ArmRunOutcome {
    guard !failed else { return .failed }
    switch completion.resume() {
    case .incomplete: return .incomplete
    case .enter: break
    case .advance(let length):
      if length != 0 { advance(UInt64(length)) }
    case .load(let value, let length):
      if let access {
        access.completeLoad(value) { register, word in
          setRegister(register, word)
        }
      }
      if length != 0 { advance(UInt64(length)) }
    }
    access = nil
    publishSteal(&p)
    if halted || resumeHalted {
      halted = false
      resumeHalted = false
      kicked = false
    }

    // The vPE becomes resident only once the time slice admits a first
    // entry; a zero-length or already-expired slice must not move interrupt
    // state for a guest that will not run. Once loaded it remains resident
    // across kernel-handled resume entries and is retired on every outcome
    // of this serialized run.
    var residentVpe = false
    let start = p.physicalCounter()
    steal.scheduled(at: nanoseconds(sinceOrigin: start))
    var outcome = ArmRunOutcome.preempted
    entryLoop: while true {
      let now = p.physicalCounter()
      let used = now &- start
      if used >= slice { break }
      serviceTimer(&p, at: now, controller: &controller)
      injectInterrupts(&p, controller: &controller)
      if let vpe, let target, !residentVpe {
        // A migration VMOVP is transactional at the physical-ITS closure:
        // when it cannot be proven complete the vCPU must not enter, because
        // the interrupt target hardware would use is unknowable.
        guard
          let groups = controller.groupEnables(configuration.index),
          let pendingBase = vpe.pointee.load(
            cpu: target.cpu, redistributor: target.redistributor, itsList: target.itsList,
            group0: groups.group0, group1: groups.group1, move: moveVpe)
        else {
          failed = true
          outcome = .failed
          break entryLoop
        }
        p.writeVpePendingBase(redistributor: target.redistributor, value: pendingBase)
        residentVpe = true
      }
      p.write(ArmEL2Field.elr, pc)
      p.write(ArmEL2Field.spsr, pstate)
      p.write(ArmEL2Field.spEL1, spEL1.pointee)
      switch p.enter(registers: registers, spEL1: spEL1) {
      case .trap:
        break
      case .hostInterrupt:
        break entryLoop
      case .canceled:
        outcome = .exit(canceledExit())
        break entryLoop
      case .failed:
        failed = true
        outcome = .failed
        break entryLoop
      }
      pc = p.read(ArmEL2Field.elr)
      pstate = p.read(ArmEL2Field.spsr)
      importTimer(&p, at: p.physicalCounter(), controller: &controller)
      let esr = p.read(ArmEL2Field.esr)
      let step = handle(esr, &p, controller: &controller, effect: effect)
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

    // The doorbell bit is architectural evidence about the state the vCPU is
    // being left in: a halted vCPU is woken by the default doorbell, while a
    // runnable or preempted one must not pay for a spurious host interrupt.
    if residentVpe, let vpe, let target {
      guard
        let readback = p.parkVpePendingBase(redistributor: target.redistributor, blocking: halted),
        vpe.pointee.put(readback: readback) != nil
      else {
        failed = true
        return .failed
      }
    }

    // Preserve the historical failure boundary: a failed entry or context
    // classification neither publishes nor ages steal time as though a valid
    // scheduling interval had completed.
    guard !failed else { return .failed }
    let end = p.physicalCounter()
    // A guest stopped at WFI is idle rather than runnable while its creator
    // waits; every other preempted or exiting vCPU was ready to continue.
    steal.descheduled(at: nanoseconds(sinceOrigin: end), runnable: !halted)
    publishSteal(&p)
    return outcome
  }
}
