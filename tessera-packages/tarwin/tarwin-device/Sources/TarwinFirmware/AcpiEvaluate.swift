/// AML expressions (ACPI 6.5 §20.2.5.4) evaluated directly from byte code.

/// Where a SuperName or Target designates.
import TarwinDevice

enum AcpiPlace {
  case null
  case debug
  case local(Int)
  case argument(Int)
  case node(Int32)
  case reference(AcpiReference)
}

extension AcpiInterpreter {
  // MARK: Operands

  mutating func integer(_ c: inout AcpiCursor) throws(AcpiError) -> UInt64 {
    try toInteger(try evaluate(&c))
  }

  /// A SuperName or Target operand.
  mutating func place(_ c: inout AcpiCursor, naming: Bool = false)
    throws(AcpiError) -> AcpiPlace
  {
    guard let opcode = peek(c) else { throw .malformed }
    switch opcode {
    case 0x00:
      c.pc += 1
      return .null
    case 0x60...0x67:
      c.pc += 1
      return .local(Int(opcode - 0x60))
    case 0x68...0x6e:
      c.pc += 1
      guard Int(opcode - 0x68) < frames[frames.count - 1].arguments.count else { throw .type }
      return .argument(Int(opcode - 0x68))
    case 0x5b where peek(c, 1) == 0x31:
      c.pc += 2
      return .debug
    default:
      if isNameStart(opcode) {
        let path = try parsePath(&c)
        guard let node = resolve(path, from: scope) else { throw .notFound }
        if !naming, case .method = nodes[Int(node)].object {
          // A method invocation that returns a reference.
          guard case .reference(let reference) = try call(node, &c) else { throw .type }
          return .reference(reference)
        }
        return .node(node)
      }
      // RefOf, DerefOf, Index.
      guard case .reference(let reference) = try evaluate(&c) else { throw .type }
      return .reference(reference)
    }
  }

  /// A named object used as a value.
  mutating func call(_ node: Int32, _ c: inout AcpiCursor) throws(AcpiError) -> AcpiValue {
    switch nodes[Int(node)].object {
    case .value(let value): return value
    case .field(let field): return try readField(field, node)
    case .bufferField(let buffer, let bit, let bits, let wide):
      return bufferFieldValue(buffer, bit: bit, bits: bits, wide: wide)
    case .method(let method):
      var arguments: [AcpiValue] = []
      arguments.reserveCapacity(Int(method.arguments))
      for _ in 0..<method.arguments { arguments.append(try evaluate(&c)) }
      return try invoke(node, method, arguments)
    case .interfaceQuery:
      guard case .string(let name) = try evaluate(&c) else { throw .type }
      // Always a 64-bit Ones, as ACPICA answers.
      return .integer(host.supportsInterface(name.bytes) ? .max : 0)
    default:
      return .reference(.node(id(node)))
    }
  }

  mutating func invoke(_ node: Int32, _ method: AcpiMethod, _ arguments: [AcpiValue])
    throws(AcpiError) -> AcpiValue
  {
    guard arguments.count == Int(method.arguments) else { throw .type }
    try enter()
    frames.append(
      AcpiFrame(
        serial: nextFrame, block: method.block, scope: node,
        locals: [AcpiValue](repeating: .uninitialized, count: 8), arguments: arguments,
        base: nodes.count, method: true))
    nextFrame &+= 1
    var body = AcpiCursor(block: method.block, pc: method.start, end: method.end)
    let flow: AcpiFlow
    do throws(AcpiError) { flow = try executeList(&body) } catch {
      leave()
      throw error
    }
    leave()
    switch flow {
    case .next: return .uninitialized
    case .returned(let value): return value
    default: throw .malformed
    }
  }

  private mutating func leave() {
    let frame = frames.removeLast()
    truncate(to: frame.base)
    depth -= 1
  }

  // MARK: Reading and storing

  func frameIndex(_ serial: UInt32) -> Int? {
    var i = frames.count - 1
    while i >= 0 {
      if frames[i].serial == serial { return i }
      i -= 1
    }
    return nil
  }

