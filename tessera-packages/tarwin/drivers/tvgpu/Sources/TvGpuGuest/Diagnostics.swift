/// Kernel/registry identity of the adapter and queue lane these diagnostics
/// describe. A wire surface or command integer never supplies either value.
public struct TvGpuLaneIdentity: Equatable, Sendable {
  public let adapter: UInt64
  public let queue: UInt64

  public init?(adapter: UInt64, queue: UInt64) {
    guard adapter != 0, queue != 0 else { return nil }
    self.adapter = adapter
    self.queue = queue
  }
}

/// Narrowest honest fault scope, ordered from the most specific command
/// scope outward. A report never widens scope merely because wider device
/// state exists.
public enum TvGpuFaultScope: UInt8, Sendable {
  case command = 1
  case queue = 2
  case context = 3
  case engine = 4
  case device = 5
}

public enum TvGpuFaultKind: UInt8, Sendable {
  case malformedCommand = 1
  case transportCorruption = 2
  case admissionFailure = 3
  case executionFailure = 4
  case reset = 5
  case removal = 6
  /// Terminal loss of lane execution state because the adapter power domain
  /// went down. Recovery is a new lane epoch, never reuse of the old one.
  case powerLoss = 7
}

/// Terminal lane revocation causes. Keeping this separate from the general
/// fault-kind enumeration prevents a revocation path from mislabeling itself
/// as a command fault; a client's doorbell-contract violation is transport
/// corruption rather than a reset or removal.
public enum TvGpuRevocationCause: Equatable, Sendable {
  case reset
  case removal
  case powerDown
  case protocolViolation

  public var faultKind: TvGpuFaultKind {
    switch self {
    case .reset: return .reset
    case .removal: return .removal
    case .powerDown: return .powerLoss
    case .protocolViolation: return .transportCorruption
    }
  }
}

/// Address classes use KMetal's memory-model names. `.none` is exact for a
/// command or transport fault that has no faulting address; it is not an
/// unknown or omitted address class.
public enum TvGpuFaultAddressClass: UInt8, Sendable {
  case none = 1
  case systemMemory = 2
  case deviceLocal = 3
  case gpuVirtual = 4
  case sharedVirtual = 5
}

/// One privacy-preserving fault report. It carries identities, scope, kind,
/// address class and recovery possibility only: never command bytes, pixel or
/// backing memory, host pointers or another client's payload. Zero means the
/// corresponding identity is honestly unknown; nonzero command/queue/context
/// identities are validated according to the report's scope.
public struct TvGpuFaultReport: Equatable, Sendable {
  public let scope: TvGpuFaultScope
  public let adapter: UInt64
  public let context: UInt64
  public let queue: UInt64
  public let serial: UInt64
  public let kind: TvGpuFaultKind
  public let addressClass: TvGpuFaultAddressClass
  public let recoveryPossible: Bool

  public init?(
    scope: TvGpuFaultScope,
    adapter: UInt64,
    context: UInt64,
    queue: UInt64,
    serial: UInt64 = 0,
    kind: TvGpuFaultKind,
    addressClass: TvGpuFaultAddressClass,
    recoveryPossible: Bool
  ) {
    guard adapter != 0 else { return nil }
    switch scope {
    case .command:
      guard context != 0, queue != 0, serial != 0 else { return nil }
    case .queue:
      guard context != 0, queue != 0, serial == 0 else { return nil }
    case .context:
      guard context != 0, serial == 0 else { return nil }
    case .engine, .device:
      guard serial == 0 else { return nil }
    }
    self.scope = scope
    self.adapter = adapter
    self.context = context
    self.queue = queue
    self.serial = serial
    self.kind = kind
    self.addressClass = addressClass
    self.recoveryPossible = recoveryPossible
  }
}

/// Additive performance state for one context-isolated software lane. The
/// lane is destroyed with its context, so these values can never be inherited
/// by another client; adapter-wide aggregation is a separate driver object
/// and requires the broader performance entitlement. Counts saturate rather
/// than wrapping into smaller evidence.
public struct TvGpuLaneCounters: Equatable, Sendable {
  public private(set) var submissions: UInt64 = 0
  public private(set) var completions: UInt64 = 0
  public private(set) var faults: UInt64 = 0
  public private(set) var memoryPressureBytes: UInt64 = 0
  public private(set) var resets: UInt64 = 0
  public private(set) var presentationLatencySamples: UInt64 = 0
  public private(set) var presentationLatencyNanosecondsTotal: UInt64 = 0
  public private(set) var presentationLatencyNanosecondsMaximum: UInt64 = 0
  public private(set) var powerTransitions: UInt64 = 0

  public init() {}

  private static func incremented(_ value: UInt64) -> UInt64 {
    value == .max ? .max : value + 1
  }

