// ALPS PS/2 touchpads in protocol versions 1 through 8, in their native
// absolute modes: the model facts needed to bring one up, and the absolute
// packets turned into precision-touchpad HID reports.

/// Which form a model's extra front and back buttons use.
public enum PS2ALPSFrontBackButtons: Equatable, Sendable {
  case none
  /// Back is byte 0 bit 4 and forward byte 2 bit 2.
  case firstForm
  /// Back is byte 3 bit 2 and forward byte 2 bit 2; both together are the
  /// middle button instead.
  case secondForm
}

/// Everything an ALPS touchpad answers about itself. The device and
/// firmware values are the E7 and EC report bytes joined high byte first;
/// distances are in the sensor's units.
public struct PS2ALPSTouchpadInfo: Equatable, Sendable {
  public let protocolVersion: Int
  public let deviceID: UInt32
  public let firmwareVersion: UInt32
  public let byte0: UInt8
  public let mask0: UInt8
  public let hasPassThrough: Bool
  public let hasDualPoint: Bool
  public let hasWheel: Bool
  public let frontBackButtons: PS2ALPSFrontBackButtons
  public let hasFourButtons: Bool
  /// Whether the model can insert a bare PS/2 packet into the middle of
  /// an absolute packet when the stick and the pad are used together.
  public let usesInterleavedPackets: Bool
  public let xMaximum: Int
  public let yMaximum: Int
  /// Whether protocol version 3 is the Rushmore generation, whose register
  /// base, bitmap widths and bitmap bit order differ from Pinnacle's.
  public let usesRushmore: Bool
  /// Whether protocol version 7 is a clickpad. On one, the packet's right
  /// and middle button bits instead count fingers resting in the button
  /// areas.
  public let usesButtonPad: Bool
  /// The number of bits in the semi-multi-touch X and Y bitmaps. They are
  /// meaningful only in protocol versions 3, 4 and 5.
  public let xBitmapBits: Int
  public let yBitmapBits: Int

  public init(
    protocolVersion: Int, deviceID: UInt32, firmwareVersion: UInt32,
    byte0: UInt8, mask0: UInt8, hasPassThrough: Bool = false,
    hasDualPoint: Bool = false, hasWheel: Bool = false,
    frontBackButtons: PS2ALPSFrontBackButtons = .none,
    hasFourButtons: Bool = false, usesInterleavedPackets: Bool = false,
    xMaximum: Int = 1023, yMaximum: Int = 767,
    usesRushmore: Bool = false, xBitmapBits: Int = 15, yBitmapBits: Int = 11,
    usesButtonPad: Bool = false
  ) {
    self.protocolVersion = protocolVersion
    self.deviceID = deviceID
    self.firmwareVersion = firmwareVersion
    self.byte0 = byte0
    self.mask0 = mask0
    self.hasPassThrough = hasPassThrough
    self.hasDualPoint = hasDualPoint
    self.hasWheel = hasWheel
    self.frontBackButtons = frontBackButtons
    self.hasFourButtons = hasFourButtons
    self.usesInterleavedPackets = usesInterleavedPackets
    self.xMaximum = xMaximum
    self.yMaximum = yMaximum
    self.usesRushmore = usesRushmore
    self.usesButtonPad = usesButtonPad
    self.xBitmapBits = xBitmapBits
    self.yBitmapBits = yBitmapBits
  }

  /// A product identity the pass-through PS/2 identity cannot carry: the
  /// model signature's low two bytes.
  var product: UInt16 { UInt16(truncatingIfNeeded: deviceID) }

  var packetBytes: Int { protocolVersion == 4 ? 8 : 6 }

  /// The number of contact slots the translated surface carries. Versions
  /// 3, 4 and 5 are semi-multi-touch: one exact position plus one corner of
  /// the contact bitmap. Version 7 carries only two positions in a packet,
  /// but four tracking slots let a replacement contact start under an
  /// unused identity instead of stealing a continuing one. Version 8 carries
  /// four positions across a two-packet sequence. Earlier and version-6 forms
  /// carry one position.
  var contactCount: Int {
    if protocolVersion == 7 || protocolVersion == 8 { return 4 }
    return protocolVersion == 3 || protocolVersion == 4 || protocolVersion == 5 ? 2 : 1
  }

  /// The number of contacts the firmware counts. Semi-multi-touch bitmaps
  /// can name four contacts even though only two positions are derivable
  /// from them. Version 7's three-to-six-contact count can include two
  /// more resting in a clickpad's button areas. Version 8 can name five
  /// contacts even though only four positions are tracked.
  var firmwareContactCount: Int {
    if protocolVersion == 7 { return 8 }
    if protocolVersion == 8 { return 5 }
    return protocolVersion == 3 || protocolVersion == 4 || protocolVersion == 5 ? 4 : 1
  }

  /// The HID report's generic buttons are left, right and middle, then
  /// forward and back. A four-direction model has left and right followed
  /// by its four direction buttons and no middle.
  var buttonCount: Int {
    if protocolVersion == 7 || protocolVersion == 8 { return usesButtonPad ? 1 : 3 }
    if protocolVersion == 4 || protocolVersion == 6 { return 2 }
    if hasFourButtons { return 6 }
    if frontBackButtons != .none { return 5 }
    return 3
  }
}

enum PS2ALPSFormat {
  private static func append16(_ bytes: inout [UInt8], _ item: UInt8, _ value: Int) {
    bytes += [item, UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
  }

  private static func logicalRange(_ bytes: inout [UInt8], maximum: Int) {
    bytes += [0x15, 0x00]
    append16(&bytes, 0x26, maximum)
  }

  /// One logical finger collection: confidence and tip flags, a contact
  /// identifier, X and Y, and pressure. The wire shape is six bytes for
  /// every contact, whether the hardware carries one position or two.
  private static func contact(_ bytes: inout [UInt8], info: PS2ALPSTouchpadInfo) {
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
      0x05, 0x0d, 0x15, 0x00, 0x25, 0x7f, 0x75, 0x08,
      0x09, 0x30, 0x81, 0x02,
      0xc0,
    ]
  }