  /// The object a reference designates; no method runs.
  mutating func dereference(_ reference: AcpiReference) throws(AcpiError) -> AcpiValue {
    switch reference {
    case .node(let id):
      guard let node = live(id) else { throw .notFound }
      return try nodeValue(node)
    case .local(let serial, let index):
      guard let frame = frameIndex(serial) else { throw .notFound }
      return frames[frame].locals[Int(index)]
    case .argument(let serial, let index):
      guard let frame = frameIndex(serial) else { throw .notFound }
      return frames[frame].arguments[Int(index)]
    case .element(let package, let index):
      guard index < package.elements.count else { throw .range }
      let element = package.elements[index]
      // A name in a package stands for the named data object itself.
      if case .reference(.node(let id)) = element, let node = live(id),
        case .value(let value) = nodes[Int(node)].object
      {
        return value
      }
      if case .reference(.unresolved(let path, let scope)) = element {
        guard let node = lookup(path.bytes, from: scope) else { throw .notFound }
        if case .value(let value) = nodes[Int(node.index)].object { return value }
        return .reference(.node(node))
      }
      if case .uninitialized = element { throw .type }
      return element
    case .byte(let bytes, let index):
      guard index < bytes.bytes.count else { throw .range }
      return .integer(UInt64(bytes.bytes[index]))
    case .unresolved(let path, let scope):
      guard let node = lookup(path.bytes, from: scope) else { throw .notFound }
      return try nodeValue(node.index)
    }
  }

  mutating func nodeValue(_ node: Int32) throws(AcpiError) -> AcpiValue {
    switch nodes[Int(node)].object {
    case .value(let value): return value
    case .field(let field): return try readField(field, node)
    case .bufferField(let buffer, let bit, let bits, let wide):
      return bufferFieldValue(buffer, bit: bit, bits: bits, wide: wide)
    default: return .reference(.node(id(node)))
    }
  }

  mutating func read(_ place: AcpiPlace) throws(AcpiError) -> AcpiValue {
    switch place {
    case .null, .debug: throw .type
    case .local(let index): return frames[frames.count - 1].locals[index]
    case .argument(let index): return frames[frames.count - 1].arguments[index]
    case .node(let node): return try nodeValue(node)
    case .reference(let reference): return try dereference(reference)
    }
  }

  /// A value with any chain of references followed to the object named,
  /// for the operators that look through references (SizeOf, ObjectType).
  mutating func follow(_ value: AcpiValue) throws(AcpiError) -> AcpiValue {
    var value = value
    var hops = 0
    while case .reference(let reference) = value {
      guard hops < 8 else { throw .type }
      hops += 1
      let next = try dereference(reference)
      // A reference to a non-data object (a Device) dereferences to itself.
      if case .reference(.node(let a)) = next, case .node(let b) = reference, a == b {
        return next
      }
      value = next
    }
    return value
  }

  /// `Store` semantics: the destination receives its own copy.
  func copy(_ value: AcpiValue) throws(AcpiError) -> AcpiValue {
    switch value {
    case .string(let bytes): return .string(AcpiBytes(bytes.bytes))
    case .buffer(let bytes): return .buffer(AcpiBytes(bytes.bytes))
    case .package(let package): return .package(try copyPackage(package, 0))
    default: return value
    }
  }

  private func copyPackage(_ package: AcpiPackage, _ level: Int) throws(AcpiError) -> AcpiPackage {
    guard level < 16 else { throw .depth }
    var elements: [AcpiValue] = []
    elements.reserveCapacity(package.elements.count)
    for element in package.elements {
      switch element {
      case .string(let bytes): elements.append(.string(AcpiBytes(bytes.bytes)))
      case .buffer(let bytes): elements.append(.buffer(AcpiBytes(bytes.bytes)))
      case .package(let inner): elements.append(.package(try copyPackage(inner, level + 1)))
      default: elements.append(element)
      }
    }
    return AcpiPackage(elements)
  }

