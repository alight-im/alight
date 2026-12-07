/// Arm Statistical Profiling Extension support for Tarwin's EL2&0 host
/// regime (section 28.3). The architecture package owns discovery, exact
/// system-register programming, buffer-boundary validation, service
/// attribution and architectural record-packet decoding. It does not own the
/// performance-session object, call-chain reconstruction, grouping packets
/// into serialized samples or the policy that decides whether a process may
/// collect physical addresses or system-wide evidence.
///
/// Tarwin's host kernel runs at non-secure EL2 with host user execution at
/// EL0. The profiling-enable register is therefore PMSCR_EL2 (E2SPE and
/// E0HSPE), not Linux's EL1 kernel form PMSCR_EL1. Using the EL1 enables
/// would profile a guest or nothing at all while leaving Tarwin's own kernel
/// unmeasured; treating them as equivalent is unsupported-hardware evidence.

/// The discovery version of the Statistical Profiling Extension.
public enum ArmStatisticalProfilingVersion: UInt8, Equatable, Sendable {
  /// FEAT_SPE, the original statistical-profiling architecture.
  case v1 = 1
  /// FEAT_SPEv1p1.
  case v1p1 = 2
  /// FEAT_SPEv1p2, which adds the discard buffer-management mode.
  case v1p2 = 3
  /// FEAT_SPEv1p3.
  case v1p3 = 4
  /// FEAT_SPEv1p4.
  case v1p4 = 5
  /// FEAT_SPEv1p5.
  case v1p5 = 6

  /// Decode ID_AA64DFR0_EL1.PMSVer. Zero is no implementation and encodings
  /// beyond v1p5 are not assumed to be backwards compatible by this port.
  @_semantics("tarwin.context.any")
  public init?(debugFeature0: UInt64) {
    let field = (debugFeature0 >> 32) & 0xf
    guard field >= 1, field <= 6, let version = Self(rawValue: UInt8(field)) else { return nil }
    self = version
  }
}

/// Optional architectural capabilities decoded from PMSIDR_EL1. The raw
/// values here are Tarwin-internal feature bits, never a register image.
public struct ArmStatisticalProfilingFeatures: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// PMSIDR.FE: PMSEVFR event filtering is implemented.
  public static let eventFilter = Self(rawValue: 1 << 0)
  /// PMSIDR.FnE: inverse event filtering through PMSNEVFR is implemented.
  public static let inverseEventFilter = Self(rawValue: 1 << 1)
  /// PMSIDR.FT: operation-type filtering is implemented.
  public static let typeFilter = Self(rawValue: 1 << 2)
  /// PMSIDR.FL: minimum-latency filtering is implemented.
  public static let latencyFilter = Self(rawValue: 1 << 3)
  /// PMSIDR.ARCHINST: architecturally defined instruction events exist.
  public static let architecturalInstructions = Self(rawValue: 1 << 4)
  /// PMSIDR.LDS: load/store data-source information exists.
  public static let loadStoreDataSource = Self(rawValue: 1 << 5)
  /// PMSIDR.ERND: exact random interval perturbation is implemented.
  public static let exactRandomInterval = Self(rawValue: 1 << 6)
  /// PMSIDR.EFT: extended operation-type filter bits are implemented.
  public static let extendedTypeFilter = Self(rawValue: 1 << 7)
  /// PMSIDR.FDS: data-source filtering through PMSDSFR is implemented.
  public static let dataSourceFilter = Self(rawValue: 1 << 8)
  /// PMSIDR.CRR: call-return branch records are implemented. There is no
  /// separate PMSCR enable in the architectural host control; the packet
  /// decoder exposes their branch and previous-target evidence, while
  /// correlating packets into a serialized call chain remains composition work.
  public static let callReturn = Self(rawValue: 1 << 9)
  /// PMSIDR.SME: SME operations can be sampled.
  public static let scalableMatrix = Self(rawValue: 1 << 10)
  /// PMSIDR.PBT: previous-branch-target address packets are implemented.
  /// These packets are the address-side evidence used with call-return branch
  /// records; the decoder exposes them under address index four.
  public static let previousBranchTarget = Self(rawValue: 1 << 11)
  /// PMSIDR.FPF: floating-point operation filtering evidence is implemented.
  /// This is exact discovery evidence; this port does not use it to relax the
  /// existing conservative EFT requirement for FP/SIMD type-filter bits.
  public static let floatingPointFilter = Self(rawValue: 1 << 12)
}

/// PMSIDR_EL1.ALTCLK, the implementation's alternative-clock support for
/// statistical-profiling timestamps. Tarwin currently admits only the
/// architectural virtual and physical counters in a program; this discovery
/// value prevents a reserved encoding from being mistaken for either one.
public enum ArmStatisticalProfilingAlternativeClockSupport: UInt8, Equatable, Sendable {
  case notImplemented = 0
  case implemented = 1
  case implementationDefined = 15
}

/// How this implementation reports an error while writing the profiling
/// buffer, as described by PMBIDR_EL1.EA.
public enum ArmStatisticalProfilingBufferErrorReporting: UInt8, Equatable, Sendable {
  /// The implementation does not describe its buffer-error reporting.
  case notDescribed = 0
  /// The error is ignored for profiling purposes.
  case ignored = 1
  /// The error is reported as a system error.
  case systemError = 2
}

/// The operational capability facts needed to validate one profiling
/// program or buffer. One CPU's discovery supplies these facts directly;
/// machine-wide admission supplies their conservative intersection. The
/// protocol deliberately excludes raw identification registers and error
/// policy evidence: those are diagnostics or admission policy, not inputs to
/// the architectural encodings validated here.
public protocol ArmStatisticalProfilingOperationalCapabilities {
  var version: ArmStatisticalProfilingVersion { get }
  var features: ArmStatisticalProfilingFeatures { get }
  var alignment: UInt64 { get }
  var maximumRecordSize: UInt64 { get }
  var counterBits: UInt8 { get }
  var recommendedMinimumInterval: UInt32 { get }
  var supportedEventMask: UInt64 { get }
}

