/// rv64 hardware performance-counter support behind Tarwin's
/// `PerformanceSession` objects (section 28.3).
///
/// The hard-lockup heartbeat and native-probe instruction meter already own
/// one hpmcounter each. This file owns the remaining architecture-specific
/// pieces of profiling: exact SBI PMU event encodings, privilege-filter
/// evidence, discovery of overflow-capable programmable counters, allocation
/// disjoint from the lifetime counter owners, counting-only and sampling
/// programs, width-aware accounting and the stop/drain/restart sequence
/// needed when Sscofpmf delivers one shared
/// local-counter-overflow interrupt for several profiling counters.
///
/// This is deliberately not the performance-session object implementation.
/// Session lifetime, thread and process attribution, the `Debug` resource,
/// call-chain capture and sample ring publication belong to the composition.
/// The architecture surface makes those composition operations possible
/// without allocation on the hot path and without misusing firmware hints as
/// machine proof.
///
/// SBI's privilege-filter bits are specified as hints. Tarwin therefore
/// requires explicit platform evidence that firmware implements them exactly
/// before a profiling counter is admitted. Without that evidence user, guest
/// and supervisor events could be mixed invisibly. Virtual-user and
/// virtual-supervisor modes are always inhibited here: guest performance
/// ownership belongs to the hypervisor composition, never to a host session
/// that happens to be running on the same hart.

/// Hardware general events of SBI 2.0's PMU extension. These are architectural
/// event selectors, not promises that a particular hart implements the event.
public enum Rv64PerformanceGeneralEvent: UInt16, Equatable, Sendable {
  case cpuCycles = 1
  case instructions = 2
  case cacheReferences = 3
  case cacheMisses = 4
  case branchInstructions = 5
  case branchMisses = 6
  case busCycles = 7
  case stalledCyclesFrontend = 8
  case stalledCyclesBackend = 9
  case referenceCPUCycles = 10
}

/// The cache or cache-like structure named by an SBI hardware cache event.
public enum Rv64PerformanceCacheTarget: UInt8, Equatable, Sendable {
  case level1Data = 0
  case level1Instruction = 1
  case lastLevel = 2
  case dataTLB = 3
  case instructionTLB = 4
  case branchPredictor = 5
  case numaNode = 6
}

/// The operation counted by an SBI hardware cache event.
public enum Rv64PerformanceCacheOperation: UInt8, Equatable, Sendable {
  case read = 0
  case write = 1
  case prefetch = 2
}

/// Whether an SBI hardware cache event counts accesses or misses.
public enum Rv64PerformanceCacheResult: UInt8, Equatable, Sendable {
  case access = 0
  case miss = 1
}

/// One exact SBI PMU hardware event encoding.
///
/// `index` is the 20-bit `event_idx` value passed to SBI and `data` is its
/// accompanying 64-bit `event_data`. There is no public raw initializer:
/// deprecated type-2 raw events, nonzero reserved general/cache event data,
/// malformed cache codes and nonzero type codes cannot be constructed and
/// later interpreted as valid machine evidence. Implementation-specific raw
/// v2 events are possible only through `rawV2`, which enforces the SBI
/// 56-bit `mhpmevent` payload boundary.
public struct Rv64PerformanceEvent: Equatable, Sendable {
  public let index: UInt64
  public let data: UInt64

  private init(index: UInt64, data: UInt64) {
    self.index = index
    self.data = data
  }

  /// Encode a hardware general event. General events have no event data;
  /// every nonzero data value is reserved by SBI 2.0.
  @_semantics("tarwin.context.any")
  public static func general(_ event: Rv64PerformanceGeneralEvent) -> Self {
    Self(index: UInt64(event.rawValue), data: 0)
  }

  /// Encode a hardware cache event. The SBI code layout is cache identifier
  /// in bits 15...3, operation in bits 2...1 and result in bit zero, beneath
  /// event type one in bits 19...16.
  @_semantics("tarwin.context.any")
  public static func cache(
    target: Rv64PerformanceCacheTarget,
    operation: Rv64PerformanceCacheOperation,
    result: Rv64PerformanceCacheResult
  ) -> Self {
    let code = (UInt64(target.rawValue) << 3)
      | (UInt64(operation.rawValue) << 1)
      | UInt64(result.rawValue)
    return Self(index: (UInt64(1) << 16) | code, data: 0)
  }

  /// Encode an implementation-specific raw v2 event. Nil means the payload
  /// uses bits outside the lower 56 bits that SBI may program through a
  /// 64-bit `mhpmevent` CSR. The deprecated type-2 form is never produced.
  @_semantics("tarwin.context.any")
  public static func rawV2(eventData: UInt64) -> Self? {
    guard eventData & 0xff00_0000_0000_0000 == 0 else { return nil }
    return Self(index: UInt64(3) << 16, data: eventData)
  }

