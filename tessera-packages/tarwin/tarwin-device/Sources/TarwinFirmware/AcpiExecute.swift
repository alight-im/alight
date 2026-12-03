/// AML statements and named-object declarations (ACPI 6.5 §20.2.5).
import TarwinDevice

extension AcpiInterpreter {
  var scope: Int32 { frames[frames.count - 1].scope }

  mutating func executeList(_ c: inout AcpiCursor) throws(AcpiError) -> AcpiFlow {
    while c.pc < c.end {
      let flow = try execute(&c)
      if case .next = flow { continue }
      return flow
    }
    return .next
  }

  /// Runs `body` with `node` as the current scope.
  mutating func executeScope(_ node: Int32, _ c: inout AcpiCursor, end: Int)
    throws(AcpiError) -> AcpiFlow
  {
    let saved = scope
    frames[frames.count - 1].scope = node
    var body = AcpiCursor(block: c.block, pc: c.pc, end: end)
    c.pc = end
    try enter()
    let flow: AcpiFlow
    do throws(AcpiError) { flow = try executeList(&body) } catch {
      depth -= 1
      frames[frames.count - 1].scope = saved
      throw error
    }
    depth -= 1
    frames[frames.count - 1].scope = saved
    return flow
  }

  mutating func execute(_ c: inout AcpiCursor) throws(AcpiError) -> AcpiFlow {
    try tick()
    guard let opcode = peek(c) else { throw .malformed }
    switch opcode {
    case 0x06:  // Alias
      c.pc += 1
      let source = try parsePath(&c)
      let alias = try parsePath(&c)
      guard let target = resolve(source, from: scope) else { throw .notFound }
      _ = try define(alias, from: scope, .alias(target))
    case 0x08:  // Name
      c.pc += 1
      let path = try parsePath(&c)
      let value = try evaluate(&c)
      _ = try define(path, from: scope, .value(value))
    case 0x10:  // Scope
      c.pc += 1
      let end = try packageEnd(&c)
      let path = try parsePath(&c)
      guard let node = resolve(path, from: scope) else { throw .notFound }
      switch nodes[Int(node)].object {
      case .scope, .device, .thermalZone, .processor, .powerResource: break
      default: throw .type
      }
      return try executeScope(node, &c, end: end)
    case 0x14:  // Method
      c.pc += 1
      let end = try packageEnd(&c)
      let path = try parsePath(&c)
      let flags = try byte(&c)
      _ = try define(
        path, from: scope,
        .method(
          AcpiMethod(
            block: c.block, start: c.pc, end: end, arguments: flags & 7,
            serialized: flags & 8 != 0, syncLevel: flags >> 4)))
      c.pc = end
    case 0x15:  // External: a declaration for the compiler only
      c.pc += 1
      _ = try parsePath(&c)
      _ = try little(&c, 2)
    case 0x8a, 0x8b, 0x8c, 0x8d, 0x8f:  // Create{DWord,Word,Byte,Bit,QWord}Field
      c.pc += 1
      guard case .buffer(let buffer) = try evaluate(&c) else { throw .type }
      let index = try integer(&c)
      let path = try parsePath(&c)
      let bits: UInt64
      switch opcode {
      case 0x8a: bits = 32
      case 0x8b: bits = 16
      case 0x8c: bits = 8
      case 0x8d: bits = 1
      default: bits = 64
      }
      guard index <= UInt64(limits.objectSize) else { throw .range }
      try defineBufferField(
        path, buffer, bit: opcode == 0x8d ? index : index * 8, bits: bits, wide: false)
    case 0xa0:  // If, with its optional Else
      c.pc += 1
      let end = try packageEnd(&c)
      var body = AcpiCursor(block: c.block, pc: c.pc, end: end)
      c.pc = end
      let taken = try integer(&body) != 0
      var other: AcpiCursor?
      if peek(c) == 0xa1 {
        c.pc += 1
        let elseEnd = try packageEnd(&c)
        other = AcpiCursor(block: c.block, pc: c.pc, end: elseEnd)
        c.pc = elseEnd
      }
      try enter()
      defer { depth -= 1 }
      if taken { return try executeList(&body) }
      if var other { return try executeList(&other) }
    case 0xa1: throw .malformed  // Else without If
    case 0xa2:  // While
      c.pc += 1
      let end = try packageEnd(&c)
      let start = c.pc
      c.pc = end
      try enter()
      defer { depth -= 1 }
      loop: while true {
        try tick()
        var body = AcpiCursor(block: c.block, pc: start, end: end)
        guard try integer(&body) != 0 else { break }
        switch try executeList(&body) {
        case .next, .continueLoop: continue
        case .breakLoop: break loop
        case .returned(let value): return .returned(value)
        }
      }
    case 0xa3, 0xcc: c.pc += 1  // Noop, BreakPoint
    case 0xa4:  // Return
      c.pc += 1
      return .returned(try evaluate(&c))
    case 0xa5:
      c.pc += 1
      return .breakLoop
    case 0x9f:
      c.pc += 1
      return .continueLoop
    case 0x86:  // Notify
      c.pc += 1
      let place = try place(&c)
      let value = try integer(&c)
      var target: Int32?
      switch place {
      case .node(let node): target = node
      default:
        if case .reference(.node(let id)) = try read(place) { target = live(id) }
      }
      guard let target else { throw .type }
      switch nodes[Int(target)].object {
      case .device, .thermalZone, .processor: host.notify(id(target), value)
      default: throw .type
      }
    case 0x5b:
      guard let extended = peek(c, 1) else { throw .malformed }
      if try executeExtended(extended, &c) { break }
      _ = try evaluate(&c)
    default:
      _ = try evaluate(&c)
    }
    return .next
  }

