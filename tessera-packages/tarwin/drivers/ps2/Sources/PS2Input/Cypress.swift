// Cypress PS/2 touchpads in their native absolute mode: the firmware facts
// needed to bring one up, and its variable-length absolute packets turned
// into precision-touchpad HID reports.

/// Everything a Cypress touchpad answers about itself. Distances are in the
/// sensor's units, resolutions in those units a millimetre, and the width
/// and height of the surface in millimetres.
public struct PS2CypressTouchpadInfo: Equatable, Sendable {
  /// The firmware version in the low seven bits of the identity answer.
  public let firmwareVersion: Int
  /// Whether this firmware's metrics answer is trustworthy. Version 11 and
  /// later answer the metrics command with values that are not metrics.
  public let metricsSupported: Bool
  public let width: Int
  public let height: Int
  public let xMaximum: Int
  public let yMaximum: Int
  public let pressureMinimum: Int
  public let pressureMaximum: Int
  public let xResolution: Int
  public let yResolution: Int

  public init(
    firmwareVersion: Int, metricsSupported: Bool, width: Int, height: Int,
    xMaximum: Int, yMaximum: Int, pressureMinimum: Int, pressureMaximum: Int,
    xResolution: Int, yResolution: Int
  ) {
    self.firmwareVersion = firmwareVersion
    self.metricsSupported = metricsSupported
    self.width = width
    self.height = height
    self.xMaximum = xMaximum
    self.yMaximum = yMaximum
    self.pressureMinimum = pressureMinimum
    self.pressureMaximum = pressureMaximum
    self.xResolution = xResolution
    self.yResolution = yResolution
  }

  /// A product identity the pass-through PS/2 identity cannot carry. The
  /// high byte names Cypress' protocol family within this driver and the
  /// low byte is the firmware version.
  var product: UInt16 { UInt16(0x4300 | (firmwareVersion & 0x7f)) }

  /// The packet form carries one position except in its two-contact form.
  var contactCount: Int { 2 }
  /// The header counts as many as five contacts even when their positions
  /// are not independent.
  var firmwareContactCount: Int { 5 }
  /// Absolute packets carry left and right wired-button bits. Their third
  /// low bit is the multi-finger-tap marker, not a middle button.
  var buttonCount: Int { 2 }
}

