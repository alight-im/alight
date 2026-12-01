// Elantech PS/2 touchpads of hardware version 4 in their native absolute
// mode: the firmware facts needed to bring one up, and its six-byte head,
// motion and status packets turned into precision-touchpad HID reports.

/// Everything a version-4 Elantech touchpad answers about itself. Firmware
/// and sample values are kept packed as the device sends them; ranges and
/// trace geometry are decoded to their integer units.
public struct PS2ElantechTouchpadInfo: Equatable, Sendable {
  public let firmwareVersion: UInt32
  /// The integrated-circuit generation after the pattern query, when one
  /// was needed. The packet form's own generation bits remain in
  /// `firmwareVersion`.
  public let icVersion: UInt32
  public let productID: UInt16
  public let capabilities: UInt32
  public let samples: UInt32
  public let crcEnabled: Bool
  public let xResolution: Int
  public let yResolution: Int
  public let xMaximum: Int
  public let yMaximum: Int
  /// One sensor trace in surface units.
  public let width: Int
  public let xTraces: Int
  public let yTraces: Int
  /// The auxiliary bus bits of the resolution query, preserved for the
  /// node's identity rather than used to choose a different driver here.
  public let bus: Int
  public let clickpad: Bool
  public let hasMiddleButton: Bool
  public let hasTrackpoint: Bool

  var buttonCount: Int {
    if clickpad { return 1 }
    return hasMiddleButton ? 3 : 2
  }

  /// The generation nibble the packet signatures are selected by.
  var packetICVersion: UInt32 { firmwareVersion >> 16 & 0x0f }
  var secondSampleByte: UInt8 { UInt8(truncatingIfNeeded: samples >> 8) }
}

