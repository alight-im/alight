/// Evaluates an `AmlProgram` the way ACPI 6.5 chapter 19 defines its
/// operators. State persists between runs of the method, as a namespace's
/// does; locals and method-local buffer fields do not.
struct AmlModel {
  enum Flow {
    case next, breakLoop, continueLoop
    case returned(UInt64)
  }
  enum Created { case absent, sound, outside }

  let program: AmlProgram
  var named: [UInt64]
  var buffer: [UInt8]
  var elements: [UInt64]
  var memory: [UInt8]
  var bank: [UInt8]
  var locals: [UInt64] = []
  var created: [Created] = []
  /// The run reached a construct an interpreter may refuse or serve: a
  /// field whose last access unit ends past its region, or a buffer field
  /// declared past its buffer.
  var mayFail = false
  /// The run ended in a field store that fails part of the way through.
  var partial = false

  init(_ program: AmlProgram) {
    self.program = program
    named = program.named
    buffer = program.buffer
    elements = program.elements
    memory = program.memory
    bank = program.bank
  }

  var ones: UInt64 { program.ones }

  mutating func run() -> Result<UInt64, AmlStop> {
    locals = program.locals
    created = [Created](repeating: .absent, count: program.created.count)
    mayFail = false
    partial = false
    do {
      if case .returned(let value) = try execute(program.body) { return .success(value) }
      return .success(try value(program.result))
    } catch let stop as AmlStop { return .failure(stop) } catch { return .failure(.range) }
  }

  // MARK: Bits

  private func bits(_ bytes: [UInt8], _ bit: Int, _ count: Int) -> UInt64 {
    var out: UInt64 = 0
    for i in 0..<count where bytes[(bit + i) / 8] >> UInt8((bit + i) % 8) & 1 != 0 {
      out |= UInt64(1) << UInt64(i)
    }
    return out
  }

  private func put(_ bytes: inout [UInt8], _ bit: Int, _ value: Bool) {
    guard bit / 8 < bytes.count else { return }
    if value { bytes[bit / 8] |= UInt8(1) << UInt8(bit % 8) } else {
      bytes[bit / 8] &= ~(UInt8(1) << UInt8(bit % 8))
    }
  }

  /// False when the field's own bits leave its region; notes a last access
  /// unit that does.
  private mutating func reach(_ field: AmlField) -> Bool {
    let size = field.indexed ? bank.count : memory.count
    guard field.bit + field.bits <= size * 8 else { return false }
    let unit = field.access * 8
    if ((field.bit + field.bits - 1) / unit + 1) * field.access > size { mayFail = true }
    return true
  }

  private mutating func readField(_ index: Int) throws -> UInt64 {
    let field = program.fields[index]
    guard reach(field) else { throw AmlStop.range }
    return bits(field.indexed ? bank : memory, field.bit, field.bits)
  }

  private mutating func writeField(_ index: Int, _ value: UInt64) throws {
    let field = program.fields[index]
    guard reach(field) else {
      partial = true
      throw AmlStop.range
    }
    let unit = field.access * 8
    var bytes = field.indexed ? bank : memory
    var at = field.bit / unit * unit
    while at < field.bit + field.bits {
      for position in at..<(at + unit) {
        if position >= field.bit, position < field.bit + field.bits {
          put(&bytes, position, value >> UInt64(position - field.bit) & 1 != 0)
        } else if field.update != 0 {
          put(&bytes, position, field.update == 1)
        }
      }
      at += unit
    }
    if field.indexed { bank = bytes } else { memory = bytes }
  }

  private func bufferRange(_ id: Int) throws -> (Int, Int) {
    guard created[id] == .sound else { throw AmlStop.range }
    return (Int(program.created[id].bit), program.created[id].bits)
  }

  // MARK: Evaluation

  private func truth(_ condition: Bool) -> UInt64 { condition ? ones : 0 }

  private func compute(_ op: UInt8, _ a: UInt64, _ b: UInt64) throws -> UInt64 {
    let width = UInt64(program.integerBits)
    switch op {
    case 0x72: return (a &+ b) & ones
    case 0x74: return (a &- b) & ones
    case 0x77: return (a &* b) & ones
    case 0x79: return b >= width ? 0 : (a << b) & ones
    case 0x7a: return b >= width ? 0 : a >> b
    case 0x7b: return a & b
    case 0x7c: return ~(a & b) & ones
    case 0x7d: return a | b
    case 0x7e: return ~(a | b) & ones
    case 0x7f: return a ^ b
    default:
      guard b != 0 else { throw AmlStop.divideByZero }
      return a % b
    }
  }