enum PS2CypressFormat {
  private static func append16(_ bytes: inout [UInt8], _ item: UInt8, _ value: Int) {
    bytes += [item, UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
  }

  private static func logicalRange(_ bytes: inout [UInt8], maximum: Int) {
    bytes += [0x15, 0x00]
    append16(&bytes, 0x26, maximum)
  }

  /// One logical finger collection: confidence and tip flags, contact
  /// identifier, X and Y, and pressure. The packet form has no width.
  private static func contact(_ bytes: inout [UInt8], info: PS2CypressTouchpadInfo) {
    bytes += [
      0x09, 0x22, 0xa1, 0x02,
      0x15, 0x00, 0x25, 0x01, 0x09, 0x47, 0x09, 0x42,
      0x95, 0x02, 0x75, 0x01, 0x81, 0x02,
      0x95, 0x01, 0x75, 0x03, 0x25, UInt8(info.contactCount - 1), 0x09, 0x51, 0x81, 0x02,
      0x75, 0x01, 0x95, 0x03, 0x81, 0x03,
      0x05, 0x01,
    ]
    logicalRange(&bytes, maximum: info.xMaximum)
    bytes += [0x75, 0x10, 0x95, 0x01, 0x09, 0x30, 0x81, 0x02]
    logicalRange(&bytes, maximum: info.yMaximum)
    bytes += [
      0x09, 0x31, 0x81, 0x02,
      // The contact pressure field is the protocol's byte-wide value. The
      // firmware's pressure metrics describe touch sensitivity, not a
      // narrower wire range.
      0x05, 0x0d, 0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08,
      0x09, 0x30, 0x81, 0x02,
      0xc0,
    ]
  }

  /// The descriptor of the HID precision touchpad the driver translates
  /// to. Two positions are tracked; the contact-count field still carries
  /// the firmware's count of as many as five fingers.
  static func descriptor(_ info: PS2CypressTouchpadInfo) -> [UInt8] {
    var bytes: [UInt8] = [0x05, 0x0d, 0x09, 0x05, 0xa1, 0x01, 0x85, 0x01]
    for _ in 0..<info.contactCount { contact(&bytes, info: info) }
    bytes += [
      0x05, 0x0d, 0x09, 0x54, 0x15, 0x00, 0x25, UInt8(info.firmwareContactCount),
      0x75, 0x08, 0x95, 0x01, 0x81, 0x02,
      0x05, 0x09, 0x19, 0x01, 0x29, UInt8(info.buttonCount),
      0x15, 0x00, 0x25, 0x01, 0x75, 0x01,
      0x95, UInt8(info.buttonCount), 0x81, 0x02,
    ]
    let padding = 8 - info.buttonCount
    if padding > 0 { bytes += [0x75, UInt8(padding), 0x95, 0x01, 0x81, 0x03] }
    bytes.append(0xc0)
    return bytes
  }

  static let contactBytes = 6

  static func reportBytes(_ info: PS2CypressTouchpadInfo) -> Int {
    // Identifier, contacts, contact count and the one-byte button field.
    1 + info.contactCount * contactBytes + 2
  }
}

private struct PS2CypressContact: Equatable {
  var active = false
  var id: Int
  var x = 0
  var y = 0
  var pressure = 0
}

private struct PS2CypressPosition: Equatable {
  var x: Int
  var y: Int
  var pressure: Int
}

/// The stateful decoder of one touchpad's packet stream. The first byte
/// says how many contacts the firmware counts and whether one or two
/// positions follow; a header of zero is the one-byte all-fingers-up
/// packet. Contact identifiers are kept stable by assigning each new
/// position to the closest already-active slot.
struct PS2CypressDecoder {
  let info: PS2CypressTouchpadInfo
  private var packet: [UInt8] = []
  private var packetBytes = 5
  private var contacts = (0..<2).map { PS2CypressContact(id: $0) }
  private var buttonState: UInt8 = 0
  private var reportedContactCount = 0

  init(info: PS2CypressTouchpadInfo) {
    self.info = info
    packet.reserveCapacity(8)
  }

  mutating func resynchronize() {
    packet.removeAll(keepingCapacity: true)
    packetBytes = 5
  }

  /// A report with every contact and button up, used when the device may
  /// have forgotten what was held over sleep. Nil when nothing was down.
  mutating func releaseAll() -> PS2DecoderEvent? {
    let needed = contacts.contains(where: \.active) || buttonState != 0
    resynchronize()
    for index in contacts.indices { contacts[index].active = false }
    reportedContactCount = 0
    buttonState = 0
    guard needed else { return nil }
    return .report(report())
  }

  private func clampedX(_ value: Int) -> Int {
    min(info.xMaximum, max(0, value))
  }

  private func clampedY(_ value: Int) -> Int {
    min(info.yMaximum, max(0, value))
  }

  /// Bits 6 and 7 count contacts directly, except that the horizontal
  /// scroll bit turns zero into four and two into five. Other combinations
  /// with that bit are palm or invalid contacts and count as no touch.
  private func fingerCount(_ header: UInt8) -> Int {
    let count = Int(header >> 6)
    if count == 1 { return 1 }
    if header & 0x20 != 0 {
      switch count {
      case 0: return 4
      case 2: return 5
      default: return 0
      }
    }
    return count
  }

  private func distance(_ position: PS2CypressPosition, _ contact: PS2CypressContact) -> Int {
    let x = position.x - contact.x
    let y = position.y - contact.y
    return x * x + y * y
  }

