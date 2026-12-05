/// A function of a linked ELF image, as far as stack depth needs it.
public struct StackFunction: Equatable, Sendable {
  public var name: String
  public var address: UInt64
  public var end: UInt64
  /// What each instruction of the function does to the stack pointer and the
  /// call graph, in address order; data ranges are excluded.
  public var effects: [StackEffect]
  /// The symbol is declared a function (`STT_FUNC`), not a bare label.
  public var declared: Bool

  /// Other symbols at the function's address. An annotation may name the
  /// function by any of them.
  public var aliases: [String]
  /// Addresses of indirect jumps the image proves stay inside the function:
  /// jump tables whose entries were read and checked.
  public var localJumps: Set<UInt64>

  /// Positions and lengths parallel to `effects` when the function was
  /// decoded from bytes. The image reader uses them to prove jump tables;
  /// they are not part of the check's public facts about a function.
  var instructionAddresses: [UInt64]
  var instructionLengths: [Int]

  public init(
    name: String, address: UInt64, end: UInt64, effects: [StackEffect], declared: Bool = false,
    aliases: [String] = [], localJumps: Set<UInt64> = []
  ) {
    self.name = name
    self.address = address
    self.end = end
    self.effects = effects
    self.declared = declared
    self.aliases = aliases
    self.localJumps = localJumps
    instructionAddresses = []
    instructionLengths = []
  }

  /// Decode `code`, the function's bytes starting at `address`.
  public init(name: String, address: UInt64, code: [UInt8], declared: Bool = false) {
    let instructions = stackInstructionTrace(code: code[...], address: address)
    self.init(
      name: name, address: address, end: address + UInt64(code.count),
      effects: instructions.map(\.effect), declared: declared)
    instructionAddresses = instructions.map(\.address)
    instructionLengths = instructions.map(\.length)
  }

  public static func == (a: Self, b: Self) -> Bool {
    a.name == b.name && a.address == b.address && a.end == b.end && a.effects == b.effects
      && a.declared == b.declared && a.aliases == b.aliases && a.localJumps == b.localJumps
  }
}

public enum StackImageError: Error, Equatable {
  case wrongMachine
  case truncated
  case noSymbols
}

