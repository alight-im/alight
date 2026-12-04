import Testing
import TarwinArchRv64

@Test func hardwareEntropyCSRDecodesEveryArchitecturalStatusExactly() {
  #expect(rvHardwareEntropyRead(0) == .builtInSelfTest)
  #expect(rvHardwareEntropyRead(1 << 30) == .waiting)
  #expect(rvHardwareEntropyRead((2 << 30) | 0xa5a5) == .entropy(0xa5a5))
  #expect(rvHardwareEntropyRead(3 << 30) == .dead)

  // Reserved and custom bits do not alter the baseline architectural read.
  #expect(rvHardwareEntropyRead((1 << 30) | 0x3fff_0000) == .waiting)

  // Entropy exists only in ES16. Nonzero low bits in every failure state are
  // invalid machine evidence, as are nonzero upper XLEN bits.
  #expect(rvHardwareEntropyRead((3 << 30) | 1) == .malformed((3 << 30) | 1))
  #expect(rvHardwareEntropyRead(1) == .malformed(1))
  #expect(rvHardwareEntropyRead(UInt64(1) << 32) == .malformed(UInt64(1) << 32))
}

/// A sample source that follows a script, then draws mixed walking-counter samples.
private struct Script: RvEntropySamples {
  var steps: [RvHardwareEntropyRead]
  var draws = 0
  var counter: UInt64 = 1000

  mutating func draw() -> RvHardwareEntropyRead {
    draws += 1
    if !steps.isEmpty { return steps.removeFirst() }
    // A mixed walking counter: wrapping arithmetic keeps the unscripted
    // source working for a long benchmark, and the mixed bits keep the
    // sixteen-bit samples from falling into a short repeated-word cycle.
    counter &+= 1
    var mixed = counter &* 0x9e37_79b9_7f4a_7c15
    mixed = (mixed ^ (mixed >> 29)) &* 0xbf58_476d_1ce4_e5b9
    mixed ^= mixed >> 32
    return .entropy(UInt16(mixed >> 48))
  }
}

@Test func fillPacksFourSamplesLowBitsFirstInOrder() {
  var source = Script(steps: [
    .entropy(0x0001), .entropy(0x0202), .entropy(0x0303), .entropy(0x0404),
    .entropy(0x0005), .entropy(0x0006), .entropy(0x0007), .entropy(0x0008),
  ])
  var health = RvEntropyHealth()
  var words = InlineArray<2, UInt64>(repeating: 0)
  #expect(rv64FillEntropy(&words, from: &source, health: &health, draws: 8) == .filled)
  #expect(words[0] == 0x0404_0303_0202_0001)
  #expect(words[1] == 0x0008_0007_0006_0005)
  #expect(source.draws == 8)
}

@Test func bistAndWaitingAreRetriedWithinTheDrawBound() {
  var source = Script(steps: [
    .builtInSelfTest, .entropy(1), .waiting, .entropy(2), .entropy(3), .entropy(4),
  ])
  var health = RvEntropyHealth()
  var words = InlineArray<1, UInt64>(repeating: 0)
  #expect(rv64FillEntropy(&words, from: &source, health: &health, draws: 6) == .filled)
  #expect(words[0] == 0x0004_0003_0002_0001)
  #expect(source.draws == 6)
}

@Test func starvedFillLeavesNoPartialEntropyAndCanBeRepeated() {
  var source = Script(steps: [.entropy(5), .entropy(6), .waiting, .waiting])
  var health = RvEntropyHealth()
  var words = InlineArray<1, UInt64>(repeating: 0xffff)
  #expect(rv64FillEntropy(&words, from: &source, health: &health, draws: 4) == .starved)
  #expect(words[0] == 0)
  #expect(source.draws == 4)
  #expect(!health.failed)
  #expect(rv64FillEntropy(&words, from: &source, health: &health, draws: 4) == .filled)
  #expect(words[0] != 0)
}

@Test func deadAndMalformedReadsFailTheSourceForGood() {
  for failure in [RvHardwareEntropyRead.dead, .malformed(1)] {
    var source = Script(steps: [.entropy(1), failure])
    var health = RvEntropyHealth()
    var words = InlineArray<1, UInt64>(repeating: 0)
    #expect(rv64FillEntropy(&words, from: &source, health: &health, draws: 8) == .failed)
    #expect(words[0] == 0 && health.failed)
    let drawsSoFar = source.draws
    #expect(rv64FillEntropy(&words, from: &source, health: &health, draws: 8) == .failed)
    #expect(source.draws == drawsSoFar)
  }
}

@Test func stuckSourceFailsItsHealthTestForGood() {
  let stuck: [RvHardwareEntropyRead] = [
    .entropy(42), .entropy(42), .entropy(42), .entropy(42),
    .entropy(42), .entropy(42), .entropy(42), .entropy(42),
  ]
  var source = Script(steps: stuck)
  var health = RvEntropyHealth()
  var words = InlineArray<2, UInt64>(repeating: 0)
  #expect(rv64FillEntropy(&words, from: &source, health: &health, draws: 16) == .failed)
  #expect(words[0] == 0 && words[1] == 0)
  #expect(health.failed)
  let drawsSoFar = source.draws
  #expect(rv64FillEntropy(&words, from: &source, health: &health, draws: 16) == .failed)
  #expect(source.draws == drawsSoFar)
}

@Test func repeatAcrossTwoFillsIsCaught() {
  let repeated: [RvHardwareEntropyRead] = [
    .entropy(1), .entropy(2), .entropy(3), .entropy(4),
    .entropy(5), .entropy(6), .entropy(7), .entropy(8),
    .entropy(5), .entropy(6), .entropy(7), .entropy(8),
  ]
  var source = Script(steps: repeated)
  var health = RvEntropyHealth()
  var first = InlineArray<2, UInt64>(repeating: 0)
  var second = InlineArray<1, UInt64>(repeating: 0)
  #expect(rv64FillEntropy(&first, from: &source, health: &health, draws: 8) == .filled)
  #expect(rv64FillEntropy(&second, from: &source, health: &health, draws: 4) == .failed)
  #expect(second[0] == 0)
}

@Test func emptyFillNeedsNoDraws() {
  var source = Script(steps: [])
  var health = RvEntropyHealth()
  var words = InlineArray<0, UInt64>(repeating: 0)
  #expect(rv64FillEntropy(&words, from: &source, health: &health, draws: 0) == .filled)
  #expect(source.draws == 0)
}

// The cost of a fill is its seed-CSR polls, whatever was drawn before: a
// million words drawn in fills of eight take the time of four million polls,
// and the time for a fill does not grow with the source's history.
@Test func fillCostIsIndependentOfHistory() {
  var source = Script(steps: [])
  var health = RvEntropyHealth()
  var words = InlineArray<8, UInt64>(repeating: 0)
  let clock = ContinuousClock()
  func fills(_ count: Int) -> Duration {
    clock.measure {
      for _ in 0..<count {
        guard rv64FillEntropy(&words, from: &source, health: &health, draws: 32) == .filled else {
          Issue.record("fill failed")
          return
        }
      }
    }
  }
  let early = fills(2_000)
  _ = fills(125_000)
  let late = fills(2_000)
  print("rv64 entropy fill of 8 words: \(early / 2_000) early, \(late / 2_000) after 1,000,000 words")
  #expect(late < early * 8 + .milliseconds(5))
}
