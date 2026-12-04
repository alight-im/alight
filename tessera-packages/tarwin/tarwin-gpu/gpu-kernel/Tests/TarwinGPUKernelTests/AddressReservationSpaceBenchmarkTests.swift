import Foundation
import TarwinCallKernel
import TarwinGPU
import TarwinGPUKernel
import TarwinSyscall
import XCTest

/// `DeviceSlot.reserveAddresses` and `releaseAddresses` find the client's
/// table and the reservation's record by hash and place the range in the
/// client's own tree; a client's withdrawal walks only its own records. None
/// of them may cost more as other processes hold address spaces (Tarwin
/// §22.1 rule 3: every client of every GPU driver has at least one).
final class AddressReservationSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one reserve + release for a client that holds four
  /// other address spaces, and for one fresh client's reserve + exit
  /// withdrawal, while `population` other processes each hold four address
  /// spaces: the fastest of equal batches, so a preemption on the shared
  /// host does not count.
  private func measure(population: Int) -> (cycle: Double, withdraw: Double) {
    let failed = (Double.infinity, Double.infinity)
    let granule: UInt64 = 1 << 21
    let host = Host(
      slots: 4, processes: population + 16, addressTables: population + 4,
      addressesPerProcess: 8, addressGrants: population * 4 + 16, addressGranule: granule)
    XCTAssertTrue(host.plug([gpu(1, group: 7), gpu(2, group: 8)]))
    var driver = AddressKernel(host, host.process(handles: population + 64))
    let slot = driver.base.slot(host.node(1))
    for _ in 0..<population {
      let client = driver.client().name
      for _ in 0..<4 where driver.reserve(slot, client, granule).status != 0 {
        XCTFail("a standing reservation failed")
        return failed
      }
    }
    let standing = driver.client().name
    for _ in 0..<4 { _ = driver.reserved(slot, standing, granule) }
    let visitor = driver.client()
    let machine = host.bootMachine
    let batches = 12
    let rounds = 300
    var cycle = UInt64.max
    var withdraw = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = driver.reserve(slot, standing, 2 * granule)
        guard made.status == 0, driver.release(slot, standing, made.first) == 0 else {
          XCTFail("the cycle failed")
          return failed
        }
      }
      cycle = min(cycle, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard driver.reserve(slot, visitor.name, granule).status == 0 else {
          XCTFail("the visitor's reservation failed")
          return failed
        }
        host.addresses.pointee.withdraw(client: visitor.state.pointee.header, machine: machine)
      }
      withdraw = min(withdraw, Self.nanoseconds() - start)
    }
    XCTAssertEqual(host.addresses.pointee.reservationCount, population * 4 + 4)
    let per = Double(rounds)
    return (Double(cycle) / per, Double(withdraw) / per)
  }

  func testReservingCostsTheSameHoweverManyProcessesHoldAddressSpaces() {
    let small = measure(population: 16)
    let large = measure(population: 4000)
    print(
      "KernelAddressReservationSpace reserve+release: \(small.cycle) ns at 16 processes, \(large.cycle) ns at 4000"
    )
    print(
      "KernelAddressReservationSpace reserve+withdraw: \(small.withdraw) ns at 16 processes, \(large.withdraw) ns at 4000"
    )
    XCTAssertLessThan(large.cycle, small.cycle * 4)
    XCTAssertLessThan(large.withdraw, small.withdraw * 4)
  }
}
