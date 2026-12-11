/// x64 general performance-counter support behind Tarwin's performance
/// sessions (section 28.3). The architecture layer owns machine-evidence
/// interpretation, exact event and privilege programming, bounded allocation
/// of scarce counters, wrapping-aware widening and overflow attribution. It
/// does not own session objects, per-process migration, statistical-sample
/// memory or the entitlement decision separating an owner's session from a
/// system-wide `Debug` session.
///
/// The slot namespace is the x64 composition contract already used by the
/// instruction meter: programmable counters are slots 0...31 and Intel fixed
/// counters are slots 32...34. Intel fixed counters 0 and 1 are preferred for
/// instructions and cycles before programmable counters because they are
/// architectural fixed-function counters. AMD uses its core counters at the
/// legacy or extended MSR addresses and, where PerfMonV2 is reported, its
/// global control/status registers.

/// Architectural MSRs used by performance sessions. Discovery decides which
/// registers exist; nothing may touch them before that evidence exists.
public enum X64PerformanceCounterMSR {
  /// IA32_PMC0; programmable counter `i` is this plus `i`.
  public static let intelCounter0: UInt32 = 0xc1
  /// IA32_PERFEVTSEL0; programmable counter `i` is this plus `i`.
  public static let intelEventSelect0: UInt32 = 0x186
  /// IA32_FIXED_CTR0; fixed counter `i` is this plus `i`.
  public static let intelFixedCounter0: UInt32 = 0x309
  /// IA32_FIXED_CTR_CTRL, four bits a counter: OS, USR, AnyThread, PMI.
  public static let intelFixedControl: UInt32 = 0x38d
  /// IA32_PERF_GLOBAL_STATUS.
  public static let intelGlobalStatus: UInt32 = 0x38e
  /// IA32_PERF_GLOBAL_CTRL.
  public static let intelGlobalControl: UInt32 = 0x38f
  /// IA32_PERF_GLOBAL_OVF_CTRL.
  public static let intelGlobalStatusReset: UInt32 = 0x390
  /// IA32_A_PMC0; full-width write aliases where the CPU reports them.
  public static let intelFullWidthCounter0: UInt32 = 0x4c1
  /// AMD legacy PerfEvtSel/PerfCtr bases.
  public static let amdLegacyEventSelect0: UInt32 = 0xc001_0000
  public static let amdLegacyCounter0: UInt32 = 0xc001_0004
  /// AMD extended PerfEvtSel/PerfCtr bases, two MSR numbers apart.
  public static let amdExtendedEventSelect0: UInt32 = 0xc001_0200
  public static let amdExtendedCounter0: UInt32 = 0xc001_0201
  /// AMD PerfMonV2 global registers.
  public static let amdGlobalStatus: UInt32 = 0xc000_0300
  public static let amdGlobalControl: UInt32 = 0xc000_0301
  public static let amdGlobalStatusClear: UInt32 = 0xc000_0302
}

/// Which host privilege modes one x64 counter observes. Guest execution is
/// never folded into these scopes: attribution of host time consumed by a
/// virtual machine is hypervisor composition policy.
public enum X64PerformanceCounterScope: UInt8, Equatable, Sendable {
  /// Ring 3 user execution only.
  case user = 0
  /// Ring 0 kernel execution only.
  case kernel = 1
  /// Ring 0 plus ring 3 host execution.
  case system = 2

  @_semantics("tarwin.context.any")
  public var user: Bool { self != .kernel }

  @_semantics("tarwin.context.any")
  public var kernel: Bool { self != .user }

  /// PerfEvtSel privilege bits: USR in bit 16 and OS in bit 17.
  @_semantics("tarwin.context.any")
  public var privilegeBits: UInt64 {
    (user ? UInt64(1) << 16 : 0) | (kernel ? UInt64(1) << 17 : 0)
  }
}

/// The x64 event namespace exposed to performance sessions. Architectural
/// encodings below are machine-independent where discovery says the event is
/// implemented; `raw` preserves one vendor event-select encoding exactly.
public enum X64PerformanceCounterEvent: Equatable, Sendable {
  case cycles
  case instructions
  case branches
  case branchMisses
  case cacheReferences
  case cacheMisses
  /// A vendor event-select encoding containing event number, unit mask and
  /// the architectural edge/invert/counter-mask fields. Enable, privilege,
  /// interrupt and global-control bits are owned by the session machinery and
  /// are rejected if set in the raw word.
  case raw(UInt64)
}

/// Exact machine evidence for the x64 performance unit of one CPU. Inputs
/// are CPUID images already gathered by `X64InstructionMeterEvidence`; the
/// type performs no machine access. `fullWidthWrites` is separate because it
/// depends on CPUID.1:ECX.PDCM together with IA32_PERF_CAPABILITIES bit 13.
public struct X64PerformanceCounterMachineEvidence: Equatable, Sendable {
  public let vendor: X64MachineCheckVendor
  public let hasArchitecturalUnit: Bool
  public let generalCounterCount: UInt8
  public let generalCounterWidth: UInt8
  public let fixedCounterCount: UInt8
  public let fixedCounterWidth: UInt8
  /// Intel architectural event-unavailable bitmap after applying the CPU's
  /// event-vector length. AMD uses zero.
  public let unavailableEvents: UInt32
  /// Intel general counters accept full-width writes through IA32_A_PMCx.
  public let fullWidthWrites: Bool
  /// AMD counters use the extended MSR window.
  public let amdExtendedAddresses: Bool
  /// AMD PerfMonV2 global control/status registers exist.
  public let amdGlobalRegisters: Bool
  /// AMD CPU family used to select the documented cache events.
  public let amdFamily: UInt32

