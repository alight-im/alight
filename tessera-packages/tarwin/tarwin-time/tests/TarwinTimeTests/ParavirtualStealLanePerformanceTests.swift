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
  /// the closure counts prove the composition performs exactly one translation,
  /// one write and one readback per lane.
  func testX64SetupValidationBenchmarkAtPhysicalLimit() {
    let memory = Memory()
    let host = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: true, kick: false, yield: false,
      featureBase: ParavirtualGuestABI.x64CompatibleBase)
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
        let outcome = unsafe ParavirtualStealLanes.x64ForCurrentCPU(
          cpu: cpu, cpuCount: 4_096, address: 0x6000, physicalBits: 48,
          record: UnsafeRawPointer(memory.storage), hypervisor: host,
          translate: { pointer in
            translations += 1
            return pointer == UnsafeRawPointer(memory.storage) ? 0x6000 : nil
          },
          writeMSR: { msr, value in
            writes += 1
            if msr != ParavirtualGuestABI.x64StealTimeMSR || value != 0x6001 {
              wrongTraffic += 1
            }
            return true
          },
          readMSR: { msr in
            reads += 1
            if msr != ParavirtualGuestABI.x64StealTimeMSR { wrongTraffic += 1 }
            return 0x6001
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

  /// rv64 setup is the same CPU-local fixed-validation shape as x64. At the
  /// architectural machine limit the composition must perform exactly one
  /// translation and one ECALL per accepted lane, never scan unrelated CPUs.
  func testRv64SetupValidationBenchmarkAtPhysicalLimit() {
    let memory = Memory()
    let host = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: true, kick: false, yield: false,
      featureBase: 0)
    var completed = 0
    var translations = 0
    var calls = 0
    var wrongTraffic = 0
    measure {
      completed = 0
      translations = 0
      calls = 0
      wrongTraffic = 0
      for cpu in UInt64(0)..<4_096 {
        let outcome = unsafe ParavirtualStealLanes.rv64ForCurrentCPU(
          cpu: cpu, cpuCount: 4_096, address: 0x8000_1000, physicalBits: 41,
          record: UnsafeRawPointer(memory.storage), hypervisor: host,
          translate: { pointer in
            translations += 1
            return pointer == UnsafeRawPointer(memory.storage) ? 0x8000_1000 : nil
          },
          ecall: { a7, a6, a0, a1, a2 in
            calls += 1
            if a7 != ParavirtualGuestABI.sbiStealTime || a6 != 0
              || a0 != 0x8000_1000 || a1 != 0 || a2 != 0
            {
              wrongTraffic += 1
            }
            return (0, 0)
          })
        if case .bound = outcome { completed += 1 }
      }
    }
    XCTAssertEqual(completed, 4_096)
    XCTAssertEqual(translations, 4_096)
    XCTAssertEqual(calls, 4_096)
    XCTAssertEqual(wrongTraffic, 0)
  }
}
