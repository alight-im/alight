import Foundation

/// Byte-order comparison of keys, the order every sorted structure in the
/// store keeps.
enum KeyOrder {
  /// Negative when `a` sorts before `b`, zero when they are equal, positive
  /// when it sorts after: one pass over the shared prefix with `memcmp`,
  /// where comparing for equality and then for order would take two.
  /// Whether `a` sorts strictly before `b`, by the same `memcmp` pass as
  /// ``compare(_:_:)`` — the standard library's generic
  /// `lexicographicallyPrecedes` walks element by element.
  static func precedes(_ a: [UInt8], _ b: [UInt8]) -> Bool { compare(a, b) < 0 }

  static func compare(_ a: [UInt8], _ b: [UInt8]) -> Int {
    let shared = min(a.count, b.count)
    let order = a.withUnsafeBufferPointer { left in
      b.withUnsafeBufferPointer { right in
        shared == 0 ? 0 : Int(memcmp(left.baseAddress!, right.baseAddress!, shared))
      }
    }
    return order != 0 ? order : a.count - b.count
  }
}