  @_semantics("tarwin.context.any")
  public init(
    vendor: X64MachineCheckVendor,
    hasArchitecturalUnit: Bool,
    generalCounterCount: UInt8,
    generalCounterWidth: UInt8,
    fixedCounterCount: UInt8,
    fixedCounterWidth: UInt8,
    unavailableEvents: UInt32 = 0,
    fullWidthWrites: Bool = false,
    amdExtendedAddresses: Bool = false,
    amdGlobalRegisters: Bool = false,
    amdFamily: UInt32 = 0
  ) {
    self.vendor = vendor
    let clippedGeneralCount = min(generalCounterCount, 32)
    let clippedFixedCount = min(fixedCounterCount, 3)
    let generalValid = clippedGeneralCount != 0 && generalCounterWidth >= 32 && generalCounterWidth <= 64
    let fixedValid = clippedFixedCount == 0 || (fixedCounterWidth >= 32 && fixedCounterWidth <= 64)
    let validUnit = hasArchitecturalUnit && generalValid && fixedValid
    self.hasArchitecturalUnit = validUnit
    self.generalCounterCount = validUnit ? clippedGeneralCount : 0
    self.generalCounterWidth = validUnit ? generalCounterWidth : 0
    self.fixedCounterCount = validUnit ? clippedFixedCount : 0
    self.fixedCounterWidth = validUnit ? fixedCounterWidth : 0
    self.unavailableEvents = unavailableEvents
    self.fullWidthWrites = fullWidthWrites
    self.amdExtendedAddresses = amdExtendedAddresses
    self.amdGlobalRegisters = amdGlobalRegisters
    self.amdFamily = amdFamily
  }

  /// Interpret one CPU's architectural PMU evidence. `amdFamily` is the
  /// extended family already computed by processor identity; zero is valid
  /// only where composition cannot yet know it and means the conservative
  /// pre-family-17h cache-event encodings.
  @_semantics("tarwin.context.any")
  public init(
    evidence: X64InstructionMeterEvidence,
    fullWidthWrites: Bool = false,
    amdFamily: UInt32 = 0
  ) {
    switch evidence.vendor {
    case .intel:
      let version = evidence.leafAEAX & 0xff
      let count = min((evidence.leafAEAX >> 8) & 0xff, 32)
      let width = (evidence.leafAEAX >> 16) & 0xff
      let vectorLength = evidence.leafAEAX >> 24
      let unavailable = evidence.leafAEBX | (vectorLength >= 32 ? 0 : ~UInt32(0) << vectorLength)
      let fixedCountReported = evidence.leafAEDX & 0x1f
      var fixedCount = min(fixedCountReported, 3)
      if version >= 5 {
        // Version 5 publishes an exact bitmap in ECX. The architectural low
        // count remains authoritative for CPUs that report it, but a set bit
        // can extend evidence for a fixed counter beyond the low count.
        for index in 0..<UInt32(3) where evidence.leafAECX & (UInt32(1) << index) != 0 {
          fixedCount = max(fixedCount, index + 1)
        }
      }
      let fixedWidth = (evidence.leafAEDX >> 5) & 0xff
      let architectural = version >= 2 && count > 0 && width >= 32 && width <= 64
      self.init(
        vendor: .intel,
        hasArchitecturalUnit: architectural,
        generalCounterCount: architectural ? UInt8(count) : 0,
        generalCounterWidth: architectural ? UInt8(width) : 0,
        fixedCounterCount: architectural && fixedWidth >= 32 && fixedWidth <= 64 ? UInt8(fixedCount) : 0,
        fixedCounterWidth: architectural && fixedWidth >= 32 && fixedWidth <= 64 ? UInt8(fixedWidth) : 0,
        unavailableEvents: unavailable,
        fullWidthWrites: fullWidthWrites,
        amdFamily: amdFamily)
    case .amd:
      let global = evidence.performanceMonitorV2EAX & 1 != 0
      let extended = evidence.extendedFeaturesECX & (UInt32(1) << 23) != 0
      // Outside a hypervisor AMD's four legacy core counters are architectural.
      // Under one, only counters CPUID explicitly names are machine evidence.
      let architectural = global || extended || !evidence.hypervisor
      var count: UInt32 = extended ? 6 : 4
      if global {
        let reported = evidence.performanceMonitorV2EBX & 0xf
        if reported != 0 { count = min(reported, extended ? 6 : 4) }
      }
      self.init(
        vendor: .amd,
        hasArchitecturalUnit: architectural && count != 0,
        generalCounterCount: architectural ? UInt8(min(count, 32)) : 0,
        generalCounterWidth: architectural ? 48 : 0,
        fixedCounterCount: 0,
        fixedCounterWidth: 0,
        amdExtendedAddresses: extended,
        amdGlobalRegisters: global,
        amdFamily: amdFamily)
    }
  }

  @_semantics("tarwin.context.any")
  public func width(slot: UInt8) -> UInt8? {
    if slot < 32 {
      guard slot < generalCounterCount else { return nil }
      return generalCounterWidth
    }
    let fixed = slot - 32
    guard vendor == .intel, fixed < fixedCounterCount else { return nil }
    return fixedCounterWidth
  }

  @_semantics("tarwin.context.any")
  public func implements(slot: UInt8) -> Bool { width(slot: slot) != nil }

  /// Whether machine evidence admits this event. Intel's leaf-A bitmap is a
  /// not-available vector. AMD's common event selections are architectural
  /// core events; cache events use the documented family encodings.
  @_semantics("tarwin.context.any")
  public func supports(_ event: X64PerformanceCounterEvent) -> Bool {
    guard hasArchitecturalUnit else { return false }
    if case .raw(let word) = event { return rawEventAdmissible(word) != nil }
    guard vendor == .intel else { return true }
    let bit: UInt32
    switch event {
    case .cycles: bit = 0
    case .instructions: bit = 1
    case .cacheReferences: bit = 3
    case .cacheMisses: bit = 4
    case .branches: bit = 5
    case .branchMisses: bit = 6
    case .raw: return false
    }
    return unavailableEvents & (UInt32(1) << bit) == 0
  }

