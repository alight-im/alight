/// An AML encoder written from ACPI 6.5 chapter 20, used to build the
/// definition blocks the harness gives the interpreter. It shares nothing
/// with the package under test.
enum Aml {
  /// A PkgLength that counts itself, followed by `body`.
  static func package(_ body: [UInt8]) -> [UInt8] {
    var width = 1
    while true {
      let total = body.count + width
      if width == 1, total <= 0x3f { return [UInt8(total)] + body }
      if width > 1, total < 1 << (4 + 8 * (width - 1)) {
        var out = [UInt8(width - 1) << 6 | UInt8(total & 0xf)]
        for i in 0..<(width - 1) { out.append(UInt8(truncatingIfNeeded: total >> (4 + 8 * i))) }
        return out + body
      }
      width += 1
      precondition(width <= 4)
    }
  }

  /// A number in PkgLength encoding (the bit count of a field element).
  static func number(_ value: Int) -> [UInt8] {
    if value <= 0x3f { return [UInt8(value)] }
    var width = 2
    while value >= 1 << (4 + 8 * (width - 1)) { width += 1 }
    var out = [UInt8(width - 1) << 6 | UInt8(value & 0xf)]
    for i in 0..<(width - 1) { out.append(UInt8(truncatingIfNeeded: value >> (4 + 8 * i))) }
    return out
  }

  static func name(_ text: String) -> [UInt8] {
    var out = Array(text.utf8)
    while out.count < 4 { out.append(0x5f) }
    return Array(out.prefix(4))
  }

  /// The shortest integer constant, or the fixed-width prefix `form` asks for.
  static func integer(_ value: UInt64, wide: Bool = true, form: UInt8 = 0) -> [UInt8] {
    func little(_ count: Int) -> [UInt8] {
      (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
    }
    if form & 3 == 0 {
      if value == 0 { return [0x00] }
      if value == 1 { return [0x01] }
      if value == (wide ? UInt64.max : 0xffff_ffff) { return [0xff] }
    }
    if value <= 0xff, form & 3 < 2 { return [0x0a] + little(1) }
    if value <= 0xffff, form & 3 < 3 { return [0x0b] + little(2) }
    if value <= 0xffff_ffff { return [0x0c] + little(4) }
    return [0x0e] + little(8)
  }

  /// A DSDT around `body` with a correct length and checksum.
  static func table(_ body: [UInt8], revision: UInt8) -> [UInt8] {
    var out = Array("DSDT".utf8) + [0, 0, 0, 0, revision, 0]
    out += Array("TARWIN".utf8) + Array("FUZZ    ".utf8) + [1, 0, 0, 0]
    out += Array("FUZZ".utf8) + [1, 0, 0, 0]
    out += body
    for i in 0..<4 { out[4 + i] = UInt8(truncatingIfNeeded: out.count >> (8 * i)) }
    repair(&out)
    return out
  }

  /// Makes the bytes sum to zero.
  static func repair(_ table: inout [UInt8]) {
    guard table.count > 9 else { return }
    table[9] = 0
    var sum: UInt8 = 0
    for byte in table { sum &+= byte }
    table[9] = 0 &- sum
  }

  static func nameObject(_ name: String, _ value: [UInt8]) -> [UInt8] { [0x08] + Aml.name(name) + value }
  static func buffer(_ bytes: [UInt8], size: [UInt8]? = nil) -> [UInt8] {
    [0x11] + package((size ?? integer(UInt64(bytes.count))) + bytes)
  }
  static func method(_ name: String, arguments: UInt8 = 0, _ body: [UInt8]) -> [UInt8] {
    [0x14] + package(Aml.name(name) + [arguments & 7] + body)
  }
  static func scope(_ name: [UInt8], _ body: [UInt8]) -> [UInt8] { [0x10] + package(name + body) }
  static func device(_ name: String, _ body: [UInt8]) -> [UInt8] {
    [0x5b, 0x82] + package(Aml.name(name) + body)
  }
  static func region(_ name: String, space: UInt8, base: [UInt8], length: [UInt8]) -> [UInt8] {
    [0x5b, 0x80] + Aml.name(name) + [space] + base + length
  }
  static func whileLoop(_ predicate: [UInt8], _ body: [UInt8]) -> [UInt8] {
    [0xa2] + package(predicate + body)
  }
  static func ifThen(_ predicate: [UInt8], _ body: [UInt8]) -> [UInt8] { [0xa0] + package(predicate + body) }
}
