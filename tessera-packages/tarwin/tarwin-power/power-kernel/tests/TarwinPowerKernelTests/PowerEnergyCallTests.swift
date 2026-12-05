import Foundation
import TarwinABI
import TarwinObject
import TarwinPower
import TarwinPowerKernel
import TarwinSyscall
import XCTest

/// One listed energy account, decoded from the version-1 record of
/// `Power.energyAccounts`.
struct ListedEnergy: Equatable {
  var process: UInt64, runtimeNs: UInt64, unmodelledNs: UInt64
  var cpu: UInt64, gpu: UInt64, display: UInt64, radio: UInt64
  var lostReports: UInt64, flags: UInt64
}

/// §26.5: "the kernel estimates each process's energy … the power service
/// exposes it for battery usage reporting". `Power.energyAccounts` is the
/// service's read side of the kernel's accounts (decision PW-115).
final class PowerEnergyCallTests: XCTestCase {
  private func fixture(_ host: Host) -> Service {
    Service(host, Resources(host))
  }

  private func open(_ host: Host, slot: Int, koid: UInt64) -> EnergyAccount {
    let opened = host.energy.pointee.openProcess(slot: slot, koid: koid)
    XCTAssertNotNil(opened)
    return opened!
  }

  /// Run `account` on `cpu` from the host's boot time for `nanoseconds`,
  /// at a modelled microwatt rate.
  private func run(
    _ host: Host, _ account: EnergyAccount, cpu: Int = 0, nanoseconds: UInt64,
    microwatts: UInt32 = 1_000
  ) {
    let start = host.read { $0.boot }
    host.energy.pointee.withLedger { ledger in
      XCTAssertTrue(
        ledger.switchCPU(cpu, at: start, to: account, frequencyHz: 1_000_000_000) { _, _ in
          microwatts
        })
    }
    host.read { $0.boot = start + nanoseconds }
    host.energy.pointee.withLedger { ledger in
      XCTAssertTrue(ledger.switchCPU(cpu, at: start + nanoseconds, to: nil, frequencyHz: 0) { _, _ in nil })
    }
  }

  private func page(
    _ service: inout Service, handle: UInt64? = nil, cursor: UInt64 = 0, records: Int = 16,
    bytes requested: Int? = nil, version: UInt64 = 1, address: UInt64 = Service.buffer
  ) -> (result: CallResult, listed: [ListedEnergy]) {
    let result = service.calls.call(
      TarwinCall.powerEnergyAccounts,
      [
        handle ?? service.power, version, cursor, address,
        UInt64(requested ?? records * EnergyAccountListing.recordBytes),
      ])
    guard result.status == 0 else { return (result, []) }
    let bytes = service.host.bytes(
      at: address, count: Int(result.first) * EnergyAccountListing.recordBytes)
    var listed: [ListedEnergy] = []
    for index in 0..<Int(result.first) {
      let at = index * EnergyAccountListing.recordBytes
      listed.append(
        ListedEnergy(
          process: word(bytes, at, 8), runtimeNs: word(bytes, at + 8, 8),
          unmodelledNs: word(bytes, at + 16, 8), cpu: word(bytes, at + 24, 8),
          gpu: word(bytes, at + 32, 8), display: word(bytes, at + 40, 8),
          radio: word(bytes, at + 48, 8), lostReports: word(bytes, at + 56, 8),
          flags: word(bytes, at + 64, 8)))
    }
    return (result, listed)
  }

  private func all(_ service: inout Service, records: Int = 16) -> [ListedEnergy]? {
    var listed: [ListedEnergy] = []
    var cursor: UInt64 = 0
    repeat {
      let (result, page) = page(&service, cursor: cursor, records: records)
      guard result.status == 0 else { return nil }
      listed += page
      cursor = result.second
    } while cursor != 0
    return listed
  }