  /// Whether this is a hardware counter event. This surface intentionally
  /// does not encode firmware events: firmware counters have no Sscofpmf
  /// overflow bit and therefore cannot implement Tarwin's sampling contract
  /// through the architectural interrupt path.
  @_semantics("tarwin.context.any")
  public var isHardware: Bool { true }
}

/// Which non-guest privilege modes a profiling counter counts.
///
/// The hypervisor bits VUINH and VSINH and the machine-mode bit MINH are
/// always set. A host performance session must not silently include guest
/// execution merely because a virtual CPU was resident on the hart, and
/// machine-mode firmware time is not the thread or process being profiled.
public enum Rv64PerformancePrivilege: UInt8, Equatable, Sendable {
  /// User-mode execution only.
  case user = 0
  /// Supervisor-mode execution only.
  case supervisor = 1
  /// User and supervisor execution, still excluding guests and machine mode.
  case userAndSupervisor = 2

  @_semantics("tarwin.context.any")
  public var countsUser: Bool { self != .supervisor }

  @_semantics("tarwin.context.any")
  public var countsSupervisor: Bool { self != .user }

  /// The exact SBI configure flags for this privilege selection. Bit zero
  /// (skip matching), bit two (auto-start) and every reserved bit remain
  /// clear; counter choice and start are separate exact transactions.
  @_semantics("tarwin.context.any")
  public var configurationFlags: UInt64 {
    var flags = Rv64PMU.configInhibitVirtualUser
      | Rv64PMU.configInhibitVirtualSupervisor
      | Rv64PMU.configInhibitMachine
    if !countsUser { flags |= Rv64PMU.configInhibitUser }
    if !countsSupervisor { flags |= Rv64PMU.configInhibitSupervisor }
    return flags
  }
}

/// Machine evidence required before a profiling counter can be programmed.
/// It has the same two hardware facts as instruction-meter admission:
/// supervisor read permission through mcounteren-shaped evidence and a
/// platform contract that SBI privilege-filtering hints are exact. Unlike
/// the meter this evidence is used for dynamically owned counters, so the
/// type is named for the profiling surface rather than for one permanent
/// consumer.
public struct Rv64PerformanceFilteringEvidence: Equatable, Sendable {
  /// mcounteren-shaped admission evidence. Bits 3...31 are the hpmcounter
  /// gates relevant to profiling; bits zero through two are fixed counters
  /// and are not programmable profiling counters.
  public let machineCounterAccess: UInt64

  /// Nil means either filtering is not contractually exact or the admission
  /// word carries bits outside the architectural counter-enable namespace.
  @_semantics("tarwin.context.any")
  public init?(machineCounterAccess: UInt64, exactPrivilegeFiltering: Bool) {
    guard exactPrivilegeFiltering,
      machineCounterAccess & ~Rv64CounterEnable.knownBits == 0
    else { return nil }
    self.machineCounterAccess = machineCounterAccess
  }

  /// Whether supervisor software may read hpmcounter`index` under this
  /// evidence. Fixed counters are never programmable profiling counters.
  @_semantics("tarwin.context.any")
  public func admitsHpm(_ index: UInt8) -> Bool {
    guard let bit = Rv64CounterEnable.hpm(index) else { return false }
    return machineCounterAccess & bit != 0
  }
}

/// Why an overflow-capable counter inventory cannot be machine evidence.
public enum Rv64PerformanceCounterInventoryFailure: UInt8, Error, Equatable, Sendable {
  /// The SBI PMU extension is absent or its first transport probe failed.
  case pmuUnavailable = 0
  /// Firmware did not answer the logical-counter count.
  case counterCountUnavailable = 1
  /// A logical counter inside the reported namespace had no readable info.
  case counterInfoUnavailable = 2
  /// counter_info carried reserved bits, a duplicate hpm CSR or inconsistent
  /// post-configuration evidence.
  case malformedCounterInfo = 3
  /// No programmable hpmcounter3...31 exists in the reported namespace.
  case noProgrammableCounters = 4
}

/// The hart-local inventory of programmable hardware performance counters.
///
/// The inventory is intentionally separate from acquisition. Firmware's
/// logical-counter namespace may be sparse and may interleave firmware
/// counters with hardware counters, so discovery scans it once and stores
/// the exact logical index and width of each hpmcounter in fixed inline
/// tables. Later session operations never rescan the namespace and never
/// allocate proportional to the number of profiling sessions.
@safe public struct Rv64PerformanceCounterInventory: Sendable {
  private var logicalByHpm: InlineArray<32, UInt64>
  private var widthByHpm: InlineArray<32, UInt8>

  /// Bits of hpmcounter3...31 present exactly once as programmable hardware
  /// counters. Bits zero through two are always clear.
  public let programmableHpmMask: UInt32

