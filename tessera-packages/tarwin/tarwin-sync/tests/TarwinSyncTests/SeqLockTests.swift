import Dispatch
import Synchronization
import XCTest

@testable import TarwinSync

private struct ScopedSeqWriteFailure: Error {}

/// Seqlock payload fixture. The pair is written non-atomically inside the
/// write section; a reader that observes inequality with a validating
/// sequence is a torn-read failure, while any observation the sequence
/// invalidates is discarded before it is checked.
private final class SeqPayload: @unchecked Sendable {
  let lock = UnsafeMutablePointer<KernelSeqLock>.allocate(capacity: 1)
  var first: UInt64 = 0
  var second: UInt64 = 0

  init() {
    lock.initialize(to: KernelSeqLock())
  }

  deinit {
    lock.deinitialize(count: 1)
    lock.deallocate()
  }
}

final class SeqLockTests: XCTestCase {
  /// Readers racing writers must never validate a torn payload. Writers
  /// publish a pair whose halves are always equal inside the write section;
  /// every reader observation that passes sequence validation must show
  /// equal halves, however the unsynchronized copies themselves land.
  func testConcurrentReadersNeverValidateATornPayload() {
    let payload = SeqPayload()
    let writers = 2
    let readers = 4
    let rounds = 20_000
    let group = DispatchGroup()
    let torn = AtomicFlagBox()

    for _ in 0..<writers {
      DispatchQueue.global().async(group: group) {
        for round in 0..<UInt64(rounds) {
          payload.lock.pointee.writeBegin()
          // Deliberately non-atomic and non-adjacent in time: only the
          // sequence protocol makes this publication safe.
          payload.first = round
          payload.second = round
          payload.lock.pointee.writeEnd()
        }
      }
    }
    for _ in 0..<readers {
      DispatchQueue.global().async(group: group) {
        var observed = 0
        while observed < rounds {
          guard let begin = payload.lock.pointee.readBegin() else { continue }
          let first = payload.first
          let second = payload.second
          if payload.lock.pointee.readValidate(begin) {
            if first != second {
              torn.set()
              return
            }
            observed += 1
          }
        }
      }
    }
    group.wait()
    XCTAssertFalse(torn.isSet)
  }

  /// Writers serialize through the integral gate: concurrent increments of a
  /// payload counter inside write sections are never lost, however the
  /// arrivals interleave.
  func testConcurrentWritersSerializeTheirSections() {
    let payload = SeqPayload()
    let writers = 4
    let rounds = 10_000
    let group = DispatchGroup()
    for _ in 0..<writers {
      DispatchQueue.global().async(group: group) {
        for _ in 0..<rounds {
          payload.lock.pointee.writeBegin()
          payload.first += 1
          payload.lock.pointee.writeEnd()
        }
      }
    }
    group.wait()
    XCTAssertEqual(payload.first, UInt64(writers * rounds))
  }

  /// A reader that begins during a write section retries rather than
  /// validating against the pre-write sequence, and a read taken after the
  /// final publication validates exactly.
  func testReaderRetryBoundariesFollowTheWriteSection() {
    let lock = KernelSeqLock()
    guard let before = lock.readBegin() else { return XCTFail("initial sequence odd") }
    lock.writeBegin()
    XCTAssertNil(lock.readBegin())
    XCTAssertFalse(lock.readValidate(before))
    lock.writeEnd()
    guard let after = lock.readBegin() else { return XCTFail("post-write sequence odd") }
    XCTAssertTrue(lock.readValidate(after))
  }

  /// The scoped write form publishes the complete odd/even pair around its
  /// body: a reader sequence taken before the section never validates after
  /// it, and the gate is free for the next writer.
  func testScopedWritePublishesExactlyOneGeneration() {
    let lock = KernelSeqLock()
    guard let before = lock.readBegin() else { return XCTFail("initial sequence odd") }
    lock.withWrite { }
    XCTAssertFalse(lock.readValidate(before))
    guard let after = lock.readBegin() else { return XCTFail("final sequence odd") }
    XCTAssertTrue(lock.readValidate(after))
    lock.writeBegin()
    lock.writeEnd()
  }

