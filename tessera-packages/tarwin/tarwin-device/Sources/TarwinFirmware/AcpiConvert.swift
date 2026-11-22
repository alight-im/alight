/// AML data-type conversion, comparison and concatenation (ACPI 6.5
/// §19.3.5), matching ACPICA where the specification leaves a choice.
import TarwinDevice

extension AcpiInterpreter {
  func resolve(root: Bool, carets: Int, _ segments: [UInt32], from scope: Int32) -> Int32? {
    var at: Int32 = root ? 0 : scope
    for _ in 0..<carets {
      guard at != 0 else { return nil }
      at = nodes[Int(at)].parent
    }
    if segments.isEmpty { return at }
    if !root, carets == 0, segments.count == 1 {
      while true {
        if let found = child(at, segments[0]) { return found }
        guard at != 0 else { return nil }
        at = nodes[Int(at)].parent
      }
    }
    for name in segments {
      guard let next = child(at, name) else { return nil }
      at = next
    }
    return at
  }

  /// Resolves an encoded AML NameString kept outside a definition block.
  func lookup(_ encoded: [UInt8], from scope: AcpiNodeID) -> AcpiNodeID? {
    guard let start = live(scope) else { return nil }
    var at = 0
    var root = false
    var carets = 0
    if at < encoded.count, encoded[at] == 0x5c {
      root = true
      at += 1
    }
    while at < encoded.count, encoded[at] == 0x5e {
      carets += 1
      at += 1
    }
    guard at < encoded.count else { return nil }
    var count = 1
    switch encoded[at] {
    case 0x00:
      count = 0
      at += 1
    case 0x2e:
      count = 2
      at += 1
    case 0x2f:
      guard at + 1 < encoded.count else { return nil }
      count = Int(encoded[at + 1])
      at += 2
    default: break
    }
    guard encoded.count - at == 4 * count else { return nil }
    var segments: [UInt32] = []
    for i in 0..<count {
      let p = at + 4 * i
      segments.append(
        UInt32(encoded[p]) | UInt32(encoded[p + 1]) << 8 | UInt32(encoded[p + 2]) << 16
          | UInt32(encoded[p + 3]) << 24)
    }
    return resolve(root: root, carets: carets, segments, from: start).map { id($0) }
  }

  /// Resolves a textual path such as `\_SB.PCI0._HID` or `^FOO`. Segments
  /// shorter than four characters are padded with `_` as ASL does.
  public func lookup(_ path: [UInt8], from scope: AcpiNodeID? = nil) -> AcpiNodeID? {
    guard let start = live(scope ?? root) else { return nil }
    var at = 0
    var root = false
    var carets = 0
    if at < path.count, path[at] == 0x5c {
      root = true
      at += 1
    }
    while at < path.count, path[at] == 0x5e {
      carets += 1
      at += 1
    }
    var segments: [UInt32] = []
    var current: [UInt8] = []
    func flush() -> Bool {
      guard (1...4).contains(current.count) else { return false }
      while current.count < 4 { current.append(0x5f) }
      segments.append(
        UInt32(current[0]) | UInt32(current[1]) << 8 | UInt32(current[2]) << 16
          | UInt32(current[3]) << 24)
      current.removeAll(keepingCapacity: true)
      return true
    }
    while at < path.count {
      if path[at] == 0x2e {
        guard flush() else { return nil }
      } else {
        current.append(path[at])
      }
      at += 1
    }
    if !current.isEmpty || !segments.isEmpty { guard flush() else { return nil } }
    return resolve(root: root, carets: carets, segments, from: start).map { id($0) }
  }

  // MARK: Conversions