  private init(
    logicalByHpm: InlineArray<32, UInt64>,
    widthByHpm: InlineArray<32, UInt8>,
    programmableHpmMask: UInt32
  ) {
    self.logicalByHpm = logicalByHpm
    self.widthByHpm = widthByHpm
    self.programmableHpmMask = programmableHpmMask
  }

  /// Probe firmware's complete logical-counter namespace. Reserved
  /// counter-info bits are malformed evidence even when they belong to a
  /// counter Tarwin will not use, because silently accepting non-SBI-2.0
  /// firmware would make ownership and type interpretation uncertain.
  /// Duplicate hpm CSR aliases are likewise malformed rather than an
  /// implementation choice: two logical counters writing one architectural
  /// hpmcounter cannot be owned independently.
  @_semantics("tarwin.context.any")
  public static func probe<M: Rv64PerformanceMachine>(
    machine: inout M
  ) -> Result<Self, Rv64PerformanceCounterInventoryFailure> {
    guard machine.pmuPresent() else { return .failure(.pmuUnavailable) }
    guard let count = machine.pmuCounterCount() else {
      return .failure(.counterCountUnavailable)
    }

    var logicalByHpm = InlineArray<32, UInt64>(repeating: UInt64.max)
    var widthByHpm = InlineArray<32, UInt8>(repeating: 0)
    var programmableHpmMask: UInt32 = 0
    var logical: UInt64 = 0
    while logical < count {
      guard let raw = machine.pmuCounterInfo(logical) else {
        return .failure(.counterInfoUnavailable)
      }
      let info = Rv64PMUCounterInfo(rawValue: raw)
      guard info.isWellFormed else { return .failure(.malformedCounterInfo) }
      if !info.isFirmware, let hpm = info.hpmIndex {
        let index = Int(hpm)
        guard logicalByHpm[index] == UInt64.max else {
          return .failure(.malformedCounterInfo)
        }
        logicalByHpm[index] = logical
        widthByHpm[index] = info.width
        if let bit = Rv64CounterOverflowBits.bit(ofHpm: hpm) {
          programmableHpmMask |= bit
        }
      }
      logical &+= 1
      if logical == 0 { break }
    }

    guard programmableHpmMask != 0 else { return .failure(.noProgrammableCounters) }
    return .success(Self(
      logicalByHpm: logicalByHpm,
      widthByHpm: widthByHpm,
      programmableHpmMask: programmableHpmMask))
  }

  /// The SBI logical index of one hpmcounter, or nil when the inventory did
  /// not contain that counter exactly once.
  @_semantics("tarwin.context.any")
  public func logicalIndex(ofHpm index: UInt8) -> UInt64? {
    guard index >= 3, index <= 31 else { return nil }
    let logical = logicalByHpm[Int(index)]
    return logical == UInt64.max ? nil : logical
  }

  /// Implemented width in bits of one hpmcounter, or nil when absent.
  @_semantics("tarwin.context.any")
  public func width(ofHpm index: UInt8) -> UInt8? {
    guard index >= 3, index <= 31, logicalIndex(ofHpm: index) != nil else { return nil }
    return widthByHpm[Int(index)]
  }

  /// Whether the inventory contains a counter as an overflow-capable
  /// programmable hpmcounter.
  @_semantics("tarwin.context.any")
  public func containsHpm(_ index: UInt8) -> Bool {
    logicalIndex(ofHpm: index) != nil
  }
}

/// One programmable hpmcounter admitted for profiling.
public struct Rv64PerformanceCounter: Equatable, Sendable {
  /// SBI logical counter index used in start and stop transactions.
  public let logicalIndex: UInt64
  /// Architectural hpmcounter number and scountovf bit number.
  public let hpmIndex: UInt8
  /// Implemented bits of the architectural counter.
  public let width: UInt8

  @_semantics("tarwin.context.any")
  public init?(logicalIndex: UInt64, hpmIndex: UInt8, width: UInt8) {
    guard hpmIndex >= 3, hpmIndex <= 31, width >= 1, width <= 64 else { return nil }
    self.logicalIndex = logicalIndex
    self.hpmIndex = hpmIndex
    self.width = width
  }

  @_semantics("tarwin.context.any")
  public init?(logicalIndex: UInt64, info: Rv64PMUCounterInfo) {
    guard info.isWellFormed, !info.isFirmware, let hpm = info.hpmIndex else { return nil }
    self.init(logicalIndex: logicalIndex, hpmIndex: hpm, width: info.width)
  }

  /// The implemented low bits of the counter.
  @_semantics("tarwin.context.any")
  public var counterMask: UInt64 {
    width == 64 ? .max : (UInt64(1) << UInt64(width)) - 1
  }

  /// The narrowest counter width Tarwin's performance-session composition
  /// admits. A narrower hpmcounter is real hardware, but it cannot hold the
  /// architecture-neutral maximum sampling period in its upper half and is
  /// not a session counter.
  public static let minimumWidth: UInt8 = 32