  /// A successful scoped try write performs the complete odd/even
  /// publication protocol around its body and leaves the writer gate free.
  func testScopedTryWritePublishesExactlyOneGeneration() {
    let lock = KernelSeqLock()
    guard let before = lock.readBegin() else { return XCTFail("initial sequence odd") }

    let result: KernelSeqScopedTryWriteResult<Int> = lock.withTryWrite { 11 }
    guard case .completed(let value) = consume result else {
      return XCTFail("uncontended scoped try write did not complete")
    }
    XCTAssertEqual(value, 11)
    XCTAssertFalse(lock.readValidate(before))
    guard let after = lock.readBegin() else { return XCTFail("final sequence odd") }
    XCTAssertTrue(lock.readValidate(after))
    XCTAssertTrue(lock.tryWriteBegin())
    lock.writeEnd()
  }

  /// Try contention is exact non-mutation: the running writer's odd sequence
  /// is the only publication, no ticket is stolen for the attempt and no body
  /// runs. After the owner finishes, readers again have an even sequence.
  func testScopedTryWriteContentionRunsNoBodyAndPublishesNothing() {
    let lock = KernelSeqLock()
    lock.writeBegin()

    var bodyRuns = 0
    let result: KernelSeqScopedTryWriteResult<Int> = lock.withTryWrite {
      bodyRuns += 1
      return 1
    }
    guard case .contended = consume result else {
      return XCTFail("contended scoped try write was not exact refusal evidence")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertFalse(lock.tryWriteBegin())
    XCTAssertNil(lock.readBegin())

    lock.writeEnd()
    guard let after = lock.readBegin() else {
      return XCTFail("contended try attempt disturbed the owner's generation")
    }
    XCTAssertTrue(lock.readValidate(after))
  }

  /// A throwing payload body cannot strand the sequence odd or the writer
  /// gate: the scope performs the even publication and release before the
  /// error escapes, exactly as the blocking scoped writer does.
  func testScopedTryWriteThrowStillPublishesEvenAndReleases() {
    let lock = KernelSeqLock()
    guard let before = lock.readBegin() else { return XCTFail("initial sequence odd") }

    do {
      let throwing: KernelSeqScopedTryWriteResult<Int> = try lock.withTryWrite { () -> Int in
        throw ScopedSeqWriteFailure()
      }
      _ = consume throwing
      XCTFail("throwing scoped try write returned normally")
    } catch {
      XCTAssertTrue(error is ScopedSeqWriteFailure)
    }
    XCTAssertFalse(lock.readValidate(before))
    guard let after = lock.readBegin() else { return XCTFail("throwing scoped try write stranded odd") }
    XCTAssertTrue(lock.readValidate(after))
    lock.withWrite { }
  }

  /// Interrupt-safe try success keeps the architecture mask across the same
  /// writer body as the blocking interrupt form; contention restores before
  /// returning and runs no body.
  func testScopedTryWriteInterruptsOrdersMaskBodyAndRestore() {
    let lock = KernelSeqLock()
    var events: [String] = []
    func mask(_ token: UInt64) -> UInt64 {
      events.append("mask")
      return token
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: KernelSeqScopedTryWriteResult<Int> = lock.withTryWriteInterrupts(
      mask: { mask(40) }, restore: restore
    ) {
      events.append("body")
      return 6
    }
    guard case .completed(let value) = consume result else {
      return XCTFail("uncontended interrupt scoped try write did not complete")
    }
    XCTAssertEqual(value, 6)
    XCTAssertEqual(events, ["mask", "body", "restore:40"])

    lock.writeBegin()
    events.removeAll()
    let refusal: KernelSeqScopedTryWriteResult<Int> = lock.withTryWriteInterrupts(
      mask: { mask(41) }, restore: restore
    ) {
      events.append("refused-body")
      return 7
    }
    guard case .contended = consume refusal else {
      return XCTFail("contended interrupt scoped try write was not exact refusal evidence")
    }
    XCTAssertEqual(events, ["mask", "restore:41"])
    lock.writeEnd()
    guard let after = lock.readBegin() else { return XCTFail("final sequence odd") }
    XCTAssertTrue(lock.readValidate(after))
  }

  /// Read snapshots need no equality operation: validation is the sequence
  /// comparison, never a payload comparison, so a non-`Equatable` copied
  /// result is a valid snapshot type.
  func testReadSnapshotDoesNotRequireEquatablePayload() {
    struct Snapshot {
      let first: Int
      let second: Int
    }
    let lock = KernelSeqLock()
    let snapshot = lock.read { Snapshot(first: 4, second: 8) }
    XCTAssertEqual(snapshot.first, 4)
    XCTAssertEqual(snapshot.second, 8)
  }

  /// The shaped writer gate invokes the architecture hint only while an
  /// earlier writer owns the gate; immediate ownership does not pay it, and
  /// the contended writer still publishes exactly one odd/even generation.
  func testShapedWriterPauseRunsOnlyBehindEarlierWriter() {
    let payload = SeqPayload()
    let immediatePauses = Atomic<Int>(0)
    payload.lock.pointee.writeBegin(pause: {
      immediatePauses.wrappingAdd(1, ordering: .sequentiallyConsistent)
    })
    XCTAssertEqual(immediatePauses.load(ordering: .sequentiallyConsistent), 0)

    let waitingPauses = Atomic<Int>(0)
    let secondEntered = Atomic<Bool>(false)
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global().async {
      defer { group.leave() }
      payload.lock.pointee.writeBegin(pause: {
        waitingPauses.wrappingAdd(1, ordering: .sequentiallyConsistent)
      })
      secondEntered.store(true, ordering: .sequentiallyConsistent)
      payload.first = 7
      payload.second = 7
      payload.lock.pointee.writeEnd()
    }

    let deadline = Date().addingTimeInterval(2)
    while waitingPauses.load(ordering: .sequentiallyConsistent) == 0, Date() < deadline {}
    XCTAssertGreaterThan(waitingPauses.load(ordering: .sequentiallyConsistent), 0)
    XCTAssertFalse(secondEntered.load(ordering: .sequentiallyConsistent))
    payload.lock.pointee.writeEnd()
    XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
    XCTAssertTrue(secondEntered.load(ordering: .sequentiallyConsistent))
    XCTAssertEqual(payload.first, payload.second)
  }

  /// Uncontended read turnover is the read-mostly hot path the primitive
  /// exists for: two atomic loads and no gate, so the cost must stay flat
  /// whatever else the machine is doing.
  func testUncontendedReadTurnoverBenchmark() {
    var lock = KernelSeqLock()
    var total = 0
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for _ in 0..<1_024 {
          total &+= lockPointer.pointee.read { 1 }
        }
      }
    }
    XCTAssertGreaterThan(total, 0)
  }

