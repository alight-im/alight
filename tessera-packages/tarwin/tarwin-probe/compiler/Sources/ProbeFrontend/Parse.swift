// Reading a printed module into `IRModule`.

private let binaryNames: [String: IRBinary] = [
  "add": .add, "sub": .sub, "mul": .mul, "udiv": .udiv, "sdiv": .sdiv, "urem": .urem,
  "srem": .srem, "shl": .shl, "lshr": .lshr, "ashr": .ashr, "and": .and, "or": .or,
  "xor": .xor,
]
private let predicateNames: [String: IRPredicate] = [
  "eq": .eq, "ne": .ne, "ult": .ult, "ule": .ule, "ugt": .ugt, "uge": .uge, "slt": .slt,
  "sle": .sle, "sgt": .sgt, "sge": .sge,
]
private let castNames: [String: IRCast] = [
  "zext": .zext, "sext": .sext, "trunc": .trunc, "ptrtoint": .ptrtoint,
  "inttoptr": .inttoptr, "bitcast": .bitcast,
]
private let arithmeticFlags: Set<String> = ["nuw", "nsw", "exact", "disjoint", "nneg", "samesign"]
private let valueWords: Set<String> = [
  "true", "false", "null", "undef", "poison", "zeroinitializer", "getelementptr", "ptrtoint",
  "inttoptr", "bitcast", "none", "asm", "blockaddress", "addrspacecast", "trunc", "add", "sub",
  "xor", "splat",
]

struct IRFunctionReader {
  var function: IRFunction
  var names: [String: Int] = [:]
  var blockNames: [String: Int] = [:]
  let module: IRModule

  mutating func value(named name: String) -> Int {
    if let known = names[name] { return known }
    let id = function.valueCount
    function.valueCount += 1
    names[name] = id
    return id
  }

  /// One operand of type `type` at the cursor.
  mutating func operand(_ cursor: inout IRCursor, _ type: IRType) -> IRValue? {
    guard let token = cursor.current else { return nil }
    switch token.kind {
    case .local:
      cursor.index += 1
      return .local(value(named: token.text))
    case .global:
      cursor.index += 1
      return .global(token.text)
    case .word:
      cursor.index += 1
      if token.text == "true" { return .constant(1) }
      if token.text == "false" { return .constant(0) }
      if token.text == "null" { return .null }
      if token.text == "undef" || token.text == "poison" { return .undefined }
      if token.text == "zeroinitializer" {
        if case .integer = module.resolved(type) { return .constant(0) }
        return .other
      }
      if token.text == "ptrtoint" || token.text == "inttoptr" {
        if cursor.isPunctuation("(") { cursor.skipGroup() }
        return .pointerConversion
      }
      if token.text == "getelementptr" { return constantElementPointer(&cursor) }
      if case .integer(let bits) = module.resolved(type),
        let literal = integerLiteral(token.text, bits: bits)
      {
        return .constant(literal)
      }
      if cursor.isPunctuation("(") { cursor.skipGroup() }
      return .other
    case .punctuation:
      if token.text == "{" || token.text == "[" || token.text == "<" {
        cursor.skipGroup()
        return .other
      }
      return nil
    default:
      cursor.index += 1
      return .other
    }
  }

