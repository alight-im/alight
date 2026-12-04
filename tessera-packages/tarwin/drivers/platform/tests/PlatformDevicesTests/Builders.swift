import Foundation

/// A small AML assembler: each function returns the encoding of one term, so
/// a test states a definition block the way ASL would.
enum AML {
  typealias Code = [UInt8]

  /// A package: its length (which counts its own encoding) and its body.
  static func package(_ body: Code) -> Code {
    let count = body.count
    if count + 1 <= 0x3f { return [UInt8(count + 1)] + body }
    for extra in 1...3 {
      let total = count + 1 + extra
      if total < 1 << (4 + 8 * extra) {
        var lead = [UInt8(extra << 6 | total & 0xf)]
        for index in 0..<extra { lead.append(UInt8(total >> (4 + 8 * index) & 0xff)) }
        return lead + body
      }
    }
    fatalError("package too large")
  }

  static func segment(_ name: String) -> Code {
    precondition(name.utf8.count == 4)
    return Array(name.utf8)
  }

  /// `\_SB_.PCI0`, `^ABCD`, `ABCD` or `ABCD.EFGH`.
  static func path(_ text: String) -> Code {
    var out = Code()
    var rest = text[...]
    while let first = rest.first, first == "\\" || first == "^" {
      out.append(first.asciiValue!)
      rest = rest.dropFirst()
    }
    let segments = rest.split(separator: ".").map { segment(String($0)) }
    switch segments.count {
    case 0: out.append(0)
    case 1: out += segments[0]
    case 2: out += [0x2e] + segments[0] + segments[1]
    default: out += [0x2f, UInt8(segments.count)] + segments.flatMap { $0 }
    }
    return out
  }

  static func integer(_ value: UInt64) -> Code {
    func little(_ count: Int) -> Code { (0..<count).map { UInt8(value >> UInt64($0 * 8) & 0xff) } }
    switch value {
    case 0: return [0x00]
    case 1: return [0x01]
    case ...0xff: return [0x0a] + little(1)
    case ...0xffff: return [0x0b] + little(2)
    case ...0xffff_ffff: return [0x0c] + little(4)
    default: return [0x0e] + little(8)
    }
  }
  static let ones: Code = [0xff]
  static func string(_ text: String) -> Code { [0x0d] + Array(text.utf8) + [0] }
  static func buffer(_ bytes: [UInt8], size: Int? = nil) -> Code {
    [0x11] + package(integer(UInt64(size ?? bytes.count)) + bytes)
  }
  static func list(_ elements: [Code]) -> Code {
    [0x12] + package([UInt8(elements.count)] + elements.flatMap { $0 })
  }

  static func name(_ name: String, _ value: Code) -> Code { [0x08] + path(name) + value }
  static func scope(_ name: String, _ body: [Code]) -> Code {
    [0x10] + package(path(name) + body.flatMap { $0 })
  }
  static func device(_ name: String, _ body: [Code]) -> Code {
    [0x5b, 0x82] + package(path(name) + body.flatMap { $0 })
  }
  static func method(_ name: String, arguments: UInt8 = 0, _ body: [Code]) -> Code {
    [0x14] + package(path(name) + [arguments] + body.flatMap { $0 })
  }
  static func powerResource(_ name: String, systemLevel: UInt8, order: UInt16) -> Code {
    [0x5b, 0x84]
      + package(path(name) + [systemLevel, UInt8(order & 0xff), UInt8(order >> 8)])
  }
  static func region(_ name: String, space: UInt8, base: UInt64, length: UInt64) -> Code {
    [0x5b, 0x80] + path(name) + [space] + integer(base) + integer(length)
  }
  private static func bits(_ count: Int) -> Code {
    count <= 0x3f ? [UInt8(count)] : [UInt8(0x40 | count & 0xf), UInt8(count >> 4)]
  }
  /// Field units in order; a nil name is a reserved gap.
  private static func units(_ units: [(String?, Int)]) -> Code {
    units.flatMap { unit in (unit.0.map(segment) ?? [0x00]) + bits(unit.1) }
  }
  static func field(_ region: String, flags: UInt8, _ list: [(String?, Int)]) -> Code {
    [0x5b, 0x81] + package(path(region) + [flags] + units(list))
  }
  /// One element of a field list that reaches its hardware through a
  /// connection.
  enum Element {
    case unit(String, Int)
    case gap(Int)
    /// `AccessAs(type, attribute)`; with a length, `AccessAs(type,
    /// AttribBytes(length))` and its kin.
    case access(type: UInt8, attribute: UInt8, length: UInt8? = nil)
    /// `Connection` over a resource descriptor given in place.
    case connection([UInt8])
    /// `Connection` over a named buffer.
    case named(String)
  }
  static func field(_ region: String, flags: UInt8, elements: [Element]) -> Code {
    var list = Code()
    for element in elements {
      switch element {
      case .unit(let name, let count): list += segment(name) + bits(count)
      case .gap(let count): list += [0x00] + bits(count)
      case .access(let type, let attribute, let length):
        list += length.map { [0x03, type, attribute, $0] } ?? [0x01, type, attribute]
      case .connection(let descriptor): list += [0x02] + buffer(descriptor)
      case .named(let name): list += [0x02] + path(name)
      }
    }
    return [0x5b, 0x81] + package(path(region) + [flags] + list)
  }
  static func indexField(_ index: String, _ data: String, flags: UInt8, _ list: [(String?, Int)])
    -> Code
  {
    [0x5b, 0x86] + package(path(index) + path(data) + [flags] + units(list))
  }

