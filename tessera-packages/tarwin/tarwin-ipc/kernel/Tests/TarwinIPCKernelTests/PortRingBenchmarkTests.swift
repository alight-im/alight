import Foundation
import Synchronization
import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinSyscall
import XCTest

/// One operation through a port's rings is a record written by the process,
/// one `Port.enter` and a record read back. Creating a ring-backed port pins
/// one range and takes one pool slot. Neither may cost more when tens of
/// thousands of other ports are open (Tarwin §10.5, §16.3).
final class PortRingBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one submit + enter + completion on a standing ring
  /// port, and for one ring-backed create + close, while `population` other
  /// ports stay open: the fastest of equal batches.
  private func measure(population: Int) -> (operation: Double, life: Double) {
    let host = Host(channels: 1, ports: population + 64, portCapacity: 4)
    let process = host.process(handles: population + 16)
    var user = RingUser(host, process)
    for _ in 0..<population { _ = user.kernel.create() }
    let standing = host.memory(bytes: Int(RingUser.length), in: process)
    let scratch = host.memory(bytes: Int(RingUser.length), in: process)
    let port = user.create(memory: standing.name).first
    let shared = UnsafeBufferPointer(standing.bytes.bindMemory(to: Atomic<UInt32>.self))
    var submit = RingEndpoint(fresh: shared, completion: false, producer: true)!
    var complete = RingEndpoint(fresh: shared, completion: true, producer: false)!
    var record = RingRecord()
    let batches = 20
    let rounds = 2_000
    var operation = UInt64.max
    var life = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for round in 0..<rounds {
        let frame = PortSubmissionFrame(
          key: UInt64(round), opcode: PortCallSubmission.opcode(call: RingSumCalls.sumCall)!,
          object: UInt64(round), deadline: 0, argument0: 1)
        guard case .transferred = submit.push(frame.record()), user.enter(port) == 0,
          case .transferred = complete.pop(into: &record),
          record.words[8] == UInt32(round + 1)
        else {
          XCTFail("the operation was lost")
          return (.infinity, .infinity)
        }
      }
      operation = min(operation, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds / 10 {
        let made = user.create(memory: scratch.name)
        guard made.status == 0 else {
          XCTFail("the range was still pinned or the pool ran out")
          return (.infinity, .infinity)
        }
        user.kernel.close(made.first)
        user.kernel.ports.settle()
      }
      life = min(life, Self.nanoseconds() - start)
    }
    return (Double(operation) / Double(rounds), Double(life) / Double(rounds / 10))
  }

  func testARingOperationCostsTheSameHoweverManyPortsAreOpen() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print(
      "KernelPortContext ring submit+enter+completion: \(small.operation) ns at 16 open, \(large.operation) ns at 16384"
    )
    print(
      "KernelPortContext ring create+close: \(small.life) ns at 16 open, \(large.life) ns at 16384")
    XCTAssertLessThan(large.operation, small.operation * 4)
    XCTAssertLessThan(large.life, small.life * 4)
  }
}
