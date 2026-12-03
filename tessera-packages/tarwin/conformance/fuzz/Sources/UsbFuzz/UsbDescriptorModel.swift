/// The harness's own reading of USB descriptors, written from USB 2.0
/// sections 9.6.1 to 9.6.6, USB 3.2 section 9.6.7 and CDC 1.2 section 5.2.3.
/// It shares no code with the packages it judges.
enum UsbModel {
  enum Speed: UInt8, CaseIterable {
    case full = 1
    case low = 2
    case high = 3
    case superSpeed = 4
    case superSpeedPlus = 5
    var isSuper: Bool { self == .superSpeed || self == .superSpeedPlus }
  }

  enum Verdict: Equatable {
    /// Only constructs the specification defines completely: must be accepted.
    case sound
    /// Breaks a rule no host can repair: must be refused.
    case malformed(String)
    /// Left to the host; only the invariants of an accepted result apply.
    case undecided(String)
  }

  struct Piece: Equatable {
    let offset: Int
    let length: Int
    let type: UInt8
  }

  struct Endpoint: Equatable {
    var address: UInt8
    var attributes: UInt8
    var rawPacket: UInt16
    var interval: UInt8
    var length: Int
    var companion: [UInt8]?
    var packet: Int { Int(rawPacket & 0x7ff) }
    var kind: UInt8 { attributes & 3 }
  }

  struct Interface: Equatable {
    var number: UInt8
    var alternate: UInt8
    var declared: UInt8
    var interfaceClass: UInt8
    var subclass: UInt8
    var interfaceProtocol: UInt8
    var endpoints: [Endpoint] = []
    /// Class-specific descriptors (type 0x24) between this interface
    /// descriptor and the next one.
    var classSpecific: [[UInt8]] = []
  }

  struct Configuration {
    var verdict: Verdict
    var interfaces: [Interface] = []
    var pieces: [Piece] = []
  }

  static func word(_ bytes: [UInt8], _ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }

  /// The descriptors that follow `from`, when their lengths tile the bytes.
  static func pieces(_ bytes: [UInt8], from: Int) -> [Piece]? {
    var found: [Piece] = []
    var at = from
    while at < bytes.count {
      guard at + 2 <= bytes.count else { return nil }
      let length = Int(bytes[at])
      guard length >= 2, at + length <= bytes.count else { return nil }
      found.append(Piece(offset: at, length: length, type: bytes[at + 1]))
      at += length
    }
    return found
  }

  // MARK: Device descriptor

  static func device(_ bytes: [UInt8], speed: Speed) -> Verdict {
    guard bytes.count == 18, bytes[0] == 18, bytes[1] == 1 else { return .malformed("frame") }
    guard bytes[17] != 0 else { return .malformed("no-configuration") }
    let packet = bytes[7]
    let legal: Bool
    switch speed {
    case .low: legal = packet == 8
    case .full: legal = [8, 16, 32, 64].contains(packet)
    case .high: legal = packet == 64
    case .superSpeed, .superSpeedPlus: legal = packet == 9
    }
    guard legal else { return .malformed("packet-zero") }
    let release = word(bytes, 2)
    for value in [release, word(bytes, 12)] {
      for shift in stride(from: 0, to: 16, by: 4) where (value >> shift) & 15 > 9 {
        return .undecided("bcd")
      }
    }
    let least: Int
    switch speed {
    case .low, .full: least = 0x0100
    case .high: least = 0x0200
    case .superSpeed: least = 0x0300
    case .superSpeedPlus: least = 0x0310
    }
    return release >= least ? .sound : .undecided("release-below-speed")
  }

  // MARK: Configuration descriptor