  func testARunningProcessIsListedWithItsKoidRuntimeAndEnergy() {
    let host = Host(userWords: 512)
    var service = fixture(host)
    XCTAssertEqual(all(&service), [], "no process has an account yet")

    let player = Client(host, handles: 4)
    let account = open(host, slot: 0, koid: player.koid)
    run(host, account, nanoseconds: 2_000_000, microwatts: 1_000)

    let listed = all(&service)
    XCTAssertEqual(listed?.count, 1)
    let row = listed?.first
    XCTAssertEqual(row?.process, player.koid)
    XCTAssertEqual(row?.runtimeNs, 2_000_000)
    // 2 ms at 1 mW is 2 microjoules; nothing is unmodelled at a known rate.
    XCTAssertEqual(row?.cpu, 2)
    XCTAssertEqual(row?.unmodelledNs, 0)
    XCTAssertEqual(row?.flags, 0)

    // A second account joins the list oldest first; energy the drivers
    // report lands on the account it is bound to.
    let game = Client(host, handles: 4)
    let other = open(host, slot: 1, koid: game.koid)
    run(host, other, nanoseconds: 1_000_000, microwatts: 4_000)
    host.energy.pointee.withLedger { ledger in
      guard let counter = ledger.bindCounter(at: 0, for: other, source: .gpu, baseline: 100) else {
        XCTFail("the counter could not be bound")
        return
      }
      XCTAssertTrue(ledger.report(counter, sequence: 1, cumulative: 160))
      XCTAssertTrue(ledger.finish(counter, sequence: 2, cumulative: 190))
    }
    let rows = all(&service)
    XCTAssertEqual(rows?.count, 2)
    XCTAssertEqual(rows?[0].process, player.koid, "oldest first")
    XCTAssertEqual(rows?[1].process, game.koid)
    XCTAssertEqual(rows?[1].gpu, 90, "the reports above the baseline")
    XCTAssertEqual(rows?[1].cpu, 4)
  }

  func testPagesWalkTheAccountsOnceAndAStaleCursorRestartsTheReader() {
    let host = Host(userWords: 4096, processes: 24)
    var service = fixture(host)
    var accounts: [EnergyAccount] = []
    for slot in 0..<20 {
      let client = Client(host, handles: 4)
      accounts.append(open(host, slot: slot, koid: client.koid))
    }
    let complete = all(&service, records: 16)
    XCTAssertEqual(complete?.count, 20)
    // Paging follows the live list: every page's first row is the next
    // account, and the whole scan visits each exactly once.
    var seen: Set<UInt64> = []
    for row in complete ?? [] {
      XCTAssertTrue(seen.insert(row.process).inserted, "a row appears once")
    }

    // Closing the account the cursor names makes the next page a restart,
    // never a skip.
    let (first, firstPage) = page(&service, records: 4)
    XCTAssertEqual(first.status, 0)
    XCTAssertEqual(firstPage.count, 4)
    XCTAssertNotEqual(first.second, 0, "more pages remain")
    let cursorSlot = Int(first.second & 0xff_ffff)
    XCTAssertNotNil(host.energy.pointee.closeProcess(slot: cursorSlot))
    let (resumed, _) = page(&service, cursor: first.second)
    XCTAssertEqual(resumed.status, status(23), "a stale cursor is BadState")

    // An account closed before the scan leaves the listing entirely.
    let remaining = all(&service, records: 16)
    XCTAssertEqual(remaining?.count, 19)
  }

  func testAttributionStorageOfTheWrongCapacityIsRefused() {
    func rejected(accountCount: Int, koidCount: Int) -> Bool {
      let accounts = UnsafeMutableBufferPointer<EnergyAccountSlot>.allocate(
        capacity: accountCount)
      let cpus = UnsafeMutableBufferPointer<EnergyCPUSlot>.allocate(capacity: 1)
      let counters = UnsafeMutableBufferPointer<EnergyCounterSlot>.allocate(capacity: 1)
      let koids = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: koidCount)
      accounts.initialize(repeating: EnergyAccountSlot())
      cpus.initialize(repeating: EnergyCPUSlot())
      counters.initialize(repeating: EnergyCounterSlot())
      koids.initialize(repeating: 0)
      defer {
        accounts.deallocate()
        cpus.deallocate()
        counters.deallocate()
        koids.deallocate()
      }
      guard
        let ledger = EnergyLedger(
          id: 9, accounts: accounts, cpus: cpus, counters: counters)
      else {
        XCTFail("fresh energy slots were rejected")
        return false
      }
      return KernelEnergyState(ledger: ledger, koids: koids) == nil
    }