  /// `getelementptr inbounds (T, ptr @g, i64 0, i64 3)` as a constant.
  private mutating func constantElementPointer(_ cursor: inout IRCursor) -> IRValue {
    let start = cursor.index
    cursor.skipWords(["inbounds", "nuw", "nusw"])
    guard cursor.isPunctuation("(") else { return .other }
    var inner = cursor
    inner.index += 1
    var result: IRValue = .other
    if let source = inner.type(), inner.takePunctuation(","), inner.takeWord("ptr"),
      let base = inner.current, base.kind == .global
    {
      inner.index += 1
      var offset: Int64 = 0
      var current = source
      var first = true
      var sound = true
      while sound, inner.takePunctuation(",") {
        guard let indexType = inner.type(), case .integer(let bits) = indexType,
          let token = inner.current, token.kind == .word,
          let literal = integerLiteral(token.text, bits: bits)
        else {
          sound = false
          break
        }
        inner.index += 1
        let signed = signExtended(literal, bits)
        guard let step = module.elementStep(&current, index: signed, first: first) else {
          sound = false
          break
        }
        offset = offset &+ step
        first = false
      }
      if sound, inner.isPunctuation(")") { result = .globalOffset(base.text, offset) }
    }
    cursor.index = start
    cursor.skipWords(["inbounds", "nuw", "nusw"])
    cursor.skipGroup()
    return result
  }

  mutating func typedOperand(_ cursor: inout IRCursor) -> (IRType, IRValue)? {
    guard let type = cursor.type() else { return nil }
    skipAttributes(&cursor)
    guard let value = operand(&cursor, type) else { return nil }
    return (type, value)
  }

  /// Parameter and return attributes between a type and its value.
  func skipAttributes(_ cursor: inout IRCursor) {
    while let token = cursor.current, token.kind == .word, !valueWords.contains(token.text),
      integerLiteral(token.text, bits: 64) == nil
    {
      cursor.index += 1
      if token.text == "align" {
        cursor.index += 1
      } else if cursor.isPunctuation("(") {
        cursor.skipGroup()
      }
    }
  }

  mutating func block(_ label: String) -> Int {
    if let known = blockNames[label] { return known }
    let id = blockNames.count
    blockNames[label] = id
    return id
  }

  mutating func label(_ cursor: inout IRCursor) -> Int? {
    guard cursor.takeWord("label"), let token = cursor.current, token.kind == .local
    else { return nil }
    cursor.index += 1
    return block(token.text)
  }

  mutating func instruction(_ tokens: [IRToken], line: Int) -> IRInstruction {
    var cursor = IRCursor(tokens)
    var result = -1
    if tokens.count > 2, tokens[0].kind == .local, tokens[1].kind == .punctuation,
      tokens[1].text == "="
    {
      result = value(named: tokens[0].text)
      cursor.index = 2
    }
    var parsed = body(&cursor, line: line) ?? IRInstruction(kind: .unsupported, line: line)
    parsed.result = result
    return parsed
  }

