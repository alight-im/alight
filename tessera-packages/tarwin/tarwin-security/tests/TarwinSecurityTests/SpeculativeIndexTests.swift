import Testing

@testable import TarwinSecurity

@Suite struct SpeculativeIndexTests {
  /// The mask agrees with the comparison it stands in for at every boundary
  /// of the word, where a borrow computed wrongly would show.
  @Test func maskAgreesWithTheBoundsCheckAtWordBoundaries() {
    let edges: [UInt] = [
      0, 1, 2, 63, 64, 65, UInt(Int.max) - 1, UInt(Int.max), UInt(Int.max) + 1,
      UInt(Int.max) + 2, UInt.max - 1, UInt.max,
    ]
    for index in edges {
      for bound in edges {
        let mask = speculationIndexMask(index, bound: bound)
        #expect(mask == (index < bound ? UInt.max : 0))
        #expect(speculationSafeIndex(index, bound: bound) == (index < bound ? index : 0))
      }
    }
  }

  /// And on values with no structure, from a fixed generator so a failure
  /// names a reproducible pair.
  @Test func maskAgreesWithTheBoundsCheckOnScatteredValues() {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next() -> UInt {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return UInt(state)
    }
    for round in 0..<100_000 {
      var index = next()
      var bound = next()
      // A third of the pairs are close together, where the comparison turns.
      if round % 3 == 0 { bound = index &+ (next() % 5) &- 2 }
      if round % 7 == 0 { index >>= UInt(round % 64) }
      #expect(speculationIndexMask(index, bound: bound) == (index < bound ? UInt.max : 0))
    }
  }

  @Test func emptyTableAdmitsNoIndex() {
    #expect(speculationSafeIndex(UInt(0), bound: 0) == 0)
    #expect(speculationIndexMask(0, bound: 0) == 0)
    #expect(speculationIndexMask(UInt.max, bound: 0) == 0)
  }

  /// A signed index reads the entry it names inside the table and entry
  /// zero outside it, whichever side it leaves by.
  @Test func signedIndicesOutsideTheTableReadEntryZero() {
    let table: [UInt8] = [11, 22, 33, 44]
    for index in [-9, -1, 4, 5, Int.max, Int.min] {
      #expect(table[speculationSafeIndex(index, bound: table.count)] == 11)
    }
    for index in table.indices {
      #expect(table[speculationSafeIndex(index, bound: table.count)] == table[index])
    }
    #expect(speculationSafeIndex(3, bound: -1) == 0)
    #expect(speculationSafeIndex(3, bound: Int.min) == 0)
  }
}