  mutating func value(_ e: AmlExpr) throws -> UInt64 {
    switch e {
    case .constant(let value, _): return value
    case .local(let i): return locals[i]
    case .named(let i): return named[i]
    case .field(let i): return try readField(i)
    case .bufferField(let id):
      let (bit, count) = try bufferRange(id)
      return bits(buffer, bit, count)
    case .bufferByte(let i):
      guard i < UInt64(buffer.count) else { throw AmlStop.range }
      return UInt64(buffer[Int(i)])
    case .element(let i):
      guard i < UInt64(elements.count) else { throw AmlStop.range }
      return elements[Int(i)]
    case .sizeOfBuffer: return UInt64(buffer.count)
    case .binary(let op, let a, let b):
      let x = try value(a)
      return try compute(op, x, try value(b))
    case .quotient(let a, let b):
      let x = try value(a)
      let y = try value(b)
      guard y != 0 else { throw AmlStop.divideByZero }
      return x / y
    case .unary(let op, let a):
      let x = try value(a)
      switch op {
      case 0x80: return ~x & ones
      case 0x81: return x == 0 ? 0 : UInt64(64 - x.leadingZeroBitCount)
      case 0x82: return x == 0 ? 0 : UInt64(x.trailingZeroBitCount + 1)
      default: return truth(x == 0)
      }
    case .logical(let op, let a, let b):
      let x = try value(a)
      let y = try value(b)
      switch op {
      case 0x90: return truth(x != 0 && y != 0)
      case 0x91: return truth(x != 0 || y != 0)
      case 0x93: return truth(x == y)
      case 0x94: return truth(x > y)
      default: return truth(x < y)
      }
    }
  }

  private mutating func store(_ value: UInt64, _ t: AmlTarget) throws {
    switch t {
    case .none: break
    case .local(let i): locals[i] = value
    case .named(let i): named[i] = value
    case .field(let i): try writeField(i, value)
    case .bufferField(let id):
      let (bit, count) = try bufferRange(id)
      for i in 0..<count { put(&buffer, bit + i, value >> UInt64(i) & 1 != 0) }
    case .bufferByte(let i):
      guard i < UInt64(buffer.count) else { throw AmlStop.range }
      buffer[Int(i)] = UInt8(truncatingIfNeeded: value)
    case .element(let i):
      guard i < UInt64(elements.count) else { throw AmlStop.range }
      elements[Int(i)] = value
    }
  }

  private mutating func execute(_ list: [AmlStatement]) throws -> Flow {
    for s in list {
      switch s {
      case .store(let e, let t): try store(try value(e), t)
      case .operate(let op, let a, let b, let t):
        let x = try value(a)
        try store(try compute(op, x, try value(b)), t)
      case .divide(let a, let b, let remainder, let quotient):
        let x = try value(a)
        let y = try value(b)
        guard y != 0 else { throw AmlStop.divideByZero }
        try store(x % y, remainder)
        try store(x / y, quotient)
      case .step(let t, let down):
        switch t {
        case .local(let i): locals[i] = (down ? locals[i] &- 1 : locals[i] &+ 1) & ones
        case .named(let i): named[i] = (down ? named[i] &- 1 : named[i] &+ 1) & ones
        default: break
        }
      case .branch(let predicate, let then, let other):
        let flow: Flow
        if try value(predicate) != 0 { flow = try execute(then) } else if let other {
          flow = try execute(other)
        } else {
          flow = .next
        }
        if case .next = flow { continue }
        return flow
      case .loop(let counter, let count, let body):
        locals[counter] = count
        turns: while locals[counter] != 0 {
          locals[counter] -= 1
          switch try execute(body) {
          case .next, .continueLoop: continue
          case .breakLoop: break turns
          case .returned(let value): return .returned(value)
          }
        }
      case .create(let bits, _, let id):
        let bit = program.created[id].bit
        let end = bit.addingReportingOverflow(UInt64(bits))
        if end.overflow || end.partialValue > UInt64(buffer.count * 8) {
          created[id] = .outside
          mayFail = true
        } else {
          created[id] = .sound
        }
      case .leave(let e): return .returned(try value(e))
      case .breakLoop: return .breakLoop
      case .continueLoop: return .continueLoop
      }
    }
    return .next
  }
}