  /// Raw encodings may carry only event/unit-mask and the architectural
  /// edge, invert and counter-mask fields. AMD additionally has the high
  /// event-select nibble. Privilege, interrupt and enable bits are session
  /// state and cannot be smuggled through an event word.
  @_semantics("tarwin.context.any")
  public func rawEventAdmissible(_ word: UInt64) -> UInt64? {
    let intelAllowed: UInt64 = 0xff | (0xff << 8) | (1 << 18) | (1 << 23) | (0xff << 24)
    let amdAllowed = intelAllowed | (0xf << 32)
    let allowed = vendor == .intel ? intelAllowed : amdAllowed
    return word & ~allowed == 0 ? word : nil
  }

  /// Event-select bits without privilege, interrupt or enable bits. Nil
  /// means the event cannot be counted on this CPU.
  @_semantics("tarwin.context.any")
  public func eventSelect(_ event: X64PerformanceCounterEvent) -> UInt64? {
    guard supports(event) else { return nil }
    switch event {
    case .raw(let word):
      return rawEventAdmissible(word)
    case .cycles:
      return vendor == .intel ? 0x003c : 0x76
    case .instructions:
      return vendor == .intel ? 0x00c0 : 0xc0
    case .branches:
      return vendor == .intel ? 0x00c4 : 0xc2
    case .branchMisses:
      return vendor == .intel ? 0x00c5 : 0xc3
    case .cacheReferences:
      if vendor == .intel { return 0x4f2e }
      return amdFamily >= 0x17 ? 0xff60 : 0x077d
    case .cacheMisses:
      if vendor == .intel { return 0x412e }
      return amdFamily >= 0x17 ? 0x0964 : 0x077e
    }
  }
}

/// Fixed-size cross-CPU admission evidence for migratory or machine-wide
/// performance sessions. x64 counter widths, MSR addresses and event
/// encodings are not freely reinterpretable, so intersection is deliberately
/// conservative: a machine-wide unit exists only for one vendor programming
/// model with identical counter widths and AMD address/global-register forms.
/// Intel full-width-write capability intersects to false rather than making
/// the unit absent, because the legacy write form is then the common exact
/// program. CPU membership and duplicate detection belong to the processor
/// enumerator; insertion here is constant-cost evidence folding.
public struct X64PerformanceCounterProcessorSet: Equatable, Sendable {
  public private(set) var cpuCount: UInt32 = 0
  public private(set) var machineWide: X64PerformanceCounterMachineEvidence?
  /// CPU-count storage overflowed. This is fail-closed composition evidence,
  /// never a machine with no PMU by hardware discovery.
  public private(set) var evidenceOverflowed = false

  @_semantics("tarwin.context.any")
  public init() {}

  /// Fold one online CPU's exact discovery into the machine-wide answer.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ cpu: X64PerformanceCounterMachineEvidence) {
    guard cpuCount != UInt32.max else {
      evidenceOverflowed = true
      machineWide = nil
      return
    }
    cpuCount += 1
    guard let existing = machineWide else {
      machineWide = cpu
      return
    }
    let sameVendor = existing.vendor == cpu.vendor
    let sameWidths =
      existing.generalCounterWidth == cpu.generalCounterWidth
      && existing.fixedCounterWidth == cpu.fixedCounterWidth
    let sameAMDForm =
      existing.vendor == .intel
      || (existing.amdExtendedAddresses == cpu.amdExtendedAddresses
        && existing.amdGlobalRegisters == cpu.amdGlobalRegisters
        && (existing.amdFamily >= 0x17) == (cpu.amdFamily >= 0x17))
    let compatible = sameVendor && sameWidths && sameAMDForm
    machineWide = X64PerformanceCounterMachineEvidence(
      vendor: existing.vendor,
      hasArchitecturalUnit: existing.hasArchitecturalUnit && cpu.hasArchitecturalUnit && compatible,
      generalCounterCount: min(existing.generalCounterCount, cpu.generalCounterCount),
      generalCounterWidth: existing.generalCounterWidth,
      fixedCounterCount: min(existing.fixedCounterCount, cpu.fixedCounterCount),
      fixedCounterWidth: existing.fixedCounterWidth,
      unavailableEvents: existing.unavailableEvents | cpu.unavailableEvents,
      fullWidthWrites: existing.fullWidthWrites && cpu.fullWidthWrites,
      amdExtendedAddresses: existing.amdExtendedAddresses,
      amdGlobalRegisters: existing.amdGlobalRegisters,
      amdFamily: min(existing.amdFamily, cpu.amdFamily))
  }
}

/// A fixed-bitmap allocator for the x64 performance counters. Composition
/// reserves counters already owned by the hard-lockup source and instruction
/// meter. General counters are allocated low-to-high; Intel fixed instruction
/// and cycle counters are preferred for their architectural events before a
/// programmable counter is consumed.
public struct X64PerformanceCounterAllocator: Equatable, Sendable {
  public let evidence: X64PerformanceCounterMachineEvidence
  public let reservedSlots: UInt64
  public private(set) var claimedSlots: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init?(
    evidence: X64PerformanceCounterMachineEvidence,
    reservedSlots: UInt64
  ) {
    guard evidence.hasArchitecturalUnit, evidence.generalCounterCount != 0 else { return nil }
    var implemented: UInt64 = 0
    var index: UInt8 = 0
    while index < 32 {
      if evidence.implements(slot: index) { implemented |= UInt64(1) << index }
      index += 1
    }
    if evidence.vendor == .intel {
      var fixed: UInt8 = 32
      while fixed < 35 {
        if evidence.implements(slot: fixed) { implemented |= UInt64(1) << fixed }
        fixed += 1
      }
    }
    guard reservedSlots & ~implemented == 0, reservedSlots != implemented else { return nil }
    self.evidence = evidence
    self.reservedSlots = reservedSlots
  }

