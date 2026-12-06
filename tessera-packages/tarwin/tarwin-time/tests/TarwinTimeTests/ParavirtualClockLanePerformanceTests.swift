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
  /// translation, one write and one readback, and never touches the global
  /// wall-clock MSR.
  func testSystemTimeSetupValidationBenchmarkAtPhysicalLimit() {
    let memory = Memory()
    let host = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
      stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    var completed = 0
    var translations = 0
    var writes = 0
    var reads = 0
    var wrongTraffic = 0
    measure {
      completed = 0
      translations = 0
      writes = 0
      reads = 0
      wrongTraffic = 0
      for cpu in UInt64(0)..<4_096 {
        let outcome = unsafe ParavirtualClockLanes.systemTimeX64ForCurrentCPU(
          cpu: cpu, cpuCount: 4_096, address: 0x7040, physicalBits: 48,
          record: UnsafeRawPointer(memory.record), hypervisor: host,
          translate: { pointer in
            translations += 1
            return pointer == UnsafeRawPointer(memory.record) ? 0x7040 : nil
          },
          writeMSR: { msr, value in
            writes += 1
            if msr != ParavirtualGuestABI.x64SystemTimeMSR || value != 0x7041 {
              wrongTraffic += 1
            }
            return true
          },
          readMSR: { msr in
            reads += 1
            if msr != ParavirtualGuestABI.x64SystemTimeMSR { wrongTraffic += 1 }
            return 0x7041
          })
        if case .bound = outcome { completed += 1 }
      }
    }
    XCTAssertEqual(completed, 4_096)
    XCTAssertEqual(translations, 4_096)
    XCTAssertEqual(writes, 4_096)
    XCTAssertEqual(reads, 4_096)
    XCTAssertEqual(wrongTraffic, 0)
  }
}
