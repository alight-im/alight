// A reader for the textual SIL the Swift compiler prints with
// `-emit-silgen -Xllvm -sil-print-debuginfo`. It keeps only what the Tarwin
// section 8.1 checks need: every function with its attributes and source
// position, the calls of each body, and the witness and class method tables.

public struct SourcePosition: Equatable, Hashable, Sendable {
  public var file: String
  public var line: Int
  public var column: Int

  public init(file: String, line: Int, column: Int) {
    self.file = file
    self.line = line
    self.column = column
  }
}

/// What a function value in a body is known to be.
enum SILOrigin: Equatable {
  /// `function_ref @symbol`.
  case function(String)
  /// `witness_method $type, #Protocol.requirement`.
  case witness(key: String, type: String)
  /// `class_method %x : $Class, #Class.method`.
  case classMethod(key: String)
  /// An argument of the function's entry block: the caller supplied it.
  case parameter
  case unknown
}

struct SILValue {
  var origin: SILOrigin
  /// The value passed through a conversion to a non-escaping function type.
  var noEscape: Bool
}

enum SILEvent {
  /// A `function_ref`; `closure` is true when nothing but this body can name it.
  case reference(symbol: String, position: SourcePosition?)
  case apply(callee: SILValue, arguments: [SILValue], position: SourcePosition?)
  /// Construction of `KernelAllocationContext.sleepable`.
  case sleepingFlags(position: SourcePosition?)
  case floatingPoint(position: SourcePosition?)
}

public struct SILFunction {
  public var symbol: String
  /// The demangled name the compiler prints above the function.
  public var name: String
  public var attributes: [String]
  public var semantics: [String]
  public var position: SourcePosition?
  public var hasBody: Bool
  var genericParameters: [String] = []
  var events: [SILEvent] = []

  /// A C or assembly symbol: nothing Swift mangled it.
  public var isForeign: Bool { !(symbol.hasPrefix("$s") || symbol.hasPrefix("$e")) }
}

public struct SILProgram {
  public private(set) var functions: [String: SILFunction] = [:]
  /// Definition order, so diagnostics are stable.
  public private(set) var order: [String] = []
  /// Requirement key (`Protocol.requirement`) to (conforming type, witness symbol).
  var witnesses: [String: [(type: String, symbol: String)]] = [:]
  /// Class method key (`Class.method`) to every implementation in a vtable.
  var classMethods: [String: [String]] = [:]
  /// Protocols declared in the analysed modules, and for each of their
  /// requirements (`Protocol.requirement`) whether it is `@AnyContext`.
  var protocols: Set<String> = []
  var requirements: [String: Bool] = [:]

  public init() {}

  /// Merge one module's SIL. A definition replaces a declaration of the
  /// same symbol seen in another module; attributes of both are kept.
  public mutating func add(sil text: String) {
    var parser = SILParser(text: text)
    parser.run()
    for function in parser.functions {
      if var existing = functions[function.symbol] {
        if function.hasBody && !existing.hasBody {
          var merged = function
          for value in existing.semantics where !merged.semantics.contains(value) {
            merged.semantics.append(value)
          }
          functions[function.symbol] = merged
        } else {
          for value in function.semantics where !existing.semantics.contains(value) {
            existing.semantics.append(value)
          }
          functions[function.symbol] = existing
        }
      } else {
        functions[function.symbol] = function
        order.append(function.symbol)
      }
    }
    for (key, entries) in parser.witnesses { witnesses[key, default: []] += entries }
    for (key, entries) in parser.classMethods { classMethods[key, default: []] += entries }
    protocols.formUnion(parser.protocols)
    // Overloads share a name in a requirement key's base; the name is
    // `@AnyContext` only when each of them is.
    for (key, value) in parser.requirements {
      requirements[key] = (requirements[key] ?? true) && value
    }
  }
}

/// Byte-level helpers: SIL is ASCII apart from names, and a module's SIL
/// runs to millions of lines, so nothing here builds intermediate strings
/// until a match is certain.
struct Line {
  let bytes: ArraySlice<UInt8>

  var isEmpty: Bool { bytes.isEmpty }

  func hasPrefix(_ prefix: StaticString) -> Bool {
    prefix.withUTF8Buffer { buffer in
      guard bytes.count >= buffer.count else { return false }
      var index = bytes.startIndex
      for byte in buffer {
        if bytes[index] != byte { return false }
        index += 1
      }
      return true
    }
  }

