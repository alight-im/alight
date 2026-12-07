import Dispatch
import Synchronization
import XCTest

@testable import TarwinSync

final class EpochPerformanceTests: XCTestCase {
  /// Entering and leaving an epoch is the cost every handle lookup pays
  /// (Tarwin §9.3.4). It touches the reader's own slot only, so it is the
  /// same with a slot for each of the 4,096 CPUs of §32 as with one.
  func testReadBenchmarkWithASlotForEveryCPU() {
    let slots = EpochSlots(4096)
    var epoch = EpochDomain(slots: slots.buffer)!
    var entered = 0
    // `measure` escapes its closure, so capture a copyable pointer to the
    // noncopyable epoch rather than the epoch itself.
    withUnsafeMutablePointer(to: &epoch) { epochPointer in
      measure {
        for i in 0..<1_000_000 {
          epochPointer.pointee.withRead(slot: i & 4095) { entered &+= 1 }
        }
      }
    }
    XCTAssertEqual(entered % 1_000_000, 0)
    XCTAssertGreaterThan(entered, 0)
  }

  /// Readers on different CPUs share no written cache line: four threads
  /// reading through their own slots while a grace period completes for every
  /// batch of work.
  func testConcurrentReadBenchmarkOnSeparateSlots() {
    final class Shared: @unchecked Sendable {
      let slots = EpochSlots(4096)
      let epoch: EpochDomain
      let total = Atomic<UInt64>(0)
      init() { epoch = EpochDomain(slots: slots.buffer)! }
    }
    let shared = Shared()
    let threads = 4
    let perThread = 250_000
    measure {
      let group = DispatchGroup()
      for t in 0..<threads {
        DispatchQueue.global().async(group: group) {
          var local: UInt64 = 0
          for _ in 0..<perThread {
            shared.epoch.withRead(slot: t * 1024) { local &+= 1 }
          }
          shared.total.wrappingAdd(local, ordering: .relaxed)
        }
      }
      group.wait()
      let ticket = shared.epoch.beginGracePeriod()!
      XCTAssertTrue(shared.epoch.finishGracePeriod(ticket))
    }
    XCTAssertEqual(shared.total.load(ordering: .relaxed) % UInt64(threads * perThread), 0)
  }

  /// Batch retirement is the replacement/teardown hot path for an epoch-protected
  /// table. Keep thousands of nodes circulating through fixed-size staged
  /// batches: linking is proportional to the batch while the gated append is
  /// one constant-time chain splice, and handback recycles every node exactly
  /// once for the next measurement iteration.
  func testRetireBatchTurnoverBenchmarkAtScale() {
    let slots = EpochSlots(4096)
    var reclaimer = EpochReclaimer(slots: slots.buffer)!
    let capacity = 4096
    let batchSize = 128
    let nodes: [UnsafeMutablePointer<EpochRetired>] = (0..<capacity).map { _ in
      let pointer = UnsafeMutablePointer<EpochRetired>.allocate(capacity: 1)
      pointer.initialize(to: EpochRetired())
      return pointer
    }
    defer {
      for pointer in nodes {
        pointer.deinitialize(count: 1)
        pointer.deallocate()
      }
    }

    var available = nodes
    var failed = false
    withUnsafeMutablePointer(to: &reclaimer) { reclaimerPointer in
      measure {
        var staging: [UnsafeMutablePointer<EpochRetired>] = []
        staging.reserveCapacity(batchSize)
        for _ in 0..<(capacity / batchSize) {
          staging.removeAll(keepingCapacity: true)
          for _ in 0..<batchSize {
            guard let next = available.popLast() else {
              failed = true
              break
            }
            staging.append(next)
          }
          guard staging.count == batchSize else { continue }
          staging.withUnsafeBufferPointer {
            reclaimerPointer.pointee.retireBatch($0)
          }
          var rounds = 0
          while reclaimerPointer.pointee.outstandingCount != 0 && rounds < 24 {
            _ = reclaimerPointer.pointee.advance(limit: batchSize) { available.append($0) }
            rounds += 1
          }
          if reclaimerPointer.pointee.outstandingCount != 0 { failed = true }
        }
      }
    }
    XCTAssertFalse(failed)
    XCTAssertEqual(Set(available), Set(nodes))
  }

  /// A grace period is one scan of the slots, whatever was retired.
  func testGracePeriodBenchmarkWithASlotForEveryCPU() {
    let slots = EpochSlots(4096)
    var epoch = EpochDomain(slots: slots.buffer)!
    var finished = 0
    withUnsafeMutablePointer(to: &epoch) { epochPointer in
      measure {
        for _ in 0..<2_000 {
          guard let ticket = epochPointer.pointee.beginGracePeriod() else { continue }
          if epochPointer.pointee.finishGracePeriod(ticket) { finished += 1 }
        }
      }
    }
    XCTAssertEqual(finished % 2_000, 0)
    XCTAssertGreaterThan(finished, 0)
  }
}