  /// The longest sample period this object accepts. A period may occupy at
  /// most the counter's upper half: loading its negation leaves the top
  /// implemented bit set until overflow. Exactly half the modulus is valid,
  /// so a 32-bit counter accepts the architecture-neutral 2^31 maximum.
  @_semantics("tarwin.context.any")
  public var longestPeriod: UInt64 {
    UInt64(1) << UInt64(width - 1)
  }

  /// The 64-counter SBI window base containing this logical counter.
  @_semantics("tarwin.context.any")
  public var sbiBase: UInt64 { logicalIndex & ~UInt64(63) }

  /// The one-bit mask naming this counter inside its SBI window.
  @_semantics("tarwin.context.any")
  public var sbiMask: UInt64 { UInt64(1) << (logicalIndex & 63) }

  /// The scountovf bit naming this hpmcounter.
  @_semantics("tarwin.context.any")
  public var overflowBit: UInt32 {
    UInt32(1) << hpmIndex
  }

  /// The initial counter value for a sample period, masked to implemented
  /// width. Nil means the period is zero or too long for exact overflow
  /// accounting on this counter. A counting-only program uses
  /// `initialCountingValue` instead; zero is not a sampling period.
  @_semantics("tarwin.context.any")
  public func initialValue(period: UInt64) -> UInt64? {
    guard period >= 1, period <= longestPeriod else { return nil }
    return (0 &- period) & counterMask
  }

  /// The initial value of a counting-only program. Even when no sample is
  /// requested, a counter narrower than sixty-four bits needs periodic
  /// overflow checkpoints: they fold the widened total before interrupt
  /// latency can alias a whole counter modulus. Using the counter's longest
  /// exact half-width period gives the same slack discipline as sampling
  /// while never publishing the checkpoint itself as a performance sample.
  /// Nil means the counter is narrower than Tarwin's session-counter floor.
  @_semantics("tarwin.context.any")
  public func initialCountingValue() -> UInt64? {
    guard width >= Self.minimumWidth else { return nil }
    return (0 &- longestPeriod) & counterMask
  }
}

/// A validated profiling-counter program: counter, event, privilege filter
/// and sampling period. `period` zero is a counting-only program in the same
/// shape as Tarwin's architecture-neutral counter selection: it still uses
/// overflow as a width checkpoint where the hart provides it, but a checkpoint
/// never becomes a call-chain sample. The event is architecture evidence,
/// while session attribution remains composition state.
public struct Rv64PerformanceCounterProgram: Equatable, Sendable {
  public let counter: Rv64PerformanceCounter
  public let event: Rv64PerformanceEvent
  public let privilege: Rv64PerformancePrivilege
  public let period: UInt64
  /// Events between overflow interrupts. For a sampling program this is
  /// `period`; for a counting-only program it is the counter's width
  /// checkpoint, which is accounting evidence rather than a sample boundary.
  public let overflowPeriod: UInt64
  /// The reload value that makes the counter overflow after `overflowPeriod`
  /// events, masked to the implemented width.
  public let initialValue: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    counter: Rv64PerformanceCounter,
    event: Rv64PerformanceEvent,
    privilege: Rv64PerformancePrivilege,
    period: UInt64
  ) {
    guard counter.width >= Rv64PerformanceCounter.minimumWidth else { return nil }
    let overflowPeriod: UInt64
    let initialValue: UInt64
    if period == 0 {
      guard let countingInitial = counter.initialCountingValue() else { return nil }
      overflowPeriod = counter.longestPeriod
      initialValue = countingInitial
    } else {
      guard let samplingInitial = counter.initialValue(period: period) else { return nil }
      overflowPeriod = period
      initialValue = samplingInitial
    }
    self.counter = counter
    self.event = event
    self.privilege = privilege
    self.period = period
    self.overflowPeriod = overflowPeriod
    self.initialValue = initialValue
  }

  /// Whether overflow boundaries are performance samples. Counting-only
  /// overflow checkpoints are fold-and-restart evidence only.
  @_semantics("tarwin.context.any")
  public var samplesOverflow: Bool { period != 0 }
}

/// Why no profiling counter could be acquired.
public enum Rv64PerformanceCounterAcquireFailure: UInt8, Error, Equatable, Sendable {
  /// Every hpmcounter is absent, inaccessible through mcounteren evidence or
  /// already owned by the watchdog, instruction meter or another session.
  case noUnownedCounter = 0
  /// An unowned counter exists, but none is wide enough for the requested
  /// sample period.
  case periodExceedsCounters = 1
  /// No otherwise usable counter accepted the event and exact privilege
  /// configuration.
  case eventUnsupported = 2
  /// Firmware configured a different logical counter than the exact one-bit
  /// candidate it was given.
  case malformedFirmwareSelection = 3
  /// The selected counter's information could not be re-read after
  /// configuration.
  case counterInfoUnavailable = 4
  /// The selected counter's information changed or became malformed.
  case malformedCounterInfo = 5
  /// Overflow ownership changed concurrently. The configured counter was
  /// stopped before this failure was returned.
  case ownershipConflict = 6
}

