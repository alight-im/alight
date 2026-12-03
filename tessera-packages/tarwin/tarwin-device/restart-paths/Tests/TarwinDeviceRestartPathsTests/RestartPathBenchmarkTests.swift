import Foundation
import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinDeviceKernel
import TarwinDeviceRestartPaths
import XCTest

/// A restart reaches the queues of its own device through the group index:
/// neither it, attaching a path nor detaching one may cost more when
/// thousands of other devices have paths attached (Tarwin §19.6).
final class RestartPathBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one whole restart of a device with one block queue
  /// holding four requests (kept, torn down, replayed to the replacement),
  /// and for one attach + budget lookup + detach, while `population` other
  /// devices each have a path attached: the fastest of equal batches, so a
  /// preemption on the shared host does not count.
  private func measure(population: Int) -> (restart: Double, attach: Double) {
    let rig = Rig(groups: 4, paths: population + 8)
    for other in 1...population {
      // Paths of other devices, with no queue behind them: a restart that
      // touched one would ask the machine for it and be seen below.
      guard
        (other & 1 == 0
          ? rig.paths.pointee.attachBlock(group: UInt64(other), name: UInt64(other))
          : rig.paths.pointee.attachNetwork(
            group: UInt64(other), name: UInt64(other), receiveQueues: 1)) != nil
      else {
        XCTFail("the table refused a path")
        return (.infinity, .infinity)
      }
    }
    let group = UInt64(population + 1)
    let name = group
    _ = rig.blockQueue(name, group: group)
    let queue = rig.machine.block[name]!
    var ports = rig.ports()
    for key in 0..<4 {
      let command = BlockCommand(
        op: .read, lba: UInt64(key), blocks: 1, qos: .interactive, queue: 0)
      guard queue.pointee.submit(command, object: 9, key: UInt64(key), port: 7, ports: &ports) != 0
      else {
        XCTFail("the queue refused a request")
        return (.infinity, .infinity)
      }
    }
    rig.machine.attached.insert(name)
    var epoch: UInt64 = 1
    XCTAssertEqual(rig.admit(group, epoch: epoch), .tracked)
    let batches = 20
    let rounds = 500
    var restart = UInt64.max
    var attach = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        rig.tearDown(group)
        epoch += 1
        guard case .resumed = rig.admit(group, epoch: epoch) else {
          XCTFail("the replacement did not resume the device")
          return (.infinity, .infinity)
        }
      }
      restart = min(restart, Self.nanoseconds() - start)
      guard rig.machine.events.filter({ $0.hasPrefix("block-resumed") }).count == rounds else {
        XCTFail("a restart did not replay, or reached another device's path")
        return (.infinity, .infinity)
      }
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let other = UInt64(population + 2 + round % 4)
        guard let path = rig.paths.pointee.attachBlock(group: other, name: other),
          rig.paths.pointee.budget(of: other) != nil, rig.paths.pointee.detach(path)
        else {
          XCTFail("the path's life failed")
          return (.infinity, .infinity)
        }
      }
      attach = min(attach, Self.nanoseconds() - start)
      rig.machine.events.removeAll(keepingCapacity: true)
      rig.machine.diagnostics.removeAll(keepingCapacity: true)
      rig.machine.reports.removeAll(keepingCapacity: true)
    }
    return (Double(restart) / Double(rounds), Double(attach) / Double(rounds))
  }

  func testARestartAndAPathsLifeCostTheSameHoweverManyPathsAreAttached() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 100_000)
    print(
      "DeviceDataPathHardware restart: \(small.restart) ns beside 16 paths, "
        + "\(large.restart) ns beside 100000")
    print(
      "DeviceDataPaths attach+budget+detach: \(small.attach) ns beside 16 paths, "
        + "\(large.attach) ns beside 100000")
    XCTAssertLessThan(large.restart, small.restart * 4)
    XCTAssertLessThan(large.attach, small.attach * 4)
  }
}