  private mutating func body(_ cursor: inout IRCursor, line: Int) -> IRInstruction? {
    cursor.skipWords(["tail", "musttail", "notail"])
    guard let head = cursor.current, head.kind == .word else { return nil }
    cursor.index += 1
    let name = head.text
    if let operation = binaryNames[name] {
      cursor.skipWords(arithmeticFlags)
      guard let type = cursor.type(), let left = operand(&cursor, type),
        cursor.takePunctuation(","), let right = operand(&cursor, type)
      else { return nil }
      return IRInstruction(
        kind: .binary(operation), type: type, operandType: type, operands: [left, right],
        line: line)
    }
    if let cast = castNames[name] {
      cursor.skipWords(arithmeticFlags)
      guard let from = cursor.type(), let source = operand(&cursor, from), cursor.takeWord("to"),
        let to = cursor.type()
      else { return nil }
      return IRInstruction(
        kind: .cast(cast), type: to, operandType: from, operands: [source], line: line)
    }
    switch name {
    case "icmp":
      cursor.skipWords(arithmeticFlags)
      guard let word = cursor.current, let predicate = predicateNames[word.text] else { return nil }
      cursor.index += 1
      guard let type = cursor.type(), let left = operand(&cursor, type),
        cursor.takePunctuation(","), let right = operand(&cursor, type)
      else { return nil }
      return IRInstruction(
        kind: .compare(predicate), type: .integer(1), operandType: type,
        operands: [left, right], line: line)
    case "select":
      guard let condition = typedOperand(&cursor), cursor.takePunctuation(","),
        let yes = typedOperand(&cursor), cursor.takePunctuation(","),
        let no = typedOperand(&cursor)
      else { return nil }
      return IRInstruction(
        kind: .select, type: yes.0, operandType: condition.0,
        operands: [condition.1, yes.1, no.1], line: line)
    case "phi":
      guard let type = cursor.type() else { return nil }
      var values: [IRValue] = []
      var blocks: [Int] = []
      repeat {
        guard cursor.takePunctuation("["), let value = operand(&cursor, type),
          cursor.takePunctuation(","), let from = cursor.current, from.kind == .local
        else { return nil }
        cursor.index += 1
        guard cursor.takePunctuation("]") else { return nil }
        values.append(value)
        blocks.append(block(from.text))
      } while cursor.takePunctuation(",")
      return IRInstruction(kind: .phi, type: type, operands: values, targets: blocks, line: line)
    case "freeze":
      guard let source = typedOperand(&cursor) else { return nil }
      return IRInstruction(kind: .freeze, type: source.0, operands: [source.1], line: line)
    case "call":
      return call(&cursor, line: line)
    case "extractvalue":
      guard let source = typedOperand(&cursor), cursor.takePunctuation(","),
        let token = cursor.current, let index = UInt64(token.text)
      else { return nil }
      cursor.index += 1
      guard cursor.done, case .structure(let fields, _) = module.resolved(source.0),
        index < UInt64(fields.count)
      else { return nil }
      return IRInstruction(
        kind: .extractValue(index), type: fields[Int(index)], operandType: source.0,
        operands: [source.1], line: line)
    case "insertvalue":
      guard let source = typedOperand(&cursor), cursor.takePunctuation(","),
        let element = typedOperand(&cursor)
      else { return nil }
      return IRInstruction(
        kind: .insertValue, type: source.0, operandType: element.0,
        operands: [source.1, element.1], line: line)
    case "load":
      let atomic = cursor.takeWord("atomic")
      let volatile = cursor.takeWord("volatile")
      guard let type = cursor.type(), cursor.takePunctuation(","), cursor.takeWord("ptr"),
        let address = operand(&cursor, .pointer)
      else { return nil }
      return IRInstruction(
        kind: .load, type: type, operands: [address], special: atomic || volatile, line: line)
    case "store":
      let atomic = cursor.takeWord("atomic")
      let volatile = cursor.takeWord("volatile")
      guard let stored = typedOperand(&cursor), cursor.takePunctuation(","),
        cursor.takeWord("ptr"), let address = operand(&cursor, .pointer)
      else { return nil }
      return IRInstruction(
        kind: .store, type: stored.0, operands: [stored.1, address],
        special: atomic || volatile, line: line)
    case "alloca":
      cursor.skipWords(["inalloca", "swifterror"])
      guard let type = cursor.type() else { return nil }
      var count: IRValue = .constant(1)
      if cursor.takePunctuation(","), !cursor.isWord("align"), !cursor.isWord("addrspace") {
        guard let counted = typedOperand(&cursor) else { return nil }
        count = counted.1
      }
      return IRInstruction(
        kind: .alloca, type: .pointer, operandType: type, operands: [count], line: line)
    case "getelementptr":
      cursor.skipWords(["inbounds", "nuw", "nusw"])
      guard let source = cursor.type(), cursor.takePunctuation(","), cursor.takeWord("ptr"),
        let base = operand(&cursor, .pointer)
      else { return nil }
      var operands = [base]
      var types: [IRType] = [.pointer]
      while cursor.takePunctuation(",") {
        guard let index = typedOperand(&cursor) else { return nil }
        types.append(index.0)
        operands.append(index.1)
      }
      return IRInstruction(
        kind: .elementPointer, type: .pointer, operandType: source, operands: operands,
        operandTypes: types, line: line)
    case "ret":
      if cursor.takeWord("void") { return IRInstruction(kind: .ret, line: line) }
      guard let returned = typedOperand(&cursor) else { return nil }
      return IRInstruction(kind: .ret, type: returned.0, operands: [returned.1], line: line)
    case "br":
      if cursor.isWord("label") {
        guard let target = label(&cursor) else { return nil }
        return IRInstruction(kind: .branch, targets: [target], line: line)
      }
      guard let condition = typedOperand(&cursor), cursor.takePunctuation(","),
        let yes = label(&cursor), cursor.takePunctuation(","), let no = label(&cursor)
      else { return nil }
      return IRInstruction(
        kind: .conditionalBranch, operands: [condition.1], targets: [yes, no], line: line)
    case "switch":
      guard let selector = typedOperand(&cursor), cursor.takePunctuation(","),
        let fallback = label(&cursor), cursor.takePunctuation("[")
      else { return nil }
      var operands = [selector.1]
      var targets = [fallback]
      while !cursor.isPunctuation("]") {
        guard let match = typedOperand(&cursor), cursor.takePunctuation(","),
          let target = label(&cursor)
        else { return nil }
        operands.append(match.1)
        targets.append(target)
      }
      return IRInstruction(
        kind: .switchBranch, type: selector.0, operands: operands, targets: targets, line: line)
    case "unreachable":
      return IRInstruction(kind: .unreachable, line: line)
    default:
      return nil
    }
  }