/// The exact discovery evidence of one CPU's statistical profiler. Every
/// scalar is architectural evidence, not a policy choice: buffer alignment,
/// maximum record size, the implemented saturating-count width, exact support
/// for record format zero and the event bits implemented by the device.
/// Machine-wide admission is the composition's
/// intersection of these values over every CPU on which a session may run.
public struct ArmStatisticalProfilingCapabilities: ArmStatisticalProfilingOperationalCapabilities,
  Equatable, Sendable
{
  public let version: ArmStatisticalProfilingVersion
  public let features: ArmStatisticalProfilingFeatures
  /// Minimum byte alignment of a profiling-buffer write boundary.
  public let alignment: UInt64
  /// Largest record the implementation can emit, in bytes.
  public let maximumRecordSize: UInt64
  /// Width of the implementation's saturating sample counter: 12 or 16 bits.
  public let counterBits: UInt8
  /// Implementation-recommended minimum sample interval, in operations.
  public let recommendedMinimumInterval: UInt32
  /// Implemented PMSEVFR/PMSNEVFR event bits, measured by an all-ones write
  /// while profiling is quiesced. Bits outside this mask are architectural
  /// zero and may not be requested.
  public let supportedEventMask: UInt64
  /// Raw PMSIDR_EL1 retained for diagnostics and future composition gates.
  public let profilingID: UInt64
  /// PMSIDR_EL1.ALTCLK, typed before any future timestamp-counter policy can
  /// use implementation-specific clock evidence.
  public let alternativeClockSupport: ArmStatisticalProfilingAlternativeClockSupport
  /// PMBIDR_EL1.EA, typed before policy decides whether a platform's error
  /// behavior is acceptable for a profiling session.
  public let bufferErrorReporting: ArmStatisticalProfilingBufferErrorReporting
  /// Raw PMBIDR_EL1 retained for diagnostics.
  public let bufferID: UInt64

  /// PMBIDR.P bit four: set means a higher exception level owns the buffer.
  private static let bufferOwnedElsewhere: UInt64 = 1 << 4

  /// Discover the calling CPU's profiler while it is quiescent. This writes
  /// PMSCR_EL2 zero, drains and disables any old buffer before measuring
  /// PMSEVFR support; it is a bring-up or session-acquisition operation, never
  /// something performed while another owner is profiling.
  @_semantics("tarwin.context.any")
  public static func discover<M: ArmStatisticalProfilingMachine>(
    machine: inout M
  ) -> ArmStatisticalProfilingCapabilities? {
    machine.writeProfilingControl(0)
    machine.synchronizeProfiling()
    machine.writeBufferLimit(0)
    machine.writeBufferStatus(0)

    guard let version = ArmStatisticalProfilingVersion(debugFeature0: machine.readDebugFeature0())
    else { return nil }
    let bufferID = machine.readBufferID()
    guard bufferID & bufferOwnedElsewhere == 0 else { return nil }
    guard let bufferErrorReporting = ArmStatisticalProfilingBufferErrorReporting(
      rawValue: UInt8((bufferID >> 8) & 0xf))
    else { return nil }

    let alignmentField = bufferID & 0xf
    let alignment = UInt64(1) << alignmentField
    guard alignment <= 2048 else { return nil }

    let profilingID = machine.readProfilingID()
    // PMSIDR.FORMAT describes the record-packet format. This port implements
    // format zero, the architectural stream decoded by
    // `StatisticalProfilingRecords.swift`. A nonzero format may be a newer or
    // implementation-defined incompatible stream; admitting it here would make
    // the exact decoder silently misinterpret hardware evidence.
    guard (profilingID >> 20) & 0xf == 0 else { return nil }
    guard let alternativeClockSupport = ArmStatisticalProfilingAlternativeClockSupport(
      rawValue: UInt8((profilingID >> 28) & 0xf))
    else { return nil }
    var features: ArmStatisticalProfilingFeatures = []
    if profilingID & 1 != 0 { features.insert(.eventFilter) }
    if profilingID & (1 << 6) != 0 { features.insert(.inverseEventFilter) }
    if profilingID & (1 << 1) != 0 { features.insert(.typeFilter) }
    if profilingID & (1 << 2) != 0 { features.insert(.latencyFilter) }
    if profilingID & (1 << 3) != 0 { features.insert(.architecturalInstructions) }
    if profilingID & (1 << 4) != 0 { features.insert(.loadStoreDataSource) }
    if profilingID & (1 << 5) != 0 { features.insert(.exactRandomInterval) }
    if profilingID & (1 << 26) != 0 { features.insert(.extendedTypeFilter) }
    if profilingID & (1 << 7) != 0 { features.insert(.dataSourceFilter) }
    if profilingID & (1 << 25) != 0 { features.insert(.callReturn) }
    if profilingID & (UInt64(1) << 32) != 0 { features.insert(.scalableMatrix) }
    if profilingID & (1 << 24) != 0 { features.insert(.previousBranchTarget) }
    if profilingID & (1 << 27) != 0 { features.insert(.floatingPointFilter) }
    if version.rawValue >= ArmStatisticalProfilingVersion.v1p2.rawValue {
      // Discard is architectural from SPEv1p2 even though it has no PMSIDR bit.
    }

    let countField = (profilingID >> 16) & 0xf
    let counterBits: UInt8
    switch countField {
    case 2: counterBits = 12
    case 3: counterBits = 16
    default: return nil
    }

    let sizeField = (profilingID >> 12) & 0xf
    let maximumRecordSize = UInt64(1) << sizeField
    guard maximumRecordSize >= 16, maximumRecordSize <= 2048 else { return nil }

    let recommendedMinimumInterval: UInt32
    switch (profilingID >> 8) & 0xf {
    case 0: recommendedMinimumInterval = 256
    case 2: recommendedMinimumInterval = 512
    case 3: recommendedMinimumInterval = 768
    case 4: recommendedMinimumInterval = 1024
    case 5: recommendedMinimumInterval = 1536
    case 6: recommendedMinimumInterval = 2048
    case 7: recommendedMinimumInterval = 3072
    case 8: recommendedMinimumInterval = 4096
    default: return nil
    }

    machine.writeEventFilter(UInt64.max)
    let supportedEventMask = machine.readEventFilter()
    machine.writeEventFilter(0)
    guard machine.readEventFilter() == 0 else { return nil }

    return ArmStatisticalProfilingCapabilities(
      version: version,
      features: features,
      alignment: alignment,
      maximumRecordSize: maximumRecordSize,
      counterBits: counterBits,
      recommendedMinimumInterval: recommendedMinimumInterval,
      supportedEventMask: supportedEventMask,
      profilingID: profilingID,
      alternativeClockSupport: alternativeClockSupport,
      bufferErrorReporting: bufferErrorReporting,
      bufferID: bufferID)
  }
}