  mutating func store(_ value: AcpiValue, to place: AcpiPlace) throws(AcpiError) {
    switch place {
    case .null, .debug: break
    case .local(let index):
      frames[frames.count - 1].locals[index] = try copy(value)
    case .argument(let index):
      // An argument that holds a reference is written through (ACPI 6.5
      // §19.3.5.8.2); any other argument is simply replaced.
      if case .reference(let reference) = frames[frames.count - 1].arguments[index] {
        // The referenced data object is replaced, not converted to.
        if case .node(let id) = reference, let node = live(id),
          case .value = nodes[Int(node)].object
        {
          nodes[Int(node)].object = .value(try copy(value))
        } else {
          try store(value, through: reference)
        }
      } else {
        frames[frames.count - 1].arguments[index] = try copy(value)
      }
    case .node(let node): try store(value, toNode: node)
    case .reference(let reference): try store(value, through: reference)
    }
  }

  mutating func store(_ value: AcpiValue, through reference: AcpiReference) throws(AcpiError) {
    switch reference {
    case .node(let id):
      guard let node = live(id) else { throw .notFound }
      try store(value, toNode: node)
    case .local(let serial, let index):
      guard let frame = frameIndex(serial) else { throw .notFound }
      frames[frame].locals[Int(index)] = try copy(value)
    case .argument(let serial, let index):
      guard let frame = frameIndex(serial) else { throw .notFound }
      frames[frame].arguments[Int(index)] = try copy(value)
    case .element(let package, let index):
      guard index < package.elements.count else { throw .range }
      package.elements[index] = try copy(value)
    case .byte(let bytes, let index):
      guard index < bytes.bytes.count else { throw .range }
      bytes.bytes[index] = UInt8(truncatingIfNeeded: try toInteger(value))
    case .unresolved(let path, let scope):
      guard let node = lookup(path.bytes, from: scope) else { throw .notFound }
      try store(value, toNode: node.index)
    }
  }

  /// Storing to a named object converts the source to the type the name
  /// already has (ACPI 6.5 §19.3.5.7).
  mutating func store(_ value: AcpiValue, toNode node: Int32) throws(AcpiError) {
    switch nodes[Int(node)].object {
    case .value(let current):
      switch current {
      case .integer:
        nodes[Int(node)].object = .value(.integer(try toInteger(value)))
      case .string(let target):
        target.bytes = try toString(value)
      case .buffer(let target):
        // The named buffer keeps its length: a shorter source is
        // zero-extended and a longer one truncated. An empty buffer takes
        // the source's length.
        var source = try toBuffer(value)
        if case .string = value { source.removeLast() }
        if target.bytes.isEmpty {
          target.bytes = source
        } else if source.count <= target.bytes.count {
          let length = target.bytes.count
          target.bytes = source + [UInt8](repeating: 0, count: length - source.count)
        } else {
          target.bytes = Array(source[0..<target.bytes.count])
        }
      default:
        nodes[Int(node)].object = .value(try copy(value))
      }
    case .field(let field):
      try writeField(field, node, try fieldSource(value, bits: field.bits))
    case .bufferField(let buffer, let bit, let bits, _):
      let source = try fieldSource(value, bits: UInt64(bits))
      writeBits(&buffer.bytes, bit: bit, bits: bits, source)
    default:
      throw .type
    }
  }

  /// Bytes to write into a field of `bits` bits: the source's integer or
  /// buffer image, zero-extended or truncated to the field.
  mutating func fieldSource(_ value: AcpiValue, bits: UInt64) throws(AcpiError) -> [UInt8] {
    let count = Int((bits + 7) / 8)
    var source: [UInt8]
    switch value {
    case .integer(let integer):
      source = (0..<8).map { UInt8(truncatingIfNeeded: integer >> (8 * UInt64($0))) }
    case .buffer(let bytes), .string(let bytes): source = bytes.bytes
    default: throw .type
    }
    if source.count < count {
      source += [UInt8](repeating: 0, count: count - source.count)
    } else if source.count > count {
      source.removeLast(source.count - count)
    }
    return source
  }

  /// A buffer field's value. One made by CreateField is always a Buffer,
  /// as in ACPICA; the fixed-width ones follow the integer-width rule.
  func bufferFieldValue(_ buffer: AcpiBytes, bit: Int, bits: Int, wide: Bool) -> AcpiValue {
    let bytes = readBits(buffer.bytes, bit: bit, bits: bits)
    return wide ? .buffer(AcpiBytes(bytes)) : fieldValue(bytes, bits: UInt64(bits))
  }

