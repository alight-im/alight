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

  /// The uncontended fast read must stay a sequence read even as the retry
  /// bound varies; fallback is an exception after writer losses.
  func testUncontendedReadBenchmark() {
    let lock = KernelBoundedSeqLock()
    var payload = 1
    measure {
      for _ in 0..<20_000 {
        let read = lock.read(retryLimit: 1) { payload }
        payload = read.value
      }
    }
  }
}