  /// Lane-event recording is public so a device lane implementation in
  /// another module (the hosted Metal lane in MosaicMetal) folds the same
  /// exact events into its context-isolated state; the lane owner remains
  /// the only caller, on its serialized device path.
  public mutating func recordSubmission() {
    submissions = Self.incremented(submissions)
  }

  public mutating func recordCompletion() {
    completions = Self.incremented(completions)
  }

  public mutating func recordFault() {
    faults = Self.incremented(faults)
  }

  public mutating func recordReset() {
    resets = Self.incremented(resets)
  }

  public mutating func recordPowerTransition() {
    powerTransitions = Self.incremented(powerTransitions)
  }

  /// Memory pressure is a current gauge, not a cumulative event count. The
  /// driver passes the exact bytes it attributes to this lane's context.
  public mutating func setMemoryPressure(bytes: UInt64) {
    memoryPressureBytes = bytes
  }

  /// Record one completed presentation latency in nanoseconds. Total and
  /// sample count preserve an exact mean without retaining per-frame client
  /// data; the maximum preserves the worst observed latency.
  public mutating func recordPresentationLatency(nanoseconds: UInt64) {
    presentationLatencySamples = Self.incremented(presentationLatencySamples)
    presentationLatencyNanosecondsTotal =
      presentationLatencyNanosecondsTotal > UInt64.max - nanoseconds
      ? UInt64.max : presentationLatencyNanosecondsTotal + nanoseconds
    if nanoseconds > presentationLatencyNanosecondsMaximum {
      presentationLatencyNanosecondsMaximum = nanoseconds
    }
  }
}

/// Adapter-wide performance state, explicitly labeled by adapter identity
/// because it can include activity from more than one client. Lane-attributed
/// submission/completion/fault/presentation events are folded in by attached
/// lanes at the moment they occur; adapter resets, power transitions and the
/// adapter memory-pressure gauge are recorded once by the device service
/// rather than once per affected lane. Counts saturate rather than wrapping.
/// A read is a value copy and requires the caller's live broader profiler
/// entitlement evaluation.
public struct TvGpuAdapterCounters: Equatable, Sendable {
  public let adapter: UInt64
  public private(set) var submissions: UInt64 = 0
  public private(set) var completions: UInt64 = 0
  public private(set) var faults: UInt64 = 0
  public private(set) var memoryPressureBytes: UInt64 = 0
  public private(set) var resets: UInt64 = 0
  public private(set) var presentationLatencySamples: UInt64 = 0
  public private(set) var presentationLatencyNanosecondsTotal: UInt64 = 0
  public private(set) var presentationLatencyNanosecondsMaximum: UInt64 = 0
  public private(set) var powerTransitions: UInt64 = 0

  public init?(adapter: UInt64) {
    guard adapter != 0 else { return nil }
    self.adapter = adapter
  }

  private static func incremented(_ value: UInt64) -> UInt64 {
    value == .max ? .max : value + 1
  }

  public mutating func recordSubmission() {
    submissions = Self.incremented(submissions)
  }

  public mutating func recordCompletion() {
    completions = Self.incremented(completions)
  }

  public mutating func recordFault() {
    faults = Self.incremented(faults)
  }

  /// Record one adapter reset once. Per-lane reset observations remain in the
  /// context-isolated lane counters; duplicating those observations here
  /// would overstate one physical adapter event.
  public mutating func recordReset() {
    resets = Self.incremented(resets)
  }

  /// Record one adapter power-state transition once, using the same scope
  /// rule as resets.
  public mutating func recordPowerTransition() {
    powerTransitions = Self.incremented(powerTransitions)
  }

  /// Adapter memory pressure is a current gauge owned by the device service,
  /// not a sum inferred by scanning lanes. The service passes the exact bytes
  /// it attributes to the adapter at this instant.
  public mutating func setMemoryPressure(bytes: UInt64) {
    memoryPressureBytes = bytes
  }

  public mutating func recordPresentationLatency(nanoseconds: UInt64) {
    presentationLatencySamples = Self.incremented(presentationLatencySamples)
    presentationLatencyNanosecondsTotal =
      presentationLatencyNanosecondsTotal > UInt64.max - nanoseconds
      ? UInt64.max : presentationLatencyNanosecondsTotal + nanoseconds
    if nanoseconds > presentationLatencyNanosecondsMaximum {
      presentationLatencyNanosecondsMaximum = nanoseconds
    }
  }

  /// Adapter-wide state may reveal other clients' activity. The boolean must
  /// be the recorded result of Tarwin's live `tessera.kmetal.performance`
  /// entitlement query for the reader; it is not authority by itself.
  public func read(performanceEntitled: Bool) -> TvGpuAdapterCounters? {
    performanceEntitled ? self : nil
  }
}