  /// Writer turnover is one gate claim, two ordered sequence stores and one
  /// release per publication. The benchmark keeps the section empty so any
  /// growth in the measurement is the primitive's own cost.
  func testUncontendedWriterTurnoverBenchmark() {
    var lock = KernelSeqLock()
    withUnsafeMutablePointer(to: &lock) { lockPointer in
      measure {
        for _ in 0..<1_024 {
          lockPointer.pointee.writeBegin()
          lockPointer.pointee.writeEnd()
        }
      }
    }
    guard let end = lock.readBegin() else { return XCTFail("final sequence odd") }
    XCTAssertTrue(lock.readValidate(end))
  }

  /// Uncontended scoped try turnover is the nonblocking writer hot path:
  /// one empty-ticket admission, the odd/even publication pair and release,
  /// with no retry loop or compensation edge. The sequence remains even for
  /// every rotation.
  func testScopedTryWriteUncontendedTurnoverBenchmark() {
    var lock = KernelSeqLock()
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
    guard let end = lock.readBegin() else { return XCTFail("final sequence odd") }
    XCTAssertTrue(lock.readValidate(end))
  }
}

/// Minimal sendable flag box for cross-thread failure evidence.
private final class AtomicFlagBox: @unchecked Sendable {
  private let flag = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)

  init() { flag.initialize(to: 0) }
  deinit {
    flag.deinitialize(count: 1)
    flag.deallocate()
  }

  func set() { flag.pointee = 1 }
  var isSet: Bool { flag.pointee != 0 }
}