    XCTAssertEqual(
      [rejected(accountCount: 2, koidCount: 1), rejected(accountCount: 2, koidCount: 3)],
      [true, true])
  }

  func testAClosedAccountAnswersItsFinalSummaryExactlyOnce() {
    let host = Host(userWords: 512)
    var service = fixture(host)
    let client = Client(host, handles: 4)
    let account = open(host, slot: 0, koid: client.koid)
    run(host, account, nanoseconds: 3_000_000, microwatts: 2_000)

    let summary = host.energy.pointee.closeProcess(slot: 0)
    XCTAssertEqual(summary?.runtimeNs, 3_000_000)
    XCTAssertEqual(summary?.cpu.microjoules, 6)
    XCTAssertEqual(all(&service), [], "the closed account is exported no more")
    // The slot can be opened again for another process without borrowing the
    // dead one's attribution, and the close is not repeated.
    XCTAssertNil(host.energy.pointee.closeProcess(slot: 0))
    let successor = Client(host, handles: 4)
    _ = open(host, slot: 0, koid: successor.koid)
    XCTAssertEqual(all(&service)?.first?.process, successor.koid)
  }

  func testARowWhoseClockRegressedIsFlaggedNeverDropped() {
    let host = Host(userWords: 512)
    var service = fixture(host)
    let client = Client(host, handles: 4)
    let account = open(host, slot: 0, koid: client.koid)
    // Leave the CPU running for the account, then move the Boot clock
    // backwards: the sample cannot settle the open interval.
    let start = host.read { $0.boot }
    host.energy.pointee.withLedger { ledger in
      XCTAssertTrue(
        ledger.switchCPU(0, at: start, to: account, frequencyHz: 1_000_000_000) { _, _ in 1_000 })
    }
    host.read { $0.boot = start - 1 }
    let row = all(&service)?.first
    XCTAssertEqual(row?.process, client.koid, "the row is listed, not dropped")
    XCTAssertEqual((row?.flags ?? 0) & 1, 1, "the row is marked unavailable")
    host.read { $0.boot = start }
  }

  func testOnlyThePowerResourceHolderReadsTheAccounts() {
    let host = Host(userWords: 512)
    var service = fixture(host)
    let client = Client(host, handles: 4)
    _ = open(host, slot: 0, koid: client.koid)

    // A name that is no handle, a non-resource object, and the Clock
    // resource are each refused before anything is read.
    XCTAssertEqual(
      page(&service, handle: 0xdead).result.status, status(2), "no such handle")
    let memory = service.client.install(host.other(), rights: TarwinRights.defaultCreated)
    XCTAssertEqual(page(&service, handle: memory).result.status, status(3), "not a resource")
    let resources = Resources(host)
    var clockHolder = service
    let clock = clockHolder.client.install(resources.clock, rights: ResourceDirectory.maximumRights)
    XCTAssertEqual(
      page(&clockHolder, handle: clock).result.status, status(4), "the wrong resource")

    // A version the kernel does not know, a short buffer and a buffer
    // outside the user range are malformed calls.
    XCTAssertEqual(page(&service, version: 2).result.status, status(1))
    let small = service.calls.call(
      TarwinCall.powerEnergyAccounts,
      [service.power, 1, 0, Service.buffer, UInt64(EnergyAccountListing.recordBytes - 1)])
    XCTAssertEqual(small.status, status(7))
    XCTAssertEqual(small.detail, UInt64(EnergyAccountListing.recordBytes))
    XCTAssertEqual(
      page(&service, address: 0x200).result.status, status(1), "outside the user range")
    // The buffer's end is what the records the caller asked for need; a
    // count of zero rows is a valid empty answer.
    XCTAssertEqual(page(&service, bytes: EnergyAccountListing.recordBytes).result.status, 0)
  }

  func testScanningOnePageCostsTheSameAmongThousandsOfAccounts() {
    func measure(_ population: Int) -> Double {
      let host = Host(userWords: 4096, processes: population + 8)
      host.recording = false
      var service = fixture(host)
      for slot in 0..<population {
        // The accounts need no live processes here: what is measured is the
        // scan, and attribution is the koid the account was opened with.
        if let account = host.energy.pointee.openProcess(slot: slot, koid: UInt64(slot + 1_000)) {
          run(host, account, cpu: slot % 8, nanoseconds: 1_000)
        }
      }
      var best = UInt64.max
      for _ in 0..<10 {
        var cursor: UInt64 = 0
        // Walk one full scan; the cost of interest is the whole export,
        // page after page.
        let start = DispatchTime.now().uptimeNanoseconds
        repeat {
          let (result, _) = page(&service, cursor: cursor, records: 16)
          guard result.status == 0 else {
            XCTFail("the scan failed")
            return .infinity
          }
          cursor = result.second
        } while cursor != 0
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      }
      return Double(best) / Double((population + 15) / 16)
    }
    let small = measure(16)
    let large = measure(4096)
    print("energy scan ns/page with 16 and 4096 accounts: \(small) \(large)")
    // 256 times the accounts, 256 times the pages: a page must not cost more.
    XCTAssertLessThan(large, small * 6 + 20_000)
  }
}
