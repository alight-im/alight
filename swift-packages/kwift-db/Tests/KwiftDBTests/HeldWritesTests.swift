@testable import KwiftDB
import Testing

/// A recorded run's held writes answer a range in key order, the same
/// operations a filter and sort of every held write would give.
@Suite("Held writes in key order")
struct HeldWritesTests {
  @Test("a range yields the held writes inside it, in key order, latest write per key")
  func rangeMatchesFilterAndSort() {
    var generator = SplitMix(seed: 7)
    var held = HeldWrites()
    // Enough keys to split runs many times, with rewrites and deletes.
    for _ in 0..<5_000 {
      let key = Array("k\(generator.next() % 3_000)".utf8)
      if generator.next() % 4 == 0 {
        held.delete(key)
      } else {
        held.put([UInt8(truncatingIfNeeded: generator.next())], for: key)
      }
    }
    for _ in 0..<200 {
      var bounds = [Array("k\(generator.next() % 3_100)".utf8), Array("k\(generator.next() % 3_100)".utf8)]
      bounds.sort { KeyOrder.precedes($0, $1) }
      let expected = held.operations
        .filter { !KeyOrder.precedes($0.key, bounds[0]) && KeyOrder.precedes($0.key, bounds[1]) }
        .sorted { KeyOrder.precedes($0.key, $1.key) }
      var cursor = held.operations(from: bounds[0], below: bounds[1])
      var found: [WriteOperation] = []
      while let operation = cursor.current {
        found.append(operation)
        cursor.advance()
      }
      #expect(found == expected)
    }
  }

  @Test("a range past every held key is empty")
  func rangePastEveryKey() {
    var held = HeldWrites()
    held.put([1], for: [1])
    held.put([2], for: [2])
    let cursor = held.operations(from: [3], below: [9])
    #expect(cursor.current == nil)
  }
}

/// A small deterministic generator, so a failure reproduces.
private struct SplitMix {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var value = state
    value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
    value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
    return value ^ (value >> 31)
  }
}
