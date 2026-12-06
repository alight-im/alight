/// ACPI namespace values, objects and the platform boundary of the AML
/// interpreter (Tarwin §19.1 "ACPI namespace", §19.2 `firmwareCall`).
///
/// AML is firmware-supplied input. Nothing here traps on a malformed table:
/// every decode is bounds-checked and reports an `AcpiError`, and every
/// evaluation is bounded by `AcpiLimits`.

/// Mutable byte storage shared by reference, as AML requires: a Buffer or
/// String passed to a method, returned from one or indexed is the same object
/// everywhere it is visible. A String holds its characters without the
/// terminating NUL.
import TarwinDevice

public final class AcpiBytes {
  public var bytes: [UInt8]
  public init(_ bytes: [UInt8]) { self.bytes = bytes }
}

/// A Package, shared by reference for the same reason as `AcpiBytes`.
public final class AcpiPackage {
  public var elements: [AcpiValue]
  public init(_ elements: [AcpiValue]) { self.elements = elements }
}

/// A namespace node name. `generation` distinguishes a node from a later node
/// that reuses the index of a method-local object destroyed at method exit.
public struct AcpiNodeID: Equatable, Hashable, Sendable {
  public let index: Int32
  public let generation: UInt32

  /// Construct the identity of one namespace node generation. Only the
  /// interpreter normally mints these; the initializer is public so exact
  /// inventory rows can cross the module boundary in tests and front ends.
  public init(index: Int32, generation: UInt32) {
    self.index = index
    self.generation = generation
  }
}

public enum AcpiReference {
  /// A named object: `RefOf(Name)`, a name in a Package, a Device passed as
  /// an argument.
  case node(AcpiNodeID)
  /// `RefOf(LocalX)` / `RefOf(ArgX)`; `frame` is the serial of the method
  /// activation that owns the slot and dies with it.
  case local(frame: UInt32, index: UInt8)
  case argument(frame: UInt32, index: UInt8)
  /// `Index` into a Package.
  case element(AcpiPackage, Int)
  /// `Index` into a Buffer or String: one byte.
  case byte(AcpiBytes, Int)
  /// A name in a Package that did not resolve when the Package was built
  /// (a forward reference). `path` is the AML NameString and `scope` the
  /// scope it is relative to; it resolves when dereferenced.
  case unresolved(path: AcpiBytes, scope: AcpiNodeID)
}

public indirect enum AcpiValue {
  case uninitialized
  case integer(UInt64)
  case string(AcpiBytes)
  case buffer(AcpiBytes)
  case package(AcpiPackage)
  case reference(AcpiReference)
}

public enum AcpiError: Equatable, Sendable, Error {
  /// Header, length or checksum of a definition block is wrong.
  case badTable
  /// The byte code violates the AML grammar or runs past its package.
  case malformed
  /// A recognized construct this interpreter refuses rather than
  /// approximates (`Load`, `DataTableRegion`, buffer-protocol regions).
  case unsupported
  case notFound
  case alreadyExists
  /// An operand has a type the operator cannot take or convert.
  case type
  /// An index, length or bit range is outside its object.
  case range
  case divideByZero
  /// The evaluation exceeded its step budget (`AcpiLimits.steps`).
  case budget
  /// Method and expression nesting exceeded `AcpiLimits.depth`.
  case depth
  /// The namespace or one object would exceed its configured size.
  case capacity
  /// The platform refused or failed an operation-region access, or the
  /// access lies outside the region.
  case region
  case mutex
  /// `Wait` on an event that is not signaled: the single evaluation
  /// context can never be woken by another AML thread.
  case wouldBlock
  /// The firmware executed `Fatal`.
  case fatal
}

/// Bounds on untrusted firmware byte code (decision DV-086).
public struct AcpiLimits: Equatable, Sendable {
  /// Namespace nodes over all loaded tables, including method-local ones.
  public var nodes: Int
  /// Bytes of one Buffer or String, and elements of one Package.
  public var objectSize: Int
  /// Bytes of one definition block.
  public var tableBytes: Int
  /// Opcodes one top-level evaluation (or one table load) may execute.
  public var steps: Int
  /// Combined method-call and expression nesting.
  public var depth: Int

  public init(
    nodes: Int = 65536, objectSize: Int = 1 << 20, tableBytes: Int = 16 << 20,
    steps: Int = 1 << 22, depth: Int = 192
  ) {
    self.nodes = nodes
    self.objectSize = objectSize
    self.tableBytes = tableBytes
    self.steps = steps
    self.depth = depth
  }
}

/// Operation-region address spaces with a scalar access protocol. SMBus,
/// IPMI and GenericSerialBus exchange protocol buffers instead and are
/// refused (`AcpiError.unsupported`).
public enum AcpiRegionSpace {
  public static let systemMemory: UInt8 = 0
  public static let systemIO: UInt8 = 1
  public static let pciConfig: UInt8 = 2
  public static let embeddedControl: UInt8 = 3
  public static let smbus: UInt8 = 4
  public static let cmos: UInt8 = 5
  public static let pciBarTarget: UInt8 = 6
  public static let ipmi: UInt8 = 7
  public static let generalPurposeIO: UInt8 = 8
  public static let genericSerialBus: UInt8 = 9
  public static let platformCommunications: UInt8 = 10
}

public struct AcpiPciFunction: Equatable, Hashable, Sendable {
  public let segment: UInt16
  public let bus: UInt8, device: UInt8, function: UInt8
  public init(segment: UInt16, bus: UInt8, device: UInt8, function: UInt8) {
    self.segment = segment
    self.bus = bus
    self.device = device
    self.function = function
  }
}