/// Acquire operations for profiling counters.
public enum Rv64PerformanceCounterAcquisition {
  /// Configure one overflow-capable hpmcounter without starting it.
  ///
  /// Candidates are considered in architectural order. The fixed-cycle and
  /// instruction counters are excluded because they have no scountovf bit;
  /// firmware counters are excluded for the same reason. Each candidate uses
  /// a one-bit SBI configure mask, making a different firmware answer
  /// malformed evidence instead of an acceptable second choice. Inventory
  /// information is re-read after configuration so a firmware race cannot
  /// silently substitute another width or hardware identity.
  ///
  /// On success the hpmcounter's profiling bit is installed in `ownership`
  /// before the program is returned. On every failure the bit is absent and
  /// any configured candidate has been stopped with reset where firmware
  /// provided a valid counter identity to stop.
  @_semantics("tarwin.context.any")
  public static func acquire<M: Rv64PerformanceCounterMachine>(
    event: Rv64PerformanceEvent,
    privilege: Rv64PerformancePrivilege,
    period: UInt64,
    inventory: Rv64PerformanceCounterInventory,
    evidence: Rv64PerformanceFilteringEvidence,
    ownership: inout Rv64CounterOverflowOwnership,
    machine: inout M
  ) -> Result<Rv64PerformanceCounterProgram, Rv64PerformanceCounterAcquireFailure> {
    var sawUnowned = false
    var sawPeriodCapable = false

    var hpm: UInt8 = 3
    while hpm <= 31 {
      defer { hpm &+= 1 }
      guard let logical = inventory.logicalIndex(ofHpm: hpm),
        let width = inventory.width(ofHpm: hpm),
        evidence.admitsHpm(hpm),
        ownership.owner(ofHpm: hpm) == .unowned,
        let counter = Rv64PerformanceCounter(
          logicalIndex: logical, hpmIndex: hpm, width: width)
      else { continue }
      sawUnowned = true
      let periodCapable: Bool
      if counter.width < Rv64PerformanceCounter.minimumWidth {
        periodCapable = false
      } else if period == 0 {
        periodCapable = counter.initialCountingValue() != nil
      } else {
        periodCapable = counter.initialValue(period: period) != nil
      }
      guard periodCapable else { continue }
      sawPeriodCapable = true

      guard let selected = machine.pmuConfigureMatching(
        base: counter.sbiBase,
        mask: counter.sbiMask,
        flags: privilege.configurationFlags,
        event: event.index,
        eventData: event.data)
      else { continue }

      guard selected == logical else {
        if selected & ~UInt64(63) == counter.sbiBase || selected < 64 {
          let selectedBase = selected & ~UInt64(63)
          let selectedMask = UInt64(1) << (selected & 63)
          _ = machine.pmuStopCounter(
            base: selectedBase, mask: selectedMask, flags: Rv64PMU.stopReset)
        }
        return .failure(.malformedFirmwareSelection)
      }

      guard let configuredRaw = machine.pmuCounterInfo(logical) else {
        _ = machine.pmuStopCounter(
          base: counter.sbiBase, mask: counter.sbiMask, flags: Rv64PMU.stopReset)
        return .failure(.counterInfoUnavailable)
      }
      let configuredInfo = Rv64PMUCounterInfo(rawValue: configuredRaw)
      guard let configuredCounter = Rv64PerformanceCounter(
        logicalIndex: logical, info: configuredInfo),
        configuredCounter == counter
      else {
        _ = machine.pmuStopCounter(
          base: counter.sbiBase, mask: counter.sbiMask, flags: Rv64PMU.stopReset)
        return .failure(.malformedCounterInfo)
      }

      guard ownership.acquireProfiling(hpm) else {
        _ = machine.pmuStopCounter(
          base: counter.sbiBase, mask: counter.sbiMask, flags: Rv64PMU.stopReset)
        return .failure(.ownershipConflict)
      }
      guard let program = Rv64PerformanceCounterProgram(
        counter: configuredCounter, event: event, privilege: privilege, period: period)
      else {
        _ = machine.pmuStopCounter(
          base: counter.sbiBase, mask: counter.sbiMask, flags: Rv64PMU.stopReset)
        _ = ownership.releaseProfiling(hpm)
        return .failure(.periodExceedsCounters)
      }
      return .success(program)
    }

    if !sawUnowned { return .failure(.noUnownedCounter) }
    if !sawPeriodCapable { return .failure(.periodExceedsCounters) }
    return .failure(.eventUnsupported)
  }
}