  /// A field's value: an Integer when it fits the table's integer width,
  /// otherwise a Buffer.
  func fieldValue(_ bytes: [UInt8], bits: UInt64) -> AcpiValue {
    if bits <= UInt64(width * 8) {
      var value: UInt64 = 0
      for (i, byte) in bytes.enumerated() where i < 8 { value |= UInt64(byte) << (8 * UInt64(i)) }
      return .integer(value)
    }
    return .buffer(AcpiBytes(bytes))
  }

  // MARK: Expressions

  mutating func evaluate(_ c: inout AcpiCursor) throws(AcpiError) -> AcpiValue {
    try tick()
    try enter()
    defer { depth -= 1 }
    let opcode = try byte(&c)
    switch opcode {
    case 0x00: return .integer(0)
    case 0x01: return .integer(1)
    case 0xff: return .integer(ones)
    case 0x0a: return .integer(try little(&c, 1))
    case 0x0b: return .integer(try little(&c, 2))
    case 0x0c: return .integer(try little(&c, 4))
    case 0x0e: return .integer(try little(&c, 8) & ones)
    case 0x0d:
      var bytes: [UInt8] = []
      while true {
        let character = try byte(&c)
        if character == 0 { break }
        guard character < 0x80 else { throw .malformed }
        bytes.append(character)
      }
      return .string(AcpiBytes(bytes))
    case 0x11:  // Buffer
      let end = try packageEnd(&c)
      var body = AcpiCursor(block: c.block, pc: c.pc, end: end)
      c.pc = end
      let declared = try integer(&body)
      let initializer = body.end - body.pc
      guard declared <= UInt64(limits.objectSize), initializer <= limits.objectSize else {
        throw .capacity
      }
      var bytes = [UInt8](repeating: 0, count: max(Int(declared), initializer))
      for i in 0..<initializer { bytes[i] = blocks[body.block][body.pc + i] }
      return .buffer(AcpiBytes(bytes))
    case 0x12, 0x13:  // Package, VarPackage
      let end = try packageEnd(&c)
      var body = AcpiCursor(block: c.block, pc: c.pc, end: end)
      c.pc = end
      let declared = opcode == 0x12 ? UInt64(try byte(&body)) : try integer(&body)
      guard declared <= UInt64(limits.objectSize) else { throw .capacity }
      var elements: [AcpiValue] = []
      elements.reserveCapacity(Int(declared))
      while body.pc < body.end {
        try tick()
        let element: AcpiValue
        if let next = peek(body), isNameStart(next) {
          let start = body.pc
          let path = try parsePath(&body)
          if let node = resolve(path, from: scope) {
            element = .reference(.node(id(node)))
          } else {
            element = .reference(
              .unresolved(
                path: AcpiBytes(Array(blocks[body.block][start..<body.pc])), scope: id(scope)))
          }
        } else {
          element = try evaluate(&body)
        }
        // Initializers past the declared count are dropped.
        if elements.count < Int(declared) { elements.append(element) }
      }
      while elements.count < Int(declared) { elements.append(.uninitialized) }
      return .package(AcpiPackage(elements))
    case 0x60...0x67:
      let value = frames[frames.count - 1].locals[Int(opcode - 0x60)]
      // Using a local that was never stored to is an error.
      if case .uninitialized = value { throw .type }
      return value
    case 0x68...0x6e:
      let index = Int(opcode - 0x68)
      guard index < frames[frames.count - 1].arguments.count else { throw .type }
      let value = frames[frames.count - 1].arguments[index]
      if case .uninitialized = value { throw .type }
      return value
    case 0x70:  // Store
      let value = try evaluate(&c)
      try store(value, to: try place(&c))
      return value
    case 0x71:  // RefOf
      return .reference(try reference(to: try place(&c, naming: true)))
    case 0x72, 0x74, 0x77, 0x79, 0x7a, 0x7b, 0x7c, 0x7d, 0x7e, 0x7f, 0x85:
      let a = try integer(&c)
      let b = try integer(&c)
      let result: UInt64
      switch opcode {
      case 0x72: result = a &+ b
      case 0x74: result = a &- b
      case 0x77: result = a &* b
      case 0x79: result = b >= UInt64(width * 8) ? 0 : a << b
      case 0x7a: result = b >= UInt64(width * 8) ? 0 : a >> b
      case 0x7b: result = a & b
      case 0x7c: result = ~(a & b)
      case 0x7d: result = a | b
      case 0x7e: result = ~(a | b)
      case 0x7f: result = a ^ b
      default:
        guard b != 0 else { throw .divideByZero }
        result = a % b
      }
      return try finish(.integer(result & ones), &c)
    case 0x78:  // Divide
      let dividend = try integer(&c)
      let divisor = try integer(&c)
      guard divisor != 0 else { throw .divideByZero }
      try store(.integer(dividend % divisor), to: try place(&c))
      return try finish(.integer(dividend / divisor), &c)
    case 0x75, 0x76:  // Increment, Decrement
      let target = try place(&c)
      let current = try toInteger(try read(target))
      let result = AcpiValue.integer((opcode == 0x75 ? current &+ 1 : current &- 1) & ones)
      try store(result, to: target)
      return result
    case 0x80:  // Not
      return try finish(.integer(~(try integer(&c)) & ones), &c)
    case 0x81:  // FindSetLeftBit
      let value = try integer(&c)
      return try finish(.integer(value == 0 ? 0 : UInt64(64 - value.leadingZeroBitCount)), &c)
    case 0x82:  // FindSetRightBit
      let value = try integer(&c)
      return try finish(.integer(value == 0 ? 0 : UInt64(value.trailingZeroBitCount + 1)), &c)
    case 0x83:  // DerefOf
      let operand = try evaluate(&c)
      guard case .reference(let reference) = operand else { throw .type }
      return try dereference(reference)
    case 0x73:  // Concatenate
      let a = try evaluate(&c)
      let b = try evaluate(&c)
      return try finish(try concatenate(a, b), &c)
    case 0x84:  // ConcatenateResTemplate
      guard case .buffer(let a) = try evaluate(&c),
        case .buffer(let b) = try evaluate(&c)
      else { throw .type }
      guard let first = acpiResourceEnd(a.bytes), let second = acpiResourceEnd(b.bytes) else {
        throw .type
      }
      // The end tag's checksum byte is zero: "not checked" (ACPI 6.5 §6.4.2.9).
      let joined = Array(a.bytes[0..<first]) + Array(b.bytes[0..<second]) + [0x79, 0x00]
      guard joined.count <= limits.objectSize else { throw .capacity }
      return try finish(.buffer(AcpiBytes(joined)), &c)
    case 0x87:  // SizeOf
      // The operand may be a method invocation, whose result is measured
      // whether or not it is a reference (as ACPICA does).
      var operand: AcpiValue?
      if let next = peek(c), isNameStart(next) {
        var ahead = c
        let path = try parsePath(&ahead)
        if let node = resolve(path, from: scope), case .method = nodes[Int(node)].object {
          c = ahead
          operand = try call(node, &c)
        }
      }
      if operand == nil { operand = try read(try place(&c)) }
      guard let operand else { throw .type }
      switch try follow(operand) {
      case .string(let bytes), .buffer(let bytes): return .integer(UInt64(bytes.bytes.count))
      case .package(let package): return .integer(UInt64(package.elements.count))
      case .integer: return .integer(UInt64(width))
      default: throw .type
      }
    case 0x88:  // Index
      let source = try evaluate(&c)
      let index = try integer(&c)
      let result: AcpiValue
      switch source {
      case .package(let package):
        guard index < UInt64(package.elements.count) else { throw .range }
        result = .reference(.element(package, Int(index)))
      case .buffer(let bytes), .string(let bytes):
        guard index < UInt64(bytes.bytes.count) else { throw .range }
        result = .reference(.byte(bytes, Int(index)))
      default: throw .type
      }
      return try finish(result, &c)
    case 0x89:  // Match
      guard case .package(let package) = try evaluate(&c) else { throw .type }
      let firstOperator = try byte(&c)
      let first = try evaluate(&c)
      let secondOperator = try byte(&c)
      let second = try evaluate(&c)
      let start = try integer(&c)
      guard firstOperator <= 5, secondOperator <= 5 else { throw .malformed }
      guard start < UInt64(package.elements.count) else { throw .range }
      for index in Int(start)..<package.elements.count {
        try tick()
        let element = package.elements[index]
        guard matches(element, firstOperator, first), matches(element, secondOperator, second)
        else { continue }
        return .integer(UInt64(index))
      }
      return .integer(ones)
    case 0x8e:  // ObjectType
      return .integer(try objectType(try place(&c, naming: true)))
    case 0x90, 0x91:  // LAnd, LOr
      let a = try integer(&c) != 0
      let b = try integer(&c) != 0
      return .integer((opcode == 0x90 ? a && b : a || b) ? ones : 0)
    case 0x92:  // LNot
      return .integer(try integer(&c) == 0 ? ones : 0)
    case 0x93, 0x94, 0x95:  // LEqual, LGreater, LLess
      let a = try evaluate(&c)
      let b = try evaluate(&c)
      let order = try compare(a, b)
      let truth = opcode == 0x93 ? order == 0 : (opcode == 0x94 ? order > 0 : order < 0)
      return .integer(truth ? ones : 0)
    case 0x96:  // ToBuffer
      let operand = try evaluate(&c)
      if case .buffer = operand { return try finish(operand, &c) }
      return try finish(.buffer(AcpiBytes(try toBuffer(operand))), &c)
    case 0x97, 0x98:  // ToDecimalString, ToHexString
      let operand = try evaluate(&c)
      if case .string = operand { return try finish(operand, &c) }
      return try finish(
        .string(AcpiBytes(try explicitString(operand, hexadecimal: opcode == 0x98))), &c)
    case 0x99:  // ToInteger
      let operand = try evaluate(&c)
      let result: UInt64
      if case .string(let bytes) = operand {
        result = try explicitInteger(bytes.bytes)
      } else {
        result = try toInteger(operand)
      }
      return try finish(.integer(result), &c)
    case 0x9c:  // ToString
      let source = try evaluate(&c)
      let image: [UInt8]
      switch source {
      case .buffer(let bytes): image = bytes.bytes
      case .integer: image = try toBuffer(source)
      default: throw .type
      }
      let limit = try integer(&c)
      var characters: [UInt8] = []
      for character in image {
        if character == 0 || UInt64(characters.count) >= limit { break }
        characters.append(character)
      }
      return try finish(.string(AcpiBytes(characters)), &c)
    case 0x9d:  // CopyObject
      let value = try copy(try evaluate(&c))
      switch try place(&c) {
      case .local(let index): frames[frames.count - 1].locals[index] = value
      case .argument(let index): frames[frames.count - 1].arguments[index] = value
      case .node(let node):
        guard case .value = nodes[Int(node)].object else { throw .type }
        nodes[Int(node)].object = .value(value)
      default: throw .type
      }
      return value
    case 0x9e:  // Mid
      let source = try evaluate(&c)
      let index = try integer(&c)
      let length = try integer(&c)
      let bytes: [UInt8]
      switch source {
      case .string(let s), .buffer(let s): bytes = s.bytes
      case .integer: bytes = try toBuffer(source)
      default: throw .type
      }
      let start = min(index, UInt64(bytes.count))
      let count = min(length, UInt64(bytes.count) - start)
      let middle = Array(bytes[Int(start)..<Int(start + count)])
      if case .string = source { return try finish(.string(AcpiBytes(middle)), &c) }
      return try finish(.buffer(AcpiBytes(middle)), &c)
    case 0x5b:
      return try evaluateExtended(&c)
    default:
      guard isNameStart(opcode) else { throw .malformed }
      c.pc -= 1
      let path = try parsePath(&c)
      guard let node = resolve(path, from: scope) else { throw .notFound }
      return try call(node, &c)
    }
  }

