// The ACPI namespace: AML definition blocks (ACPI 6.4 section 20) loaded into
// a tree of named objects, and the interpreter that evaluates them.
//
// AML is firmware input and is not trusted. Every length is checked against
// its enclosing block, evaluation runs under a step budget, a call-depth
// bound and object-size bounds, and hardware is reached only through the
// host, which may refuse any access (decision PD-013).

/// A value an AML object holds or an evaluation returns.
public indirect enum AMLValue: Equatable, Sendable {
  case uninitialized
  case integer(UInt64)
  case string([UInt8])
  case buffer([UInt8])
  case package([AMLValue])
  case reference(AMLTarget)
}

/// Something a value can be read from or stored to.
public indirect enum AMLTarget: Equatable, Sendable {
  case none
  case debug
  case local(Int)
  case argument(Int)
  /// A named object by its absolute namespace path.
  case name(String)
  case index(AMLTarget, Int)
}

public enum AMLError: Error, Equatable, Sendable {
  /// The byte stream breaks the AML grammar at this table offset.
  case malformed(at: Int)
  /// A name that is not in the namespace.
  case undefined(String)
  /// An opcode this interpreter does not carry out (`Unload`, a field
  /// behind a GPIO or serial-bus connection).
  case unsupported(opcode: UInt16)
  /// The step budget, call depth or an object-size bound was exceeded.
  case limit
  /// An operand has a type the operator cannot use.
  case type
  case divideByZero
  /// The host refused a read or write of an operation region.
  case regionRefused(String)
  /// The table is not a definition block or its checksum is wrong.
  case notADefinitionBlock
  /// The firmware executed `Fatal`.
  case fatal
}

public enum AMLObjectKind: Equatable, Sendable {
  case value, method, scope, device, processor, powerResource, thermalZone, mutex, event, region,
    field, bufferField
}

/// What the interpreter needs from the machine. A host that owns no hardware
/// refuses everything, and evaluation of whatever needed it fails.
public protocol AMLHost {
  /// Reads `bytes` (1, 2, 4 or 8) at `address` in address space `space`
  /// (0 system memory, 1 system I/O, 2 PCI configuration, ...) on behalf of
  /// the operation region at namespace path `region`.
  func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64?
  func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64) -> Bool
  /// The answer to `_OSI(name)`.
  func supportsInterface(_ name: [UInt8]) -> Bool
  /// The firmware table (whole, header included) with this signature, OEM
  /// ID and OEM table ID, for `DataTableRegion` and `LoadTable`. An empty
  /// OEM ID or OEM table ID matches any. Nil when there is none.
  func table(signature: [UInt8], oemID: [UInt8], oemTableID: [UInt8]) -> [UInt8]?
}

extension AMLHost {
  public func table(signature: [UInt8], oemID: [UInt8], oemTableID: [UInt8]) -> [UInt8]? { nil }
}

/// `Notify(object, value)` as firmware issued it.
public struct AMLNotification: Equatable, Sendable {
  /// The device, processor or thermal zone notified.
  public let path: String
  public let value: UInt64
  public init(path: String, value: UInt64) {
    self.path = path
    self.value = value
  }
}

/// The host of a pure namespace walk: no hardware, no claimed interfaces.
public struct AMLIsolatedHost: AMLHost {
  public init() {}
  public func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? { nil }
  public func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64)
    -> Bool
  { false }
  public func supportsInterface(_ name: [UInt8]) -> Bool { false }
}

public enum AMLLimits {
  /// Terms one `load` or `evaluate` may execute.
  public static let steps = 4_000_000
  public static let callDepth = 32
  public static let objectBytes = 1 << 20
  public static let packageElements = 1 << 14
  public static let objects = 1 << 17
  public static let tables = 64
  /// Nested terms and reference hops in flight at once, across calls.
  public static let nesting = 160
  public static let packageDepth = 16
  /// Notifications held until they are taken; past this the namespace says
  /// only that some were lost.
  public static let notifications = 256
}

struct AMLField {
  enum Backing {
    case region(String)
    case index(index: String, data: String)
    /// A region whose contents depend on `selector`, which is set to
    /// `value` before each access.
    case bank(region: String, selector: String, value: UInt64)
  }
  var backing: Backing
  var bit: UInt64
  var bits: Int
  var access: Int
  var update: UInt8
}

enum AMLObject {
  case value(AMLValue)
  case method(table: Int, start: Int, end: Int, arguments: Int)
  case interfaceQuery
  case scope, device, processor, powerResource, thermalZone, mutex, event
  case region(space: UInt8, base: UInt64, length: UInt64)
  /// A region over the bytes of a firmware table (`dataTables[index]`).
  case dataRegion(Int)
  case field(AMLField)
  case bufferField(source: AMLTarget, frame: Int, bit: UInt64, bits: Int)
  case alias(String)
}

struct AMLName {
  var rooted = false
  var ups = 0
  var segments: [String] = []
}

func amlJoin(_ scope: String, _ segment: String) -> String {
  scope == "\\" ? "\\" + segment : scope + "." + segment
}

func amlParent(_ path: String) -> String? {
  guard path != "\\" else { return nil }
  guard let dot = path.lastIndex(of: ".") else { return "\\" }
  return String(path[..<dot])
}

/// Little-endian bytes of an integer.
func amlBytes(_ value: UInt64, count: Int) -> [UInt8] {
  (0..<count).map { $0 < 8 ? UInt8(truncatingIfNeeded: value >> UInt64($0 * 8)) : 0 }
}

func amlInteger(_ bytes: some Sequence<UInt8>) -> UInt64 {
  var value: UInt64 = 0
  for (index, byte) in bytes.enumerated() where index < 8 { value |= UInt64(byte) << UInt64(index * 8) }
  return value
}

/// `count` bits of `bytes` starting at bit `bit`, as little-endian bytes.
func amlExtract(_ bytes: [UInt8], bit: UInt64, count: Int) -> [UInt8] {
  var out = [UInt8](repeating: 0, count: (count + 7) / 8)
  for k in 0..<count {
    let from = Int(bit) + k
    if bytes[from / 8] >> UInt8(from % 8) & 1 != 0 { out[k / 8] |= 1 << UInt8(k % 8) }
  }
  return out
}

func amlInsert(_ value: [UInt8], into bytes: inout [UInt8], bit: UInt64, count: Int) {
  for k in 0..<count {
    let to = Int(bit) + k
    let set = k / 8 < value.count && value[k / 8] >> UInt8(k % 8) & 1 != 0
    if set { bytes[to / 8] |= 1 << UInt8(to % 8) } else { bytes[to / 8] &= ~(1 << UInt8(to % 8)) }
  }
}
