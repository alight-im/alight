import Dispatch
import Synchronization
import XCTest

@testable import TarwinSyncAdvanced

final class BoundedSeqLockTests: XCTestCase {
  func testUncontendedReadUsesSequencePath() {
    let lock = KernelBoundedSeqLock()
    var payload = 10
    lock.withWrite { payload = 20 }
    let read = lock.read(retryLimit: 4) { payload }
    XCTAssertEqual(read.value, 20)
    XCTAssertEqual(read.path, .sequence)
    XCTAssertEqual(read.retries, 0)
    XCTAssertEqual(lock.rawSequence() & 1, 0)
  }

  func testZeroRetryLimitChoosesLockedFallback() {
    let lock = KernelBoundedSeqLock()
    let read = lock.read(retryLimit: 0) { 42 }
    XCTAssertEqual(read.value, 42)
    XCTAssertEqual(read.path, .locked)
    XCTAssertEqual(read.retries, 0)
  }

  func testProbeReportsUnstableWhileWriterPublishes() {
    let lock = KernelBoundedSeqLock()
    lock.writeBegin()
    defer { lock.writeEnd() }
    switch lock.probe(retryLimit: 3, copy: { 1 }) {
    case .read: XCTFail("read completed inside a writer publication")
    case .unstable(let retries): XCTAssertEqual(retries, 3)
    }
  }

  private final class SharedPair: @unchecked Sendable {
    let lock = KernelBoundedSeqLock()
    let first = Atomic<UInt64>(0)
    let second = Atomic<UInt64>(0)
    let stop = Atomic<Bool>(false)
    let failures = Atomic<Int>(0)
  }

  /// Readers copying two independently atomic words must still see them as a
  /// consistent pair: the sequence protocol, not the individual word atomicity,
  /// is what rules out a snapshot halfway through a write.
  func testConcurrentWriterNeverYieldsTornPair() {
    let shared = SharedPair()
    let group = DispatchGroup()
    DispatchQueue.global().async(group: group) {
      var value: UInt64 = 0
      while !shared.stop.load(ordering: .acquiring) {
        value &+= 1
        shared.lock.withWrite {
          shared.first.store(value, ordering: .releasing)
          shared.second.store(value, ordering: .releasing)
        }
      }
    }

    DispatchQueue.concurrentPerform(iterations: 4) { _ in
      for _ in 0..<20_000 {
        let read = shared.lock.read(retryLimit: 2) {
          let a = shared.first.load(ordering: .acquiring)
          let b = shared.second.load(ordering: .acquiring)
          return (a, b)
        }
        if read.value.0 != read.value.1 { shared.failures.wrappingAdd(1, ordering: .relaxed) }
      }
    }
    shared.stop.store(true, ordering: .releasing)
    group.wait()
    XCTAssertEqual(shared.failures.load(ordering: .relaxed), 0)
  }

  func testRetryBackoffGrowsToCallerCapAndResets() {
    var backoff = SeqLockRetryBackoff(maximumInvocations: 4)
    var pauses: [UInt32] = []
    for _ in 0..<5 { backoff.pause { pauses.append($0) } }
    XCTAssertEqual(pauses, [1, 2, 4, 4, 4])
    backoff.reset()
    backoff.pause { pauses.append($0) }
    XCTAssertEqual(pauses.last, 1)
  }

  func testRetryBackoffSaturatesWithoutIntegerOverflow() {
    var backoff = SeqLockRetryBackoff(maximumInvocations: UInt32.max)
    backoff.pause { _ in }
    for _ in 0..<31 { backoff.pause { _ in } }
    XCTAssertEqual(backoff.invocations, UInt32.max)
    backoff.pause { _ in }
    XCTAssertEqual(backoff.invocations, UInt32.max)
  }

  func testBackoffProbePausesOnlyBetweenLosses() {
    let lock = KernelBoundedSeqLock()
    lock.writeBegin()
    defer { lock.writeEnd() }
    var pauses: [UInt32] = []
    switch lock.probe(
      retryLimit: 4, backoff: 4,
      pause: { pauses.append($0) }, copy: { 1 })
    {
    case .read: XCTFail("read completed inside a writer publication")
    case .unstable(let retries): XCTAssertEqual(retries, 4)
    }
    // There is no pause after the final loss: the operation leaves the retry
    // loop immediately rather than delaying its fallback/reporting edge.
    XCTAssertEqual(pauses, [1, 2, 4])
  }

  func testUncontendedBackoffReadNeverPauses() {
    let lock = KernelBoundedSeqLock()
    var pauses = 0
    let read = lock.read(
      retryLimit: 3, backoff: 2,
      pause: { _ in pauses += 1 }, copy: { 9 })
    XCTAssertEqual(read.path, .sequence)
    XCTAssertEqual(read.value, 9)
    XCTAssertEqual(pauses, 0)
  }

