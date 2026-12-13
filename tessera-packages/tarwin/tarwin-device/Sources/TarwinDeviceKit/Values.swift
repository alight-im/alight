// DeviceKit manager model values (DeviceKit.md section 5). Pure value types:
// the manager core never allocates unboundedly from input it does not own,
// and every bound here is a fixed small constant of the specification.

/// Typed registry property values (DeviceKit.md section 5.2). These are the
/// only shapes a RIDL property value may carry.
public enum PropertyValue: Equatable, Sendable {
  case bool(Bool)
  case i64(Int64)
  case u64(UInt64)
  case f64(Double)
  case string(String)
  case bytes([UInt8])
  indirect case array([PropertyValue])
  indirect case dictionary([String: PropertyValue])

  /// Numeric view used by range and mask matching. Only the numeric scalar
  /// kinds convert; a bool, string, bytes or compound value never does. A
  /// nonnegative floating-point value converts by truncation when it is
  /// below 2^64; negative, non-finite and larger values have no numeric view.
  public var numeric: UInt64? {
    switch self {
    case .i64(let v): return v >= 0 ? UInt64(v) : nil
    case .u64(let v): return v
    case .f64(let v): return v >= 0 && v < 0x1p64 ? UInt64(v) : nil
    default: return nil
    }
  }
}

/// The 128-bit stable node identity (section 5.1), derived by the manager
/// from the canonical bus path or parent identity, the bus-local address,
/// the serial number where present and the system's device salt. Drivers
/// supply position/serial evidence but never choose the identity.
public struct StableNodeID: Equatable, Hashable, Sendable {
  public let high: UInt64
  public let low: UInt64
  public init(high: UInt64, low: UInt64) {
    self.high = high
    self.low = low
  }
  public var isZero: Bool { high == 0 && low == 0 }
}

/// Node lifecycle states (section 5.1). The complete transition table is
/// section 8.3 and is exhaustive (DV-003).
public enum NodeState: String, Equatable, Sendable {
  case discovered = "Discovered"
  case matching = "Matching"
  case starting = "Starting"
  case running = "Running"
  case suspended = "Suspended"
  case restarting = "Restarting"
  case failed = "Failed"
  case removed = "Removed"
}

/// Device power states published in the registry (DeviceKit.md section
/// 16.1). These are the bus-independent states a driver maps onto PCI D0 to
/// D3cold, USB suspend, ACPI or power-domain states; the private PCI numbering
/// used by `DeviceSlot.setPowerState` (DV-002) is not the registry model.
public enum NodePowerState: UInt8, Equatable, Sendable {
  /// Fully operational.
  case on = 0
  /// Operational with reduced power; resumes in under 1 ms.
  case idle = 1
  /// Context retained by the device; resumes in under 10 ms.
  case standby = 2
  /// Context lost; requires re-initialization.
  case off = 3
}

/// The bound driver record published in the registry (sections 5.1, 18.3):
/// which process, which package version and digest, and which Driver API
/// version the driver targets.
public struct DriverBinding: Equatable, Sendable {
  public let process: UInt64
  public let packageDigest: UInt64
  public let version: String
  public let driverAPI: DriverAPIVersion
  public init(process: UInt64, packageDigest: UInt64, version: String, driverAPI: DriverAPIVersion) {
    self.process = process
    self.packageDigest = packageDigest
    self.version = version
    self.driverAPI = driverAPI
  }
}

/// A Driver API version `YY.M` (section 19.1). The first version is 26.11;
/// earlier months are not versions at all, and versions compare by recency
/// (section 6.2 rule 4). `year` is the two-digit YY component, so values
/// outside 26...99 cannot be the manifest's exact version form.
public struct DriverAPIVersion: Equatable, Comparable, Sendable {
  public let year: UInt16
  public let month: UInt16
  public init?(year: UInt16, month: UInt16) {
    guard (26...99).contains(year), (1...12).contains(month),
      year != 26 || month >= 11
    else { return nil }
    self.year = year
    self.month = month
  }
  /// Parse the manifest form `YY.M` exactly: two year digits, one or two
  /// month digits with no leading zero, and no whitespace or padding.
  public init?(text: String) {
    guard let dot = text.firstIndex(of: "."), dot == text.lastIndex(of: ".") else { return nil }
    let y = text[text.startIndex..<dot]
    let m = text[text.index(after: dot)..<text.endIndex]
    guard y.count == 2, (1...2).contains(m.count), y.allSatisfy(\.isNumber),
      m.allSatisfy(\.isNumber), m.first != "0",
      let yy = UInt16(y), let mm = UInt16(m)
    else { return nil }
    self.init(year: yy, month: mm)
  }
  public static func < (a: DriverAPIVersion, b: DriverAPIVersion) -> Bool {
    a.year != b.year ? a.year < b.year : a.month < b.month
  }
  /// The twelve-version window ending at a train's own month (section 19.2).
  public func withinWindow(endingAt end: DriverAPIVersion) -> Bool {
    let mine = Int(year) * 12 + Int(month)
    let last = Int(end.year) * 12 + Int(end.month)
    return mine > last - 12 && mine <= last
  }
}

/// The public node snapshot queries and watchers receive (section 5.4). No
/// internal mutable state is ever handed out.
public struct NodeInfo: Equatable, Sendable {
  // Snapshots handed out by the registry. The setters are module-internal:
  // consumers receive an immutable-by-convention copy, and mutating their own
  // copy would change nothing in the registry.
  public internal(set) var id: UInt64
  public internal(set) var stableID: StableNodeID
  public internal(set) var name: String
  public internal(set) var provider: UInt64
  public internal(set) var families: [String]
  public internal(set) var properties: [String: PropertyValue]
  public internal(set) var state: NodeState
  public internal(set) var powerState: NodePowerState
  public internal(set) var driver: DriverBinding?

  public init(
    id: UInt64, stableID: StableNodeID, name: String, provider: UInt64, families: [String],
    properties: [String: PropertyValue], state: NodeState, powerState: NodePowerState,
    driver: DriverBinding?
  ) {
    self.id = id
    self.stableID = stableID
    self.name = name
    self.provider = provider
    self.families = families
    self.properties = properties
    self.state = state
    self.powerState = powerState
    self.driver = driver
  }
}
