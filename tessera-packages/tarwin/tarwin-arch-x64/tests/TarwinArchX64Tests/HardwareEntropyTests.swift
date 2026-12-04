import TarwinArchX64
import Testing

/// A word source that follows a script, then counts up.
private struct Script: X64EntropyWords {
  var steps: [X64EntropyWord]
  var draws = 0
  var counter: UInt64 = 1000

  mutating func draw() -> X64EntropyWord {
    draws += 1
    if !steps.isEmpty { return steps.removeFirst() }
    counter += 1
    return .word(counter)
  }
}

@Test func fillTakesEveryWordFromTheSourceInOrder() {
  var source = Script(steps: [.word(7), .word(8), .word(9)])
  var health = X64EntropyHealth()
  var words = InlineArray<3, UInt64>(repeating: 0)
  #expect(x64FillEntropy(&words, from: &source, health: &health, draws: 3) == .filled)
  #expect(words[0] == 7 && words[1] == 8 && words[2] == 9)
  #expect(source.draws == 3)
}

@Test func busySourceIsRetriedWithinTheDrawBound() {
  var source = Script(steps: [.busy, .word(1), .busy, .busy, .word(2)])
  var health = X64EntropyHealth()
  var words = InlineArray<2, UInt64>(repeating: 0)
  #expect(x64FillEntropy(&words, from: &source, health: &health, draws: 5) == .filled)
  #expect(words[0] == 1 && words[1] == 2)
  #expect(source.draws == 5)
}

@Test func starvedFillLeavesNoPartialEntropyAndCanBeRepeated() {
  var source = Script(steps: [.word(5), .busy, .busy, .busy])
  var health = X64EntropyHealth()
  var words = InlineArray<2, UInt64>(repeating: 0xffff)
  #expect(x64FillEntropy(&words, from: &source, health: &health, draws: 4) == .starved)
  #expect(words[0] == 0 && words[1] == 0)
  #expect(source.draws == 4)
  // RDSEED underflow is transient: the source may recover and the next fill
  // succeeds.
  #expect(!health.failed)
  #expect(x64FillEntropy(&words, from: &source, health: &health, draws: 2) == .filled)
  #expect(words[0] != 0 && words[1] != 0 && words[0] != words[1])
}

@Test func noDrawsAllowedFillsNothing() {
  var source = Script(steps: [])
  var health = X64EntropyHealth()
  var words = InlineArray<1, UInt64>(repeating: 3)
  #expect(x64FillEntropy(&words, from: &source, health: &health, draws: 0) == .starved)
  #expect(words[0] == 0 && source.draws == 0)
}

@Test func stuckSourceFailsItsHealthTestForGood() {
  // A generator stuck at one value reports success on every read.
  var source = Script(steps: [.word(42), .word(42), .word(43), .word(44)])
  var health = X64EntropyHealth()
  var words = InlineArray<4, UInt64>(repeating: 0)
  #expect(x64FillEntropy(&words, from: &source, health: &health, draws: 16) == .failed)
  #expect(words[0] == 0 && words[1] == 0 && words[2] == 0 && words[3] == 0)
  #expect(health.failed)
  // The source is not asked again, however well it behaves afterwards.
  let drawsSoFar = source.draws
  #expect(x64FillEntropy(&words, from: &source, health: &health, draws: 16) == .failed)
  #expect(source.draws == drawsSoFar)
}

@Test func repeatAcrossTwoFillsIsCaught() {
  var source = Script(steps: [.word(1), .word(9), .word(9)])
  var health = X64EntropyHealth()
  var first = InlineArray<2, UInt64>(repeating: 0)
  var second = InlineArray<1, UInt64>(repeating: 0)
  #expect(x64FillEntropy(&first, from: &source, health: &health, draws: 2) == .filled)
  #expect(x64FillEntropy(&second, from: &source, health: &health, draws: 1) == .failed)
  #expect(second[0] == 0)
}

@Test func sourceFailureFailsTheFillAndLatches() {
  var source = Script(steps: [.word(1), .failed])
  var health = X64EntropyHealth()
  var words = InlineArray<2, UInt64>(repeating: 0)
  #expect(x64FillEntropy(&words, from: &source, health: &health, draws: 8) == .failed)
  #expect(words[0] == 0 && health.failed)
  let drawsSoFar = source.draws
  #expect(x64FillEntropy(&words, from: &source, health: &health, draws: 8) == .failed)
  #expect(source.draws == drawsSoFar)
}

@Test func emptyFillNeedsNoDraws() {
  var source = Script(steps: [])
  var health = X64EntropyHealth()
  var words = InlineArray<0, UInt64>(repeating: 0)
  #expect(x64FillEntropy(&words, from: &source, health: &health, draws: 0) == .filled)
  #expect(source.draws == 0)
}

// The cost of a fill is its draws, whatever was drawn before: a million
// words drawn in fills of eight take the time of a million draws, and the
// time for a fill does not grow with the source's history.
@Test func fillCostIsIndependentOfHistory() {
  var source = Script(steps: [])
  var health = X64EntropyHealth()
  var words = InlineArray<8, UInt64>(repeating: 0)
  let clock = ContinuousClock()
  func fills(_ count: Int) -> Duration {
    clock.measure {
      for _ in 0..<count {
        guard x64FillEntropy(&words, from: &source, health: &health, draws: 8) == .filled else {
          Issue.record("fill failed")
          return
        }
      }
    }
  }
  let early = fills(2_000)
  _ = fills(125_000)
  let late = fills(2_000)
  print("x64 entropy fill of 8 words: \(early / 2_000) early, \(late / 2_000) after 1,000,000 words")
  #expect(late < early * 8 + .milliseconds(5))
}
