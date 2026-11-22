import TarwinDevice
import KCore

/// A position in one definition block's byte code, bounded by `end`.
struct AcpiCursor {
  let block: Int
  var pc: Int
  var end: Int
}

/// A parsed AML NameString: `count` four-byte segments at `at` in `block`.
struct AcpiPath {
  let block: Int
  let root: Bool
  let carets: Int
  let count: Int
  let at: Int
}

struct AcpiFrame {
  let serial: UInt32
  let block: Int
  var scope: Int32
  var locals: [AcpiValue]
  var arguments: [AcpiValue]
  /// Namespace size at entry: nodes at or past it are method-local.
  let base: Int
  let method: Bool
}

enum AcpiFlow {
  case next
  case breakLoop
  case continueLoop
  case returned(AcpiValue)
}

/// The ACPI namespace and its AML interpreter.
///
/// One value owns every loaded definition block, the namespace built from
/// them and the evaluation state. It is used under one lock: AML's own
/// threading model (Serialized methods, Mutex, Event) is satisfied by the
/// single evaluation context, so `Acquire` never waits and a `Wait` on an
/// unsignaled event fails instead of sleeping forever.
public struct AcpiInterpreter<Host: AcpiHost> {
  public var host: Host
  public let limits: AcpiLimits

  var blocks: [[UInt8]] = []
  /// Per block: integers are 32 bits wide (definition block revision < 2).
  var narrow: [Bool] = []
  var nodes: [AcpiNode] = []
  var generations: [UInt32] = []
  var children: [UInt64: Int32] = [:]
  var frames: [AcpiFrame] = []
  var nextFrame: UInt32 = 1
  var steps = 0
  var depth = 0
  /// PCI_Config regions resolve their function once, on first access.
  var regionFunctions: [Int32: AcpiPciFunction] = [:]

  public init(host: Host, limits: AcpiLimits = AcpiLimits()) {
    self.host = host
    self.limits = limits
    nodes.append(AcpiNode(name: acpiSegment("\\___"), parent: -1, object: .scope))
    generations.append(0)
    // ACPI 6.5 §5.3.1 predefined root objects.
    for name in ["_GPE", "_PR_", "_SB_", "_SI_", "_TZ_"] as [StaticString] {
      _ = try? insert(acpiSegment(name), under: 0, .scope)
    }
    _ = try? insert(acpiSegment("_GL_"), under: 0, .mutex(syncLevel: 0, held: 0))
    _ = try? insert(acpiSegment("_OSI"), under: 0, .interfaceQuery)
    _ = try? insert(acpiSegment("_REV"), under: 0, .value(.integer(2)))
    _ = try? insert(
      acpiSegment("_OS_"), under: 0, .value(.string(AcpiBytes(Array("Tessera".utf8)))))
  }

  // MARK: Namespace structure

  public var root: AcpiNodeID { AcpiNodeID(index: 0, generation: 0) }
  public var nodeCount: Int { nodes.count }

  func id(_ index: Int32) -> AcpiNodeID {
    AcpiNodeID(index: index, generation: generations[Int(index)])
  }

  func live(_ id: AcpiNodeID) -> Int32? {
    guard id.index >= 0, Int(id.index) < nodes.count,
      generations[Int(id.index)] == id.generation
    else { return nil }
    return id.index
  }

  func child(_ parent: Int32, _ name: UInt32) -> Int32? {
    guard var found = children[UInt64(UInt32(bitPattern: parent)) << 32 | UInt64(name)] else {
      return nil
    }
    // An alias names the object of its target; chains are bounded because an
    // alias can only name a node that already existed.
    while case .alias(let target) = nodes[Int(found)].object { found = target }
    return found
  }

  mutating func insert(_ name: UInt32, under parent: Int32, _ object: AcpiObject)
    throws(AcpiError) -> Int32
  {
    let key = UInt64(UInt32(bitPattern: parent)) << 32 | UInt64(name)
    guard children[key] == nil else { throw .alreadyExists }
    guard nodes.count < limits.nodes else { throw .capacity }
    let index = Int32(nodes.count)
    var node = AcpiNode(name: name, parent: parent, object: object)
    let last = nodes[Int(parent)].lastChild
    node.previousSibling = last
    if last >= 0 { nodes[Int(last)].nextSibling = index } else {
      nodes[Int(parent)].firstChild = index
    }
    nodes[Int(parent)].lastChild = index
    nodes.append(node)
    if generations.count < nodes.count { generations.append(0) }
    children[key] = index
    return index
  }

