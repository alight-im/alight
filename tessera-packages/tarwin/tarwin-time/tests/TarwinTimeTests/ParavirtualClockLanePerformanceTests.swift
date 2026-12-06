import TarwinTime
import XCTest

final class ParavirtualClockLanePerformanceTests: XCTestCase {
  private final class Memory: @unchecked Sendable {
    let record = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 4)

    init() {
      record.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    }

    deinit { record.deallocate() }
  }

  /// Lane setup admission is CPU-local fixed arithmetic. Iterating every CPU
  /// at the architectural machine limit exposes accidental machine-wide scans
  /// while the closure counts prove each accepted lane performs exactly one
  /// write/readback pair and never touches the global wall-clock MSR.
  func testSystemTimeSetupValidationBenchmarkAtPhysicalLimit() {
    let memory = Memory()
    let host = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    var completed = 0
    measure {
      completed = 0
      for cpu in UInt64(0)..<4_096 {
        var writes: [UInt32] = []
        var reads = 0
        let outcome = unsafe ParavirtualClockLanes.systemTimeX64ForCurrentCPU(
          cpu: cpu, cpuCount: 4_096, address: 0x7040, physicalBits: 48,
          record: UnsafeRawPointer(memory.record), hypervisor: host,
          writeMSR: { msr, value in
            writes.append(msr)
            return value == 0x7041
          },
          readMSR: { _ in
            reads += 1
            return 0x7041
          })
        if case .bound = outcome,
          writes == [ParavirtualGuestABI.x64SystemTimeMSR], reads == 1
        {
          completed += 1
        }
      }
    }
    XCTAssertEqual(completed, 4_096)
  }
}
