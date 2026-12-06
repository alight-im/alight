import TarwinTime
import XCTest

final class ParavirtualStealLanePerformanceTests: XCTestCase {
  private final class Memory: @unchecked Sendable {
    let storage = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)

    init() {
      storage.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
      storage.storeBytes(of: UInt64(7), toByteOffset: 0, as: UInt64.self)
      storage.storeBytes(of: UInt32(2), toByteOffset: 8, as: UInt32.self)
    }

    deinit { storage.deallocate() }
  }

  /// Lane evidence reads are scheduler-fast-path operations: bounded loads,
  /// no allocation and no scan of machine state. Reading at a large-machine
  /// accounting sweep's scale makes accidental per-CPU or heap behavior
  /// visible in the baseline.
  func testEvidenceReadBenchmarkAtMachineScale() {
    let memory = Memory()
    guard
      let lane = unsafe ParavirtualStealLane(
        cpu: 0, cpuCount: 4_096, format: .x64, record: UnsafeRawPointer(memory.storage))
    else {
      XCTFail("aligned record must bind")
      return
    }
    var total: UInt64 = 0
    measure {
      total = 0
      for _ in 0..<100_000 {
        if let evidence = lane.evidence(barrier: {}) {
          total &+= evidence.sample.stolen
        }
      }
    }
    XCTAssertEqual(total, 700_000)
  }

  /// Setup validation is CPU-local fixed arithmetic. Iterating every CPU in
  /// the architectural limit exposes any accidental machine-wide scan while
  /// the MSR closure count proves the composition performs exactly one write
  /// and readback pair per lane.
  func testX64SetupValidationBenchmarkAtPhysicalLimit() {
    let memory = Memory()
    var completed = 0
    measure {
      completed = 0
      for cpu in UInt64(0)..<4_096 {
        var writes = 0
        var reads = 0
        let outcome = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
          cpu: cpu, cpuCount: 4_096, address: 0x6000, physicalBits: 48,
          record: UnsafeRawPointer(memory.storage),
          hypervisor: ParavirtualHypervisor(
            tarwin: true, clock: true, stealTime: true, kick: false, yield: false,
            featureBase: ParavirtualGuestABI.x64CompatibleBase),
          writeMSR: { _, _ in
            writes += 1
            return true
          },
          readMSR: { _ in
            reads += 1
            return 0x6001
          })
        if case .bound = outcome, writes == 1, reads == 1 {
          completed += 1
        }
      }
    }
    XCTAssertEqual(completed, 4_096)
  }
}