/// Every PMBIDR.EA reporting kind observed in a processor set. This is a
/// union rather than an intersection because error-reporting policy must know
/// about every behavior that can occur on a CPU running the session.
public struct ArmStatisticalProfilingBufferErrorReportingSet: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let notDescribed = Self(rawValue: 1 << 0)
  public static let ignored = Self(rawValue: 1 << 1)
  public static let systemError = Self(rawValue: 1 << 2)

  @_semantics("tarwin.context.any")
  public init(_ reporting: ArmStatisticalProfilingBufferErrorReporting) {
    switch reporting {
    case .notDescribed: self = .notDescribed
    case .ignored: self = .ignored
    case .systemError: self = .systemError
    }
  }
}

/// Conservative operational evidence for a statistical-profiling session
/// that may run on any CPU in one machine-wide set. Version and feature bits
/// are the common subset; event support is intersected; buffer alignment,
/// maximum record size and the recommended minimum interval use the largest
/// requirement any CPU can impose; the saturating-count width uses the
/// narrowest implementation. The result is intentionally free of raw
/// identification registers: those belong to each CPU's discovery evidence
/// and must not be presented as one hardware value.
public struct ArmStatisticalProfilingMachineWideCapabilities:
  ArmStatisticalProfilingOperationalCapabilities, Equatable, Sendable
{
  public let version: ArmStatisticalProfilingVersion
  public let features: ArmStatisticalProfilingFeatures
  public let alignment: UInt64
  public let maximumRecordSize: UInt64
  public let counterBits: UInt8
  public let recommendedMinimumInterval: UInt32
  public let supportedEventMask: UInt64
  /// Every buffer-error reporting behavior present in the set.
  public let bufferErrorReporting: ArmStatisticalProfilingBufferErrorReportingSet
  /// The one alternative-clock behavior shared by every CPU, or nil when the
  /// set is heterogeneous. Nil is mixture evidence, not a claim that no CPU
  /// implements an alternative clock.
  public let uniformAlternativeClockSupport: ArmStatisticalProfilingAlternativeClockSupport?

  @_semantics("tarwin.context.any")
  init(
    version: ArmStatisticalProfilingVersion,
    features: ArmStatisticalProfilingFeatures,
    alignment: UInt64,
    maximumRecordSize: UInt64,
    counterBits: UInt8,
    recommendedMinimumInterval: UInt32,
    supportedEventMask: UInt64,
    bufferErrorReporting: ArmStatisticalProfilingBufferErrorReportingSet,
    uniformAlternativeClockSupport: ArmStatisticalProfilingAlternativeClockSupport?
  ) {
    self.version = version
    self.features = features
    self.alignment = alignment
    self.maximumRecordSize = maximumRecordSize
    self.counterBits = counterBits
    self.recommendedMinimumInterval = recommendedMinimumInterval
    self.supportedEventMask = supportedEventMask
    self.bufferErrorReporting = bufferErrorReporting
    self.uniformAlternativeClockSupport = uniformAlternativeClockSupport
  }
}

/// Fixed-size accumulator for machine-wide statistical-profiling evidence.
/// The SMP enumerator folds the exact discovery of every online CPU into this
/// value before a migratory or system-wide profiling session is admitted. It
/// performs no allocation and does not scan prior CPUs: each fold is constant
/// cost because every field is scalar architectural evidence.
public struct ArmStatisticalProfilingProcessorSet: Equatable, Sendable {
  public private(set) var cpuCount: UInt32 = 0
  public private(set) var machineWide: ArmStatisticalProfilingMachineWideCapabilities?
  /// CPU-count storage overflowed. This is fail-closed composition evidence,
  /// not a machine with no profiler.
  public private(set) var evidenceOverflowed = false

  @_semantics("tarwin.context.any")
  public init() {}

  /// Fold one online CPU's exact discovery into the machine-wide answer.
  /// CPU membership and duplicate detection belong to the processor
  /// enumerator; this accumulator owns only the arithmetic intersection.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ cpu: ArmStatisticalProfilingCapabilities) {
    guard cpuCount != UInt32.max else {
      evidenceOverflowed = true
      machineWide = nil
      return
    }
    cpuCount += 1
    guard let existing = machineWide else {
      machineWide = ArmStatisticalProfilingMachineWideCapabilities(
        version: cpu.version,
        features: cpu.features,
        alignment: cpu.alignment,
        maximumRecordSize: cpu.maximumRecordSize,
        counterBits: cpu.counterBits,
        recommendedMinimumInterval: cpu.recommendedMinimumInterval,
        supportedEventMask: cpu.supportedEventMask,
        bufferErrorReporting: ArmStatisticalProfilingBufferErrorReportingSet(cpu.bufferErrorReporting),
        uniformAlternativeClockSupport: cpu.alternativeClockSupport)
      return
    }

