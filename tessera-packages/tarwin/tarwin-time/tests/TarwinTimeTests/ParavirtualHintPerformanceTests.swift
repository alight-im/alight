import TarwinTime
import XCTest

final class ParavirtualHintPerformanceTests: XCTestCase {
  /// Encoding is fixed-register composition with no scan or allocation. Run
  /// it across the whole 4,096-CPU physical limit so a future implementation
  /// that scales with machine history or target count is visible in CI's
  /// benchmark baseline rather than hidden by a one-CPU smoke test.
  func testHintEncodingBenchmarkAtPhysicalLimit() {
    let hypervisor = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: true, kick: true, yield: true,
      featureBase: ParavirtualGuestABI.x64CompatibleBase)
    var missed = false
    measure {
      for round in UInt64(0)..<128 {
        for cpu in UInt64(0)..<4_096 {
          let hint: ParavirtualDirectedHint = (cpu + round) & 1 == 0 ? .kick : .yield
          let architecture: ParavirtualHintArchitecture = switch (cpu + round) % 3 {
          case 0: .x64
          case 1: .arm
          default: .rv64
          }
          if case .available = ParavirtualHints.encoding(
            hint, architecture: architecture, cpu: cpu, cpuCount: 4_096,
            hypervisor: hypervisor)
          {
            continue
          }
          missed = true
        }
      }
    }
    XCTAssertFalse(missed)
  }
}
