// A PS/2 keyboard as a HID keyboard (DeviceKit.md 13.2: hardware that is
// not HID is translated to HID). Scan code set 2 goes in; reports with one
// bit per key come out: Keyboard/Keypad usages for typing and the legacy
// sound and power controls, System controls for sleep and wake and Consumer
// controls for the extended media, browser and application keys. Every key
// held is reported however many are held.

enum PS2KeyboardFormat {
  /// Usages 0x04 to 0xe7, one bit each, then padding to a whole byte.
  static let firstUsage: UInt8 = 0x04
  static let lastUsage: UInt8 = 0xe7
  static let keyboardBitCount = Int(lastUsage - firstUsage) + 1
  static let keyboardPaddedBits = (keyboardBitCount + 7) / 8 * 8
  /// System sleep and wake behind the keyboard byte frame.
  static let systemBitOffset = keyboardPaddedBits
  static let systemBitCount = 2
  /// Fifteen media, browser and application keys in the next whole bytes.
  static let consumerBitOffset = systemBitOffset + 8
  static let consumerBitCount = 15
  static let reportBytes = (consumerBitOffset + consumerBitCount + 7) / 8

  /// The Consumer-page usages at `consumerBitOffset`, in report order.
  static let consumerUsages: [UInt16] = [
    0x00b5,  // Scan Next Track
    0x00b6,  // Scan Previous Track
    0x00b7,  // Stop
    0x00cd,  // Play/Pause
    0x018a,  // AL Email Reader
    0x0192,  // AL Calculator
    0x0193,  // AL A/V Capture/Playback
    0x0194,  // AL Local Machine Browser
    0x0221,  // AC Search
    0x0223,  // AC Home
    0x0224,  // AC Back
    0x0225,  // AC Forward
    0x0226,  // AC Stop
    0x0227,  // AC Refresh
    0x022a,  // AC Bookmarks
  ]

  static let descriptor: [UInt8] = {
    var bytes: [UInt8] = [
      0x05, 0x01, 0x09, 0x06, 0xa1, 0x01,  // Generic Desktop, Keyboard, Application
      0x05, 0x07, 0x19, firstUsage, 0x29, lastUsage,  // Keyboard/Keypad usages
      0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, UInt8(keyboardBitCount), 0x81, 0x02,
      0x75, UInt8(keyboardPaddedBits - keyboardBitCount), 0x95, 0x01, 0x81, 0x01,
      0x05, 0x08, 0x19, 0x01, 0x29, 0x03,  // LEDs: num lock, caps lock, scroll lock
      0x75, 0x01, 0x95, 0x03, 0x91, 0x02,
      0x75, 0x05, 0x95, 0x01, 0x91, 0x01,
      0xc0,
      0x05, 0x01, 0x09, 0x80, 0xa1, 0x01,  // Generic Desktop, System Control
      0x19, 0x82, 0x29, 0x83,  // System Sleep and Wake Up
      0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, UInt8(systemBitCount), 0x81, 0x02,
      0x75, 0x06, 0x95, 0x01, 0x81, 0x01,
      0xc0,
      0x05, 0x0c, 0x09, 0x01, 0xa1, 0x01,  // Consumer Control
    ]
    for usage in consumerUsages {
      bytes += [0x0a, UInt8(truncatingIfNeeded: usage), UInt8(truncatingIfNeeded: usage >> 8)]
    }
    bytes += [
      0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, UInt8(consumerBitCount), 0x81, 0x02,
      0x75, 0x01, 0x95, 0x01, 0x81, 0x01,
      0xc0,
    ]
    return bytes
  }()