    let version = cpu.version.rawValue < existing.version.rawValue ? cpu.version : existing.version
    machineWide = ArmStatisticalProfilingMachineWideCapabilities(
      version: version,
      features: existing.features.intersection(cpu.features),
      alignment: max(existing.alignment, cpu.alignment),
      maximumRecordSize: max(existing.maximumRecordSize, cpu.maximumRecordSize),
      counterBits: min(existing.counterBits, cpu.counterBits),
      recommendedMinimumInterval: max(
        existing.recommendedMinimumInterval, cpu.recommendedMinimumInterval),
      supportedEventMask: existing.supportedEventMask & cpu.supportedEventMask,
      bufferErrorReporting: existing.bufferErrorReporting.union(
        ArmStatisticalProfilingBufferErrorReportingSet(cpu.bufferErrorReporting)),
      uniformAlternativeClockSupport:
        existing.uniformAlternativeClockSupport == cpu.alternativeClockSupport
        ? existing.uniformAlternativeClockSupport : nil)
  }
}

/// Which parts of Tarwin's fixed host regime a session profiles.
public enum ArmStatisticalProfilingScope: UInt8, Equatable, Sendable {
  /// Host EL0 user execution only (PMSCR_EL2.E0HSPE).
  case user = 0
  /// The non-secure EL2 kernel only (PMSCR_EL2.E2SPE).
  case kernel = 1
  /// Both sides of the host kernel/user boundary. Guest EL1 execution is not
  /// silently included in system-wide evidence; hypervisor attribution is a
  /// separate composition decision.
  case system = 2
}

/// The timestamp counter carried in records when timestamps are enabled.
public enum ArmStatisticalProfilingTimestampCounter: UInt8, Equatable, Sendable {
  /// PMSCR_EL2.PCT = 0: the virtual counter, Tarwin's monotonic time base in
  /// the fixed E2H+TGE host regime.
  case virtual = 0
  /// PMSCR_EL2.PCT = 1: the physical counter.
  case physical = 1
}

/// Exact operation-type filtering bits of PMSFCR_EL1. The low bits select
/// branch, load, store, floating-point and vector operation classes; the high
/// bits are the architectural extended masks. Composition chooses the classes;
/// this type merely prevents reserved bits from becoming a different program.
public struct ArmStatisticalProfilingTypeFilter: OptionSet, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let branch = Self(rawValue: 1 << 16)
  public static let load = Self(rawValue: 1 << 17)
  public static let store = Self(rawValue: 1 << 18)
  public static let floatingPoint = Self(rawValue: 1 << 19)
  public static let vector = Self(rawValue: 1 << 20)
  public static let branchMask = Self(rawValue: UInt64(1) << 48)
  public static let loadMask = Self(rawValue: UInt64(1) << 49)
  public static let storeMask = Self(rawValue: UInt64(1) << 50)
  public static let floatingPointMask = Self(rawValue: UInt64(1) << 51)
  public static let vectorMask = Self(rawValue: UInt64(1) << 52)

  public static let ordinaryOperations: Self = [.branch, .load, .store]
  public static let validBits: UInt64 = (0x1f << 16) | (0x1f << 48)
  public static let extendedBits: UInt64 = (3 << 19) | (0x1f << 48)

  @_semantics("tarwin.context.any")
  public var isExact: Bool { rawValue & ~Self.validBits == 0 }
}

/// A semantically validated profiling program. The interval is in operations
/// rather than pre-shifted register bits: the architecture contract accepts
/// one through 2^24−1 and this type performs the single exact PMSIRR encoding.
/// `eventFilter` and `inverseEventFilter` are implementation-described event
/// bitmasks; both are validated against the measured support mask rather than
/// treated as arbitrary opaque configuration.
public struct ArmStatisticalProfilingProgram: Equatable, Sendable {
  public let scope: ArmStatisticalProfilingScope
  public let interval: UInt32
  public let randomizeInterval: Bool
  public let timestamps: Bool
  public let timestampCounter: ArmStatisticalProfilingTimestampCounter
  public let physicalAddresses: Bool
  public let contextIdentifiers: Bool
  public let typeFilter: ArmStatisticalProfilingTypeFilter
  public let eventFilter: UInt64
  public let inverseEventFilter: UInt64
  public let inverseDataSourceFilter: UInt64
  public let minimumLatency: UInt16
  public let discardWhenFull: Bool

