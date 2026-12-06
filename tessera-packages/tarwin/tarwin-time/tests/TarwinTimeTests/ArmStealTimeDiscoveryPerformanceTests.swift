import TarwinTime
import XCTest

final class ArmStealTimeDiscoveryPerformanceTests: XCTestCase {
  /// Discovery is boot-time fixed-register composition plus bounded integer
  /// validation. Exercise it once for every CPU at the physical limit so an
  /// implementation that scans machine state or allocates behind the closure
  /// is visible in the benchmark baseline.
  func testDiscoveryValidationBenchmarkAtPhysicalLimit() {
    let hypervisor = ParavirtualHypervisor(
      tarwin: false, clock: true, stealTime: true, kick: false, yield: false,
      featureBase: 0)
    var missed = false
    measure {
      for round in UInt64(0)..<128 {
        for cpu in UInt64(0)..<4_096 {
          let outcome = ArmStealTimeDiscovery.invokeForCurrentCPU(
            cpu: cpu, cpuCount: 4_096, intermediatePhysicalBits: 48,
            hypervisor: hypervisor
          ) { _, _ in
            [0x1_0000 + ((cpu + round) << 12), 0, 0, 0]
          }
          if case .bound = outcome {
            continue
          }
          missed = true
        }
      }
    }
    XCTAssertFalse(missed)
  }
}