  /// Set 2 make codes to Keyboard/Keypad usages; zero where there is none.
  static let plain: [UInt8] = {
    var table = [UInt8](repeating: 0, count: 0x85)
    let pairs: [(Int, UInt8)] = [
      (0x01, 0x42), (0x03, 0x3e), (0x04, 0x3c), (0x05, 0x3a), (0x06, 0x3b), (0x07, 0x45),
      (0x08, 0x68), (0x09, 0x43), (0x0a, 0x41), (0x0b, 0x3f), (0x0c, 0x3d), (0x0d, 0x2b),
      (0x0e, 0x35), (0x10, 0x69), (0x11, 0xe2), (0x12, 0xe1), (0x13, 0x88), (0x14, 0xe0),
      (0x15, 0x14), (0x16, 0x1e), (0x18, 0x6a), (0x1a, 0x1d), (0x1b, 0x16), (0x1c, 0x04),
      (0x1d, 0x1a), (0x1e, 0x1f), (0x20, 0x6b), (0x21, 0x06), (0x22, 0x1b), (0x23, 0x07),
      (0x24, 0x08), (0x25, 0x21), (0x26, 0x20), (0x28, 0x6c), (0x29, 0x2c), (0x2a, 0x19),
      (0x2b, 0x09), (0x2c, 0x17), (0x2d, 0x15), (0x2e, 0x22), (0x30, 0x6d), (0x31, 0x11),
      (0x32, 0x05), (0x33, 0x0b), (0x34, 0x0a), (0x35, 0x1c), (0x36, 0x23), (0x38, 0x6e),
      (0x3a, 0x10), (0x3b, 0x0d), (0x3c, 0x18), (0x3d, 0x24), (0x3e, 0x25), (0x40, 0x6f),
      (0x41, 0x36), (0x42, 0x0e), (0x43, 0x0c), (0x44, 0x12), (0x45, 0x27), (0x46, 0x26),
      (0x48, 0x70), (0x49, 0x37), (0x4a, 0x38), (0x4b, 0x0f), (0x4c, 0x33), (0x4d, 0x13),
      (0x4e, 0x2d), (0x50, 0x71), (0x51, 0x87), (0x52, 0x34), (0x54, 0x2f), (0x55, 0x2e),
      (0x57, 0x72), (0x58, 0x39), (0x59, 0xe5), (0x5a, 0x28), (0x5b, 0x30), (0x5d, 0x31),
      (0x5f, 0x73), (0x61, 0x64), (0x64, 0x8a), (0x66, 0x2a), (0x67, 0x8b), (0x69, 0x59),
      (0x6a, 0x89), (0x6b, 0x5c), (0x6c, 0x5f), (0x70, 0x62), (0x71, 0x63), (0x72, 0x5a),
      (0x73, 0x5d), (0x74, 0x5e), (0x75, 0x60), (0x76, 0x29), (0x77, 0x53), (0x78, 0x44),
      (0x79, 0x57), (0x7a, 0x5b), (0x7b, 0x56), (0x7c, 0x55), (0x7d, 0x61), (0x7e, 0x47),
      (0x83, 0x40), (0x84, 0x46),
    ]
    for (code, usage) in pairs { table[code] = usage }
    return table
  }()

  /// The report bit of a Keyboard/Keypad usage.
  static func keyboardBit(_ usage: UInt8) -> Int { Int(usage - firstUsage) }