  /// Whether one endpoint uses only encodings its speed defines.
  static func strict(_ endpoint: Endpoint, speed: Speed) -> Bool {
    guard endpoint.length == 7 || endpoint.length == 9, endpoint.address & 0x70 == 0,
      endpoint.attributes & 0xc0 == 0, endpoint.rawPacket & 0xe000 == 0, endpoint.packet > 0
    else { return false }
    let additional = Int(endpoint.rawPacket >> 11) & 3
    let interval = Int(endpoint.interval)
    switch endpoint.kind {
    case 0: return false
    case 1: guard endpoint.attributes & 0x30 != 0x30 else { return false }
    default: guard endpoint.attributes & 0x3c == 0 else { return false }
    }
    switch speed {
    case .low:
      guard endpoint.kind == 3, additional == 0, endpoint.packet <= 8, interval >= 10 else {
        return false
      }
    case .full:
      guard additional == 0 else { return false }
      switch endpoint.kind {
      case 2: guard [8, 16, 32, 64].contains(endpoint.packet) else { return false }
      case 3: guard endpoint.packet <= 64, interval >= 1 else { return false }
      default: guard endpoint.packet <= 1023, interval == 1 else { return false }
      }
    case .high:
      if endpoint.kind == 2 {
        guard endpoint.packet == 512, additional == 0 else { return false }
      } else {
        guard endpoint.packet <= 1024, (1...16).contains(interval), additional <= 2,
          additional == 0 || endpoint.packet > 512
        else { return false }
      }
    case .superSpeed, .superSpeedPlus:
      guard additional == 0, let companion = endpoint.companion, companion.count == 6,
        companion[2] <= 15
      else { return false }
      let burst = Int(companion[2]) + 1
      let perInterval = Int(companion[4]) | Int(companion[5]) << 8
      switch endpoint.kind {
      case 2:
        guard endpoint.packet == 1024, companion[3] & 0xe0 == 0, companion[3] & 0x1f <= 16,
          perInterval == 0
        else { return false }
      case 3:
        guard endpoint.packet <= 1024, (1...16).contains(interval), companion[3] == 0,
          burst == 1 || endpoint.packet == 1024, (1...endpoint.packet * burst).contains(perInterval)
        else { return false }
      default:
        let mult = Int(companion[3] & 3) + 1
        guard endpoint.packet <= 1024, (1...16).contains(interval), companion[3] & 0xfc == 0,
          mult <= 3, burst == 1 || endpoint.packet == 1024,
          (1...endpoint.packet * burst * mult).contains(perInterval)
        else { return false }
      }
    }
    return true
  }

  static func configuration(_ bytes: [UInt8], speed: Speed) -> Configuration {
    guard bytes.count >= 9, bytes[0] == 9, bytes[1] == 2, word(bytes, 2) == bytes.count else {
      return Configuration(verdict: .malformed("header"))
    }
    guard let pieces = pieces(bytes, from: 9) else {
      return Configuration(verdict: .malformed("lengths"))
    }
    var interfaces: [Interface] = []
    var doubt: String?
    func unsure(_ why: String) { if doubt == nil { doubt = why } }
    var owed = false  // a SuperSpeed endpoint whose companion has to come next
    for piece in pieces {
      let at = piece.offset
      if owed, piece.type != 48 {
        return Configuration(verdict: .malformed("companion-missing"))
      }
      switch piece.type {
      case 4:
        guard piece.length >= 9 else { return Configuration(verdict: .malformed("interface-short")) }
        if piece.length != 9 { unsure("interface-long") }
        if interfaces.contains(where: { $0.number == bytes[at + 2] && $0.alternate == bytes[at + 3] }) {
          return Configuration(verdict: .malformed("interface-twice"))
        }
        interfaces.append(
          Interface(
            number: bytes[at + 2], alternate: bytes[at + 3], declared: bytes[at + 4],
            interfaceClass: bytes[at + 5], subclass: bytes[at + 6], interfaceProtocol: bytes[at + 7]))
      case 5:
        guard piece.length >= 7 else { return Configuration(verdict: .malformed("endpoint-short")) }
        guard !interfaces.isEmpty else {
          return Configuration(verdict: .malformed("endpoint-before-interface"))
        }
        guard bytes[at + 2] & 15 != 0 else {
          return Configuration(verdict: .malformed("endpoint-zero"))
        }
        interfaces[interfaces.count - 1].endpoints.append(
          Endpoint(
            address: bytes[at + 2], attributes: bytes[at + 3], rawPacket: UInt16(word(bytes, at + 4)),
            interval: bytes[at + 6], length: piece.length))
        owed = speed.isSuper
      case 48:
        guard speed.isSuper else {
          unsure("companion-at-usb2")
          continue
        }
        guard owed else {
          unsure("companion-alone")
          continue
        }
        guard piece.length >= 6 else { return Configuration(verdict: .malformed("companion-short")) }
        owed = false
        let last = interfaces.count - 1
        interfaces[last].endpoints[interfaces[last].endpoints.count - 1].companion =
          Array(bytes[at..<at + piece.length])
      case 0x24:
        if !interfaces.isEmpty {
          interfaces[interfaces.count - 1].classSpecific.append(Array(bytes[at..<at + piece.length]))
        }
      default: break
      }
    }
    if owed { return Configuration(verdict: .malformed("companion-missing")) }
    guard bytes[5] != 0 else { return Configuration(verdict: .malformed("value-zero")) }
    var owners: [UInt8: (UInt8, UInt8)] = [:]
    for interface in interfaces {
      guard interface.endpoints.count == Int(interface.declared) else {
        return Configuration(verdict: .malformed("endpoint-count"))
      }
      for endpoint in interface.endpoints {
        if let owner = owners[endpoint.address],
          owner.0 != interface.number || owner.1 == interface.alternate
        {
          return Configuration(verdict: .malformed("endpoint-shared"))
        }
        owners[endpoint.address] = (interface.number, interface.alternate)
      }
    }
    let numbers = Set(interfaces.map(\.number))
    if bytes[4] == 0 { unsure("no-interface") }
    guard numbers.count == Int(bytes[4]) || bytes[4] == 0 else {
      return Configuration(verdict: .malformed("interface-count"))
    }
    if bytes[7] & 0x80 == 0 || bytes[7] & 0x0f != 0 { unsure("attributes") }
    for number in numbers {
      if Int(number) >= numbers.count { unsure("numbering") }
      if !interfaces.contains(where: { $0.number == number && $0.alternate == 0 }) {
        unsure("no-default-setting")
      }
    }
    for interface in interfaces {
      for endpoint in interface.endpoints where !strict(endpoint, speed: speed) {
        unsure("endpoint-encoding")
      }
    }
    return Configuration(
      verdict: doubt.map { .undecided($0) } ?? .sound, interfaces: interfaces, pieces: pieces)
  }