  @_semantics("tarwin.context.any")
  public var freeSlots: UInt64 {
    var implemented: UInt64 = 0
    var slot: UInt8 = 0
    while slot < 35 {
      if evidence.implements(slot: slot) { implemented |= UInt64(1) << slot }
      slot += 1
    }
    return implemented & ~reservedSlots & ~claimedSlots
  }

  /// Claim a counter suitable for `event`. Instructions and cycles use the
  /// Intel fixed counters first, exactly as the architectural monitoring
  /// contract requires; all other events and AMD CPUs use the lowest free
  /// programmable counter.
  @_semantics("tarwin.context.any")
  public mutating func claim(_ event: X64PerformanceCounterEvent) -> UInt8? {
    guard evidence.supports(event) else { return nil }
    if evidence.vendor == .intel {
      let fixedIndex: UInt8? =
        event == .instructions ? 0 : event == .cycles ? 1 : nil
      if let fixedIndex {
        let slot = 32 + fixedIndex
        let bit = UInt64(1) << slot
        if evidence.implements(slot: slot), freeSlots & bit != 0 {
          claimedSlots |= bit
          return slot
        }
      }
    }
    guard eventSelectNeeded(event) else { return nil }
    let free = freeSlots & ((UInt64(1) << 32) - 1)
    guard free != 0 else { return nil }
    let bit = free & (0 &- free)
    var slot: UInt8 = 0
    var shifted = bit
    while shifted > 1 {
      shifted >>= 1
      slot += 1
    }
    claimedSlots |= bit
    return slot
  }

  @_semantics("tarwin.context.any")
  private func eventSelectNeeded(_ event: X64PerformanceCounterEvent) -> Bool {
    evidence.eventSelect(event) != nil
  }

  @_semantics("tarwin.context.any")
  public mutating func release(_ slot: UInt8) -> Bool {
    guard evidence.implements(slot: slot) else { return false }
    let bit = UInt64(1) << slot
    guard claimedSlots & bit != 0 else { return false }
    claimedSlots &= ~bit
    return true
  }
}

/// Whether a counter free-runs for exact accounting or interrupts after a
/// bounded sampling period.
public enum X64PerformanceCounterMode: Equatable, Sendable {
  case counting
  case sampling(period: UInt64)

  @_semantics("tarwin.context.any")
  var samplePeriod: UInt64? {
    switch self {
    case .counting: return nil
    case .sampling(let period): return period
    }
  }
}

/// The result of attributing one overflow generation to a session counter.
public enum X64PerformanceCounterOverflowClaim: UInt8, Equatable, Sendable {
  /// This counter overflowed, was acknowledged and was restarted.
  case restarted = 0
  /// Ownership was proved but restart evidence failed; later continuity is
  /// absent rather than invented.
  case restartFailed = 1
  /// The status bit, interrupt enable, enable state or exact event control
  /// did not belong to this session. Nothing was consumed.
  case foreign = 2
}

/// Exact register addresses and control shape of one x64 counter slot.
public struct X64PerformanceCounterShape: Equatable, Sendable {
  public let evidence: X64PerformanceCounterMachineEvidence
  public let slot: UInt8

  @_semantics("tarwin.context.any")
  public init?(evidence: X64PerformanceCounterMachineEvidence, slot: UInt8) {
    guard evidence.implements(slot: slot) else { return nil }
    self.evidence = evidence
    self.slot = slot
  }

  @_semantics("tarwin.context.any")
  public var isIntelFixed: Bool { evidence.vendor == .intel && slot >= 32 }

  @_semantics("tarwin.context.any")
  public var fixedIndex: UInt32 { isIntelFixed ? UInt32(slot - 32) : 0 }

  @_semantics("tarwin.context.any")
  public var bit: UInt64 { UInt64(1) << slot }

  @_semantics("tarwin.context.any")
  public var width: UInt8 { evidence.width(slot: slot) ?? 0 }

  @_semantics("tarwin.context.any")
  public var mask: UInt64 { width >= 64 ? .max : (UInt64(1) << UInt64(width)) - 1 }

  /// Bit in the global control/status register. Intel fixed counters use
  /// bits 32...34; programmable counters use their low index on both vendors.
  @_semantics("tarwin.context.any")
  public var globalBit: UInt64 {
    isIntelFixed ? UInt64(1) << UInt64(32 + fixedIndex) : UInt64(1) << slot
  }

  @_semantics("tarwin.context.any")
  public var counterMSR: UInt32 {
    if isIntelFixed { return X64PerformanceCounterMSR.intelFixedCounter0 + fixedIndex }
    if evidence.vendor == .intel { return X64PerformanceCounterMSR.intelCounter0 + UInt32(slot) }
    return evidence.amdExtendedAddresses
      ? X64PerformanceCounterMSR.amdExtendedCounter0 + 2 * UInt32(slot)
      : X64PerformanceCounterMSR.amdLegacyCounter0 + UInt32(slot)
  }

  /// Whether this is an Intel programmable counter whose only write form is
  /// legacy IA32_PMCx sign-extension from bit 31. Such writes cannot express
  /// arbitrary positive values above bit 31; session construction and load
  /// selection account for that architectural limit exactly.
  @_semantics("tarwin.context.any")
  public var legacyIntelCounterWrites: Bool {
    evidence.vendor == .intel && !isIntelFixed && !evidence.fullWidthWrites
  }

  /// MSR used for a full-width Intel write. The legacy write MSR is the
  /// answer where the CPU does not report IA32_A_PMCx.
  @_semantics("tarwin.context.any")
  public var writeCounterMSR: UInt32 {
    guard evidence.vendor == .intel, !isIntelFixed, evidence.fullWidthWrites else { return counterMSR }
    return X64PerformanceCounterMSR.intelFullWidthCounter0 + UInt32(slot)
  }

