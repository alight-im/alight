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

struct SILValue: Equatable {
  var origin: SILOrigin
  /// Whether the value's function type at this point in the dataflow is
  /// non-escaping. This is a fact about the use, not by itself proof that the
  /// caller supplied the body under the checked non-escaping closure rule.
  var noEscape: Bool
  /// Whether the SSA value is a function value rather than the direct
  /// `function_ref`, `witness_method` or `class_method` SSA value of a call
  /// instruction. Swift represents even direct callees as SSA values, so the
  /// distinction has to be dataflow provenance: a thin-to-thick conversion,
  /// a function conversion or a partial application creates a value whose
  /// context the section 8.1 rule cannot know at its use.
  var isFunctionValue = false
  /// Function and value captures of a partial application, in argument order.
  /// Reabstraction thunks make the captured closure the only place where the
  /// body that will run can still be named; keeping the capture with the SSA
  /// value lets the context check follow it without guessing through the
  /// compiler-generated thunk's parameter.
  var captures: [SILValue] = []
  /// Positional elements when the value is an exactly constructed tuple or
  /// struct. Nil means a scalar (or an aggregate whose construction is not
  /// understood); an empty array is the empty tuple. Element provenance is as
  /// exact as SSA construction: destructuring selects only the element at the
  /// same position, never a union of the aggregate.
  var elements: [SILValue]? = nil
  /// Every origin this value may have when control-flow or memory merging
  /// proves a bounded set of possibilities. Nil means `origin` alone. A set
  /// containing `.unknown` remains fail-closed evidence; it is not a licence
  /// to ignore the other possibilities, which still must be checked because
  /// execution may take them.
  var possibleOrigins: [SILOrigin]? = nil
  /// Whether this is representationally the same function object as an
  /// entry-block parameter whose own SIL type was `@noescape`. Representation
  /// and ownership conversions preserve the fact; a partial application does
  /// not, because the object being applied is then the compiler-formed partial
  /// application rather than the caller-supplied parameter itself. This is
  /// deliberately stronger than `noEscape`: `convert_escape_to_noescape` can
  /// make an escaping parameter's type non-escaping inside one body, but it
  /// cannot retroactively make the caller supply that body under the checked
  /// non-escaping closure rule.
  var isDeclaredNonEscapingParameter = false
  /// When a function value is applied, the provenance it had before erasure.
  /// Context discipline still treats the application as indirect; this fact
  /// is for the closed-world recursion graph, where a locally formed value
  /// can contribute the call edge it statically denotes without making the
  /// context proof any less conservative.
  var indirectOrigin: SILOrigin? = nil
  /// The SSA result that introduced this provenance node, or -1 for an
  /// unknown or synthesized value. It is identity for capture-graph traversal
  /// only; equality deliberately remains semantic so two aliases of one
  /// closure compare as the same memory fact.
  var provenanceID: Int = -1

  /// The complete set of origins represented by this value.
  var provenanceOrigins: [SILOrigin] {
    possibleOrigins ?? [origin]
  }

  static func == (left: SILValue, right: SILValue) -> Bool {
    left.origin == right.origin && left.noEscape == right.noEscape
      && left.isFunctionValue == right.isFunctionValue && left.captures == right.captures
      && left.elements == right.elements
      && left.isDeclaredNonEscapingParameter == right.isDeclaredNonEscapingParameter
      && left.indirectOrigin == right.indirectOrigin
      && left.possibleOrigins == right.possibleOrigins
  }
}

/// Merge the dataflow facts of two stores that may reach the same later use.
/// The result is exact when both inputs have the same aggregate shape: each
/// element is merged only with the element at its own position. For scalar
/// function values the origins form a bounded union; unknown remains part of
/// that union, so uses of it continue to fail closed. Captures are unioned
/// rather than correlated to one alternative, which is conservative: a body
/// may be checked for a capture only the other alternative carries, but no
/// capture that can execute is omitted.
func mergedSILValue(_ left: SILValue, _ right: SILValue) -> SILValue {
  if left == right { return left }

  if let leftElements = left.elements, let rightElements = right.elements,
    leftElements.count == rightElements.count
  {
    var merged = left
    merged.elements = zip(leftElements, rightElements).map { mergedSILValue($0, $1) }
    merged.captures = mergedSILCaptures(left.captures, right.captures)
    merged.isDeclaredNonEscapingParameter = false
    merged.indirectOrigin = nil
    return merged
  }
  guard left.elements == nil, right.elements == nil else {
    return SILValue(origin: .unknown, noEscape: left.noEscape && right.noEscape)
  }

  var origins: [SILOrigin] = []
  for origin in left.provenanceOrigins + right.provenanceOrigins where !origins.contains(origin) {
    origins.append(origin)
  }
  var merged = left
  merged.origin = origins.first ?? .unknown
  merged.possibleOrigins = origins
  merged.noEscape = left.noEscape && right.noEscape
  merged.isFunctionValue = left.isFunctionValue || right.isFunctionValue
  merged.captures = mergedSILCaptures(left.captures, right.captures)
  merged.isDeclaredNonEscapingParameter = false
  merged.indirectOrigin = nil
  merged.provenanceID = -1
  return merged
}

private func mergedSILCaptures(_ left: [SILValue], _ right: [SILValue]) -> [SILValue] {
  var captures = left
  for capture in right where !captures.contains(capture) { captures.append(capture) }
  return captures
}

/// Whether dataflow knows anything about a value beyond its type. Scalar
/// non-function values deliberately answer false: keeping them in memory would
/// cost compile time without ever helping context or recursion evidence.
func silValueHasProvenance(_ value: SILValue) -> Bool {
  if value.origin != .unknown || value.possibleOrigins != nil || !value.captures.isEmpty {
    return true
  }
  return value.elements?.contains(where: silValueHasProvenance) ?? false
}

/// Merge a provenance-bearing store into the facts that may already reach a
/// later load. The memory dataflow does not know whether two instructions in
/// different basic blocks both execute, so replacement would only be exact with
/// dominance information the events do not carry; a bounded union is the sound
/// approximation.
func mergedSILMemoryStore(_ existing: SILMemoryContent, source: SILValue) -> SILMemoryContent {
  switch existing {
  case .uninitialized:
    return silValueHasProvenance(source) ? .value(source) : .unknown
  case .value(let old):
    return .value(mergedSILValue(old, source))
  case .unknown:
    guard silValueHasProvenance(source) else { return .unknown }
    var opaque = SILValue(origin: .unknown, noEscape: source.noEscape)
    opaque.isFunctionValue = source.isFunctionValue
    return .value(mergedSILValue(opaque, source))
  }
}

/// The dataflow fact of one local memory slot. Unknown means a store whose
/// value has no provenance, a non-local alias or a write the dataflow cannot
/// see may reach a load. A later provenance-bearing store is merged as another
/// alternative rather than replacing that fact: linear SIL order is not proof
/// that the later store dominates the load on every control-flow path.
enum SILMemoryContent: Equatable {
  case uninitialized
  case value(SILValue)
  case unknown
}

/// One exact local-memory location. `root` is the SSA value that created the
/// allocation (or the address-producing operation for a box projection), and
/// `projection` is the static chain of tuple/struct element indices within
/// that allocation. Keeping the chain exact is what prevents a store to one
/// stored property from laundering or destroying the provenance of its
/// siblings while still treating dynamic or unknown projections as the whole
/// object.
struct SILMemoryLocation: Equatable, Hashable {
  var root: Int
  var projection: [Int] = []

