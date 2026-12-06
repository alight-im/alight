import Dispatch
import Synchronization
import XCTest
@testable import TarwinSync

private final class SharedDomain: @unchecked Sendable {
  let slots: EpochSlots
  let epoch: EpochDomain
  init(_ count: Int = 8) {
    slots = EpochSlots(count)
    epoch = EpochDomain(slots: slots.buffer)!
  }
}

final class EpochTests: XCTestCase {
  func testReclaimWaitsForOldReadersButNotNewReaders() {
    let shared = SharedDomain()
    let ready = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      shared.epoch.withRead(slot: 3) {
        ready.signal()
        _ = resume.wait(timeout: .now() + 5)
      }
      done.signal()
    }
    XCTAssertEqual(ready.wait(timeout: .now() + 5), .success)
    guard let ticket = shared.epoch.beginGracePeriod() else { return XCTFail() }
    XCTAssertNil(shared.epoch.beginGracePeriod())
    XCTAssertFalse(shared.epoch.finishGracePeriod(ticket))
    resume.signal()
    XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
    shared.epoch.withRead(slot: 3) {
      XCTAssertTrue(shared.epoch.finishGracePeriod(ticket))
      XCTAssertFalse(shared.epoch.finishGracePeriod(ticket))
      let next = shared.epoch.beginGracePeriod()!
      XCTAssertNotEqual(next, ticket)
      XCTAssertFalse(shared.epoch.finishGracePeriod(next))
      XCTAssertFalse(shared.epoch.finishGracePeriod(ticket))
    }
  }

  func testADomainNeedsReaderStorage() {
    XCTAssertTrue(
      EpochDomain(slots: UnsafeMutableBufferPointer<EpochReaderSlot>(start: nil, count: 0)) == nil)
  }

  /// A grace period waits for a reader on every CPU's slot, the last as much
  /// as the first, and for nested readers on one slot until the outermost
  /// leaves.
  func testEverySlotHoldsBackTheGracePeriod() {
    let shared = SharedDomain(64)
    for slot in [0, 1, 31, 63] {
      shared.epoch.withRead(slot: slot) {
        let ticket = shared.epoch.beginGracePeriod()!
        shared.epoch.withRead(slot: slot) {
          XCTAssertFalse(shared.epoch.finishGracePeriod(ticket))
        }
        XCTAssertFalse(shared.epoch.finishGracePeriod(ticket))
        // Keep the period open until the outer reader has left.
        self.pending = ticket
      }
      XCTAssertTrue(shared.epoch.finishGracePeriod(pending))
    }
  }
  private var pending: UInt64 = 0

  /// The slot index is a contention hint, not an identity: an index beyond
  /// the storage still gives a reader that the grace period waits for.
  func testAnOutOfRangeSlotIsStillAnExactReader() {
    let shared = SharedDomain(4)
    for slot in [4, 7, 1 << 20, -1, Int.min] {
      var ticket: UInt64 = 0
      shared.epoch.withRead(slot: slot) {
        ticket = shared.epoch.beginGracePeriod()!
        XCTAssertFalse(shared.epoch.finishGracePeriod(ticket))
      }
      XCTAssertTrue(shared.epoch.finishGracePeriod(ticket))
    }
  }

  /// Readers on separate slots run against a writer that flips the bank as
  /// fast as it can. A value is published, unpublished, and marked dead only
  /// after its grace period; no reader may see a dead value inside its epoch.
  func testConcurrentReadersOnTheirOwnSlotsNeverSeeARetiredValue() {
    let readers = 4
    let shared = SharedDomain(readers)
    let cells = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 2)
    for i in 0..<2 { (cells + i).initialize(to: Atomic<UInt64>(1)) }
    defer {
      cells.deinitialize(count: 2)
      cells.deallocate()
    }
    final class State: @unchecked Sendable {
      let current = Atomic<Int>(0)
      let stop = Atomic<Bool>(false)
      let violations = Atomic<UInt64>(0)
      let reads = Atomic<UInt64>(0)
      let cells: UnsafeMutablePointer<Atomic<UInt64>>
      init(_ cells: UnsafeMutablePointer<Atomic<UInt64>>) { self.cells = cells }
    }
    let state = State(cells)
    let group = DispatchGroup()
    for slot in 0..<readers {
      DispatchQueue.global().async(group: group) {
        while !state.stop.load(ordering: .acquiring) {
          shared.epoch.withRead(slot: slot) {
            let index = state.current.load(ordering: .sequentiallyConsistent)
            if (state.cells + index).pointee.load(ordering: .sequentiallyConsistent) == 0 {
              state.violations.wrappingAdd(1, ordering: .relaxed)
            }
          }
          state.reads.wrappingAdd(1, ordering: .relaxed)
        }
      }
    }
    var flips = 0
    let deadline = DispatchTime.now() + .seconds(20)
    // Flip only against readers that are already running.
    while state.reads.load(ordering: .relaxed) < UInt64(readers) && DispatchTime.now() < deadline {}
    while flips < 20_000 && DispatchTime.now() < deadline {
      let old = state.current.load(ordering: .sequentiallyConsistent)
      (cells + (1 - old)).pointee.store(1, ordering: .sequentiallyConsistent)
      state.current.store(1 - old, ordering: .sequentiallyConsistent)
      guard let ticket = shared.epoch.beginGracePeriod() else { return XCTFail("period in flight") }
      while !shared.epoch.finishGracePeriod(ticket) {}
      (cells + old).pointee.store(0, ordering: .sequentiallyConsistent)
      flips += 1
    }
    state.stop.store(true, ordering: .releasing)
    group.wait()
    XCTAssertEqual(state.violations.load(ordering: .relaxed), 0)
    XCTAssertGreaterThan(state.reads.load(ordering: .relaxed), 0)
    XCTAssertGreaterThan(flips, 0)
  }

  /// Lag diagnostics name the exact participant slots and nested reader
  /// counts pinning an active grace ticket. They remain available after the
  /// readers leave but before the grace period is completed, and a stale or
  /// malformed ticket is distinct evidence rather than an empty scan.
  func testLagScanNamesExactReaderSlotsAndCounts() {
    let shared = SharedDomain(8)
    var ticket: UInt64 = 0
    shared.epoch.withRead(slot: 2) {
      shared.epoch.withRead(slot: 2) {
        ticket = shared.epoch.beginGracePeriod()!
        var visited: [EpochReaderLag] = []
        XCTAssertEqual(
          shared.epoch.scanLaggingReaders(ticket: ticket) { visited.append($0) },
          .complete(laggingSlots: 1, readers: 2))
        XCTAssertEqual(visited, [EpochReaderLag(slot: 2, readers: 2)])
      }
      var visited: [EpochReaderLag] = []
      XCTAssertEqual(
        shared.epoch.scanLaggingReaders(ticket: ticket) { visited.append($0) },
        .complete(laggingSlots: 1, readers: 1))
      XCTAssertEqual(visited, [EpochReaderLag(slot: 2, readers: 1)])
    }
    XCTAssertEqual(
      shared.epoch.scanLaggingReaders(ticket: ticket),
      .complete(laggingSlots: 0, readers: 0))
    XCTAssertTrue(shared.epoch.finishGracePeriod(ticket))
    XCTAssertEqual(shared.epoch.scanLaggingReaders(ticket: ticket), .notActive)
    XCTAssertEqual(shared.epoch.scanLaggingReaders(ticket: ticket + 1), .notActive)
  }

  /// A scan reports visitor callbacks before its post-scan ticket recheck.
  /// If the last reader leaves and completion wins in that window, the scan
  /// must retract the whole result as inactive evidence rather than returning
  /// a mixture whose beginning and end describe different grace states.
  func testLagScanRefusesEvidenceWhenCompletionRacesTheScan() {
    final class ScanBox: @unchecked Sendable { var result: EpochLagScan? }
    let shared = SharedDomain(1)
    let entered = DispatchSemaphore(value: 0)
    let leave = DispatchSemaphore(value: 0)
    let left = DispatchSemaphore(value: 0)
    let visiting = DispatchSemaphore(value: 0)
    let releaseVisit = DispatchSemaphore(value: 0)
    let scanDone = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      shared.epoch.withRead(slot: 0) {
        entered.signal()
        _ = leave.wait(timeout: .now() + 5)
      }
      left.signal()
    }
    XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
    guard let ticket = shared.epoch.beginGracePeriod() else { return XCTFail("no grace ticket") }
    let box = ScanBox()
    DispatchQueue.global().async {
      box.result = shared.epoch.scanLaggingReaders(ticket: ticket) { lag in
        XCTAssertEqual(lag, EpochReaderLag(slot: 0, readers: 1))
        visiting.signal()
        _ = releaseVisit.wait(timeout: .now() + 5)
      }
      scanDone.signal()
    }
    XCTAssertEqual(visiting.wait(timeout: .now() + 5), .success)
    leave.signal()
    XCTAssertEqual(left.wait(timeout: .now() + 5), .success)
    XCTAssertTrue(shared.epoch.finishGracePeriod(ticket))
    releaseVisit.signal()
    XCTAssertEqual(scanDone.wait(timeout: .now() + 5), .success)
    XCTAssertEqual(box.result, .notActive)
  }
}