  /// Nil for a fixed counter because its event is architectural and its
  /// control lives in IA32_FIXED_CTR_CTRL.
  @_semantics("tarwin.context.any")
  public var eventSelectMSR: UInt32? {
    if isIntelFixed { return nil }
    if evidence.vendor == .intel { return X64PerformanceCounterMSR.intelEventSelect0 + UInt32(slot) }
    return evidence.amdExtendedAddresses
      ? X64PerformanceCounterMSR.amdExtendedEventSelect0 + 2 * UInt32(slot)
      : X64PerformanceCounterMSR.amdLegacyEventSelect0 + UInt32(slot)
  }

  /// Four-bit field mask of this fixed counter in IA32_FIXED_CTR_CTRL.
  @_semantics("tarwin.context.any")
  public var fixedFieldMask: UInt64 { UInt64(0xf) << UInt64(4 * fixedIndex) }

  /// Fixed-control privilege and interrupt value. AnyThread is never set:
  /// the counter is CPU-local session evidence, not a shared logical-core
  /// measurement.
  @_semantics("tarwin.context.any")
  public func fixedControlValue(scope: X64PerformanceCounterScope, interrupt: Bool) -> UInt64 {
    var value: UInt64 = 0
    if scope.kernel { value |= 1 }
    if scope.user { value |= 2 }
    if interrupt { value |= 8 }
    return value << UInt64(4 * fixedIndex)
  }
}

/// One CPU-local x64 performance counter. `total` widens wrapping readings
/// across stop/rearm transitions; `samplePeriodElapsed` is exact session
/// evidence independent of context switches, so a resumed sampling counter
/// loads only the unexpired remainder of its period.
public struct X64PerformanceCounterSession: Equatable, Sendable {
  public let shape: X64PerformanceCounterShape
  public let event: X64PerformanceCounterEvent
  public let scope: X64PerformanceCounterScope
  public let mode: X64PerformanceCounterMode
  public private(set) var lastRaw: UInt64 = 0
  public private(set) var total: UInt64 = 0
  public private(set) var samplePeriodElapsed: UInt64 = 0
  public private(set) var overflows: UInt64 = 0
  public private(set) var running = false
  private var hasArmed = false

  @_semantics("tarwin.context.any")
  public init?(
    shape: X64PerformanceCounterShape,
    event: X64PerformanceCounterEvent,
    scope: X64PerformanceCounterScope,
    mode: X64PerformanceCounterMode
  ) {
    guard shape.evidence.supports(event) else { return nil }
    if shape.isIntelFixed {
      // A fixed counter's event is architectural. Only instructions, cycles
      // and reference cycles exist there; this implementation exposes the
      // first two to sessions and never silently reprograms a fixed event.
      if shape.fixedIndex == 0, event != .instructions { return nil }
      if shape.fixedIndex == 1, event != .cycles { return nil }
      if shape.fixedIndex == 2 { return nil }
    }
    if case .sampling(let period) = mode {
      var longestPeriod = UInt64(1) << min(UInt64(shape.width - 1), 63)
      if shape.legacyIntelCounterWrites, shape.width > 32 {
        // A legacy IA32_PMCx write sign-extends bit 31. On a wider counter
        // the negative load value is representable only when the period is
        // no more than 2^31 events, making bits 31...width-1 all ones.
        longestPeriod = UInt64(1) << 31
      }
      guard period >= 1, period <= longestPeriod else { return nil }
    }
    self.shape = shape
    self.event = event
    self.scope = scope
    self.mode = mode
  }

  @_semantics("tarwin.context.any")
  public var bit: UInt64 { shape.bit }

  @_semantics("tarwin.context.any")
  public var width: UInt8 { shape.width }

  @_semantics("tarwin.context.any")
  public var usesOverflowService: Bool {
    mode.samplePeriod != nil || width < 64
  }

  /// Event-select value with privilege bits but without interrupt/enable.
  @_semantics("tarwin.context.any")
  public var configuredControl: UInt64 {
    (shape.evidence.eventSelect(event) ?? 0) | scope.privilegeBits
  }

  @_semantics("tarwin.context.any")
  private var loadValue: UInt64 {
    if let period = mode.samplePeriod {
      let elapsed = samplePeriodElapsed % period
      let remaining = elapsed == 0 ? period : period - elapsed
      return (0 &- remaining) & shape.mask
    }
    // Tarwin's counter-width contract starts every narrow counting counter
    // exactly 2^31 events below its wrap. That negative value has ones from
    // bit 31 upward, so even a legacy Intel IA32_PMCx write — sign-extended
    // from bit 31 — expresses it exactly. Overflow service folds and restarts
    // at that bounded checkpoint. A 64-bit counter starts at zero.
    guard width < 64 else { return 0 }
    return (0 &- (UInt64(1) << 31)) & shape.mask
  }

  @_semantics("tarwin.context.any")
  public static func advance(before: UInt64, after: UInt64, width: UInt8) -> UInt64 {
    let mask = width >= 64 ? UInt64.max : (UInt64(1) << UInt64(width)) - 1
    return (after &- before) & mask
  }

  @_semantics("tarwin.context.any")
  private mutating func accumulate(_ amount: UInt64) {
    total &+= amount
    if let period = mode.samplePeriod {
      let amountInPeriod = amount % period
      let elapsed = samplePeriodElapsed + amountInPeriod
      samplePeriodElapsed = elapsed >= period ? elapsed - period : elapsed
    }
  }

