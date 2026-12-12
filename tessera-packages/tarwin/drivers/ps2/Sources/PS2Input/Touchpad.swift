// Synaptics PS/2 touchpads in their native absolute mode: the queries and
// mode bytes that bring one up, and the six-byte absolute packets turned
// into precision-touchpad HID reports.

/// Everything the touchpad answers about itself. The values are the three
/// bytes of each query joined high byte first, except the resolutions and
/// coordinates, which are decoded to their integer units.
public struct PS2SynapticsTouchpadInfo: Equatable, Sendable {
  public let identity: UInt32
  public let model: UInt32
  public let firmware: UInt32
  public let board: UInt32
  public let capabilities: UInt32
  public let extendedCapabilities: UInt32
  public let capabilities0c: UInt32
  public let capabilities10: UInt32
  /// Horizontal and vertical resolution in touchpad units a millimetre;
  /// zero when the firmware does not say.
  public let xResolution: Int
  public let yResolution: Int
  /// The usable coordinate range the firmware reports, or zero when it does
  /// not. The decoder uses the guide's nominal range in that case.
  public let xMinimum: Int
  public let xMaximum: Int
  public let yMinimum: Int
  public let yMaximum: Int

  var majorVersion: Int { Int(identity & 0x0f) }
  var minorVersion: Int { Int(identity >> 16 & 0xff) }
  var fullVersion: Int { majorVersion << 8 | minorVersion }
  var hasExtendedCapabilities: Bool { capabilities & 1 << 23 != 0 }
  var extendedQueryCount: Int { Int(capabilities >> 20 & 7) }
  var hasMiddleButton: Bool { capabilities & 1 << 18 != 0 }
  var hasPassThrough: Bool { capabilities & 1 << 7 != 0 }
  var hasFourButtons: Bool { capabilities & 1 << 3 != 0 }
  var hasMultifinger: Bool { capabilities & 1 << 1 != 0 }
  var hasPalmDetect: Bool { capabilities & 1 != 0 }
  var extendedButtonCount: Int { Int(extendedCapabilities >> 12 & 0x0f) }
  var extendedButtonsAreStick: Bool { capabilities10 & 1 << 16 != 0 }
  var clickpad: Bool { capabilities0c & 1 << 20 != 0 }
  var advancedGesture: Bool { capabilities0c & 1 << 19 != 0 }
  var imageSensor: Bool { capabilities0c & 1 << 11 != 0 }
  var reportsMaximums: Bool { capabilities0c & 1 << 17 != 0 }
  var reportsMinimums: Bool { capabilities0c & 1 << 13 != 0 }
  var newAbsolutePackets: Bool { model & 1 << 7 != 0 }
  var hasAdvancedGestureMode: Bool { advancedGesture || imageSensor }
  var countsFingers: Bool { hasMultifinger || hasAdvancedGestureMode }
  var reportsSecondContact: Bool { hasAdvancedGestureMode }

  /// The model number the pass-through PS/2 identity cannot carry, packed as
  /// the driver exposes it: sensor and geometry bytes of the model query.
  var product: UInt16 {
    UInt16(truncatingIfNeeded: (model & 0x00ff_0000) >> 8 | (model & 0xff))
  }

  var usableXMinimum: Int { xMinimum == 0 ? 1472 : xMinimum }
  var usableXMaximum: Int { xMaximum == 0 ? 5472 : xMaximum }
  var usableYMinimum: Int { yMinimum == 0 ? 1408 : yMinimum }
  var usableYMaximum: Int { yMaximum == 0 ? 4448 : yMaximum }

  /// The number of one-bit button usages the HID translation declares. Up
  /// to eight fit in the report's one byte; a clickpad has only its primary
  /// click, however many wired buttons the packet format can carry.
  var buttonCount: Int {
    if clickpad { return 1 }
    var count = 2
    if hasMiddleButton { count += 1 }
    if hasFourButtons { count += 2 }
    if !extendedButtonsAreStick { count += min(extendedButtonCount, 8 - count) }
    return min(8, max(1, count))
  }
}