  /// Validate a session against exact per-CPU or machine-wide operational
  /// capabilities. Nil refuses unsupported filters, random perturbation,
  /// intervals the implementation's PMSICR width cannot represent, discard
  /// mode and reserved type bits before any system register is written.
  /// Entitlement decisions about physical addresses, kernel evidence
  /// and system-wide access remain above this layer.
  @_semantics("tarwin.context.any")
  public init?<C: ArmStatisticalProfilingOperationalCapabilities>(
    scope: ArmStatisticalProfilingScope,
    interval: UInt32,
    randomizeInterval: Bool = false,
    timestamps: Bool = true,
    timestampCounter: ArmStatisticalProfilingTimestampCounter = .virtual,
    physicalAddresses: Bool = false,
    contextIdentifiers: Bool = false,
    typeFilter: ArmStatisticalProfilingTypeFilter = [],
    eventFilter: UInt64 = 0,
    inverseEventFilter: UInt64 = 0,
    inverseDataSourceFilter: UInt64 = 0,
    minimumLatency: UInt16 = 0,
    discardWhenFull: Bool = false,
    capabilities: C
  ) {
    let maximumCount = capabilities.counterBits >= 32
      ? UInt32.max
      : (UInt32(1) << capabilities.counterBits) - 1
    guard interval > 0, interval <= 0xff_ffff, interval <= maximumCount,
      typeFilter.isExact
    else { return nil }
    if randomizeInterval, !capabilities.features.contains(.exactRandomInterval) { return nil }
    if typeFilter.rawValue != 0 {
      guard capabilities.features.contains(.typeFilter) else { return nil }
      if typeFilter.rawValue & ArmStatisticalProfilingTypeFilter.extendedBits != 0,
        !capabilities.features.contains(.extendedTypeFilter)
      { return nil }
    }
    if eventFilter != 0 {
      guard capabilities.features.contains(.eventFilter),
        eventFilter & ~capabilities.supportedEventMask == 0
      else { return nil }
    }
    if inverseEventFilter != 0 {
      guard capabilities.features.contains(.inverseEventFilter),
        inverseEventFilter & ~capabilities.supportedEventMask == 0
      else { return nil }
    }
    if inverseDataSourceFilter != 0, !capabilities.features.contains(.dataSourceFilter) { return nil }
    if minimumLatency != 0, !capabilities.features.contains(.latencyFilter) { return nil }
    if discardWhenFull, capabilities.version.rawValue < ArmStatisticalProfilingVersion.v1p2.rawValue {
      return nil
    }

    self.scope = scope
    self.interval = interval
    self.randomizeInterval = randomizeInterval
    self.timestamps = timestamps
    self.timestampCounter = timestampCounter
    self.physicalAddresses = physicalAddresses
    self.contextIdentifiers = contextIdentifiers
    self.typeFilter = typeFilter
    self.eventFilter = eventFilter
    self.inverseEventFilter = inverseEventFilter
    self.inverseDataSourceFilter = inverseDataSourceFilter
    self.minimumLatency = minimumLatency
    self.discardWhenFull = discardWhenFull
  }
}

/// Register images derived once from a valid program. Keeping these values
/// immutable makes the hot arm/rearm path a sequence of exact writes and
/// readbacks rather than a re-evaluation of user-controlled facts.
public struct ArmStatisticalProfilingRegisterProgram: Equatable, Sendable {
  public let profilingControl: UInt64
  public let filterControl: UInt64
  public let eventFilter: UInt64
  public let inverseEventFilter: UInt64
  public let inverseDataSourceFilter: UInt64
  public let latencyFilter: UInt64
  public let intervalReload: UInt64
  public let initialCount: UInt64

  /// PMSCR_EL2 bits owned by this implementation.
  public static let profilingControlMask: UInt64 = 0b1100_0000 | (1 << 5) | (1 << 4) | (1 << 3) | 0b11
  /// PMSFCR bits owned or validated by this implementation.
  public static let filterControlMask: UInt64 = ArmStatisticalProfilingTypeFilter.validBits | 0b1_1111

  @_semantics("tarwin.context.any")
  public init(program: ArmStatisticalProfilingProgram) {
    var control: UInt64 = 0
    switch program.scope {
    case .user: control |= 1
    case .kernel: control |= 1 << 1
    case .system: control |= 0b11
    }
    if program.contextIdentifiers { control |= 1 << 3 }
    if program.physicalAddresses { control |= 1 << 4 }
    if program.timestamps {
      control |= 1 << 5
      if program.timestampCounter == .physical { control |= 1 << 6 }
    }

    var filter = program.typeFilter.rawValue
    if program.typeFilter.rawValue != 0 { filter |= 1 << 1 }
    if program.eventFilter != 0 { filter |= 1 }
    if program.inverseEventFilter != 0 { filter |= 1 << 3 }
    if program.inverseDataSourceFilter != 0 { filter |= 1 << 4 }
    if program.minimumLatency != 0 { filter |= 1 << 2 }

    profilingControl = control
    filterControl = filter
    eventFilter = program.eventFilter
    inverseEventFilter = program.inverseEventFilter
    inverseDataSourceFilter = program.inverseDataSourceFilter
    latencyFilter = UInt64(program.minimumLatency)
    intervalReload = (UInt64(program.interval) << 8) | (program.randomizeInterval ? 1 : 0)
    initialCount = UInt64(program.interval)
  }
}

/// A contiguous pinned virtual-memory profiling buffer. The end must be
/// exactly representable in PMBLIMITR_EL1: the register carries the limit in
/// bits [63:12], so a non-4 KiB-aligned end would silently become a different
/// boundary. The base must satisfy the implementation's write alignment and
/// the length must contain at least one maximum-size record.
public struct ArmStatisticalProfilingBuffer: Equatable, Sendable {
  public let baseAddress: UInt64
  public let length: UInt64
  public let limitAddress: UInt64

  @_semantics("tarwin.context.any")
  public init?<C: ArmStatisticalProfilingOperationalCapabilities>(
    baseAddress: UInt64,
    length: UInt64,
    capabilities: C
  ) {
    guard baseAddress != 0, length != 0,
      baseAddress & (capabilities.alignment - 1) == 0,
      length >= capabilities.maximumRecordSize,
      length & (capabilities.alignment - 1) == 0
    else { return nil }
    let (end, overflow) = baseAddress.addingReportingOverflow(length)
    guard !overflow, end != 0, end & 4095 == 0 else { return nil }
    self.baseAddress = baseAddress
    self.length = length
    limitAddress = end
  }

  /// The exact PMBLIMITR_EL1 value for an enabled buffer in fill or discard
  /// mode. Fill uses architectural encoding zero; discard is encoding two.
  @_semantics("tarwin.context.any")
  public func limitControl(discardWhenFull: Bool) -> UInt64 {
    limitAddress | (discardWhenFull ? 2 << 1 : 0) | 1
  }

  /// The enabled bits plus mode bits, the only low bits this implementation
  /// ever programs in PMBLIMITR_EL1.
  public static let limitControlMask: UInt64 = 0b111

  @_semantics("tarwin.context.any")
  public func containsOffset(_ offset: UInt64, alignment: UInt64) -> Bool {
    offset < length && offset & (alignment - 1) == 0
  }
}

