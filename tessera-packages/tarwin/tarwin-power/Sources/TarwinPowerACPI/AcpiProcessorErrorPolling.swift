import TarwinFirmware

// ACPI processor error polling (ACPI 6.5 §8.4.7). `_PPE` is a processor's
// exact firmware recommendation for how often OSPM should poll it for
// corrected platform errors. It augments or overrides the static CPEP table;
// therefore absence and an integer zero are different evidence: absence means
// no ACPI-namespace override, while zero means this processor must not be
// polled. The decoder preserves that distinction for initialization and for
// every Bus Check re-evaluation.

/// One kernel CPU's `_PPE` evidence.
public struct AcpiProcessorErrorPolling: Equatable, Sendable {
  /// The processor namespace node, allowing the machine to join this row
  /// with CPEP evidence or the same CPU's other processor objects.
  public let node: AcpiNodeID
  /// The recommended polling interval in milliseconds, or nil when `_PPE`
  /// is absent. Zero is exact firmware evidence that this processor must not
  /// be polled; every other value is an upper bound on the interval.
  public let pollingIntervalMilliseconds: UInt64?

  public init(node: AcpiNodeID, pollingIntervalMilliseconds: UInt64?) {
    self.node = node
    self.pollingIntervalMilliseconds = pollingIntervalMilliseconds
  }
}

/// Why ACPI processor error-polling evidence could not be decoded.
public enum AcpiProcessorErrorPollingFailure: UInt8, Equatable, Sendable, Error {
  /// A CPU the kernel runs has no processor object with its `_UID`, or two
  /// objects have it.
  case processors = 1
  /// A processor's `_PPE` object exists but could not be evaluated.
  case evaluation = 2
  /// `_PPE` did not evaluate to an integer.
  case malformedPolling = 3
  /// Caller-pinned output is too small for the kernel CPUs.
  case capacity = 4
}

/// Read every kernel CPU's `_PPE` object in kernel CPU order.
///
/// `processorUIDs` uses the same order as `acpiIdleStates`. On success the
/// first `processorUIDs.count` elements of `cpus` are initialized in exactly
/// that order. Processors with no `_PPE` publish a nil interval rather than
/// zero, because zero is ACPI's explicit do-not-poll value and absence is a
/// missing override of CPEP evidence. The integer is not clamped or rounded:
/// firmware owns the millisecond recommendation.
///
/// The scan evaluates each object once, validates all rows before the first
/// output write and allocates as cold-boot firmware interpretation does. The
/// same function is also the exact Bus Check re-evaluation surface: callers
/// use a fresh generation of pinned output rather than mutating rows a live
/// error-polling machine may be reading.
public func acpiProcessorErrorPolling<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, processorUIDs: [UInt64],
  cpus: UnsafeMutableBufferPointer<AcpiProcessorErrorPolling>
) -> Result<Int, AcpiProcessorErrorPollingFailure> {
  let cpuCount = processorUIDs.count
  guard cpuCount != 0, cpus.count >= cpuCount else { return .failure(.capacity) }
  guard let nodes = acpi.processorNodes(processorUIDs) else { return .failure(.processors) }

  var decoded: [AcpiProcessorErrorPolling] = []
  decoded.reserveCapacity(cpuCount)
  for node in nodes {
    let interval: UInt64?
    switch acpi.ownValue(node, acpiName("_PPE")) {
    case .failed: return .failure(.evaluation)
    case .absent:
      interval = nil
    case .value(let value):
      guard case .integer(let integer) = value else { return .failure(.malformedPolling) }
      interval = integer
    }
    decoded.append(
      AcpiProcessorErrorPolling(node: node, pollingIntervalMilliseconds: interval))
  }

  for cpu in 0..<cpuCount {
    cpus.initializeElement(at: cpu, to: decoded[cpu])
  }
  return .success(cpuCount)
}