/// The machine boundary used by profiling counters. It is the instruction
/// meter's boundary rather than a parallel PMU abstraction: configuration,
/// start, stop and direct hpm reads must agree with the lifetime counter
/// owners because all of them allocate from one architectural hpmcounter
/// namespace on the hart.
public protocol Rv64PerformanceCounterMachine: Rv64InstructionMeterMachine {}

/// What one stopped overflow account reports. `delta` is the width-aware
/// forward count since the previous checkpoint. `periods` is the exact number
/// of event-count sampling boundaries represented by the accumulated sample
/// progress; because the counter keeps running after its first overflow, a
/// delayed interrupt can cover more than one boundary even though only one
/// sticky overflow interrupt was delivered. `excess` is the remaining event
/// count already credited to the next period. `inconsistent` means the
/// observed modular count is smaller than the count required to overflow, so
/// at least one whole counter modulus was lost to aliasing or machine state
/// was reset outside this owner.
public struct Rv64PerformanceOverflowStop: Equatable, Sendable {
  public let delta: UInt64
  public let total: UInt64
  public let periods: UInt64
  public let excess: UInt64
  public let inconsistent: Bool
}

/// Result of stopping one profiling counter for a routed overflow.
public enum Rv64PerformanceOverflowStopResult: Equatable, Sendable {
  /// The counter was stopped and its accounting advanced exactly once.
  case stopped(Rv64PerformanceOverflowStop)
  /// This counter is not running or is already waiting for an overflow
  /// restart.
  case notRunning
  /// Its scountovf bit was not present in the current machine read.
  case notOverflowing
  /// Firmware refused the stop transaction. Accounting is unchanged.
  case stopFailed(Int64)
  /// The stop succeeded but the architectural counter could not be read.
  /// The measurement is terminally suspect rather than silently shortened.
  case counterUnreadable
}

/// The hart-local accounting state of one acquired profiling counter.
///
/// The object is small fixed state and performs no allocation. A running
/// counter can be read at any time; context-switch composition normally
/// pauses it, keeps `total`, and resumes it without resetting the hardware
/// value. Overflow handling is split into stop and restart operations so the
/// profiling owner can stop every simultaneous counter, acknowledge the
/// shared `sip.LCOFIP` bit once, and only then restart them. Acknowledging
/// inside the first drain could erase evidence for counters not yet stopped.
@safe public struct Rv64ProfiledCounter: Equatable, Sendable {
  public let program: Rv64PerformanceCounterProgram

  /// Width-widened events attributed to this counter since its first start.
  public private(set) var total: UInt64 = 0
  /// Whether the hardware counter is currently started.
  public private(set) var running = false
  /// Whether it was stopped for an overflow and still needs its restart.
  public private(set) var awaitingOverflowRestart = false
  /// Whether counter access was lost after the stop, making the measurement
  /// incomplete. Composition must not publish the session as exact evidence.
  public private(set) var measurementLost = false
  /// Number of event-count sampling boundaries consumed by overflow stops.
  /// This may increase by more than one for one interrupt when interrupt
  /// latency allowed several event periods to pass before the counter was
  /// stopped.
  public private(set) var completedSamples: UInt64 = 0
  /// Number of overflow stops whose modular count was inconsistent with the
  /// period that should have produced the overflow.
  public private(set) var inconsistentOverflows: UInt64 = 0
  /// Sampling boundaries completed by the overflow stop currently waiting
  /// for its restart. Zero means the pending stop was a counting checkpoint
  /// or inconsistent machine evidence. This is exact interrupt-generation
  /// state for the overflow router, not a sample count to serialize twice.
  public private(set) var stoppedOverflowPeriods: UInt64 = 0
  /// Whether the overflow stop currently waiting for its restart had modular
  /// evidence inconsistent with the period that should have produced it.
  public private(set) var stoppedOverflowInconsistent = false

  private var lastRaw: UInt64 = 0
  private var sampleProgress: UInt64 = 0
  private var pendingExcess: UInt64 = 0
  private var startedOnce = false

  @_semantics("tarwin.context.any")
  public init(program: Rv64PerformanceCounterProgram) {
    self.program = program
  }