/// What PMBSR_EL1 says about a service interrupt. `rawStatus` is always
/// preserved because MSS and future event encodings are diagnostic evidence.
public enum ArmStatisticalProfilingServiceKind: UInt8, Equatable, Sendable {
  /// The buffer-management event is architectural buffer-full evidence.
  case full = 0
  /// A stage-one translation fault stopped profiling.
  case stageOneFault = 1
  /// A stage-two translation fault stopped profiling.
  case stageTwoFault = 2
  /// A granule-protection-check fault stopped profiling.
  case granuleProtectionFault = 3
  /// The implementation-defined fault class was reported.
  case implementationDefinedFault = 4
  /// A reserved event or buffer-status encoding was reported. This is fatal
  /// hardware evidence, never another full-buffer condition.
  case unknown = 5
}

/// The exact state attributed to one profiling-buffer service interrupt.
public struct ArmStatisticalProfilingService: Equatable, Sendable {
  public let kind: ArmStatisticalProfilingServiceKind
  /// PMBSR.EC, the exact architectural event class before its `kind`
  /// classification. Keeping the raw six-bit class distinguishes a known class
  /// from a future encoding without consulting `rawStatus`.
  public let eventCode: UInt8
  /// PMBSR.MSS, the event-specific syndrome bits. Their interpretation depends
  /// on `eventCode`; the architecture surface preserves them exactly rather
  /// than discarding fault detail after classification.
  public let managementSpecificSyndrome: UInt16
  /// Bytes validly written before the interrupt, when the pointer is inside
  /// the programmed buffer. Nil means hardware left impossible pointer
  /// evidence and the session must be treated as corrupted.
  public let bytesWritten: UInt64?
  /// PMBSR_EL1.DL: at least one record or record fragment was lost.
  public let dataLost: Bool
  /// PMBSR_EL1.EA: the buffer-management event carries external-abort
  /// evidence. The precise abort behavior is implementation-described by
  /// PMBIDR.EA; this bit preserves the hardware fact beside EC/MSS.
  public let externalAbort: Bool
  /// PMBSR_EL1.COLL: two samples collided; raising the interval is composition
  /// policy, but the evidence is never discarded here.
  public let collision: Bool
  public let rawStatus: UInt64
  public let rawPointer: UInt64
}