  /// Codes that follow the 0xe0 prefix, as report bits.
  static func extended(_ code: UInt8) -> Int? {
    func consumer(_ index: Int) -> Int { consumerBitOffset + index }
    switch code {
    case 0x11: return keyboardBit(0xe6)
    case 0x14: return keyboardBit(0xe4)
    case 0x1f: return keyboardBit(0xe3)
    case 0x27: return keyboardBit(0xe7)
    case 0x2f: return keyboardBit(0x65)
    case 0x4a: return keyboardBit(0x54)
    case 0x5a: return keyboardBit(0x58)
    case 0x69: return keyboardBit(0x4d)
    case 0x6b: return keyboardBit(0x50)
    case 0x6c: return keyboardBit(0x4a)
    case 0x70: return keyboardBit(0x49)
    case 0x71: return keyboardBit(0x4c)
    case 0x72: return keyboardBit(0x51)
    case 0x74: return keyboardBit(0x4f)
    case 0x75: return keyboardBit(0x52)
    case 0x7a: return keyboardBit(0x4e)
    case 0x7d: return keyboardBit(0x4b)
    case 0x7c: return keyboardBit(0x46)  // Print Screen
    case 0x7e: return keyboardBit(0x48)  // Control-Break is the Pause key
    case 0x23: return keyboardBit(0x7f)  // Mute
    case 0x32: return keyboardBit(0x80)  // Volume Up
    case 0x21: return keyboardBit(0x81)  // Volume Down
    case 0x37: return keyboardBit(0x66)  // Power
    case 0x3f: return systemBitOffset  // Sleep
    case 0x5e: return systemBitOffset + 1  // Wake
    case 0x4d: return consumer(0)  // next track
    case 0x15: return consumer(1)  // previous track
    case 0x3b: return consumer(2)  // stop playing
    case 0x34: return consumer(3)  // play/pause
    case 0x48: return consumer(4)  // mail
    case 0x2b: return consumer(5)  // calculator
    case 0x50: return consumer(6)  // media player
    case 0x40: return consumer(7)  // local machine browser
    case 0x10: return consumer(8)  // search
    case 0x3a: return consumer(9)  // browser home
    case 0x38: return consumer(10)  // browser back
    case 0x30: return consumer(11)  // browser forward
    case 0x28: return consumer(12)  // browser stop
    case 0x20: return consumer(13)  // browser refresh
    case 0x18: return consumer(14)  // browser bookmarks
    // 0x12 and 0x59 are shifts the keyboard invents around navigation
    // keys; they are no key.
    default: return nil
    }
  }
}

enum PS2DecoderEvent: Equatable {
  case report([UInt8])
  /// The device announced a fresh power-on: it has to be brought up again.
  case announced
}

struct PS2KeyboardDecoder {
  private(set) var held = [UInt8](repeating: 0, count: PS2KeyboardFormat.reportBytes)
  private var extended = false
  private var pause = false
  private var release = false

  /// Forgets every key: after a reset or a sleep nothing is known to be held.
  mutating func releaseAll() -> PS2DecoderEvent? {
    extended = false
    pause = false
    release = false
    guard held.contains(where: { $0 != 0 }) else { return nil }
    held = [UInt8](repeating: 0, count: PS2KeyboardFormat.reportBytes)
    return .report(held)
  }

  mutating func accept(_ byte: UInt8) -> PS2DecoderEvent? {
    switch byte {
    case 0xe0:
      extended = true
      return nil
    case 0xe1:
      pause = true
      return nil
    case 0xf0:
      release = true
      return nil
    case 0xaa:
      return .announced
    case 0x00, 0xff:
      // The keyboard lost track of its keys; so have we.
      return releaseAll()
    default: break
    }
    defer {
      extended = false
      release = false
    }
    let bit: Int?
    if pause {
      // Pause is 0xe1 0x14 0x77 and its release, sent together.
      guard byte == 0x77 else { return nil }
      // The release half brings its own prefix.
      pause = false
      bit = PS2KeyboardFormat.keyboardBit(0x48)
    } else if extended {
      bit = PS2KeyboardFormat.extended(byte)
    } else if Int(byte) < PS2KeyboardFormat.plain.count,
      PS2KeyboardFormat.plain[Int(byte)] >= PS2KeyboardFormat.firstUsage
    {
      bit = PS2KeyboardFormat.keyboardBit(PS2KeyboardFormat.plain[Int(byte)])
    } else {
      bit = nil
    }
    guard let bit else { return nil }
    let mask: UInt8 = 1 << UInt8(bit % 8)
    // A held key repeats its make code; only a change is a report.
    guard (held[bit / 8] & mask != 0) == release else { return nil }
    held[bit / 8] ^= mask
    return .report(held)
  }
}
