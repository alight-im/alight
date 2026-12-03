// What the verifier proves about one function's values: the unsigned range
// of an integer, the memory a pointer can address, and how many times a loop
// header can run. Every answer is conservative: a value the analysis cannot
// follow has its type's whole range, a pointer it cannot follow addresses
// nothing, and a loop it cannot count has no bound.

struct Span: Equatable {
  var lo: UInt64
  var hi: UInt64

  static func full(_ bits: Int) -> Span { Span(lo: 0, hi: integerMask(bits)) }

  func union(_ other: Span) -> Span {
    Span(lo: lo < other.lo ? lo : other.lo, hi: hi > other.hi ? hi : other.hi)
  }
}

enum AddressRoot: Equatable {
  /// The hook context the kernel hands the entry point.
  case context
  /// A stack slot, named by the value that allocates it.
  case stack(Int)
  case global(String)
}

/// Every address a pointer can hold: `root` plus a byte offset between `lo`
/// and `hi` that differs from `lo` by a multiple of `step`.
struct Address {
  var root: AddressRoot
  var lo: Int64
  var hi: Int64
  var step: UInt64
}

private func cover(_ value: UInt64) -> UInt64 {
  value == 0 ? 0 : UInt64.max >> UInt64(value.leadingZeroBitCount)
}

private func divisor(_ a: UInt64, _ b: UInt64) -> UInt64 {
  var x = a
  var y = b
  while y != 0 { (x, y) = (y, x % y) }
  return x
}

func arithmetic(_ operation: IRBinary, _ a: Span, _ b: Span, _ mask: UInt64) -> Span {
  let full = Span(lo: 0, hi: mask)
  switch operation {
  case .add:
    let (sum, overflow) = a.hi.addingReportingOverflow(b.hi)
    return overflow || sum > mask ? full : Span(lo: a.lo + b.lo, hi: sum)
  case .sub:
    return a.lo >= b.hi ? Span(lo: a.lo - b.hi, hi: a.hi - b.lo) : full
  case .mul:
    let (product, overflow) = a.hi.multipliedReportingOverflow(by: b.hi)
    return overflow || product > mask ? full : Span(lo: a.lo * b.lo, hi: product)
  case .and:
    return Span(lo: 0, hi: a.hi < b.hi ? a.hi : b.hi)
  case .or:
    return Span(lo: a.lo > b.lo ? a.lo : b.lo, hi: cover(a.hi > b.hi ? a.hi : b.hi))
  case .xor:
    return Span(lo: 0, hi: cover(a.hi > b.hi ? a.hi : b.hi))
  case .urem:
    guard b.lo > 0 else { return Span(lo: 0, hi: a.hi) }
    return Span(lo: 0, hi: a.hi < b.hi - 1 ? a.hi : b.hi - 1)
  case .udiv:
    return b.lo > 0 ? Span(lo: a.lo / b.hi, hi: a.hi / b.lo) : Span(lo: 0, hi: a.hi)
  case .shl:
    guard b.lo == b.hi, b.lo < 64, a.hi <= mask >> b.lo else { return full }
    return Span(lo: a.lo << b.lo, hi: a.hi << b.lo)
  case .lshr:
    guard b.lo == b.hi, b.lo < 64 else { return Span(lo: 0, hi: a.hi) }
    return Span(lo: a.lo >> b.lo, hi: a.hi >> b.lo)
  default:
    return full
  }
}

struct FunctionAnalysis {
  let module: IRModule
  let function: IRFunction
  let flow: IRFlow
  private(set) var definitionBlock: [Int]
  private var definitionIndex: [Int]
  private var parameterType: [IRType?]
  private var spans: [Span?]
  private var busy: [Bool]
  private var induction: [Int: Span] = [:]
  private var addresses: [Int: Address?] = [:]
  /// Bytes of each stack slot whose size is a constant.
  private(set) var slotBytes: [Int: UInt64] = [:]
  /// The most times each loop's header can run; nil when unproven.
  private(set) var loopBounds: [UInt64?] = []

