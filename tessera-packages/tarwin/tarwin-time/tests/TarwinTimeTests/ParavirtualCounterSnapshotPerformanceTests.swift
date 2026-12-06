import TarwinTime
import XCTest

final class ParavirtualCounterSnapshotPerformanceTests: XCTestCase {
  /// A snapshot is two bounded consistent-record copies, two counter reads and
  /// exact fixed-point conversion. Drive the physical CPU limit with distinct
  /// counter instants so any retry scan, allocation or input-dependent loop in
  /// the rendezvous is visible in CI's benchmark baseline.
  func testCounterSnapshotBenchmarkAtPhysicalLimit() {
    let memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    defer { memory.deallocate() }
    memory.storeBytes(of: UInt32(1), as: UInt32.self)
    memory.storeBytes(of: UInt64(1_000), toByteOffset: 8, as: UInt64.self)
    memory.storeBytes(of: UInt64(5_000), toByteOffset: 16, as: UInt64.self)
    memory.storeBytes(of: UInt32(1 << 31), toByteOffset: 24, as: UInt32.self)
    memory.storeBytes(of: Int8(1), toByteOffset: 28, as: Int8.self)
    memory.storeBytes(of: UInt8(1), toByteOffset: 29, as: UInt8.self)
    memory.storeBytes(of: UInt32(2), as: UInt32.self)

    let hypervisor = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: true, kick: false, yield: false,
      stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    var counter = UInt64(1_000)
    var deadlineTotal = UInt64(0)
    measure {
      for _ in 0..<128 {
        for cpu in UInt64(0)..<4_096 {
          counter = 1_000 + cpu
          guard let snapshot = ParavirtualCounterSnapshot.read(
            clockRecord: UnsafeRawPointer(memory), hypervisor: hypervisor,
            counter: {
              counter += 1
              return counter
            },
            barrier: {})
          else {
            XCTFail("a stable host record refused a counter snapshot")
            return
          }
          if let deadline = snapshot.counterDeadline(systemTime: snapshot.systemTime + 256) {
            deadlineTotal &+= deadline.counter
          }
        }
      }
    }
    XCTAssertNotEqual(deadlineTotal, 0)
  }
}