enum PS2TouchpadFormat {
  private static func append16(_ bytes: inout [UInt8], _ item: UInt8, _ value: Int) {
    bytes += [item, UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
  }

  private static func logicalRange(_ bytes: inout [UInt8], minimum: Int, maximum: Int) {
    append16(&bytes, 0x16, minimum)
    append16(&bytes, 0x26, maximum)
  }

  /// One logical finger collection, seven byte-aligned bytes in the report:
  /// flags and identifier, X and Y, pressure and width.
  private static func contact(_ bytes: inout [UInt8], info: PS2SynapticsTouchpadInfo) {
    bytes += [
      0x09, 0x22, 0xa1, 0x02,
      0x15, 0x00, 0x25, 0x01, 0x09, 0x47, 0x09, 0x42,
      0x95, 0x02, 0x75, 0x01, 0x81, 0x02,
      0x95, 0x01, 0x75, 0x02, 0x25, 0x03, 0x09, 0x51, 0x81, 0x02,
      0x75, 0x01, 0x95, 0x04, 0x81, 0x03,
      0x05, 0x01,
    ]
    logicalRange(&bytes, minimum: info.usableXMinimum, maximum: info.usableXMaximum)
    bytes += [0x75, 0x10, 0x95, 0x01, 0x09, 0x30, 0x81, 0x02]
    logicalRange(&bytes, minimum: info.usableYMinimum, maximum: info.usableYMaximum)
    bytes += [
      0x09, 0x31, 0x81, 0x02,
      0x05, 0x0d, 0x15, 0x00, 0x26, 0xff, 0x00, 0x75, 0x08,
      0x09, 0x30, 0x81, 0x02,
      0x25, 0x0f, 0x09, 0x48, 0x81, 0x02,
      0xc0,
    ]
  }

  /// The descriptor of the HID precision touchpad the driver translates to.
  /// It is native already: there is no fallback mouse collection and no
  /// Input Mode feature for the bus-independent driver to select.
  static func descriptor(_ info: PS2SynapticsTouchpadInfo) -> [UInt8] {
    var bytes: [UInt8] = [0x05, 0x0d, 0x09, 0x05, 0xa1, 0x01, 0x85, 0x01]
    contact(&bytes, info: info)
    if info.reportsSecondContact { contact(&bytes, info: info) }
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

  static func reportBytes(_ info: PS2SynapticsTouchpadInfo) -> Int {
    // Identifier, contacts, contact count and the one-byte button field.
    1 + (info.reportsSecondContact ? 14 : 7) + 2
  }
}

private struct PS2TouchpadHardwareState {
  var x = 0, y = 0, z = 0, w = 0
  var left = false, right = false, middle = false
  var up = false, down = false
  var extendedButtons: UInt8 = 0
  var scroll: Int8 = 0
}

private struct PS2TouchpadContact: Equatable {
  var active = false
  var tip = false
  var id = 0
  var x = 0
  var y = 0
  var pressure = 0
  var width = 0
}

/// The stateful decoder of one touchpad's absolute packet stream.
struct PS2SynapticsDecoder {
  let info: PS2SynapticsTouchpadInfo
  /// Whether the pass-through stick behind the pad speaks the four-byte
  /// packet form: its packets then carry their fourth byte at position 2 of
  /// the wrapping absolute packet.
  let fourByteClient: Bool
  private var packet: [UInt8] = []
  /// Nil while the first new-style packet decides whether its validation
  /// bits are strict; old-style packets have a fixed form.
  private var strictNewPackets: Bool?
  private var gesture = PS2TouchpadHardwareState()
  private var gestureCount = 0
  private var touching = false
  private var buttonState: UInt8 = 0
  private var extendedButtonState: UInt8 = 0
  private var slots = [
    PS2TouchpadContact(id: 0), PS2TouchpadContact(id: 1),
  ]
  /// Bytes unwrapped from pass-through packets and not yet taken by the
  /// stick's own decoder. A whole guest packet arrives in one wrapping
  /// packet, so the queue never holds more than one packet's bytes.
  private var stickBytes: [UInt8] = []

  init(info: PS2SynapticsTouchpadInfo, fourByteClient: Bool = false) {
    self.info = info
    self.fourByteClient = fourByteClient
    packet.reserveCapacity(6)
    stickBytes.reserveCapacity(4)
  }

  /// The oldest unwrapped pass-through byte not yet drained, or nil. The
  /// driver feeds these to the stick's mouse decoder; they are never touch
  /// data of the pad's own.
  mutating func drainStick() -> UInt8? {
    guard !stickBytes.isEmpty else { return nil }
    return stickBytes.removeFirst()
  }

  mutating func resynchronize() {
    packet.removeAll(keepingCapacity: true)
    stickBytes.removeAll(keepingCapacity: true)
  }

  /// A report with every contact and button up, used when the device may
  /// have forgotten what was held over sleep. Nil when nothing was down.
  mutating func releaseAll() -> PS2DecoderEvent? {
    let needed = touching || slots.contains(where: \.active) || buttonState != 0
      || extendedButtonState != 0
    resynchronize()
    touching = false
    slots[0].active = false
    slots[0].tip = false
    slots[1].active = false
    slots[1].tip = false
    buttonState = 0
    extendedButtonState = 0
    guard needed else { return nil }
    return .report(report(contacts: [slots[0], slots[1]], count: 0, buttons: 0))
  }

  private func valid(_ byte: UInt8, at index: Int) -> Bool {
    guard index < 5 else { return true }
    if !info.newAbsolutePackets {
      let masks: [UInt8] = [0xc0, 0x60, 0x00, 0xc0, 0x60]
      let result: [UInt8] = [0xc0, 0x00, 0x00, 0x80, 0x00]
      return byte & masks[index] == result[index]
    }
    let strict = strictNewPackets == true
    let masks: [UInt8] = strict ? [0xc8, 0x00, 0x00, 0xc8, 0x00] : [0xc0, 0x00, 0x00, 0xc0, 0x00]
    let result: [UInt8] = [0x80, 0x00, 0x00, 0xc0, 0x00]
    return byte & masks[index] == result[index]
  }

  private static func edgeCorrected(_ value: Int, maximum: Int) -> Int {
    // Values above 8176 are small negative positions truncated to thirteen
    // bits; exactly 8176 is some firmware's uncertain-edge marker.
    if value > 8176 { return value - 8192 }
    if value == 8176 { return maximum }
    return value
  }

  private mutating func parseGesturePacket(_ bytes: [UInt8], base: PS2TouchpadHardwareState) {
    switch bytes[5] >> 4 & 3 {
    case 1:
      // Advanced-gesture positions and pressure are half resolution.
      gesture.w = base.w
      gesture.x = ((Int(bytes[4] & 0x0f) << 8) | Int(bytes[1])) << 1
      gesture.y = ((Int(bytes[4] & 0xf0) << 4) | Int(bytes[2])) << 1
      gesture.z = Int(bytes[3] & 0x30 | (bytes[5] & 0x0f)) << 1
    case 2:
      gestureCount = Int(bytes[1])
    default:
      break
    }
  }

  private mutating func parse(_ bytes: [UInt8]) -> PS2TouchpadHardwareState? {
    var state = PS2TouchpadHardwareState()
    if info.newAbsolutePackets {
      state.w = Int(bytes[0] & 0x30) >> 2 | Int(bytes[0] & 0x04) >> 1 | Int(bytes[3] & 0x04) >> 2
      if info.hasAdvancedGestureMode, state.w == 2 {
        parseGesturePacket(bytes, base: state)
        return nil
      }
      state.x = Int(bytes[3] & 0x10) << 8 | Int(bytes[1] & 0x0f) << 8 | Int(bytes[4])
      state.y = Int(bytes[3] & 0x20) << 7 | Int(bytes[1] & 0xf0) << 4 | Int(bytes[5])
      state.z = Int(bytes[2])
      state.left = bytes[0] & 1 != 0
      state.right = bytes[0] & 2 != 0
      if info.clickpad {
        state.left = bytes[0] ^ bytes[3] & 1 != 0
        state.right = false
      } else if info.hasMiddleButton {
        state.middle = bytes[0] ^ bytes[3] & 1 != 0
        if state.w == 2 { state.scroll = Int8(bitPattern: bytes[1]) }
      }
      if info.hasFourButtons {
        state.up = bytes[0] ^ bytes[3] & 1 != 0
        state.down = bytes[0] ^ bytes[3] & 2 != 0
      }
      if info.extendedButtonCount > 0, bytes[0] ^ bytes[3] & 2 != 0 {
        let bits = max(1, (info.extendedButtonCount + 1) / 2)
        let mask = UInt8((1 << bits) - 1)
        state.extendedButtons = (bytes[4] & mask) | (bytes[5] & mask) << UInt8(bits)
      }
    } else {
      state.x = Int(bytes[1] & 0x1f) << 8 | Int(bytes[2])
      state.y = Int(bytes[4] & 0x1f) << 8 | Int(bytes[5])
      state.z = Int(bytes[0] & 0x30) << 2 | Int(bytes[3] & 0x3f)
      state.w = Int(bytes[1] & 0x80) >> 4 | Int(bytes[0] & 0x04) >> 1
      state.left = bytes[0] & 1 != 0
      state.right = bytes[0] & 2 != 0
    }
    state.x = Self.edgeCorrected(state.x, maximum: 6143)
    state.y = Self.edgeCorrected(state.y, maximum: 6143)
    return state
  }

  private func x(_ value: Int) -> Int {
    min(info.usableXMaximum, max(info.usableXMinimum, value))
  }

  private func y(_ value: Int) -> Int {
    // The sensor's Y axis runs opposite the direction a digitizer reports.
    // The correction is against the nominal range even when the queries
    // advertise a different physical extent.
    let inverted = 4448 + 1408 - value
    return min(info.usableYMaximum, max(info.usableYMinimum, inverted))
  }

  private func fingerCount(_ state: PS2TouchpadHardwareState) -> Int {
    if info.imageSensor {
      if state.z == 0 { return 0 }
      if state.w >= 4 { return 1 }
      if state.w == 0 { return 2 }
      if state.w == 1 { return gestureCount == 0 ? 3 : gestureCount }
      return 4
    }
    guard state.z > 0, state.x > 1 else { return 0 }
    var count = 1
    if info.hasExtendedCapabilities, state.w <= 1, info.countsFingers { count = state.w + 2 }
    return count
  }

  private mutating func contacts(
    for state: PS2TouchpadHardwareState, count: Int
  ) -> [PS2TouchpadContact] {
    if state.z > 30 { touching = true }
    if state.z < 25 { touching = false }

    var primary = PS2TouchpadContact(id: 0)
    primary.active = count > 0
    primary.tip = count > 0 && touching
    primary.x = x(state.x)
    primary.y = y(state.y)
    primary.pressure = state.z
    primary.width = count > 0 ? (info.hasPalmDetect && state.w >= 4 ? state.w : 5) : 0

    var secondary = PS2TouchpadContact(id: 1)
    if count >= 2, info.reportsSecondContact {
      secondary.active = true
      secondary.tip = true
      secondary.pressure = gesture.z
      secondary.width = primary.width
      if info.imageSensor {
        secondary.x = x(gesture.x)
        secondary.y = y(gesture.y)
      } else {
        // Semi-multi-touch firmware cannot say which coordinates belong
        // together: its two contacts are the opposite corners of the box.
        primary.x = x(min(state.x, gesture.x))
        primary.y = y(min(state.y, gesture.y))
        secondary.x = x(max(state.x, gesture.x))
        secondary.y = y(max(state.y, gesture.y))
      }
    }
    return [primary, secondary]
  }

  private func buttons(for state: PS2TouchpadHardwareState) -> UInt8 {
    var value: UInt8 = 0
    if info.clickpad {
      value = state.left ? 1 : 0
    } else {
      if state.left { value |= 1 }
      if state.right { value |= 2 }
      if info.hasMiddleButton, state.middle { value |= 4 }
      if info.hasFourButtons {
        if state.up { value |= 8 }
        if state.down { value |= 16 }
      }
      if !info.extendedButtonsAreStick, info.extendedButtonCount > 0 {
        let groups = max(1, (info.extendedButtonCount + 1) / 2)
        var button = 5
        for group in 0..<groups {
          for offset in [group, group + groups] {
            guard button < 8, button - 5 < info.extendedButtonCount else { continue }
            if extendedButtonState & UInt8(1 << offset) != 0 { value |= UInt8(1 << button) }
            button += 1
          }
        }
      }
    }
    return value & UInt8((1 << info.buttonCount) - 1)
  }

  private func report(
    contacts: [PS2TouchpadContact], count: Int, buttons: UInt8
  ) -> [UInt8] {
    var bytes: [UInt8] = [1]
    func append(_ contact: PS2TouchpadContact) {
      var flags: UInt8 = contact.active ? 1 : 0
      if contact.tip { flags |= 2 }
      flags |= UInt8(contact.id & 3) << 2
      bytes += [
        flags,
        UInt8(truncatingIfNeeded: contact.x), UInt8(truncatingIfNeeded: contact.x >> 8),
        UInt8(truncatingIfNeeded: contact.y), UInt8(truncatingIfNeeded: contact.y >> 8),
        UInt8(truncatingIfNeeded: contact.pressure), UInt8(truncatingIfNeeded: contact.width),
      ]
    }
    append(contacts[0])
    if info.reportsSecondContact { append(contacts[1]) }
    bytes += [UInt8(truncatingIfNeeded: count), buttons]
    return bytes
  }

  mutating func accept(_ byte: UInt8) -> PS2DecoderEvent? {
    if packet.isEmpty, byte & 0x80 == 0, info.newAbsolutePackets { return nil }
    packet.append(byte)
    if packet.count == 2, packet[0] == 0xaa, packet[1] == 0x00 {
      resynchronize()
      return .announced
    }
    guard valid(byte, at: packet.count - 1) else {
      resynchronize()
      return nil
    }
    guard packet.count == 6 else { return nil }
    let whole = packet
    packet.removeAll(keepingCapacity: true)
    if info.newAbsolutePackets, strictNewPackets == nil {
      strictNewPackets = (0..<5).allSatisfy { index in
        let masks: [UInt8] = [0xc8, 0x00, 0x00, 0xc8, 0x00]
        let result: [UInt8] = [0x80, 0x00, 0x00, 0xc0, 0x00]
        return whole[index] & masks[index] == result[index]
      }
    }
    // A pass-through pointing stick's packet is wrapped in the absolute
    // stream: one whole guest packet of three or four bytes, the first at
    // position 1, the second and third at positions 4 and 5, and the fourth
    // of a four-byte client at position 2. Those bytes are the stick's own
    // mouse stream, never touchpad contacts; the driver drains them for the
    // stick's decoder.
    if info.hasPassThrough, whole[0] & 0xfc == 0x84, whole[3] & 0xcc == 0xc4 {
      stickBytes.append(contentsOf: [whole[1], whole[4], whole[5]])
      if fourByteClient { stickBytes.append(whole[2]) }
      return nil
    }
    guard var state = parse(whole) else { return nil }

    // Firmware 8.1 and 8.2 change their extended buttons only while the
    // second XOR bit is set; otherwise the previous state remains in force.
    let firmwareHold = info.fullVersion == 0x801 || info.fullVersion == 0x802
    if !firmwareHold || whole[0] ^ whole[3] & 2 != 0 {
      extendedButtonState = state.extendedButtons
    }
    state.extendedButtons = extendedButtonState

    let count = fingerCount(state)
    let current = contacts(for: state, count: count)
    slots = current
    let pressed = buttons(for: state)
    buttonState = pressed
    return .report(report(contacts: current, count: count, buttons: pressed))
  }
}
