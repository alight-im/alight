import FuzzCore
import KCore
import TarwinFirmware

struct AcpiTableBytes: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// The platform side of the interpreter, owned by the harness. With a
/// program it is the memory the program's region names plus an index/data
/// register pair; without one it serves any address from a fixed pattern.
struct AcpiFuzzHost: AcpiHost {
  var program = false
  var memory: [UInt8] = []
  var bank: [UInt8] = []
  var selected: UInt8 = 0
  var calls = 0
  var limit = Int.max
  var refuseEvery = 0
  var violations: Set<String> = []
  var notified = 0
  var slept: UInt64 = 0
  var clock: UInt64 = 0
  var abortOnFatal = true
  var lockGranted = true

  private mutating func admit(_ access: AcpiRegionAccess) -> Bool {
    calls += 1
    if calls > limit {
      violations.insert("host-calls-unbounded")
      return false
    }
    guard [1, 2, 4, 8].contains(access.width) else {
      violations.insert("region-access-width")
      return false
    }
    if access.address.addingReportingOverflow(UInt64(access.width)).overflow {
      violations.insert("region-access-wraps")
      return false
    }
    if refuseEvery > 0, calls % refuseEvery == 0 { return false }
    guard program else { return true }
    let width = UInt64(access.width)
    if access.space == 0, access.address >= AmlProgram.regionBase,
      access.address - AmlProgram.regionBase + width <= UInt64(memory.count),
      (access.address - AmlProgram.regionBase) % width == 0
    {
      return true
    }
    if access.space == 0, width == 1, access.address &- AmlProgram.bankBase < 2 { return true }
    violations.insert("access-outside-region")
    return false
  }

  mutating func regionRead(_ access: AcpiRegionAccess) -> UInt64? {
    guard admit(access) else { return nil }
    guard program else {
      var z = access.address &* 0x9e37_79b9_7f4a_7c15 ^ UInt64(access.space)
      z = (z ^ z >> 29) &* 0xbf58_476d_1ce4_e5b9
      return access.width == 8 ? z : z & (UInt64(1) << UInt64(access.width * 8) - 1)
    }
    if access.address == AmlProgram.bankBase { return UInt64(selected) }
    if access.address == AmlProgram.bankBase + 1 { return UInt64(bank[Int(selected)]) }
    let at = Int(access.address - AmlProgram.regionBase)
    var value: UInt64 = 0
    for i in 0..<Int(access.width) { value |= UInt64(memory[at + i]) << UInt64(8 * i) }
    return value
  }

  mutating func regionWrite(_ access: AcpiRegionAccess, _ value: UInt64) -> Bool {
    guard admit(access) else { return false }
    guard program else { return true }
    if access.address == AmlProgram.bankBase {
      selected = UInt8(truncatingIfNeeded: value)
    } else if access.address == AmlProgram.bankBase + 1 {
      bank[Int(selected)] = UInt8(truncatingIfNeeded: value)
    } else {
      let at = Int(access.address - AmlProgram.regionBase)
      for i in 0..<Int(access.width) { memory[at + i] = UInt8(truncatingIfNeeded: value >> UInt64(8 * i)) }
    }
    return true
  }

  mutating func stall(microseconds: UInt64) { calls += 1 }
  mutating func sleep(milliseconds: UInt64) {
    calls += 1
    slept = slept &+ milliseconds
  }
  mutating func timer() -> UInt64 {
    clock &+= 10_000
    return clock
  }
  mutating func notify(_ node: AcpiNodeID, _ value: UInt64) { notified += 1 }
  mutating func supportsInterface(_ name: [UInt8]) -> Bool { name.count & 1 == 0 }
  mutating func globalLock(acquire: Bool) -> Bool { lockGranted }
  mutating func fatal(type: UInt8, code: UInt32, argument: UInt64) -> Bool { abortOnFatal }
}

