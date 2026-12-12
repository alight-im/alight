import Dispatch
import Foundation
import Synchronization
import TarwinSyncAdvanced
import TarwinSyncHosted
import XCTest

private struct HostedSeqPair: Equatable, Sendable {
  var first: UInt64
  var second: UInt64
}

private struct HostedSeqNonEquatablePayload: Sendable {
  var value: Int
}

private final class HostedSeqShared: @unchecked Sendable {
  let owner: HostedBoundedSeqLock<HostedSeqPair>
  let stop = Atomic<Bool>(false)
  let failures = Atomic<Int>(0)

  init() {
    owner = HostedBoundedSeqLock(HostedSeqPair(first: 0, second: 0))
  }
}

final class HostedSeqLockOwnerTests: XCTestCase {
  /// The owner composes the primitive and one pinned payload cell: mutation
  /// is serialized publication, projection runs inside read validation and
  /// replacement observes the exact completed value.
  func testSeqLockOwnerMutatesProjectsAndReplacesPinnedPayload() {
    let owner = HostedSeqLock(HostedSeqPair(first: 2, second: 4))

    XCTAssertEqual(owner.read(), HostedSeqPair(first: 2, second: 4))
    XCTAssertEqual(owner.read(copy: { $0.first + $0.second }), 6)

    owner.write {
      $0.first = 8
      $0.second = 10
    }
    XCTAssertEqual(owner.read(copy: { $0.second }), 10)

    owner.replace(with: HostedSeqPair(first: 20, second: 22))
    XCTAssertEqual(owner.read(), HostedSeqPair(first: 20, second: 22))
  }

  /// Neither payload equality nor projection equality is part of sequence
  /// validation. The hosted ordinary owner therefore hosts a copyable
  /// non-`Equatable` payload and returns a non-`Equatable` projection exactly
  /// as copied evidence.
  func testSeqLockOwnerDoesNotRequireEquatablePayloadOrProjection() {
    let owner = HostedSeqLock(HostedSeqNonEquatablePayload(value: 6))
    XCTAssertEqual(owner.read().value, 6)
    owner.write { $0.value = 9 }
    let projection = owner.read(copy: { HostedSeqNonEquatablePayload(value: $0.value * 2) })
    XCTAssertEqual(projection.value, 18)
  }

  /// Interrupt-safe payload mutation keeps the architecture token and the
  /// payload mutation inside one exact mask/restore interval.
  func testSeqLockInterruptMutationPairsExactMaskTokenAroundPayloadAccess() {
    let owner = HostedSeqLock(0)
    var events: [String] = []

    owner.writeInterrupts(
      mask: {
        events.append("mask")
        return 91
      },
      restore: { events.append("restore:\($0)") }
    ) {
      events.append("mutate")
      $0 = 42
    }

    XCTAssertEqual(events, ["mask", "mutate", "restore:91"])
    XCTAssertEqual(owner.read(), 42)
  }

  /// Immediate writer ownership must not pay a caller-shaped pause. The
  /// forwarding boundary preserves the primitive's exact fast-path silence.
  func testSeqLockShapedImmediateWriteDoesNotPause() {
    let owner = HostedSeqLock(1)
    var pauses = 0
    owner.write(pause: { pauses += 1 }) { $0 = 2 }
    XCTAssertEqual(pauses, 0)
    XCTAssertEqual(owner.read(), 2)
  }

  /// Bounded reads expose the primitive's path evidence rather than hiding
  /// whether the sequence protocol or the starvation fallback completed the
  /// payload copy.
  func testBoundedOwnerReportsSequenceAndLockedReadPaths() {
    let owner = HostedBoundedSeqLock(HostedSeqPair(first: 3, second: 5))

    let sequence = owner.read(retryLimit: 4)
    XCTAssertEqual(sequence.value, HostedSeqPair(first: 3, second: 5))
    XCTAssertEqual(sequence.path, .sequence)
    XCTAssertEqual(sequence.retries, 0)

    owner.replace(with: HostedSeqPair(first: 6, second: 8))
    let locked = owner.read(retryLimit: 0)
    XCTAssertEqual(locked.value, HostedSeqPair(first: 6, second: 8))
    XCTAssertEqual(locked.path, .locked)
    XCTAssertEqual(locked.retries, 0)
  }

  /// Projection copies are inside the same validation window as whole-payload
  /// copies, while an uncontended backoff read pays neither retry backoff nor
  /// writer-gate relaxation.
  func testBoundedProjectionFastPathDoesNotPauseOrEnterGate() {
    let owner = HostedBoundedSeqLock(HostedSeqPair(first: 7, second: 9))
    var backoffPauses = 0
    var gatePauses = 0

    let read = owner.read(
      retryLimit: 2,
      backoff: 2,
      pause: { _ in backoffPauses += 1 },
      gatePause: { gatePauses += 1 }
    ) {
      $0.first * $0.second
    }

    XCTAssertEqual(read.value, 63)
    XCTAssertEqual(read.path, .sequence)
    XCTAssertEqual(backoffPauses, 0)
    XCTAssertEqual(gatePauses, 0)
  }