  /// Implicit conversion to Integer.
  mutating func toInteger(_ value: AcpiValue) throws(AcpiError) -> UInt64 {
    switch value {
    case .integer(let integer): return integer
    case .buffer(let bytes):
      guard !bytes.bytes.isEmpty else { throw .range }
      var result: UInt64 = 0
      for (i, byte) in bytes.bytes.enumerated() where i < width {
        result |= UInt64(byte) << (8 * UInt64(i))
      }
      return result
    case .string(let bytes):
      // Hexadecimal, optional leading blanks and "0x", up to the first
      // character that is not a hexadecimal digit.
      var at = 0
      let s = bytes.bytes
      while at < s.count, s[at] == 0x20 || s[at] == 0x09 { at += 1 }
      if at + 1 < s.count, s[at] == 0x30, s[at + 1] | 0x20 == 0x78 { at += 2 }
      var result: UInt64 = 0
      var digits = 0
      while at < s.count, let digit = acpiHexDigit(s[at]) {
        if result != 0 || digit != 0 { digits += 1 }
        guard digits <= width * 2 else { throw .range }
        result = result << 4 | UInt64(digit)
        at += 1
      }
      return result
    default: throw .type
    }
  }

  /// Explicit `ToInteger` of a string: decimal, or hexadecimal after "0x".
  func explicitInteger(_ s: [UInt8]) throws(AcpiError) -> UInt64 {
    var at = 0
    while at < s.count, s[at] == 0x20 || s[at] == 0x09 { at += 1 }
    var result: UInt64 = 0
    if at + 1 < s.count, s[at] == 0x30, s[at + 1] | 0x20 == 0x78 {
      at += 2
      while at < s.count, let digit = acpiHexDigit(s[at]) {
        guard result >> 60 == 0 else { throw .range }
        result = result << 4 | UInt64(digit)
        at += 1
      }
    } else {
      while at < s.count, (0x30...0x39).contains(s[at]) {
        let (scaled, high) = result.multipliedReportingOverflow(by: 10)
        let (sum, carry) = scaled.addingReportingOverflow(UInt64(s[at] - 0x30))
        guard !high, !carry else { throw .range }
        result = sum
        at += 1
      }
    }
    guard result <= ones else { throw .range }
    return result
  }

  /// Implicit conversion to Buffer bytes.
  mutating func toBuffer(_ value: AcpiValue) throws(AcpiError) -> [UInt8] {
    switch value {
    case .integer(let integer):
      return (0..<width).map { UInt8(truncatingIfNeeded: integer >> (8 * UInt64($0))) }
    case .buffer(let bytes): return bytes.bytes
    case .string(let bytes): return bytes.bytes + [0]
    default: throw .type
    }
  }

  /// Implicit conversion to String characters.
  mutating func toString(_ value: AcpiValue) throws(AcpiError) -> [UInt8] {
    switch value {
    case .string(let bytes): return bytes.bytes
    case .integer(let integer):
      return (0..<(width * 2)).map {
        acpiHexCharacter(UInt8(truncatingIfNeeded: integer >> (4 * UInt64(width * 2 - 1 - $0))))
      }
    case .buffer(let bytes):
      var result: [UInt8] = []
      for (i, byte) in bytes.bytes.enumerated() {
        if i > 0 { result.append(0x20) }
        result += [0x30, 0x78]
        result.append(acpiHexCharacter(byte >> 4))
        result.append(acpiHexCharacter(byte))
      }
      return result
    default: throw .type
    }
  }

  /// `ToHexString` / `ToDecimalString` of an Integer or Buffer.
  func explicitString(_ value: AcpiValue, hexadecimal: Bool) throws(AcpiError) -> [UInt8] {
    func decimal(_ value: UInt64) -> [UInt8] {
      var digits: [UInt8] = []
      var rest = value
      repeat {
        digits.append(0x30 + UInt8(rest % 10))
        rest /= 10
      } while rest != 0
      return digits.reversed()
    }
    switch value {
    case .integer(let integer):
      if !hexadecimal { return decimal(integer) }
      // Every digit of the integer width, as ACPICA prints it.
      return (0..<(width * 2)).map {
        acpiHexCharacter(UInt8(truncatingIfNeeded: integer >> (4 * UInt64(width * 2 - 1 - $0))))
      }
    case .buffer(let bytes):
      guard bytes.bytes.count <= limits.objectSize / 5 else { throw .capacity }
      var result: [UInt8] = []
      for (i, byte) in bytes.bytes.enumerated() {
        if i > 0 { result.append(0x2c) }
        if hexadecimal {
          result += [0x30, 0x78, acpiHexCharacter(byte >> 4), acpiHexCharacter(byte)]
        } else {
          result += decimal(UInt64(byte))
        }
      }
      return result
    default: throw .type
    }
  }