  init(root: Int) { self.root = root }

  func projected(_ element: Int) -> SILMemoryLocation {
    var result = self
    result.projection.append(element)
    return result
  }

  func contains(_ other: SILMemoryLocation) -> Bool {
    root == other.root && projection.count <= other.projection.count
      && other.projection.starts(with: projection)
  }
}

/// One value that may feed a basic-block parameter. Most operands are SSA
/// values named directly by `br` or `cond_br`; a `switch_enum` payload is the
/// payload carried by the scrutinized enum value when the edge carrying it is
/// a payload case.
enum SILBranchInput: Equatable {
  case value(Int)
  case enumPayload(source: Int, position: Int, count: Int)
}

/// Whether a phi value is still the fixed-point bottom: no edge value has
/// reached it yet. Bottom is neutral for merging, unlike `.unknown`, which is
/// real opaque evidence that must stay in the resulting alternative set.
func isSILProvenanceBottom(_ value: SILValue) -> Bool {
  value.possibleOrigins?.isEmpty == true
}

func mergedSILBranchInput(_ left: SILValue, _ right: SILValue) -> SILValue {
  if isSILProvenanceBottom(left) { return right }
  if isSILProvenanceBottom(right) { return left }
  return mergedSILValue(left, right)
}

enum SILEvent {
  /// A `function_ref`; `closure` is true when nothing but this body can name it.
  case reference(symbol: String, position: SourcePosition?)
  case apply(callee: SILValue, arguments: [SILValue], position: SourcePosition?)
  /// Construction of `KernelAllocationContext.sleepable`.
  case sleepingFlags(position: SourcePosition?)
  /// A mention of a floating-point or vector type. `terminator` marks the
  /// mentions of a `return` or `throw` instruction: handing a result to the
  /// caller is a use the section 8.1 rule counts, but it is not evidence
  /// about where inside the body the section 12.10 bracket's restore may
  /// stand, because a correctly bracketed function restores before it
  /// returns toward its caller.
  case floatingPoint(position: SourcePosition?, terminator: Bool)
}

/// One SIL basic block as control-flow evidence. Events remain in the
/// function's flat event vector; the range is this block's slice of that
/// vector. Successors are the labels named by the block terminator.
/// `exitsFunction` marks `return` and `throw`, the terminators through which
/// control reaches a caller. `stopsWithoutReturn` marks `unreachable`, which
/// ends the path without user execution and therefore cannot owe the restore
/// half of the floating-point contract; a successorless block with neither
/// property is malformed fallthrough and remains fail-closed evidence.
struct SILBasicBlock {
  var label: String
  var eventRange: Range<Int>
  var successors: [String]
  var exitsFunction: Bool
  var stopsWithoutReturn: Bool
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
  var basicBlocks: [SILBasicBlock] = []

  /// A C or assembly symbol: nothing Swift mangled it.
  public var isForeign: Bool { !(symbol.hasPrefix("$s") || symbol.hasPrefix("$e")) }

