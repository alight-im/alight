// The compiler's intermediate representation of one probe module, as
// `swiftc -emit-ir` prints it. Only what verification reads is modelled: every
// function body, the global table and the target. An instruction this reader
// does not understand is kept as `unsupported`, so it is refused only when the
// probe can reach it; the embedded runtime the compiler emits beside the probe
// is parsed but never judged.

indirect enum IRType: Equatable {
  case void
  case integer(Int)
  case pointer
  case floating
  case array(UInt64, IRType)
  case structure([IRType], packed: Bool)
  case vector(UInt64, IRType)
  case named(String)
  case other
}

enum IRValue: Equatable {
  case local(Int)
  case constant(UInt64)
  case null
  case undefined
  case global(String)
  case globalOffset(String, Int64)
  /// A constant expression that turns a pointer into an integer or back.
  case pointerConversion
  case other
}

enum IRBinary { case add, sub, mul, udiv, sdiv, urem, srem, shl, lshr, ashr, and, or, xor }
enum IRPredicate { case eq, ne, ult, ule, ugt, uge, slt, sle, sgt, sge }
enum IRCast { case zext, sext, trunc, ptrtoint, inttoptr, bitcast }
enum IRCallee: Equatable { case direct(String), indirect, assembly }

enum IRKind: Equatable {
  case binary(IRBinary)
  case compare(IRPredicate)
  case cast(IRCast)
  case select, phi, freeze
  case call(IRCallee)
  case extractValue(UInt64)
  case insertValue
  case load, store, alloca, elementPointer
  case ret, branch, conditionalBranch, switchBranch, unreachable
  case unsupported
}

struct IRInstruction {
  var result = -1
  var kind: IRKind
  /// The result type; for a store, the stored value's type.
  var type: IRType = .void
  /// The operand type of a comparison or cast, the source element type of an
  /// element pointer and the allocated type of a stack slot.
  var operandType: IRType = .void
  var operands: [IRValue] = []
  var operandTypes: [IRType] = []
  /// Successor blocks of a terminator; incoming blocks of a phi.
  var targets: [Int] = []
  var special = false  // atomic or volatile memory access
  var line: Int
}

struct IRBlock {
  var name: String
  var instructions: [IRInstruction] = []
}

struct IRFunction {
  var name: String
  var parameterTypes: [IRType] = []
  var parameters: [Int] = []
  var returnType: IRType = .void
  var blocks: [IRBlock] = []
  var valueCount = 0
  var line: Int
  /// The attribute group the definition names (`#3`), if any.
  var attributes: Int?
}

/// What verification reads of one `attributes #n = { ... }` line (PR-044).
struct IRAttributeGroup {
  var noRedZone = false
  /// The `target-features` list, nil when the group has none.
  var features: [Substring]?
}

struct IRGlobal {
  var constant: Bool
  var local: Bool
  var bytes: UInt64?
}

struct IRModule {
  var triple = ""
  var types: [String: IRType] = [:]
  var globals: [String: IRGlobal] = [:]
  var functions: [IRFunction] = []
  var functionIndex: [String: Int] = [:]
  var attributeGroups: [Int: IRAttributeGroup] = [:]
  /// Control-flow module flags exactly as the printed module's canonical
  /// `!llvm.module.flags` definitions state them.
  var controlFlowBranch = false
  var controlFlowReturn = false
  var controlFlowBranchLabelScheme: String?

  func resolved(_ type: IRType) -> IRType {
    var current = type
    var depth = 0
    while case .named(let name) = current, depth < 64 {
      guard let next = types[name] else { return .other }
      current = next
      depth += 1
    }
    return current
  }

  /// ABI alignment in bytes under the three targets' shared 64-bit layout.
  func alignment(_ type: IRType) -> UInt64? {
    switch resolved(type) {
    case .integer(let bits):
      if bits <= 8 { return 1 }
      if bits <= 16 { return 2 }
      if bits <= 32 { return 4 }
      return bits <= 64 ? 8 : 16
    case .pointer: return 8
    case .array(_, let element): return alignment(element)
    case .structure(let fields, let packed):
      if packed { return 1 }
      var most: UInt64 = 1
      for field in fields {
        guard let one = alignment(field) else { return nil }
        if one > most { most = one }
      }
      return most
    default: return nil
    }
  }