  /// Removes every node at or past `base`, newest first. A node being
  /// removed is always the last child of its parent because everything
  /// created after it is already gone.
  mutating func truncate(to base: Int) {
    while nodes.count > base {
      let index = Int32(nodes.count - 1)
      let node = nodes[Int(index)]
      children[UInt64(UInt32(bitPattern: node.parent)) << 32 | UInt64(node.name)] = nil
      regionFunctions[index] = nil
      if node.previousSibling >= 0 {
        nodes[Int(node.previousSibling)].nextSibling = -1
      } else {
        nodes[Int(node.parent)].firstChild = -1
      }
      nodes[Int(node.parent)].lastChild = node.previousSibling
      generations[Int(index)] &+= 1
      nodes.removeLast()
    }
  }

  // MARK: Byte code access

  func byte(_ c: inout AcpiCursor) throws(AcpiError) -> UInt8 {
    guard c.pc < c.end else { throw .malformed }
    let value = blocks[c.block][c.pc]
    c.pc += 1
    return value
  }

  func peek(_ c: AcpiCursor, _ ahead: Int = 0) -> UInt8? {
    c.pc + ahead < c.end ? blocks[c.block][c.pc + ahead] : nil
  }

  func little(_ c: inout AcpiCursor, _ count: Int) throws(AcpiError) -> UInt64 {
    guard c.end - c.pc >= count else { throw .malformed }
    var value: UInt64 = 0
    for i in 0..<count { value |= UInt64(blocks[c.block][c.pc + i]) << (8 * UInt64(i)) }
    c.pc += count
    return value
  }

  /// The raw PkgLength number (field lists use it as a bit count).
  func packageNumber(_ c: inout AcpiCursor) throws(AcpiError) -> Int {
    let lead = try byte(&c)
    let more = Int(lead >> 6)
    if more == 0 { return Int(lead & 0x3f) }
    var value = Int(lead & 0x0f)
    for i in 0..<more { value |= Int(try byte(&c)) << (4 + 8 * i) }
    return value
  }

  /// A PkgLength that delimits a package: returns the package's end, which
  /// must lie inside the enclosing one and not before the bytes just read.
  func packageEnd(_ c: inout AcpiCursor) throws(AcpiError) -> Int {
    let start = c.pc
    let length = try packageNumber(&c)
    let end = start + length
    guard end <= c.end, end >= c.pc else { throw .malformed }
    return end
  }

  func isNameStart(_ byte: UInt8) -> Bool {
    switch byte {
    case 0x41...0x5a, 0x5f, 0x5c, 0x5e, 0x2e, 0x2f: return true
    default: return false
    }
  }

  func parsePath(_ c: inout AcpiCursor) throws(AcpiError) -> AcpiPath {
    var root = false
    var carets = 0
    if peek(c) == 0x5c {
      root = true
      c.pc += 1
    } else {
      while peek(c) == 0x5e {
        carets += 1
        c.pc += 1
      }
    }
    var count = 1
    switch try byte(&c) {
    case 0x00: count = 0
    case 0x2e: count = 2
    case 0x2f: count = Int(try byte(&c))
    default: c.pc -= 1
    }
    let at = c.pc
    guard c.end - c.pc >= 4 * count else { throw .malformed }
    for segment in 0..<count {
      for i in 0..<4 {
        let character = blocks[c.block][at + 4 * segment + i]
        switch character {
        case 0x41...0x5a, 0x5f: break
        case 0x30...0x39: guard i > 0 else { throw .malformed }
        default: throw .malformed
        }
      }
    }
    c.pc += 4 * count
    return AcpiPath(block: c.block, root: root, carets: carets, count: count, at: at)
  }

  func segment(_ path: AcpiPath, _ index: Int) -> UInt32 {
    let at = path.at + 4 * index
    let b = blocks[path.block]
    return UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16
      | UInt32(b[at + 3]) << 24
  }

