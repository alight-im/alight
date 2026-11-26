import TarwinPower
import TarwinSched
import XCTest

private func withLedger(_ id: UInt64 = 17, _ body: (inout EnergyLedger) throws -> Void) rethrows {
  var a = [EnergyAccountSlot](repeating: .init(), count: 2)
  var c = [EnergyCPUSlot](repeating: .init(), count: 2)
  var d = [EnergyCounterSlot](repeating: .init(), count: 3)
  try a.withUnsafeMutableBufferPointer { accounts in
    try c.withUnsafeMutableBufferPointer { cpus in
      try d.withUnsafeMutableBufferPointer { counters in
        var book = EnergyLedger(id: id, accounts: accounts, cpus: cpus, counters: counters)!
        try body(&book)
      }
    }
  }
}

final class EnergyLedgerTests: XCTestCase {
  func testSimultaneousCPUsFrequencyChangeIdleAndUnknownPoint() throws {
    try withLedger { l in
      let app = try XCTUnwrap(l.openProcess(at: 0))
      let other = try XCTUnwrap(l.openProcess(at: 1))
      func rate(_ cpu: Int, _ hz: UInt64) -> UInt32? {
        switch (cpu, hz) {
        case (0, 100): return 4
        case (0, 200): return 12
        case (1, 100): return 8
        default: return nil
        }
      }
      XCTAssertTrue(l.switchCPU(0, at: 0, to: app, frequencyHz: 100, model: rate))
      XCTAssertTrue(l.switchCPU(1, at: 0, to: app, frequencyHz: 100, model: rate))
      XCTAssertNil(l.close(app))
      XCTAssertTrue(l.switchCPU(0, at: 500_000_000, to: app, frequencyHz: 200, model: rate))
      XCTAssertTrue(l.switchCPU(1, at: 750_000_000, to: other, frequencyHz: 300, model: rate))
      XCTAssertNil(l.sample(other, at: 749_999_999))
      XCTAssertFalse(l.switchCPU(0, at: 12, to: other, frequencyHz: 200, model: rate))
      XCTAssertEqual(l.sample(app, at: 1_000_000_000)?.microjoules, 14)
      XCTAssertEqual(l.sample(app, at: 1_000_000_000)?.runtimeNs, 1_750_000_000)
      XCTAssertTrue(l.switchCPU(0, at: 1_000_000_000, to: nil, frequencyHz: 0, model: rate))
      XCTAssertTrue(l.switchCPU(1, at: 1_000_000_000, to: nil, frequencyHz: 0, model: rate))
      let unknown = try XCTUnwrap(l.close(other))
      XCTAssertEqual(unknown.unmodelledNs, 250_000_000)
      XCTAssertEqual(unknown.microjoules, 0)
      XCTAssertEqual(l.close(app)?.cpu.microjoules, 14)
    }
  }

  func testZeroFrequencyIsOnlyTheIdleSentinel() throws {
    try withLedger { l in
      let app = try XCTUnwrap(l.openProcess(at: 0))
      func rate(_ cpu: Int, _ hz: UInt64) -> UInt32? { hz == 100 ? 10 : nil }
      XCTAssertTrue(l.switchCPU(0, at: 0, to: app, frequencyHz: 100, model: rate))
      // A process cannot be running at zero hertz. Rejecting the malformed
      // dispatch report must not settle or reclassify the live interval as
      // unmodelled work.
      XCTAssertFalse(l.switchCPU(0, at: 100, to: app, frequencyHz: 0, model: rate))
      XCTAssertFalse(l.switchCPU(0, at: 100, to: nil, frequencyHz: 100, model: rate))
      XCTAssertTrue(l.switchCPU(0, at: 100, to: nil, frequencyHz: 0, model: rate))
      let usage = try XCTUnwrap(l.close(app))
      XCTAssertEqual(usage.runtimeNs, 100)
      XCTAssertEqual(usage.unmodelledNs, 0)
      XCTAssertEqual(usage.cpu.fraction, 1_000)
    }
  }

