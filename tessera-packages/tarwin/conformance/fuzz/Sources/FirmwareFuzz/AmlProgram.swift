import FuzzCore

/// A small AML program and the harness's own account of what it computes.
///
/// The program is decoded from fuzz bytes: integers, a Buffer, a Package, a
/// SystemMemory operation region with fields of every access width and
/// update rule, an IndexField behind an index/data register pair, and one
/// method made of stores, arithmetic, conditionals and counted loops. The
/// model below evaluates the same program from the operator definitions of
/// ACPI 6.5 chapter 19, so a definition block can be judged by its result
/// and by every byte it leaves behind, not only by whether it was refused.
indirect enum AmlExpr {
  case constant(UInt64, form: UInt8)
  case local(Int)
  case named(Int)
  case field(Int)
  case bufferField(Int)
  case bufferByte(UInt64)
  case element(UInt64)
  case sizeOfBuffer
  /// Add, Subtract, Multiply, ShiftLeft, ShiftRight, And, Nand, Or, Nor, Xor, Mod.
  case binary(UInt8, AmlExpr, AmlExpr)
  case quotient(AmlExpr, AmlExpr)
  /// Not, FindSetLeftBit, FindSetRightBit, LNot.
  case unary(UInt8, AmlExpr)
  /// LAnd, LOr, LEqual, LGreater, LLess.
  case logical(UInt8, AmlExpr, AmlExpr)
}

enum AmlTarget {
  case none
  case local(Int)
  case named(Int)
  case field(Int)
  case bufferField(Int)
  case bufferByte(UInt64)
  case element(UInt64)
}

indirect enum AmlStatement {
  case store(AmlExpr, AmlTarget)
  case operate(UInt8, AmlExpr, AmlExpr, AmlTarget)
  case divide(AmlExpr, AmlExpr, remainder: AmlTarget, quotient: AmlTarget)
  case step(AmlTarget, down: Bool)
  case branch(AmlExpr, [AmlStatement], [AmlStatement]?)
  case loop(counter: Int, count: UInt64, [AmlStatement])
  /// Create{Bit,Byte,Word,DWord,QWord}Field over the Buffer.
  case create(bits: Int, index: UInt64, id: Int)
  case leave(AmlExpr)
  case breakLoop
  case continueLoop
}

struct AmlField {
  var name: String
  /// Position and size in bits within its region or register bank.
  var bit: Int
  var bits: Int
  /// Access width in bytes.
  var access: Int
  /// 0 Preserve, 1 WriteAsOnes, 2 WriteAsZeros.
  var update: UInt8
  /// Behind the index/data pair instead of in the memory region.
  var indexed: Bool
}

struct AmlGroup {
  var flags: UInt8
  var indexed: Bool
  /// Reserved bits before each field, then the field's index.
  var layout: [(gap: Int, field: Int)]
}

enum AmlStop: Error { case divideByZero, range }

struct AmlProgram {
  static let regionBase: UInt64 = 0x4000_1000
  static let bankBase: UInt64 = 0x4800_0000
  static let bankBytes = 256

  var wide = true
  var named: [UInt64] = []
  var buffer: [UInt8] = []
  var elements: [UInt64] = []
  var memory: [UInt8] = []
  var bank: [UInt8] = []
  var fields: [AmlField] = []
  var groups: [AmlGroup] = []
  var locals: [UInt64] = []
  var body: [AmlStatement] = []
  var result: AmlExpr = .local(0)
  /// Bit ranges of the buffer fields the method creates, by identifier.
  var created: [(bit: UInt64, bits: Int)] = []

  var ones: UInt64 { wide ? .max : 0xffff_ffff }
  var integerBits: Int { wide ? 64 : 32 }

  // MARK: Decoding