  /// A declaration of the compiler's Embedded Swift core library. Tarwin
  /// links no other library, but the compiler may leave core declarations
  /// body-less in one module's SIL even when it serializes many others. Such
  /// declarations are the only body-less Swift functions outside the analysed
  /// modules that may be assumed not to block: user-module manglings carry a
  /// decimal module-name length immediately after `$s`/`$e`, while core type
  /// abbreviations and explicit entities in the special `s` module do not.
  /// `Synchronization` is the one compiler-supplied supplementary module
  /// Tarwin admits to freestanding kernel code, and only its atomic symbols
  /// are assumed here: the Embedded Swift form lowers those without a runtime
  /// or a blocking primitive. A sleeping lock living in the same module would
  /// not inherit the assumption merely from the module name.
  public var isEmbeddedCoreLibrarySymbol: Bool {
    guard symbol.hasPrefix("$s") || symbol.hasPrefix("$e"), symbol.utf8.count > 2 else {
      return false
    }
    let utf8 = symbol.utf8
    let thirdIndex = utf8.index(utf8.startIndex, offsetBy: 2)
    let third = utf8[thirdIndex]
    if third == 0x73 || (third >= 0x41 && third <= 0x5A) { return true }
    return symbol.dropFirst(2).hasPrefix("15Synchronization") && symbol.contains("Atomic")
  }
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
  /// Stored-instance-field order of each struct declared in the analysed
  /// modules. SIL `struct` construction is positional in exactly this order;
  /// keeping it is what lets a `struct_extract` select the field it names
  /// rather than treating every multi-field aggregate as opaque.
  var structFields: [String: [String]] = [:]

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
    for (type, fields) in parser.structFields {
      if let existing = structFields[type], existing != fields {
        // Duplicate declarations are expected when a module is parsed more
        // than once, but differing field order cannot both be exact. Keep an
        // empty record as fail-closed ambiguity evidence rather than letting
        // the later module silently launder provenance through the wrong
        // field position.
        structFields[type] = []
      } else if structFields[type] == nil {
        structFields[type] = fields
      }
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
  var structFields: [String: [String]] = [:]

  init(text: String) { bytes = Array(text.utf8) }

  mutating func run() {
    var lines: [Line] = []
    var start = 0
    for index in bytes.indices where bytes[index] == 0x0A {
      lines.append(Line(bytes: bytes[start..<index]))
      start = index + 1
    }
    if start < bytes.count { lines.append(Line(bytes: bytes[start...])) }

    collectStructDeclarations(lines)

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

    // SSA block parameters are the phi nodes of SIL. A closure selected on
    // two control-flow edges reaches the consumer as one of these parameters,
    // not as a memory load. Discover the function's labels and explicit
    // branch operands before the emitting pass, then solve those phi facts
    // with the same instruction interpreter used for ordinary SSA values.
    // The emitting pass stays linear; only the small subset of functions that
    // actually has explicit branch operands pays for the bounded fixed-point
    // probe, and that probe is linear for each iteration.
    var bodyEnd = start + 1
    while bodyEnd < lines.count, !lines[bodyEnd].hasPrefix("} // end sil function") {
      bodyEnd += 1
    }

    var entryValues: [Int: SILValue] = [:]
    var blockParameters: [String: [(id: Int, noEscape: Bool)]] = [:]
    var nonEntryParameterNoEscape: [Int: Bool] = [:]
    var seenFirstBlock = false
    for lineIndex in (start + 1)..<bodyEnd {
      let text = lines[lineIndex].trimmed
      guard text.hasPrefix("bb"), let label = SILParser.basicBlockLabel(in: text) else { continue }
      let parameters = SILParser.blockParameters(in: text)
      blockParameters[label] = parameters
      if seenFirstBlock {
        for parameter in parameters { nonEntryParameterNoEscape[parameter.id] = parameter.noEscape }
      } else {
        for parameter in parameters {
          var value = SILValue(origin: .parameter, noEscape: parameter.noEscape)
          value.isDeclaredNonEscapingParameter = parameter.noEscape
          value.provenanceID = parameter.id
          entryValues[parameter.id] = value
        }
        seenFirstBlock = true
      }
    }

    var branchInputs: [Int: [SILBranchInput]] = [:]
    for lineIndex in (start + 1)..<bodyEnd {
      let text = lines[lineIndex].trimmed
      if text.isEmpty || text.hasPrefix("//") || text.hasPrefix("bb") { continue }
      let opcode = SILParser.opcode(in: text)
      if opcode == "br" || opcode == "cond_br" {
        for destination in SILParser.branchDestinations(in: text) {
          guard let parameters = blockParameters[destination.label] else { continue }
          for (position, argument) in destination.arguments.enumerated() where position < parameters.count {
            branchInputs[parameters[position].id, default: []].append(.value(argument))
          }
        }
      } else if opcode == "switch_enum" {
        let commentStart = text.find(" // ") ?? text.bytes.endIndex
        var opcodeEnd = text.bytes.startIndex
        while opcodeEnd < commentStart, text.bytes[opcodeEnd] != 0x20 { opcodeEnd += 1 }
        let typeStart = text.find(" : $", from: opcodeEnd) ?? commentStart
        guard let source = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first else {
          continue
        }
        for destination in SILParser.enumPayloadDestinations(in: text) {
          guard let parameters = blockParameters[destination], !parameters.isEmpty else { continue }
          for (position, parameter) in parameters.enumerated() {
            branchInputs[parameter.id, default: []].append(
              .enumPayload(source: source, position: position, count: parameters.count))
          }
        }
      }
    }

    var solvedBlockParameters: [Int: SILValue] = [:]
    if !branchInputs.isEmpty {
      for parameterID in branchInputs.keys {
        var bottom = SILValue(
          origin: .unknown, noEscape: nonEntryParameterNoEscape[parameterID] ?? false)
        bottom.possibleOrigins = []
        solvedBlockParameters[parameterID] = bottom
      }
      var unstable = false
      for _ in 0..<8 {
        var probeValues = entryValues
        for (id, value) in solvedBlockParameters { probeValues[id] = value }
        var probe = SILFunction(
          symbol: symbol, name: name, attributes: attributes, semantics: semantics,
          position: position, hasBody: true)
        var probeMemoryBases: [Int: SILMemoryLocation] = [:]
        var probeMemoryContents: [SILMemoryLocation: SILMemoryContent] = [:]
        for lineIndex in (start + 1)..<bodyEnd {
          let text = lines[lineIndex].trimmed
          if text.isEmpty || text.hasPrefix("//") || text.hasPrefix("bb") { continue }
          instruction(
            text, into: &probe, values: &probeValues, memoryBases: &probeMemoryBases,
            memoryContents: &probeMemoryContents, recordEvents: false)
        }

        unstable = false
        for parameterID in branchInputs.keys.sorted() {
          var merged: SILValue?
          for branchInput in branchInputs[parameterID] ?? [] {
            let input: SILValue
            switch branchInput {
            case .value(let inputID):
              input = probeValues[inputID] ?? SILValue(origin: .unknown, noEscape: false)
            case .enumPayload(let sourceID, let position, let count):
              if let elements = probeValues[sourceID]?.elements, elements.count == 1 {
                let payload = elements[0]
                if count > 1 {
                  if let payloadElements = payload.elements, payloadElements.count == count {
                    input = payloadElements[position]
                  } else {
                    input = SILValue(origin: .unknown, noEscape: false)
                  }
                } else {
                  input = payload
                }
              } else {
                input = SILValue(origin: .unknown, noEscape: false)
              }
            }
            merged = merged.map { mergedSILBranchInput($0, input) } ?? input
          }
          var next = merged ?? SILValue(origin: .unknown, noEscape: false)
          next.noEscape = next.noEscape || (nonEntryParameterNoEscape[parameterID] ?? false)
          if next != solvedBlockParameters[parameterID] {
            solvedBlockParameters[parameterID] = next
            unstable = true
          }
        }
        if !unstable { break }
      }
      if unstable {
        // The lattice of possible origins is finite, so reaching the bound
        // means cyclic provenance did not stabilize. Keep every alternative
        // already found beside explicit opaque evidence rather than trusting
        // a partly solved cycle.
        for parameterID in branchInputs.keys.sorted() {
          guard let current = solvedBlockParameters[parameterID] else { continue }
          var opaque = SILValue(origin: .unknown, noEscape: current.noEscape)
          opaque.isFunctionValue = current.isFunctionValue
          solvedBlockParameters[parameterID] = mergedSILValue(opaque, current)
        }
      }
    }

    var values: [Int: SILValue] = [:]
    // Local memory is part of closure provenance. A non-escaping closure is
    // commonly formed once, stored in a stack slot and loaded at the call;
    // losing it there would silently exempt its body from the rule for a
    // closure handed to @AnyContext code. This is deliberately single-slot
    // dataflow: stores that may reach the same load form a bounded set of
    // provenance alternatives, and an address the parser cannot prove local
    // has no fact.
    var memoryBases: [Int: SILMemoryLocation] = [:]
    var memoryContents: [SILMemoryLocation: SILMemoryContent] = [:]
    var index = start + 1
    var firstBlock = true
    var blockLabel: String?
    var blockStart = 0
    var blockSuccessors: [String] = []
    var blockExitsFunction = false
    var blockStopsWithoutReturn = false

    func closeBlock(end: Int) {
      guard let label = blockLabel else { return }
      result.basicBlocks.append(
        SILBasicBlock(
          label: label, eventRange: blockStart..<end, successors: blockSuccessors,
          exitsFunction: blockExitsFunction, stopsWithoutReturn: blockStopsWithoutReturn))
      blockLabel = nil
    }

    while index < lines.count {
      let raw = lines[index]
      if raw.hasPrefix("} // end sil function") { break }
      let text = raw.trimmed
      index += 1
      if text.isEmpty || text.hasPrefix("//") { continue }
      if text.hasPrefix("bb") {
        closeBlock(end: result.events.count)
        blockLabel = SILParser.basicBlockLabel(in: text)
        blockStart = result.events.count
        blockSuccessors = []
        blockExitsFunction = false
        blockStopsWithoutReturn = false
        if SILParser.mentionsFloatingPoint(text) {
          result.events.append(.floatingPoint(position: result.position, terminator: false))
        }
        if firstBlock {
          for parameter in SILParser.blockParameters(in: text) {
            values[parameter.id] = entryValues[parameter.id]
              ?? SILValue(origin: .parameter, noEscape: parameter.noEscape)
          }
          firstBlock = false
        } else {
          for parameter in SILParser.blockParameters(in: text) {
            var value = solvedBlockParameters[parameter.id]
              ?? SILValue(origin: .unknown, noEscape: parameter.noEscape)
            value.noEscape = value.noEscape || parameter.noEscape
            values[parameter.id] = value
          }
        }
        continue
      }
      let opcode = SILParser.opcode(in: text)
      if SILParser.transfersControl(opcode) {
        blockSuccessors = SILParser.basicBlockReferences(in: text)
      }
      if opcode == "return" || opcode == "throw" {
        blockExitsFunction = true
      }
      if opcode == "unreachable" {
        blockStopsWithoutReturn = true
      }
      instruction(
        text, into: &result, values: &values, memoryBases: &memoryBases,
        memoryContents: &memoryContents)
    }
    closeBlock(end: result.events.count)
    functions.append(result)
    return index + 1
  }

  /// The opcode of an instruction, skipping an SSA result assignment.
  static func opcode(in line: Line) -> String {
    var cursor = line.bytes.startIndex
    if let equals = line.find(" = "),
      line.bytes[cursor] == 0x25 || line.bytes[cursor] == 0x28
    {
      cursor = equals + 3
    }
    var end = cursor
    while end < line.bytes.endIndex, line.bytes[end] != 0x20 { end += 1 }
    var opcode = line.string(cursor..<end)
    // Zero-operand terminators carry their debug location after a comma
    // without an intervening operand (`unreachable, loc ...`).
    if opcode.hasSuffix(",") { opcode.removeLast() }
    return opcode
  }

  /// The label of `bbN` or `bbN(parameters):`.
  static func basicBlockLabel(in line: Line) -> String? {
    guard line.hasPrefix("bb") else { return nil }
    var end = line.bytes.startIndex + 2
    while end < line.bytes.endIndex, isIdentifierByte(line.bytes[end]) { end += 1 }
    guard end > line.bytes.startIndex + 2 else { return nil }
    return line.string(line.bytes.startIndex..<end)
  }

  /// Whether the opcode is a terminator whose target labels matter to a
  /// control-flow proof. `try_apply` is both an application and such a
  /// terminator; the context checks consume its apply event while the
  /// control-flow checks consume its normal and error edges.
  static func transfersControl(_ opcode: String) -> Bool {
    switch opcode {
    case "br", "cond_br", "switch_enum", "switch_enum_addr", "switch_value",
      "dynamic_method_br", "checked_cast_br", "checked_cast_addr_br", "try_apply":
      return true
    default:
      return false
    }
  }

  /// Basic-block labels referenced by a terminator, in the order printed,
  /// together with their byte ranges. Labels in SIL are numeric `bbN` tokens;
  /// restricting the scan to that shape keeps type and identifier text from
  /// becoming control flow.
  static func basicBlockReferenceRanges(in line: Line) -> [(label: String, range: Range<Int>)] {
    var result: [(label: String, range: Range<Int>)] = []
    let end = line.find(" // ") ?? line.bytes.endIndex
    var cursor = line.bytes.startIndex
    while cursor + 2 < end {
      guard line.bytes[cursor] == 0x62, line.bytes[cursor + 1] == 0x62,
        line.bytes[cursor + 2] >= 0x30, line.bytes[cursor + 2] <= 0x39
      else {
        cursor += 1
        continue
      }
      if cursor > line.bytes.startIndex {
        let before = line.bytes[cursor - 1]
        if isIdentifierByte(before) || before == 0x25 || before == 0x24 {
          cursor += 1
          continue
        }
      }
      var targetEnd = cursor + 2
      while targetEnd < end, line.bytes[targetEnd] >= 0x30, line.bytes[targetEnd] <= 0x39 {
        targetEnd += 1
      }
      if targetEnd < end, isIdentifierByte(line.bytes[targetEnd]) {
        cursor = targetEnd + 1
        continue
      }
      result.append((label: line.string(cursor..<targetEnd), range: cursor..<targetEnd))
      cursor = targetEnd
    }
    return result
  }

  /// Distinct basic-block labels referenced by a terminator, in the order printed.
  static func basicBlockReferences(in line: Line) -> [String] {
    var result: [String] = []
    for reference in basicBlockReferenceRanges(in: line) where !result.contains(reference.label) {
      result.append(reference.label)
    }
    return result
  }

  /// Explicit destination operands of a `br` or `cond_br`. SIL prints the
  /// operand vector immediately after its destination label, for example
  /// `br bb2(%4 : $T)`. Parentheses inside a parameter type are balanced;
  /// SSA identifiers are the only percent-number tokens in that vector.
  static func branchDestinations(in line: Line) -> [(label: String, arguments: [Int])] {
    basicBlockReferenceRanges(in: line).map { reference in
      var cursor = reference.range.upperBound
      while cursor < line.bytes.endIndex, line.bytes[cursor] == 0x20 { cursor += 1 }
      guard cursor < line.bytes.endIndex, line.bytes[cursor] == 0x28 else {
        return (label: reference.label, arguments: [])
      }
      let argumentsStart = cursor
      var depth = 0
      var end = cursor
      while end < line.bytes.endIndex {
        if line.bytes[end] == 0x28 {
          depth += 1
        } else if line.bytes[end] == 0x29 {
          depth -= 1
          if depth == 0 {
            end += 1
            break
          }
        }
        end += 1
      }
      return (
        label: reference.label,
        arguments: SILParser.valueIDs(in: line, from: argumentsStart, to: end)
      )
    }
  }

  /// Destinations of `switch_enum` cases that can carry the enum payload.
  /// A `default` edge carries no destructured payload; ordinary case edges do.
  /// Whether a particular case has a payload is decided by the destination
  /// block's own parameter list, which the caller knows from the printed SIL.
  static func enumPayloadDestinations(in line: Line) -> [String] {
    var result: [String] = []
    for reference in basicBlockReferenceRanges(in: line) {
      var end = reference.range.lowerBound
      while end > line.bytes.startIndex,
        line.bytes[end - 1] == 0x20 || line.bytes[end - 1] == 0x09
      {
        end -= 1
      }
      var start = end
      while start > line.bytes.startIndex, isIdentifierByte(line.bytes[start - 1]) {
        start -= 1
      }
      guard line.string(start..<end) != "default" else { continue }
      result.append(reference.label)
    }
    return result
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

  /// Entry-block parameters and whether each one's own SIL type says that it
  /// cannot escape. Splitting on every comma would mistake commas inside a
  /// tuple or generic function type for parameter separators, so the scan
  /// carries the nesting depth of the type syntax. The closing parenthesis at
  /// zero depth is the end of the basic block's parameter list.
  static func blockParameters(in line: Line) -> [(id: Int, noEscape: Bool)] {
    guard let open = line.find("(") else { return [] }
    var result: [(id: Int, noEscape: Bool)] = []
    var cursor = open + 1
    while cursor < line.bytes.endIndex {
      while cursor < line.bytes.endIndex, line.bytes[cursor] == 0x20 { cursor += 1 }
      guard cursor < line.bytes.endIndex, line.bytes[cursor] == 0x25 else { break }
      var id = 0
      var cursorAfterID = cursor + 1
      var anyDigit = false
      while cursorAfterID < line.bytes.endIndex, line.bytes[cursorAfterID] >= 0x30,
        line.bytes[cursorAfterID] <= 0x39
      {
        id = id * 10 + Int(line.bytes[cursorAfterID] - 0x30)
        cursorAfterID += 1
        anyDigit = true
      }
      guard anyDigit else { break }

      var end = cursorAfterID
      var parentheses = 0
      var angles = 0
      var squares = 0
      while end < line.bytes.endIndex {
        let byte = line.bytes[end]
        if byte == 0x2C, parentheses == 0, angles == 0, squares == 0 { break }
        if byte == 0x29 {
          if parentheses == 0 { break }
          parentheses -= 1
        } else if byte == 0x28 {
          parentheses += 1
        } else if byte == 0x3C {
          angles += 1
        } else if byte == 0x3E, angles > 0,
          end == line.bytes.startIndex || line.bytes[end - 1] != 0x2D
        {
          angles -= 1
        } else if byte == 0x5B {
          squares += 1
        } else if byte == 0x5D, squares > 0 {
          squares -= 1
        }
        end += 1
      }
      let typeText = line.string(cursorAfterID..<end)
      result.append((id: id, noEscape: typeText.contains("@noescape")))
      cursor = end
      guard cursor < line.bytes.endIndex, line.bytes[cursor] == 0x2C else { break }
      cursor += 1
    }
    return result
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

  /// Opcodes whose use of a memory operand is either the local access the
  /// dataflow understands or a non-escaping projection/debug use. Every other
  /// use of a local address invalidates the slot's provenance: the parser can
  /// no longer prove that nothing writes through the escaped address.
  static func isLocalMemoryAccessOpcode(_ opcode: String) -> Bool {
    switch opcode {
    case "alloc_stack", "alloc_box", "project_box", "store", "store_borrow", "assign", "load",
      "load_borrow", "copy_addr", "explicit_copy_addr", "begin_access", "end_access",
      "begin_unpaired_access",
      "end_unpaired_access", "destroy_addr", "dealloc_stack", "unchecked_addr_cast",
      "copy_value", "begin_borrow", "end_borrow", "move_value", "mark_dependence",
      "explicit_copy_value", "borrowed", "debug_value", "debug_value_addr",
      "struct_element_addr", "tuple_element_addr", "index_addr",
      "init_enum_data_addr", "inject_enum_addr", "unchecked_take_enum_data_addr",
      "unchecked_inplace_enum_data_addr", "mark_uninitialized", "extend_lifetime",
      "fix_lifetime", "ignored_use", "mark_unresolved_non_copyable_value",
      "copyable_to_moveonlywrapper", "copyable_to_moveonlywrapper_addr",
      "moveonlywrapper_to_copyable_addr", "moveonlywrapper_to_copyable",
      "drop_deinit", "dealloc_box":
      return true
    default:
      return false
    }
  }

  private func instruction(
    _ text: Line, into function: inout SILFunction, values: inout [Int: SILValue],
    memoryBases: inout [Int: SILMemoryLocation],
    memoryContents: inout [SILMemoryLocation: SILMemoryContent],
    recordEvents: Bool = true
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
    if recordEvents, !isLiteral, SILParser.mentionsFloatingPoint(text) {
      function.events.append(
        .floatingPoint(
          position: position ?? function.position,
          terminator: opcode == "return" || opcode == "throw"))
    }
    let commentStart = isLiteral ? text.bytes.endIndex : (text.find(" // ") ?? text.bytes.endIndex)
    let typeStart = text.find(" : $", from: opcodeEnd) ?? commentStart

    func define(_ input: SILValue, for result: Int) {
      var value = input
      value.provenanceID = result
      values[result] = value
    }
    func define(_ input: SILValue) {
      for id in results { define(input, for: id) }
    }
    /// The decimal positional index after the last comma of an extract
    /// instruction, or nil when the spelling is not the exact positional form.
    func trailingPositionalIndex() -> Int? {
      // `, loc` is debug information rather than another operand. Stop there:
      // tuple element types can themselves contain commas, but the last comma
      // before `loc` is the exact positional index separator.
      let end = text.find(", loc ", from: opcodeEnd) ?? commentStart
      var comma: Int?
      var cursor = opcodeEnd
      while cursor < end {
        if text.bytes[cursor] == 0x2C { comma = cursor }
        cursor += 1
      }
      guard let mark = comma else { return nil }
      cursor = mark + 1
      while cursor < end, text.bytes[cursor] == 0x20 { cursor += 1 }
      var value = 0
      var any = false
      while cursor < end, text.bytes[cursor] >= 0x30, text.bytes[cursor] <= 0x39 {
        value = value * 10 + Int(text.bytes[cursor] - 0x30)
        cursor += 1
        any = true
      }
      return any ? value : nil
    }
    /// Whether the pointee type spelled by a `load` is itself a noescape
    /// function type. The attribute may occur inside a tuple or struct pointee
    /// type without making the aggregate a function value, so this deliberately
    /// recognizes it only at the root immediately after `$*`.
    func loadedPointeeIsNoEscapeFunction() -> Bool {
      guard let marker = text.find(" : $*", from: opcodeEnd) else { return false }
      let typeStart = marker + 5
      return text.find("@noescape", from: typeStart) == typeStart
    }

    func operand() -> SILValue {
      guard let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first else {
        return SILValue(origin: .unknown, noEscape: false)
      }
      return values[id] ?? SILValue(origin: .unknown, noEscape: false)
    }
    func memoryBase(of id: Int) -> SILMemoryLocation? {
      if let base = memoryBases[id] { return base }
      let root = SILMemoryLocation(root: id)
      return memoryContents[root] != nil ? root : nil
    }
    /// If this instruction's first operand is a local address, make every
    /// result an alias of the same slot. Access operations and address-carrying
    /// ownership operations share this path; value-carrying operations simply
    /// find no memory base and only use the ordinary SSA alias above.
    func propagateMemoryAlias() {
      guard let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      else { return }
      for result in results { memoryBases[result] = base }
    }

    func opaqueMemoryContent(_ existing: SILMemoryContent) -> SILMemoryContent {
      switch existing {
      case .uninitialized, .unknown:
        return .unknown
      case .value(let value):
        var opaque = SILValue(origin: .unknown, noEscape: value.noEscape)
        opaque.isFunctionValue = value.isFunctionValue
        return .value(mergedSILValue(value, opaque))
      }
    }

    func mergeOpaqueMemory(at location: SILMemoryLocation) {
      memoryContents[location] = opaqueMemoryContent(memoryContents[location] ?? .uninitialized)
    }

    func invalidateMemory(root: Int) {
      for location in Array(memoryContents.keys) where location.root == root {
        memoryContents[location] = .unknown
      }
    }

    func projectedValue(_ value: SILValue, projection: [Int]) -> SILValue? {
      var result = value
      for element in projection {
        guard let elements = result.elements, element >= 0, element < elements.count else {
          return nil
        }
        result = elements[element]
      }
      return result
    }

    /// Merge a stored value and every exact aggregate element it carries into
    /// the corresponding memory locations. Element facts are stored eagerly so
    /// a later overwrite of the aggregate root cannot leave stale child
    /// provenance behind; the overwrite path below invalidates or replaces
    /// every overlapping child before this seeding runs.
    func seedMemory(at location: SILMemoryLocation, source: SILValue) {
      memoryContents[location] = mergedSILMemoryStore(
        memoryContents[location] ?? .uninitialized, source: source)
      if let elements = source.elements {
        for (index, element) in elements.enumerated() {
          seedMemory(at: location.projected(index), source: element)
        }
      }
    }

    /// Whether the exact value at `location` is supplied by the aggregate
    /// `source` stored at `root`. Such a child does not need separate opaque
    /// overwrite evidence: seeding merges the exact new value with any value
    /// that may reach the join from another control-flow path.
    func suppliedByAggregate(
      _ location: SILMemoryLocation, root: SILMemoryLocation, source: SILValue
    ) -> Bool {
      guard location.root == root.root, root.contains(location),
        location.projection.count > root.projection.count
      else { return false }
      let relative = Array(location.projection[root.projection.count...])
      return projectedValue(source, projection: relative) != nil
    }

    /// Merge one store into an exact location. Overlapping ancestors become
    /// conservative alternatives because their old whole-aggregate value is no
    /// longer necessarily the value in memory. Overlapping descendants are
    /// overwritten too; scalar stores make them opaque, while aggregate stores
    /// replace the exact positions their elements name.
    func storeMemory(_ source: SILValue, to destination: SILMemoryLocation) {
      for location in Array(memoryContents.keys)
      where location.root == destination.root && location != destination
        && (destination.contains(location) || location.contains(destination))
      {
        if destination.contains(location),
          suppliedByAggregate(location, root: destination, source: source)
        {
          continue
        }
        mergeOpaqueMemory(at: location)
      }
      seedMemory(at: destination, source: source)
    }

    /// Destroy only the addressed object. Exact projections keep sibling
    /// fields live; ancestors are overlapped by the destruction and therefore
    /// lose exact whole-aggregate provenance.
    func destroyMemory(at location: SILMemoryLocation) {
      for child in Array(memoryContents.keys)
      where child.root == location.root && child != location && location.contains(child)
      {
        memoryContents.removeValue(forKey: child)
      }
      memoryContents[location] = .uninitialized
      for ancestor in Array(memoryContents.keys)
      where ancestor.root == location.root && ancestor != location && ancestor.contains(location)
      {
        mergeOpaqueMemory(at: ancestor)
      }
    }

    // A local address passed anywhere the dataflow does not understand may be
    // stored elsewhere and written later. Conservatively forget every slot in
    // that allocation before interpreting this instruction. Reads and
    // projections in the whitelist cannot perform such a write by themselves.
    if !SILParser.isLocalMemoryAccessOpcode(opcode) {
      for id in SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart) {
        if let base = memoryBase(of: id) { invalidateMemory(root: base.root) }
      }
    }

    switch opcode {
    case "function_ref", "dynamic_function_ref", "prev_dynamic_function_ref":
      guard let at = text.find("@", from: opcodeEnd) else { return }
      var end = at + 1
      while end < text.bytes.endIndex, text.bytes[end] != 0x20 { end += 1 }
      let symbol = text.string((at + 1)..<end)
      define(SILValue(origin: .function(symbol), noEscape: false))
      if recordEvents {
        function.events.append(.reference(symbol: symbol, position: position))
      }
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
    case "alloc_stack", "alloc_box":
      // A local cell starts uninitialized. Its key being present is what
      // makes the storage local; its unknown value is what keeps an early
      // load from acquiring provenance. For `alloc_box` the first result is
      // the box reference rather than the stored-value address, but treating
      // it as an alias is deliberate: if the reference escapes, the cell can
      // be projected and written elsewhere, so the escape rule must apply.
      for result in results {
        let location = SILMemoryLocation(root: result)
        memoryBases[result] = location
        memoryContents[location] = .uninitialized
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "project_box":
      // A local box reference and the address projected from it denote the
      // same mutable cell. Uses of either one therefore participate in the
      // same escape invalidation and store/load provenance as a stack slot.
      propagateMemoryAlias()
      define(SILValue(origin: .unknown, noEscape: false))
    case "store", "store_borrow", "assign":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      if ids.count >= 2, let destination = memoryBase(of: ids[1]) {
        if let escaped = memoryBase(of: ids[0]) { invalidateMemory(root: escaped.root) }
        let source = values[ids[0]] ?? SILValue(origin: .unknown, noEscape: false)
        // A second store through another control-flow path may reach the same
        // later load. Merge the bounded provenance alternatives; an unknown in
        // either input remains fail-closed evidence rather than being forgotten.
        storeMemory(source, to: destination)
        if opcode == "store_borrow" {
          // `store_borrow` yields the borrowed destination address as its
          // result, and correct uses of the storage go through that result
          // rather than the allocation's original address.
          for result in results { memoryBases[result] = destination }
        }
      }
    case "load", "load_borrow":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      var value = SILValue(origin: .unknown, noEscape: false)
      if let address = ids.first, let base = memoryBase(of: address) {
        if case .some(.value(let stored)) = memoryContents[base] {
          value = stored
        } else if memoryContents[base] == nil, !base.projection.isEmpty {
          // A projected field is often never stored independently: the whole
          // aggregate was stored once, after which SIL loads one element
          // address. Reconstruct that exact projection from the nearest
          // provenance-bearing ancestor. An explicit unknown/uninitialized
          // fact at the requested location is newer overwrite evidence and
          // deliberately blocks this fallback.
          var ancestorLength = base.projection.count - 1
          while ancestorLength >= 0 {
            var ancestor = base
            ancestor.projection = Array(base.projection.prefix(ancestorLength))
            if case .some(.value(let stored)) = memoryContents[ancestor] {
              let suffix = Array(base.projection.suffix(base.projection.count - ancestorLength))
              if let projected = projectedValue(stored, projection: suffix) {
                value = projected
                break
              }
            }
            ancestorLength -= 1
          }
        }
      }
      // Even when provenance is unknown, the loaded type still says whether
      // the value is non-escaping. Keeping that fact separate is what lets the
      // context check refuse a closure it cannot name instead of losing it.
      value.noEscape = value.noEscape || loadedPointeeIsNoEscapeFunction()
      define(value)
    case "copy_addr", "explicit_copy_addr":
      // `explicit_copy_addr` is the ownership-checking spelling of the same
      // memory copy; the move-only distinction does not change provenance.
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      if ids.count >= 2 {
        let source = memoryBase(of: ids[0])
        let destination = memoryBase(of: ids[1])
        if let destination {
          // Copying memory copies the whole addressed object, including exact
          // child slots. Snapshot the source facts first because overlapping
          // source and destination roots must not turn the copy into a mutation
          // of the array being copied. A source outside the local model is
          // opaque memory and therefore contributes an unknown alternative.
          let sourceFacts = source.map { root in
            Array(memoryContents).filter { root.contains($0.key) }
          } ?? []
          switch source.map({ memoryContents[$0] ?? .unknown }) ?? .unknown {
          case .value(let sourceValue):
            storeMemory(sourceValue, to: destination)
          case .uninitialized, .unknown:
            // A copy on one control-flow path does not erase a provenance-bearing
            // value that reaches the same join on another path. Keep that value
            // as an alternative beside the opaque copied bytes.
            mergeOpaqueMemory(at: destination)
          }
          if let source {
            for (sourceLocation, content) in sourceFacts where sourceLocation != source {
              var target = destination
              target.projection.append(
                contentsOf: sourceLocation.projection.dropFirst(source.projection.count))
              switch content {
              case .value(let copied):
                seedMemory(at: target, source: copied)
              case .uninitialized, .unknown:
                mergeOpaqueMemory(at: target)
              }
            }
          }
        }
        // `[take]` is a move out of the source address. Even when the copy's
        // destination is outside the local model, the source no longer carries
        // its old exact contents after this instruction.
        if text.find("[take]", from: opcodeEnd) != nil, let source {
          destroyMemory(at: source)
        }
      }
    case "tuple", "struct":
      // Positional aggregate construction. Scalar fields carry unknown
      // provenance; function-typed fields keep the exact SSA value written
      // there. The aggregate itself is deliberately not a function origin.
      var value = SILValue(origin: .unknown, noEscape: false)
      value.elements = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).map {
        values[$0] ?? SILValue(origin: .unknown, noEscape: false)
      }
      define(value)
    case "destructure_tuple", "destructure_struct":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      guard let sourceID = ids.first,
        let elements = values[sourceID]?.elements, elements.count == results.count
      else {
        define(SILValue(origin: .unknown, noEscape: false))
        return
      }
      for (result, element) in zip(results, elements) { define(element, for: result) }
    case "tuple_extract":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      var value = SILValue(origin: .unknown, noEscape: false)
      if let sourceID = ids.first, let index = trailingPositionalIndex(),
        let elements = values[sourceID]?.elements, index >= 0, index < elements.count
      {
        value = elements[index]
      }
      value.noEscape = value.noEscape || text.find("@noescape", from: opcodeEnd) != nil
      define(value)
    case "unchecked_enum_data":
      // The payload of an exactly constructed enum is already positional
      // provenance. A case-checked extraction selects that payload; it does
      // not union it with any other case or field.
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      var value = SILValue(origin: .unknown, noEscape: false)
      if let sourceID = ids.first, let elements = values[sourceID]?.elements,
        elements.count == 1
      {
        value = elements[0]
      }
      define(value)
    case "struct_extract":
      // `struct` construction operands are in stored-instance-field order.
      // The declaration prepass records that order, so a named extraction can
      // select exactly the element it denotes. Unknown or ambiguous nominal
      // layout remains opaque rather than guessing by operand order.
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      var value = SILValue(origin: .unknown, noEscape: false)
      if let sourceID = ids.first, let elements = values[sourceID]?.elements {
        if let field = structFieldIndex(in: text), field < elements.count {
          value = elements[field]
        } else if elements.count == 1 {
          // A one-field struct has only one value a field extraction can
          // denote even when the fragment omits the nominal declaration.
          value = elements[0]
        }
      }
      define(value)
    case "begin_access", "begin_unpaired_access", "unchecked_addr_cast", "struct_element_addr",
      "tuple_element_addr", "index_addr":
      // Static element projections name exact child slots. Dynamic indices
      // and projections of undeclared resilient layouts conservatively alias
      // the whole object rather than inventing an element position.
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        var target = base
        if opcode == "struct_element_addr", let field = structFieldIndex(in: text) {
          target = base.projected(field)
        } else if opcode == "tuple_element_addr", let field = trailingPositionalIndex() {
          target = base.projected(field)
        }
        for result in results { memoryBases[result] = target }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "destroy_addr":
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        destroyMemory(at: base)
      }
    case "dealloc_stack", "dealloc_box":
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        for location in Array(memoryContents.keys) where location.root == base.root {
          memoryContents.removeValue(forKey: location)
        }
        for ssa in Array(memoryBases.keys)
        where memoryBases[ssa]?.root == base.root
        {
          memoryBases.removeValue(forKey: ssa)
        }
      }
    // Ownership and borrow operations do not change what an SSA value is.
    // They are aliases, so a direct callee remains direct through them. When
    // they carry an address, they alias its local slot as well.
    // `mark_uninitialized` joins this family deliberately: it is how SIL
    // names the self storage of an initializer or a captured variable's box
    // before definite initialization, never a write through it. Treating the
    // use as an escape would destroy member provenance inside every
    // initializer the proof reads. The noncopyable-ownership markers and the
    // move-only wrapper conversions are the same kind of annotation: they
    // rename the value or the address for the ownership checker without
    // moving, copying or writing anything, and they appear around nearly
    // every noncopyable kernel primitive in compiled output.
    case "copy_value", "begin_borrow", "move_value", "mark_dependence", "explicit_copy_value",
      "borrowed", "mark_uninitialized", "mark_unresolved_non_copyable_value",
      "copyable_to_moveonlywrapper", "copyable_to_moveonlywrapper_addr",
      "moveonlywrapper_to_copyable_addr", "moveonlywrapper_to_copyable", "drop_deinit":
      propagateMemoryAlias()
      define(operand())
    // These operations create or convert a function value. Its origin remains
    // useful for checking a non-escaping closure where it is written, but an
    // apply of the value itself is no longer a direct call under KC-021.
    case "thin_to_thick_function", "thick_to_thin_function", "convert_function",
      "convert_escape_to_noescape", "copy_block", "copy_block_without_escaping",
      "differentiable_function", "linear_function", "differentiable_function_extract",
      "linear_function_extract":
      var value = operand()
      value.isFunctionValue = true
      // Conversion instructions print their destination type after `to`.
      // Only that type's `@noescape` is a fact about the result: scanning the
      // whole instruction would confuse a non-escaping input or capture type
      // with an escaping result. Other conversions preserve the operand's bit.
      if opcode == "convert_escape_to_noescape" || text.find("[on_stack]", from: opcodeEnd) != nil {
        value.noEscape = true
      } else if let marker = text.find(" to $", from: opcodeEnd) {
        let typeEnd = text.find(", loc", from: marker) ?? commentStart
        if let noEscape = text.find("@noescape", from: marker), noEscape < typeEnd {
          value.noEscape = true
        }
      }
      define(value)
    case "partial_apply":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      guard let calleeID = ids.first else { return }
      var value = values[calleeID] ?? SILValue(origin: .unknown, noEscape: false)
      // The captures are the parenthesized operands after the callee. They
      // are semantic inputs of the function value: in particular a
      // reabstraction thunk captures the closure it will reinvoke.
      var open = typeStart
      while open > opcodeEnd, text.bytes[open - 1] != 0x28 { open -= 1 }
      value.captures = SILParser.valueIDs(in: text, from: open, to: typeStart).map {
        values[$0] ?? SILValue(origin: .unknown, noEscape: false)
      }
      value.isFunctionValue = true
      // The partial application is a new compiler-formed function object,
      // not representationally the parameter itself. Even when it captures a
      // declared non-escaping parameter, applying it first enters a thunk
      // whose treatment of that capture is outside the caller-side proof.
      value.isDeclaredNonEscapingParameter = false
      if text.find("@noescape", from: opcodeEnd) != nil || text.find("[on_stack]", from: opcodeEnd) != nil
      {
        value.noEscape = true
      }
      define(value)
    case "select_enum", "select_enum_addr", "select_value":
      // The first SSA operand is the scrutinized value; every later SSA
      // operand is an alternative the instruction may select. Unlike the
      // instructions above, the first ` : $` is the scrutinee's type rather
      // than the end of the operand list, so scan to the debug location (or
      // trailing comment) instead. Exactly as at a branch phi, the result is
      // the bounded union of the alternatives because any selected arm may
      // execute. An alternative whose provenance is opaque contributes that
      // unknown alternative to the merge; it is not dropped merely because
      // another alternative is exact.
      let operandEnd = text.find(", loc", from: opcodeEnd) ?? commentStart
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: operandEnd)
      var selected: SILValue?
      for id in ids.dropFirst() {
        let alternative = values[id] ?? SILValue(origin: .unknown, noEscape: false)
        selected = selected.map { mergedSILValue($0, alternative) } ?? alternative
      }
      if var value = selected {
        value.noEscape = value.noEscape || text.find("@noescape", from: opcodeEnd) != nil
        define(value)
      } else {
        define(SILValue(origin: .unknown, noEscape: false))
      }
    case "apply", "try_apply", "begin_apply":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      guard let calleeID = ids.first else { return }
      // The argument list is the last parenthesized group before the type.
      var open = typeStart
      while open > opcodeEnd, text.bytes[open - 1] != 0x28 { open -= 1 }
      let arguments = SILParser.valueIDs(in: text, from: open, to: typeStart).map {
        values[$0] ?? SILValue(origin: .unknown, noEscape: false)
      }
      var callee = values[calleeID] ?? SILValue(origin: .unknown, noEscape: false)
      if callee.isFunctionValue {
        var indirect = SILValue(origin: .unknown, noEscape: callee.noEscape)
        indirect.isDeclaredNonEscapingParameter = callee.isDeclaredNonEscapingParameter
        indirect.indirectOrigin = callee.origin
        indirect.possibleOrigins = callee.possibleOrigins ?? [callee.origin]
        indirect.captures = callee.captures
        callee = indirect
      }
      if recordEvents {
        function.events.append(
          .apply(
            callee: callee,
            arguments: arguments, position: position))
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "init_enum_data_addr":
      // The result is the exact address of the payload storage inside the
      // enum allocation: a static child projection, exactly as a stored
      // struct field is. Initializing payload storage is only defined on an
      // enum whose previous contents are gone, so every fact the allocation
      // carried is destruction evidence rather than a value the new payload
      // could still hold. The payload slot itself starts uninitialized; the
      // store that necessarily follows writes through the projected address.
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        destroyMemory(at: base)
        let payload = base.projected(0)
        memoryContents[payload] = .uninitialized
        for result in results { memoryBases[result] = payload }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "unchecked_inplace_enum_data_addr", "unchecked_take_enum_data_addr":
      // Both reads project the same payload child slot; the take form is
      // destructive but the taken payload remains readable through the result
      // address — that read is the move — so the child facts are deliberately
      // preserved either way. The whole-enum fact needs no invalidation for
      // the take: a whole-enum load after it is undefined rather than a
      // defined read of stale provenance, so every defined execution that
      // still reads the root took a path where the take did not happen.
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        let payload = base.projected(0)
        for result in results { memoryBases[result] = payload }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "enum", "inject_enum_addr":
      if recordEvents,
        text.find("#KernelAllocationContext.sleepable!enumelt", from: opcodeEnd) != nil
      {
        function.events.append(.sleepingFlags(position: position))
      }
      var value = SILValue(origin: .unknown, noEscape: false)
      if opcode == "enum",
        let payloadID = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first
      {
        // A payload enum is a sum container. The one positional payload is
        // retained so a `switch_enum` edge can hand exactly that value to the
        // destination block parameter; the enum itself remains no function
        // origin. No-payload cases carry an empty container shape.
        value.elements = [values[payloadID] ?? SILValue(origin: .unknown, noEscape: false)]
      } else if opcode == "enum" {
        value.elements = []
      } else {
        // `inject_enum_addr` writes the tag of an enum built in place: the
        // payload was already stored through the address `init_enum_data_addr`
        // projected, and the injection is what makes the whole enum a value.
        // Seeding the root with exactly that payload is what lets a later
        // whole-enum load or a destructive take hand the closure written
        // there to the context proof instead of losing it inside memory the
        // SSA graph never names. A case without payload storage leaves the
        // slot without facts; an opaque single element is the fail-closed
        // shape because the fragment does not state which cases carry one.
        if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
          let base = memoryBase(of: id)
        {
          var injected = SILValue(origin: .unknown, noEscape: false)
          if case .some(.value(let payload)) = memoryContents[base.projected(0)] {
            injected.elements = [payload]
          } else {
            injected.elements = [SILValue(origin: .unknown, noEscape: false)]
          }
          storeMemory(injected, to: base)
        }
      }
      define(value)
    default:
      define(SILValue(origin: .unknown, noEscape: false))
    }
  }