  /// Interrupt writer entry composes the caller's mask token with the same
  /// sequence publication protocol.
  func testInterruptMaskingWriterEntryUsesCallerToken() {
    let lock = KernelBoundedSeqLock()
    var masked = false
    var restored: UInt64?
    let ticket = lock.writeBeginInterrupts {
      masked = true
      return UInt64(99)
    }
    XCTAssertTrue(masked)
    lock.writeEndInterrupts(ticket) { restored = $0 }
    XCTAssertEqual(restored, 99)
    XCTAssertEqual(lock.rawSequence(), 2)
  }

  /// The interrupt-safe reader fallback masks before taking the writer gate
  /// and restores the caller's exact token after the bounded copy. This is
  /// the edge that prevents an interrupt on the same CPU from spinning on a
  /// gate held by the lower-priority context it interrupted.
  func testInterruptMaskingReaderExclusionWrapsCopy() {
    let lock = KernelBoundedSeqLock()
    var events: [String] = []
    let value = lock.withReaderExclusionInterrupts(
      mask: {
        events.append("mask")
        return 77
      },
      restore: { events.append("restore:\($0)") }
    ) {
      events.append("copy")
      return 42
    }
    XCTAssertEqual(value, 42)
    XCTAssertEqual(events, ["mask", "copy", "restore:77"])
  }

  /// A bounded read that exhausts its retry budget uses the interrupt-safe
  /// fallback rather than taking the writer gate unmasked.
  func testInterruptReadFallbackMasksOnlyAfterRetryExhaustion() {
    let lock = KernelBoundedSeqLock()
    var events: [String] = []
    let read = lock.readInterrupts(
      retryLimit: 0,
      mask: {
        events.append("mask")
        return 55
      },
      restore: { events.append("restore:\($0)") },
      copy: {
        events.append("copy")
        return 9
      })
    XCTAssertEqual(read.value, 9)
    XCTAssertEqual(read.path, .locked)
    XCTAssertEqual(read.retries, 0)
    XCTAssertEqual(events, ["mask", "copy", "restore:55"])
  }

  /// The sequence fast path never pays for interrupt masking: it takes no
  /// writer gate and can safely retry if a writer races it.
  func testInterruptReadSequencePathDoesNotMask() {
    let lock = KernelBoundedSeqLock()
    let read = lock.readInterrupts(
      retryLimit: 1,
      mask: {
        XCTFail("sequence read masked interrupts")
        return 0
      },
      restore: { _ in XCTFail("sequence read restored interrupts") },
      copy: { 12 })
    XCTAssertEqual(read.value, 12)
    XCTAssertEqual(read.path, .sequence)
    XCTAssertEqual(read.retries, 0)
  }

  /// The backoff interrupt form keeps the same distinction: pauses belong to
  /// lost sequence attempts outside the gate, while masking belongs only to
  /// the terminal writer-excluding copy.
  func testInterruptBackoffReadSequencePathDoesNotMaskOrPause() {
    let lock = KernelBoundedSeqLock()
    let read = lock.readInterrupts(
      retryLimit: 1, backoff: 1,
      pause: { _ in XCTFail("uncontended read paused") },
      mask: {
        XCTFail("sequence read masked interrupts")
        return 0
      },
      restore: { _ in XCTFail("sequence read restored interrupts") },
      copy: { 13 })
    XCTAssertEqual(read.value, 13)
    XCTAssertEqual(read.path, .sequence)
    XCTAssertEqual(read.retries, 0)
  }

  /// The uncontended fast read must stay a sequence read even as the retry
  /// bound varies; fallback is an exception after writer losses.
  func testUncontendedReadBenchmark() {
    var lock = KernelBoundedSeqLock()
    var payload = 1
    // `measure` escapes its closure, so capture a copyable pointer to the
    // noncopyable lock rather than the lock itself.
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for _ in 0..<20_000 {
          let read = lockPointer.pointee.read(retryLimit: 1) { payload }
          payload = read.value
        }
      }
    }
  }

  /// Supplying a backoff port must not cost the uncontended reader anything:
  /// no pause closure runs unless a sequence attempt has already been lost.
  func testUncontendedBackoffReadBenchmark() {
    var lock = KernelBoundedSeqLock()
    var payload = 1
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for _ in 0..<20_000 {
          let read = lockPointer.pointee.read(
            retryLimit: 1, backoff: 1,
            pause: { _ in XCTFail("uncontended read paused") }, copy: { payload })
          payload = read.value
        }
      }
    }
  }
}