  init(_ r: inout FuzzBytes) {
    let flags = r.u8()
    wide = flags & 1 == 0
    func value(_ r: inout FuzzBytes) -> UInt64 {
      switch r.u8() % 6 {
      case 0: return UInt64(r.u8())
      case 1: return UInt64(r.u16())
      case 2: return UInt64(r.u32())
      case 3: return r.u64() & ones
      case 4: return ones
      default: return UInt64(r.u8() % 3)
      }
    }
    for _ in 0..<3 { named.append(value(&r)) }
    let bufferLength = 1 + Int(r.u8() % 24)
    var fill = r.u64() | 1
    func next() -> UInt8 {
      fill = fill &* 0x5851_f42d_4c95_7f2d &+ 0x1405_7b7e_f767_814f
      return UInt8(truncatingIfNeeded: fill >> 56)
    }
    for _ in 0..<bufferLength { buffer.append(next()) }
    for _ in 0..<(1 + Int(r.u8() % 6)) { elements.append(value(&r)) }
    let regionLength = 1 + Int(r.u8() % 40)
    for _ in 0..<regionLength { memory.append(next()) }
    for _ in 0..<Self.bankBytes { bank.append(next()) }
    for _ in 0..<8 { locals.append(value(&r)) }

    let groupCount = 1 + Int(r.u8() % 4)
    for g in 0..<groupCount {
      let shape = r.u8()
      let indexed = g == groupCount - 1 && shape & 0x80 != 0
      var access = Int(shape % 5)
      var update = (shape >> 3) % 3
      if indexed { access = 1 }
      // AnyAcc leaves the unit to the interpreter, so only Preserve has one
      // answer there.
      if access == 0 { update = 0 }
      var group = AmlGroup(flags: UInt8(access) | update << 5, indexed: indexed, layout: [])
      var bit = 0
      for _ in 0..<(1 + Int(r.u8() % 3)) {
        let free = r.u8() & 0xe0 == 0
        var gap = Int(r.u8() % 24)
        var bits = 1 + Int(r.u8()) % integerBits
        let limit = (indexed ? Self.bankBytes : regionLength) * 8
        if !free || indexed {
          // Most fields lie inside their region; one in four may run past it.
          if bit + gap >= limit { gap = 0 }
          if bit >= limit { break }
          bits = min(bits, limit - bit - gap)
        }
        let unit = [1, 1, 2, 4, 8][access]
        group.layout.append((gap, fields.count))
        fields.append(
          AmlField(
            name: "F\(g)\(group.layout.count - 1)", bit: bit + gap, bits: bits, access: unit,
            update: update, indexed: indexed))
        bit += gap + bits
      }
      groups.append(group)
    }
    var budget = 28
    body = statements(&r, depth: 0, loops: 0, budget: &budget)
    result = expression(&r, depth: 0)
  }

  private func constant(_ r: inout FuzzBytes) -> AmlExpr {
    let form = r.u8()
    let raw: UInt64
    switch form >> 2 & 7 {
    case 0: raw = UInt64(r.u8() % 70)
    case 1: raw = UInt64(r.u8())
    case 2: raw = UInt64(r.u16())
    case 3: raw = UInt64(r.u32())
    case 4: raw = r.u64()
    case 5: raw = ones
    case 6: raw = 0
    default: raw = UInt64(1) << UInt64(r.u8() % 64)
    }
    return .constant(raw & ones, form: form)
  }

  private func expression(_ r: inout FuzzBytes, depth: Int) -> AmlExpr {
    let kind = r.u8()
    let leaf = depth >= 3 || r.exhausted
    switch kind % (leaf ? 8 : 16) {
    case 0, 1: return constant(&r)
    case 2: return .local(Int(r.u8() % 6))
    case 3: return .named(Int(r.u8()) % named.count)
    case 4: return fields.isEmpty ? .local(0) : .field(Int(r.u8()) % fields.count)
    case 5:
      return created.isEmpty ? .sizeOfBuffer : .bufferField(Int(r.u8()) % created.count)
    case 6: return .bufferByte(index(&r, buffer.count))
    case 7: return .element(index(&r, elements.count))
    case 8, 9, 10:
      let ops: [UInt8] = [0x72, 0x74, 0x77, 0x79, 0x7a, 0x7b, 0x7c, 0x7d, 0x7e, 0x7f, 0x85]
      let op = ops[Int(r.u8()) % ops.count]
      return .binary(op, expression(&r, depth: depth + 1), expression(&r, depth: depth + 1))
    case 11: return .quotient(expression(&r, depth: depth + 1), expression(&r, depth: depth + 1))
    case 12, 13:
      let ops: [UInt8] = [0x80, 0x81, 0x82, 0x92]
      return .unary(ops[Int(r.u8()) % ops.count], expression(&r, depth: depth + 1))
    default:
      let ops: [UInt8] = [0x90, 0x91, 0x93, 0x94, 0x95]
      let op = ops[Int(r.u8()) % ops.count]
      return .logical(op, expression(&r, depth: depth + 1), expression(&r, depth: depth + 1))
    }
  }