  /// ACPI 6.5 §5.3 name resolution: a lone segment searches the current
  /// scope and then each ancestor; any other form is exact.
  func resolve(_ path: AcpiPath, from scope: Int32) -> Int32? {
    var at: Int32 = path.root ? 0 : scope
    for _ in 0..<path.carets {
      guard at != 0 else { return nil }
      at = nodes[Int(at)].parent
    }
    if path.count == 0 { return at }
    if !path.root, path.carets == 0, path.count == 1 {
      let name = segment(path, 0)
      while true {
        if let found = child(at, name) { return found }
        guard at != 0 else { return nil }
        at = nodes[Int(at)].parent
      }
    }
    for i in 0..<path.count {
      guard let next = child(at, segment(path, i)) else { return nil }
      at = next
    }
    return at
  }

  /// Creates the object a declaration names. Every segment but the last
  /// must already exist; a declaration never searches upward.
  mutating func define(_ path: AcpiPath, from scope: Int32, _ object: AcpiObject)
    throws(AcpiError) -> Int32
  {
    guard path.count > 0 else { throw .malformed }
    var at: Int32 = path.root ? 0 : scope
    for _ in 0..<path.carets {
      guard at != 0 else { throw .notFound }
      at = nodes[Int(at)].parent
    }
    for i in 0..<(path.count - 1) {
      guard let next = child(at, segment(path, i)) else { throw .notFound }
      at = next
    }
    return try insert(segment(path, path.count - 1), under: at, object)
  }

  // MARK: Budgets

  mutating func tick() throws(AcpiError) {
    guard steps > 0 else { throw .budget }
    steps -= 1
  }

  mutating func enter() throws(AcpiError) {
    guard depth < limits.depth else { throw .depth }
    depth += 1
  }

  var width: Int { narrow[frames[frames.count - 1].block] ? 4 : 8 }
  var ones: UInt64 { narrow[frames[frames.count - 1].block] ? 0xffff_ffff : .max }

  // MARK: Tables

  /// Loads one DSDT or SSDT: checks the header and checksum, then executes
  /// the block's top-level terms, which builds its part of the namespace.
  /// A table is loaded whole or not at all (DV-086): on any error every node
  /// the table created is removed and the error is returned.
  public mutating func load<S: ByteSource>(_ table: S) -> AcpiError? {
    let length = table.byteCount()
    guard length >= 36, length <= UInt64(limits.tableBytes) else { return .badTable }
    var bytes = [UInt8](repeating: 0, count: Int(length))
    var sum: UInt8 = 0
    for i in 0..<Int(length) {
      bytes[i] = table.byteAt(UInt64(i))
      sum &+= bytes[i]
    }
    let signature =
      UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
    let declared =
      UInt64(bytes[4]) | UInt64(bytes[5]) << 8 | UInt64(bytes[6]) << 16 | UInt64(bytes[7]) << 24
    guard signature == acpiSegment("DSDT") || signature == acpiSegment("SSDT"),
      declared == length, sum == 0, frames.isEmpty
    else { return .badTable }
    let block = blocks.count
    let base = nodes.count
    blocks.append(bytes)
    narrow.append(bytes[8] < 2)
    steps = limits.steps
    depth = 0
    frames.append(
      AcpiFrame(
        serial: nextFrame, block: block, scope: 0,
        locals: [AcpiValue](repeating: .uninitialized, count: 8), arguments: [], base: base,
        method: false))
    nextFrame &+= 1
    var cursor = AcpiCursor(block: block, pc: 36, end: Int(length))
    var failure: AcpiError?
    do throws(AcpiError) {
      switch try executeList(&cursor) {
      case .next: break
      // Break, Continue and Return have no meaning at table level.
      default: failure = .malformed
      }
    } catch { failure = error }
    frames.removeAll(keepingCapacity: true)
    if failure != nil {
      truncate(to: base)
      blocks.removeLast()
      narrow.removeLast()
    }
    return failure
  }
}

/// Packs a four-character name as AML stores it.
func acpiSegment(_ name: StaticString) -> UInt32 {
  precondition(name.utf8CodeUnitCount == 4)
  return name.withUTF8Buffer {
    UInt32($0[0]) | UInt32($0[1]) << 8 | UInt32($0[2]) << 16 | UInt32($0[3]) << 24
  }
}