  /// The descriptor of the HID precision touchpad the driver translates
  /// to: as many finger collections as the packet form can position, the
  /// firmware contact count, the optional wheel and wired buttons.
  static func descriptor(_ info: PS2ALPSTouchpadInfo) -> [UInt8] {
    var bytes: [UInt8] = [0x05, 0x0d, 0x09, 0x05, 0xa1, 0x01, 0x85, 0x01]
    for _ in 0..<info.contactCount { contact(&bytes, info: info) }
    bytes += [
      0x05, 0x0d, 0x09, 0x54, 0x15, 0x00, 0x25, UInt8(info.firmwareContactCount),
      0x75, 0x08, 0x95, 0x01, 0x81, 0x02,
    ]
    if info.hasWheel {
      // The wheel bits encode one relative detent count per packet, from
      // -7 through 8. It is a generic-desktop wheel inside the same report.
      bytes += [
        0x05, 0x01, 0x09, 0x38, 0x15, 0xf9, 0x25, 0x08,
        0x75, 0x08, 0x95, 0x01, 0x81, 0x06,
      ]
    }
    bytes += [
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

  static func reportBytes(_ info: PS2ALPSTouchpadInfo) -> Int {
    // Identifier, contacts, contact count, the optional wheel and the
    // one-byte button field.
    1 + info.contactCount * contactBytes + 1 + (info.hasWheel ? 1 : 0) + 1
  }
}

private struct PS2ALPSContact: Equatable {
  var active = false
  var confident = false
  var x = 0
  var y = 0
  var pressure = 0
}

/// The fields one version 3 packet carries. A bitmap packet's X and Y
/// profiles survive when the stored position packet that preceded it is
/// decoded: that decode supplies the position, pressure and buttons while
/// the bitmap fields still belong to the packet that triggered the report.
private struct PS2ALPSV3Fields {
  var firstMultiPacket = false
  var isMultiPacket = false
  var fingers = 0
  var xMap = 0
  var yMap = 0
  var x = 0
  var y = 0
  var pressure = 0
  var left = false
  var right = false
  var middle = false
  var trackstickLeft = false
  var trackstickRight = false
  var trackstickMiddle = false
}

private struct PS2ALPSBitmapPoint {
  var start = 0
  var width = 0
}

/// The stateful decoder of one touchpad's absolute packet stream. Bare
/// three-byte PS/2 packets from a pass-through pointing device carry no
/// touch data: their movement is never a touch, while on a DualPoint
/// their button bits merge into the pad's because the hardware means them
/// as the combined state of the stick's and the pad's buttons. Models
/// with interleaved packets can insert such a PS/2 packet into the middle
/// of an absolute one; the decoder holds the ambiguous six bytes until
/// the byte after them says which form the packet took. Trackstick
/// movement packets inside the absolute stream update the shared buttons
/// but are not touches.
struct PS2ALPSDecoder {
  let info: PS2ALPSTouchpadInfo
  private var packet: [UInt8] = []
  private var bare: [UInt8] = []
  private var heldInterleaved = false
  private var contacts: [PS2ALPSContact]
  private var buttonState: UInt8 = 0
  private var version3PadButtons: UInt8 = 0
  private var version3StickButtons: UInt8 = 0
  private var version3StickButtonsInStickPackets = false
  private var version7PadButtons: UInt8 = 0
  private var version7StickButtons: UInt8 = 0
  private var version8PadButtons: UInt8 = 0
  private var version8StickButtons: UInt8 = 0
  private var reportedContactCount = 0
  private var wheelDelta = 0
  private var previousFinger = false
  private var multiPacket: [UInt8]?
  private var secondTouch = -1
  private var version4Part = 0
  private var version4Data = [UInt8](repeating: 0, count: 6)
  private var version4Fingers = 0
  private var version4First: (x: Int, y: Int)?
  private var version4Second: (x: Int, y: Int)?
  private var queued: [PS2DecoderEvent] = []

  init(info: PS2ALPSTouchpadInfo) {
    self.info = info
    contacts = Array(repeating: PS2ALPSContact(), count: info.contactCount)
    packet.reserveCapacity(info.packetBytes)
  }

  mutating func resynchronize() {
    packet.removeAll(keepingCapacity: true)
    bare.removeAll(keepingCapacity: true)
    heldInterleaved = false
    queued.removeAll(keepingCapacity: true)
  }

  /// A report with the contacts and buttons up, used when the device may
  /// have forgotten what was held over sleep. Nil when nothing was down.
  mutating func releaseAll() -> PS2DecoderEvent? {
    let needed = contacts.contains(where: { $0.active || $0.confident }) || buttonState != 0
    resynchronize()
    for index in contacts.indices { contacts[index] = PS2ALPSContact() }
    reportedContactCount = 0
    wheelDelta = 0
    buttonState = 0
    version3PadButtons = 0
    version3StickButtons = 0
    version7PadButtons = 0
    version7StickButtons = 0
    version8PadButtons = 0
    version8StickButtons = 0
    previousFinger = false
    multiPacket = nil
    secondTouch = -1
    version4Part = 0
    version4Fingers = 0
    version4First = nil
    version4Second = nil
    guard needed else { return nil }
    return .report(report())
  }

  /// A second report generated by one packet, used for the hardware's
  /// tap-and-drag break. The driver drains it immediately after the first.
  mutating func drain() -> PS2DecoderEvent? {
    guard !queued.isEmpty else { return nil }
    return queued.removeFirst()
  }

  private func validFirst(_ byte: UInt8) -> Bool {
    byte & info.mask0 == info.byte0
  }

  private func clampedX(_ value: Int) -> Int {
    min(info.xMaximum, max(0, value))
  }

  private func clampedY(_ value: Int) -> Int {
    min(info.yMaximum, max(0, value))
  }

  private func report() -> [UInt8] {
    var bytes: [UInt8] = [1]
    for index in 0..<info.contactCount {
      let contact = contacts[index]
      var flags: UInt8 = contact.active ? 2 : 0
      if contact.confident { flags |= 1 }
      flags |= UInt8(index) << 2
      bytes += [
        flags,
        UInt8(truncatingIfNeeded: contact.x), UInt8(truncatingIfNeeded: contact.x >> 8),
        UInt8(truncatingIfNeeded: contact.y), UInt8(truncatingIfNeeded: contact.y >> 8),
        UInt8(truncatingIfNeeded: contact.pressure),
      ]
    }
    bytes.append(UInt8(truncatingIfNeeded: reportedContactCount))
    if info.hasWheel {
      bytes.append(UInt8(bitPattern: Int8(truncatingIfNeeded: wheelDelta)))
    }
    bytes.append(buttonState)
    return bytes
  }

  private func buttons(for bytes: [UInt8], versionOne: Bool) -> UInt8 {
    var left = false
    var right = false
    var middle = false
    if versionOne {
      left = bytes[2] & 0x10 != 0
      right = bytes[2] & 0x08 != 0
    } else {
      left = bytes[3] & 0x01 != 0
      right = bytes[3] & 0x02 != 0
      middle = bytes[3] & 0x04 != 0
    }

    var forward = false
    var back = false
    switch info.frontBackButtons {
    case .none:
      break
    case .firstForm:
      back = bytes[0] & 0x10 != 0
      forward = bytes[2] & 0x04 != 0
    case .secondForm:
      back = bytes[3] & 0x04 != 0
      forward = bytes[2] & 0x04 != 0
      if forward, back {
        middle = true
        forward = false
        back = false
      }
    }

    var value: UInt8 = (left ? 1 : 0) | (right ? 2 : 0)
    if info.hasFourButtons {
      if bytes[2] & 0x04 != 0 { value |= 4 }
      if bytes[0] & 0x10 != 0 { value |= 8 }
      if bytes[3] & 0x04 != 0 { value |= 16 }
      if bytes[0] & 0x20 != 0 { value |= 32 }
    } else {
      if middle { value |= 4 }
      if info.frontBackButtons != .none {
        if forward { value |= 8 }
        if back { value |= 16 }
      }
    }
    return value
  }

  /// Decodes one version 3 packet. Pinnacle and Rushmore disagree about
  /// where the multi-packet marker and the top bitmap bits live; their
  /// single-touch positions and buttons are the same.
  private func decodeV3(_ bytes: [UInt8]) -> PS2ALPSV3Fields {
    var fields = PS2ALPSV3Fields()
    fields.firstMultiPacket = bytes[4] & 0x40 != 0
    if info.usesRushmore {
      fields.isMultiPacket = bytes[5] & 0x40 != 0
      if fields.isMultiPacket {
        fields.fingers = max(Int(bytes[5] & 0x03), Int((bytes[5] >> 2) & 0x03)) + 1
        fields.xMap = (Int(bytes[5] & 0x10) << 11)
          | (Int(bytes[4] & 0x7e) << 8)
          | (Int(bytes[1] & 0x7f) << 2)
          | (Int(bytes[0] & 0x30) >> 4)
        fields.yMap = (Int(bytes[5] & 0x20) << 6)
          | (Int(bytes[3] & 0x70) << 4)
          | (Int(bytes[2] & 0x7f) << 1)
          | Int(bytes[4] & 0x01)
        return fields
      }
    } else {
      fields.isMultiPacket = bytes[0] & 0x40 != 0
      if fields.isMultiPacket {
        fields.fingers = Int(bytes[5] & 0x03) + 1
        fields.xMap = (Int(bytes[4] & 0x7e) << 8)
          | (Int(bytes[1] & 0x7f) << 2)
          | (Int(bytes[0] & 0x30) >> 4)
        fields.yMap = (Int(bytes[3] & 0x70) << 4)
          | (Int(bytes[2] & 0x7f) << 1)
          | Int(bytes[4] & 0x01)
        return fields
      }
    }

    fields.x = (Int(bytes[1] & 0x7f) << 4)
      | (Int(bytes[4] & 0x30) >> 2)
      | (Int(bytes[0] & 0x30) >> 4)
    fields.y = (Int(bytes[2] & 0x7f) << 4) | Int(bytes[4] & 0x0f)
    fields.pressure = Int(bytes[5] & 0x7f)
    fields.left = bytes[3] & 0x01 != 0
    fields.right = bytes[3] & 0x02 != 0
    fields.middle = bytes[3] & 0x04 != 0
    fields.trackstickLeft = bytes[3] & 0x10 != 0
    fields.trackstickRight = bytes[3] & 0x20 != 0
    fields.trackstickMiddle = bytes[3] & 0x40 != 0
    return fields
  }

  /// Finds the first and last runs of set bits in one axis bitmap. Later
  /// runs overwrite the high point exactly as the hardware consumer's
  /// bounding-box approximation expects; overlapping contacts are split
  /// apart by the caller.
  private func bitmapPoints(_ map: Int) -> (
    low: PS2ALPSBitmapPoint, high: PS2ALPSBitmapPoint, fingers: Int
  ) {
    var low = PS2ALPSBitmapPoint()
    var high = PS2ALPSBitmapPoint()
    var fingers = 0
    var inHigh = false
    var previous = 0
    var index = 0
    var rest = map
    while rest != 0 {
      let bit = rest & 1
      if bit != 0 {
        if previous == 0 {
          if inHigh {
            high.start = index
            high.width = 0
          } else {
            low.start = index
            low.width = 0
          }
          fingers += 1
        }
        if inHigh { high.width += 1 } else { low.width += 1 }
      } else if previous != 0 {
        inHigh = true
      }
      previous = bit
      index += 1
      rest >>= 1
    }
    return (low, high, fingers)
  }

  /// Turns the X and Y contact bitmaps into the second semi-multi-touch
  /// position. The bitmaps cannot track fingers, so the position is the
  /// corner of the contacts' bounding box opposite the exact single-touch
  /// position; once chosen for a two-contact sequence, that corner does not
  /// jump when the exact position crosses the pad's middle.
  private mutating func bitmapSecondContact(_ fields: PS2ALPSV3Fields) -> (x: Int, y: Int, fingers: Int)? {
    guard fields.xMap != 0, fields.yMap != 0, info.xBitmapBits > 1, info.yBitmapBits > 1
    else { return nil }
    var x = bitmapPoints(fields.xMap)
    var y = bitmapPoints(fields.yMap)
    if x.fingers == 1 {
      let overlap = (x.low.width - 1) / 2
      x.low.width -= overlap
      x.high.start = x.low.start + overlap
      x.high.width = max(overlap, 1)
    }
    if y.fingers == 1 {
      let overlap = (y.low.width - 1) / 2
      y.low.width -= overlap
      y.high.start = y.low.start + overlap
      y.high.width = max(overlap, 1)
    }

    func coordinate(_ maximum: Int, _ point: PS2ALPSBitmapPoint, bits: Int) -> Int {
      maximum * (2 * point.start + point.width - 1) / (2 * (bits - 1))
    }
    var corners = [
      (coordinate(info.xMaximum, x.low, bits: info.xBitmapBits),
       coordinate(info.yMaximum, y.low, bits: info.yBitmapBits)),
      (coordinate(info.xMaximum, x.high, bits: info.xBitmapBits),
       coordinate(info.yMaximum, y.low, bits: info.yBitmapBits)),
      (coordinate(info.xMaximum, x.high, bits: info.xBitmapBits),
       coordinate(info.yMaximum, y.high, bits: info.yBitmapBits)),
      (coordinate(info.xMaximum, x.low, bits: info.xBitmapBits),
       coordinate(info.yMaximum, y.high, bits: info.yBitmapBits)),
    ]
    // Version 5's X bitmap runs in the opposite direction from its sensor
    // coordinates. Pinnacle version 3 and version 4 instead reverse Y;
    // Rushmore already runs in sensor order.
    if info.protocolVersion == 5 {
      for index in corners.indices { corners[index].0 = info.xMaximum - corners[index].0 }
    } else if !info.usesRushmore {
      for index in corners.indices { corners[index].1 = info.yMaximum - corners[index].1 }
    }

    if secondTouch == -1 {
      var closest = Int.max
      for index in corners.indices {
        let dx = fields.x - corners[index].0
        let dy = fields.y - corners[index].1
        let distance = dx * dx + dy * dy
        if distance < closest {
          closest = distance
          secondTouch = index
        }
      }
      secondTouch = (secondTouch + 2) % 4
    }
    let point = corners[secondTouch]
    return (clampedX(point.0), clampedY(point.1), max(x.fingers, y.fingers))
  }

  /// Decodes one version 5 packet. Its position packet has eleven-bit
  /// coordinates in a different byte order from version 3, and bit 2 of the
  /// header forces pressure to zero. A bitmap packet is one 35-bit palm
  /// image: the low bits are the Y profile and the following bits the X
  /// profile, with the profile widths read from the device at detection.
  private func decodeV5(_ bytes: [UInt8]) -> PS2ALPSV3Fields {
    var fields = PS2ALPSV3Fields()
    fields.firstMultiPacket = bytes[0] & 0x02 != 0
    fields.isMultiPacket = bytes[0] & 0x20 != 0
    if fields.isMultiPacket {
      fields.fingers = Int((bytes[0] & 0x06) >> 1) | Int((bytes[0] & 0x10) >> 2)
      let palm = Int(bytes[1] & 0x7f)
        | Int(bytes[2] & 0x7f) << 7
        | Int(bytes[4] & 0x7f) << 14
        | Int(bytes[5] & 0x7f) << 21
        | Int(bytes[3] & 0x07) << 28
        | Int(bytes[3] & 0x70) << 27
        | Int(bytes[0] & 0x01) << 34
      fields.yMap = palm & ((1 << info.yBitmapBits) - 1)
      fields.xMap = (palm >> info.yBitmapBits) & ((1 << info.xBitmapBits) - 1)
      return fields
    }

    fields.x = Int(bytes[1] & 0x7f) | Int(bytes[4] & 0x0f) << 7
    fields.y = Int(bytes[2] & 0x7f) | Int(bytes[4] & 0xf0) << 3
    fields.pressure = bytes[0] & 0x04 == 0 ? Int(bytes[5] & 0x7f) : 0
    fields.left = bytes[3] & 0x01 != 0
    fields.right = bytes[3] & 0x02 != 0
    fields.middle = bytes[3] & 0x04 != 0
    return fields
  }

  private func decodeV3V5(_ bytes: [UInt8]) -> PS2ALPSV3Fields {
    info.protocolVersion == 5 ? decodeV5(bytes) : decodeV3(bytes)
  }

  /// A version 3 trackstick packet. Movement belongs to the separate stick
  /// device that this driver does not have yet; its buttons are merged into
  /// the pad's button byte so they are not lost meanwhile.
  private mutating func processV3Trackstick(_ bytes: [UInt8]) -> PS2DecoderEvent? {
    guard info.hasDualPoint, bytes[0] & 0x40 != 0 else { return nil }
    // 127 in all three movement fields is the end-of-stream marker.
    guard bytes[1] != 0x7f || bytes[2] != 0x7f || bytes[4] != 0x7f else { return nil }
    let stick = bytes[3] & 0x07
    if stick != 0 { version3StickButtonsInStickPackets = true }
    guard stick != version3StickButtons else { return nil }
    version3StickButtons = stick
    buttonState = version3PadButtons | version3StickButtons
    wheelDelta = 0
    return .report(report())
  }

  /// Emits the next contact state from a version 3 or 5 position packet
  /// and the bitmap packet that may follow it. A position packet whose
  /// multi-touch bit is set produces no report until its bitmap arrives;
  /// a bitmap that never arrives does not invent positions.
  private mutating func processV3(_ bytes: [UInt8]) -> PS2DecoderEvent? {
    if info.protocolVersion == 3, bytes[5] == 0x3f { return processV3Trackstick(bytes) }

    var fields = decodeV3V5(bytes)
    var encodedFingers = 0
    var second: (x: Int, y: Int)?
    if let stored = multiPacket {
      if fields.isMultiPacket {
        encodedFingers = fields.fingers
        let xMap = fields.xMap
        let yMap = fields.yMap
        fields = decodeV3V5(stored)
        fields.xMap = xMap
        fields.yMap = yMap
        if let estimate = bitmapSecondContact(fields) {
          second = (estimate.x, estimate.y)
        } else {
          encodedFingers = 0
        }
      } else {
        multiPacket = nil
      }
    }

    // A bitmap packet without a stored position packet is noise. It is
    // dropped rather than being mistaken for a palm-wide position packet.
    if fields.isMultiPacket { return nil }
    if multiPacket == nil, fields.firstMultiPacket {
      multiPacket = bytes
      return nil
    }
    multiPacket = nil

    // A stray zero-pressure packet in the middle of a stream has nonzero
    // coordinates; a real release is zero in all three fields.
    if fields.x != 0, fields.y != 0, fields.pressure == 0 { return nil }

    let present = fields.pressure > 0
    var pad: UInt8 = 0
    if fields.left { pad |= 1 }
    if fields.right { pad |= 2 }
    if fields.middle { pad |= 4 }
    var stick: UInt8 = 0
    if fields.trackstickLeft { stick |= 1 }
    if fields.trackstickRight { stick |= 2 }
    if fields.trackstickMiddle { stick |= 4 }
    version3PadButtons = pad
    if !version3StickButtonsInStickPackets { version3StickButtons = stick }
    buttonState = version3PadButtons | version3StickButtons

    let x = clampedX(fields.x)
    let y = clampedY(fields.y)
    let pressure = min(127, fields.pressure)
    if encodedFingers >= 2, let second {
      contacts[0] = PS2ALPSContact(active: true, confident: true, x: x, y: y, pressure: pressure)
      contacts[1] = PS2ALPSContact(
        active: true, confident: true, x: second.x, y: second.y, pressure: pressure)
      reportedContactCount = encodedFingers
    } else {
      let firstX = present ? x : contacts[0].x
      let firstY = present ? y : contacts[0].y
      contacts[0] = PS2ALPSContact(
        active: present, confident: present, x: firstX, y: firstY, pressure: pressure)
      contacts[1].active = false
      contacts[1].confident = false
      contacts[1].pressure = 0
      reportedContactCount = present ? 1 : 0
      secondTouch = -1
    }
    wheelDelta = 0
    return .report(report())
  }

  /// Turns one whole version 4 packet into the next contact state. The
  /// semi-multi-touch bitmap is six bytes spread over three packets: byte 6
  /// bit 6 synchronizes the first fragment, and the position packet whose
  /// fragment completes the bitmap supplies the exact first contact. Until
  /// then the previous bitmap result and its positions stay in force, as
  /// the hardware's reports do.
  private mutating func processV4(_ bytes: [UInt8]) -> PS2DecoderEvent? {
    if bytes[6] & 0x40 != 0 { version4Part = 0 }
    version4Data[2 * version4Part] = bytes[6]
    version4Data[2 * version4Part + 1] = bytes[7]
    version4Part += 1

    if version4Part == 3 {
      version4Part = 0
      var fields = PS2ALPSV3Fields()
      fields.xMap = (Int(version4Data[2] & 0x1f) << 10)
        | (Int(version4Data[3] & 0x60) << 3)
        | (Int(version4Data[0] & 0x3f) << 2)
        | (Int(version4Data[1] & 0x60) >> 5)
      fields.yMap = (Int(version4Data[5] & 0x01) << 10)
        | (Int(version4Data[3] & 0x1f) << 5)
        | Int(version4Data[1] & 0x1f)
      fields.x = (Int(bytes[1] & 0x7f) << 4)
        | (Int(bytes[3] & 0x30) >> 2)
        | (Int(bytes[0] & 0x30) >> 4)
      fields.y = (Int(bytes[2] & 0x7f) << 4) | Int(bytes[3] & 0x0f)
      if let estimate = bitmapSecondContact(fields), estimate.fingers >= 2 {
        version4Fingers = estimate.fingers
        version4First = (clampedX(fields.x), clampedY(fields.y))
        version4Second = (estimate.x, estimate.y)
      } else {
        version4Fingers = 0
        version4First = nil
        version4Second = nil
        secondTouch = -1
      }
    }

    let x = clampedX(
      (Int(bytes[1] & 0x7f) << 4)
        | (Int(bytes[3] & 0x30) >> 2)
        | (Int(bytes[0] & 0x30) >> 4))
    let y = clampedY((Int(bytes[2] & 0x7f) << 4) | Int(bytes[3] & 0x0f))
    let pressure = min(127, Int(bytes[5] & 0x7f))
    let present = pressure > 0

    if version4Fingers >= 2, let first = version4First, let second = version4Second {
      contacts[0] = PS2ALPSContact(
        active: true, confident: true, x: first.x, y: first.y, pressure: pressure)
      contacts[1] = PS2ALPSContact(
        active: true, confident: true, x: second.x, y: second.y, pressure: pressure)
      reportedContactCount = version4Fingers
    } else {
      contacts[0] = PS2ALPSContact(
        active: present, confident: present, x: x, y: y, pressure: pressure)
      contacts[1].active = false
      contacts[1].confident = false
      contacts[1].pressure = 0
      reportedContactCount = present ? 1 : 0
    }

    buttonState = (bytes[4] & 1 != 0 ? 1 : 0) | (bytes[4] & 2 != 0 ? 2 : 0)
    wheelDelta = 0
    return .report(report())
  }

  /// Assigns positions without hardware identities with the balanced
  /// reduced-matrix matching a multitouch input consumer uses. Four tracking
  /// slots exist even though one packet carries fewer positions: when neither
  /// continuing contact is a good owner of a position, it starts in an
  /// unused slot instead of stealing a continuing contact's identity.
  private mutating func assignTrackedContacts(_ positions: [(x: Int, y: Int)], pressure: Int) {
    func distance(_ position: (x: Int, y: Int), slot: Int) -> Int {
      let dx = contacts[slot].x - position.x
      let dy = contacts[slot].y - position.y
      return dx * dx + dy * dy
    }

    /// One reduction pass over a row or column of the squared-distance
    /// matrix. The displacement limit is zero, so the matrix adjustment
    /// subtracts half of the best two entries and negative cells mark the
    /// balanced assignments. Integer division truncates toward zero.
    func adjust(
      _ weights: inout [Int], _ begin: Int, _ step: Int, _ end: Int, equal: Bool
    ) -> Int {
      if begin == end { return 0 }
      var first = weights[begin]
      var point = begin + step
      var second = point == end ? first + 1 : weights[point]
      while point != end {
        if weights[point] < first {
          second = first
          first = weights[point]
        } else if weights[point] < second {
          second = weights[point]
        }
        point += step
      }

      var cut = (first + second + 1) / 2
      if cut == 0 || (cut > 0 && !equal) { return 0 }
      if second < 0 { cut *= 2 }
      point = begin
      while point != end {
        weights[point] -= cut
        point += step
      }
      return (cut < second && second <= 0) || (first >= 0 && first < cut) ? 1 : 0
    }

    var slots = [Int?](repeating: nil, count: positions.count)
    let active = contacts.indices.filter { contacts[$0].active }
    if !positions.isEmpty {
      var weights: [Int] = []
      for slot in active {
        for position in positions { weights.append(distance(position, slot: slot)) }
      }
      let width = positions.count
      let entries = weights.count
      let rows = active.count
      for _ in 0..<entries {
        for positionIndex in 0..<width {
          _ = adjust(
            &weights, positionIndex, width, positionIndex + entries, equal: width <= rows)
        }
        var changed = 0
        var rowStart = 0
        while rowStart < entries {
          changed += adjust(&weights, rowStart, 1, rowStart + width, equal: rows <= width)
          rowStart += width
        }
        if changed == 0 { break }
      }

      for (row, slot) in active.enumerated() {
        for positionIndex in 0..<width where weights[row * width + positionIndex] < 0 {
          slots[positionIndex] = slot
          break
        }
      }
    }
    for slot in contacts.indices where !contacts[slot].active {
      for positionIndex in slots.indices where slots[positionIndex] == nil {
        slots[positionIndex] = slot
        break
      }
    }

    let previous = contacts
    for index in contacts.indices {
      contacts[index].active = false
      contacts[index].confident = false
      contacts[index].pressure = 0
    }
    for (positionIndex, slot) in slots.enumerated() {
      guard let slot, contacts.indices.contains(slot) else { continue }
      let position = positions[positionIndex]
      contacts[slot] = PS2ALPSContact(
        active: true, confident: true,
        x: clampedX(position.x), y: clampedY(position.y), pressure: pressure)
    }
    for index in contacts.indices where !contacts[index].active {
      contacts[index].x = previous[index].x
      contacts[index].y = previous[index].y
    }
  }

  /// Turns one whole version 7 packet into the next contact state. The
  /// form carries no pressure and no contact identities: positions are
  /// tracked by proximity across packets. NEW packets only mark a
  /// discontinuity and carry inaccurate count and second-contact data, so
  /// they are ignored; unknown packets are noise. Trackstick movement is
  /// not served as a touch, while its buttons are merged until the stick
  /// is published as a device of its own.
  private mutating func processV7(_ bytes: [UInt8]) -> PS2DecoderEvent? {
    if bytes[0] == 0x48, bytes[4] & 0x47 == 0x06 {
      guard info.hasDualPoint else { return nil }
      let stick = bytes[1] & 0x07
      guard stick != version7StickButtons else { return nil }
      version7StickButtons = stick
      buttonState = version7PadButtons | version7StickButtons
      wheelDelta = 0
      return .report(report())
    }

    let two = bytes[4] & 0x40 != 0
    let multi = bytes[4] & 0x01 != 0
    if !two, !multi {
      if bytes[0] & 0x10 != 0, bytes[4] & 0x43 == 0 { return nil }
      guard bytes[1] == 0, bytes[4] == 0 else { return nil }
    }

    var positions: [(x: Int, y: Int)] = []
    var fingers = 0
    if two || multi {
      var x0 = Int(bytes[2] & 0x80) << 4
        | Int(bytes[2] & 0x3f) << 5
        | Int(bytes[3] & 0x30) >> 1
        | Int(bytes[3] & 0x07)
      var y0 = Int(bytes[1]) << 3 | Int(bytes[0] & 0x07)
      var x1 = Int(bytes[3] & 0x80) << 4
        | Int(bytes[4] & 0x80) << 3
        | Int(bytes[4] & 0x3f) << 4
      var y1 = Int(bytes[5] & 0x80) << 3
        | Int(bytes[5] & 0x3f) << 4

      if two {
        x1 &= ~0x000f
        y1 |= 0x000f
        // A maximum-value second position is the firmware's false-positive
        // marker, not a contact at the pad's corner.
        if x1 == 0xff0, y1 == 0x7ff { x1 = 0 }
      } else {
        x1 &= ~0x003f
        y1 &= ~0x0020
        y1 |= Int(bytes[4] & 0x02) << 4
        y1 |= 0x001f
      }
      x0 = clampedX(x0)
      y0 = clampedY(0x7ff - y0)
      x1 = clampedX(x1)
      y1 = clampedY(0x7ff - y1)
      if x0 != 0 || y0 != 0 { positions.append((x0, y0)) }
      if x1 != 0 || y1 != 0 { positions.append((x1, y1)) }

      if two {
        fingers = positions.count
      } else {
        fingers = 3 + Int(bytes[5] & 0x03)
      }
    }

    var pad: UInt8 = bytes[0] & 0x80 != 0 ? 1 : 0
    if info.usesButtonPad {
      if bytes[0] & 0x20 != 0 { fingers += 1 }
      if bytes[0] & 0x10 != 0 { fingers += 1 }
    } else {
      if bytes[0] & 0x20 != 0 { pad |= 2 }
      if bytes[0] & 0x10 != 0 { pad |= 4 }
    }
    version7PadButtons = pad
    buttonState = version7PadButtons | version7StickButtons

    assignTrackedContacts(positions, pressure: 0)
    reportedContactCount = fingers
    wheelDelta = 0
    return .report(report())
  }

  /// Which packet form version 8's byte 3 names.
  private enum PS2ALPSV8PacketKind {
    case idle, one, two, multi, stick
  }

  /// The fields one version 8 packet carries. Positions have no hardware
  /// identities and the pressure of a multi-contact packet is one fact for
  /// the whole packet rather than one per contact.
  private struct PS2ALPSV8Fields {
    var kind = PS2ALPSV8PacketKind.idle
    var positions: [(x: Int, y: Int)] = Array(repeating: (x: 0, y: 0), count: 4)
    var pressure = 0
    var fingers = 0
    var firstMultiPacket = false
    var isMultiPacket = false
    var left = false
    var right = false
    var middle = false
    var stickLeft = false
    var stickRight = false
    var stickMiddle = false
  }

  private func v8Kind(_ bytes: [UInt8]) -> PS2ALPSV8PacketKind {
    switch bytes[3] & 0x30 {
    case 0x00:
      let idle = bytes[0] == 0x18 && bytes[1] == 0x10 && bytes[2] == 0
        && bytes[3] & 0x88 == 0x08 && bytes[4] == 0x10 && bytes[5] == 0
      return idle ? .idle : .one
    case 0x10: return .two
    case 0x20: return .stick
    default: return .multi
    }
  }

  private var v8Plus: Bool { info.deviceID == 0x730328 }

  private func v8StandardX(_ bytes: [UInt8], contact index: Int, plus: Bool) -> Int {
    let base = index * 3
    if plus {
      return (Int(bytes[base]) << 4 & 0x0070) | (Int(bytes[base + 1]) << 4 & 0x0f80)
    }
    return (Int(bytes[base]) << 5 & 0x00e0) | (Int(bytes[base + 1]) << 5 & 0x1f00)
  }

  private func v8ButtonlessX(_ bytes: [UInt8], contact index: Int, plus: Bool) -> Int {
    let base = index * 3
    if plus {
      return v8StandardX(bytes, contact: index, plus: true) | (Int(bytes[base]) >> 4 & 0x0008)
    }
    return v8StandardX(bytes, contact: index, plus: false) | (Int(bytes[base]) >> 3 & 0x0010)
  }

  private func v8StandardY(_ bytes: [UInt8], contact index: Int) -> Int {
    let base = index * 3
    return (Int(bytes[base + 1]) << 3 & 0x0010)
      | (Int(bytes[base + 2]) << 5 & 0x01e0)
      | (Int(bytes[base + 2]) << 4 & 0x0e00)
  }

  private func v8ButtonlessY(_ bytes: [UInt8], contact index: Int) -> Int {
    v8StandardY(bytes, contact: index) | (Int(bytes[index * 3]) >> 3 & 0x0008)
  }

  /// Decodes one version 8 packet exactly by the bit fields of its form.
  /// The third and fourth contacts of a MULTI packet are left in place when
  /// the stored first packet is decoded over these fields, which is how one
  /// two-packet sequence becomes positions zero through three.
  private func decodeV8(_ bytes: [UInt8]) -> PS2ALPSV8Fields {
    var fields = PS2ALPSV8Fields()
    fields.kind = v8Kind(bytes)
    let plus = v8Plus

    switch fields.kind {
    case .one:
      let x = Int(bytes[0] & 0x07)
        | (Int(bytes[1]) << 3 & 0x0078)
        | (Int(bytes[1]) << 2 & 0x0380)
        | (Int(bytes[2]) << 5 & 0x1c00)
      let y = Int(bytes[2] & 0x0f)
        | (Int(bytes[3]) >> 2 & 0x0030)
        | (Int(bytes[4]) << 6 & 0x03c0)
        | (Int(bytes[4]) << 5 & 0x0c00)
      let rawPressure = Int(bytes[5] & 0x0f)
        | (Int(bytes[5]) >> 1 & 0x70)
        | Int(bytes[4] & 0x80)
      fields.positions[0] = (x, y)
      fields.pressure = (rawPressure * 2) & 0x7f
      // A held click makes the firmware report zero in all three position
      // fields; it is no contact rather than a jump to the origin.
      fields.fingers = fields.pressure > 0 ? 1 : 0

    case .two:
      if info.usesButtonPad {
        fields.positions[0] = (
          v8ButtonlessX(bytes, contact: 0, plus: plus),
          v8ButtonlessY(bytes, contact: 0))
        fields.positions[1] = (
          v8ButtonlessX(bytes, contact: 1, plus: plus),
          v8ButtonlessY(bytes, contact: 1))
      } else {
        fields.positions[0] = (
          v8StandardX(bytes, contact: 0, plus: plus),
          v8StandardY(bytes, contact: 0))
        fields.positions[1] = (
          v8StandardX(bytes, contact: 1, plus: plus),
          v8StandardY(bytes, contact: 1))
      }
      let pressureBits = Int(bytes[1] & 0x01) | (Int(bytes[1]) >> 1 & 0x02)
      fields.pressure = pressureBits != 0 ? 0x30 : 0
      if bytes[2] & 0x10 != 0 {
        fields.firstMultiPacket = true
      } else {
        fields.fingers = 2
      }

    case .multi:
      let noDataX: Int
      let noDataY: Int
      if info.usesButtonPad {
        fields.positions[2] = (
          v8ButtonlessX(bytes, contact: 0, plus: plus),
          v8ButtonlessY(bytes, contact: 0))
        fields.positions[3] = (
          v8ButtonlessX(bytes, contact: 1, plus: plus),
          v8ButtonlessY(bytes, contact: 1))
        noDataX = plus ? 4088 : 8176
        noDataY = 4088
      } else {
        fields.positions[2] = (
          v8StandardX(bytes, contact: 0, plus: plus),
          v8StandardY(bytes, contact: 0))
        fields.positions[3] = (
          v8StandardX(bytes, contact: 1, plus: plus),
          v8StandardY(bytes, contact: 1))
        noDataX = plus ? 4080 : 8160
        noDataY = 4080
      }
      fields.isMultiPacket = true
      if bytes[2] & 0x10 != 0 {
        fields.fingers = 5
      } else if fields.positions[3].x == noDataX, fields.positions[3].y == noDataY {
        fields.positions[3] = (0, 0)
        fields.fingers = 3
      } else {
        fields.fingers = 4
      }

    case .stick, .idle:
      break
    }

    let buttons = Int(bytes[0] >> 5) & 0x07
    if fields.kind == .stick {
      fields.stickLeft = buttons & 1 != 0
      fields.stickRight = buttons & 2 != 0
      fields.stickMiddle = buttons & 4 != 0
    } else {
      fields.left = buttons & 1 != 0
      if !info.usesButtonPad {
        fields.right = buttons & 2 != 0
        fields.middle = buttons & 4 != 0
      }
    }
    return fields
  }

  /// Turns one whole version 8 packet into the next contact state. TWO and
  /// MULTI are one sequence: the first packet's two positions are held until
  /// the second arrives, and a MULTI without its first packet is noise. A
  /// trackstick packet still moves no touch contact while the stick is not a
  /// device of its own; its buttons merge as on the earlier DualPoints.
  private mutating func processV8(_ bytes: [UInt8]) -> PS2DecoderEvent? {
    var fields = decodeV8(bytes)
    if let stored = multiPacket {
      if fields.isMultiPacket {
        let fingers = fields.fingers
        let third = fields.positions[2]
        let fourth = fields.positions[3]
        fields = decodeV8(stored)
        fields.positions[2] = third
        fields.positions[3] = fourth
        fields.fingers = fingers
      } else {
        multiPacket = nil
      }
    }
    if fields.isMultiPacket { return nil }
    if multiPacket == nil, fields.firstMultiPacket {
      multiPacket = bytes
      return nil
    }
    multiPacket = nil

    if fields.kind == .stick {
      guard info.hasDualPoint else { return nil }
      var stick: UInt8 = 0
      if fields.stickLeft { stick |= 1 }
      if fields.stickRight { stick |= 2 }
      if fields.stickMiddle { stick |= 4 }
      guard stick != version8StickButtons else { return nil }
      version8StickButtons = stick
      buttonState = version8PadButtons | version8StickButtons
      wheelDelta = 0
      return .report(report())
    }

    var pad: UInt8 = fields.left ? 1 : 0
    if fields.right { pad |= 2 }
    if fields.middle { pad |= 4 }
    version8PadButtons = pad
    buttonState = version8PadButtons | version8StickButtons

    let tracked = min(4, fields.fingers)
    let positions: [(x: Int, y: Int)] = Array(fields.positions.prefix(tracked))
    assignTrackedContacts(positions, pressure: fields.pressure)
    reportedContactCount = fields.fingers
    wheelDelta = 0
    return .report(report())
  }

  /// Turns one whole version 6 absolute packet into the next contact
  /// state. Its X and Y fields are not in the version 2 bytes, it has no
  /// middle button, and a pressure byte of 127 names a trackstick packet.
  /// Trackstick movement is not served as a touch; the packet's button bits
  /// still reach the pad because no separate stick device exists yet.
  private mutating func processV6(_ bytes: [UInt8]) -> PS2DecoderEvent? {
    let nowButtons = bytes[3] & 0x03
    if info.hasDualPoint, bytes[5] == 0x7f {
      // 127 in all three movement fields is the end-of-stream marker.
      guard bytes[1] != 0x7f || bytes[2] != 0x7f || bytes[4] != 0x7f,
        nowButtons != buttonState
      else { return nil }
      buttonState = nowButtons
      wheelDelta = 0
      return .report(report())
    }

    let x = clampedX(Int(bytes[1]) | Int(bytes[3] & 0x78) << 4)
    let y = clampedY(Int(bytes[2]) | Int(bytes[4] & 0x78) << 4)
    let z = min(127, Int(bytes[5]))

    var touching = contacts[0].active
    if z > 30 { touching = true }
    if z < 25 { touching = false }
    let present = z > 0

    // As in versions 1 and 2, a release packet's coordinates are noise and
    // the last position stays put.
    contacts[0] = PS2ALPSContact(
      active: touching, confident: present,
      x: present ? x : contacts[0].x, y: present ? y : contacts[0].y, pressure: z)
    reportedContactCount = present ? 1 : 0
    wheelDelta = 0
    buttonState = nowButtons
    return .report(report())
  }

  /// Turns one whole absolute packet into the next contact state. A
  /// DualPoint stick packet has pressure 127: its movement is not served as
  /// a touch, while its shared button bits still reach the touchpad.
  private mutating func process(_ bytes: [UInt8]) -> PS2DecoderEvent? {
    if info.protocolVersion == 3 || info.protocolVersion == 5 { return processV3(bytes) }
    if info.protocolVersion == 4 { return processV4(bytes) }
    if info.protocolVersion == 6 { return processV6(bytes) }
    if info.protocolVersion == 7 { return processV7(bytes) }
    if info.protocolVersion == 8 { return processV8(bytes) }
    let versionOne = info.protocolVersion == 1
    var x: Int
    var y: Int
    var z: Int
    if versionOne {
      x = Int(bytes[1]) | Int(bytes[0] & 0x07) << 7
      y = Int(bytes[4]) | Int(bytes[3] & 0x07) << 7
      z = Int(bytes[5])
    } else {
      x = Int(bytes[1]) | Int(bytes[2] & 0x78) << 4
      y = Int(bytes[4]) | Int(bytes[3] & 0x70) << 3
      z = Int(bytes[5])
    }

    let nowButtons = buttons(for: bytes, versionOne: versionOne)
    if info.hasDualPoint, z == 127 {
      guard nowButtons != buttonState else { return nil }
      buttonState = nowButtons
      wheelDelta = 0
      return .report(report())
    }

    let gesture = bytes[2] & 0x01 != 0
    let finger = bytes[2] & 0x02 != 0
    if gesture, !finger { z = 40 }

    x = clampedX(x)
    y = clampedY(y)
    z = min(127, max(0, z))

    // The hardware reports a tap becoming a drag as (!finger && gesture)
    // followed by (finger && gesture) without a pressure-zero packet. Insert
    // that break as one lifted report and queue the touching report that
    // belongs to this same packet after it.
    let insertingTapBreak = gesture && finger && !previousFinger
    previousFinger = finger

    // The pressure hysteresis is the touch switch. Pressure above zero is
    // the finger-present fact, carried as confidence; that keeps a light
    // first touch present without making it a tip before the hardware's
    // touch threshold is crossed.
    var touching = contacts[0].active
    if z > 30 { touching = true }
    if z < 25 { touching = false }
    let present = z > 0

    if insertingTapBreak {
      // This one zero-pressure frame does carry the packet's position: the
      // hardware transition means a lift and immediate press at this point.
      contacts[0] = PS2ALPSContact(active: false, confident: false, x: x, y: y, pressure: 0)
      reportedContactCount = 0
      wheelDelta = 0
      buttonState = nowButtons
      let first = report()
      contacts[0] = PS2ALPSContact(
        active: touching, confident: present, x: x, y: y, pressure: z)
      reportedContactCount = present ? 1 : 0
      wheelDelta = wheel(for: bytes)
      queued.append(.report(report()))
      return .report(first)
    }

    // A release packet does not replace the last position. Only the manual
    // tap-and-drag break above is an exception because the hardware means
    // that zero-pressure frame as part of a drag transition.
    if !present {
      x = contacts[0].x
      y = contacts[0].y
    }
    contacts[0] = PS2ALPSContact(
      active: touching, confident: present, x: x, y: y, pressure: z)
    reportedContactCount = present ? 1 : 0
    wheelDelta = wheel(for: bytes)
    buttonState = nowButtons
    return .report(report())
  }

  private func wheel(for bytes: [UInt8]) -> Int {
    guard info.hasWheel else { return 0 }
    return ((Int(bytes[2]) << 1) & 0x08) - (Int(bytes[0]) >> 4 & 0x07)
  }

  /// Turns one bare three-byte PS/2 packet into the report its buttons
  /// make, or drops it whole. Movement is never served as a touch. On a
  /// DualPoint of versions 1, 2 and 6 the button bits are the combined
  /// state of the stick's and the pad's buttons, so they replace the
  /// shared buttons' low bits; a pass-through device of a non-DualPoint
  /// model is not translated at all, so nothing of its packet is served.
  private mutating func processBare(_ bytes: [UInt8]) -> PS2DecoderEvent? {
    guard info.hasDualPoint,
      info.protocolVersion == 1 || info.protocolVersion == 2 || info.protocolVersion == 6
    else { return nil }
    var low = bytes[0] & 0x07
    // Version 6 has no middle button: its bit is noise here.
    if info.protocolVersion == 6 { low &= 0x03 }
    let merged = (buttonState & ~0x07) | low
    guard merged != buttonState else { return nil }
    buttonState = merged
    wheelDelta = 0
    return .report(report())
  }

  mutating func accept(_ byte: UInt8) -> PS2DecoderEvent? {
    if !bare.isEmpty {
      bare.append(byte)
      guard bare.count == 3 else { return nil }
      let whole = bare
      bare.removeAll(keepingCapacity: true)
      return processBare(whole)
    }

    // An interleaved-form candidate's six bytes are decided by the byte
    // after them: one with the top bit set is the next packet's first and
    // proves the six a complete absolute packet; a clear one is the
    // touchpad's true byte 3 and proves bytes 3 through 5 were the
    // stick's PS/2 packet, whose buttons the interleaved form leaves to
    // the touchpad half. A complete packet followed by the stick's bare
    // three bytes cannot be told apart from the interleaved form; the
    // interleaved reading is the hardware's common case, and being wrong
    // costs one jumped packet rather than the stream's framing. A stream
    // that ends exactly at the ambiguous six bytes holds them until the
    // next byte arrives: rare outside a benchmark and self-correcting,
    // since the touchpads that interleave keep reporting while anything
    // is held or moving.
    if heldInterleaved {
      heldInterleaved = false
      if byte & 0x80 != 0 {
        if validFirst(byte) {
          let whole = packet
          packet = [byte]
          return process(whole)
        }
        packet.removeAll(keepingCapacity: true)
        return nil
      }
      // Bit 3 of the true byte 3, fixed one on the wire, is cleared so
      // the reconstructed packet cannot pass the interleaving test again
      // when it completes with every button down. The bit carries no
      // data: the buttons are bits 0 through 2.
      packet = [packet[0], packet[1], packet[2], byte & 0xf7]
      return nil
    }

    packet.append(byte)
    if packet.count == 2, packet[0] == 0xaa, packet[1] == 0x00 {
      resynchronize()
      return .announced
    }

    if packet.count == 1 {
      // A bare PS/2 packet is identifiable only at its first byte. It is
      // three bytes long and carries no absolute touch data here.
      if info.protocolVersion != 8, byte & 0xc8 == 0x08 {
        packet.removeAll(keepingCapacity: true)
        bare = [byte]
        return nil
      }
      guard validFirst(byte) else {
        packet.removeAll(keepingCapacity: true)
        return nil
      }
      return nil
    }

    // Bytes after the first of a version 5-or-earlier absolute packet
    // have their top bit clear. A set bit is the start of another packet,
    // not a valid continuation. Versions 6 and 7 do not have that framing
    // rule. Once byte 3 of an interleaving model's packet can be the
    // stick packet's first, the rule is suspended for the rest of the
    // packet: the bytes of an inserted PS/2 packet are motion, whose top
    // bits are the movement's own.
    let possiblyInterleaved = info.usesInterleavedPackets && packet.count >= 4
      && packet[3] & 0x0f == 0x0f
    if info.protocolVersion < 5, byte & 0x80 != 0, !possiblyInterleaved {
      packet.removeAll(keepingCapacity: true)
      if info.protocolVersion != 8, byte & 0xc8 == 0x08 {
        bare = [byte]
      } else if validFirst(byte) {
        packet.append(byte)
      }
      return nil
    }

    // Version 7 frames have fixed one and zero bits in their middle and
    // last bytes. A byte violating them is not a continuation; dropping
    // the partial packet keeps a damaged stream from becoming positions.
    if info.protocolVersion == 7 {
      let invalid = (packet.count == 3 && packet[2] & 0x40 == 0)
        || (packet.count == 4 && packet[3] & 0x48 != 0x48)
        || (packet.count == 6 && packet[5] & 0x40 != 0)
      if invalid {
        packet.removeAll(keepingCapacity: true)
        return nil
      }
    }

    // Version 8 frames have a fixed one in byte 3 bit 3 and a fixed zero
    // in byte 5 bit 4. Their first byte deliberately overlaps an ordinary
    // PS/2 packet's, so the bare-packet rule is not applied to them.
    if info.protocolVersion == 8 {
      let invalid = (packet.count == 4 && packet[3] & 0x08 == 0)
        || (packet.count == 6 && packet[5] & 0x10 != 0)
      if invalid {
        packet.removeAll(keepingCapacity: true)
        return nil
      }
    }

    guard packet.count == info.packetBytes else { return nil }
    // Byte 3 of the interleaved form is the inserted PS/2 packet's first,
    // whose low nibble is always set; a plain absolute packet's byte 3
    // matches it only with every button down. Either way the packet
    // cannot be processed until the byte after it decides which form it
    // took.
    if info.usesInterleavedPackets, packet[3] & 0x0f == 0x0f {
      heldInterleaved = true
      return nil
    }
    let whole = packet
    packet.removeAll(keepingCapacity: true)
    return process(whole)
  }
}