  /// An index that is usually inside `count` and sometimes at or past it.
  private func index(_ r: inout FuzzBytes, _ count: Int) -> UInt64 {
    let pick = r.u8()
    if pick & 0xf8 != 0 { return UInt64(Int(pick) % count) }
    switch pick & 3 {
    case 0: return UInt64(count)
    case 1: return UInt64(count) + UInt64(r.u8())
    case 2: return ones
    default: return UInt64(r.u32())
    }
  }

  private func target(_ r: inout FuzzBytes, simple: Bool = false) -> AmlTarget {
    let kind = r.u8()
    switch kind % (simple ? 3 : 8) {
    case 0, 1: return .local(Int(r.u8() % 6))
    case 2: return .named(Int(r.u8()) % named.count)
    case 3, 4: return fields.isEmpty ? .local(1) : .field(Int(r.u8()) % fields.count)
    case 5: return created.isEmpty ? .local(2) : .bufferField(Int(r.u8()) % created.count)
    case 6: return .bufferByte(index(&r, buffer.count))
    default: return .element(index(&r, elements.count))
    }
  }

  private mutating func statements(
    _ r: inout FuzzBytes, depth: Int, loops: Int, budget: inout Int
  ) -> [AmlStatement] {
    var out: [AmlStatement] = []
    let count = depth == 0 ? 1 + Int(r.u8() % 14) : 1 + Int(r.u8() % 4)
    for _ in 0..<count {
      guard budget > 0, !r.exhausted else { break }
      budget -= 1
      let kind = r.u8()
      switch kind % 12 {
      case 0, 1, 2, 3: out.append(.store(expression(&r, depth: 1), target(&r)))
      case 4:
        let ops: [UInt8] = [0x72, 0x74, 0x77, 0x79, 0x7a, 0x7b, 0x7c, 0x7d, 0x7e, 0x7f, 0x85]
        let op = ops[Int(r.u8()) % ops.count]
        out.append(.operate(op, expression(&r, depth: 2), expression(&r, depth: 2), target(&r)))
      case 5:
        out.append(
          .divide(
            expression(&r, depth: 2), expression(&r, depth: 2),
            remainder: r.u8() & 1 == 0 ? .none : target(&r, simple: true),
            quotient: target(&r, simple: true)))
      case 6: out.append(.step(target(&r, simple: true), down: r.u8() & 1 != 0))
      case 7 where depth < 3:
        let predicate = expression(&r, depth: 2)
        let then = statements(&r, depth: depth + 1, loops: loops, budget: &budget)
        let other =
          r.u8() & 1 == 0
          ? nil : statements(&r, depth: depth + 1, loops: loops, budget: &budget)
        out.append(.branch(predicate, then, other))
      case 8 where depth < 3 && loops < 2:
        let turns = UInt64(r.u8() % 6)
        out.append(
          .loop(
            counter: 6 + loops, count: turns,
            statements(&r, depth: depth + 1, loops: loops + 1, budget: &budget)))
      case 9 where depth == 0:
        // Method-local names are created once, so only at the top level.
        let bits = [1, 8, 16, 32, wide ? 64 : 32][Int(r.u8() % 5)]
        let at = index(&r, bits == 1 ? buffer.count * 8 : max(1, buffer.count - bits / 8 + 1))
        out.append(.create(bits: bits, index: at, id: created.count))
        let scaled = at.multipliedReportingOverflow(by: 8)
        created.append((bits == 1 ? at : scaled.overflow ? UInt64.max : scaled.partialValue, bits))
      case 10 where loops > 0: out.append(r.u8() & 1 == 0 ? .breakLoop : .continueLoop)
      case 11 where depth > 0: out.append(.leave(expression(&r, depth: 2)))
      default: out.append(.store(expression(&r, depth: 2), target(&r)))
      }
    }
    return out
  }

  // MARK: Encoding

  func fieldName(_ index: Int) -> [UInt8] { Aml.name(fields[index].name) }
  func createdName(_ id: Int) -> [UInt8] { Aml.name("B\(id < 10 ? "00" : id < 100 ? "0" : "")\(id)") }

  func encode(_ e: AmlExpr) -> [UInt8] {
    switch e {
    case .constant(let value, let form): return Aml.integer(value, wide: wide, form: form)
    case .local(let i): return [0x60 + UInt8(i)]
    case .named(let i): return Aml.name("N00\(i)")
    case .field(let i): return fieldName(i)
    case .bufferField(let id): return createdName(id)
    case .bufferByte(let i):
      return [0x83, 0x88] + Aml.name("BUF0") + Aml.integer(i, wide: wide) + [0x00]
    case .element(let i):
      return [0x83, 0x88] + Aml.name("PKG0") + Aml.integer(i, wide: wide) + [0x00]
    case .sizeOfBuffer: return [0x87] + Aml.name("BUF0")
    case .binary(let op, let a, let b): return [op] + encode(a) + encode(b) + [0x00]
    case .quotient(let a, let b): return [0x78] + encode(a) + encode(b) + [0x00, 0x00]
    case .unary(let op, let a): return [op] + encode(a) + (op == 0x92 ? [] : [0x00])
    case .logical(let op, let a, let b): return [op] + encode(a) + encode(b)
    }
  }

