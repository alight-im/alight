import TarwinTime
import TarwinTimeDeep
import XCTest

private final class BenchmarkParavirtualPort: DeepParavirtualX64Port {
  let clockLane: X64ParavirtualClockLane
  let hypervisor: ParavirtualHypervisor
  var rawCounter: UInt64 = 1_000

  init(record: UnsafeRawPointer) {
    self.clockLane = unsafe X64ParavirtualClockLane(cpu: 0, cpuCount: 1, record: record)!
    self.hypervisor = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
  }

  func readRawCounter() -> UInt64 { rawCounter }
  func memoryBarrier() {}
}

private struct BenchmarkRawDeadlineHardware: DeepDeadlineTimerHardware {
  var programmed: UInt64 = 0
  mutating func readCounter() -> UInt64 { 0 }
  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programmed = counter
    return true
  }
  mutating func cancelDeadline() { programmed = 0 }
}

final class ParavirtualTimerHardwarePerformanceTests: XCTestCase {
  /// Reading and programming through the boundary are fixed-size record
  /// rendezvous plus exact inverse arithmetic. Drive the physical CPU limit
  /// with varying targets so any allocation, retry scan or input-dependent
  /// search is visible in CI's benchmark baseline.
  func testParavirtualReadAndProgramBenchmarkAtPhysicalLimit() {
    let memory = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    defer { memory.deallocate() }
    memory.storeBytes(of: UInt32(1), as: UInt32.self)
    memory.storeBytes(of: UInt64(1_000), toByteOffset: 8, as: UInt64.self)
    memory.storeBytes(of: UInt64(5_000), toByteOffset: 16, as: UInt64.self)
    memory.storeBytes(of: UInt32(0xaaaa_aaab), toByteOffset: 24, as: UInt32.self)
    memory.storeBytes(of: Int8(0), toByteOffset: 28, as: Int8.self)
    memory.storeBytes(of: UInt8(1), toByteOffset: 29, as: UInt8.self)
    memory.storeBytes(of: UInt32(2), as: UInt32.self)

    let port = BenchmarkParavirtualPort(record: UnsafeRawPointer(memory))
    guard var adapter = unsafe DeepParavirtualX64TimerHardware(
      port: port, architectural: BenchmarkRawDeadlineHardware())
    else {
      XCTFail("stable evidence refused adapter construction")
      return
    }
    var total = UInt64(0)
    var failures = 0
    measure {
      failures = 0
      for _ in 0..<64 {
        for cpu in UInt64(0)..<4_096 {
          port.rawCounter = 1_000 + cpu
          let synthetic = adapter.readCounter()
          if !adapter.programDeadline(synthetic + 1_000 + (cpu & 255)) { failures += 1 }
          total &+= adapter.architectural.programmed
        }
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertNotEqual(total, 0)
  }
}