  /// Collect the stored-instance-field order of every struct declaration in
  /// the module before interpreting functions. Textual SIL prints nominal
  /// declarations ahead of uses in compiler output, but declarations in test
  /// fragments and concatenated modules are not required to be ordered; the
  /// declarations are small compared with the function stream, so an explicit
  /// prepass keeps the interpretation independent of that accident.
  private mutating func collectStructDeclarations(_ lines: [Line]) {
    var index = 0
    while index < lines.count {
      guard let name = SILParser.structName(lines[index]) else {
        index += 1
        continue
      }
      var fields: [String] = []
      index += 1
      while index < lines.count, !lines[index].hasPrefix("}") {
        if let field = SILParser.storedInstanceFieldName(lines[index].trimmed) {
          fields.append(field)
        }
        index += 1
      }
      if let existing = structFields[name], existing != fields {
        structFields[name] = []
      } else if structFields[name] == nil {
        structFields[name] = fields
      }
      index += 1
    }
  }

  /// The name in `[access] struct Name[…] {` at top level. Nested type names
  /// keep their dot-separated spelling because that is also how SIL field keys
  /// (`#Outer.Inner.field`) name the owner.
  static func structName(_ line: Line) -> String? {
    guard line.hasSuffix("{"), let first = line.bytes.first, first != 0x20, first != 0x09 else {
      return nil
    }
    guard let keyword = line.hasPrefix("struct ")
      ? line.bytes.startIndex
      : line.find(" struct ").map({ $0 + 1 })
    else { return nil }
    let start = keyword + 7
    var end = start
    while end < line.bytes.endIndex,
      isIdentifierByte(line.bytes[end]) || line.bytes[end] == 0x2E
    {
      end += 1
    }
    guard end > start else { return nil }
    return line.string(start..<end)
  }