  /// Start the counter for its first sample period. A successful start is
  /// immediately followed by a read probe: a counter that cannot be read in
  /// supervisor mode is stopped with reset and never becomes profiling
  /// evidence. The probe's value is deliberately not used as a baseline;
  /// events between the successful start and that read belong to the first
  /// sample and are captured by the next width-aware delta. Once the counter
  /// is certainly running the hart-wide local-counter-overflow interrupt
  /// enable is opened; it is never closed by an individual counter because
  /// watchdog, meter and profiling owners share it. A failed first start
  /// rolls back the firmware configuration but leaves the acquisition's
  /// ownership bit installed: the caller still owns that token and must
  /// release it rather than offering the counter to another session.
  @_semantics("tarwin.context.any")
  public mutating func start<M: Rv64PerformanceCounterMachine>(_ machine: inout M) -> Bool {
    guard !startedOnce, !running, !awaitingOverflowRestart, !measurementLost else { return false }
    guard machine.pmuStartCounter(
      base: program.counter.sbiBase,
      mask: program.counter.sbiMask,
      flags: Rv64PMU.startSetInitialValue,
      initialValue: program.initialValue) == 0,
      machine.pmuReadHpmCounter(program.counter.hpmIndex) != nil
    else {
      _ = machine.pmuStopCounter(
        base: program.counter.sbiBase,
        mask: program.counter.sbiMask,
        flags: Rv64PMU.stopReset)
      return false
    }
    lastRaw = program.initialValue
    sampleProgress = 0
    stoppedOverflowPeriods = 0
    stoppedOverflowInconsistent = false
    running = true
    startedOnce = true
    // LCOFIE is hart-wide and never closed by an individual profiling
    // counter: watchdog, meter and session owners share it. Opening it only
    // after the counter is certainly running gives the same no-stale-take
    // ordering the watchdog uses.
    machine.enableCounterOverflowInterrupt()
    return true
  }

  /// Read and widen the counter. Nil means architectural read access is
  /// unavailable; neither checkpoint nor total advances, so a failed sample
  /// cannot masquerade as zero work.
  @_semantics("tarwin.context.any")
  public mutating func read<M: Rv64PerformanceCounterMachine>(_ machine: inout M) -> UInt64? {
    guard startedOnce, let sample = machine.pmuReadHpmCounter(program.counter.hpmIndex)
    else { return nil }
    let raw = sample & program.counter.counterMask
    let delta = Rv64InstructionMeter.advance(
      before: lastRaw, after: raw, width: program.counter.width)
    total &+= delta
    sampleProgress &+= delta
    lastRaw = raw
    return total
  }