  /// The type of the first operand decides; the second converts to it.
  mutating func concatenate(_ a: AcpiValue, _ b: AcpiValue) throws(AcpiError) -> AcpiValue {
    // An operand that is not data stands for a description of its type
    // (ACPI 6.5 §19.6.12 table 19.5).
    var a = a
    var b = b
    if let name = typeDescription(a) { a = .string(AcpiBytes(name)) }
    if let name = typeDescription(b) { b = .string(AcpiBytes(name)) }
    let bytes: [UInt8]
    let string: Bool
    switch a {
    case .integer:
      bytes = try toBuffer(a) + (try toBuffer(.integer(try toInteger(b))))
      string = false
    case .buffer(let first):
      bytes = first.bytes + (try toBuffer(b))
      string = false
    case .string(let first):
      bytes = first.bytes + (try toString(b))
      string = true
    default: throw .type
    }
    guard bytes.count <= limits.objectSize else { throw .capacity }
    return string ? .string(AcpiBytes(bytes)) : .buffer(AcpiBytes(bytes))
  }

  private func typeDescription(_ value: AcpiValue) -> [UInt8]? {
    let name: StaticString
    switch value {
    case .integer, .string, .buffer: return nil
    case .uninitialized: name = "[Uninitialized Object]"
    case .package: name = "[Package Object]"
    case .reference(.node(let id)):
      guard let node = live(id) else { return nil }
      switch nodes[Int(node)].object {
      case .device: name = "[Device Object]"
      case .thermalZone: name = "[Thermal Zone Object]"
      case .processor: name = "[Processor Object]"
      case .powerResource: name = "[Power Resource Object]"
      case .method, .interfaceQuery: name = "[Control Method Object]"
      case .region: name = "[Operation Region Object]"
      case .mutex: name = "[Mutex Object]"
      case .event: name = "[Event Object]"
      default: return nil
      }
    default: return nil
    }
    return name.withUTF8Buffer { Array($0) }
  }

  /// Negative, zero or positive as `a` orders before, with or after `b`.
  mutating func compare(_ a: AcpiValue, _ b: AcpiValue) throws(AcpiError) -> Int {
    let first: [UInt8], second: [UInt8]
    switch a {
    case .integer(let x):
      let y = try toInteger(b)
      return x == y ? 0 : (x < y ? -1 : 1)
    case .string(let bytes):
      first = bytes.bytes
      second = try toString(b)
    case .buffer(let bytes):
      first = bytes.bytes
      second = try toBuffer(b)
    default: throw .type
    }
    for i in 0..<min(first.count, second.count) where first[i] != second[i] {
      return first[i] < second[i] ? -1 : 1
    }
    return first.count == second.count ? 0 : (first.count < second.count ? -1 : 1)
  }

  /// One `Match` condition; an element that cannot convert never matches.
  mutating func matches(_ element: AcpiValue, _ relation: UInt8, _ operand: AcpiValue) -> Bool {
    if relation == 0 { return true }
    guard let order = try? compare(operand, element) else { return false }
    switch relation {
    case 1: return order == 0  // MEQ
    case 2: return order >= 0  // MLE: element <= operand
    case 3: return order > 0  // MLT
    case 4: return order <= 0  // MGE
    default: return order < 0  // MGT
    }
  }
}

func acpiHexDigit(_ character: UInt8) -> UInt8? {
  switch character {
  case 0x30...0x39: return character - 0x30
  case 0x41...0x46: return character - 0x41 + 10
  case 0x61...0x66: return character - 0x61 + 10
  default: return nil
  }
}

func acpiHexCharacter(_ nibble: UInt8) -> UInt8 {
  let value = nibble & 0x0f
  return value < 10 ? 0x30 + value : 0x41 + value - 10
}
