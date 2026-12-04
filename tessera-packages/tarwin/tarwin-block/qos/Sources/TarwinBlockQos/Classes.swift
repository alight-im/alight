import TarwinBlockWire

/// The thread QoS numbers of the system-call ABI, on the single scale the
/// I/O ceiling is read on (section 20.2, ST-058): a larger number is more
/// urgent. These are the values `BlockQosThreading` reports; they are not
/// wire bytes and never reach a driver.
public enum BlockThreadClass {
  public static let background: UInt8 = 0
  public static let utility: UInt8 = 1
  public static let standard: UInt8 = 2
  public static let initiated: UInt8 = 3
  public static let interactive: UInt8 = 4
  public static let deadline: UInt8 = 5
  /// The scale ends at deadline. A report above it — a corrupt or
  /// future-scale value — reads as deadline rather than wrapping or
  /// faulting the submission path: enforcement never fails closed into a
  /// denial of the machine's own I/O, and never invents a class above the
  /// most urgent one the scheduler knows.
  public static let top: UInt8 = 5

  public static func clamped(_ n: UInt8) -> UInt8 { min(n, top) }
}

/// The urgency ordering of the wire I/O classes, one scale for every
/// enforcement comparison: deadline above interactive above initiated above
/// standard above utility above background. This is the same order the
/// scheduler dispatches by; enforcement must never disagree with it, or a
/// stamped class would not mean the admission the stamper decided.
public func blockClassRank(_ qos: IoQos) -> Int {
  return switch qos {
  case .deadline: 5
  case .interactive: 4
  case .initiated: 3
  case .standard: 2
  case .utility: 1
  case .background: 0
  }
}

/// The less urgent of two classes.
public func blockClassLower(_ a: IoQos, _ b: IoQos) -> IoQos {
  blockClassRank(a) <= blockClassRank(b) ? a : b
}

/// Section 20.2's foreground: the classes the bypass rule protects,
/// UserInitiated and above (ST-064). Utility is itself a bypassed class,
/// not a protected one; Standard carries neither that guarantee nor the
/// Background throttle, whatever ordinary priority ordering it receives.
public func blockClassIsForeground(_ qos: IoQos) -> Bool {
  blockClassRank(qos) >= blockClassRank(.initiated)
}

/// The classes foreground bypasses: Utility and Background. These are also
/// the classes whose admission is limited to one in-flight request per
/// hardware queue for section 20.2's UserInteractive latency target. The
/// Standard class is neither a bypassing nor a bypassed class.
public func blockClassIsLow(_ qos: IoQos) -> Bool {
  qos == .utility || qos == .background
}

/// The one bandwidth-throttled class of section 20.2. Utility is bypassed
/// for latency but is not the Background share class; collapsing the two
/// partitions would put ordinary utility throughput under a throttle the
/// specification does not name.
public func blockClassIsBandwidthShared(_ qos: IoQos) -> Bool {
  qos == .background
}

extension IoQos {
  /// The class of a thread QoS number, before any ceiling: the one-to-one
  /// scale mapping of ST-058 with the clamp of `BlockThreadClass`.
  public static func of(threadClass: UInt8) -> IoQos {
    switch BlockThreadClass.clamped(threadClass) {
    case BlockThreadClass.background: return .background
    case BlockThreadClass.utility: return .utility
    case BlockThreadClass.standard: return .standard
    case BlockThreadClass.initiated: return .initiated
    case BlockThreadClass.interactive: return .interactive
    default: return .deadline
    }
  }
}
