/// One decoded version-one LibTessera `JobPolicy` input record. This type
/// preserves the public zero markers exactly: zero memory or CPU share means
/// inherit the offered ceiling, zero thread or handle width means default
/// width at creation and unchanged width in replacement, while zero maximum
/// processes is a real ceiling that admits no process. Normalization happens
/// only against the exact parent or current policy supplied by the job owner.
public struct JobPolicyWireRequest: Equatable, Sendable {
  public let maximumProcesses: UInt32
  public let maximumThreadsPerProcess: UInt32
  public let maximumHandlesPerProcess: UInt32
  public let memoryLimit: UInt64
  public let cpuShare: UInt32
  public let qosCeiling: UInt8
  public let denials: UInt32

  /// Validate one semantic wire request. Width zero remains valid here
  /// because it is the public inherit/default marker; nonzero widths must be
  /// representable by Tarwin's fixed-width process, thread and handle owners.
  public init?(
    maximumProcesses: UInt32,
    maximumThreadsPerProcess: UInt32,
    maximumHandlesPerProcess: UInt32,
    memoryLimit: UInt64,
    cpuShare: UInt32,
    qosCeiling: UInt8,
    denials: UInt32
  ) {
    guard maximumProcesses <= JobPolicyWire.maximumProcessCount,
      maximumThreadsPerProcess <= JobPolicyWire.maximumThreadCountPerProcess,
      maximumHandlesPerProcess <= JobPolicyWire.maximumHandleCountPerProcess,
      qosCeiling <= 5,
      denials & ~JobPolicy.validDenialsMask == 0
    else { return nil }
    self.maximumProcesses = maximumProcesses
    self.maximumThreadsPerProcess = maximumThreadsPerProcess
    self.maximumHandlesPerProcess = maximumHandlesPerProcess
    self.memoryLimit = memoryLimit
    self.cpuShare = cpuShare
    self.qosCeiling = qosCeiling
    self.denials = denials
  }

  /// Whether every caller-chosen ceiling axis is within the exact policy
  /// being offered. Unstated memory, CPU-share and width axes inherit or
  /// retain the ceiling and therefore cannot loosen it. Denials need no
  /// comparison here: normalization unions the request with the ceiling, so
  /// the wire bits are additive prohibitions and can never omit inherited
  /// authority even when they do not repeat those bits.
  public func isWithinCeiling(_ ceiling: JobPolicy) -> Bool {
    maximumProcesses <= ceiling.maximumProcesses
      && (maximumThreadsPerProcess == 0 || maximumThreadsPerProcess <= ceiling.maximumThreadsPerProcess)
      && (maximumHandlesPerProcess == 0 || maximumHandlesPerProcess <= ceiling.maximumHandlesPerProcess)
      && (memoryLimit == 0 || memoryLimit <= ceiling.memoryLimit)
      && (cpuShare == 0 || cpuShare <= ceiling.cpuShare)
      && qosCeiling <= ceiling.qosCeiling
  }

  /// Resolve the public wire request into the job table's normalized policy.
  /// Internal axes absent from version-one wire input — jetsam band, hard CPU
  /// limit and window, I/O ceiling, entitlement ceiling, kill-on-close and
  /// realtime ceiling — are inherited unchanged so public replacement can
  /// never loosen or reset them accidentally. Denials are unioned rather than
  /// overwritten for the same reason.
  ///
  /// Creation resolves a zero width to `defaultThreadsPerProcess` or
  /// `defaultHandlesPerProcess`, lowered to the offered ceiling. Replacement
  /// resolves zero width to the job's current normalized width, represented
  /// here by `ceiling`. Explicit widths are used exactly. The returned value
  /// is nil when the request loosens the ceiling, the platform defaults are
  /// malformed, or the resulting normalized policy is outside Tarwin's domain.
  public func tightenedPolicy(
    inheriting ceiling: JobPolicy,
    creating: Bool,
    defaultThreadsPerProcess: UInt32,
    defaultHandlesPerProcess: UInt32
  ) -> JobPolicy? {
    guard isWithinCeiling(ceiling) else { return nil }
    // Creation wire bits are locally added prohibitions: inherited denials
    // are unioned into the child even when the child does not repeat them.
    // Replacement is a new statement of the job's already effective denial
    // set, so omitting an existing bit there would loosen authority and is
    // refused rather than silently re-added.
    guard creating || ceiling.denials & ~denials == 0 else { return nil }
    guard defaultThreadsPerProcess != 0,
      defaultThreadsPerProcess <= JobPolicyWire.maximumThreadCountPerProcess,
      defaultHandlesPerProcess != 0,
      defaultHandlesPerProcess <= JobPolicyWire.maximumHandleCountPerProcess
    else { return nil }

    let threads: UInt32
    let handles: UInt32
    if creating {
      threads = maximumThreadsPerProcess == 0
        ? min(defaultThreadsPerProcess, ceiling.maximumThreadsPerProcess)
        : maximumThreadsPerProcess
      handles = maximumHandlesPerProcess == 0
        ? min(defaultHandlesPerProcess, ceiling.maximumHandlesPerProcess)
        : maximumHandlesPerProcess
    } else {
      threads = maximumThreadsPerProcess == 0
        ? ceiling.maximumThreadsPerProcess
        : maximumThreadsPerProcess
      handles = maximumHandlesPerProcess == 0
        ? ceiling.maximumHandlesPerProcess
        : maximumHandlesPerProcess
    }

    return JobPolicy(
      memoryLimit: memoryLimit == 0 ? ceiling.memoryLimit : memoryLimit,
      jetsamBand: ceiling.jetsamBand,
      qosCeiling: qosCeiling,
      cpuShare: cpuShare == 0 ? ceiling.cpuShare : cpuShare,
      cpuLimitPpb: ceiling.cpuLimitPpb,
      cpuWindowNS: ceiling.cpuWindowNS,
      ioCeiling: ceiling.ioCeiling,
      maximumProcesses: maximumProcesses,
      maximumThreadsPerProcess: threads,
      maximumHandlesPerProcess: handles,
      entitlementCeiling: ceiling.entitlementCeiling,
      killOnClose: ceiling.killOnClose,
      denials: denials | ceiling.denials,
      realtimeLimitPpb: ceiling.realtimeLimitPpb)
  }
}