  func testResetLossReuseReplayAndSaturation() throws {
    try withLedger { l in
      let a = try XCTUnwrap(l.openProcess(at: 0))
      let g = try XCTUnwrap(l.bindCounter(at: 0, for: a, source: .gpu, baseline: 30))
      let d = try XCTUnwrap(l.bindCounter(at: 1, for: a, source: .display, baseline: 70))
      let r = try XCTUnwrap(l.bindCounter(at: 2, for: a, source: .radio, baseline: 0))
      XCTAssertTrue(l.report(g, sequence: 1, cumulative: 40))
      XCTAssertFalse(l.report(g, sequence: 1, cumulative: 100))
      XCTAssertFalse(l.finish(g, sequence: 2, cumulative: 0))
      XCTAssertNil(l.close(a))
      XCTAssertTrue(l.finish(g, sequence: 4, cumulative: 61))
      XCTAssertFalse(l.lost(g))
      XCTAssertTrue(l.lost(d))
      XCTAssertFalse(l.finish(d, sequence: 1, cumulative: 80))
      XCTAssertTrue(l.finish(r, sequence: 2, cumulative: .max))
      let done = try XCTUnwrap(l.close(a))
      XCTAssertEqual(done.gpu, 31)
      XCTAssertEqual(done.display, 0)
      XCTAssertEqual(done.lostReports, 1)
      XCTAssertEqual(done.microjoules, .max)
      let fresh = try XCTUnwrap(l.openProcess(at: 0))
      let next = try XCTUnwrap(l.bindCounter(at: 1, for: fresh, source: .display, baseline: 900))
      XCTAssertNil(l.bindCounter(at: 0, for: a, source: .radio, baseline: 0))
      XCTAssertFalse(l.switchCPU(0, at: 0, to: a, frequencyHz: 99) { _, _ in 9 })
      XCTAssertFalse(l.finish(d, sequence: 99, cumulative: 2000))
      XCTAssertTrue(l.finish(next, sequence: 1, cumulative: 910))
      XCTAssertEqual(l.close(fresh)?.microjoules, 10)
      try withLedger(18) { other in
        let new = try XCTUnwrap(other.openProcess(at: 0))
        XCTAssertNotEqual(new, a)
        XCTAssertNil(other.sample(a, at: 0))
      }
    }
  }

  func testDirectServiceChargesCallersSchedulingContext() throws {
    try withLedger { l in
      var cpu = BootstrapCPU(now: 0, identity: 1)
      let caller = try XCTUnwrap(l.openProcess(at: 0))
      let server = try XCTUnwrap(l.openProcess(at: 1))
      for tid in UInt64(1)...2 { XCTAssertTrue(cpu.create(id: tid, qos: SchedClass.normal)) }
      func charge(_ tid: UInt64, at ns: UInt64) {
        let process = tid == 0 ? nil : tid == 1 ? caller : server
        XCTAssertTrue(
          l.switchCPU(0, at: ns, to: process, frequencyHz: tid == 0 ? 0 : 1_000_000_000) { _, _ in
            1_000_000
          })
      }
      XCTAssertTrue(cpu.wake(2, now: 0))
      XCTAssertEqual(cpu.select(now: 0), 2)
      charge(cpu.charging, at: 0)
      let wait = try XCTUnwrap(cpu.waitForService(7, now: 300))
      XCTAssertTrue(cpu.wake(1, now: 300))
      XCTAssertEqual(cpu.select(now: 300), 1)
      charge(cpu.charging, at: 300)
      let loan = try XCTUnwrap(cpu.call(7, waiting: wait, now: 500) { true })
      XCTAssertEqual(cpu.running, 2)
      XCTAssertEqual(cpu.charging, 1)
      charge(cpu.charging, at: 500)
      XCTAssertTrue(cpu.reply(loan, now: 2300) { true })
      charge(cpu.charging, at: 2300)
      let charged = try XCTUnwrap(l.sample(caller, at: 2300))
      XCTAssertEqual(charged.runtimeNs, 2000)
      XCTAssertEqual(charged.cpu.microjoules, 2)
      XCTAssertEqual(l.sample(server, at: 2300)?.runtimeNs, 300)
    }
  }

