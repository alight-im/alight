import Foundation
import TarwinSched
import XCTest

@testable import TarwinSchedEnergy

private func ownerEnergyModel(cpu: Int, hz: UInt64) -> UInt32? {
  guard cpu == 0, hz == 1_000_000_000 else { return nil }
  return 500
}

/// Behavioral tests for the serialized object-owner side of section 26.5
/// process-energy accounting.
final class EnergyAccountOwnerTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private final class OwnerStorage {
    let bookMemory: UnsafeMutableRawPointer
    let bookBytes: Int
    let accounts: UnsafeMutablePointer<SchedulerEnergyOwnerAccountSlot>
    let counters: UnsafeMutablePointer<SchedulerEnergyCounterSlot>
    let accountCount: Int
    let counterCount: Int
    let book: SchedulerEnergyRunBook

    init(accountCount: Int = 8, counterCount: Int = 8, cpuCount: Int = 2) {
      self.accountCount = accountCount
      self.counterCount = counterCount
      bookBytes = SchedulerEnergyRunBook.byteCount(
        accountCount: accountCount, cpuCount: cpuCount)!
      bookMemory = UnsafeMutableRawPointer.allocate(byteCount: bookBytes, alignment: 64)
      book = SchedulerEnergyRunBook(
        id: 77, memory: UnsafeMutableRawBufferPointer(start: bookMemory, count: bookBytes),
        accountCount: accountCount, cpuCount: cpuCount)!
      accounts = UnsafeMutablePointer<SchedulerEnergyOwnerAccountSlot>.allocate(
        capacity: accountCount)
      accounts.initialize(repeating: SchedulerEnergyOwnerAccountSlot(), count: accountCount)
      counters = UnsafeMutablePointer<SchedulerEnergyCounterSlot>.allocate(capacity: counterCount)
      counters.initialize(repeating: SchedulerEnergyCounterSlot(), count: counterCount)
    }

    deinit {
      counters.deinitialize(count: counterCount)
      counters.deallocate()
      accounts.deinitialize(count: accountCount)
      accounts.deallocate()
      bookMemory.deallocate()
    }