  static func bankField(
    _ region: String, _ selector: String, _ value: UInt64, flags: UInt8, _ list: [(String?, Int)]
  ) -> Code {
    [0x5b, 0x87] + package(path(region) + path(selector) + integer(value) + [flags] + units(list))
  }
  static func dataTableRegion(_ name: String, _ signature: String, _ oem: String, _ table: String)
    -> Code
  { [0x5b, 0x88] + path(name) + string(signature) + string(oem) + string(table) }
  static func load(_ name: String, _ place: Code = nowhere) -> Code {
    [0x5b, 0x20] + path(name) + place
  }
  static func loadTable(
    _ signature: String, _ oem: String, _ table: String, root: String = "", parameter: String = "",
    data: Code = [0x00]
  ) -> Code {
    [0x5b, 0x1f] + string(signature) + string(oem) + string(table) + string(root)
      + string(parameter) + data
  }
  static func unload(_ handle: Code) -> Code { [0x5b, 0x2a] + handle }
  static func mutex(_ name: String, syncLevel: UInt8 = 0) -> Code {
    [0x5b, 0x01] + path(name) + [syncLevel]
  }
  static func event(_ name: String) -> Code { [0x5b, 0x02] + path(name) }
  static func stall(_ microseconds: UInt64) -> Code { [0x5b, 0x21] + integer(microseconds) }
  static func sleep(_ milliseconds: UInt64) -> Code { [0x5b, 0x22] + integer(milliseconds) }
  static func acquire(_ object: Code, timeout: UInt16 = 0xffff) -> Code {
    [0x5b, 0x23] + object + [UInt8(timeout & 0xff), UInt8(timeout >> 8)]
  }
  static func signal(_ object: Code) -> Code { [0x5b, 0x24] + object }
  static func wait(_ object: Code, timeout: UInt64) -> Code {
    [0x5b, 0x25] + object + integer(timeout)
  }
  static func reset(_ object: Code) -> Code { [0x5b, 0x26] + object }
  static func release(_ object: Code) -> Code { [0x5b, 0x27] + object }
  static let timer: Code = [0x5b, 0x33]
  static func fromBCD(_ value: Code, _ place: Code = nowhere) -> Code {
    [0x5b, 0x28] + value + place
  }
  static func toBCD(_ value: Code, _ place: Code = nowhere) -> Code {
    [0x5b, 0x29] + value + place
  }
  static func notify(_ object: String, _ value: UInt64) -> Code {
    [0x86] + path(object) + integer(value)
  }
  /// `Match`: relations are 0 always, 1 equal, 2 at most, 3 below, 4 at
  /// least, 5 above.
  static func match(
    _ source: Code, _ first: UInt8, _ a: Code, _ second: UInt8 = 0, _ b: Code = [0x00],
    from start: UInt64 = 0
  ) -> Code { [0x89] + source + [first] + a + [second] + b + integer(start) }

  static func local(_ index: UInt8) -> Code { [0x60 + index] }
  static func argument(_ index: UInt8) -> Code { [0x68 + index] }
  static let nowhere: Code = [0x00]

  static func store(_ value: Code, _ place: Code) -> Code { [0x70] + value + place }
  static func binary(_ opcode: UInt8, _ a: Code, _ b: Code, _ place: Code = nowhere) -> Code {
    [opcode] + a + b + place
  }
  static func add(_ a: Code, _ b: Code, _ place: Code = nowhere) -> Code {
    binary(0x72, a, b, place)
  }
  static func subtract(_ a: Code, _ b: Code, _ place: Code = nowhere) -> Code {
    binary(0x74, a, b, place)
  }
  static func multiply(_ a: Code, _ b: Code, _ place: Code = nowhere) -> Code {
    binary(0x77, a, b, place)
  }
  static func divide(_ a: Code, _ b: Code, remainder: Code = nowhere, quotient: Code = nowhere)
    -> Code
  { [0x78] + a + b + remainder + quotient }
  static func equal(_ a: Code, _ b: Code) -> Code { [0x93] + a + b }
  static func less(_ a: Code, _ b: Code) -> Code { [0x95] + a + b }
  static func greater(_ a: Code, _ b: Code) -> Code { [0x94] + a + b }
  static func not(_ a: Code) -> Code { [0x92] + a }
  static func increment(_ place: Code) -> Code { [0x75] + place }
  static func index(_ source: Code, _ at: Code, _ place: Code = nowhere) -> Code {
    [0x88] + source + at + place
  }
  static func dereference(_ value: Code) -> Code { [0x83] + value }
  static func sizeOf(_ place: Code) -> Code { [0x87] + place }
  static func concatenate(_ a: Code, _ b: Code, _ place: Code = nowhere) -> Code {
    [0x73] + a + b + place
  }
  static func createDWordField(_ source: Code, byte: UInt64, _ name: String) -> Code {
    [0x8a] + source + integer(byte) + path(name)
  }
  static func createField(_ source: Code, bit: UInt64, bits: UInt64, _ name: String) -> Code {
    [0x5b, 0x13] + source + integer(bit) + integer(bits) + path(name)
  }

