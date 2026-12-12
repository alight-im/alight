// A PS/2 mouse as a HID mouse: three- or four-byte movement packets in,
// reports with five buttons, 16-bit relative X and Y and a wheel out.

enum PS2MouseFormat {
  static let reportBytes = 6
  static let descriptor: [UInt8] = [
    0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x09, 0x01, 0xa1, 0x00,  // Mouse, Pointer
    0x05, 0x09, 0x19, 0x01, 0x29, 0x05, 0x15, 0x00, 0x25, 0x01,  // Buttons 1 to 5
    0x95, 0x05, 0x75, 0x01, 0x81, 0x02, 0x95, 0x01, 0x75, 0x03, 0x81, 0x01,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31,  // X, Y
    0x16, 0x01, 0x80, 0x26, 0xff, 0x7f, 0x75, 0x10, 0x95, 0x02, 0x81, 0x06,
    0x09, 0x38, 0x15, 0x81, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x01, 0x81, 0x06,  // Wheel
    0xc0, 0xc0,
  ]
}

struct PS2MouseDecoder {
  let wheel: Bool
  let extraButtons: Bool
  private var packet: [UInt8] = []
  private var buttons: UInt8 = 0

  init(wheel: Bool, extraButtons: Bool) {
    self.wheel = wheel
    self.extraButtons = extraButtons
    packet.reserveCapacity(4)
  }

  /// Drops a half-read packet; the next byte starts one.
  mutating func resynchronize() { packet.removeAll(keepingCapacity: true) }

  /// A report with every button up, used when the device may have
  /// forgotten what was held over sleep. Nil when nothing was down.
  mutating func releaseAll() -> PS2DecoderEvent? {
    resynchronize()
    guard buttons != 0 else { return nil }
    buttons = 0
    return .report(report(buttons: 0, dx: 0, dy: 0, turned: 0))
  }

  private func report(buttons now: UInt8, dx: Int16, dy: Int16, turned: Int8) -> [UInt8] {
    // PS/2 counts up and towards the user as positive; HID counts down
    // the screen and away from the user as positive.
    let x = UInt16(bitPattern: dx)
    let y = UInt16(bitPattern: -dy)
    let rolled = UInt8(bitPattern: turned == -128 ? 127 : -turned)
    return [
      now, UInt8(truncatingIfNeeded: x), UInt8(x >> 8), UInt8(truncatingIfNeeded: y), UInt8(y >> 8),
      rolled,
    ]
  }

  mutating func accept(_ byte: UInt8) -> PS2DecoderEvent? {
    // Every packet's first byte has bit 3 set; one without is the middle
    // of a packet whose start was lost.
    if packet.isEmpty, byte & 0x08 == 0 { return nil }
    packet.append(byte)
    if packet.count == 2, packet[0] == 0xaa, packet[1] == 0x00 {
      resynchronize()
      return .announced
    }
    guard packet.count == (wheel ? 4 : 3) else { return nil }
    defer { resynchronize() }
    var now = packet[0] & 0x07
    var turned: Int8 = 0
    if extraButtons {
      now |= packet[3] >> 1 & 0x18
      // Four bits of wheel, sign-extended.
      turned = Int8(bitPattern: packet[3] << 4) >> 4
    } else if wheel {
      turned = Int8(bitPattern: packet[3])
    }
    var dx = Int16(packet[1]) - (packet[0] & 0x10 != 0 ? 256 : 0)
    var dy = Int16(packet[2]) - (packet[0] & 0x20 != 0 ? 256 : 0)
    // A counter that overflowed says nothing about how far the mouse went.
    if packet[0] & 0x40 != 0 { dx = 0 }
    if packet[0] & 0x80 != 0 { dy = 0 }
    guard now != buttons || dx != 0 || dy != 0 || turned != 0 else { return nil }
    buttons = now
    return .report(report(buttons: now, dx: dx, dy: dy, turned: turned))
  }
}