  func encode(_ t: AmlTarget) -> [UInt8] {
    switch t {
    case .none: return [0x00]
    case .local(let i): return [0x60 + UInt8(i)]
    case .named(let i): return Aml.name("N00\(i)")
    case .field(let i): return fieldName(i)
    case .bufferField(let id): return createdName(id)
    case .bufferByte(let i): return [0x88] + Aml.name("BUF0") + Aml.integer(i, wide: wide) + [0x00]
    case .element(let i): return [0x88] + Aml.name("PKG0") + Aml.integer(i, wide: wide) + [0x00]
    }
  }

  func encode(_ list: [AmlStatement]) -> [UInt8] {
    var out: [UInt8] = []
    for s in list {
      switch s {
      case .store(let e, let t): out += [0x70] + encode(e) + encode(t)
      case .operate(let op, let a, let b, let t): out += [op] + encode(a) + encode(b) + encode(t)
      case .divide(let a, let b, let remainder, let quotient):
        out += [0x78] + encode(a) + encode(b) + encode(remainder) + encode(quotient)
      case .step(let t, let down): out += [down ? 0x76 : 0x75] + encode(t)
      case .branch(let predicate, let then, let other):
        out += Aml.ifThen(encode(predicate), encode(then))
        if let other { out += [0xa1] + Aml.package(encode(other)) }
      case .loop(let counter, let count, let body):
        let local = [0x60 + UInt8(counter)]
        out += [0x70] + Aml.integer(count, wide: wide) + local
        out += Aml.whileLoop(local, [0x76] + local + encode(body))
      case .create(let bits, let index, let id):
        let op: UInt8 = bits == 1 ? 0x8d : bits == 8 ? 0x8c : bits == 16 ? 0x8b : bits == 32 ? 0x8a : 0x8f
        out += [op] + Aml.name("BUF0") + Aml.integer(index, wide: wide) + createdName(id)
      case .leave(let e): out += [0xa4] + encode(e)
      case .breakLoop: out.append(0xa5)
      case .continueLoop: out.append(0x9f)
      }
    }
    return out
  }

  /// The definition block's AML, without its table header.
  func aml() -> [UInt8] {
    var out: [UInt8] = []
    for (i, value) in named.enumerated() {
      out += Aml.nameObject("N00\(i)", Aml.integer(value, wide: wide, form: 3))
    }
    out += Aml.nameObject("BUF0", Aml.buffer(buffer))
    var packageBody = [UInt8(elements.count)]
    for value in elements { packageBody += Aml.integer(value, wide: wide) }
    out += Aml.nameObject("PKG0", [0x12] + Aml.package(packageBody))
    out += Aml.region(
      "REG0", space: 0, base: Aml.integer(Self.regionBase),
      length: Aml.integer(UInt64(memory.count)))
    out += Aml.region("REG1", space: 0, base: Aml.integer(Self.bankBase), length: [0x0a, 0x02])
    out +=
      [0x5b, 0x81]
      + Aml.package(Aml.name("REG1") + [0x01] + Aml.name("IDX0") + [0x08] + Aml.name("DAT0") + [0x08])
    for group in groups {
      var list: [UInt8] = []
      for (gap, field) in group.layout {
        if gap > 0 { list += [0x00] + Aml.number(gap) }
        list += fieldName(field) + Aml.number(fields[field].bits)
      }
      if group.indexed {
        out += [0x5b, 0x86] + Aml.package(Aml.name("IDX0") + Aml.name("DAT0") + [group.flags] + list)
      } else {
        out += [0x5b, 0x81] + Aml.package(Aml.name("REG0") + [group.flags] + list)
      }
    }
    var method: [UInt8] = []
    for (i, value) in locals.enumerated() {
      method += [0x70] + Aml.integer(value, wide: wide) + [0x60 + UInt8(i)]
    }
    method += encode(body) + [0xa4] + encode(result)
    out += Aml.method("MAIN", method)
    return out
  }
}
