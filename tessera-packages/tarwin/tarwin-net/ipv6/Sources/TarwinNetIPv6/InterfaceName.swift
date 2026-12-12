/// Strict UTF-8 validation for interface identities. The composition
/// boundary cannot treat invalid bytes as a string, and lossy replacement
/// would silently change identity.
private func utf8Continuation(
  _ bytes: PacketBytes, _ index: Int, lower: UInt8 = 0x80, upper: UInt8 = 0xbf
) -> Bool {
  guard index < bytes.count else { return false }
  let byte = bytes[index]
  return byte >= lower && byte <= upper
}

public func validUtf8(_ bytes: PacketBytes) -> Bool {
  var i = 0
  while i < bytes.count {
    let first = bytes[i]
    if first < 0x80 {
      i += 1
      continue
    }
    switch first {
    case 0xc2...0xdf:
      guard utf8Continuation(bytes, i + 1) else { return false }
      i += 2
    case 0xe0:
      guard utf8Continuation(bytes, i + 1, lower: 0xa0), utf8Continuation(bytes, i + 2)
      else { return false }
      i += 3
    case 0xe1...0xec, 0xee...0xef:
      guard utf8Continuation(bytes, i + 1), utf8Continuation(bytes, i + 2)
      else { return false }
      i += 3
    case 0xed:
      guard utf8Continuation(bytes, i + 1, upper: 0x9f), utf8Continuation(bytes, i + 2)
      else { return false }
      i += 3
    case 0xf0:
      guard utf8Continuation(bytes, i + 1, lower: 0x90), utf8Continuation(bytes, i + 2),
        utf8Continuation(bytes, i + 3)
      else { return false }
      i += 4
    case 0xf1...0xf3:
      guard utf8Continuation(bytes, i + 1), utf8Continuation(bytes, i + 2),
        utf8Continuation(bytes, i + 3)
      else { return false }
      i += 4
    case 0xf4:
      guard utf8Continuation(bytes, i + 1, upper: 0x8f), utf8Continuation(bytes, i + 2),
        utf8Continuation(bytes, i + 3)
      else { return false }
      i += 4
    default:
      return false
    }
  }
  return true
}

/// The composition-assigned UTF-8 identity of an interface, held inline so
/// stable-address derivation never allocates. Empty means unnamed.
public struct InterfaceName: Equatable, Sendable {
  /// Bytes 8k..<8k+8 of the name in word k, first byte most significant;
  /// bytes past `count` are zero, so equal names are equal values.
  private let word0: UInt64, word1: UInt64, word2: UInt64, word3: UInt64
  public let count: Int

  /// The longest name, in bytes.
  public static var limit: Int { 32 }

  /// The unnamed interface.
  public init() {
    word0 = 0
    word1 = 0
    word2 = 0
    word3 = 0
    count = 0
  }

  /// Nil when `bytes` is longer than `limit` or is not UTF-8.
  public init?(_ bytes: PacketBytes) {
    guard bytes.count <= Self.limit, validUtf8(bytes) else { return nil }
    var words: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    var index = 0
    while index < bytes.count {
      let value = UInt64(bytes[index]) << (56 - 8 * UInt64(index & 7))
      switch index >> 3 {
      case 0: words.0 |= value
      case 1: words.1 |= value
      case 2: words.2 |= value
      default: words.3 |= value
      }
      index += 1
    }
    word0 = words.0
    word1 = words.1
    word2 = words.2
    word3 = words.3
    count = bytes.count
  }

  public var isEmpty: Bool { count == 0 }

  /// The four canonical storage words of the name, for fixed-memory tables.
  /// The byte order is the one documented on the words.
  public var storageWords: (UInt64, UInt64, UInt64, UInt64) { (word0, word1, word2, word3) }

  /// Reconstruct a name from its canonical storage words. Nil when the
  /// count is outside the fixed representation or nonzero padding would make
  /// two spellings of the same name compare unequal.
  public init?(storageWords words: (UInt64, UInt64, UInt64, UInt64), count: Int) {
    guard count >= 0, count <= Self.limit else { return nil }
    var index = count
    while index < Self.limit {
      let word: UInt64
      switch index >> 3 {
      case 0: word = words.0
      case 1: word = words.1
      case 2: word = words.2
      default: word = words.3
      }
      if UInt8(truncatingIfNeeded: word >> (56 - 8 * UInt64(index & 7))) != 0 { return nil }
      index += 1
    }
    word0 = words.0
    word1 = words.1
    word2 = words.2
    word3 = words.3
    self.count = count
  }

  /// Byte `index` of the name.
  public subscript(index: Int) -> UInt8 {
    precondition(index >= 0 && index < count)
    let word: UInt64
    switch index >> 3 {
    case 0: word = word0
    case 1: word = word1
    case 2: word = word2
    default: word = word3
    }
    return UInt8(truncatingIfNeeded: word >> (56 - 8 * UInt64(index & 7)))
  }

  /// True when `bytes` spells exactly this name.
  public func equals(_ bytes: PacketBytes) -> Bool {
    guard bytes.count == count else { return false }
    var index = 0
    while index < count {
      if bytes[index] != self[index] { return false }
      index += 1
    }
    return true
  }
}