  func testBatteryUsageScanFollowsOnlyOpenAccountsAtOneTimestamp() throws {
    try withLedger { l in
      let first = try XCTUnwrap(l.openProcess(at: 0))
      let second = try XCTUnwrap(l.openProcess(at: 1))
      XCTAssertEqual(l.activeAccountCount, 2)
      func rate(_ cpu: Int, _ hz: UInt64) -> UInt32? { hz == 100 ? 10 : nil }
      XCTAssertTrue(l.switchCPU(0, at: 0, to: first, frequencyHz: 100, model: rate))
      XCTAssertTrue(l.switchCPU(1, at: 0, to: second, frequencyHz: 100, model: rate))

      var rows: [Int: EnergyUsage] = [:]
      var scan = l.sampleActiveAccounts(at: 1_000) { rows[$0.processSlot] = $0.usage }
      XCTAssertEqual(scan, EnergyAccountScan(activeAccounts: 2, sampledAccounts: 2, unavailableAccounts: 0))
      XCTAssertEqual(rows.count, 2)
      XCTAssertEqual(rows[0]?.runtimeNs, 1_000)
      XCTAssertEqual(rows[1]?.runtimeNs, 1_000)
      XCTAssertEqual(rows[0]?.cpu.microjoules, 0)
      XCTAssertEqual(rows[0]?.cpu.fraction, 10_000)

      // A row whose CPU clock input is in the future is an accounted gap, not
      // a zero-energy row, and it does not suppress another process's sample.
      XCTAssertTrue(l.switchCPU(0, at: 2_000, to: first, frequencyHz: 100, model: rate))
      rows.removeAll()
      scan = l.sampleActiveAccounts(at: 1_500) { rows[$0.processSlot] = $0.usage }
      XCTAssertEqual(scan, EnergyAccountScan(activeAccounts: 2, sampledAccounts: 1, unavailableAccounts: 1))
      XCTAssertNil(rows[0])
      XCTAssertEqual(rows[1]?.runtimeNs, 1_500)

      // Final export removes the account from the live scan. Reopening the
      // same fixed slot produces one new generationed row rather than history.
      XCTAssertTrue(l.switchCPU(1, at: 2_000, to: nil, frequencyHz: 0, model: rate))
      XCTAssertNotNil(l.close(second))
      rows.removeAll()
      scan = l.sampleActiveAccounts(at: 2_500) { rows[$0.processSlot] = $0.usage }
      XCTAssertEqual(scan.activeAccounts, 1)
      XCTAssertEqual(rows.count, 1)
      XCTAssertNotNil(rows[0])
      let replacement = try XCTUnwrap(l.openProcess(at: 1))
      XCTAssertNotEqual(replacement, second)
      rows.removeAll()
      scan = l.sampleActiveAccounts(at: 2_500) { rows[$0.processSlot] = $0.usage }
      XCTAssertEqual(scan, EnergyAccountScan(activeAccounts: 2, sampledAccounts: 2, unavailableAccounts: 0))
      XCTAssertEqual(rows.count, 2)
      XCTAssertEqual(rows[1]?.runtimeNs, 0)
    }
  }