    func makeOwner() -> SchedulerEnergyAccountOwner? {
      SchedulerEnergyAccountOwner(
        id: 77,
        accounts: UnsafeMutableBufferPointer(start: accounts, count: accountCount),
        counters: UnsafeMutableBufferPointer(start: counters, count: counterCount),
        runs: book)
    }
  }

  func testCompletedCPUIntervalsSettleExactlyBeforeClose() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let account = try XCTUnwrap(owner.openProcess(at: 2))

    XCTAssertTrue(storage.book.switchCPU(
      0, at: 100, to: account, frequencyHz: 1_000_000_000, model: ownerEnergyModel))
    XCTAssertTrue(storage.book.switchCPU(
      0, at: 300, to: nil, frequencyHz: 0, model: ownerEnergyModel))

    let sample = try XCTUnwrap(owner.sample(account))
    XCTAssertEqual(sample.runtimeNs, 200)
    XCTAssertEqual(sample.unmodelledNs, 0)
    XCTAssertEqual(sample.cpuMicrojoules, 0)
    XCTAssertEqual(sample.cpuFemtojoules, 100_000)

    let final = try XCTUnwrap(owner.close(account))
    XCTAssertEqual(final, sample)
    XCTAssertNil(owner.close(account))
  }

  func testCPUFemtojouleRemaindersCombineExactlyAcrossSamples() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let account = try XCTUnwrap(owner.openProcess(at: 7))

    XCTAssertTrue(storage.book.switchCPU(
      0, at: 0, to: account, frequencyHz: 1_000_000_000, model: ownerEnergyModel))
    XCTAssertTrue(storage.book.switchCPU(
      0, at: 1_000_000, to: nil, frequencyHz: 0, model: ownerEnergyModel))
    var usage = try XCTUnwrap(owner.sample(account))
    XCTAssertEqual(usage.runtimeNs, 1_000_000)
    XCTAssertEqual(usage.cpuMicrojoules, 0)
    XCTAssertEqual(usage.cpuFemtojoules, 500_000_000)

    XCTAssertTrue(storage.book.switchCPU(
      0, at: 2_000_000, to: account, frequencyHz: 1_000_000_000, model: ownerEnergyModel))
    XCTAssertTrue(storage.book.switchCPU(
      0, at: 3_000_000, to: nil, frequencyHz: 0, model: ownerEnergyModel))
    usage = try XCTUnwrap(owner.sample(account))
    XCTAssertEqual(usage.runtimeNs, 2_000_000)
    XCTAssertEqual(usage.cpuMicrojoules, 1)
    XCTAssertEqual(usage.cpuFemtojoules, 0)
    XCTAssertNotNil(owner.close(account))
  }

  func testUnmodelledCPUFrequencyRemainsTimeRatherThanEstimatedEnergy() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let account = try XCTUnwrap(owner.openProcess(at: 2))

    XCTAssertTrue(storage.book.switchCPU(
      0, at: 10, to: account, frequencyHz: 2_000_000_000, model: ownerEnergyModel))
    XCTAssertTrue(storage.book.switchCPU(
      0, at: 110, to: nil, frequencyHz: 0, model: ownerEnergyModel))

    let usage = try XCTUnwrap(owner.sample(account))
    XCTAssertEqual(usage.runtimeNs, 100)
    XCTAssertEqual(usage.unmodelledNs, 100)
    XCTAssertEqual(usage.cpuMicrojoules, 0)
    XCTAssertEqual(usage.cpuFemtojoules, 0)
    XCTAssertNotNil(owner.close(account))
  }

  func testCloseRefusesARunningAccountAndSucceedsAfterItsFinalCharge() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let account = try XCTUnwrap(owner.openProcess(at: 1))

    XCTAssertTrue(storage.book.switchCPU(
      0, at: 0, to: account, frequencyHz: 1_000_000_000, model: ownerEnergyModel))
    XCTAssertNil(owner.close(account))
    XCTAssertEqual(storage.book.runningCPUs(slot: 1), 1)

    XCTAssertTrue(storage.book.switchCPU(
      0, at: 1_000_000_000, to: nil, frequencyHz: 0, model: ownerEnergyModel))
    let final = try XCTUnwrap(owner.close(account))
    XCTAssertEqual(final.runtimeNs, 1_000_000_000)
    XCTAssertEqual(final.cpuMicrojoules, 500)
    XCTAssertEqual(final.cpuFemtojoules, 0)
  }

  func testRecycledProcessSlotRefusesThePriorGeneration() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let old = try XCTUnwrap(owner.openProcess(at: 3))
    _ = try XCTUnwrap(owner.close(old))
    let new = try XCTUnwrap(owner.openProcess(at: 3))

    XCTAssertNotEqual(old.generation, new.generation)
    XCTAssertNil(owner.sample(old))
    XCTAssertNil(owner.close(old))
    XCTAssertNotNil(owner.sample(new))
  }

  func testDriverReportsAccumulateOnlyMonotonicPerContextEvidence() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let account = try XCTUnwrap(owner.openProcess(at: 4))
    let counter = try XCTUnwrap(owner.bindCounter(
      at: 1, for: account, source: .gpu, baseline: 100))

    XCTAssertNil(owner.close(account))
    XCTAssertTrue(owner.report(counter, sequence: 1, cumulativeMicrojoules: 130))
    XCTAssertFalse(owner.report(counter, sequence: 1, cumulativeMicrojoules: 140))
    XCTAssertFalse(owner.report(counter, sequence: 2, cumulativeMicrojoules: 120))
    XCTAssertTrue(owner.report(counter, sequence: 2, cumulativeMicrojoules: 150))
    XCTAssertTrue(owner.finish(counter, sequence: 3, cumulativeMicrojoules: 160))
    XCTAssertFalse(owner.finish(counter, sequence: 4, cumulativeMicrojoules: 170))

    let final = try XCTUnwrap(owner.close(account))
    XCTAssertEqual(final.gpuMicrojoules, 60)
    XCTAssertEqual(final.microjoules, 60)
    XCTAssertEqual(final.lostReports, 0)
  }

  func testLostDriverReportIsExactEvidenceRatherThanZeroEnergy() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let account = try XCTUnwrap(owner.openProcess(at: 5))
    let counter = try XCTUnwrap(owner.bindCounter(
      at: 2, for: account, source: .display, baseline: 10))

    XCTAssertNil(owner.close(account))
    XCTAssertTrue(owner.lost(counter))
    let final = try XCTUnwrap(owner.close(account))
    XCTAssertEqual(final.displayMicrojoules, 0)
    XCTAssertEqual(final.lostReports, 1)
  }

  func testBatteryUsagePagesFollowOnlyLiveAccountsInStableOrder() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let first = try XCTUnwrap(owner.openProcess(at: 0))
    let second = try XCTUnwrap(owner.openProcess(at: 2))
    let third = try XCTUnwrap(owner.openProcess(at: 3))
    XCTAssertEqual(owner.activeAccountCount, 3)

    var firstPage: [SchedulerEnergyAccountReport] = []
    let cursor = try XCTUnwrap(owner.accounts(after: 0, limit: 2) { report in
      firstPage.append(report)
    })
    XCTAssertEqual(firstPage.map(\.processSlot), [0, 2])
    XCTAssertNotEqual(cursor, 0)

    var secondPage: [SchedulerEnergyAccountReport] = []
    let end = try XCTUnwrap(owner.accounts(after: cursor, limit: 2) { report in
      secondPage.append(report)
    })
    XCTAssertEqual(secondPage.map(\.processSlot), [3])
    XCTAssertEqual(end, 0)

    _ = try XCTUnwrap(owner.close(second))
    XCTAssertNil(owner.accounts(after: cursor, limit: 2) { _ in })
    var scanRows: [Int] = []
    let scan = owner.sampleActiveAccounts { report in scanRows.append(report.processSlot) }
    XCTAssertEqual(scan.activeAccounts, 2)
    XCTAssertEqual(scan.sampledAccounts, 2)
    XCTAssertEqual(scanRows, [0, 3])
    XCTAssertNotNil(owner.close(first))
    XCTAssertNotNil(owner.close(third))
  }

  func testSampleAtIncludesOpenCPUIntervalsWithoutCommittingThem() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let account = try XCTUnwrap(owner.openProcess(at: 2))
    XCTAssertTrue(storage.book.switchCPU(
      0, at: 100, to: account, frequencyHz: 1_000_000_000, model: ownerEnergyModel))

    let first = try XCTUnwrap(owner.sample(account, at: 200))
    XCTAssertFalse(first.unavailable)
    XCTAssertEqual(first.usage.runtimeNs, 100)
    XCTAssertEqual(first.usage.cpuFemtojoules, 50_000)
    XCTAssertEqual(storage.book.drainAccount(slot: 2), SchedulerEnergyAccountDelta(
      runtimeNs: 0, unmodelledNs: 0, microjoules: 0, femtojoules: 0))

    let second = try XCTUnwrap(owner.sample(account, at: 300))
    XCTAssertEqual(second.usage.runtimeNs, 200)
    XCTAssertEqual(second.usage.cpuFemtojoules, 100_000)

    XCTAssertTrue(storage.book.settle(cpu: 0, at: 300))
    let settled = try XCTUnwrap(owner.sample(account, at: 300))
    XCTAssertEqual(settled.usage.runtimeNs, 200,
      "the earlier projections were read-only and must not double-commit")
    XCTAssertEqual(settled.usage.cpuFemtojoules, 100_000)

    XCTAssertTrue(storage.book.switchCPU(
      0, at: 400, to: nil, frequencyHz: 0, model: ownerEnergyModel))
    let final = try XCTUnwrap(owner.close(account))
    XCTAssertEqual(final.runtimeNs, 300)
    XCTAssertEqual(final.cpuFemtojoules, 150_000)
  }

  func testBatteryUsageAtOneInstantPagesOpenIntervalsAndReportsGaps() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let first = try XCTUnwrap(owner.openProcess(at: 0))
    let second = try XCTUnwrap(owner.openProcess(at: 1))
    XCTAssertTrue(storage.book.switchCPU(
      0, at: 100, to: first, frequencyHz: 1_000_000_000, model: ownerEnergyModel))

    var page: [SchedulerEnergyAccountReport] = []
    let end = try XCTUnwrap(owner.accounts(after: 0, limit: 4, at: 300) { report in
      page.append(report)
    })
    XCTAssertEqual(end, 0)
    XCTAssertEqual(page.map(\.processSlot), [0, 1])
    XCTAssertFalse(page[0].unavailable)
    XCTAssertEqual(page[0].usage.runtimeNs, 200)
    XCTAssertEqual(page[0].usage.cpuFemtojoules, 100_000)
    XCTAssertEqual(page[1].usage.runtimeNs, 0)

    // A sample instant before a live boundary is contradictory evidence. The
    // row remains present with committed usage rather than disappearing.
    var gaps: [SchedulerEnergyAccountReport] = []
    _ = try XCTUnwrap(owner.accounts(after: 0, limit: 4, at: 99) { report in
      gaps.append(report)
    })
    XCTAssertEqual(gaps.count, 2)
    XCTAssertTrue(gaps[0].unavailable)
    XCTAssertEqual(gaps[0].usage.runtimeNs, 0)
    XCTAssertFalse(gaps[1].unavailable)

    var scanned: [SchedulerEnergyAccountReport] = []
    let scan = owner.sampleActiveAccounts(at: 99) { report in scanned.append(report) }
    XCTAssertEqual(scan.activeAccounts, 2)
    XCTAssertEqual(scan.sampledAccounts, 1)
    XCTAssertEqual(scan.unavailableAccounts, 1)
    XCTAssertEqual(scanned.count, 2)

    XCTAssertTrue(storage.book.switchCPU(
      0, at: 300, to: nil, frequencyHz: 0, model: ownerEnergyModel))
    XCTAssertNotNil(owner.close(first))
    XCTAssertNotNil(owner.close(second))
  }

  func testRecycledCounterSlotRefusesThePriorCounterGeneration() throws {
    let storage = OwnerStorage()
    guard var owner = storage.makeOwner() else {
      XCTFail("owner composition refused fresh fixed storage")
      return
    }
    let account = try XCTUnwrap(owner.openProcess(at: 6))
    let old = try XCTUnwrap(owner.bindCounter(
      at: 3, for: account, source: .radio, baseline: 0))
    XCTAssertTrue(owner.lost(old))
    let new = try XCTUnwrap(owner.bindCounter(
      at: 3, for: account, source: .radio, baseline: 50))

    XCTAssertNotEqual(old.generation, new.generation)
    XCTAssertFalse(owner.report(old, sequence: 1, cumulativeMicrojoules: 60))
    XCTAssertTrue(owner.report(new, sequence: 1, cumulativeMicrojoules: 60))
    XCTAssertTrue(owner.finish(new, sequence: 2, cumulativeMicrojoules: 60))
    let final = try XCTUnwrap(owner.close(account))
    XCTAssertEqual(final.radioMicrojoules, 10)
  }

  func testInstantProjectionCostIsIndependentOfMachineCPUCount() throws {
    func measure(_ cpuCount: Int) throws -> UInt64 {
      let storage = OwnerStorage(accountCount: 2, cpuCount: cpuCount)
      guard var owner = storage.makeOwner() else {
        XCTFail("owner composition refused fresh fixed storage")
        return 0
      }
      let account = try XCTUnwrap(owner.openProcess(at: 0))
      let cpu = cpuCount - 1
      let model: (Int, UInt64) -> UInt32? = { _, hz in hz == 1_000_000_000 ? 500 : nil }
      XCTAssertTrue(storage.book.switchCPU(
        cpu, at: 0, to: account, frequencyHz: 1_000_000_000, model: model))
      var failures = 0
      var sink = false
      var best = UInt64.max
      for _ in 0..<8 {
        let start = Self.nanoseconds()
        for _ in 0..<1_000 {
          if let sample = owner.sample(account, at: 1_000_000) {
            sink = sample.usage.runtimeNs == 1_000_000 && !sample.unavailable
          } else {
            failures &+= 1
          }
        }
        best = min(best, Self.nanoseconds() &- start)
      }
      XCTAssertEqual(failures, 0)
      XCTAssertTrue(sink)
      XCTAssertTrue(storage.book.switchCPU(
        cpu, at: 1_000_000, to: nil, frequencyHz: 0, model: model))
      XCTAssertNotNil(owner.close(account))
      return best
    }

    let few = try measure(16)
    let many = try measure(4_096)
    print("energy instant projection quiet batches (ns per 1000): cpus16=\(few), cpus4096=\(many)")
    XCTAssertLessThan(
      many, few * 4 + 1_000,
      "inverse-list projection cost grew from \(few) to \(many) ns per batch with machine CPU count")
  }

  func testBatteryUsageScanCostIsIndependentOfAccountCapacity() throws {
    func measure(_ capacity: Int) throws -> UInt64 {
      let storage = OwnerStorage(accountCount: capacity)
      guard var owner = storage.makeOwner() else {
        XCTFail("owner composition refused fresh fixed storage")
        return 0
      }
      for slot in 0..<8 {
        XCTAssertNotNil(owner.openProcess(at: slot))
      }
      var failures = 0
      var rows = 0
      var pages = 0
      var best = UInt64.max
      for _ in 0..<40 {
        let start = Self.nanoseconds()
        for _ in 0..<100 {
          rows = 0
          pages = 0
          let scan = owner.sampleActiveAccounts { _ in rows &+= 1 }
          if scan.activeAccounts != 8 || scan.sampledAccounts != 8 || rows != 8 {
            failures &+= 1
          }

          rows = 0
          var cursor = UInt64(0)
          var morePages = true
          while morePages {
            guard let next = owner.accounts(after: cursor, limit: 3, yield: { _ in rows &+= 1 })
            else {
              failures &+= 1
              break
            }
            pages &+= 1
            cursor = next
            morePages = next != 0
          }
          if rows != 8 || pages != 3 { failures &+= 1 }
        }
        best = min(best, Self.nanoseconds() &- start)
      }
      XCTAssertEqual(failures, 0)
      return best
    }

    let small = try measure(64)
    let large = try measure(1_024)
    print("energy owner battery-report quiet batches (ns per 100): capacity64=\(small), capacity1024=\(large)")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "battery report cost grew from \(small) to \(large) ns per batch when capacity grew")
  }
}
