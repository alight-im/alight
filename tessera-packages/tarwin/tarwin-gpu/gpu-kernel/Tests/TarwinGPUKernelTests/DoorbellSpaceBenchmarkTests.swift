import Foundation
import TarwinABI
import TarwinSyscall
import XCTest

/// A grant resolves two names, finds the range's binding and the page's
/// record by hash and takes a pool record; a client's withdrawal and a
/// group's revocation walk only their own grants. None of it may cost more
/// when thousands of other doorbells are granted from thousands of other
/// slots (Tarwin §22.3: the grant is recorded so it is revoked with the
/// slot, not found by a search).
final class DoorbellSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one grant + client withdrawal on a standing slot, and
  /// for one slot's create + two grants + revocation, while `population`
  /// other slots each have a page granted to a client of their own: the
  /// fastest of equal batches, so a preemption on the shared host does not
  /// count.
  private func measure(population: Int) -> (grant: Double, revoke: Double) {
    let failed = (Double.infinity, Double.infinity)
    let host = Host(
      slots: population + 8, devices: population + 8, processes: population + 8,
      doorbells: population + 8)
    XCTAssertTrue(host.plug((1...population + 2).map { gpu(UInt16($0), group: UInt64($0)) }))
    for id in 1...population + 2 { host.board.designate(UInt16(id)) }
    var driver = DoorbellKernel(host, host.process(handles: population * 4 + 64))
    for id in 1...population {
      let ranges = driver.ranges(driver.slot(host.node(UInt16(id))))
      guard driver.grant(ranges[0], driver.client().name, 2 * registerPage) == 0 else {
        XCTFail("the standing grants failed")
        return failed
      }
    }
    let standing = driver.ranges(driver.slot(host.node(UInt16(population + 1))))[0]
    let client = driver.client()
    let cycled = host.node(UInt16(population + 2))
    let machine = host.bootMachine
    let batches = 12
    let rounds = 300
    var grant = UInt64.max
    var revoke = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard driver.grant(standing, client.name, 2 * registerPage) == 0,
          host.doorbells.pointee.withdraw(client: client.header, machine: machine)
        else {
          XCTFail("the grant failed")
          return failed
        }
      }
      grant = min(grant, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        let slot = driver.slot(cycled)
        let made = driver.mmio.call(TarwinCall.deviceSlotMmioRanges, [slot, Host.userBase, 16])
        let range = host.words[0]
        guard made.status == 0, driver.grant(range, client.name, 2 * registerPage) == 0,
          driver.grant(range, client.name, 3 * registerPage) == 0,
          driver.handles.call(TarwinCall.handleClose, [slot]).status == 0
        else {
          XCTFail("the slot's grants failed")
          return failed
        }
        host.settleAll()
        guard driver.grant(range, client.name, 2 * registerPage) == status(70),
          driver.handles.call(TarwinCall.handleClose, [range]).status == 0,
          driver.handles.call(TarwinCall.handleClose, [host.words[1]]).status == 0
        else {
          XCTFail("the revocation did not reach the range")
          return failed
        }
      }
      revoke = min(revoke, Self.nanoseconds() - start)
      host.board.note {
        $0.teardown.removeAll(keepingCapacity: true)
        $0.isolated.removeAll(keepingCapacity: true)
        $0.recorded.removeAll(keepingCapacity: true)
        $0.doorbellEnforcements.removeAll(keepingCapacity: true)
      }
    }
    guard host.doorbells.pointee.grantCount == population, host.board.maps.count == population
    else {
      XCTFail("the standing grants did not survive")
      return failed
    }
    let per = Double(rounds)
    return (Double(grant) / per, Double(revoke) / per)
  }

  func testAGrantCostsTheSameHoweverManyDoorbellsAndSlotsExist() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_000)
    print(
      "KernelDoorbellSpace grant+withdraw: \(small.grant) ns at 16 grants, \(large.grant) ns at 4000"
    )
    print(
      "KernelDoorbellSpace slot+2 grants+revoke: \(small.revoke) ns at 16 grants, \(large.revoke) ns at 4000"
    )
    XCTAssertLessThan(large.grant, small.grant * 4)
    XCTAssertLessThan(large.revoke, small.revoke * 4)
  }
}