  static func `if`(_ condition: Code, _ body: [Code], else otherwise: [Code]? = nil) -> Code {
    var out = [0xa0] + package(condition + body.flatMap { $0 })
    if let otherwise { out += [0xa1] + package(otherwise.flatMap { $0 }) }
    return out
  }
  static func `while`(_ condition: Code, _ body: [Code]) -> Code {
    [0xa2] + package(condition + body.flatMap { $0 })
  }
  static func `return`(_ value: Code) -> Code { [0xa4] + value }
  static let `break`: Code = [0xa5]
  static let `continue`: Code = [0x9f]
  static func call(_ name: String, _ arguments: [Code] = []) -> Code {
    path(name) + arguments.flatMap { $0 }
  }

  /// A whole definition block with a correct header and checksum. Revision 1
  /// makes integers 32 bits wide; 2 and later, 64.
  static func table(_ body: [Code], revision: UInt8 = 2, signature: String = "DSDT") -> [UInt8] {
    let code = body.flatMap { $0 }
    let length = UInt32(36 + code.count)
    var table = Array(signature.utf8)
    table += (0..<4).map { UInt8(length >> UInt32($0 * 8) & 0xff) }
    table += [revision, 0]
    table += Array("TARWIN".utf8) + Array("PLATFORM".utf8) + [1, 0, 0, 0]
    table += Array("TEST".utf8) + [1, 0, 0, 0]
    table += code
    table[9] = 0 &- table.reduce(0, &+)
    return table
  }

  /// The compressed form of a seven-character EISA identifier.
  static func eisa(_ text: String) -> Code {
    let characters = Array(text.utf8)
    var packed: UInt32 = 0
    for index in 0..<3 { packed = packed << 5 | UInt32(characters[index] - 0x40) }
    let number = UInt32(String(decoding: characters[3...], as: UTF8.self), radix: 16)!
    return integer(UInt64((packed << 16 | number).byteSwapped))
  }
}

/// A device tree to flatten.
struct TreeNode {
  var name: String
  var properties: [(String, [UInt8])] = []
  var children: [TreeNode] = []

  static func cells(_ values: [UInt32]) -> [UInt8] {
    values.flatMap { [UInt8($0 >> 24), UInt8($0 >> 16 & 0xff), UInt8($0 >> 8 & 0xff), UInt8($0 & 0xff)] }
  }
  static func strings(_ values: [String]) -> [UInt8] { values.flatMap { Array($0.utf8) + [0] } }

  func flattened() -> [UInt8] {
    var strings = [UInt8]()
    var offsets: [String: UInt32] = [:]
    var structure = [UInt8]()
    func pad() { while structure.count % 4 != 0 { structure.append(0) } }
    func emit(_ node: TreeNode) {
      structure += TreeNode.cells([1]) + Array(node.name.utf8) + [0]
      pad()
      for (name, value) in node.properties {
        if offsets[name] == nil {
          offsets[name] = UInt32(strings.count)
          strings += Array(name.utf8) + [0]
        }
        structure += TreeNode.cells([3, UInt32(value.count), offsets[name]!]) + value
        pad()
      }
      for child in node.children { emit(child) }
      structure += TreeNode.cells([2])
    }
    emit(self)
    structure += TreeNode.cells([9])
    let structOffset: UInt32 = 40 + 16
    let stringOffset = structOffset + UInt32(structure.count)
    let total = stringOffset + UInt32(strings.count)
    return TreeNode.cells([
      0xd00d_feed, total, structOffset, stringOffset, 40, 17, 16, 0, UInt32(strings.count),
      UInt32(structure.count),
    ]) + [UInt8](repeating: 0, count: 16) + structure + strings
  }
}

/// A deterministic generator, so a failing hostile input can be replayed.
struct Generator: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ z >> 30) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ z >> 27) &* 0x94d0_49bb_1331_11eb
    return z ^ z >> 31
  }
}