  func hasSuffix(_ suffix: StaticString) -> Bool {
    suffix.withUTF8Buffer { buffer in
      guard bytes.count >= buffer.count else { return false }
      var index = bytes.endIndex - buffer.count
      for byte in buffer {
        if bytes[index] != byte { return false }
        index += 1
      }
      return true
    }
  }

  /// First index at or after `start` where `needle` begins.
  func find(_ needle: StaticString, from start: Int? = nil) -> Int? {
    needle.withUTF8Buffer { buffer in
      let count = buffer.count
      var index = start ?? bytes.startIndex
      guard count > 0 else { return index }
      let first = buffer[0]
      while index + count <= bytes.endIndex {
        if bytes[index] == first {
          var matched = true
          var offset = 1
          while offset < count {
            if bytes[index + offset] != buffer[offset] {
              matched = false
              break
            }
            offset += 1
          }
          if matched { return index }
        }
        index += 1
      }
      return nil
    }
  }

  func string(_ range: Range<Int>) -> String {
    String(decoding: bytes[range], as: UTF8.self)
  }

  func dropping(_ count: Int) -> Line {
    Line(bytes: bytes[(bytes.startIndex + count)...])
  }

  var trimmed: Line {
    var slice = bytes
    while let first = slice.first, first == 0x20 || first == 0x09 { slice = slice.dropFirst() }
    while let last = slice.last, last == 0x20 || last == 0x09 || last == 0x0D {
      slice = slice.dropLast()
    }
    return Line(bytes: slice)
  }
}