  /// Extended (0x5B-prefixed) statements and declarations. Returns false,
  /// consuming nothing, when the opcode is an expression.
  mutating func executeExtended(_ opcode: UInt8, _ c: inout AcpiCursor)
    throws(AcpiError) -> Bool
  {
    switch opcode {
    case 0x01:  // Mutex
      c.pc += 2
      let path = try parsePath(&c)
      let flags = try byte(&c)
      _ = try define(path, from: scope, .mutex(syncLevel: flags & 0x0f, held: 0))
    case 0x02:  // Event
      c.pc += 2
      let path = try parsePath(&c)
      _ = try define(path, from: scope, .event(pending: 0))
    case 0x13:  // CreateField
      c.pc += 2
      guard case .buffer(let buffer) = try evaluate(&c) else { throw .type }
      let bit = try integer(&c)
      let bits = try integer(&c)
      let path = try parsePath(&c)
      try defineBufferField(path, buffer, bit: bit, bits: bits, wide: true)
    case 0x20, 0x2a, 0x88:  // Load, Unload, DataTableRegion
      throw .unsupported
    case 0x21:  // Stall
      c.pc += 2
      host.stall(microseconds: try integer(&c))
    case 0x22:  // Sleep
      c.pc += 2
      host.sleep(milliseconds: try integer(&c))
    case 0x24, 0x26:  // Signal, Reset
      c.pc += 2
      guard case .node(let node) = try place(&c),
        case .event(let pending) = nodes[Int(node)].object
      else { throw .type }
      nodes[Int(node)].object = .event(
        pending: opcode == 0x26 ? 0 : (pending == .max ? pending : pending + 1))
    case 0x27:  // Release
      c.pc += 2
      guard case .node(let node) = try place(&c),
        case .mutex(let level, let held) = nodes[Int(node)].object
      else { throw .type }
      guard held > 0 else { throw .mutex }
      nodes[Int(node)].object = .mutex(syncLevel: level, held: held - 1)
    case 0x32:  // Fatal
      c.pc += 2
      let type = try byte(&c)
      let code = UInt32(try little(&c, 4))
      let argument = try integer(&c)
      // The host decides whether firmware's fatal signal ends the evaluation.
      if host.fatal(type: type, code: code, argument: argument) { throw .fatal }
    case 0x80:  // OperationRegion
      c.pc += 2
      let path = try parsePath(&c)
      let space = try byte(&c)
      let base = try integer(&c)
      let length = try integer(&c)
      guard !base.addingReportingOverflow(length).overflow else { throw .range }
      _ = try define(
        path, from: scope, .region(AcpiRegion(space: space, base: base, length: length)))
    case 0x81:  // Field
      c.pc += 2
      let end = try packageEnd(&c)
      var body = AcpiCursor(block: c.block, pc: c.pc, end: end)
      c.pc = end
      let region = try regionNode(&body)
      try defineFields(&body, .region(region))
    case 0x86:  // IndexField
      c.pc += 2
      let end = try packageEnd(&c)
      var body = AcpiCursor(block: c.block, pc: c.pc, end: end)
      c.pc = end
      let index = try fieldNode(&body)
      let data = try fieldNode(&body)
      try defineFields(&body, .index(index: index, data: data))
    case 0x87:  // BankField
      c.pc += 2
      let end = try packageEnd(&c)
      var body = AcpiCursor(block: c.block, pc: c.pc, end: end)
      c.pc = end
      let region = try regionNode(&body)
      let bank = try fieldNode(&body)
      let value = try integer(&body)
      try defineFields(&body, .bank(region: region, bank: bank, value: value))
    case 0x82, 0x83, 0x84, 0x85:  // Device, Processor, PowerResource, ThermalZone
      c.pc += 2
      let end = try packageEnd(&c)
      let path = try parsePath(&c)
      let object: AcpiObject
      switch opcode {
      case 0x82: object = .device
      case 0x83:
        let id = try byte(&c)
        let block = UInt32(try little(&c, 4))
        object = .processor(id: id, block: block, length: try byte(&c))
      case 0x84:
        let level = try byte(&c)
        object = .powerResource(level: level, order: UInt16(try little(&c, 2)))
      default: object = .thermalZone
      }
      guard c.pc <= end else { throw .malformed }
      let node = try define(path, from: scope, object)
      switch try executeScope(node, &c, end: end) {
      case .next: break
      default: throw .malformed
      }
    default:
      return false
    }
    return true
  }

