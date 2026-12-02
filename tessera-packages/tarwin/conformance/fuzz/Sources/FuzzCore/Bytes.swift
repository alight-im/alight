/// Total little-endian reader over fuzz bytes: reading past the end yields
/// zero instead of trapping, so every byte string decodes to some case.
public struct FuzzBytes: Sendable {
  public let bytes: [UInt8]
  public private(set) var position = 0

  public init(_ bytes: [UInt8]) { self.bytes = bytes }

  public var remaining: Int { max(0, bytes.count - position) }
  public var exhausted: Bool { position >= bytes.count }

  public mutating func u8() -> UInt8 {
    defer { position += 1 }
    return position < bytes.count ? bytes[position] : 0
  }

  public mutating func u16() -> UInt16 { UInt16(u8()) | UInt16(u8()) << 8 }
  public mutating func u32() -> UInt32 { UInt32(u16()) | UInt32(u16()) << 16 }
  public mutating func u64() -> UInt64 { UInt64(u32()) | UInt64(u32()) << 32 }

  public mutating func take(_ count: Int) -> [UInt8] {
    let end = min(bytes.count, position + max(0, count))
    defer { position = max(position, end) }
    return position < end ? Array(bytes[position..<end]) : []
  }

  public mutating func rest() -> [UInt8] { take(remaining) }
}

/// Little-endian writer used to build seed inputs.
public struct FuzzWriter: Sendable {
  public var bytes: [UInt8] = []
  public init() {}
  public init(count: Int) { bytes = [UInt8](repeating: 0, count: count) }

  public mutating func u8(_ value: UInt8) { bytes.append(value) }
  public mutating func u16(_ value: UInt16) { for i in 0..<2 { u8(UInt8(truncatingIfNeeded: value >> (8 * i))) } }
  public mutating func u32(_ value: UInt32) { for i in 0..<4 { u8(UInt8(truncatingIfNeeded: value >> (8 * i))) } }
  public mutating func u64(_ value: UInt64) { for i in 0..<8 { u8(UInt8(truncatingIfNeeded: value >> (8 * i))) } }
  public mutating func append(_ more: [UInt8]) { bytes += more }

  /// Overwrite `width` bytes at `at` with little-endian `value`.
  public mutating func put(_ value: UInt64, at: Int, width: Int) {
    for i in 0..<width { bytes[at + i] = UInt8(truncatingIfNeeded: value >> UInt64(8 * i)) }
  }
  /// Overwrite `width` bytes at `at` with big-endian (network order) `value`.
  public mutating func putBig(_ value: UInt64, at: Int, width: Int) {
    for i in 0..<width {
      bytes[at + i] = UInt8(truncatingIfNeeded: value >> UInt64(8 * (width - 1 - i)))
    }
  }
}

private let hexDigits = Array("0123456789abcdef".utf8)

public func fuzzHex(_ bytes: [UInt8]) -> String {
  var out = [UInt8]()
  out.reserveCapacity(bytes.count * 2)
  for byte in bytes {
    out.append(hexDigits[Int(byte >> 4)])
    out.append(hexDigits[Int(byte & 15)])
  }
  return String(decoding: out, as: UTF8.self)
}

public func fuzzBytes(hex text: String) -> [UInt8]? {
  let digits = Array(text.utf8)
  guard digits.count % 2 == 0 else { return nil }
  var bytes = [UInt8]()
  bytes.reserveCapacity(digits.count / 2)
  var high: UInt8 = 0
  for (index, digit) in digits.enumerated() {
    let value: UInt8
    switch digit {
    case 48...57: value = digit - 48
    case 65...70: value = digit - 55
    case 97...102: value = digit - 87
    default: return nil
    }
    if index & 1 == 0 { high = value << 4 } else { bytes.append(high | value) }
  }
  return bytes
}