  /// The export paging of decision PW-115: oldest first, every open account
  /// once, a stale cursor refused rather than skipped, and an unsettleable
  /// row yielded flagged instead of dropped.
  func testAccountsPageOldestFirstWithStaleCursorRefusalAndFlaggedGaps() throws {
    var a = [EnergyAccountSlot](repeating: .init(), count: 6)
    var c = [EnergyCPUSlot](repeating: .init(), count: 2)
    var d = [EnergyCounterSlot](repeating: .init(), count: 1)
    try a.withUnsafeMutableBufferPointer { accounts in
      try c.withUnsafeMutableBufferPointer { cpus in
        try d.withUnsafeMutableBufferPointer { counters in
          var l = EnergyLedger(id: 17, accounts: accounts, cpus: cpus, counters: counters)!
          var tokens: [EnergyAccount] = []
          for slot in 0..<5 {
            tokens.append(try XCTUnwrap(l.openProcess(at: slot)))
          }
          func rate(_ cpu: Int, _ hz: UInt64) -> UInt32? { hz == 100 ? 10 : nil }
          XCTAssertTrue(l.switchCPU(0, at: 0, to: tokens[0], frequencyHz: 100, model: rate))
          XCTAssertTrue(l.switchCPU(0, at: 1_000, to: nil, frequencyHz: 0, model: rate))

          // Two rows a page: 3 pages, each account exactly once, oldest first.
          var order: [Int] = []
          var unavailable = 0
          var cursor: UInt64 = 0
          var pages = 0
          repeat {
            var count = 0
            guard let next = l.accounts(after: cursor, limit: 2, at: 2_000, yield: { row in
              order.append(row.processSlot)
              if row.unavailable { unavailable += 1 }
              count += 1
            })
            else {
              XCTFail("a live cursor was refused")
              return
            }
            XCTAssertLessThanOrEqual(count, 2)
            cursor = next
            pages += 1
          } while cursor != 0
          XCTAssertEqual(pages, 3)
          XCTAssertEqual(order, [0, 1, 2, 3, 4])
          XCTAssertEqual(unavailable, 0)

          // Closing the account a cursor names makes it stale: the reader
          // restarts rather than silently skip rows.
          var page: [Int] = []
          let first = l.accounts(after: 0, limit: 2, at: 2_000) { page.append($0.processSlot) }
          XCTAssertEqual(page, [0, 1])
          XCTAssertNotEqual(first, 0)
          XCTAssertNotNil(l.closeProcess(at: 1))
          XCTAssertNil(l.accounts(after: first ?? 0, limit: 2, at: 2_000) { _ in })
          order.removeAll()
          XCTAssertNotNil(l.accounts(after: 0, limit: 8, at: 2_000) { order.append($0.processSlot) })
          XCTAssertEqual(order, [0, 2, 3, 4], "the closed account leaves the export")

          // A CPU interval whose clock input is in the future cannot be
          // settled: the row is exported with the gap flag, not dropped.
          XCTAssertTrue(l.switchCPU(0, at: 3_000, to: tokens[0], frequencyHz: 100, model: rate))
          var flagged = 0
          var rows = 0
          XCTAssertNotNil(
            l.accounts(after: 0, limit: 8, at: 2_500) { row in
              rows += 1
              if row.unavailable { flagged += 1 }
            })
          XCTAssertEqual(rows, 4)
          XCTAssertEqual(flagged, 1)
        }
      }
    }
  }

  /// The paging cursor packs a process slot in 24 bits, so a slot index of
  /// 2^24 or more is never an account's.
  func testAccountSlotsBeyondTheCursorPackingAreRefused() throws {
    var a = [EnergyAccountSlot](repeating: .init(), count: 1)
    var c = [EnergyCPUSlot](repeating: .init(), count: 1)
    var d = [EnergyCounterSlot](repeating: .init(), count: 1)
    try a.withUnsafeMutableBufferPointer { accounts in
      try c.withUnsafeMutableBufferPointer { cpus in
        try d.withUnsafeMutableBufferPointer { counters in
          var l = EnergyLedger(id: 17, accounts: accounts, cpus: cpus, counters: counters)!
          XCTAssertNil(l.openProcess(at: 1 << 24))
          XCTAssertNil(l.openProcess(at: -1))
          XCTAssertNotNil(l.openProcess(at: 0))
        }
      }
    }
  }
}