/// Canonical byte-level codec for the 64-byte version-one LibTessera
/// `JobPolicy` input. The codec owns field order, little-endian encoding,
/// reserved-zero rejection and numeric-domain validation. It does not decide
/// whether a policy is authorized: inheritance and tightening require the
/// exact parent or current job policy and therefore belong to
/// `JobPolicyWireRequest` plus the job owner.
public enum JobPolicyWire {
  public static let byteCount = 64
  public static let maximumProcessCount: UInt32 = 1_048_576
  public static let maximumThreadCountPerProcess: UInt32 = 65_536
  public static let maximumHandleCountPerProcess: UInt32 = 1_048_576

  /// Parse one complete input record. A short record, unknown denial bit,
  /// out-of-domain count or nonzero reserved byte is malformed input rather
  /// than a loose policy silently enforced as a different request.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer
  ) -> JobPolicyWireAssessment {
    guard bytes.count >= byteCount else { return .refused(.shortInput) }
    guard loadUInt32(bytes, at: 12) == 0,
      loadUInt32(bytes, at: 36) == 0,
      loadUInt64(bytes, at: 40) == 0,
      loadUInt64(bytes, at: 48) == 0,
      loadUInt64(bytes, at: 56) == 0
    else { return .refused(.nonzeroReserved) }

    let processes = loadUInt32(bytes, at: 0)
    guard processes <= maximumProcessCount else {
      return .refused(.processCountOutOfRange(processes))
    }
    let threads = loadUInt32(bytes, at: 4)
    guard threads <= maximumThreadCountPerProcess else {
      return .refused(.threadCountOutOfRange(threads))
    }
    let handles = loadUInt32(bytes, at: 8)
    guard handles <= maximumHandleCountPerProcess else {
      return .refused(.handleCountOutOfRange(handles))
    }
    let qos = loadUInt32(bytes, at: 28)
    guard qos <= 5 else { return .refused(.qosOutOfRange(qos)) }
    let denials = loadUInt32(bytes, at: 32)
    guard denials & ~JobPolicy.validDenialsMask == 0 else {
      return .refused(.unknownDenials(denials))
    }
    guard let request = JobPolicyWireRequest(
      maximumProcesses: processes,
      maximumThreadsPerProcess: threads,
      maximumHandlesPerProcess: handles,
      memoryLimit: loadUInt64(bytes, at: 16),
      cpuShare: loadUInt32(bytes, at: 24),
      qosCeiling: UInt8(qos),
      denials: denials)
    else { return .refused(.invalidDomain) }
    return .valid(request)
  }

  /// Write one canonical little-endian input record. The output is validated
  /// before the first byte is stored so a caller can never consume a prefix
  /// as a complete policy. Reserved fields are always zero.
  @discardableResult
  public static func write(
    _ request: JobPolicyWireRequest,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard output.count >= byteCount else { return false }
    storeUInt32(request.maximumProcesses, into: output, at: 0)
    storeUInt32(request.maximumThreadsPerProcess, into: output, at: 4)
    storeUInt32(request.maximumHandlesPerProcess, into: output, at: 8)
    storeUInt32(0, into: output, at: 12)
    storeUInt64(request.memoryLimit, into: output, at: 16)
    storeUInt32(request.cpuShare, into: output, at: 24)
    storeUInt32(UInt32(request.qosCeiling), into: output, at: 28)
    storeUInt32(request.denials, into: output, at: 32)
    storeUInt32(0, into: output, at: 36)
    storeUInt64(0, into: output, at: 40)
    storeUInt64(0, into: output, at: 48)
    storeUInt64(0, into: output, at: 56)
    return true
  }

  private static func loadUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16
      | UInt32(bytes[offset + 3]) << 24
  }

  private static func loadUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    UInt64(loadUInt32(bytes, at: offset))
      | UInt64(loadUInt32(bytes, at: offset + 4)) << 32
  }

  private static func storeUInt32(
    _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    output[offset] = UInt8(truncatingIfNeeded: value)
    output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func storeUInt64(
    _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    storeUInt32(UInt32(truncatingIfNeeded: value), into: output, at: offset)
    storeUInt32(UInt32(truncatingIfNeeded: value >> 32), into: output, at: offset + 4)
  }
}

public enum JobPolicyWireIssue: Equatable, Sendable {
  case shortInput
  case nonzeroReserved
  case processCountOutOfRange(UInt32)
  case threadCountOutOfRange(UInt32)
  case handleCountOutOfRange(UInt32)
  case qosOutOfRange(UInt32)
  case unknownDenials(UInt32)
  case invalidDomain
}

public enum JobPolicyWireAssessment: Equatable, Sendable {
  case valid(JobPolicyWireRequest)
  case refused(JobPolicyWireIssue)
}