  /// Stop counting without resetting the event mapping or hardware value.
  /// This is the context-switch-out operation. Nil means the counter was not
  /// in a resumable running state, firmware refused the stop, or the final
  /// read was unavailable. On a final-read failure the counter is stopped
  /// and `measurementLost` records that the session cannot be exact.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func pause<M: Rv64PerformanceCounterMachine>(_ machine: inout M) -> UInt64? {
    guard running, !awaitingOverflowRestart else { return nil }
    guard machine.pmuStopCounter(
      base: program.counter.sbiBase,
      mask: program.counter.sbiMask,
      flags: 0) == 0
    else { return nil }
    running = false
    guard let final = read(&machine) else {
      measurementLost = true
      return nil
    }
    return final
  }

  /// Resume after `pause` without loading a new initial value. SBI start
  /// flag zero preserves the counter's current value, so events do not skip
  /// backwards or forward across a thread switch. A counter stopped for an
  /// overflow cannot be resumed through this operation; only the overflow
  /// restart can re-arm its period.
  @_semantics("tarwin.context.any")
  public mutating func resume<M: Rv64PerformanceCounterMachine>(_ machine: inout M) -> Bool {
    guard startedOnce, !running, !awaitingOverflowRestart, !measurementLost else { return false }
    guard machine.pmuStartCounter(
      base: program.counter.sbiBase,
      mask: program.counter.sbiMask,
      flags: 0,
      initialValue: 0) == 0
    else { return false }
    running = true
    return true
  }

  /// Stop this counter after the shared overflow router attributed its bit
  /// to profiling. This method deliberately does not clear `sip.LCOFIP` and
  /// does not restart the counter. The composition first stops every bit in
  /// the routed mask, acknowledges the shared interrupt once, and then calls
  /// `restartAfterOverflow` for the same counters.
  @_semantics("tarwin.context.any")
  public mutating func stopForOverflow<M: Rv64PerformanceCounterMachine>(
    _ machine: inout M
  ) -> Rv64PerformanceOverflowStopResult {
    let overflowWord = machine.readSCounterOverflow()
    guard overflowWord <= UInt64(UInt32.max) else { return .notOverflowing }
    return stopForOverflow(pendingOverflows: UInt32(overflowWord), &machine)
  }

  /// The one-snapshot form of `stopForOverflow`. `pendingOverflows` must be
  /// the same validated `scountovf` bitmap the shared router attributed;
  /// reading status again after another owner has acknowledged would risk
  /// attaching this frame to a later counter generation. Even here the
  /// counter is stopped before accounting and is not restarted: the router
  /// acknowledges the shared pending bit only after every owned bit in that
  /// snapshot has stopped.
  @_semantics("tarwin.context.any")
  public mutating func stopForOverflow<M: Rv64PerformanceCounterMachine>(
    pendingOverflows: UInt32,
    _ machine: inout M
  ) -> Rv64PerformanceOverflowStopResult {
    guard running, !awaitingOverflowRestart, !measurementLost else { return .notRunning }
    guard pendingOverflows & program.counter.overflowBit != 0
    else { return .notOverflowing }
    let stopError = machine.pmuStopCounter(
      base: program.counter.sbiBase,
      mask: program.counter.sbiMask,
      flags: 0)
    guard stopError == 0 else { return .stopFailed(stopError) }
    running = false
    awaitingOverflowRestart = true
    stoppedOverflowPeriods = 0
    stoppedOverflowInconsistent = false

    guard let sample = machine.pmuReadHpmCounter(program.counter.hpmIndex) else {
      measurementLost = true
      return .counterUnreadable
    }
    let raw = sample & program.counter.counterMask
    let delta = Rv64InstructionMeter.advance(
      before: lastRaw, after: raw, width: program.counter.width)
    total &+= delta
    sampleProgress &+= delta
    lastRaw = raw

    let inconsistent = sampleProgress < program.overflowPeriod
    var periods: UInt64 = 0
    if inconsistent {
      inconsistentOverflows &+= 1
      pendingExcess = 0
    } else if program.samplesOverflow {
      periods = sampleProgress / program.overflowPeriod
      completedSamples &+= periods
      pendingExcess = sampleProgress % program.overflowPeriod
    } else {
      // A counting-only overflow is a width checkpoint, never a sample.
      // Its events are already in `total`; there is no period boundary to
      // publish and no excess to carry because every reload is the same
      // checkpoint value.
      pendingExcess = 0
    }
    sampleProgress = 0
    stoppedOverflowPeriods = periods
    stoppedOverflowInconsistent = inconsistent
    return .stopped(Rv64PerformanceOverflowStop(
      delta: delta,
      total: total,
      periods: periods,
      excess: pendingExcess,
      inconsistent: inconsistent))
  }

  /// Re-arm after the composition has acknowledged the shared overflow
  /// interrupt. Excess is folded into the reload value, so events that
  /// occurred between overflow and interrupt handling count toward the next
  /// period instead of being charged twice or discarded. Inconsistent modular
  /// evidence starts a clean period because a finite counter cannot
  /// reconstruct the whole moduli it failed to observe.
  @_semantics("tarwin.context.any")
  public mutating func restartAfterOverflow<M: Rv64PerformanceCounterMachine>(
    _ machine: inout M
  ) -> Bool {
    guard awaitingOverflowRestart, !running, !measurementLost else { return false }
    let initial = (program.initialValue &+ pendingExcess) & program.counter.counterMask
    guard machine.pmuStartCounter(
      base: program.counter.sbiBase,
      mask: program.counter.sbiMask,
      flags: Rv64PMU.startSetInitialValue,
      initialValue: initial) == 0
    else { return false }
    lastRaw = initial
    sampleProgress = pendingExcess
    pendingExcess = 0
    stoppedOverflowPeriods = 0
    stoppedOverflowInconsistent = false
    awaitingOverflowRestart = false
    running = true
    return true
  }

  /// Release the counter's dynamic profiling ownership. If it is running it
  /// is paused first so the final total is visible in `total`; an overflow
  /// stop is already stopped and can be released after composition decides
  /// not to restart it. `ALREADY_STOPPED` is accepted after that final stop
  /// because the architectural hazard Tarwin owns—continued counting—is
  /// absent; reconfiguration of stopped counters is firmware's SBI contract.
  /// Ownership is released only after the counter is known not to be running.
  @_semantics("tarwin.context.any")
  public mutating func release<M: Rv64PerformanceCounterMachine>(
    _ machine: inout M,
    ownership: inout Rv64CounterOverflowOwnership
  ) -> Bool {
    if running, pause(&machine) == nil { return false }
    let stopError = machine.pmuStopCounter(
      base: program.counter.sbiBase,
      mask: program.counter.sbiMask,
      flags: Rv64PMU.stopReset)
    guard stopError == 0 || stopError == Rv64PMU.errorAlreadyStopped else { return false }
    guard ownership.releaseProfiling(program.counter.hpmIndex) else { return false }
    running = false
    awaitingOverflowRestart = false
    sampleProgress = 0
    pendingExcess = 0
    stoppedOverflowPeriods = 0
    stoppedOverflowInconsistent = false
    return true
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The local hart machine already implements every PMU, overflow and
  /// hpmcounter operation required by profiling through the watchdog and
  /// instruction-meter conformances. This empty conformance makes that
  /// implementation available to `PerformanceSession` counter ownership
  /// without a second machine object or another interpretation of the same
  /// architectural registers.
  extension Rv64LocalPerformanceMachine: Rv64PerformanceCounterMachine {}
#endif