enum PS2ElantechFormat {
  private static func append16(_ bytes: inout [UInt8], _ item: UInt8, _ value: Int) {
    bytes += [item, UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
  }

  private static func logicalRange(_ bytes: inout [UInt8], maximum: Int) {
    bytes += [0x15, 0x00]
    append16(&bytes, 0x26, maximum)
  }

  /// One logical finger collection: confidence and tip flags, a three-bit
  /// contact identifier, X and Y, pressure, and the touch width in surface
  /// units. Five contacts need identifiers zero through four.
  private static func contact(_ bytes: inout [UInt8], info: PS2ElantechTouchpadInfo) {
    bytes += [
      0x09, 0x22, 0xa1, 0x02,
      0x15, 0x00, 0x25, 0x01, 0x09, 0x47, 0x09, 0x42,
      0x95, 0x02, 0x75, 0x01, 0x81, 0x02,
      0x95, 0x01, 0x75, 0x03, 0x25, 0x04, 0x09, 0x51, 0x81, 0x02,
      0x75, 0x01, 0x95, 0x03, 0x81, 0x03,
      0x05, 0x01,
    ]
    logicalRange(&bytes, maximum: info.xMaximum)
    bytes += [0x75, 0x10, 0x95, 0x01, 0x09, 0x30, 0x81, 0x02]
    logicalRange(&bytes, maximum: info.yMaximum)
    bytes += [
      0x09, 0x31, 0x81, 0x02,
      0x05, 0x0d, 0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08,
      0x09, 0x30, 0x81, 0x02,
    ]
    logicalRange(&bytes, maximum: 15 * info.width)
    bytes += [
      0x75, 0x10, 0x09, 0x48, 0x81, 0x02,
      0xc0,
    ]
  }

  /// The descriptor of the HID precision touchpad the driver translates to.
  /// Version 4 reports up to five independent contacts.
  static func descriptor(_ info: PS2ElantechTouchpadInfo) -> [UInt8] {
    var bytes: [UInt8] = [0x05, 0x0d, 0x09, 0x05, 0xa1, 0x01, 0x85, 0x01]
    for _ in 0..<5 { contact(&bytes, info: info) }
    bytes += [
      0x05, 0x0d, 0x09, 0x54, 0x15, 0x00, 0x25, 0x05,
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

  static let contactBytes = 8

  static func reportBytes(_ info: PS2ElantechTouchpadInfo) -> Int {
    // Identifier, five contacts, contact count and the one-byte button field.
    1 + 5 * contactBytes + 2
  }
}

private struct PS2ElantechContact: Equatable {
  var active = false
  var id: Int
  var x = 0
  var y = 0
  var pressure = 0
  var width = 0
}

private enum PS2ElantechPacket {
  case unknown
  case trackpoint
  case status
  case head
  case motion
}

/// The stateful decoder of one version-4 touchpad's packet stream. Head
/// packets give a contact an absolute position, motion packets apply scaled
/// signed deltas to one or two existing positions, and status packets lift
/// the contacts whose bits are absent.
struct PS2ElantechDecoder {
  let info: PS2ElantechTouchpadInfo
  private var packet: [UInt8] = []
  private var contacts = (0..<5).map { PS2ElantechContact(id: $0) }
  private var buttonState: UInt8 = 0

  init(info: PS2ElantechTouchpadInfo) {
    self.info = info
    packet.reserveCapacity(6)
  }

  mutating func resynchronize() {
    packet.removeAll(keepingCapacity: true)
  }

  /// A report with every contact and button up, used when the device may
  /// have forgotten what was held over sleep. Nil when nothing was down.
  mutating func releaseAll() -> PS2DecoderEvent? {
    let needed = contacts.contains(where: \.active) || buttonState != 0
    resynchronize()
    for index in contacts.indices { contacts[index].active = false }
    buttonState = 0
    guard needed else { return nil }
    return .report(report())
  }

  private func kind(of bytes: [UInt8]) -> PS2ElantechPacket {
    if info.hasTrackpoint, bytes[3] & 0x0f == 0x06 { return .trackpoint }
    let sound: Bool
    if info.crcEnabled {
      sound = bytes[3] & 0x08 == 0
    } else if info.packetICVersion == 7, info.secondSampleByte == 0x2a {
      sound = bytes[3] & 0x1c == 0x10
    } else {
      sound = bytes[0] & 0x08 == 0 && bytes[3] & 0x1c == 0x10
    }
    guard sound else { return .unknown }
    switch bytes[3] & 0x03 {
    case 0: return .status
    case 1: return .head
    case 2: return .motion
    default: return .unknown
    }
  }

  private func clampedX(_ value: Int) -> Int {
    min(info.xMaximum, max(0, value))
  }

  private func clampedY(_ value: Int) -> Int {
    min(info.yMaximum, max(0, value))
  }

  private mutating func processStatus(_ bytes: [UInt8]) {
    let fingers = bytes[1] & 0x1f
    for index in contacts.indices where fingers & UInt8(1 << index) == 0 {
      contacts[index].active = false
    }
  }

  private mutating func processHead(_ bytes: [UInt8]) -> Bool {
    let id = Int(bytes[3] >> 5) - 1
    guard contacts.indices.contains(id) else { return false }
    let rawX = Int(bytes[1] & 0x0f) << 8 | Int(bytes[2])
    let rawY = Int(bytes[4] & 0x0f) << 8 | Int(bytes[5])
    contacts[id].x = clampedX(rawX)
    contacts[id].y = clampedY(info.yMaximum - rawY)
    contacts[id].pressure = Int(bytes[1] & 0xf0) | (Int(bytes[4] & 0xf0) >> 4)
    contacts[id].width = Int(bytes[0] >> 4) * info.width
    contacts[id].active = true
    return true
  }

  private mutating func processMotion(_ bytes: [UInt8]) -> Bool {
    let id = Int(bytes[0] >> 5) - 1
    guard contacts.indices.contains(id) else { return false }
    let secondary = Int(bytes[3] >> 5) - 1
    let weight = bytes[0] & 0x10 != 0 ? 5 : 1
    contacts[id].x = clampedX(contacts[id].x + Int(Int8(bitPattern: bytes[1])) * weight)
    contacts[id].y = clampedY(contacts[id].y - Int(Int8(bitPattern: bytes[2])) * weight)
    if contacts.indices.contains(secondary) {
      contacts[secondary].x = clampedX(
        contacts[secondary].x + Int(Int8(bitPattern: bytes[4])) * weight)
      contacts[secondary].y = clampedY(
        contacts[secondary].y - Int(Int8(bitPattern: bytes[5])) * weight)
    }
    return true
  }

  private func buttons(for bytes: [UInt8]) -> UInt8 {
    if info.clickpad {
      return bytes[0] & 0x03 != 0 ? 1 : 0
    }
    return bytes[0] & UInt8((1 << info.buttonCount) - 1)
  }

  private func report() -> [UInt8] {
    var bytes: [UInt8] = [1]
    var count = 0
    for contact in contacts {
      if contact.active { count += 1 }
      var flags: UInt8 = contact.active ? 3 : 0
      flags |= UInt8(contact.id & 7) << 2
      bytes += [
        flags,
        UInt8(truncatingIfNeeded: contact.x), UInt8(truncatingIfNeeded: contact.x >> 8),
        UInt8(truncatingIfNeeded: contact.y), UInt8(truncatingIfNeeded: contact.y >> 8),
        UInt8(truncatingIfNeeded: contact.pressure),
        UInt8(truncatingIfNeeded: contact.width), UInt8(truncatingIfNeeded: contact.width >> 8),
      ]
    }
    bytes += [UInt8(truncatingIfNeeded: count), buttonState]
    return bytes
  }

  mutating func accept(_ byte: UInt8) -> PS2DecoderEvent? {
    packet.append(byte)
    if packet.count == 2, packet[0] == 0xaa, packet[1] == 0x00 {
      resynchronize()
      return .announced
    }
    guard packet.count == 6 else { return nil }
    let whole = packet
    packet.removeAll(keepingCapacity: true)

    switch kind(of: whole) {
    case .unknown, .trackpoint:
      // Trackpoint packets are embedded in the same stream. Until the stick
      // is published as its own device they are not touchpad contacts.
      return nil
    case .status:
      processStatus(whole)
    case .head:
      guard processHead(whole) else { return nil }
    case .motion:
      guard processMotion(whole) else { return nil }
    }
    buttonState = buttons(for: whole)
    return .report(report())
  }
}