func isIdentifierByte(_ byte: UInt8) -> Bool {
  (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
    || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || byte >= 0x80
}

struct SILParser {
  let bytes: [UInt8]
  var functions: [SILFunction] = []
  var witnesses: [String: [(type: String, symbol: String)]] = [:]
  var classMethods: [String: [String]] = [:]
  var protocols: Set<String> = []
  var requirements: [String: Bool] = [:]

  init(text: String) { bytes = Array(text.utf8) }

  mutating func run() {
    var lines: [Line] = []
    var start = 0
    for index in bytes.indices where bytes[index] == 0x0A {
      lines.append(Line(bytes: bytes[start..<index]))
      start = index + 1
    }
    if start < bytes.count { lines.append(Line(bytes: bytes[start...])) }

    var index = 0
    // The demangled name is the `//` line two above a `sil` line (an
    // `// Isolation:` line sits between them).
    var pendingName: Line?
    while index < lines.count {
      let line = lines[index]
      if line.hasPrefix("// ") {
        if !line.hasPrefix("// Isolation:") { pendingName = line.dropping(3) }
        index += 1
      } else if line.hasPrefix("sil ") {
        index = function(lines, at: index, nameLine: pendingName)
        pendingName = nil
      } else if let name = SILParser.protocolName(line) {
        index = protocolDeclaration(lines, at: index, name: name)
      } else if line.hasPrefix("sil_witness_table ") {
        index = witnessTable(lines, at: index)
      } else if line.hasPrefix("sil_vtable ") {
        index = vtable(lines, at: index)
      } else {
        if !line.isEmpty { pendingName = nil }
        index += 1
      }
    }
  }

  /// `loc "file":line:column` anywhere on a line. Compiler-generated
  /// positions (line 0) are not source positions.
  static func position(in line: Line) -> SourcePosition? {
    guard let marker = line.find("loc ") else { return nil }
    guard let open = line.find("\"", from: marker), let close = line.find("\":", from: open + 1)
    else { return nil }
    var cursor = close + 2
    func number() -> Int? {
      var value = 0
      var any = false
      while cursor < line.bytes.endIndex, line.bytes[cursor] >= 0x30, line.bytes[cursor] <= 0x39 {
        value = value * 10 + Int(line.bytes[cursor] - 0x30)
        cursor += 1
        any = true
      }
      return any ? value : nil
    }
    guard let row = number(), cursor < line.bytes.endIndex, line.bytes[cursor] == 0x3A else {
      return nil
    }
    cursor += 1
    guard let column = number(), row > 0 else { return nil }
    return SourcePosition(file: line.string((open + 1)..<close), line: row, column: column)
  }

  private mutating func function(_ lines: [Line], at start: Int, nameLine: Line?) -> Int {
    let line = lines[start]
    guard let at = line.find(" @") else { return start + 1 }
    var symbolEnd = at + 2
    while symbolEnd < line.bytes.endIndex, line.bytes[symbolEnd] != 0x20 { symbolEnd += 1 }
    let symbol = line.string((at + 2)..<symbolEnd)

    var attributes: [String] = []
    var semantics: [String] = []
    var cursor = line.bytes.startIndex
    while let open = line.find("[", from: cursor), open < at {
      guard let close = line.find("]", from: open), close < at else { break }
      let attribute = line.string((open + 1)..<close)
      if attribute.hasPrefix("_semantics \"") {
        semantics.append(String(attribute.dropFirst(12).dropLast()))
      } else {
        attributes.append(attribute)
      }
      cursor = close + 1
    }

    var name = symbol
    var position: SourcePosition?
    if let nameLine {
      position = SILParser.position(in: nameLine)
      var end = nameLine.bytes.endIndex
      if let cut = nameLine.find(", loc ") {
        end = cut
      } else if let cut = nameLine.find(", scope ") {
        end = cut
      }
      name = nameLine.string(nameLine.bytes.startIndex..<end)
    }

    var result = SILFunction(
      symbol: symbol, name: name, attributes: attributes, semantics: semantics,
      position: position, hasBody: line.hasSuffix("{"))
    // Generic parameter names, to tell an archetype from a concrete type.
    if let colon = line.find(" : $", from: symbolEnd), let open = line.find("<", from: colon),
      let convention = line.find(") ", from: colon), open == convention + 2
    {
      var names: [String] = []
      var nameStart = open + 1
      var cursor = open + 1
      while cursor < line.bytes.endIndex {
        let byte = line.bytes[cursor]
        if byte == 0x2C || byte == 0x3E || byte == 0x20 {
          if cursor > nameStart { names.append(line.string(nameStart..<cursor)) }
          if byte != 0x2C { break }
          nameStart = cursor + 2
          cursor += 1
        }
        cursor += 1
      }
      result.genericParameters = names
    }
    guard result.hasBody else {
      functions.append(result)
      return start + 1
    }

    var values: [Int: SILValue] = [:]
    var index = start + 1
    var firstBlock = true
    while index < lines.count {
      let raw = lines[index]
      if raw.hasPrefix("} // end sil function") { break }
      let text = raw.trimmed
      index += 1
      if text.isEmpty || text.hasPrefix("//") { continue }
      if text.hasPrefix("bb") {
        if SILParser.mentionsFloatingPoint(text) {
          result.events.append(.floatingPoint(position: result.position))
        }
        if firstBlock {
          for id in SILParser.valueIDs(in: text, from: text.bytes.startIndex) {
            values[id] = SILValue(origin: .parameter, noEscape: false)
          }
          firstBlock = false
        }
        continue
      }
      instruction(text, into: &result, values: &values)
    }
    functions.append(result)
    return index + 1
  }

  /// Every `%N` on the line from `start`, stopping at the trailing comment.
  static func valueIDs(in line: Line, from start: Int, to end: Int? = nil) -> [Int] {
    var ids: [Int] = []
    var cursor = start
    let limit = end ?? line.bytes.endIndex
    while cursor < limit {
      if line.bytes[cursor] == 0x25 {
        var value = 0
        var any = false
        cursor += 1
        while cursor < limit, line.bytes[cursor] >= 0x30, line.bytes[cursor] <= 0x39 {
          value = value * 10 + Int(line.bytes[cursor] - 0x30)
          cursor += 1
          any = true
        }
        if any { ids.append(value) }
      } else {
        cursor += 1
      }
    }
    return ids
  }

  /// Floating-point and vector types of Tarwin section 8.1 rule 2.
  static func mentionsFloatingPoint(_ line: Line) -> Bool {
    var cursor = line.bytes.startIndex
    let end = line.find(" // ") ?? line.bytes.endIndex
    while cursor < end {
      guard isIdentifierByte(line.bytes[cursor]) else {
        cursor += 1
        continue
      }
      let start = cursor
      while cursor < end, isIdentifierByte(line.bytes[cursor]) { cursor += 1 }
      let length = cursor - start
      guard length >= 4, length <= 9 else { continue }
      let first = line.bytes[start]
      guard first == 0x46 || first == 0x44 || first == 0x56 || first == 0x53 || first == 0x43
      else { continue }
      let word = line.string(start..<cursor)
      switch word {
      case "Float", "Double", "Float16", "Float32", "Float64", "Float80", "CGFloat":
        // An enum case or member that happens to be called `Double` is
        // not the standard type.
        if start > line.bytes.startIndex,
          line.bytes[start - 1] == 0x23 || line.bytes[start - 1] == 0x2E
        {
          continue
        }
        return true
      default:
        if word.hasPrefix("FPIEEE") || word.hasPrefix("SIMD") && word.count <= 6
          || word.hasPrefix("Vec") && start >= line.bytes.startIndex + 8
            && line.string((start - 8)..<start) == "Builtin."
        {
          return true
        }
      }
    }
    return false
  }

  private func instruction(
    _ text: Line, into function: inout SILFunction, values: inout [Int: SILValue]
  ) {
    // Result ids, then the opcode.
    var cursor = text.bytes.startIndex
    var results: [Int] = []
    if let equals = text.find(" = "),
      text.bytes[cursor] == 0x25 || text.bytes[cursor] == 0x28
    {
      results = SILParser.valueIDs(in: text, from: cursor, to: equals)
      cursor = equals + 3
    }
    var opcodeEnd = cursor
    while opcodeEnd < text.bytes.endIndex, text.bytes[opcodeEnd] != 0x20 { opcodeEnd += 1 }
    let opcode = text.string(cursor..<opcodeEnd)
    let isLiteral = opcode == "string_literal"
    let position = SILParser.position(in: text)
    if !isLiteral, SILParser.mentionsFloatingPoint(text) {
      function.events.append(.floatingPoint(position: position ?? function.position))
    }
    let commentStart = isLiteral ? text.bytes.endIndex : (text.find(" // ") ?? text.bytes.endIndex)
    let typeStart = text.find(" : $", from: opcodeEnd) ?? commentStart

    func define(_ value: SILValue) { for id in results { values[id] = value } }
    func operand() -> SILValue {
      guard let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: commentStart).first else {
        return SILValue(origin: .unknown, noEscape: false)
      }
      return values[id] ?? SILValue(origin: .unknown, noEscape: false)
    }

    switch opcode {
    case "function_ref", "dynamic_function_ref", "prev_dynamic_function_ref":
      guard let at = text.find("@", from: opcodeEnd) else { return }
      var end = at + 1
      while end < text.bytes.endIndex, text.bytes[end] != 0x20 { end += 1 }
      let symbol = text.string((at + 1)..<end)
      define(SILValue(origin: .function(symbol), noEscape: false))
      function.events.append(.reference(symbol: symbol, position: position))
    case "witness_method":
      guard let dollar = text.find("$", from: opcodeEnd), let hash = text.find(", #", from: dollar),
        let keyEnd = text.find(" : ", from: hash)
      else { return }
      define(
        SILValue(
          origin: .witness(
            key: text.string((hash + 3)..<keyEnd), type: text.string((dollar + 1)..<hash)),
          noEscape: false))
    case "class_method", "super_method":
      guard let hash = text.find(", #", from: opcodeEnd), let keyEnd = text.find(" : ", from: hash)
      else { return }
      define(SILValue(origin: .classMethod(key: text.string((hash + 3)..<keyEnd)), noEscape: false))
    case "thin_to_thick_function", "convert_function", "convert_escape_to_noescape", "copy_value",
      "begin_borrow", "move_value", "mark_dependence", "partial_apply", "explicit_copy_value",
      "borrowed", "copy_block", "thick_to_objc_metatype":
      var value = operand()
      if opcode == "convert_escape_to_noescape" || text.find("@noescape", from: opcodeEnd) != nil
        || text.find("[on_stack]", from: opcodeEnd) != nil
      {
        value.noEscape = true
      }
      define(value)
    case "apply", "try_apply", "begin_apply":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      guard let calleeID = ids.first else { return }
      // The argument list is the last parenthesized group before the type.
      var open = typeStart
      while open > opcodeEnd, text.bytes[open - 1] != 0x28 { open -= 1 }
      let arguments = SILParser.valueIDs(in: text, from: open, to: typeStart).map {
        values[$0] ?? SILValue(origin: .unknown, noEscape: false)
      }
      function.events.append(
        .apply(
          callee: values[calleeID] ?? SILValue(origin: .unknown, noEscape: false),
          arguments: arguments, position: position))
      define(SILValue(origin: .unknown, noEscape: false))
    case "enum", "inject_enum_addr":
      if text.find("#KernelAllocationContext.sleepable!enumelt", from: opcodeEnd) != nil {
        function.events.append(.sleepingFlags(position: position))
      }
      define(SILValue(origin: .unknown, noEscape: false))
    default:
      define(SILValue(origin: .unknown, noEscape: false))
    }
  }

  /// The name in `[access] protocol Name [: Parents] [where …] {`, a line
  /// of the declarations the compiler prints ahead of a module's functions.
  static func protocolName(_ line: Line) -> String? {
    guard line.hasSuffix("{"), let first = line.bytes.first, first >= 0x61, first <= 0x7A,
      let keyword = line.hasPrefix("protocol ")
        ? line.bytes.startIndex
        : line.find(" protocol ")
          .map({ $0 + 1 })
    else { return nil }
    let start = keyword + 9
    var end = start
    while end < line.bytes.endIndex, isIdentifierByte(line.bytes[end]) { end += 1 }
    return end > start ? line.string(start..<end) : nil
  }

  private mutating func protocolDeclaration(_ lines: [Line], at start: Int, name: String) -> Int {
    protocols.insert(name)
    var index = start + 1
    while index < lines.count, !lines[index].hasPrefix("}") {
      let line = lines[index].trimmed
      index += 1
      var member: String?
      if let keyword = line.find("func ") {
        var end = keyword + 5
        while end < line.bytes.endIndex, line.bytes[end] != 0x28, line.bytes[end] != 0x3C,
          line.bytes[end] != 0x20
        {
          end += 1
        }
        member = line.string((keyword + 5)..<end)
      } else if let keyword = line.find("var ") {
        var end = keyword + 4
        while end < line.bytes.endIndex, isIdentifierByte(line.bytes[end]) { end += 1 }
        member = line.string((keyword + 4)..<end)
      } else if line.find("subscript(") != nil || line.find("subscript<") != nil {
        member = "subscript"
      } else if line.find("init(") != nil || line.find("init?(") != nil
        || line.find("init<") != nil
      {
        member = "init"
      }
      guard let member else { continue }
      let any =
        line.find("@_semantics(\"tarwin.context.any\")") != nil
        || line.find("@_semantics(\"tarwin.context.any.asserted\")") != nil
      let key = "\(name).\(member)"
      requirements[key] = (requirements[key] ?? true) && any
    }
    return index + 1
  }

  private mutating func witnessTable(_ lines: [Line], at start: Int) -> Int {
    let header = lines[start]
    guard header.hasSuffix("{"), let module = header.find(" module ") else { return start + 1 }
    // `sil_witness_table [linkage] [attributes] Type: Protocol module M {`
    var typeStart = header.bytes.startIndex + 18
    while true {
      let rest = Line(bytes: header.bytes[typeStart...])
      if rest.hasPrefix("[") {
        guard let close = rest.find("] ") else { break }
        typeStart = close + 2
      } else if let space = rest.find(" "), space < module,
        [
          "shared", "hidden", "private", "public_external", "hidden_external", "shared_external",
          "non_abi", "package", "package_external", "public",
        ].contains(
          rest.string(typeStart..<space))
      {
        typeStart = space + 1
      } else {
        break
      }
    }
    var colon = module
    while colon > typeStart, !(header.bytes[colon] == 0x3A && header.bytes[colon + 1] == 0x20) {
      colon -= 1
    }
    let type = header.string(typeStart..<max(colon, typeStart))
    var index = start + 1
    while index < lines.count, !lines[index].hasPrefix("}") {
      let entry = lines[index].trimmed
      index += 1
      guard entry.hasPrefix("method #"), let keyEnd = entry.find(": "),
        let at = entry.find(" : @", from: keyEnd)
      else { continue }
      var end = at + 4
      while end < entry.bytes.endIndex, entry.bytes[end] != 0x20, entry.bytes[end] != 0x09 {
        end += 1
      }
      let key = entry.string((entry.bytes.startIndex + 8)..<keyEnd)
      witnesses[key, default: []].append((type: type, symbol: entry.string((at + 4)..<end)))
    }
    return index + 1
  }

  private mutating func vtable(_ lines: [Line], at start: Int) -> Int {
    var index = start + 1
    guard lines[start].hasSuffix("{") else { return index }
    while index < lines.count, !lines[index].hasPrefix("}") {
      let entry = lines[index].trimmed
      index += 1
      guard entry.hasPrefix("#"), let keyEnd = entry.find(": "),
        let at = entry.find(" : @", from: keyEnd) ?? entry.find(": @", from: keyEnd)
      else { continue }
      var symbolStart = at
      while entry.bytes[symbolStart] != 0x40 { symbolStart += 1 }
      var end = symbolStart + 1
      while end < entry.bytes.endIndex, entry.bytes[end] != 0x20, entry.bytes[end] != 0x09 {
        end += 1
      }
      let key = entry.string((entry.bytes.startIndex + 1)..<keyEnd)
      classMethods[key, default: []].append(entry.string((symbolStart + 1)..<end))
    }
    return index + 1
  }
}
