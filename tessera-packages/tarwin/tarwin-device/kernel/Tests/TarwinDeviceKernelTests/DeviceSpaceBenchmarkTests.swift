import Foundation
import TarwinABI
import TarwinDevice
import TarwinSyscall
import XCTest

/// A slot operation resolves a name, finds the slot object and its registry
/// node, and reaches the device; creating and closing a slot assigns and
/// revokes a group. None of it may cost more when thousands of other devices
/// are enumerated and assigned (Tarwin §19.1, §19.2: nothing walks the
/// device population).
final class DeviceSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one configuration read through a slot, and for one
  /// create + write + close (assignment, isolation, an access, the whole
  /// teardown), while `population` other devices are assigned: the fastest
  /// of equal batches, so a preemption on the shared host does not count.
  private func measure(population: Int) -> (read: Double, life: Double) {
    let host = Host(slots: population + 8, devices: population + 8)
    XCTAssertTrue(
      host.plug((1...population + 2).map { function(UInt16($0), group: UInt64($0)) }))
    var driver = DeviceKernel(host, host.process(handles: population + 16))
    for id in 1...population { _ = driver.slot(host.node(UInt16(id))) }
    let standing = driver.slot(host.node(UInt16(population + 1)))
    let cycled = host.node(UInt16(population + 2))
    XCTAssertEqual(host.devices.pointee.slotCount, population + 1)
    let batches = 20
    let rounds = 1_000
    var read = UInt64.max
    var life = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard driver.read(standing, 0).status == 0 else {
          XCTFail("the read failed")
          return (.infinity, .infinity)
        }
      }
      read = min(read, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let made = driver.devices.createSlot(root: driver.root, node: cycled, driver: driver.me)
        guard made.status == 0, driver.write(made.first, 0x40, UInt64(round)).status == 0,
          driver.call(TarwinCall.handleClose, [made.first]).status == 0
        else {
          XCTFail("the slot's life failed")
          return (.infinity, .infinity)
        }
      }
      life = min(life, Self.nanoseconds() - start)
      // Keep what the test's hardware remembers from growing with the run.
      host.board.note {
        $0.teardown.removeAll(keepingCapacity: true)
        $0.isolated.removeAll(keepingCapacity: true)
        $0.recorded.removeAll(keepingCapacity: true)
      }
    }
    return (Double(read) / Double(rounds), Double(life) / Double(rounds))
  }

  func testASlotCostsTheSameHoweverManyDevicesAreAssigned() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_000)
    print("KernelDeviceSpace config read: \(small.read) ns at 16 slots, \(large.read) ns at 4000")
    print(
      "KernelDeviceSpace create+write+close: \(small.life) ns at 16 slots, \(large.life) ns at 4000"
    )
    XCTAssertLessThan(large.read, small.read * 4)
    XCTAssertLessThan(large.life, small.life * 4)
  }
}