  /// The member name of a stored instance field declaration. Computed
  /// properties do not occupy a positional operand in a SIL `struct`
  /// construction, and static properties are not instance fields, so only the
  /// compiler's explicit `@_hasStorage` instance declarations participate.
  static func storedInstanceFieldName(_ line: Line) -> String? {
    guard line.find("@_hasStorage") != nil, line.find(" static ") == nil,
      !line.hasPrefix("static ")
    else { return nil }
    guard let keyword = line.find(" var ") ?? line.find(" let ") else { return nil }
    let start = keyword + 5
    var end = start
    while end < line.bytes.endIndex, isIdentifierByte(line.bytes[end]) { end += 1 }
    return end > start ? line.string(start..<end) : nil
  }

  /// The owner type and member named by a `#Type.member` key in an aggregate
  /// projection instruction.
  static func memberKey(in line: Line) -> (type: String, member: String)? {
    guard let marker = line.find(", #") else { return nil }
    let start = marker + 3
    var end = start
    while end < line.bytes.endIndex,
      isIdentifierByte(line.bytes[end]) || line.bytes[end] == 0x2E
    {
      end += 1
    }
    guard end > start else { return nil }
    var split = end
    while split > start, line.bytes[split - 1] != 0x2E { split -= 1 }
    guard split > start, split < end else { return nil }
    return (line.string(start..<(split - 1)), line.string(split..<end))
  }

  /// The positional stored-field index named by a `#Type.member` key, when
  /// the type declaration is available and unambiguous.
  func structFieldIndex(in line: Line) -> Int? {
    guard let key = SILParser.memberKey(in: line),
      let fields = structFields[key.type], !fields.isEmpty
    else { return nil }
    return fields.firstIndex(of: key.member)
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