/// Malformed-input harness for the ACPI namespace and its AML interpreter
/// (Tarwin section 19.1). AML is byte code supplied by firmware and run in
/// the kernel at boot and on every device power and configuration call.
///
/// Input: byte 0 picks the case.
///   0  a program (`AmlProgram`) run twice against the harness's model
///   1  flag byte, eight argument bytes, then arbitrary AML for a table body
///   2  a program's table with byte patches, judged as case 1
///   3  a resource template
public enum AcpiFuzz: FuzzTarget {
  public static let name = "acpi"
  public static let surface = "acpi-aml-interpreter"
  public static let maximumInputBytes = 1536
  public static let failureVocabulary = [
    "valid-table-refused", "result-differs", "state-differs", "state-differs-after-failure",
    "divide-by-zero-accepted", "out-of-range-accepted", "valid-method-failed",
    "method-left-objects", "access-outside-region", "region-access-width", "region-access-wraps",
    "host-calls-unbounded", "bad-table-accepted", "failed-load-left-nodes",
    "namespace-over-limit", "namespace-links-differ", "object-over-limit",
    "resource-range-wraps", "resource-without-end-tag", "resources-differ",
  ]

  static let limits = AcpiLimits(nodes: 1024, objectSize: 512, tableBytes: 1 << 16, steps: 2048)

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var r = FuzzBytes(input)
    switch r.u8() % 4 {
    case 0: return program(&r)
    case 1:
      let flags = r.u8()
      let arguments = r.take(8)
      return table(Aml.table(r.rest(), revision: flags & 1 == 0 ? 2 : 1), flags, arguments, "raw")
    case 2:
      let flags = r.u8()
      var patches: [(Int, UInt8)] = []
      for _ in 0..<Int(r.u8() % 8) { patches.append((Int(r.u16()), r.u8())) }
      let program = AmlProgram(&r)
      var body = program.aml()
      for (at, value) in patches where !body.isEmpty { body[at % body.count] ^= value }
      return table(
        Aml.table(body, revision: program.wide ? 2 : 1), flags, [1, 2, 3, 4, 5, 6, 7, 8], "patched")
    default: return resources(r.rest())
    }
  }

  // MARK: Modelled programs

  static func state(_ interpreter: inout AcpiInterpreter<AcpiFuzzHost>, _ model: AmlModel) -> Bool {
    guard interpreter.host.memory == model.memory, interpreter.host.bank == model.bank else {
      return false
    }
    for (i, expected) in model.named.enumerated() {
      guard let node = interpreter.lookup(Array("\\N00\(i)".utf8)),
        case .success(.integer(let value)) = interpreter.evaluate(node), value == expected
      else { return false }
    }
    guard let buffer = interpreter.lookup(Array("\\BUF0".utf8)),
      case .success(.buffer(let bytes)) = interpreter.evaluate(buffer), bytes.bytes == model.buffer,
      let package = interpreter.lookup(Array("\\PKG0".utf8)),
      case .success(.package(let elements)) = interpreter.evaluate(package),
      elements.elements.count == model.elements.count
    else { return false }
    for (i, expected) in model.elements.enumerated() {
      guard case .integer(let value) = elements.elements[i], value == expected else { return false }
    }
    return true
  }

  static func program(_ r: inout FuzzBytes) -> FuzzEvaluation {
    let program = AmlProgram(&r)
    var model = AmlModel(program)
    var host = AcpiFuzzHost()
    host.program = true
    host.memory = program.memory
    host.bank = program.bank
    var interpreter = AcpiInterpreter(host: host)
    var e = FuzzEvaluation(outcome: "program")
    e.edge(program.wide ? "integers:64" : "integers:32")

    // A field that leaves its region may be refused where it is declared.
    var overrun = false
    for field in program.fields {
      let size = field.indexed ? program.bank.count : program.memory.count
      let unit = field.access * 8
      if ((field.bit + field.bits - 1) / unit + 1) * field.access > size { overrun = true }
    }
    if let error = interpreter.load(
      AcpiTableBytes(bytes: Aml.table(program.aml(), revision: program.wide ? 2 : 1)))
    {
      e.edge("load:\(error)")
      e.require(overrun, "valid-table-refused")
      return e
    }
    guard let main = interpreter.lookup(Array("\\MAIN".utf8)) else {
      e.fail("valid-table-refused")
      return e
    }
    for run in 0..<2 {
      let nodes = interpreter.nodeCount
      let got = interpreter.evaluate(main)
      let expected = model.run()
      e.require(interpreter.nodeCount == nodes, "method-left-objects")
      for violation in interpreter.host.violations { e.fail(violation) }
      switch (got, expected) {
      case (.success(let value), .success(let wanted)):
        e.edge("run\(run):returned")
        if case .integer(let integer) = value { e.require(integer == wanted, "result-differs") } else {
          e.fail("result-differs")
        }
        e.require(state(&interpreter, model), "state-differs")
      case (.success, .failure(let stop)):
        e.fail(stop == .divideByZero ? "divide-by-zero-accepted" : "out-of-range-accepted")
        return e
      case (.failure(let error), .success):
        e.edge("run\(run):refused-allowed:\(error)")
        e.require(model.mayFail, "valid-method-failed")
        return e
      case (.failure(let error), .failure(let stop)):
        e.edge("run\(run):failed:\(stop):\(error)")
        if model.mayFail || model.partial { return e }
        e.require(state(&interpreter, model), "state-differs-after-failure")
      }
      if !e.failures.isEmpty { return e }
    }
    return e
  }

  // MARK: Arbitrary tables

  static func size(_ value: AcpiValue, _ depth: Int = 0) -> Int {
    switch value {
    case .string(let bytes), .buffer(let bytes): return bytes.bytes.count
    case .package(let package):
      var most = package.elements.count
      if depth < 4 { for element in package.elements.prefix(64) { most = max(most, size(element, depth + 1)) } }
      return most
    default: return 0
    }
  }

  static func table(_ bytes: [UInt8], _ flags: UInt8, _ arguments: [UInt8], _ outcome: String)
    -> FuzzEvaluation
  {
    var e = FuzzEvaluation(outcome: outcome)
    var host = AcpiFuzzHost()
    host.refuseEvery = flags & 0x08 != 0 ? 3 : 0
    host.abortOnFatal = flags & 0x10 == 0
    host.lockGranted = flags & 0x20 == 0
    var interpreter = AcpiInterpreter(host: host, limits: limits)
    var table = bytes
    var sound = true
    switch flags >> 6 {
    case 1 where table.count > 40:
      table[36 + Int(flags) % (table.count - 36)] &+= 1
      sound = false
    case 2:
      table[4] &+= 1
      Aml.repair(&table)
      sound = false
    case 3:
      table[0] = 0x58
      Aml.repair(&table)
      sound = false
    default: break
    }
    let before = interpreter.nodeCount
    let perCall = limits.steps * (2 * limits.objectSize + 8)
    interpreter.host.limit = perCall
    let failure = interpreter.load(AcpiTableBytes(bytes: table))
    if let failure {
      e.edge("load:\(failure)")
      e.require(interpreter.nodeCount == before, "failed-load-left-nodes")
    } else {
      e.edge("load:loaded")
      e.require(sound, "bad-table-accepted")
    }
    e.require(interpreter.nodeCount <= limits.nodes, "namespace-over-limit")

    // Walk what the table built, through the public links only.
    var methods: [(AcpiNodeID, Int)] = []
    var others: [AcpiNodeID] = []
    var stack = [interpreter.root]
    var visited = 0
    while let node = stack.popLast(), visited <= limits.nodes {
      visited += 1
      var child = interpreter.firstChild(of: node)
      var seen = 0
      while let current = child, seen <= limits.nodes {
        seen += 1
        e.require(interpreter.parent(of: current) == node, "namespace-links-differ")
        e.require(interpreter.name(of: current)?.count == 4, "namespace-links-differ")
        switch interpreter.kind(of: current) {
        case .method(let count)?: if methods.count < 6 { methods.append((current, Int(count))) }
        case .scope?, .device?, .processor?, .powerResource?, .thermalZone?: break
        case nil: break
        default: if others.count < 6 { others.append(current) }
        }
        stack.append(current)
        child = interpreter.nextSibling(of: current)
      }
      e.require(seen <= limits.nodes, "namespace-links-differ")
    }
    e.require(visited <= limits.nodes + 1, "namespace-links-differ")
    if failure == nil {
      e.edge("methods:\(min(methods.count, 3))")
      interpreter.host.limit = Int.max
      interpreter.host.calls = 0
      e.edge("initialize-failures:\(min(interpreter.initialize(), 2))")
      let devices = interpreter.devices()
      e.edge("devices:\(min(devices.count, 3))")
      for device in devices.prefix(8) {
        for resource in device.resources ?? [] { e.require(inRange(resource), "resource-range-wraps") }
      }
    }
    for (index, (method, count)) in methods.enumerated() {
      var values: [AcpiValue] = []
      for i in 0..<count {
        let byte = arguments.isEmpty ? 0 : arguments[(index + i) % arguments.count]
        switch byte & 3 {
        case 0: values.append(.integer(UInt64(byte)))
        case 1: values.append(.integer(UInt64.max - UInt64(byte)))
        case 2: values.append(.buffer(AcpiBytes([UInt8](repeating: byte, count: Int(byte % 9)))))
        default: values.append(.string(AcpiBytes(Array("TW\(byte)".utf8))))
        }
      }
      let nodes = interpreter.nodeCount
      interpreter.host.limit = perCall
      interpreter.host.calls = 0
      switch interpreter.evaluate(method, values) {
      case .success(let value):
        e.edge("method:returned")
        e.require(size(value) <= limits.objectSize, "object-over-limit")
      case .failure(let error): e.edge("method:\(error)")
      }
      e.require(interpreter.nodeCount == nodes, "method-left-objects")
    }
    for node in others {
      interpreter.host.limit = perCall
      interpreter.host.calls = 0
      if case .success(let value) = interpreter.evaluate(node) {
        e.require(size(value) <= limits.objectSize, "object-over-limit")
      }
    }
    if interpreter.host.slept > 60_000 { e.edge("slept:over-a-minute") }
    if interpreter.host.notified > 0 { e.edge("notified") }
    for violation in interpreter.host.violations { e.fail(violation) }
    return e
  }

  // MARK: Resource templates

  /// The harness's reading of a template (ACPI 6.5 section 6.4): the ranges
  /// and interrupts of the descriptors it knows, nil when the template has a
  /// descriptor it leaves to the package, or is malformed.
  static func expectedResources(_ bytes: [UInt8]) -> (known: Bool, ended: Bool, list: [AcpiResource]) {
    var list: [AcpiResource] = []
    var known = true
    var at = 0
    func little(_ at: Int, _ count: Int) -> UInt64 {
      var value: UInt64 = 0
      for i in 0..<count { value |= UInt64(bytes[at + i]) << UInt64(8 * i) }
      return value
    }
    while at < bytes.count {
      let tag = bytes[at]
      if tag & 0x80 == 0 {
        let length = Int(tag & 7)
        guard at + 1 + length <= bytes.count else { return (known, false, list) }
        if tag >> 3 == 0x0f { return (known, true, list) }
        known = false
        at += 1 + length
        continue
      }
      guard at + 3 <= bytes.count else { return (known, false, list) }
      let length = Int(little(at + 1, 2))
      let body = at + 3
      guard body + length <= bytes.count else { return (known, false, list) }
      switch tag & 0x7f {
      case 0x06 where length == 9:
        list.append(
          .memory(base: little(body + 1, 4), length: little(body + 5, 4), writable: bytes[body] & 1 != 0))
      case 0x0a where length >= 43 && bytes[body] <= 2:
        let base = little(body + 11, 8)
        let count = little(body + 35, 8)
        if base.addingReportingOverflow(count).overflow { known = false }
        list.append(
          .address(
            kind: AcpiAddressKind(rawValue: bytes[body])!, base: base, length: count,
            translation: little(body + 27, 8), produced: bytes[body + 1] & 1 == 0))
      case 0x09 where length >= 2 && bytes[body + 1] > 0 && length >= 2 + 4 * Int(bytes[body + 1]):
        let flags = bytes[body]
        for i in 0..<Int(bytes[body + 1]) {
          list.append(
            .interrupt(
              AcpiInterruptResource(
                number: UInt32(little(body + 2 + 4 * i, 4)), levelTriggered: flags & 2 == 0,
                activeLow: flags & 4 != 0, shared: flags & 8 != 0, wakeCapable: flags & 16 != 0)))
        }
      default: known = false
      }
      at = body + length
    }
    return (known, false, list)
  }

  static func resources(_ bytes: [UInt8]) -> FuzzEvaluation {
    var e = FuzzEvaluation(outcome: "resources")
    let expected = expectedResources(bytes)
    guard let got = acpiResources(bytes) else {
      e.edge("resources:refused")
      e.require(!(expected.known && expected.ended), "resources-differ")
      return e
    }
    e.edge("resources:\(min(got.count, 4))")
    e.require(expected.ended, "resource-without-end-tag")
    if expected.known, expected.ended { e.require(got == expected.list, "resources-differ") }
    for resource in got { e.require(inRange(resource), "resource-range-wraps") }
    return e
  }

  static func inRange(_ resource: AcpiResource) -> Bool {
    switch resource {
    case .memory(let base, let length, _), .io(let base, let length),
      .address(_, let base, let length, _, _):
      return !base.addingReportingOverflow(length).overflow
    default: return true
    }
  }
}