  @_semantics("tarwin.context.any")
  private func disable<R: X64PerformanceRegisters>(_ registers: inout R) {
    if shape.isIntelFixed {
      let global = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl)
      registers.writeMSR(X64PerformanceCounterMSR.intelGlobalControl, global & ~shape.globalBit)
      let fixed = registers.readMSR(X64PerformanceCounterMSR.intelFixedControl)
      registers.writeMSR(X64PerformanceCounterMSR.intelFixedControl, fixed & ~shape.fixedFieldMask)
      registers.writeMSR(X64PerformanceCounterMSR.intelGlobalStatusReset, shape.globalBit)
      return
    }
    if shape.evidence.vendor == .intel {
      let global = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl)
      registers.writeMSR(X64PerformanceCounterMSR.intelGlobalControl, global & ~shape.globalBit)
      registers.writeMSR(X64PerformanceCounterMSR.intelGlobalStatusReset, shape.globalBit)
    } else if shape.evidence.amdGlobalRegisters {
      let global = registers.readMSR(X64PerformanceCounterMSR.amdGlobalControl)
      registers.writeMSR(X64PerformanceCounterMSR.amdGlobalControl, global & ~shape.globalBit)
      registers.writeMSR(X64PerformanceCounterMSR.amdGlobalStatusClear, shape.globalBit)
    }
    if let select = shape.eventSelectMSR { registers.writeMSR(select, 0) }
  }

  /// Program and start the counter. Every ownership-significant write is
  /// read back; failure leaves the counter and its interrupt disabled.
  /// Rearming preserves verified totals and unexpired sampling state.
  @_semantics("tarwin.context.any")
  public mutating func arm<R: X64PerformanceRegisters>(_ registers: inout R) -> Bool {
    running = false
    disable(&registers)
    let load = loadValue
    registers.writeMSR(shape.writeCounterMSR, load)
    guard registers.readMSR(shape.counterMSR) & shape.mask == load else {
      disable(&registers)
      return false
    }

    var armed = false
    if shape.isIntelFixed {
      let interrupt = usesOverflowService
      let value = shape.fixedControlValue(scope: scope, interrupt: interrupt)
      let fixed = registers.readMSR(X64PerformanceCounterMSR.intelFixedControl)
      registers.writeMSR(
        X64PerformanceCounterMSR.intelFixedControl,
        fixed & ~shape.fixedFieldMask | value)
      let global = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl)
      registers.writeMSR(X64PerformanceCounterMSR.intelGlobalControl, global | shape.globalBit)
      armed =
        registers.readMSR(X64PerformanceCounterMSR.intelFixedControl) & shape.fixedFieldMask == value
        && registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl) & shape.globalBit != 0
    } else {
      guard let select = shape.eventSelectMSR else { return false }
      let control = configuredControl | (usesOverflowService ? UInt64(1) << 20 : 0)
      registers.writeMSR(select, control)
      guard registers.readMSR(select) == control else {
        disable(&registers)
        return false
      }
      registers.writeMSR(select, control | (UInt64(1) << 22))
      armed = registers.readMSR(select) == control | (UInt64(1) << 22)
      if armed, shape.evidence.vendor == .intel {
        let global = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl)
        registers.writeMSR(X64PerformanceCounterMSR.intelGlobalControl, global | shape.globalBit)
        armed = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl) & shape.globalBit != 0
      } else if armed, shape.evidence.amdGlobalRegisters {
        let global = registers.readMSR(X64PerformanceCounterMSR.amdGlobalControl)
        registers.writeMSR(X64PerformanceCounterMSR.amdGlobalControl, global | shape.globalBit)
        armed = registers.readMSR(X64PerformanceCounterMSR.amdGlobalControl) & shape.globalBit != 0
      }
    }
    guard armed else {
      disable(&registers)
      return false
    }
    lastRaw = load
    if !hasArmed {
      total = 0
      samplePeriodElapsed = 0
      overflows = 0
      hasArmed = true
    }
    running = true
    return true
  }

  @_semantics("tarwin.context.any")
  private func ownershipEvidenceHolds<R: X64PerformanceRegisters>(_ registers: inout R) -> Bool {
    if shape.isIntelFixed {
      let expected = shape.fixedControlValue(scope: scope, interrupt: usesOverflowService)
      return registers.readMSR(X64PerformanceCounterMSR.intelFixedControl) & shape.fixedFieldMask == expected
        && registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl) & shape.globalBit != 0
    }
    guard let select = shape.eventSelectMSR else { return false }
    let expected = configuredControl | (usesOverflowService ? UInt64(1) << 20 : 0) | (UInt64(1) << 22)
    guard registers.readMSR(select) == expected else { return false }
    if shape.evidence.vendor == .intel {
      return registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl) & shape.globalBit != 0
    }
    if shape.evidence.amdGlobalRegisters {
      return registers.readMSR(X64PerformanceCounterMSR.amdGlobalControl) & shape.globalBit != 0
    }
    return true
  }

  /// Read and widen the counter. Nil means ownership evidence is absent; no
  /// unverified interval is folded into the total.
  @_semantics("tarwin.context.any")
  public mutating func read<R: X64PerformanceRegisters>(_ registers: inout R) -> UInt64? {
    guard running, ownershipEvidenceHolds(&registers) else { return nil }
    let raw = registers.readMSR(shape.counterMSR) & shape.mask
    accumulate(Self.advance(before: lastRaw, after: raw, width: width))
    lastRaw = raw
    return total
  }

  /// Stop counting. A failed final read does not rewrite the old verified
  /// total as though the missing interval had zero cost.
  @_semantics("tarwin.context.any")
  public mutating func stop<R: X64PerformanceRegisters>(
    _ registers: inout R
  ) -> (verifiedTotal: UInt64?, rawCounter: UInt64) {
    let verified = read(&registers)
    let raw = registers.readMSR(shape.counterMSR) & shape.mask
    disable(&registers)
    running = false
    return (verified, raw)
  }

  /// Attribute one already-sampled architectural overflow bitmap. On Intel
  /// the snapshot comes from IA32_PERF_GLOBAL_STATUS; on AMD PerfMonV2 from
  /// its global status register. A bit set in the bitmap is necessary but
  /// not sufficient: exact counter enable, interrupt enable and event-control
  /// ownership must still hold before the bit is consumed.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflow<R: X64PerformanceRegisters>(
    pendingOverflows: UInt64, registers: inout R
  ) -> X64PerformanceCounterOverflowClaim {
    guard running, usesOverflowService,
      pendingOverflows & bit != 0,
      ownershipEvidenceHolds(&registers)
    else { return .foreign }
    return restartAfterOverflow(&registers)
  }

  /// The one-snapshot sampling form of `serviceOverflow`. The interrupt
  /// handler must pass the same masked bitmap used for ownership attribution;
  /// sampling must never re-read shared status and thereby attribute a later
  /// counter generation to this frame. The frame-pointer chain is captured
  /// only after the counter has been acknowledged and restarted, and a chain
  /// capture failure loses that one sample rather than manufacturing partial
  /// ownership or caller evidence.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSample<
    R: X64PerformanceRegisters,
    M: X64CallChainMemory
  >(
    pendingOverflows: UInt64,
    registers: inout R,
    frame: borrowing X64TrapFrame,
    walker: X64FramePointerCallChainWalker,
    memory: inout M
  ) -> (claim: X64PerformanceCounterOverflowClaim, sample: X64PerformanceSampleEvidence?) {
    let claim = serviceOverflow(pendingOverflows: pendingOverflows, registers: &registers)
    guard claim == .restarted, mode.samplePeriod != nil,
      let chain = frame.captureFramePointerCallChain(walker: walker, memory: &memory)
    else { return (claim, nil) }
    return (
      claim,
      X64PerformanceSampleEvidence(
        counterSlot: shape.slot, event: event, scope: scope,
        sampleOrdinal: overflows, frameCallChain: chain))
  }

  /// The user-shadow-stack sampling form of `serviceOverflowSample`. Both
  /// chains are captured only after the same counter-ownership claim. The
  /// frame-pointer chain remains the primary architectural chain; the shadow
  /// chain is independent backward-edge corroboration because its entries are
  /// installed by CALL/RET transfer machinery rather than ordinary writable
  /// stack memory. Nil shadow evidence means a kernel frame or absent user
  /// SSP authority, not an empty user chain. A malformed shadow chain is
  /// returned beside the frame chain as exact partial evidence.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSampleWithShadow<
    R: X64PerformanceRegisters,
    M: X64CallChainMemory,
    S: X64CallChainMemory
  >(
    pendingOverflows: UInt64,
    registers: inout R,
    frame: borrowing X64TrapFrame,
    walker: X64FramePointerCallChainWalker,
    memory: inout M,
    shadowWalker: X64UserShadowChainWalker,
    shadowMemory: inout S
  ) -> (claim: X64PerformanceCounterOverflowClaim, sample: X64PerformanceSampleEvidence?) {
    let claim = serviceOverflow(pendingOverflows: pendingOverflows, registers: &registers)
    guard claim == .restarted, mode.samplePeriod != nil,
      let chain = frame.captureFramePointerCallChain(walker: walker, memory: &memory)
    else { return (claim, nil) }
    let shadow = frame.captureUserShadowCallChain(
      walker: shadowWalker, memory: &shadowMemory)
    return (
      claim,
      X64PerformanceSampleEvidence(
        counterSlot: shape.slot, event: event, scope: scope,
        sampleOrdinal: overflows, frameCallChain: chain, shadowCallChain: shadow))
  }

  /// AMD before PerfMonV2 has no architectural overflow-status register.
  /// For a counter armed in the upper half of its width, a reading in the
  /// lower half is exact overflow evidence. This method performs that
  /// architectural inference itself; callers with Intel or PerfMonV2 must
  /// use the explicit bitmap form instead.
  @_semantics("tarwin.context.any")
  public mutating func serviceAMDInferredOverflow<R: X64PerformanceRegisters>(
    _ registers: inout R
  ) -> X64PerformanceCounterOverflowClaim {
    guard shape.evidence.vendor == .amd, !shape.evidence.amdGlobalRegisters,
      running, usesOverflowService, ownershipEvidenceHolds(&registers)
    else { return .foreign }
    let raw = registers.readMSR(shape.counterMSR) & shape.mask
    guard raw & (UInt64(1) << UInt64(width - 1)) == 0 else { return .foreign }
    return restartAfterOverflow(&registers)
  }

  @_semantics("tarwin.context.any")
  private mutating func restartAfterOverflow<R: X64PerformanceRegisters>(
    _ registers: inout R
  ) -> X64PerformanceCounterOverflowClaim {
    // Stop the counter first so no second overflow can occur while its
    // ownership evidence is being acknowledged and the next period loaded.
    if shape.isIntelFixed {
      let global = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl)
      registers.writeMSR(X64PerformanceCounterMSR.intelGlobalControl, global & ~shape.globalBit)
    } else if shape.evidence.vendor == .intel {
      let global = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl)
      registers.writeMSR(X64PerformanceCounterMSR.intelGlobalControl, global & ~shape.globalBit)
    } else if shape.evidence.amdGlobalRegisters {
      let global = registers.readMSR(X64PerformanceCounterMSR.amdGlobalControl)
      registers.writeMSR(X64PerformanceCounterMSR.amdGlobalControl, global & ~shape.globalBit)
    } else if let select = shape.eventSelectMSR {
      registers.writeMSR(select, configuredControl)
    }

    let raw = registers.readMSR(shape.counterMSR) & shape.mask
    accumulate(Self.advance(before: lastRaw, after: raw, width: width))

    if shape.evidence.vendor == .intel {
      registers.writeMSR(X64PerformanceCounterMSR.intelGlobalStatusReset, shape.globalBit)
    } else if shape.evidence.amdGlobalRegisters {
      registers.writeMSR(X64PerformanceCounterMSR.amdGlobalStatusClear, shape.globalBit)
    }
    let load = loadValue
    registers.writeMSR(shape.writeCounterMSR, load)
    guard registers.readMSR(shape.counterMSR) & shape.mask == load else {
      running = false
      return .restartFailed
    }

    var restarted = false
    if shape.isIntelFixed {
      let global = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl)
      registers.writeMSR(X64PerformanceCounterMSR.intelGlobalControl, global | shape.globalBit)
      restarted = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl) & shape.globalBit != 0
    } else if let select = shape.eventSelectMSR {
      let control = configuredControl | (usesOverflowService ? UInt64(1) << 20 : 0) | (UInt64(1) << 22)
      registers.writeMSR(select, control)
      restarted = registers.readMSR(select) == control
      if restarted, shape.evidence.vendor == .intel {
        let global = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl)
        registers.writeMSR(X64PerformanceCounterMSR.intelGlobalControl, global | shape.globalBit)
        restarted = registers.readMSR(X64PerformanceCounterMSR.intelGlobalControl) & shape.globalBit != 0
      } else if restarted, shape.evidence.amdGlobalRegisters {
        let global = registers.readMSR(X64PerformanceCounterMSR.amdGlobalControl)
        registers.writeMSR(X64PerformanceCounterMSR.amdGlobalControl, global | shape.globalBit)
        restarted = registers.readMSR(X64PerformanceCounterMSR.amdGlobalControl) & shape.globalBit != 0
      }
    }
    guard restarted else {
      running = false
      return .restartFailed
    }
    overflows &+= 1
    lastRaw = load
    return .restarted
  }
}