  /// A probe remains fallback-free at the hosted payload boundary: while the
  /// writer sequence is odd it reports exact retry exhaustion rather than
  /// taking the writer gate or manufacturing a snapshot.
  func testBoundedProbeReportsUnstableDuringWriterPublication() {
    let owner = HostedBoundedSeqLock(1)
    owner.lock.writeBegin()
    defer { owner.lock.writeEnd() }

    switch owner.probe(retryLimit: 3) {
    case .read:
      XCTFail("probe copied during a writer publication")
    case .unstable(let retries):
      XCTAssertEqual(retries, 3)
    }
  }

  /// Retry backoff belongs only between losing sequence attempts. The final
  /// loss is reported immediately rather than delayed by one more pause.
  func testBoundedBackoffProbePausesOnlyBetweenLosses() {
    let owner = HostedBoundedSeqLock(1)
    owner.lock.writeBegin()
    defer { owner.lock.writeEnd() }
    var pauses: [UInt32] = []

    switch owner.probe(
      retryLimit: 4,
      backoff: 4,
      pause: { pauses.append($0) }
    ) {
    case .read:
      XCTFail("probe copied during a writer publication")
    case .unstable(let retries):
      XCTAssertEqual(retries, 4)
    }
    XCTAssertEqual(pauses, [1, 2, 4])
  }

  /// Interrupt masking is terminal-fallback-only at the owner boundary. A
  /// zero retry limit chooses the fallback immediately and the payload copy
  /// sits inside the exact token interval.
  func testBoundedInterruptReadFallbackMasksExactlyAroundPayloadCopy() {
    let owner = HostedBoundedSeqLock(11)
    var events: [String] = []

    let read = owner.readInterrupts(
      retryLimit: 0,
      mask: {
        events.append("mask")
        return 55
      },
      restore: { events.append("restore:\($0)") }
    ) {
      events.append("copy")
      return $0
    }

    XCTAssertEqual(read.value, 11)
    XCTAssertEqual(read.path, .locked)
    XCTAssertEqual(events, ["mask", "copy", "restore:55"])
  }

  /// The interrupt fast path is the same lock-free sequence path as the
  /// primitive: no mask, restore, sequence-loss pause or gate pause is paid
  /// when no writer invalidates the read.
  func testBoundedInterruptFastPathDoesNotMaskOrPause() {
    let owner = HostedBoundedSeqLock(12)

    let read = owner.readInterrupts(
      retryLimit: 1,
      backoff: 1,
      pause: { _ in XCTFail("fast path paused") },
      gatePause: { XCTFail("fast path entered the writer gate") },
      mask: {
        XCTFail("fast path masked interrupts")
        return 0
      },
      restore: { _ in XCTFail("fast path restored interrupts") }
    ) { $0 }

    XCTAssertEqual(read.value, 12)
    XCTAssertEqual(read.path, .sequence)
    XCTAssertEqual(read.retries, 0)
  }

  /// Interrupt-safe mutation of the bounded owner preserves the primitive's
  /// exact token interval while changing the pinned payload.
  func testBoundedInterruptMutationPairsExactToken() {
    let owner = HostedBoundedSeqLock(0)
    var events: [String] = []

    owner.writeInterrupts(
      mask: {
        events.append("mask")
        return 77
      },
      restore: { events.append("restore:\($0)") }
    ) {
      events.append("mutate")
      $0 = 19
    }

    XCTAssertEqual(events, ["mask", "mutate", "restore:77"])
    XCTAssertEqual(owner.read(retryLimit: 2).value, 19)
  }

  /// Readers copying the complete owned payload must never observe the first
  /// field of one writer generation beside the second field of another. The
  /// test uses a continuously racing writer so torn nonatomic payload storage
  /// would be observable independently of the independently correct integer
  /// writes.
  func testBoundedOwnerConcurrentReadersNeverObserveTornPayloadPair() {
    let shared = HostedSeqShared()
    let group = DispatchGroup()

    DispatchQueue.global().async(group: group) {
      var value: UInt64 = 0
      while !shared.stop.load(ordering: .acquiring) {
        value &+= 1
        shared.owner.write {
          // Deliberately publish the two fields as separate in-place payload
          // writes. Only the sequence protocol groups them into one snapshot.
          $0.first = value
          $0.second = value
        }
      }
    }

    DispatchQueue.concurrentPerform(iterations: 4) { _ in
      for _ in 0..<8_000 {
        let read = shared.owner.read(retryLimit: 2)
        if read.value.first != read.value.second {
          shared.failures.wrappingAdd(1, ordering: .relaxed)
        }
      }
    }

    shared.stop.store(true, ordering: .releasing)
    XCTAssertEqual(group.wait(timeout: .now() + 3), .success)
    XCTAssertEqual(shared.failures.load(ordering: .relaxed), 0)
  }
}