  private mutating func call(_ cursor: inout IRCursor, line: Int) -> IRInstruction? {
    while !cursor.atType {
      guard let token = cursor.current, token.kind == .word else { return nil }
      cursor.index += 1
      if token.text == "cc" || token.text == "align" {
        cursor.index += 1
      } else if cursor.isPunctuation("(") {
        cursor.skipGroup()
      }
    }
    guard let returned = cursor.type() else { return nil }
    var callee: IRCallee = .indirect
    // A function type between the return type and the callee.
    if cursor.isPunctuation("(") { cursor.skipGroup() }
    guard let target = cursor.current else { return nil }
    switch target.kind {
    case .global:
      callee = .direct(target.text)
      cursor.index += 1
    case .local:
      _ = value(named: target.text)
      cursor.index += 1
    case .word:
      cursor.index += 1
      if target.text == "asm" {
        callee = .assembly
        while let token = cursor.current, !(token.kind == .punctuation && token.text == "(") {
          cursor.index += 1
        }
      } else if cursor.isPunctuation("(") {
        cursor.skipGroup()
      }
    default: return nil
    }
    guard cursor.takePunctuation("(") else { return nil }
    var operands: [IRValue] = []
    var types: [IRType] = []
    if !cursor.takePunctuation(")") {
      while true {
        guard let argument = typedOperand(&cursor) else { return nil }
        types.append(argument.0)
        operands.append(argument.1)
        if cursor.takePunctuation(")") { break }
        guard cursor.takePunctuation(",") else { return nil }
      }
    }
    return IRInstruction(
      kind: .call(callee), type: returned, operands: operands, operandTypes: types, line: line)
  }
}

func signExtended(_ value: UInt64, _ bits: Int) -> Int64 {
  if bits >= 64 { return Int64(bitPattern: value) }
  let sign = UInt64(1) << UInt64(bits - 1)
  return value & sign == 0 ? Int64(value) : Int64(bitPattern: value | ~integerMask(bits))
}

private func blockLabel(_ line: ArraySlice<UInt8>) -> String? {
  guard let first = line.first, first != 32, first != 9 else { return nil }
  var at = line.startIndex
  var bytes: [UInt8] = []
  if first == 34 {
    at += 1
    while at < line.endIndex, line[at] != 34 {
      bytes.append(line[at])
      at += 1
    }
    at += 1
  } else {
    while at < line.endIndex, isLabelByte(line[at]) {
      bytes.append(line[at])
      at += 1
    }
  }
  guard at < line.endIndex, line[at] == 58, !bytes.isEmpty else { return nil }
  return String(decoding: bytes, as: UTF8.self)
}

