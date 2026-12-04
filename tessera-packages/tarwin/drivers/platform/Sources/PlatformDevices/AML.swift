// The ACPI namespace: AML definition blocks (ACPI 6.4 section 20) loaded into
// a tree of named objects, and the interpreter that evaluates them.
//
// AML is firmware input and is not trusted. Every length is checked against
// its enclosing block, evaluation runs under a step budget, a call-depth
// bound and object-size bounds, and hardware is reached only through the
// host, which may refuse any access (decision PD-013).

/// The opaque value of an AML `DdbHandle`. Only the namespace that issued
/// one can construct it; copying and comparing it is all firmware can do.
public struct AMLDefinitionBlockHandle: Equatable, Sendable {
  let slot: Int
  let generation: UInt64
}

/// A value an AML object holds or an evaluation returns.
public indirect enum AMLValue: Equatable, Sendable {
  case uninitialized
  case integer(UInt64)
  case string([UInt8])
  case buffer([UInt8])
  case package([AMLValue])
  case reference(AMLTarget)
  /// The `DdbHandle` of a definition block firmware loaded with `Load`.
  case definitionBlock(AMLDefinitionBlockHandle)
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
  /// An opcode this interpreter does not carry out.
  case unsupported(opcode: UInt16)
  /// The step budget, call depth or an object-size bound was exceeded.
  case limit
  /// An operand has a type the operator cannot use.
  case type
  case divideByZero
  /// An integer does not fit the numeric encoding an operator produces, or
  /// is not valid in the encoding it consumes.
  case numericOverflow
  /// The host refused a read or write of an operation region.
  case regionRefused(String)
  /// The host could not perform a wait firmware asked for.
  case waitRefused
  /// Firmware violated a mutex lifecycle rule, such as releasing a mutex
  /// it does not hold.
  case mutex
  /// `Wait` on an unsignaled event with no finite timeout: the single
  /// evaluation context can never be woken by another AML thread.
  case wouldBlock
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
  /// The levels of `count` pins (at most 64) of a `GeneralPurposeIo`
  /// field, the first being pin `first` of the connection's pin list; bit 0
  /// of the answer is that pin. Nil refuses.
  func readPins(region: String, connection: [UInt8], first: Int, count: Int) -> UInt64?
  /// Drives the same pins to the low bits of `value`.
  func writePins(region: String, connection: [UInt8], first: Int, count: Int, value: UInt64)
    -> Bool
  /// Carries out one transaction of a field whose region speaks the buffer
  /// protocol (SMBus, IPMI, GenericSerialBus, ...). `buffer` is the
  /// two-way buffer of ACPI 6.4 section 5.5.2.4.6.2: status, length, data.
  /// On a write it holds what firmware stored; what it holds afterwards is
  /// what firmware reads back. False refuses.
  func transact(_ transaction: AMLTransaction, buffer: inout [UInt8]) -> Bool
  /// Waits `microseconds` for firmware's `Stall` or `Sleep`. False refuses:
  /// the interpreter must not continue as if time had passed when it has not.
  func wait(microseconds: UInt64) -> Bool
  /// Monotonic time in 100 ns units for AML's `Timer`. Nil refuses: an
  /// evaluation that reads time must never be given a substitute clock.
  func timer() -> UInt64?
}

extension AMLHost {
  public func table(signature: [UInt8], oemID: [UInt8], oemTableID: [UInt8]) -> [UInt8]? { nil }
  public func readPins(region: String, connection: [UInt8], first: Int, count: Int) -> UInt64? {
    nil
  }
  public func writePins(
    region: String, connection: [UInt8], first: Int, count: Int, value: UInt64
  ) -> Bool { false }
  public func transact(_ transaction: AMLTransaction, buffer: inout [UInt8]) -> Bool { false }
  public func wait(microseconds: UInt64) -> Bool { false }
  public func timer() -> UInt64? { nil }
}

/// Operation-region address spaces whose fields are not plain storage.
public enum AMLSpace {
  public static let smBus: UInt8 = 4
  public static let ipmi: UInt8 = 7
  public static let generalPurposeIO: UInt8 = 8
  public static let genericSerialBus: UInt8 = 9
  public static let platformRuntime: UInt8 = 0x0b
  public static let fixedHardware: UInt8 = 0x7f

  /// The size of the two-way buffer a field of `space` exchanges (header
  /// included), or nil when the space is not a buffer-protocol space or
  /// the access attribute is not one of its protocols. Sizes are ACPICA's.
  public static func transactionBytes(space: UInt8, attribute: UInt8, accessLength: UInt8) -> Int?
  {
    switch space {
    case smBus: return 34
    case ipmi: return 66
    case platformRuntime: return 26
    case fixedHardware: return 256
    case genericSerialBus:
      switch attribute {
      case 0x02: return 2
      case 0x04, 0x06: return 3
      case 0x08, 0x0c: return 4
      case 0x0a, 0x0d: return 34
      case 0x0b, 0x0e, 0x0f: return 2 + Int(accessLength)
      default: return nil
      }
    default: return nil
    }
  }
}

/// One access to a field of a buffer-protocol region.
public struct AMLTransaction: Equatable, Sendable {
  public let space: UInt8
  /// The operation region's namespace path.
  public let region: String
  /// The resource descriptor of the field's `Connection` (an
  /// `I2cSerialBus` descriptor for a GenericSerialBus field; see
  /// `acpiConnection`); empty when the field has none.
  public let connection: [UInt8]
  /// The region's base plus the field's byte offset: the command value.
  public let command: UInt64
  /// The access attribute (`AttribByte` 0x06, `AttribBytes` 0x0b, ...).
  public let attribute: UInt8
  /// The length an `AttribBytes`-style attribute carries.
  public let accessLength: UInt8
  public let isWrite: Bool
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
  /// The resource descriptor of a field's `Connection`.
  public static let connectionBytes = 4096
  /// Most time one load or evaluation may spend in `Stall` and `Sleep`.
  /// Firmware controls those operands, so time needs a budget just as the
  /// term count does; the host still performs every accepted wait for real.
  public static let waitMicroseconds: UInt64 = 5_000_000
}

struct AMLField {
  enum Backing {
    case region(String)
    case index(index: String, data: String)
    /// A region whose contents depend on `selector`, which is set to
    /// `value` before each access.
    case bank(region: String, selector: String, value: UInt64)
  }
  /// The resource descriptor a `Connection` gave the field.
  enum Connection {
    case descriptor([UInt8])
    /// A named buffer, read when the field is accessed.
    case named(String)
  }
  var backing: Backing
  var connection: Connection? = nil
  /// The access attribute and length of `AccessAs`.
  var attribute: UInt8 = 0
  var accessLength: UInt8 = 0
  /// The field's bit offset from its connection: a pin index.
  var pin: UInt64 = 0
  var bit: UInt64
  var bits: Int
  var access: Int
  var update: UInt8
}

enum AMLObject {
  case value(AMLValue)
  case method(table: Int, start: Int, end: Int, arguments: Int)
  case interfaceQuery
  case scope, device, processor, powerResource, thermalZone
  case mutex(syncLevel: UInt8, held: UInt32)
  case event(pending: UInt32)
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
