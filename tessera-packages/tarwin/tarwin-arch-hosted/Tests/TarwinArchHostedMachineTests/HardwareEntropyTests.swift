import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Section 5.2, "Random": the CPU's entropy instruction as the hardware
/// ports expose it, one attempt that stores a word or fails.
private func draw(_ machine: HostedMachine) -> UInt64? {
  var word: UInt64 = 0
  return machine.hardwareRandomSeedWord(into: &word) ? word : nil
}


/// A word source that follows a script, then counts up.
private struct EntropyScript: HostedEntropyWords {
  var steps: [HostedEntropyWord]
  var draws = 0
  var counter: UInt64 = 1_000

  mutating func draw() -> HostedEntropyWord {
    draws += 1
    if !steps.isEmpty { return steps.removeFirst() }
    counter += 1
    return .word(counter)
  }
}

final class HardwareEntropyTests: XCTestCase {

  func testAnAttemptStoresAWordOrLeavesItAlone() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    var word: UInt64 = 0x1234
    XCTAssertFalse(machine.hardwareRandomSeedWord(into: &word), "no CPU executes the instruction")
    XCTAssertEqual(word, 0x1234)
    machine.run(cpu: 1) {
      var words = Set<UInt64>()
      for _ in 0..<64 { words.insert(draw(machine) ?? 0) }
      XCTAssertGreaterThan(words.count, 60, "words repeat")
      XCTAssertEqual(machine.entropyWordCount, 64)

      // An unaligned word is refused before anything is stored.
      let bytes = UnsafeMutableRawPointer.allocate(byteCount: 24, alignment: 8)
      defer { bytes.deallocate() }
      bytes.initializeMemory(as: UInt8.self, repeating: 0xA5, count: 24)
      let odd = (bytes + 4).assumingMemoryBound(to: UInt64.self)
      XCTAssertFalse(machine.hardwareRandomSeedWord(into: odd))
      XCTAssertEqual(machine.entropyWordCount, 64)
      for offset in 0..<24 { XCTAssertEqual(bytes.load(fromByteOffset: offset, as: UInt8.self), 0xA5) }
    }
    XCTAssertEqual(machine.entropyUnderflowCount, 0)
  }

  func testTheConditionerRunsDryAndRefillsWithTime() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 500)))
    XCTAssertFalse(machine.installEntropySource(HostedEntropySource(capacityWords: 0, refillTicksPerWord: 1)))
    let source = HostedEntropySource(capacityWords: 4, refillTicksPerWord: 1_000)
    XCTAssertTrue(machine.installEntropySource(source))
    XCTAssertEqual(machine.entropySource, source)
    machine.run(cpu: 0) {
      for _ in 0..<4 { XCTAssertNotNil(draw(machine)) }
      var word: UInt64 = 77
      XCTAssertFalse(machine.hardwareRandomSeedWord(into: &word), "dry")
      XCTAssertEqual(word, 77, "a failed attempt stores nothing")
      XCTAssertEqual(machine.entropyUnderflowCount, 1)

      // A word takes its time, and an attempt in between does not restart it.
      machine.advanceCounter(by: 999)
      XCTAssertNil(draw(machine))
      machine.advanceCounter(by: 1)
      XCTAssertNotNil(draw(machine))
      XCTAssertNil(draw(machine))
      machine.advanceCounter(by: 2_500)
      XCTAssertNotNil(draw(machine))
      XCTAssertNotNil(draw(machine))
      XCTAssertNil(draw(machine))
      machine.advanceCounter(by: 500)
      XCTAssertNotNil(draw(machine), "the half word made before the attempts counted")

      // It never holds more than its capacity, however long it is left.
      machine.advanceCounter(by: 1_000_000)
      for _ in 0..<4 { XCTAssertNotNil(draw(machine)) }
      XCTAssertNil(draw(machine))
      // Time spent full makes nothing: the next word starts when one is taken.
      machine.advanceCounter(by: 4_000)
      XCTAssertNotNil(draw(machine))
      machine.advanceCounter(by: 999)
      for _ in 0..<3 { XCTAssertNotNil(draw(machine)) }
      XCTAssertNil(draw(machine))
      machine.advanceCounter(by: 1)
      XCTAssertNotNil(draw(machine))
    }
    // Every CPU draws from the one source.
    machine.advanceCounter(by: 4_000)
    machine.run(cpu: 1) { for _ in 0..<4 { XCTAssertNotNil(draw(machine)) } }
    let before = machine.entropyUnderflowCount
    machine.run(cpu: 0) { XCTAssertNil(draw(machine)) }
    XCTAssertEqual(machine.entropyUnderflowCount, before + 1)
  }

  /// A kernel's bounded retry around the instruction gets its words from a
  /// source that keeps running dry, and gives up on one that cannot answer.
  func testABoundedRetryRidesOutUnderflowAndStopsOnAFailedSource() throws {
    let domain = try XCTUnwrap(HostedResetDomain(reservedBytes: 0))
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, counter: .manual(start: 0), resetDomain: domain))
    XCTAssertTrue(machine.installEntropySource(HostedEntropySource(capacityWords: 2, refillTicksPerWord: 300)))
    func seed(_ words: Int, attempts: Int) -> [UInt64]? {
      var gathered: [UInt64] = []
      var left = attempts
      while gathered.count < words {
        guard left > 0 else { return nil }
        left -= 1
        if let word = draw(machine) { gathered.append(word) } else { machine.advanceCounter(by: 100) }
      }
      return gathered
    }
    machine.run(cpu: 0) {
      let words = seed(8, attempts: 64)
      XCTAssertEqual(words?.count, 8)
      XCTAssertGreaterThan(machine.entropyUnderflowCount, 0)

      machine.failEntropySource()
      let underflows = machine.entropyUnderflowCount
      XCTAssertNil(seed(1, attempts: 64))
      machine.advanceCounter(by: 1_000_000)
      XCTAssertNil(draw(machine), "a failed source does not come back")
      XCTAssertEqual(machine.entropyUnderflowCount, underflows, "not the transient failure")
      XCTAssertNotNil(machine.entropySource, "the feature registers still report it")
    }
    // The next boot's processors have their source again.
    XCTAssertTrue(machine.reset(.warm))
    let next = try XCTUnwrap(HostedMachine(cpuCount: 1, resetDomain: domain))
    next.run(cpu: 0) { XCTAssertNotNil(draw(next)) }

    // Processors without the instruction never answer.
    XCTAssertTrue(next.installEntropySource(nil))
    XCTAssertNil(next.entropySource)
    next.run(cpu: 0) { XCTAssertNil(draw(next)) }
    XCTAssertEqual(next.entropyUnderflowCount, 0)
  }

  func testCPUsDrawingAtOnceNeverGetMoreThanWasMade() throws {
    let cpus = 4
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, counter: .manual(start: 0)))
    XCTAssertTrue(
      machine.installEntropySource(HostedEntropySource(capacityWords: 1_000, refillTicksPerWord: 1 << 40)))
    let got = KernelAtomicUInt64(0)
    let done = DispatchSemaphore(value: 0)
    for cpu in 0..<cpus {
      Thread.detachNewThread {
        machine.run(cpu: cpu) {
          for _ in 0..<1_000 where draw(machine) != nil { _ = got.wrappingAddSeqCst(1) }
        }
        done.signal()
      }
    }
    for _ in 0..<cpus { done.wait() }
    XCTAssertEqual(got.loadSeqCst(), 1_000)
    XCTAssertEqual(machine.entropyWordCount, 1_000)
    XCTAssertEqual(machine.entropyUnderflowCount, 3_000)
  }

  func testAFillTakesEveryWordInOrder() {
    var source = EntropyScript(steps: [.word(7), .word(8), .word(9)])
    var health = HostedEntropyHealth()
    var words = InlineArray<3, UInt64>(repeating: 0)
    XCTAssertEqual(hostedFillEntropyWords(&words, from: &source, health: &health, draws: 3), .filled)
    XCTAssertEqual(words[0], 7)
    XCTAssertEqual(words[1], 8)
    XCTAssertEqual(words[2], 9)
    XCTAssertEqual(source.draws, 3)
  }

  func testABusySourceIsRetriedOnlyWithinTheDrawBound() {
    var source = EntropyScript(steps: [.busy, .word(1), .busy, .busy, .word(2)])
    var health = HostedEntropyHealth()
    var words = InlineArray<2, UInt64>(repeating: 0)
    XCTAssertEqual(hostedFillEntropyWords(&words, from: &source, health: &health, draws: 5), .filled)
    XCTAssertEqual(words[0], 1)
    XCTAssertEqual(words[1], 2)

    source = EntropyScript(steps: [.word(5), .busy, .busy, .busy])
    health = HostedEntropyHealth()
    words = InlineArray<2, UInt64>(repeating: 0xffff)
    XCTAssertEqual(hostedFillEntropyWords(&words, from: &source, health: &health, draws: 4), .starved)
    XCTAssertEqual(words[0], 0)
    XCTAssertEqual(words[1], 0, "no partial seed leaves a starved fill")
    XCTAssertEqual(source.draws, 4)
    XCTAssertFalse(health.failed, "starving is transient")
    XCTAssertEqual(hostedFillEntropyWords(&words, from: &source, health: &health, draws: 2), .filled)
    XCTAssertNotEqual(words[0], 0)
    XCTAssertNotEqual(words[1], 0)
    XCTAssertNotEqual(words[0], words[1])
  }

  func testNoDrawsAllowedFillsNothing() {
    var source = EntropyScript(steps: [])
    var health = HostedEntropyHealth()
    var words = InlineArray<1, UInt64>(repeating: 3)
    XCTAssertEqual(hostedFillEntropyWords(&words, from: &source, health: &health, draws: 0), .starved)
    XCTAssertEqual(words[0], 0)
    XCTAssertEqual(source.draws, 0)
  }

  func testAStuckSourceFailsItsHealthTestForGood() {
    var source = EntropyScript(steps: [.word(42), .word(42), .word(43), .word(44)])
    var health = HostedEntropyHealth()
    var words = InlineArray<4, UInt64>(repeating: 0)
    XCTAssertEqual(hostedFillEntropyWords(&words, from: &source, health: &health, draws: 16), .failed)
    XCTAssertTrue(health.failed)
    for index in 0..<4 { XCTAssertEqual(words[index], 0) }
    let drawsSoFar = source.draws
    XCTAssertEqual(hostedFillEntropyWords(&words, from: &source, health: &health, draws: 16), .failed)
    XCTAssertEqual(source.draws, drawsSoFar, "a failed source is not asked again")
  }

  func testARepeatAcrossTwoFillsIsCaught() {
    var source = EntropyScript(steps: [.word(1), .word(9), .word(9)])
    var health = HostedEntropyHealth()
    var first = InlineArray<2, UInt64>(repeating: 0)
    var second = InlineArray<1, UInt64>(repeating: 0)
    XCTAssertEqual(hostedFillEntropyWords(&first, from: &source, health: &health, draws: 2), .filled)
    XCTAssertEqual(hostedFillEntropyWords(&second, from: &source, health: &health, draws: 1), .failed)
    XCTAssertEqual(second[0], 0)
  }

  func testASourceFailureFailsTheFillAndLatches() {
    var source = EntropyScript(steps: [.word(1), .failed])
    var health = HostedEntropyHealth()
    var words = InlineArray<2, UInt64>(repeating: 0)
    XCTAssertEqual(hostedFillEntropyWords(&words, from: &source, health: &health, draws: 8), .failed)
    XCTAssertEqual(words[0], 0)
    XCTAssertTrue(health.failed)
  }

  /// The machine's instruction is a word source for the fill: construction
  /// draws nothing, a dry conditioner is transient, and a failed source is
  /// not mistaken for one that may recover.
  func testMachineEntropySourceFillsAndReportsFailure() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    XCTAssertTrue(machine.installEntropySource(HostedEntropySource(capacityWords: 2, refillTicksPerWord: 100)))
    var outside = try XCTUnwrap(HostedMachineEntropy(machine: machine))
    XCTAssertEqual(outside.draw(), .failed, "a draw with no CPU is a composition failure")
    XCTAssertEqual(machine.entropyWordCount, 0, "construction draws nothing")

    try machine.run(cpu: 0) {
      var source = try XCTUnwrap(HostedMachineEntropy(machine: machine))
      var health = HostedEntropyHealth()
      var words = InlineArray<2, UInt64>(repeating: 0)
      XCTAssertEqual(hostedFillEntropyWords(&words, from: &source, health: &health, draws: 2), .filled)
      XCTAssertNotEqual(words[0], words[1])
      XCTAssertEqual(machine.entropyWordCount, 2)

      var one = InlineArray<1, UInt64>(repeating: 9)
      XCTAssertEqual(hostedFillEntropyWords(&one, from: &source, health: &health, draws: 1), .starved)
      XCTAssertEqual(one[0], 0)
      machine.advanceCounter(by: 100)
      XCTAssertEqual(hostedFillEntropyWords(&one, from: &source, health: &health, draws: 1), .filled)

      machine.failEntropySource()
      XCTAssertEqual(source.draw(), .failed)
      let attempts = machine.entropyWordCount
      XCTAssertEqual(hostedFillEntropyWords(&one, from: &source, health: &health, draws: 8), .failed)
      XCTAssertEqual(machine.entropyWordCount, attempts, "a failed source is not drawn again")
    }

    XCTAssertTrue(machine.installEntropySource(nil))
    XCTAssertNil(HostedMachineEntropy(machine: machine))
  }

}