private func isLabelByte(_ byte: UInt8) -> Bool {
  (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
    || byte == 46 || byte == 95 || byte == 36 || byte == 45
}

/// Tokens of an instruction without its trailing metadata attachments.
private func withoutAttachments(_ tokens: [IRToken]) -> [IRToken] {
  guard let first = tokens.firstIndex(where: { $0.kind == .metadata }) else { return tokens }
  var end = first
  if end > 0, tokens[end - 1].kind == .punctuation, tokens[end - 1].text == "," { end -= 1 }
  return Array(tokens[..<end])
}

/// The attribute group a `define` line names: the number after the last
/// ` #` outside its parameter list.
private func attributeReference(_ line: ArraySlice<UInt8>) -> Int? {
  var found: Int?
  var index = line.startIndex
  var quoted = false
  while index < line.endIndex {
    let byte = line[index]
    if byte == 34 { quoted.toggle() }
    if !quoted, byte == 35, index > line.startIndex, line[index - 1] == 32 {
      var at = index + 1
      var number = 0
      var digits = 0
      while at < line.endIndex, line[at] >= 48, line[at] <= 57, digits < 9 {
        number = number * 10 + Int(line[at] - 48)
        at += 1
        digits += 1
      }
      if digits > 0 { found = number }
      index = at
    } else {
      index += 1
    }
  }
  return found
}

/// `attributes #n = { ... }`: the group's number and what verification reads.
private func attributeGroup(_ line: ArraySlice<UInt8>) -> (Int, IRAttributeGroup)? {
  let text = String(decoding: line, as: UTF8.self)
  guard text.hasPrefix("attributes #"), let open = text.firstIndex(of: "{"),
    let close = text.lastIndex(of: "}"), open < close,
    let number = Int(
      text[text.index(text.startIndex, offsetBy: 12)..<open].prefix { $0 >= "0" && $0 <= "9" })
  else { return nil }
  var group = IRAttributeGroup()
  let body = text[text.index(after: open)..<close]
  // Words outside quotes; `"key"="value"` pairs.
  var outside = ""
  var strings: [Substring] = []
  var rest = body
  while let quote = rest.firstIndex(of: "\"") {
    outside += rest[..<quote]
    let after = rest[rest.index(after: quote)...]
    guard let end = after.firstIndex(of: "\"") else { return nil }
    strings.append(after[..<end])
    outside += rest[quote...quote]
    rest = after[after.index(after: end)...]
  }
  outside += rest
  group.noRedZone = outside.split(separator: " ").contains("noredzone")
  var index = 0
  while index + 1 < strings.count {
    if strings[index] == "target-features" { group.features = strings[index + 1].split(separator: ",") }
    index += 1
  }
  return (number, group)
}


/// Control-flow module flags referenced by the module's one
/// `!llvm.module.flags` tuple. The IR printer emits every flag definition on
/// one top-level numbered-metadata line; only those referenced identifiers
/// are semantic, so a stray metadata node or a byte sequence inside a global
/// string cannot satisfy the evidence.
private func trimmedASCII(_ text: Substring) -> Substring {
  var result = text
  while let first = result.first, first == " " || first == "\t" { result = result.dropFirst() }
  while let last = result.last, last == " " || last == "\t" { result = result.dropLast() }
  return result
}

private func readControlFlowModuleFlags(_ lines: [ArraySlice<UInt8>], into module: inout IRModule) {
  var referenced: Set<Substring> = []
  for bytes in lines {
    let whole = String(decoding: bytes, as: UTF8.self)
    let line = trimmedASCII(whole[...])
    guard line.hasPrefix("!llvm.module.flags"), let open = line.firstIndex(of: "{"),
      let close = line.lastIndex(of: "}")
    else { continue }
    for piece in line[line.index(after: open)..<close].split(separator: ",") {
      let reference = trimmedASCII(piece)
      if reference.hasPrefix("!"), reference.dropFirst().allSatisfy(\.isNumber) {
        referenced.insert(reference)
      }
    }
  }
  guard !referenced.isEmpty else { return }
  for bytes in lines {
    let whole = String(decoding: bytes, as: UTF8.self)
    let line = trimmedASCII(whole[...])
    guard line.hasPrefix("!"), let open = line.firstIndex(of: "{") else { continue }
    let header = line[..<open]
    guard header.hasSuffix(" = !") else { continue }
    let name = header.dropLast(4)
    guard referenced.contains(name) else { continue }
    if line.contains("!\"cf-protection-branch\", i32 1") { module.controlFlowBranch = true }
    if line.contains("!\"cf-protection-return\", i32 1") { module.controlFlowReturn = true }
    if line.contains("!\"cf-branch-label-scheme\", !\"unlabeled\"") {
      module.controlFlowBranchLabelScheme = "unlabeled"
    }
  }
}

func parseProbeModule(_ text: [UInt8]) -> Result<IRModule, ProbeModuleSyntaxError> {
  var module = IRModule()
  var lines: [ArraySlice<UInt8>] = []
  var start = 0
  var index = 0
  while index < text.count {
    if text[index] == 10 {
      lines.append(text[start..<index])
      start = index + 1
    }
    index += 1
  }
  if start < text.count { lines.append(text[start...]) }

  readControlFlowModuleFlags(lines, into: &module)

  // Types and globals first: a function may name a type declared after it.
  var number = 0
  while number < lines.count {
    let line = lines[number]
    number += 1
    guard let first = line.first, first == 37 || first == 64 || first == 116 || first == 97
    else { continue }
    if first == 97 {
      if let (group, attributes) = attributeGroup(line) {
        guard module.attributeGroups[group] == nil else {
          return .failure(.malformed(line: number))
        }
        module.attributeGroups[group] = attributes
      }
      continue
    }
    let tokens = irTokens(line)
    guard tokens.count >= 3 else { continue }
    if tokens[0].kind == .local, tokens[1].text == "=", tokens[2].text == "type" {
      var cursor = IRCursor(tokens)
      cursor.index = 3
      module.types[tokens[0].text] = cursor.type() ?? .other
    } else if tokens[0].kind == .word, tokens[0].text == "target", tokens[1].text == "triple",
      tokens.count >= 4
    {
      module.triple = tokens[3].text
    }
  }
  number = 0
  while number < lines.count {
    let line = lines[number]
    number += 1
    guard let first = line.first else { continue }
    if first == 64 {
      let tokens = irTokens(line)
      guard tokens.count >= 4, tokens[1].text == "=" else { continue }
      var cursor = IRCursor(tokens)
      cursor.index = 2
      var local = false
      var constant: Bool?
      while let token = cursor.current, token.kind == .word {
        cursor.index += 1
        if token.text == "private" || token.text == "internal" { local = true }
        if token.text == "constant" || token.text == "global" {
          constant = token.text == "constant"
          break
        }
        if cursor.isPunctuation("(") { cursor.skipGroup() }
      }
      guard let isConstant = constant else { continue }
      let bytes = cursor.type().flatMap { module.size($0) }
      module.globals[tokens[0].text] = IRGlobal(constant: isConstant, local: local, bytes: bytes)
    } else if first == 100, line.starts(with: Array("define ".utf8)) {
      let tokens = irTokens(line)
      guard let at = tokens.firstIndex(where: { $0.kind == .global }),
        at + 1 < tokens.count, tokens[at + 1].text == "("
      else { return .failure(.malformed(line: number)) }
      var reader = IRFunctionReader(
        function: IRFunction(
          name: tokens[at].text, line: number, attributes: attributeReference(line)),
        module: module)
      // The return type is the last type before the name.
      var back = at - 1
      while back > 0 {
        var probe = IRCursor(tokens)
        probe.index = back
        if probe.atType, let type = probe.type(), probe.index == at {
          reader.function.returnType = type
          break
        }
        back -= 1
      }
      var cursor = IRCursor(tokens)
      cursor.index = at + 2
      var unnamed = 0
      if !cursor.takePunctuation(")") {
        while true {
          if cursor.takePunctuation(".") {
            while cursor.takePunctuation(".") {}
          } else {
            guard let type = cursor.type() else { return .failure(.malformed(line: number)) }
            reader.skipAttributes(&cursor)
            guard let name = cursor.current, name.kind == .local
            else { return .failure(.malformed(line: number)) }
            cursor.index += 1
            if UInt64(name.text) != nil { unnamed += 1 }
            reader.function.parameterTypes.append(type)
            reader.function.parameters.append(reader.value(named: name.text))
          }
          if cursor.takePunctuation(")") { break }
          guard cursor.takePunctuation(",") else { return .failure(.malformed(line: number)) }
        }
      }
      var current = -1
      var closed = false
      var blocks: [Int: IRBlock] = [:]
      while number < lines.count {
        let bodyLine = lines[number]
        number += 1
        if bodyLine.first == 125 {
          closed = true
          break
        }
        if let label = blockLabel(bodyLine) {
          current = reader.block(label)
          guard blocks[current] == nil else { return .failure(.malformed(line: number)) }
          blocks[current] = IRBlock(name: label)
          continue
        }
        var tokens = irTokens(bodyLine)
        if tokens.isEmpty { continue }
        if current < 0 {
          // An unnamed entry block takes the number after the parameters.
          current = reader.block(String(unnamed))
          blocks[current] = IRBlock(name: "")
        }
        let opening = number
        if tokens[0].text == "switch", !tokens.contains(where: { $0.text == "]" }) {
          while number < lines.count {
            let more = irTokens(lines[number])
            number += 1
            tokens.append(contentsOf: more)
            if more.contains(where: { $0.text == "]" }) { break }
          }
        }
        let parsed = reader.instruction(withoutAttachments(tokens), line: opening)
        blocks[current]?.instructions.append(parsed)
      }
      guard closed, !blocks.isEmpty else { return .failure(.malformed(line: number)) }
      // Blocks in identifier order; a label that was used but never defined
      // is a module this reader cannot follow.
      var ordered: [IRBlock] = []
      var id = 0
      while id < reader.blockNames.count {
        guard let block = blocks[id] else { return .failure(.malformed(line: number)) }
        ordered.append(block)
        id += 1
      }
      reader.function.blocks = ordered
      module.functionIndex[reader.function.name] = module.functions.count
      module.functions.append(reader.function)
    }
  }
  return .success(module)
}

extension IRModule {
  /// The byte distance a constant index moves through `type`, descending into
  /// the indexed element for the next index.
  func elementStep(_ type: inout IRType, index: Int64, first: Bool) -> Int64? {
    if first {
      guard let bytes = size(type), bytes <= UInt64(Int32.max) else { return nil }
      let (product, overflow) = index.multipliedReportingOverflow(by: Int64(bytes))
      return overflow ? nil : product
    }
    switch resolved(type) {
    case .array(_, let element):
      guard let bytes = size(element), bytes <= UInt64(Int32.max) else { return nil }
      type = element
      let (product, overflow) = index.multipliedReportingOverflow(by: Int64(bytes))
      return overflow ? nil : product
    case .structure(let fields, _):
      guard index >= 0, index < Int64(fields.count),
        let offset = fieldOffset(type, Int(index)), offset <= UInt64(Int32.max)
      else { return nil }
      type = fields[Int(index)]
      return Int64(offset)
    default: return nil
    }
  }
}