  init(_ module: IRModule, _ function: IRFunction) {
    self.module = module
    self.function = function
    flow = IRFlow(function)
    definitionBlock = [Int](repeating: -1, count: function.valueCount)
    definitionIndex = [Int](repeating: -1, count: function.valueCount)
    parameterType = [IRType?](repeating: nil, count: function.valueCount)
    spans = [Span?](repeating: nil, count: function.valueCount)
    busy = [Bool](repeating: false, count: function.valueCount)
    for (index, value) in function.parameters.enumerated() {
      parameterType[value] = function.parameterTypes[index]
    }
    for (number, block) in function.blocks.enumerated() where flow.reachable(number) {
      for (index, instruction) in block.instructions.enumerated() where instruction.result >= 0 {
        definitionBlock[instruction.result] = number
        definitionIndex[instruction.result] = index
        if instruction.kind == .alloca, case .constant(let count) = instruction.operands[0],
          let bytes = module.size(instruction.operandType)
        {
          let (total, overflow) = bytes.multipliedReportingOverflow(by: count)
          if !overflow { slotBytes[instruction.result] = total }
        }
      }
    }
    guard flow.reducible else { return }
    // Outer loops first, so an inner loop's limits can use the range the
    // outer loop gives its counter.
    loopBounds = [UInt64?](repeating: nil, count: flow.loops.count)
    var loop = flow.loops.count - 1
    while loop >= 0 {
      loopBounds[loop] = bound(of: loop)
      loop -= 1
    }
  }

  func definition(_ value: Int) -> IRInstruction? {
    guard value >= 0, value < definitionBlock.count, definitionBlock[value] >= 0 else { return nil }
    return function.blocks[definitionBlock[value]].instructions[definitionIndex[value]]
  }

  func bits(_ type: IRType) -> Int {
    if case .integer(let bits) = module.resolved(type), bits <= 64 { return bits }
    return 64
  }

  private func bits(of value: Int) -> Int {
    if let type = parameterType[value] { return bits(type) }
    if let instruction = definition(value) { return bits(instruction.type) }
    return 64
  }

  func isContextParameter(_ value: Int) -> Bool {
    guard value >= 0, value < parameterType.count, let type = parameterType[value] else { return false }
    return module.resolved(type) == .pointer
  }

  // MARK: Ranges

  mutating func span(_ value: IRValue, _ bits: Int, _ depth: Int = 0) -> Span {
    switch value {
    case .constant(let constant): return Span(lo: constant, hi: constant)
    case .local(let id):
      let found = localSpan(id, depth)
      return found.hi <= integerMask(bits) ? found : .full(bits)
    default: return .full(bits)
    }
  }

  private mutating func localSpan(_ id: Int, _ depth: Int) -> Span {
    if let known = spans[id] { return known }
    if let counter = induction[id] {
      spans[id] = counter
      return counter
    }
    let width = bits(of: id)
    guard depth < 48, !busy[id], let instruction = definition(id) else { return .full(width) }
    busy[id] = true
    let result = computed(instruction, width, depth + 1)
    busy[id] = false
    spans[id] = result
    return result
  }

  private mutating func computed(_ instruction: IRInstruction, _ width: Int, _ depth: Int) -> Span {
    let mask = integerMask(width)
    let full = Span.full(width)
    switch instruction.kind {
    case .binary(let operation):
      let a = span(instruction.operands[0], width, depth)
      let b = span(instruction.operands[1], width, depth)
      return arithmetic(operation, a, b, mask)
    case .compare:
      return Span(lo: 0, hi: 1)
    case .cast(let cast):
      let from = bits(instruction.operandType)
      let source = span(instruction.operands[0], from, depth)
      switch cast {
      case .zext: return source
      case .trunc: return source.hi <= mask ? source : full
      case .sext: return source.hi <= integerMask(from) >> 1 ? source : full
      default: return full
      }
    case .select:
      return span(instruction.operands[1], width, depth)
        .union(span(instruction.operands[2], width, depth))
    case .phi:
      guard var result = instruction.operands.first.map({ span($0, width, depth) })
      else { return full }
      for operand in instruction.operands.dropFirst() {
        result = result.union(span(operand, width, depth))
      }
      return result
    case .freeze:
      return span(instruction.operands[0], width, depth)
    case .call(.direct(let name)):
      guard instruction.operands.count == 2 else { return full }
      let a = span(instruction.operands[0], width, depth)
      let b = span(instruction.operands[1], width, depth)
      if name.hasPrefix("llvm.umin.") {
        return Span(lo: a.lo < b.lo ? a.lo : b.lo, hi: a.hi < b.hi ? a.hi : b.hi)
      }
      if name.hasPrefix("llvm.umax.") {
        return Span(lo: a.lo > b.lo ? a.lo : b.lo, hi: a.hi > b.hi ? a.hi : b.hi)
      }
      return full
    case .extractValue(let index):
      guard case .local(let source) = instruction.operands[0], let call = definition(source),
        case .call(.direct(let name)) = call.kind, call.operands.count == 2,
        let operation = overflowOperation(name)
      else { return full }
      if index == 1 { return Span(lo: 0, hi: 1) }
      let a = span(call.operands[0], width, depth)
      let b = span(call.operands[1], width, depth)
      let result = arithmetic(operation.0, a, b, mask)
      if operation.signed, a.hi > mask >> 1 || b.hi > mask >> 1 || result.hi > mask >> 1 {
        return full
      }
      return result
    default:
      return full
    }
  }

