/// A function of a linked aarch64 ELF image, as far as stack depth needs it.
public struct StackFunction: Equatable, Sendable {
  public var name: String
  public var address: UInt64
  public var end: UInt64
  /// Words of the function's instructions; data ranges are excluded.
  public var words: [(address: UInt64, word: UInt32)]
  /// Other symbols at the function's address. An annotation may name the
  /// function by any of them.
  public var aliases: [String]
  /// Addresses of `br` instructions the image proves stay inside the
  /// function: jump tables whose entries were read and checked.
  public var localJumps: Set<UInt64>

  public init(
    name: String, address: UInt64, end: UInt64, words: [(address: UInt64, word: UInt32)],
    aliases: [String] = [], localJumps: Set<UInt64> = []
  ) {
    self.name = name
    self.address = address
    self.end = end
    self.words = words
    self.aliases = aliases
    self.localJumps = localJumps
  }

  public static func == (a: Self, b: Self) -> Bool {
    a.name == b.name && a.address == b.address && a.end == b.end
  }
}

public enum StackImageError: Error, Equatable {
  case notAarch64ELF64
  case truncated
  case noSymbols
}

/// Read every executable section of a little-endian ELF64 aarch64 image and
/// split it into functions at symbol boundaries. A function runs from its
/// symbol to the next symbol in the section because assembly labels carry no
/// size. `$d` mapping symbols start data, `$x` resumes code. Symbols at one
/// address name one function; it takes the name of a function-typed symbol
/// when there is one and keeps the others as aliases.
public func stackFunctions(elf bytes: [UInt8]) throws -> [StackFunction] {
  func u16(_ o: Int) throws -> Int {
    guard o >= 0, o + 2 <= bytes.count else { throw StackImageError.truncated }
    return Int(bytes[o]) | Int(bytes[o + 1]) << 8
  }
  func u32(_ o: Int) throws -> UInt32 {
    guard o >= 0, o + 4 <= bytes.count else { throw StackImageError.truncated }
    return UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16
      | UInt32(bytes[o + 3]) << 24
  }
  func u64(_ o: Int) throws -> UInt64 {
    try UInt64(u32(o)) | UInt64(u32(o + 4)) << 32
  }
  func offset(_ value: UInt64) throws -> Int {
    guard value <= UInt64(bytes.count) else { throw StackImageError.truncated }
    return Int(value)
  }
  guard bytes.count >= 64, bytes[0] == 0x7f, bytes[1] == 0x45, bytes[2] == 0x4c, bytes[3] == 0x46,
    bytes[4] == 2, bytes[5] == 1, try u16(18) == 183
  else { throw StackImageError.notAarch64ELF64 }

  let sectionTable = try offset(u64(40))
  let sectionSize = try u16(58)
  let sectionCount = try u16(60)
  guard sectionSize >= 64 else { throw StackImageError.truncated }
  struct Section { var type: UInt32, flags, address, offset, size: UInt64, link: UInt32, entry: UInt64 }
  var sections: [Section] = []
  for index in 0..<sectionCount {
    let base = sectionTable + index * sectionSize
    sections.append(
      Section(
        type: try u32(base + 4), flags: try u64(base + 8), address: try u64(base + 16),
        offset: try u64(base + 24), size: try u64(base + 32), link: try u32(base + 40),
        entry: try u64(base + 56)))
  }
  guard let symbols = sections.first(where: { $0.type == 2 }), symbols.entry >= 24,
    Int(symbols.link) < sections.count
  else { throw StackImageError.noSymbols }
  let strings = sections[Int(symbols.link)]
  func name(_ index: UInt32) throws -> String {
    var o = try offset(strings.offset + UInt64(index))
    var text: [UInt8] = []
    while o < bytes.count, bytes[o] != 0 {
      text.append(bytes[o])
      o += 1
    }
    return String(decoding: text, as: UTF8.self)
  }

  struct Mark { var address: UInt64, name: String, section: Int, function: Bool }
  var marks: [Mark] = []
  let symbolBase = try offset(symbols.offset)
  for index in 0..<Int(symbols.size / symbols.entry) {
    let base = symbolBase + index * Int(symbols.entry)
    let section = try u16(base + 6)
    let kind = bytes[base + 4] & 15
    // NOTYPE (assembly labels and mapping symbols) and FUNC only.
    guard kind == 0 || kind == 2, section > 0, section < sections.count,
      sections[section].flags & 4 != 0
    else { continue }
    let text = try name(u32(base))
    guard !text.isEmpty else { continue }
    // A linker script can define a symbol relative to a section but outside
    // it (`physical_start = _start - OFFSET` for an image linked in the upper
    // half and loaded low). It names no instruction of the section.
    let address = try u64(base + 8)
    let home = sections[section]
    guard address >= home.address, address - home.address <= home.size else { continue }
    marks.append(Mark(address: address, name: text, section: section, function: kind == 2))
  }
  // At one address a mapping symbol sorts first so it applies to the function,
  // and a function-typed symbol before a plain label so it names it.
  func rank(_ mark: Mark) -> Int {
    mark.name.hasPrefix("$d") || mark.name.hasPrefix("$x") ? 0 : (mark.function ? 1 : 2)
  }
  marks.sort {
    ($0.section, $0.address, rank($0), $0.name) < ($1.section, $1.address, rank($1), $1.name)
  }

  var functions: [StackFunction] = []
  var current: StackFunction?
  var inData = false
  var cursor: UInt64 = 0
  func take(upTo limit: UInt64, section: Section) throws {
    guard var function = current else { return }
    if !inData {
      var address = max(cursor, function.address)
      while address + 4 <= limit {
        let word = try u32(offset(section.offset + (address - section.address)))
        function.words.append((address, word))
        address += 4
      }
    }
    function.end = limit
    current = function
  }
  var index = 0
  while index < marks.count {
    let mark = marks[index]
    let section = sections[mark.section]
    try take(upTo: mark.address, section: section)
    cursor = mark.address
    if mark.name.hasPrefix("$d") {
      inData = true
    } else if mark.name.hasPrefix("$x") {
      inData = false
    } else if current?.address != mark.address || current == nil {
      if let done = current { functions.append(done) }
      current = StackFunction(name: mark.name, address: mark.address, end: mark.address, words: [])
    } else if mark.name != current?.name {
      current?.aliases.append(mark.name)
    }
    let last = index + 1 == marks.count || marks[index + 1].section != mark.section
    if last {
      try take(upTo: section.address + section.size, section: section)
      if let done = current { functions.append(done) }
      current = nil
      inData = false
    }
    index += 1
  }

  // Jump tables. A table is read only from a section that is loaded and
  // never writable, so what the check reads is what the kernel jumps through.
  func readOnly(_ address: UInt64, _ count: Int) -> [UInt8]? {
    for section in sections
    where section.type == 1 && section.flags & 2 != 0 && section.flags & 1 == 0 {
      guard address >= section.address, count >= 0,
        address - section.address <= section.size,
        UInt64(count) <= section.size - (address - section.address)
      else { continue }
      let start = section.offset + (address - section.address)
      guard start <= UInt64(bytes.count), UInt64(count) <= UInt64(bytes.count) - start else {
        return nil
      }
      return Array(bytes[Int(start)..<Int(start) + count])
    }
    return nil
  }
  var landings: Set<UInt64> = []
  for function in functions {
    for (address, word) in function.words {
      if let target = directBranchTarget(word: word, address: address) { landings.insert(target) }
    }
  }
  var tables: [(function: Int, jump: UInt64, guarded: Range<UInt64>, targets: [UInt64])] = []
  for (number, function) in functions.enumerated() {
    var code: Set<UInt64>?
    for position in function.words.indices
    where function.words[position].word & 0xffff_fc1f == 0xd61f_0000 {
      guard
        let targets = jumpTableTargets(
          words: function.words, position: position, landings: landings, read: readOnly)
      else { continue }
      if code == nil { code = Set(function.words.map(\.address)) }
      guard let code, targets.allSatisfy({ code.contains($0) }) else { continue }
      let jump = function.words[position].address
      // The run the proof relied on: from the guard's branch to the jump.
      var first = position
      while first > 0, function.words[first].word & 0xff00_0010 != 0x5400_0000 { first -= 1 }
      // A 32-bit compare relies on the instruction before it too, so the
      // compare itself must not be entered from a table either.
      if first > 0, function.words[first - 1].word >> 31 == 0 { first -= 1 }
      tables.append((number, jump, function.words[first].address..<(jump + 4), targets))
    }
  }
  // A table entry that lands inside another table's guarded run would reach
  // its `br` with an unchecked index; such a table proves nothing.
  let tableLandings = Set(tables.flatMap(\.targets))
  for table in tables
  where !tableLandings.contains(where: { table.guarded.contains($0) }) {
    functions[table.function].localJumps.insert(table.jump)
  }
  return functions
}