  func size(_ type: IRType) -> UInt64? {
    switch resolved(type) {
    case .integer(let bits):
      return UInt64((bits + 7) / 8)
    case .pointer: return 8
    case .array(let count, let element):
      guard let one = size(element) else { return nil }
      let (total, overflow) = one.multipliedReportingOverflow(by: count)
      return overflow ? nil : total
    case .structure(let fields, _):
      guard let last = fieldOffset(type, fields.count) else { return nil }
      return last
    default: return nil
    }
  }

  /// Byte offset of field `index` of a structure; with `index` equal to the
  /// field count, the structure's size.
  func fieldOffset(_ type: IRType, _ index: Int) -> UInt64? {
    guard case .structure(let fields, let packed) = resolved(type), index <= fields.count
    else { return nil }
    var offset: UInt64 = 0
    var position = 0
    while position < fields.count {
      guard let bytes = size(fields[position]), let align = alignment(fields[position])
      else { return nil }
      if !packed { offset = (offset + align - 1) / align * align }
      if position == index { return offset }
      let (next, overflow) = offset.addingReportingOverflow(bytes)
      if overflow { return nil }
      offset = next
      position += 1
    }
    if !packed, let whole = alignment(type) { offset = (offset + whole - 1) / whole * whole }
    return offset
  }
}

public enum ProbeModuleSyntaxError: Error, Equatable {
  /// The text is not a module this reader can follow, at this line.
  case malformed(line: Int)
}

struct IRToken: Equatable {
  enum Kind { case word, local, global, punctuation, string, metadata }
  var kind: Kind
  var text: String
}