/// One access-width read or write of an operation region. `address` is the
/// physical address (SystemMemory), port (SystemIO), configuration-space
/// offset (PCI_Config, with `pci` naming the function) or the space's own
/// offset. `width` is 1, 2, 4 or 8 bytes.
public struct AcpiRegionAccess: Equatable, Sendable {
  public let space: UInt8
  public let address: UInt64
  public let width: UInt8
  public let pci: AcpiPciFunction?
  public let region: AcpiNodeID
}

/// What the interpreter needs from the kernel composition. The interpreter
/// calls these with its own state consistent, so an implementation may fail
/// any of them; none may re-enter the interpreter.
public protocol AcpiHost {
  /// nil refuses the access: the composition must admit only firmware-owned
  /// ranges (see `AcpiMemoryFence`) and never ordinary RAM.
  mutating func regionRead(_ access: AcpiRegionAccess) -> UInt64?
  mutating func regionWrite(_ access: AcpiRegionAccess, _ value: UInt64) -> Bool
  /// Busy-wait; AML uses it for at most 100 µs by specification.
  mutating func stall(microseconds: UInt64)
  mutating func sleep(milliseconds: UInt64)
  /// Monotonic time in 100 ns units.
  mutating func timer() -> UInt64
  mutating func notify(_ node: AcpiNodeID, _ value: UInt64)
  /// `_OSI`: whether the kernel claims the named interface or feature.
  mutating func supportsInterface(_ name: [UInt8]) -> Bool
  /// The firmware-shared Global Lock around `Lock` fields. false fails the
  /// field access.
  mutating func globalLock(acquire: Bool) -> Bool
  /// The firmware executed `Fatal`. true aborts the evaluation; false
  /// lets it continue, as ACPICA-based systems do after logging it.
  mutating func fatal(type: UInt8, code: UInt32, argument: UInt64) -> Bool
}

/// The set of physical ranges AML may touch through SystemMemory regions:
/// the boot memory map's firmware-reserved, ACPI NVS and device ranges.
/// Lookup is a binary search over disjoint sorted ranges.
public struct AcpiMemoryFence: Equatable, Sendable {
  private let bases: [UInt64]
  private let ends: [UInt64]

  /// nil when a range is empty, wraps, or overlaps another.
  public init?(_ ranges: [(base: UInt64, length: UInt64)]) {
    let sorted = ranges.sorted { $0.base < $1.base }
    var bases: [UInt64] = [], ends: [UInt64] = []
    bases.reserveCapacity(sorted.count)
    ends.reserveCapacity(sorted.count)
    for range in sorted {
      let (end, overflow) = range.base.addingReportingOverflow(range.length)
      guard range.length != 0, !overflow else { return nil }
      if let last = ends.last {
        guard range.base >= last else { return nil }
        // Adjacent ranges merge so an access may span their boundary.
        if range.base == last {
          ends[ends.count - 1] = end
          continue
        }
      }
      bases.append(range.base)
      ends.append(end)
    }
    self.bases = bases
    self.ends = ends
  }

  public func permits(address: UInt64, width: UInt64) -> Bool {
    let (end, overflow) = address.addingReportingOverflow(width)
    guard width != 0, !overflow else { return false }
    var low = 0, high = bases.count
    while low < high {
      let middle = (low + high) / 2
      if bases[middle] <= address { low = middle + 1 } else { high = middle }
    }
    guard low > 0 else { return false }
    return end <= ends[low - 1]
  }
}

// MARK: - Namespace objects

struct AcpiMethod {
  let block: Int, start: Int, end: Int
  let arguments: UInt8
  let serialized: Bool
  let syncLevel: UInt8
}

struct AcpiRegion {
  let space: UInt8
  let base: UInt64, length: UInt64
}

enum AcpiFieldKind {
  case region(Int32)
  case index(index: Int32, data: Int32)
  case bank(region: Int32, bank: Int32, value: UInt64)
}

struct AcpiField {
  let kind: AcpiFieldKind
  let bit: UInt64
  let bits: UInt64
  /// Access width in bytes.
  let access: UInt8
  let lock: Bool
  /// 0 Preserve, 1 WriteAsOnes, 2 WriteAsZeros.
  let update: UInt8
}

enum AcpiObject {
  case scope
  case device
  case thermalZone
  case processor(id: UInt8, block: UInt32, length: UInt8)
  case powerResource(level: UInt8, order: UInt16)
  case value(AcpiValue)
  case method(AcpiMethod)
  /// `\_OSI`.
  case interfaceQuery
  case region(AcpiRegion)
  case field(AcpiField)
  /// `wide`: made by CreateField, read as a Buffer whatever its size.
  case bufferField(AcpiBytes, bit: Int, bits: Int, wide: Bool)
  case mutex(syncLevel: UInt8, held: UInt32)
  case event(pending: UInt32)
  case alias(Int32)
}

struct AcpiNode {
  let name: UInt32
  let parent: Int32
  var object: AcpiObject
  var firstChild: Int32 = -1
  var lastChild: Int32 = -1
  var nextSibling: Int32 = -1
  var previousSibling: Int32 = -1
}

/// What a namespace node is, for the enumeration and inspection interfaces.
public enum AcpiNodeKind: Equatable, Sendable {
  case scope, device, thermalZone, processor, powerResource
  case integer, string, buffer, package, uninitialized, reference
  case method(arguments: UInt8)
  case region, field, bufferField, mutex, event
}