/// Read every executable section of a little-endian ELF64 image of this
/// architecture and split it into functions at symbol boundaries. A function
/// runs from its symbol to the next symbol in the section because assembly
/// labels carry no size. `$d` mapping symbols start data and `$x` resumes
/// code; an `STT_OBJECT` symbol is data up to the next code symbol, for
/// assemblers that emit no mapping symbols. Symbols at one address name one
/// function; it takes the name of a function-typed symbol when there is one
/// and keeps the others as aliases.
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
    bytes[4] == 2, bytes[5] == 1, try u16(18) == stackImageMachine
  else { throw StackImageError.wrongMachine }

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

  struct Mark { var address: UInt64, name: String, section: Int, kind: UInt8 }
  var marks: [Mark] = []
  let symbolBase = try offset(symbols.offset)
  for index in 0..<Int(symbols.size / symbols.entry) {
    let base = symbolBase + index * Int(symbols.entry)
    let section = try u16(base + 6)
    guard base + 24 <= bytes.count else { throw StackImageError.truncated }
    let kind = bytes[base + 4] & 15
    // NOTYPE (assembly labels and mapping symbols), OBJECT and FUNC only,
    // in executable sections that occupy the file.
    guard kind <= 2, section > 0, section < sections.count,
      sections[section].flags & 4 != 0, sections[section].type == 1
    else { continue }
    let text = try name(u32(base))
    // Assembler-local labels (`.L…`) are positions inside a function.
    guard !text.isEmpty, !text.hasPrefix(".L") else { continue }
    // A linker script can define a symbol relative to a section but outside
    // it (`physical_start = _start - OFFSET` for an image linked in the upper
    // half and loaded low). It names no instruction of the section.
    let address = try u64(base + 8)
    guard address >= sections[section].address,
      address - sections[section].address <= sections[section].size
    else { continue }
    marks.append(Mark(address: address, name: text, section: section, kind: kind))
  }
  // At one address a mapping symbol sorts first so it applies to the function,
  // and a function-typed symbol before a plain label so it names it.
  func rank(_ mark: Mark) -> Int {
    mark.name.hasPrefix("$") ? 0 : (mark.kind == 2 ? 1 : 2)
  }
  marks.sort {
    ($0.section, $0.address, rank($0), $0.name) < ($1.section, $1.address, rank($1), $1.name)
  }

  var functions: [StackFunction] = []
  var current: StackFunction?
  var mappedData = false
  var objectData = false
  var cursor: UInt64 = 0
  func take(upTo limit: UInt64, section: Section) throws {
    guard var function = current else { return }
    let start = max(cursor, function.address)
    if !mappedData, !objectData, limit > start {
      let from = try offset(section.offset + (start - section.address))
      let to = try offset(section.offset + (limit - section.address))
      let instructions = stackInstructionTrace(code: bytes[from..<to], address: start)
      function.effects += instructions.map(\.effect)
      function.instructionAddresses += instructions.map(\.address)
      function.instructionLengths += instructions.map(\.length)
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
      mappedData = true
    } else if mark.name.hasPrefix("$x") {
      mappedData = false
    } else if mark.kind == 1 {
      objectData = true
    } else if current?.address != mark.address || current == nil {
      if let done = current { functions.append(done) }
      current = StackFunction(
        name: mark.name, address: mark.address, end: mark.address, effects: [],
        declared: mark.kind == 2)
      objectData = false
    } else {
      // A second name for the same address; declared if either is.
      if mark.kind == 2 { current?.declared = true }
      if mark.name != current?.name { current?.aliases.append(mark.name) }
      objectData = false
    }
    let last = index + 1 == marks.count || marks[index + 1].section != mark.section
    if last {
      try take(upTo: section.address + section.size, section: section)
      if let done = current { functions.append(done) }
      current = nil
      mappedData = false
      objectData = false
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
    for effect in function.effects {
      switch effect {
      case .call(let target), .jump(let target), .branch(let target): landings.insert(target)
      default: break
      }
    }
  }

  var tables: [(function: Int, effect: Int, guarded: Range<UInt64>, targets: [UInt64])] = []
  for (number, function) in functions.enumerated() {
    guard function.instructionAddresses.count == function.effects.count,
      function.instructionLengths.count == function.effects.count
    else { continue }
    var code: Set<UInt64>?
    var instructions: [(address: UInt64, bytes: [UInt8])]?
    for effectIndex in function.effects.indices where function.effects[effectIndex] == .indirectJump {
      if instructions == nil {
        var traced: [(address: UInt64, bytes: [UInt8])] = []
        traced.reserveCapacity(function.effects.count)
        var complete = true
        for index in function.effects.indices {
          let address = function.instructionAddresses[index]
          guard let bytes = readOnly(address, function.instructionLengths[index]),
            bytes.count == function.instructionLengths[index]
          else {
            complete = false
            break
          }
          traced.append((address, bytes))
        }
        guard complete else { break }
        instructions = traced
      }
      guard let instructions,
        let proof = jumpTableProof(
          instructions: instructions, position: effectIndex, landings: landings, read: readOnly)
      else { continue }
      if code == nil { code = Set(function.instructionAddresses) }
      guard let code, proof.targets.allSatisfy({ code.contains($0) })
      else { continue }
      tables.append((number, effectIndex, proof.guarded, proof.targets))
    }
  }
  // A table entry that lands inside another table's guarded run would reach
  // its indirect jump with an unchecked index; such a table proves nothing.
  let tableLandings = Set(tables.flatMap(\.targets))
  for table in tables
  where !tableLandings.contains(where: { table.guarded.contains($0) }) {
    functions[table.function].localJumps.insert(functions[table.function].instructionAddresses[table.effect])
  }
  return functions
}
