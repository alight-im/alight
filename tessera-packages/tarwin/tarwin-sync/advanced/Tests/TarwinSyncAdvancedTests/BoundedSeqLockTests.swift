import Dispatch
import Synchronization
import XCTest

import TarwinSync
@testable import TarwinSyncAdvanced

private struct BoundedScopedSeqWriteFailure: Error {}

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

  /// Scoped interrupt writing pairs the same begin/end ticket across the
  /// body: masking precedes admission, mutation happens inside the odd/even
  /// publication section, and exact restoration follows gate release.
  func testScopedInterruptWriterWrapsBodyInExactTokenInterval() {
    let lock = KernelBoundedSeqLock()
    var events: [String] = []
    let value = lock.withWriteInterrupts(
      mask: {
        events.append("mask")
        return 133
      },
      restore: { events.append("restore:\($0)") }
    ) {
      events.append("body")
      return 24
    }
    XCTAssertEqual(value, 24)
    XCTAssertEqual(events, ["mask", "body", "restore:133"])
    XCTAssertEqual(lock.rawSequence(), 2)
  }

  /// The scoped form's defer edge is part of the writer contract rather than
  /// a success-only convenience: a throwing payload body still publishes the
  /// even sequence, releases the writer gate and restores the exact token.
  func testScopedInterruptWriterRestoresExactTokenWhenBodyThrows() {
    enum Failure: Error { case payload }
    let lock = KernelBoundedSeqLock()
    var events: [String] = []

    XCTAssertThrowsError(
      try lock.withWriteInterrupts(
        mask: {
          events.append("mask")
          return 134
        },
        restore: { events.append("restore:\($0)") }
      ) {
        events.append("body")
        throw Failure.payload
      }
    ) { error in
      guard case Failure.payload = error else {
        XCTFail("unexpected error \(error)")
        return
      }
    }
    XCTAssertEqual(events, ["mask", "body", "restore:134"])
    XCTAssertEqual(lock.rawSequence(), 2)
  }

  /// A successful scoped try write performs the same complete odd/even
  /// publication as the blocking writer while leaving the gate available for
  /// the next admission.
  func testScopedTryWritePublishesExactlyOneGeneration() {
    let lock = KernelBoundedSeqLock()
    let result: KernelSeqScopedTryWriteResult<Int> = lock.withTryWrite { 31 }
    guard case .completed(let value) = consume result else {
      return XCTFail("uncontended bounded scoped try write did not complete")
    }
    XCTAssertEqual(value, 31)
    XCTAssertEqual(lock.rawSequence(), 2)
    XCTAssertTrue(lock.tryWriteBegin())
    lock.writeEnd()
    XCTAssertEqual(lock.rawSequence(), 4)
  }

  /// Writer contention is exact non-mutation: the attempt consumes no ticket,
  /// adds no odd publication and runs no body beside the owner's section.
  func testScopedTryWriteContentionRunsNoBodyAndPublishesNothing() {
    let lock = KernelBoundedSeqLock()
    lock.writeBegin()

    var bodyRuns = 0
    let result: KernelSeqScopedTryWriteResult<Int> = lock.withTryWrite {
      bodyRuns += 1
      return 1
    }
    guard case .contended = consume result else {
      return XCTFail("contended bounded scoped try write was not exact refusal evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertFalse(lock.tryWriteBegin())
    XCTAssertEqual(lock.rawSequence(), 1)

    lock.writeEnd()
    XCTAssertEqual(lock.rawSequence(), 2)
  }

  /// A bounded reader's writer-exclusion fallback holds the same ticket gate.
  /// Nonblocking writer admission therefore refuses it exactly rather than
  /// publishing concurrently with the terminal locked copy.
  func testTryWriteRefusesReaderExclusionFallbackWithoutMutation() {
    let shared = SharedPair()
    var bodyRuns = 0
    let result: KernelSeqScopedTryWriteResult<Int> = shared.lock.withReaderExclusion {
      shared.lock.withTryWrite {
        bodyRuns += 1
        return 3
      }
    }
    guard case .contended = consume result else {
      return XCTFail("reader fallback did not refuse nonblocking writer admission")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(shared.lock.rawSequence(), 0)
  }

  /// The scoped defer edge is part of nonblocking writer ownership too: a
  /// throwing payload body still publishes even and releases the gate before
  /// its error escapes.
  func testScopedTryWriteThrowStillPublishesEvenAndReleases() {
    let lock = KernelBoundedSeqLock()
    do {
      let throwing: KernelSeqScopedTryWriteResult<Int> = try lock.withTryWrite { () -> Int in
        throw BoundedScopedSeqWriteFailure()
      }
      _ = consume throwing
      XCTFail("throwing bounded scoped try write returned normally")
    } catch {
      XCTAssertTrue(error is BoundedScopedSeqWriteFailure)
    }
    XCTAssertEqual(lock.rawSequence(), 2)
    XCTAssertTrue(lock.tryWriteBegin())
    lock.writeEnd()
  }

  /// Interrupt-safe try success keeps the architecture mask across the same
  /// writer body as the blocking interrupt form; contention restores before
  /// returning and runs no body.
  func testScopedTryWriteInterruptsOrdersMaskBodyAndRestore() {
    let lock = KernelBoundedSeqLock()
    var events: [String] = []
    let result: KernelSeqScopedTryWriteResult<Int> = lock.withTryWriteInterrupts(
      mask: {
        events.append("mask")
        return 140
      },
      restore: { events.append("restore:\($0)") }
    ) {
      events.append("body")
      return 6
    }
    guard case .completed(let value) = consume result else {
      return XCTFail("uncontended bounded interrupt scoped try write did not complete")
    }
    XCTAssertEqual(value, 6)
    XCTAssertEqual(events, ["mask", "body", "restore:140"])
    XCTAssertEqual(lock.rawSequence(), 2)

    lock.writeBegin()
    events.removeAll()
    let refusal: KernelSeqScopedTryWriteResult<Int> = lock.withTryWriteInterrupts(
      mask: {
        events.append("mask")
        return 141
      },
      restore: { events.append("restore:\($0)") }
    ) {
      events.append("refused-body")
      return 7
    }
    guard case .contended = consume refusal else {
      return XCTFail("contended bounded interrupt scoped try write was not exact refusal evidence")
    }
    XCTAssertEqual(events, ["mask", "restore:141"])
    XCTAssertEqual(lock.rawSequence() & 1, 1)
    lock.writeEnd()
    XCTAssertEqual(lock.rawSequence() & 1, 0)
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

  /// Writer and reader-fallback gates share the same shaped waiting edge:
  /// immediate ownership never pays the hint, a waiter behind an owner does,
  /// and the gate still serializes the fallback copy against publication.
  func testShapedWriterAndReaderExclusionPauseOnlyBehindOwner() {
    let shared = SharedPair()
    let immediatePauses = Atomic<Int>(0)
    shared.lock.writeBegin(pause: {
      immediatePauses.wrappingAdd(1, ordering: .sequentiallyConsistent)
    })
    XCTAssertEqual(immediatePauses.load(ordering: .sequentiallyConsistent), 0)

    let waitingPauses = Atomic<Int>(0)
    let copied = Atomic<Bool>(false)
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global().async {
      defer { group.leave() }
      let read = shared.lock.read(
        retryLimit: 0,
        gatePause: {
          waitingPauses.wrappingAdd(1, ordering: .sequentiallyConsistent)
        },
        copy: {
          shared.first.load(ordering: .acquiring)
        })
      XCTAssertEqual(read.value, 0)
      XCTAssertEqual(read.path, .locked)
      copied.store(true, ordering: .sequentiallyConsistent)
    }

    let deadline = Date().addingTimeInterval(2)
    while waitingPauses.load(ordering: .sequentiallyConsistent) == 0, Date() < deadline {}
    XCTAssertGreaterThan(waitingPauses.load(ordering: .sequentiallyConsistent), 0)
    XCTAssertFalse(copied.load(ordering: .sequentiallyConsistent))
    shared.lock.writeEnd()
    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertTrue(copied.load(ordering: .sequentiallyConsistent))
  }

  /// The shaped interrupt forms preserve exact token pairing while immediate
  /// acquisition still never invokes the architecture hint.
  func testShapedInterruptFormsPairExactTokenAndDoNotPauseImmediately() {
    let lock = KernelBoundedSeqLock()
    let pauses = Atomic<Int>(0)
    var events: [String] = []
    let ticket = lock.writeBeginInterrupts(
      mask: {
        events.append("mask")
        return 121
      },
      pause: {
        pauses.wrappingAdd(1, ordering: .sequentiallyConsistent)
      })
    lock.writeEndInterrupts(ticket) { events.append("restore:\($0)") }
    XCTAssertEqual(events, ["mask", "restore:121"])
    XCTAssertEqual(pauses.load(ordering: .sequentiallyConsistent), 0)
    XCTAssertEqual(lock.rawSequence(), 2)

    var readerEvents: [String] = []
    let value = lock.withReaderExclusionInterrupts(
      mask: {
        readerEvents.append("mask")
        return 122
      },
      pause: {
        pauses.wrappingAdd(1, ordering: .sequentiallyConsistent)
      },
      restore: { readerEvents.append("restore:\($0)") }
    ) { 8 }
    XCTAssertEqual(value, 8)
    XCTAssertEqual(readerEvents, ["mask", "restore:122"])
    XCTAssertEqual(pauses.load(ordering: .sequentiallyConsistent), 0)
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

  /// Uncontended scoped try turnover is the bounded seqlock's nonblocking
  /// writer hot path: one empty-ticket admission, the odd/even publication
  /// pair and release, with no retry loop or fallback-reader interaction.
  func testScopedTryWriteUncontendedTurnoverBenchmark() {
    var lock = KernelBoundedSeqLock()
    var sections = 0
    var failed = false
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for _ in 0..<1_024 {
          let section: KernelSeqScopedTryWriteResult<Void> =
            lockPointer.pointee.withTryWrite {}
          guard case .completed = consume section else {
            failed = true
            continue
          }
          sections &+= 1
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertEqual(lock.rawSequence() & 1, 0)
  }
}