  /// Stores an operator's result into its trailing Target and returns it.
  mutating func finish(_ value: AcpiValue, _ c: inout AcpiCursor) throws(AcpiError) -> AcpiValue {
    try store(value, to: try place(&c))
    return value
  }

  mutating func evaluateExtended(_ c: inout AcpiCursor) throws(AcpiError) -> AcpiValue {
    switch try byte(&c) {
    case 0x12:  // CondRefOf: an absent name is the answer, not an error
      if let next = peek(c), isNameStart(next) {
        let path = try parsePath(&c)
        guard let node = resolve(path, from: scope) else {
          _ = try place(&c)
          return .integer(0)
        }
        try store(.reference(.node(id(node))), to: try place(&c))
        return .integer(ones)
      }
      let source = try place(&c)
      try store(.reference(try reference(to: source)), to: try place(&c))
      return .integer(ones)
    case 0x1f: throw .unsupported  // LoadTable
    case 0x23:  // Acquire
      guard case .node(let node) = try place(&c),
        case .mutex(let level, let held) = nodes[Int(node)].object
      else { throw .type }
      _ = try little(&c, 2)
      guard held < .max else { throw .mutex }
      nodes[Int(node)].object = .mutex(syncLevel: level, held: held + 1)
      return .integer(0)
    case 0x25:  // Wait
      guard case .node(let node) = try place(&c),
        case .event(let pending) = nodes[Int(node)].object
      else { throw .type }
      let timeout = try integer(&c)
      if pending > 0 {
        nodes[Int(node)].object = .event(pending: pending - 1)
        return .integer(0)
      }
      // Nothing else can signal the event while this evaluation runs.
      guard timeout < 0xffff else { throw .wouldBlock }
      host.sleep(milliseconds: timeout)
      return .integer(ones)
    case 0x28:  // FromBCD
      var value = try integer(&c)
      var result: UInt64 = 0
      var scale: UInt64 = 1
      while value != 0 {
        guard value & 0xf <= 9 else { throw .range }
        result &+= (value & 0xf) &* scale
        scale &*= 10
        value >>= 4
      }
      return try finish(.integer(result & ones), &c)
    case 0x29:  // ToBCD
      var value = try integer(&c)
      var result: UInt64 = 0
      var shift: UInt64 = 0
      while value != 0 {
        guard shift < UInt64(width * 8) else { throw .range }
        result |= (value % 10) << shift
        value /= 10
        shift += 4
      }
      return try finish(.integer(result), &c)
    case 0x30: return .integer(2)  // Revision
    case 0x33: return .integer(host.timer())  // Timer
    default: throw .malformed
    }
  }