/// The local architectural registers of the calling CPU's statistical
/// profiler. Models implement the register contract; embedded implementations
/// perform the system-register instructions. `synchronizeProfiling` is the
/// architectural PSB/DSB/ISB drain sequence needed after disabling profiling
/// or before consuming hardware-updated buffer state.
public protocol ArmStatisticalProfilingMachine {
  @_semantics("tarwin.context.any")
  mutating func readDebugFeature0() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func readProfilingID() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func readBufferID() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func readProfilingControl() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeProfilingControl(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readSampleCount() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeSampleCount(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readIntervalReload() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeIntervalReload(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readFilterControl() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeFilterControl(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readEventFilter() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeEventFilter(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readInverseEventFilter() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeInverseEventFilter(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readInverseDataSourceFilter() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeInverseDataSourceFilter(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readLatencyFilter() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeLatencyFilter(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readBufferPointer() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeBufferPointer(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readBufferLimit() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeBufferLimit(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func readBufferStatus() -> UInt64
  @_semantics("tarwin.context.any")
  mutating func writeBufferStatus(_ value: UInt64)
  @_semantics("tarwin.context.any")
  mutating func synchronizeProfiling()
}

/// One statistical-profiling session admitted under either exact per-CPU
/// capabilities or the machine-wide operational intersection. The value is
/// deliberately small; migration, object lifetime, memory pinning, sample
/// parsing and per-process attribution belong to performance-session
/// composition. `arm` and `rearm` verify every ownership-significant write.
public struct ArmStatisticalProfilingSession: Equatable, Sendable {
  /// The feature intersection under which this session was admitted. The
  /// complete capability value is deliberately not retained: after admission
  /// the arm and rearm paths need only feature presence and strictest buffer
  /// alignment. Retaining per-CPU facts would falsely imply that a migratory
  /// session still belongs to one CPU's implementation.
  public let features: ArmStatisticalProfilingFeatures
  /// The strictest buffer-write alignment under which the session was
  /// admitted. Rearm offsets must satisfy this intersection on every CPU the
  /// session may execute on.
  public let alignment: UInt64
  public let program: ArmStatisticalProfilingProgram
  public let registers: ArmStatisticalProfilingRegisterProgram
  public let buffer: ArmStatisticalProfilingBuffer
  public private(set) var running = false

  @_semantics("tarwin.context.any")
  public init<C: ArmStatisticalProfilingOperationalCapabilities>(
    capabilities: C,
    program: ArmStatisticalProfilingProgram,
    buffer: ArmStatisticalProfilingBuffer
  ) {
    features = capabilities.features
    alignment = capabilities.alignment
    self.program = program
    registers = ArmStatisticalProfilingRegisterProgram(program: program)
    self.buffer = buffer
  }

  /// Program the optional inverse-event register only when the feature exists.
  /// Accessing it on an implementation without FEAT_SPEv1p1 inverse filtering
  /// is not architecturally guaranteed, so absence is not probed by a write.
  @_semantics("tarwin.context.any")
  private func writeOptionalFilters<M: ArmStatisticalProfilingMachine>(_ machine: inout M) -> Bool {
    if features.contains(.inverseEventFilter) {
      machine.writeInverseEventFilter(registers.inverseEventFilter)
      guard machine.readInverseEventFilter() == registers.inverseEventFilter else { return false }
    }
    if features.contains(.dataSourceFilter) {
      machine.writeInverseDataSourceFilter(registers.inverseDataSourceFilter)
      guard machine.readInverseDataSourceFilter() == registers.inverseDataSourceFilter else { return false }
    }
    return true
  }

  /// Arm this session from a clean buffer. False leaves profiling disabled;
  /// a write that hardware did not take is never treated as a partial session.
  @_semantics("tarwin.context.any")
  public mutating func arm<M: ArmStatisticalProfilingMachine>(_ machine: inout M) -> Bool {
    running = false
    machine.writeProfilingControl(0)
    machine.synchronizeProfiling()
    machine.writeBufferLimit(0)
    machine.writeBufferStatus(0)

    machine.writeFilterControl(registers.filterControl)
    guard machine.readFilterControl() & ArmStatisticalProfilingRegisterProgram.filterControlMask
      == registers.filterControl
    else { return false }
    machine.writeEventFilter(registers.eventFilter)
    guard machine.readEventFilter() == registers.eventFilter else { return false }
    guard writeOptionalFilters(&machine) else { return false }
    machine.writeLatencyFilter(registers.latencyFilter)
    guard machine.readLatencyFilter() & 0xffff == registers.latencyFilter else { return false }
    machine.writeIntervalReload(registers.intervalReload)
    guard machine.readIntervalReload() & 0xffff_ff01 == registers.intervalReload else { return false }
    machine.writeSampleCount(registers.initialCount)
    guard machine.readSampleCount() & 0xffff_ffff == registers.initialCount else { return false }

    machine.writeBufferPointer(buffer.baseAddress)
    guard machine.readBufferPointer() == buffer.baseAddress else { return false }
    let limit = buffer.limitControl(discardWhenFull: program.discardWhenFull)
    machine.writeBufferLimit(limit)
    guard machine.readBufferLimit() & (buffer.limitAddress | ArmStatisticalProfilingBuffer.limitControlMask)
      == limit
    else { return false }

    machine.writeProfilingControl(registers.profilingControl)
    guard machine.readProfilingControl() & ArmStatisticalProfilingRegisterProgram.profilingControlMask
      == registers.profilingControl
    else {
      machine.writeBufferLimit(0)
      return false
    }
    running = true
    return true
  }

  /// Stop trace generation and drain all buffered records. The returned count
  /// is the live PMSICR value; it belongs to the session being removed and is
  /// evidence for exact context handoff, not a sample count interpreted here.
  @_semantics("tarwin.context.any")
  public mutating func stop<M: ArmStatisticalProfilingMachine>(
    _ machine: inout M
  ) -> (bytesWritten: UInt64?, sampleCount: UInt64, rawStatus: UInt64) {
    running = false
    machine.writeProfilingControl(0)
    machine.synchronizeProfiling()
    machine.writeBufferLimit(0)
    let pointer = machine.readBufferPointer()
    return (bytesWritten(in: pointer), machine.readSampleCount(), machine.readBufferStatus())
  }

  @_semantics("tarwin.context.any")
  private func bytesWritten(in pointer: UInt64) -> UInt64? {
    guard pointer >= buffer.baseAddress else { return nil }
    let offset = pointer - buffer.baseAddress
    guard offset <= buffer.length else { return nil }
    return offset
  }

  /// Construct the packet cursor for bytes already drained or frozen from
  /// this session's pinned buffer. The cursor deliberately uses
  /// `buffer.baseAddress` as its architectural alignment base: copying the
  /// bytes elsewhere must not change alignment-packet decoding.
  ///
  /// The caller of this `@unsafe` method vouches that the buffer's first
  /// `bytesWritten` bytes are readable for the cursor's use, normally because
  /// profiling has been stopped and the pinned pages remain owned by the
  /// draining performance session. No byte is written through the cursor.
  @_semantics("tarwin.context.any")
  @unsafe public func drainedRecordCursor(
    bytesWritten: UInt64
  ) -> ArmStatisticalProfilingRecordCursor<ArmStatisticalProfilingRecordMemory>? {
    guard bytesWritten <= buffer.length,
      let address = UInt(exactly: buffer.baseAddress),
      let base = unsafe UnsafePointer<UInt8>(bitPattern: address)
    else { return nil }
    let memory = unsafe ArmStatisticalProfilingRecordMemory(base: base, count: bytesWritten)
    return ArmStatisticalProfilingRecordCursor(
      source: memory, length: bytesWritten, bufferAddress: buffer.baseAddress)
  }

  /// Attribute the calling CPU's profiling-buffer interrupt. A clear service
  /// bit is spurious or foreign evidence and writes nothing. A set bit is
  /// decoded exactly; the status register is deliberately not cleared here,
  /// because the composition has not yet copied or otherwise consumed the
  /// bytes that the event describes.
  @_semantics("tarwin.context.any")
  public func service<M: ArmStatisticalProfilingMachine>(
    _ machine: inout M
  ) -> ArmStatisticalProfilingService? {
    machine.synchronizeProfiling()
    let status = machine.readBufferStatus()
    guard status & (1 << 17) != 0 else { return nil }
    let pointer = machine.readBufferPointer()
    let event = (status >> 26) & 0x3f
    let kind: ArmStatisticalProfilingServiceKind
    switch event {
    case 0:
      // For EC=BUF the whole MSS field is the buffer-status code. Masking
      // only six bits would misclassify nonzero upper syndrome bits as an
      // architectural full-buffer condition.
      let bufferStatus = status & 0xffff
      kind = bufferStatus == 1 ? .full : .unknown
    case 0b100100: kind = .stageOneFault
    case 0b100101: kind = .stageTwoFault
    case 0b011110: kind = .granuleProtectionFault
    case 0b011111: kind = .implementationDefinedFault
    default: kind = .unknown
    }
    return ArmStatisticalProfilingService(
      kind: kind,
      eventCode: UInt8(event),
      managementSpecificSyndrome: UInt16(status & 0xffff),
      bytesWritten: bytesWritten(in: pointer),
      dataLost: status & (1 << 19) != 0,
      externalAbort: status & (1 << 18) != 0,
      collision: status & (1 << 16) != 0,
      rawStatus: status,
      rawPointer: pointer)
  }

  /// After the composition has consumed the service event, clear the syndrome
  /// and resume at an aligned empty write offset. The pointer and limit are
  /// made sane before PMBSR is cleared, exactly as the architecture requires;
  /// failure leaves profiling stopped rather than resuming over unowned bytes.
  @_semantics("tarwin.context.any")
  public mutating func rearm<M: ArmStatisticalProfilingMachine>(
    offset: UInt64, machine: inout M
  ) -> Bool {
    guard buffer.containsOffset(offset, alignment: alignment) else {
      running = false
      return false
    }
    machine.writeProfilingControl(0)
    machine.synchronizeProfiling()
    machine.writeBufferLimit(0)
    machine.writeBufferPointer(buffer.baseAddress + offset)
    guard machine.readBufferPointer() == buffer.baseAddress + offset else {
      running = false
      return false
    }
    let limit = buffer.limitControl(discardWhenFull: program.discardWhenFull)
    machine.writeBufferLimit(limit)
    guard machine.readBufferLimit() & (buffer.limitAddress | ArmStatisticalProfilingBuffer.limitControlMask)
      == limit
    else {
      running = false
      return false
    }
    machine.writeBufferStatus(0)
    guard machine.readBufferStatus() == 0 else {
      running = false
      machine.writeBufferLimit(0)
      return false
    }
    machine.writeProfilingControl(registers.profilingControl)
    guard machine.readProfilingControl() & ArmStatisticalProfilingRegisterProgram.profilingControlMask
      == registers.profilingControl
    else {
      running = false
      machine.writeBufferLimit(0)
      return false
    }
    running = true
    return true
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmsidr") private func speReadPMSIDRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmbidr") private func speReadPMBIDRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmscr_el2") private func speReadPMSCREL2Assembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmscr_el2") private func speWritePMSCREL2Assembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmsicr") private func speReadPMSICRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmsicr") private func speWritePMSICRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmsirr") private func speReadPMSIRRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmsirr") private func speWritePMSIRRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmsfcr") private func speReadPMSFCRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmsfcr") private func speWritePMSFCRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmsevfr") private func speReadPMSEVFRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmsevfr") private func speWritePMSEVFRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmsnevfr") private func speReadPMSNEVFRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmsnevfr") private func speWritePMSNEVFRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmsdsfr") private func speReadPMSDSFRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmsdsfr") private func speWritePMSDSFRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmslatfr") private func speReadPMSLATFRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmslatfr") private func speWritePMSLATFRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmbptr") private func speReadPMBPTRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmbptr") private func speWritePMBPTRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmblimitr") private func speReadPMBLIMITRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmblimitr") private func speWritePMBLIMITRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_read_pmbsr") private func speReadPMBSRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_write_pmbsr") private func speWritePMBSRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_spe_synchronize") private func speSynchronizeAssembly()
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_read_id_aa64dfr0") private func speReadIDAA64DFR0Assembly() -> UInt64

  /// The calling CPU's statistical profiler. The composition owns the pinned
  /// buffer mapping and interrupt routing; this value only performs exact
  /// system-register operations on the current CPU.
  public struct ArmLocalStatisticalProfilingMachine: ArmStatisticalProfilingMachine {
    @_semantics("tarwin.context.any")
    public init() {}

    public func readDebugFeature0() -> UInt64 { speReadIDAA64DFR0Assembly() }
    public func readProfilingID() -> UInt64 { speReadPMSIDRAssembly() }
    public func readBufferID() -> UInt64 { speReadPMBIDRAssembly() }
    public func readProfilingControl() -> UInt64 { speReadPMSCREL2Assembly() }
    public func writeProfilingControl(_ value: UInt64) { speWritePMSCREL2Assembly(value) }
    public func readSampleCount() -> UInt64 { speReadPMSICRAssembly() }
    public func writeSampleCount(_ value: UInt64) { speWritePMSICRAssembly(value) }
    public func readIntervalReload() -> UInt64 { speReadPMSIRRAssembly() }
    public func writeIntervalReload(_ value: UInt64) { speWritePMSIRRAssembly(value) }
    public func readFilterControl() -> UInt64 { speReadPMSFCRAssembly() }
    public func writeFilterControl(_ value: UInt64) { speWritePMSFCRAssembly(value) }
    public func readEventFilter() -> UInt64 { speReadPMSEVFRAssembly() }
    public func writeEventFilter(_ value: UInt64) { speWritePMSEVFRAssembly(value) }
    public func readInverseEventFilter() -> UInt64 { speReadPMSNEVFRAssembly() }
    public func writeInverseEventFilter(_ value: UInt64) { speWritePMSNEVFRAssembly(value) }
    public func readInverseDataSourceFilter() -> UInt64 { speReadPMSDSFRAssembly() }
    public func writeInverseDataSourceFilter(_ value: UInt64) { speWritePMSDSFRAssembly(value) }
    public func readLatencyFilter() -> UInt64 { speReadPMSLATFRAssembly() }
    public func writeLatencyFilter(_ value: UInt64) { speWritePMSLATFRAssembly(value) }
    public func readBufferPointer() -> UInt64 { speReadPMBPTRAssembly() }
    public func writeBufferPointer(_ value: UInt64) { speWritePMBPTRAssembly(value) }
    public func readBufferLimit() -> UInt64 { speReadPMBLIMITRAssembly() }
    public func writeBufferLimit(_ value: UInt64) { speWritePMBLIMITRAssembly(value) }
    public func readBufferStatus() -> UInt64 { speReadPMBSRAssembly() }
    public func writeBufferStatus(_ value: UInt64) { speWritePMBSRAssembly(value) }
    public func synchronizeProfiling() { speSynchronizeAssembly() }
  }
#endif
