import Foundation
import TarwinABI
import TarwinSyscall
import XCTest

/// Describing device-local memory resolves two names, finds the range's
/// binding by hash, checks the span against the tree of described memory and
/// takes a pool record; a mapping finds its memory by name; a client's
/// withdrawal and a group's revocation walk only their own records. None of
/// it may cost more when thousands of other memories are described and
/// mapped from thousands of other slots (Tarwin §22.1: the kernel records
/// what the driver describes, it does not search for it).
final class DeviceMemorySpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one describe + map + unmap + release on a standing
  /// slot, for one describe + map + client withdrawal + release, and for one
  /// slot's create + describe + map + revocation, while `population` other
  /// slots each have a memory described and mapped into a client of their
  /// own: the fastest of equal batches, so a preemption on the shared host
  /// does not count.
  private func measure(population: Int) -> (cycle: Double, withdraw: Double, revoke: Double) {
    let failed = (Double.infinity, Double.infinity, Double.infinity)
    let host = Host(
      slots: population + 8, devices: population + 8, processes: population + 8,
      deviceMemory: population * 2 + 16)
    XCTAssertTrue(
      host.plug((1...population + 2).map { gpuWithMemory(UInt16($0), group: UInt64($0)) }))
    var driver = MemoryKernel(host, host.process(handles: population * 4 + 64))
    for id in 1...population {
      let range = driver.base.ranges(driver.base.slot(host.node(UInt16(id))))[1]
      let client = driver.base.client().name
      let made = driver.describe(range, client, UInt64(id % 60) * registerPage, registerPage)
      guard made.status == 0, driver.map(range, made.first, client).status == 0 else {
        XCTFail("the standing memory failed")
        return failed
      }
    }
    let standing = driver.base.ranges(driver.base.slot(host.node(UInt16(population + 1))))[1]
    let client = driver.base.client()
    let cycled = host.node(UInt16(population + 2))
    let machine = host.bootMachine
    let batches = 12
    let rounds = 300
    var cycle = UInt64.max
    var withdraw = UInt64.max
    var revoke = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for round in 0..<rounds {
        let made = driver.describe(
          standing, client.name, UInt64(round % 32) * registerPage, 2 * registerPage)
        let mapped = driver.map(standing, made.first, client.name)
        guard made.status == 0, mapped.status == 0, driver.unmap(standing, mapped.second) == 0,
          driver.release(standing, made.first) == 0
        else {
          XCTFail("the memory's cycle failed")
          return failed
        }
      }
      cycle = min(cycle, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = driver.describe(standing, client.name, 0, registerPage)
        guard made.status == 0, driver.map(standing, made.first, client.name).status == 0,
          host.deviceMemory.pointee.withdraw(client: client.header, machine: machine),
          driver.release(standing, made.first) == 0
        else {
          XCTFail("the withdrawal failed")
          return failed
        }
      }
      withdraw = min(withdraw, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        let slot = driver.base.slot(cycled)
        let ranges = driver.base.mmio.call(
          TarwinCall.deviceSlotMmioRanges, [slot, Host.userBase, 16])
        let registers = host.words[0]
        let range = host.words[1]
        let made = driver.describe(range, client.name, 0, registerPage)
        guard ranges.status == 0, made.status == 0,
          driver.map(range, made.first, client.name).status == 0,
          driver.base.handles.call(TarwinCall.handleClose, [slot]).status == 0
        else {
          XCTFail("the slot's memory failed")
          return failed
        }
        host.settleAll()
        guard driver.map(range, made.first, client.name).status == status(70),
          driver.base.handles.call(TarwinCall.handleClose, [range]).status == 0,
          driver.base.handles.call(TarwinCall.handleClose, [registers]).status == 0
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
      }
    }
    guard host.deviceMemory.pointee.memoryCount == population,
      host.deviceMemory.pointee.mappingCount == population,
      host.board.memoryMappings.count == population
    else {
      XCTFail("the standing memory did not survive")
      return failed
    }
    let per = Double(rounds)
    return (Double(cycle) / per, Double(withdraw) / per, Double(revoke) / per)
  }

  func testDeviceMemoryCostsTheSameHoweverMuchIsDescribedAndMapped() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_000)
    print(
      "KernelDeviceMemorySpace describe+map+unmap+release: \(small.cycle) ns at 16 memories, \(large.cycle) ns at 4000"
    )
    print(
      "KernelDeviceMemorySpace describe+map+withdraw+release: \(small.withdraw) ns at 16 memories, \(large.withdraw) ns at 4000"
    )
    print(
      "KernelDeviceMemorySpace slot+describe+map+revoke: \(small.revoke) ns at 16 memories, \(large.revoke) ns at 4000"
    )
    XCTAssertLessThan(large.cycle, small.cycle * 4)
    XCTAssertLessThan(large.withdraw, small.withdraw * 4)
    XCTAssertLessThan(large.revoke, small.revoke * 4)
  }
}