/// Whether Intel's IA32_A_PMCx full-width write aliases exist. PDCM is the
/// CPUID evidence that IA32_PERF_CAPABILITIES may be read; bit 13 of that
/// MSR is the architectural full-width-write report.
@_semantics("tarwin.context.any")
public func x64IntelFullWidthCounterWrites(pdcm: Bool, capabilities: UInt64) -> Bool {
  pdcm && capabilities & (UInt64(1) << 13) != 0
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Discover the calling CPU's performance-counter session evidence. The
  /// CPUID rows are the same architectural evidence used by the instruction
  /// meter; Intel full-width-write support additionally follows the exact
  /// PDCM/IA32_PERF_CAPABILITIES rule. AMD's family is decoded through the
  /// architecture package's processor-identity primitive so cache-event
  /// selection cannot silently use a conservative encoding for the wrong
  /// machine. Missing evidence fails closed and never causes a probing MSR
  /// access.
  // Invariant: `row` is one local four-word InlineArray alive only for the
  // closure; x64ReadCPUID writes exactly those aligned words and no pointer
  // escapes. IA32_PERF_CAPABILITIES is read only after CPUID.1:ECX.PDCM is
  // set, which is the architectural permission to access it.
  @_semantics("tarwin.context.any")
  public func x64DiscoverPerformanceCounterEvidence() -> X64PerformanceCounterMachineEvidence? {
    guard let evidence = x64ReadInstructionMeterEvidence(),
      let identity = x64ReadProcessorIdentity()
    else { return nil }
    var fullWidthWrites = false
    if evidence.vendor == .intel {
      var row = InlineArray<4, UInt32>(repeating: 0)
      fullWidthWrites = withUnsafeMutableBytes(of: &row) { rawBytes in
        let words = unsafe rawBytes.bindMemory(to: UInt32.self)
        guard unsafe x64ReadCPUID(leaf: 1, subleaf: 0, into: words) else { return false }
        let pdcm = unsafe words[2] & (UInt32(1) << 15) != 0
        return x64IntelFullWidthCounterWrites(
          pdcm: pdcm,
          capabilities: pdcm ? x64MSR(0x345) : 0)
      }
    }
    return X64PerformanceCounterMachineEvidence(
      evidence: evidence, fullWidthWrites: fullWidthWrites, amdFamily: identity.family)
  }
#endif

/// Shared overflow-status snapshot operations for the x64 counter namespace.
/// The snapshot is machine evidence only: reading it consumes nothing. Each
/// session acknowledges exactly the bit it owns after proving control and
/// enable ownership, so several profiling counters and the hard-lockup source
/// can share one interrupt generation without stealing one another's bits.
public enum X64PerformanceCounterOverflow {
  /// Read the CPU's explicit architectural overflow bitmap in Tarwin slot
  /// numbering. Intel's low programmable bits already occupy slots 0...31 and
  /// its fixed-counter bits occupy slots 32...34. AMD PerfMonV2 has only
  /// programmable low bits. AMD without PerfMonV2 has no status register and
  /// this returns zero; per-counter upper/lower-half inference is the exact
  /// evidence there.
  @_semantics("tarwin.context.any")
  public static func pendingBitmap<R: X64PerformanceRegisters>(
    evidence: X64PerformanceCounterMachineEvidence,
    registers: inout R
  ) -> UInt64 {
    switch evidence.vendor {
    case .intel:
      return registers.readMSR(X64PerformanceCounterMSR.intelGlobalStatus)
        & ((UInt64(1) << 35) - 1)
    case .amd:
      guard evidence.amdGlobalRegisters else { return 0 }
      return registers.readMSR(X64PerformanceCounterMSR.amdGlobalStatus) & 0xffff_ffff
    }
  }

  /// Whether `evidence` has an explicit architectural overflow-status
  /// register. When false on AMD, sampling service must use the documented
  /// upper-half/lower-half inference rather than inventing a bitmap.
  @_semantics("tarwin.context.any")
  public static func hasExplicitStatus(
    evidence: X64PerformanceCounterMachineEvidence
  ) -> Bool {
    evidence.vendor == .intel || evidence.amdGlobalRegisters
  }
}
