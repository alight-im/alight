// Elantech PS/2 touchpads in their native absolute modes: the firmware
// facts needed to bring one up, and its packets turned into
// precision-touchpad HID reports. Hardware versions 1 through 3 report
// complete absolute positions; version 4 reports per-contact positions,
// weighted motion and status.

/// Everything an Elantech touchpad answers about itself. Firmware and
/// sample values are kept packed as the device sends them; ranges and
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
  /// One sensor trace in surface units on version 4. Earlier versions
  /// report width in their own zero-through-fifteen units, where one unit
  /// has no finer surface meaning.
  public let width: Int
  public let xTraces: Int
  public let yTraces: Int
  /// The auxiliary bus bits of the resolution query, preserved for the
  /// node's identity rather than used to choose a different driver here.
  public let bus: Int
  public let clickpad: Bool
  public let hasMiddleButton: Bool
  public let hasTrackpoint: Bool
  /// The hardware generation, one through four, that selects the register
  /// conversation and packet form.
  public let hardwareVersion: Int

  public init(
    firmwareVersion: UInt32, icVersion: UInt32, productID: UInt16,
    capabilities: UInt32, samples: UInt32, crcEnabled: Bool,
    xResolution: Int, yResolution: Int, xMaximum: Int, yMaximum: Int,
    width: Int, xTraces: Int, yTraces: Int, bus: Int, clickpad: Bool,
    hasMiddleButton: Bool, hasTrackpoint: Bool, hardwareVersion: Int = 4
  ) {
    self.firmwareVersion = firmwareVersion
    self.icVersion = icVersion
    self.productID = productID
    self.capabilities = capabilities
    self.samples = samples
    self.crcEnabled = crcEnabled
    self.xResolution = xResolution
    self.yResolution = yResolution
    self.xMaximum = xMaximum
    self.yMaximum = yMaximum
    self.width = width
    self.xTraces = xTraces
    self.yTraces = yTraces
    self.bus = bus
    self.clickpad = clickpad
    self.hasMiddleButton = hasMiddleButton
    self.hasTrackpoint = hasTrackpoint
    self.hardwareVersion = hardwareVersion
  }

  var packetBytes: Int { hardwareVersion == 1 ? 4 : 6 }

  /// The number of positions the packet form can carry. Version 1 carries
  /// one even when it counts several fingers; versions 2 and 3 are
  /// semi-multi-touch and carry two, and version 4 tracks five.
  var contactCount: Int {
    switch hardwareVersion {
    case 1: return 1
    case 2, 3: return 2
    default: return 5
    }
  }

  /// Firmware at and after 2.8 carries pressure and width in versions 2
  /// and 3; earlier version-2 firmware has positions and buttons only.
  var reportsPressure: Bool {
    hardwareVersion > 1 && firmwareVersion >= 0x020800
  }

  /// The oldest version-1 packets carry a two-way rocker in their top
  /// bits when the first capabilities byte says the device has one.
  var hasRocker: Bool {
    hardwareVersion == 1 && firmwareVersion < 0x020000 && capabilities & 0x0004_0000 != 0
  }

  /// These two firmware versions report a jumpy first position when a
  /// one-finger touch starts; the first two one-finger packets are noise.
  var jumpyCursor: Bool {
    firmwareVersion == 0x020022 || firmwareVersion == 0x020600
  }

  var buttonCount: Int {
    if clickpad { return 1 }
    var count = hasMiddleButton ? 3 : 2
    if hasRocker { count += 2 }
    return count
  }

  /// The number of contacts the firmware counts, even when its packet
  /// form does not carry that many independent positions.
  var firmwareContactCount: Int {
    switch hardwareVersion {
    case 1, 3: return 3
    case 2: return 4
    default: return 5
    }
  }

  /// The generation nibble the version-4 packet signatures are selected
  /// by.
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
  /// contact identifier, X and Y, pressure, and touch width. Every form
  /// uses the same wire shape; hardware without pressure or width leaves
  /// those fields at zero.
  private static func contact(_ bytes: inout [UInt8], info: PS2ElantechTouchpadInfo) {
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
      0x05, 0x0d, 0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08,
      0x09, 0x30, 0x81, 0x02,
    ]
    logicalRange(&bytes, maximum: 15 * max(info.width, 1))
    bytes += [
      0x75, 0x10, 0x09, 0x48, 0x81, 0x02,
      0xc0,
    ]
  }

  /// The descriptor of the HID precision touchpad the driver translates
  /// to. The number of finger collections is the number of positions the
  /// hardware's own packet form can carry.
  static func descriptor(_ info: PS2ElantechTouchpadInfo) -> [UInt8] {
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

  static let contactBytes = 8

  static func reportBytes(_ info: PS2ElantechTouchpadInfo) -> Int {
    // Identifier, contacts, contact count and the one-byte button field.
    1 + info.contactCount * contactBytes + 2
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
  case debounce
  case trackpoint
  case status
  case head
  case tail
  case motion
}

/// The stateful decoder of one touchpad's packet stream. Version 4 head
/// packets give a contact an absolute position, motion packets apply
/// scaled signed deltas to one or two existing positions, and status
/// packets lift the contacts whose bits are absent. Earlier versions carry
/// whole positions; version 3 splits a two-finger position pair across a
/// head packet and its tail.
struct PS2ElantechDecoder {
  let info: PS2ElantechTouchpadInfo
  private var packet: [UInt8] = []
  private var contacts = (0..<5).map { PS2ElantechContact(id: $0) }
  private var buttonState: UInt8 = 0
  private var pendingV3: (x: Int, y: Int, pressure: Int, width: Int)?
  private var singleFingerReports = 0
  private var reportedContactCount = 0
  /// Standard PS/2 mouse bytes made from embedded trackpoint packets and
  /// not yet taken by the stick's decoder. One six-byte trackpoint packet
  /// makes one whole three-byte mouse packet.
  private var stickBytes: [UInt8] = []

  init(info: PS2ElantechTouchpadInfo) {
    self.info = info
    packet.reserveCapacity(info.packetBytes)
    stickBytes.reserveCapacity(3)
  }

  mutating func resynchronize() {
    packet.removeAll(keepingCapacity: true)
    stickBytes.removeAll(keepingCapacity: true)
    pendingV3 = nil
  }

  /// The oldest byte made from an embedded trackpoint packet, or nil. The
  /// driver feeds these to the stick's mouse decoder; they are never touch
  /// contacts or touchpad buttons.
  mutating func drainStick() -> UInt8? {
    guard !stickBytes.isEmpty else { return nil }
    return stickBytes.removeFirst()
  }

  /// A report with every contact and button up, used when the device may
  /// have forgotten what was held over sleep. Nil when nothing was down.
  mutating func releaseAll() -> PS2DecoderEvent? {
    let needed = contacts.prefix(info.contactCount).contains(where: \.active) || buttonState != 0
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

  private func invertedY(_ value: Int) -> Int {
    clampedY(info.yMaximum - value)
  }

  // MARK: Version 1

  private static func evenParity(_ byte: UInt8) -> UInt8 {
    byte.nonzeroBitCount & 1 == 0 ? 1 : 0
  }

  private func validV1(_ bytes: [UInt8]) -> Bool {
    let p1: UInt8
    let p2: UInt8
    if info.firmwareVersion < 0x020000 {
      // byte 0: D U p1 p2 1 p3 R L
      p1 = bytes[0] >> 5 & 1
      p2 = bytes[0] >> 4 & 1
    } else {
      // byte 0: n1 n0 p2 p1 1 p3 R L
      p1 = bytes[0] >> 4 & 1
      p2 = bytes[0] >> 5 & 1
    }
    let p3 = bytes[0] >> 2 & 1
    return Self.evenParity(bytes[1]) == p1
      && Self.evenParity(bytes[2]) == p2
      && Self.evenParity(bytes[3]) == p3
  }

  private mutating func processV1(_ bytes: [UInt8]) -> PS2DecoderEvent? {
    let fingers: Int
    if info.firmwareVersion < 0x020000 {
      fingers = Int(bytes[1] >> 7) + Int(bytes[1] >> 4 & 3)
    } else {
      fingers = Int(bytes[0] >> 6)
    }

    if info.jumpyCursor {
      if fingers != 1 {
        singleFingerReports = 0
      } else if singleFingerReports < 2 {
        // The first positions of a one-finger touch are misreported by
        // this firmware and would jump the pointer.
        singleFingerReports += 1
        return nil
      }
    }

    reportedContactCount = fingers
    contacts[0].active = fingers != 0
    contacts[0].x = clampedX(Int(bytes[1] & 0x0c) << 6 | Int(bytes[2]))
    contacts[0].y = invertedY(Int(bytes[1] & 0x03) << 8 | Int(bytes[3]))
    contacts[0].pressure = 0
    contacts[0].width = 0
    buttonState = buttons(for: bytes)
    return .report(report())
  }

  // MARK: Version 2

  private func debounceV2(_ bytes: [UInt8]) -> Bool {
    bytes == [0x84, 0xff, 0xff, 0x02, 0xff, 0xff]
  }

  private func validV2(_ bytes: [UInt8]) -> Bool {
    if info.reportsPressure {
      return bytes[0] & 0x0c == 0x04 && bytes[3] & 0x0f == 0x02
    }
    if bytes[0] & 0xc0 == 0x80 {
      return bytes[0] & 0x0c == 0x0c && bytes[3] & 0x0e == 0x08
    }
    return bytes[0] & 0x3c == 0x3c
      && bytes[1] & 0xf0 == 0
      && bytes[3] & 0x3e == 0x38
      && bytes[4] & 0xf0 == 0
  }

  private mutating func processV2(_ bytes: [UInt8]) -> PS2DecoderEvent {
    var fingers = Int(bytes[0] >> 6)
    if fingers == 3, bytes[3] & 0x80 != 0 { fingers = 4 }

    var first = (x: 0, y: 0)
    var second = (x: 0, y: 0)
    var pressure = 0
    var width = 0
    switch fingers {
    case 1, 3, 4:
      first.x = Int(bytes[1] & 0x0f) << 8 | Int(bytes[2])
      first.y = invertedY(Int(bytes[4] & 0x0f) << 8 | Int(bytes[5]))
      pressure = Int(bytes[1] & 0xf0) | (Int(bytes[4] & 0xf0) >> 4)
      width = Int(bytes[0] & 0x30) >> 2 | Int(bytes[3] & 0x30) >> 4
    case 2:
      // Two-finger positions have quarter resolution in each axis.
      first.x = (Int(bytes[0] & 0x10) << 4 | Int(bytes[1])) << 2
      first.y = invertedY((Int(bytes[0] & 0x20) << 3 | Int(bytes[2])) << 2)
      second.x = (Int(bytes[3] & 0x10) << 4 | Int(bytes[4])) << 2
      second.y = invertedY((Int(bytes[3] & 0x20) << 3 | Int(bytes[5])) << 2)
      // The form carries neither pressure nor width for this case.
      pressure = 127
      width = 7
    default:
      break
    }
    if !info.reportsPressure {
      pressure = 0
      width = 0
    }

    reportedContactCount = fingers
    contacts[0].active = fingers != 0
    contacts[0].x = clampedX(first.x)
    contacts[0].y = clampedY(first.y)
    contacts[0].pressure = pressure
    contacts[0].width = width
    contacts[1].active = fingers == 2
    contacts[1].x = clampedX(second.x)
    contacts[1].y = clampedY(second.y)
    contacts[1].pressure = contacts[1].active ? pressure : 0
    contacts[1].width = contacts[1].active ? width : 0
    buttonState = buttons(for: bytes)
    return .report(report())
  }

  // MARK: Version 3

  private func kindV3(of bytes: [UInt8]) -> PS2ElantechPacket {
    if bytes == [0xc4, 0xff, 0xff, 0x02, 0xff, 0xff] { return .debounce }
    if info.crcEnabled {
      if bytes[3] & 0x09 == 0x08 { return .head }
      if bytes[3] & 0x09 == 0x09 { return .tail }
    } else {
      if bytes[0] & 0x0c == 0x04 && bytes[3] & 0xcf == 0x02 { return .head }
      if bytes[0] & 0x0c == 0x0c && bytes[3] & 0xce == 0x0c { return .tail }
      if bytes[3] & 0x0f == 0x06 { return .trackpoint }
    }
    return .unknown
  }

  private mutating func processV3(
    _ bytes: [UInt8], kind: PS2ElantechPacket
  ) -> PS2DecoderEvent? {
    let fingers = Int(bytes[0] >> 6)
    var first = (x: 0, y: 0)
    var second = (x: 0, y: 0)
    let pressure = Int(bytes[1] & 0xf0) | (Int(bytes[4] & 0xf0) >> 4)
    let width = Int(bytes[0] & 0x30) >> 2 | Int(bytes[3] & 0x30) >> 4
    var firstPressure = pressure
    var firstWidth = width

    switch fingers {
    case 1, 3:
      first.x = Int(bytes[1] & 0x0f) << 8 | Int(bytes[2])
      first.y = invertedY(Int(bytes[4] & 0x0f) << 8 | Int(bytes[5]))
    case 2:
      let x = Int(bytes[1] & 0x0f) << 8 | Int(bytes[2])
      let y = invertedY(Int(bytes[4] & 0x0f) << 8 | Int(bytes[5]))
      if kind == .head {
        // The first contact is not a complete report until its tail
        // arrives with the second. Its pressure and width are in this
        // head packet, not in the tail.
        pendingV3 = (x, y, pressure, width)
        return nil
      }
      guard kind == .tail, let pending = pendingV3 else { return nil }
      pendingV3 = nil
      first = (pending.x, pending.y)
      firstPressure = pending.pressure
      firstWidth = pending.width
      second = (x, y)
    default:
      break
    }

    reportedContactCount = fingers
    contacts[0].active = fingers != 0
    contacts[0].x = clampedX(first.x)
    contacts[0].y = clampedY(first.y)
    contacts[0].pressure = firstPressure
    contacts[0].width = firstWidth
    contacts[1].active = fingers == 2
    contacts[1].x = clampedX(second.x)
    contacts[1].y = clampedY(second.y)
    contacts[1].pressure = contacts[1].active ? pressure : 0
    contacts[1].width = contacts[1].active ? width : 0
    buttonState = buttons(for: bytes)
    return .report(report())
  }

  // MARK: Version 4

  private func kindV4(of bytes: [UInt8]) -> PS2ElantechPacket {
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
    contacts[id].y = invertedY(rawY)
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

  // MARK: Embedded trackpoint

  /// Turns one embedded trackpoint packet into the whole standard PS/2
  /// mouse packet its movement and buttons are presented through. In the
  /// embedded packet byte 0 carries the sign bits and the three buttons,
  /// bytes 1 and 2 carry the inverted sign bits in their top bits, byte 3
  /// carries the form signature, and bytes 4 and 5 carry the low eight
  /// bits of the two's-complement nine-bit X and sensor-direction Y
  /// movements. The sign of Y is opposite the direction the input service
  /// expects, so it is inverted while the movement is decoded; the standard
  /// mouse wire form then inverts it again because PS/2's wire direction is
  /// opposite the HID report's. Firmware occasionally reports a movement
  /// whose low byte contradicts the sign byte or reaches the out-of-range
  /// negative edge of this encoding: those packets are discarded rather
  /// than becoming jumps of 128 units.
  private mutating func enqueueTrackpoint(_ bytes: [UInt8]) {
    let tag = UInt32(bytes[0])
      | UInt32(bytes[1]) << 8
      | UInt32(bytes[2]) << 16
      | UInt32(bytes[3]) << 24
    switch tag & 0xffff_fff8 {
    case 0x0600_0030, 0x1600_8020, 0x2680_0010, 0x3680_8000:
      break
    default:
      return
    }
    guard bytes[4] != 0x80, bytes[5] != 0x80,
      bytes[1] >> 7 != bytes[4] >> 7,
      bytes[2] >> 7 != bytes[5] >> 7
    else { return }

    let x = Int(bytes[4]) - (Int(bytes[1] ^ 0x80) << 1)
    let serviceY = (Int(bytes[2] ^ 0x80) << 1) - Int(bytes[5])
    let wireY = -serviceY
    guard x >= -127, x <= 127, wireY >= -127, wireY <= 127 else { return }
    var first: UInt8 = 0x08 | (bytes[0] & 0x07)
    if x < 0 { first |= 0x10 }
    if wireY < 0 { first |= 0x20 }
    stickBytes.append(contentsOf: [
      first,
      UInt8(bitPattern: Int8(x)),
      UInt8(bitPattern: Int8(wireY)),
    ])
  }

  // MARK: HID reports

  private func buttons(for bytes: [UInt8]) -> UInt8 {
    if info.clickpad {
      return bytes[0] & 0x03 != 0 ? 1 : 0
    }
    var value = bytes[0] & 0x03
    if info.hasMiddleButton, bytes[0] & 0x04 != 0 { value |= 4 }
    if info.hasRocker {
      if bytes[0] & 0x40 != 0 { value |= 4 }
      if bytes[0] & 0x80 != 0 { value |= 8 }
    }
    return value & UInt8((1 << info.buttonCount) - 1)
  }

  private func report() -> [UInt8] {
    var bytes: [UInt8] = [1]
    for contact in contacts.prefix(info.contactCount) {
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
    bytes += [UInt8(truncatingIfNeeded: reportedContactCount), buttonState]
    return bytes
  }

  mutating func accept(_ byte: UInt8) -> PS2DecoderEvent? {
    packet.append(byte)
    if packet.count == 2, packet[0] == 0xaa, packet[1] == 0x00 {
      resynchronize()
      return .announced
    }
    guard packet.count == info.packetBytes else { return nil }
    let whole = packet
    packet.removeAll(keepingCapacity: true)

    switch info.hardwareVersion {
    case 1:
      guard validV1(whole) else { return nil }
      return processV1(whole)
    case 2:
      guard !debounceV2(whole) else { return nil }
      guard validV2(whole) else { return nil }
      return processV2(whole)
    case 3:
      switch kindV3(of: whole) {
      case .unknown:
        return nil
      case .debounce:
        return nil
      case .trackpoint:
        enqueueTrackpoint(whole)
        return nil
      case .head, .tail:
        return processV3(whole, kind: kindV3(of: whole))
      case .status, .motion:
        return nil
      }
    default:
      switch kindV4(of: whole) {
      case .unknown:
        return nil
      case .trackpoint:
        enqueueTrackpoint(whole)
        return nil
      case .status:
        processStatus(whole)
      case .head:
        guard processHead(whole) else { return nil }
      case .motion:
        guard processMotion(whole) else { return nil }
      case .debounce, .tail:
        return nil
      }
      reportedContactCount = contacts.prefix(info.contactCount).count(where: \.active)
      buttonState = buttons(for: whole)
      return .report(report())
    }
  }
}