  /// Assigns the positions of one packet to stable contact slots. Only
  /// movement cost of already-active slots matters; inactive slots are
  /// interchangeable. This is the two-slot form of nearest-neighbour
  /// tracking, and it never exchanges two moving contacts by accident.
  private mutating func assign(_ positions: [PS2CypressPosition]) {
    var assigned: [Int: PS2CypressPosition] = [:]
    if positions.count == 1 {
      let active = contacts.indices.filter { contacts[$0].active }
      let slot: Int
      if active.isEmpty {
        slot = contacts.firstIndex(where: { !$0.active }) ?? 0
      } else {
        slot = active.min { distance(positions[0], contacts[$0]) < distance(positions[0], contacts[$1]) } ?? 0
      }
      assigned[slot] = positions[0]
    } else if positions.count >= 2 {
      func cost(_ order: [Int]) -> Int {
        var cost = 0
        for (positionIndex, slot) in order.enumerated() where contacts[slot].active {
          cost += distance(positions[positionIndex], contacts[slot])
        }
        return cost
      }
      let best = cost([0, 1]) <= cost([1, 0]) ? [0, 1] : [1, 0]
      for (positionIndex, slot) in best.enumerated() { assigned[slot] = positions[positionIndex] }
    }

    for index in contacts.indices {
      if let position = assigned[index] {
        contacts[index].active = true
        contacts[index].x = clampedX(position.x)
        contacts[index].y = clampedY(position.y)
        contacts[index].pressure = position.pressure
      } else {
        contacts[index].active = false
        contacts[index].pressure = 0
      }
    }
  }

  private func report() -> [UInt8] {
    var bytes: [UInt8] = [1]
    for contact in contacts {
      let flags: UInt8 = (contact.active ? 3 : 0) | UInt8(contact.id & 7) << 2
      bytes += [
        flags,
        UInt8(truncatingIfNeeded: contact.x), UInt8(truncatingIfNeeded: contact.x >> 8),
        UInt8(truncatingIfNeeded: contact.y), UInt8(truncatingIfNeeded: contact.y >> 8),
        UInt8(truncatingIfNeeded: contact.pressure),
      ]
    }
    bytes += [UInt8(truncatingIfNeeded: reportedContactCount), buttonState]
    return bytes
  }

  private mutating func process(_ bytes: [UInt8]) -> PS2DecoderEvent {
    let header = bytes[0]
    let count = fingerCount(header)
    var positions: [PS2CypressPosition] = []

    if count != 0 {
      let first = PS2CypressPosition(
        x: Int(bytes[1] & 0x70) << 4 | Int(bytes[2]),
        y: Int(bytes[1] & 0x07) << 8 | Int(bytes[3]),
        pressure: Int(bytes[4]))
      positions.append(first)
      if count == 2, bytes.count >= 8 {
        positions.append(
          PS2CypressPosition(
            x: Int(bytes[5] & 0xf0) << 4 | Int(bytes[6]),
            y: Int(bytes[5] & 0x0f) << 8 | Int(bytes[7]),
            pressure: first.pressure))
      }
    }
    assign(positions)

    reportedContactCount = count
    var buttons = header & 0x03
    // A multi-finger tap in a button zone is not a wired-button click.
    if header & 0x04 != 0 { buttons &= ~1 }
    buttonState = buttons & 0x03
    return .report(report())
  }

  mutating func accept(_ byte: UInt8) -> PS2DecoderEvent? {
    packet.append(byte)
    if packet.count == 2, packet[0] == 0xaa, packet[1] == 0x00 {
      resynchronize()
      return .announced
    }

    if packet.count == 1 {
      // A zero header is the complete finger-leave packet. Bit 3 may never
      // be set in absolute mode; such a byte is the middle of a packet
      // whose start was lost and is dropped rather than interpreted.
      if byte & 0xfc == 0 {
        defer { resynchronize() }
        return process(packet)
      }
      guard byte & 0x08 == 0 else {
        resynchronize()
        return nil
      }
      packetBytes = fingerCount(byte) == 2 ? 8 : 5
      return nil
    }
    guard packet.count >= packetBytes else { return nil }
    let whole = packet
    resynchronize()
    return process(whole)
  }
}