private func isNameByte(_ byte: UInt8) -> Bool {
  (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
    || byte == 46 || byte == 95 || byte == 36 || byte == 45
}

/// Split one line into tokens. A comment ends the line; attribute group
/// references (`#3`) carry nothing verification reads and are dropped.
func irTokens(_ line: ArraySlice<UInt8>) -> [IRToken] {
  var tokens: [IRToken] = []
  var index = line.startIndex
  let end = line.endIndex
  func quoted(_ from: Int) -> (String, Int) {
    var at = from + 1
    var bytes: [UInt8] = []
    while at < end, line[at] != 34 {
      if line[at] == 92, at + 2 < end {
        bytes.append(contentsOf: line[at...at + 2])
        at += 3
      } else {
        bytes.append(line[at])
        at += 1
      }
    }
    return (String(decoding: bytes, as: UTF8.self), at < end ? at + 1 : at)
  }
  func name(_ from: Int) -> (String, Int) {
    if from < end, line[from] == 34 { return quoted(from) }
    var at = from
    while at < end, isNameByte(line[at]) { at += 1 }
    return (String(decoding: line[from..<at], as: UTF8.self), at)
  }
  while index < end {
    let byte = line[index]
    if byte == 32 || byte == 9 || byte == 13 {
      index += 1
    } else if byte == 59 {
      break
    } else if byte == 37 {
      let (text, next) = name(index + 1)
      tokens.append(IRToken(kind: .local, text: text))
      index = next
    } else if byte == 64 {
      let (text, next) = name(index + 1)
      tokens.append(IRToken(kind: .global, text: text))
      index = next
    } else if byte == 34 {
      let (text, next) = quoted(index)
      tokens.append(IRToken(kind: .string, text: text))
      index = next
    } else if byte == 33 {
      let (text, next) = name(index + 1)
      tokens.append(IRToken(kind: .metadata, text: text))
      index = next
    } else if byte == 35 {
      index = name(index + 1).1
    } else if isNameByte(byte) {
      let (text, next) = name(index)
      if next < end, line[next] == 34, text == "c" {
        let (string, after) = quoted(next)
        tokens.append(IRToken(kind: .string, text: string))
        index = after
      } else {
        tokens.append(IRToken(kind: .word, text: text))
        index = next
      }
    } else {
      tokens.append(
        IRToken(kind: .punctuation, text: String(decoding: [byte], as: UTF8.self)))
      index += 1
    }
  }
  return tokens
}

struct IRCursor {
  let tokens: [IRToken]
  var index = 0

  init(_ tokens: [IRToken]) { self.tokens = tokens }

  var done: Bool { index >= tokens.count }
  var current: IRToken? { index < tokens.count ? tokens[index] : nil }

  func isWord(_ text: String) -> Bool {
    guard let token = current else { return false }
    return token.kind == .word && token.text == text
  }

  func isPunctuation(_ text: String) -> Bool {
    guard let token = current else { return false }
    return token.kind == .punctuation && token.text == text
  }

  mutating func takeWord(_ text: String) -> Bool {
    if isWord(text) {
      index += 1
      return true
    }
    return false
  }

  mutating func takePunctuation(_ text: String) -> Bool {
    if isPunctuation(text) {
      index += 1
      return true
    }
    return false
  }

  /// Step over one bracketed group, the cursor being on its opening token.
  mutating func skipGroup() {
    var depth = 0
    while let token = current {
      if token.kind == .punctuation {
        if token.text == "(" || token.text == "[" || token.text == "{" || token.text == "<" {
          depth += 1
        } else if token.text == ")" || token.text == "]" || token.text == "}"
          || token.text == ">"
        {
          depth -= 1
        }
      }
      index += 1
      if depth <= 0 { return }
    }
  }

  mutating func skipWords(_ words: Set<String>) {
    while let token = current, token.kind == .word, words.contains(token.text) { index += 1 }
  }

  var atType: Bool {
    guard let token = current else { return false }
    switch token.kind {
    case .local: return true
    case .punctuation: return token.text == "{" || token.text == "[" || token.text == "<"
    case .word:
      if token.text == "ptr" || token.text == "void" || token.text == "float"
        || token.text == "double" || token.text == "half" || token.text == "fp128"
        || token.text == "x86_fp80" || token.text == "label" || token.text == "metadata"
        || token.text == "token" || token.text == "opaque"
      {
        return true
      }
      return integerBits(token.text) != nil
    default: return false
    }
  }

  mutating func type() -> IRType? {
    guard let token = current else { return nil }
    index += 1
    switch token.kind {
    case .local: return .named(token.text)
    case .word:
      if token.text == "ptr" { return .pointer }
      if token.text == "void" { return .void }
      if let bits = integerBits(token.text) { return .integer(bits) }
      if token.text == "float" || token.text == "double" || token.text == "half"
        || token.text == "fp128" || token.text == "x86_fp80"
      {
        return .floating
      }
      if token.text == "label" || token.text == "metadata" || token.text == "token"
        || token.text == "opaque"
      {
        return .other
      }
      return nil
    case .punctuation:
      if token.text == "[" {
        guard let count = current, count.kind == .word, let number = UInt64(count.text)
        else { return nil }
        index += 1
        guard takeWord("x"), let element = type(), takePunctuation("]") else { return nil }
        return .array(number, element)
      }
      if token.text == "{" { return fields(packed: false) }
      if token.text == "<" {
        if takePunctuation("{") {
          guard let body = fields(packed: true), takePunctuation(">") else { return nil }
          return body
        }
        guard let count = current, count.kind == .word, let number = UInt64(count.text)
        else { return nil }
        index += 1
        guard takeWord("x"), let element = type(), takePunctuation(">") else { return nil }
        return .vector(number, element)
      }
      return nil
    default: return nil
    }
  }

  private mutating func fields(packed: Bool) -> IRType? {
    var list: [IRType] = []
    if takePunctuation("}") { return .structure(list, packed: packed) }
    while true {
      guard let field = type() else { return nil }
      list.append(field)
      if takePunctuation("}") { return .structure(list, packed: packed) }
      guard takePunctuation(",") else { return nil }
    }
  }
}

func integerBits(_ text: String) -> Int? {
  let bytes = Array(text.utf8)
  guard bytes.count >= 2, bytes.count <= 9, bytes[0] == 105 else { return nil }
  var bits = 0
  for byte in bytes.dropFirst() {
    guard byte >= 48, byte <= 57 else { return nil }
    bits = bits * 10 + Int(byte - 48)
  }
  return bits == 0 ? nil : bits
}

func integerMask(_ bits: Int) -> UInt64 {
  bits >= 64 ? UInt64.max : (UInt64(1) << UInt64(bits)) - 1
}

/// The bit pattern of a decimal literal at `bits` width; nil for anything
/// else, including literals wider than 64 bits.
func integerLiteral(_ text: String, bits: Int) -> UInt64? {
  if let value = UInt64(text) { return value & integerMask(bits) }
  if let value = Int64(text) { return UInt64(bitPattern: value) & integerMask(bits) }
  return nil
}