  private func overflowOperation(_ name: String) -> (IRBinary, signed: Bool)? {
    if name.hasPrefix("llvm.uadd.with.overflow.") { return (.add, false) }
    if name.hasPrefix("llvm.usub.with.overflow.") { return (.sub, false) }
    if name.hasPrefix("llvm.umul.with.overflow.") { return (.mul, false) }
    if name.hasPrefix("llvm.sadd.with.overflow.") { return (.add, true) }
    if name.hasPrefix("llvm.ssub.with.overflow.") { return (.sub, true) }
    if name.hasPrefix("llvm.smul.with.overflow.") { return (.mul, true) }
    return nil
  }

  /// The range of `value` where `block` runs: its own range narrowed by each
  /// comparison whose outcome is the only way into a dominating block.
  mutating func refined(_ value: IRValue, _ width: Int, at block: Int, _ depth: Int = 0) -> Span {
    var result = span(value, width)
    guard case .local(let id) = value, block >= 0, flow.reachable(block) else { return result }
    // A value computed from narrowed values is narrowed with them.
    if depth < 3, let instruction = definition(id) {
      var derived: Span?
      switch instruction.kind {
      case .binary(let operation):
        let a = refined(instruction.operands[0], width, at: block, depth + 1)
        let b = refined(instruction.operands[1], width, at: block, depth + 1)
        derived = arithmetic(operation, a, b, integerMask(width))
      case .cast(.zext):
        derived = refined(
          instruction.operands[0], bits(instruction.operandType), at: block, depth + 1)
      case .call(.direct(let name)) where instruction.operands.count == 2:
        let a = refined(instruction.operands[0], width, at: block, depth + 1)
        let b = refined(instruction.operands[1], width, at: block, depth + 1)
        if name.hasPrefix("llvm.umin.") {
          derived = Span(lo: a.lo < b.lo ? a.lo : b.lo, hi: a.hi < b.hi ? a.hi : b.hi)
        } else if name.hasPrefix("llvm.umax.") {
          derived = Span(lo: a.lo > b.lo ? a.lo : b.lo, hi: a.hi > b.hi ? a.hi : b.hi)
        }
      default: break
      }
      if let derived {
        if derived.lo > result.lo { result.lo = derived.lo }
        if derived.hi < result.hi { result.hi = derived.hi }
      }
    }
    var current = block
    var steps = 0
    while current != 0, steps < 64 {
      steps += 1
      let above = flow.immediateDominator[current]
      defer { current = above }
      guard flow.predecessors[current].count == 1, flow.predecessors[current][0] == above,
        let last = function.blocks[above].instructions.last, last.kind == .conditionalBranch,
        last.targets[0] != last.targets[1], case .local(let flag) = last.operands[0],
        let test = definition(flag), case .compare(var predicate) = test.kind
      else { continue }
      let compared = bits(test.operandType)
      guard compared == width else { continue }
      let other: IRValue
      if test.operands[0] == .local(id) {
        other = test.operands[1]
      } else if test.operands[1] == .local(id) {
        other = test.operands[0]
        predicate = swapped(predicate)
      } else {
        continue
      }
      if last.targets[0] != current { predicate = inverted(predicate) }
      let limit = span(other, width)
      let positive = integerMask(width) >> 1
      switch predicate {
      case .slt, .sle, .sgt, .sge:
        guard result.hi <= positive, limit.hi <= positive else { continue }
      default: break
      }
      switch predicate {
      case .ult, .slt:
        if limit.hi > 0, limit.hi - 1 < result.hi { result.hi = limit.hi - 1 }
      case .ule, .sle:
        if limit.hi < result.hi { result.hi = limit.hi }
      case .ugt, .sgt:
        if limit.lo < UInt64.max, limit.lo + 1 > result.lo { result.lo = limit.lo + 1 }
      case .uge, .sge:
        if limit.lo > result.lo { result.lo = limit.lo }
      case .eq:
        if limit.lo > result.lo { result.lo = limit.lo }
        if limit.hi < result.hi { result.hi = limit.hi }
      case .ne:
        guard limit.lo == limit.hi, result.lo < result.hi else { break }
        if limit.lo == result.lo {
          result.lo += 1
        } else if limit.lo == result.hi {
          result.hi -= 1
        }
      }
    }
    // A contradiction means the block cannot run with this value at all.
    return result.lo <= result.hi ? result : span(value, width)
  }