  // MARK: Functions of several interfaces

  /// The interfaces of the function `interface` leads: an association that
  /// starts at it (USB 3.2 section 9.6.4) and the subordinates of a Union
  /// descriptor it carries (CDC 1.2 section 5.2.3.2), among those declared.
  static func functionInterfaces(_ bytes: [UInt8], pieces: [Piece], interface: UInt8) -> Set<UInt8> {
    var declared: Set<UInt8> = []
    var members: Set<UInt8> = []
    var current: UInt8?
    for piece in pieces {
      let at = piece.offset
      switch piece.type {
      case 4 where piece.length >= 9:
        declared.insert(bytes[at + 2])
        current = bytes[at + 2]
      case 0x0b where piece.length >= 8:
        let first = Int(bytes[at + 2])
        let count = Int(bytes[at + 3])
        if first == Int(interface), count >= 1, first + count <= 256 {
          for number in first..<first + count { members.insert(UInt8(number)) }
        }
      case 0x24 where piece.length >= 5 && bytes[at + 2] == 6:
        if current == interface, bytes[at + 3] == interface {
          for index in at + 4..<at + piece.length { members.insert(bytes[index]) }
        }
      default: break
      }
    }
    return members.intersection(declared).union([interface])
  }

  /// Whether `control` is, beyond doubt, the communication interface of an
  /// Ethernet (ECM) or network (NCM) control model function.
  static func certainNetworkFunction(_ configuration: Configuration, control: UInt8) -> Bool {
    guard
      let setting = configuration.interfaces.first(where: { $0.number == control && $0.alternate == 0 }),
      setting.interfaceClass == 2, setting.subclass == 6 || setting.subclass == 0x0d
    else { return false }
    let unions = setting.classSpecific.filter { $0.count >= 3 && $0[2] == 6 }
    let ethernet = setting.classSpecific.filter { $0.count >= 3 && $0[2] == 0x0f }
    let network = setting.classSpecific.filter { $0.count >= 3 && $0[2] == 0x1a }
    guard unions.count == 1, unions[0].count == 5, unions[0][3] == control, unions[0][4] != control,
      ethernet.count == 1, ethernet[0].count == 13, ethernet[0][3] != 0,
      setting.subclass == 6 ? network.isEmpty : network.count == 1 && network[0].count == 6
    else { return false }
    return configuration.interfaces.contains { data in
      data.number == unions[0][4] && data.interfaceClass == 0x0a
        && data.endpoints.contains { $0.kind == 2 && $0.address & 0x80 != 0 }
        && data.endpoints.contains { $0.kind == 2 && $0.address & 0x80 == 0 }
    }
  }
}

/// Builds configuration descriptors for seeds.
struct UsbConfigurationWriter {
  var body: [UInt8] = []
  var interfaces: Set<UInt8> = []

  mutating func interface(
    _ number: UInt8, alternate: UInt8 = 0, endpoints: UInt8, class c: UInt8, subclass: UInt8,
    protocol p: UInt8
  ) {
    interfaces.insert(number)
    body += [9, 4, number, alternate, endpoints, c, subclass, p, 0]
  }

  mutating func endpoint(_ address: UInt8, attributes: UInt8, packet: UInt16, interval: UInt8 = 0) {
    body += [7, 5, address, attributes, UInt8(packet & 0xff), UInt8(packet >> 8), interval]
  }

  mutating func companion(burst: UInt8 = 0, attributes: UInt8 = 0, perInterval: UInt16 = 0) {
    body += [6, 48, burst, attributes, UInt8(perInterval & 0xff), UInt8(perInterval >> 8)]
  }

  mutating func raw(_ bytes: [UInt8]) { body += bytes }

  func finish(value: UInt8 = 1, attributes: UInt8 = 0x80, power: UInt8 = 50) -> [UInt8] {
    let total = 9 + body.count
    return [9, 2, UInt8(total & 0xff), UInt8(total >> 8), UInt8(interfaces.count), value, 0, attributes, power]
      + body
  }
}
