import Foundation
import Synchronization
import TarwinTime
import Testing

/// Two host threads as two CPUs reading one host clock, the answering one
/// ahead of it by `skew` or behind it by `lag`.
private final class Pair: Sendable {
  let exchange = CounterExchange()
  let done = Atomic<Bool>(false)

  func ticks() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

  func run(skew: UInt64 = 0, lag: UInt64 = 0, stuckPeer: Bool = false) -> CounterEpochVerdict {
    let frozen = ticks()
    let peer = Thread { [self] in
      _ = exchange.answerCheck(
        counter: { stuckPeer ? frozen : self.ticks() + skew - lag },
        waiting: { !self.done.load(ordering: .acquiring) })
    }
    peer.start()
    let deadline = ticks() + 5_000_000_000
    let verdict = exchange.check(
      firstRound: 1, minimumTicks: 1_000_000, maximumSpan: 100_000_000,
      counter: { self.ticks() }, waiting: { self.ticks() < deadline })
    done.store(true, ordering: .releasing)
    return verdict
  }
}

@Suite struct CounterExchangeTests {
  @Test func twoCPUsOnOneCounterShareItsEpoch() {
    #expect(Pair().run() == .common)
  }

  @Test func aPeerAheadOrBehindIsOutsideTheBracket() {
    #expect(Pair().run(skew: 1_000_000_000) == .outsideBracket)
    #expect(Pair().run(lag: 1_000_000_000) == .outsideBracket)
  }

  @Test func aPeerThatNeverAnswersIsReported() {
    let exchange = CounterExchange()
    var looks = 0
    let verdict = exchange.check(
      firstRound: 1, minimumTicks: 1, maximumSpan: 10, counter: { 5 },
      waiting: { looks += 1; return looks < 100 })
    #expect(verdict == .noAnswer)
    #expect(looks == 100)
  }

  @Test func anAnswerToAnEarlierRoundIsNotTakenForTheNext() {
    let exchange = CounterExchange()
    var now: UInt64 = 10
    // Round one is answered from inside the asker's wait, as a peer would
    // between the asker's two reads; nobody answers round two.
    var asked = false
    var looks = 0
    let verdict = exchange.check(
      firstRound: 1, minimumTicks: 5, maximumSpan: 100, counter: { now },
      waiting: {
        if !asked {
          asked = true
          _ = exchange.answer(after: 0, counter: { now }, waiting: { false })
          return true
        }
        now += 1
        looks += 1
        return looks < 50
      })
    #expect(verdict == .noAnswer)
  }

  @Test func aPeerWhoseCounterStandsStillIsNotAdvancing() {
    let exchange = CounterExchange()
    var now: UInt64 = 10
    var answered: UInt64 = 0
    let verdict = exchange.check(
      firstRound: 3, minimumTicks: 5, maximumSpan: 100, counter: { now },
      waiting: {
        if answered < 2, exchange.answer(after: 2 + answered, counter: { 10 }, waiting: { false }) != nil {
          answered += 1
        }
        now += 1
        return true
      })
    // The second read of the peer is the first again, below the asker's
    // bracket by then: evidence against a common epoch either way.
    #expect(verdict != .common)
    let refused = exchange.check(
      firstRound: 0, minimumTicks: 5, maximumSpan: 100, counter: { now }, waiting: { true })
    #expect(refused == .notAdvancing)
  }

  @Test func aWrappingReferenceIsExtendedPastItsWidth() throws {
    // A 24-bit timer at 3,579,545 Hz wraps every 4.69 s; read once a second
    // for a minute it counts the minute.
    var reference = try #require(ReferenceCounter(frequency: 3_579_545, bits: 24, first: 16_777_000))
    var count: UInt64 = 16_777_000
    var last: UInt64 = 0
    for second in 1...60 {
      count = (count + 3_579_545) & 0xff_ffff
      let advanced = reference.advance(to: count)
      let ns = try #require(advanced)
      #expect(ns == UInt64(second) * 1_000_000_000)
      #expect(ns > last)
      last = ns
    }
    #expect(reference.resolutionNS == 280)
    let wrap = try #require(reference.wrapNS)
    #expect(wrap > 4_600_000_000 && wrap < 4_700_000_000)
  }

  @Test func wrapDurationCountsEveryCountOfTheCounterWidth() throws {
    func oracle(frequency: UInt64, bits: UInt64) -> UInt64? {
      let counts = UInt128(1) << bits
      let ns = counts * 1_000_000_000 / UInt128(frequency)
      return ns <= UInt128(UInt64.max) ? UInt64(ns) : nil
    }
    let frequencies: [UInt64] = [1, 3_579_545, 1_000_000_000, 1 << 32, 1 << 63, .max]
    for bits in [UInt64(1), 4, 24, 32, 63, 64] {
      for frequency in frequencies {
        let counter = try #require(ReferenceCounter(frequency: frequency, bits: bits, first: 0))
        #expect(counter.wrapNS == oracle(frequency: frequency, bits: bits))
      }
    }
  }

  @Test func aReferenceRefusesWhatItCannotCount() throws {
    #expect(ReferenceCounter(frequency: 0, bits: 24, first: 0) == nil)
    #expect(ReferenceCounter(frequency: 1_000, bits: 0, first: 0) == nil)
    #expect(ReferenceCounter(frequency: 1_000, bits: 65, first: 0) == nil)
    // One count a second, 64 bits wide: its nanoseconds stop fitting, and a
    // refused read leaves the count where it was.
    var slow = try #require(ReferenceCounter(frequency: 1, bits: 64, first: 0))
    let ten = slow.advance(to: 10)
    let tooFar = slow.advance(to: UInt64.max / 2)
    let eleven = slow.advance(to: 11)
    #expect(ten == 10_000_000_000)
    #expect(tooFar == nil)
    #expect(eleven == 11_000_000_000)
    #expect(slow.wrapNS == nil)
  }
}