  // MARK: Pointers

  mutating func address(_ value: IRValue, _ depth: Int = 0) -> Address? {
    switch value {
    case .global(let name): return Address(root: .global(name), lo: 0, hi: 0, step: 0)
    case .globalOffset(let name, let offset):
      return Address(root: .global(name), lo: offset, hi: offset, step: 0)
    case .local(let id):
      if let known = addresses[id] { return known }
      let found = localAddress(id, depth)
      addresses[id] = .some(found)
      return found
    default: return nil
    }
  }

  private mutating func localAddress(_ id: Int, _ depth: Int) -> Address? {
    if isContextParameter(id) { return Address(root: .context, lo: 0, hi: 0, step: 0) }
    guard depth < 32, let instruction = definition(id) else { return nil }
    switch instruction.kind {
    case .alloca:
      return slotBytes[id] == nil ? nil : Address(root: .stack(id), lo: 0, hi: 0, step: 0)
    case .elementPointer:
      guard var result = address(instruction.operands[0], depth + 1) else { return nil }
      var type = instruction.operandType
      var position = 1
      while position < instruction.operands.count {
        let first = position == 1
        let width = bits(instruction.operandTypes[position])
        if case .constant(let constant) = instruction.operands[position] {
          guard
            let step = module.elementStep(
              &type, index: signExtended(constant, width), first: first)
          else { return nil }
          result.lo += step
          result.hi += step
        } else {
          let element: IRType
          if first {
            element = type
          } else if case .array(_, let inner) = module.resolved(type) {
            element = inner
            type = inner
          } else {
            return nil
          }
          let range = refined(
            instruction.operands[position], width, at: definitionBlock[id])
          guard let bytes = module.size(element), bytes <= 1 << 20, range.hi < 1 << 31
          else { return nil }
          result.lo += Int64(range.lo * bytes)
          result.hi += Int64(range.hi * bytes)
          result.step = divisor(result.step, bytes)
        }
        guard result.lo > -(1 << 40), result.hi < 1 << 40 else { return nil }
        position += 1
      }
      return result
    default:
      return nil
    }
  }

  // MARK: Loop bounds

  /// `value` as a loop counter plus a constant.
  private func counter(_ value: IRValue, header: Int) -> (phi: Int, offset: Int64)? {
    var current = value
    var offset: Int64 = 0
    var steps = 0
    while steps < 8, case .local(let id) = current, let instruction = definition(id) {
      steps += 1
      if instruction.kind == .phi {
        return definitionBlock[id] == header ? (id, offset) : nil
      }
      guard case .binary(let operation) = instruction.kind,
        case .constant(let constant) = instruction.operands[1]
      else { return nil }
      let signed = signExtended(constant, bits(instruction.type))
      guard signed > -(1 << 20), signed < 1 << 20 else { return nil }
      if operation == .add {
        offset += signed
      } else if operation == .sub {
        offset -= signed
      } else {
        return nil
      }
      current = instruction.operands[0]
    }
    return nil
  }

  private func invariant(_ value: IRValue, in loop: Int) -> Bool {
    switch value {
    case .constant: return true
    case .local(let id):
      let block = definitionBlock[id]
      return block < 0 ? parameterType[id] != nil : !flow.contains(loop, block)
    default: return false
    }
  }

  private mutating func bound(of loop: Int) -> UInt64? {
    let shape = flow.loops[loop]
    var best: UInt64?
    for block in shape.blocks {
      guard let last = function.blocks[block].instructions.last,
        last.kind == .conditionalBranch
      else { continue }
      let staysOnTrue = flow.contains(loop, last.targets[0])
      guard staysOnTrue != flow.contains(loop, last.targets[1]),
        shape.latches.allSatisfy({ flow.dominates(block, $0) }),
        case .local(let flag) = last.operands[0], let test = definition(flag),
        case .compare(let predicate) = test.kind
      else { continue }
      let stay = staysOnTrue ? predicate : inverted(predicate)
      if let count = trips(loop, test, stay, exiting: block), best == nil || count < best! {
        best = count
      }
    }
    return best
  }