  mutating func defineBufferField(
    _ path: AcpiPath, _ buffer: AcpiBytes, bit: UInt64, bits: UInt64, wide: Bool
  ) throws(AcpiError) {
    let total = UInt64(buffer.bytes.count) * 8
    guard bits > 0, bit <= total, bits <= total - bit else { throw .range }
    _ = try define(path, from: scope, .bufferField(buffer, bit: Int(bit), bits: Int(bits), wide: wide))
  }

  mutating func regionNode(_ c: inout AcpiCursor) throws(AcpiError) -> Int32 {
    let path = try parsePath(&c)
    guard let node = resolve(path, from: scope) else { throw .notFound }
    guard case .region = nodes[Int(node)].object else { throw .type }
    return node
  }

  mutating func fieldNode(_ c: inout AcpiCursor) throws(AcpiError) -> Int32 {
    let path = try parsePath(&c)
    guard let node = resolve(path, from: scope) else { throw .notFound }
    guard case .field = nodes[Int(node)].object else { throw .type }
    return node
  }

  /// FieldFlags and FieldList (ACPI 6.5 §20.2.5.2).
  mutating func defineFields(_ c: inout AcpiCursor, _ kind: AcpiFieldKind) throws(AcpiError) {
    let flags = try byte(&c)
    let lock = flags & 0x10 != 0
    let update = (flags >> 5) & 3
    guard update < 3 else { throw .malformed }
    func bytes(_ access: UInt8) throws(AcpiError) -> UInt8 {
      switch access & 0x0f {
      case 0, 1, 5: return 1  // AnyAcc, ByteAcc, BufferAcc
      case 2: return 2
      case 3: return 4
      case 4: return 8
      default: throw .malformed
      }
    }
    var access = try bytes(flags)
    var bit: UInt64 = 0
    while c.pc < c.end {
      try tick()
      switch try byte(&c) {
      case 0x00:  // reserved bits
        bit += UInt64(try packageNumber(&c))
      case 0x01:  // AccessField
        access = try bytes(try byte(&c))
        _ = try byte(&c)
      case 0x02:  // ConnectField: a resource name or an inline descriptor
        if peek(c) == 0x11 {
          c.pc += 1
          c.pc = try packageEnd(&c)
        } else {
          _ = try parsePath(&c)
        }
      case 0x03:  // ExtendedAccessField
        access = try bytes(try byte(&c))
        _ = try little(&c, 2)
      default:
        c.pc -= 1
        let at = c.pc
        let path = try parsePath(&c)
        guard path.count == 1, path.at == at else { throw .malformed }
        let bits = UInt64(try packageNumber(&c))
        guard bits > 0 else { throw .malformed }
        _ = try insert(
          segment(path, 0), under: scope,
          .field(
            AcpiField(kind: kind, bit: bit, bits: bits, access: access, lock: lock, update: update)
          ))
        bit += bits
      }
    }
  }
}