  mutating func reference(to place: AcpiPlace) throws(AcpiError) -> AcpiReference {
    let frame = frames[frames.count - 1]
    switch place {
    case .null, .debug: throw .type
    case .local(let index): return .local(frame: frame.serial, index: UInt8(index))
    case .argument(let index):
      // RefOf an argument that already holds a reference is that reference.
      if case .reference(let inner) = frame.arguments[index] { return inner }
      return .argument(frame: frame.serial, index: UInt8(index))
    case .node(let node): return .node(id(node))
    case .reference(let reference): return reference
    }
  }

  mutating func objectType(_ place: AcpiPlace) throws(AcpiError) -> UInt64 {
    func object(_ node: Int32) -> UInt64? {
      switch nodes[Int(node)].object {
      // ACPICA types the predefined \_SB and \_TZ scopes as devices.
      case .scope: return node == child(0, acpiSegment("_SB_")) || node == child(0, acpiSegment("_TZ_")) ? 6 : 0
      case .device: return 6
      case .thermalZone: return 13
      case .processor: return 12
      case .powerResource: return 11
      case .method, .interfaceQuery: return 8
      case .region: return 10
      case .field: return 5
      case .bufferField: return 14
      case .mutex: return 9
      case .event: return 7
      case .value, .alias: return nil
      }
    }
    var value: AcpiValue
    switch place {
    case .null: throw .type
    case .debug: return 16
    case .node(let node):
      if let type = object(node) { return type }
      value = try nodeValue(node)
    case .reference(.byte): return 14
    case .reference(.element(let package, let index)):
      value = .reference(.element(package, index))
    default: value = try read(place)
    }
    var hops = 0
    while true {
      switch value {
      case .uninitialized: return 0
      case .integer: return 1
      case .string: return 2
      case .buffer: return 3
      case .package: return 4
      case .reference(let reference):
        if case .node(let id) = reference, let node = live(id), let type = object(node) {
          return type
        }
        if case .byte = reference { return 14 }
        guard hops < 8 else { throw .type }
        hops += 1
        if case .element(let package, let index) = reference,
          index < package.elements.count, case .uninitialized = package.elements[index]
        {
          return 0
        }
        value = try dereference(reference)
      }
    }
  }
}