  /// The most times the header runs when the loop continues only while
  /// `stay` holds between the test's operands.
  private mutating func trips(
    _ loop: Int, _ test: IRInstruction, _ stay: IRPredicate, exiting: Int
  ) -> UInt64? {
    let header = flow.loops[loop].header
    var predicate = stay
    var limitValue = test.operands[1]
    var counted = counter(test.operands[0], header: header)
    if counted == nil || !invariant(limitValue, in: loop) {
      counted = counter(test.operands[1], header: header)
      limitValue = test.operands[0]
      predicate = swapped(stay)
    }
    guard let (phi, offset) = counted, invariant(limitValue, in: loop),
      let node = definition(phi), case .integer(let width) = module.resolved(node.type),
      width <= 64, bits(test.operandType) == width
    else { return nil }

    // One constant step on every way round, and the range of every start.
    var step: Int64 = 0
    var start: Span?
    for (position, operand) in node.operands.enumerated() {
      let from = node.targets[position]
      guard flow.reachable(from) else { continue }
      if flow.contains(loop, from) {
        guard let (same, moved) = counter(operand, header: header), same == phi, moved != 0,
          step == 0 || step == moved
        else { return nil }
        step = moved
      } else {
        let range = refined(operand, width, at: from)
        start = start.map { $0.union(range) } ?? range
      }
    }
    let limit = refined(limitValue, width, at: exiting)
    let ceiling: UInt64 = 1 << 40
    guard step != 0, let first = start, first.hi < ceiling, limit.hi < ceiling else { return nil }
    let most = width >= 63 ? Int64.max : Int64(integerMask(width))
    let signedMost = width == 64 ? Int64.max : Int64(integerMask(width) >> 1)
    let low = Int64(first.lo) + offset
    let high = Int64(first.hi) + offset
    guard low >= 0, high <= most else { return nil }
    let limitLow = Int64(limit.lo)
    let limitHigh = Int64(limit.hi)

    if step > 0 {
      // Continues while the compared value is below `edge`.
      let edge: Int64
      switch predicate {
      case .ult: edge = limitHigh
      case .ule: edge = limitHigh + 1
      case .slt:
        guard limitHigh + step - 1 <= signedMost, high <= signedMost else { return nil }
        edge = limitHigh
      case .sle:
        guard limitHigh + step <= signedMost, high <= signedMost else { return nil }
        edge = limitHigh + 1
      case .ne:
        guard step == 1, high <= limitLow else { return nil }
        edge = limitHigh
      default: return nil
      }
      guard edge + step - 1 <= most else { return nil }
      let distance = edge - low
      let rounds = distance <= 0 ? 0 : (distance + step - 1) / step
      let top = edge + step - 1 - offset
      let last = top > Int64(first.hi) ? top : Int64(first.hi)
      if last >= 0, last <= most {
        induction[phi] = Span(lo: first.lo, hi: UInt64(last))
        spans[phi] = nil
      }
      return UInt64(rounds) + 1
    }
    let pace = -step
    // Continues while the compared value is above `edge`.
    let edge: Int64
    switch predicate {
    case .ugt: edge = limitLow
    case .uge:
      guard limitLow >= 1 else { return nil }
      edge = limitLow - 1
    case .sgt:
      guard high <= signedMost, limitHigh <= signedMost else { return nil }
      edge = limitLow
    case .sge:
      guard high <= signedMost, limitHigh <= signedMost, limitLow >= 1 else { return nil }
      edge = limitLow - 1
    case .ne:
      guard pace == 1, low >= limitHigh else { return nil }
      edge = limitLow
    default: return nil
    }
    guard edge - pace + 1 >= 0 else { return nil }
    let distance = high - edge
    let rounds = distance <= 0 ? 0 : (distance + pace - 1) / pace
    let bottom = edge - pace + 1 - offset
    let least = bottom < Int64(first.lo) ? bottom : Int64(first.lo)
    if least >= 0 {
      induction[phi] = Span(lo: UInt64(least), hi: first.hi)
      spans[phi] = nil
    }
    return UInt64(rounds) + 1
  }
}

func swapped(_ predicate: IRPredicate) -> IRPredicate {
  switch predicate {
  case .eq: return .eq
  case .ne: return .ne
  case .ult: return .ugt
  case .ule: return .uge
  case .ugt: return .ult
  case .uge: return .ule
  case .slt: return .sgt
  case .sle: return .sge
  case .sgt: return .slt
  case .sge: return .sle
  }
}

func inverted(_ predicate: IRPredicate) -> IRPredicate {
  switch predicate {
  case .eq: return .ne
  case .ne: return .eq
  case .ult: return .uge
  case .ule: return .ugt
  case .ugt: return .ule
  case .uge: return .ult
  case .slt: return .sge
  case .sle: return .sgt
  case .sgt: return .sle
  case .sge: return .slt
  }
}
