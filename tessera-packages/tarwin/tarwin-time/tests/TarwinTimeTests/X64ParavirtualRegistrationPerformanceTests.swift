import TarwinTime
import XCTest

final class X64ParavirtualRegistrationPerformanceTests: XCTestCase {
  /// Secondary-vCPU system-time registration is fixed-operand validation,
  /// one write and one readback. Drive the physical CPU limit so a hidden
  /// machine scan or allocation in the composition is visible in CI's
  /// benchmark baseline.
  func testSecondaryClockRegistrationBenchmarkAtPhysicalLimit() {
    let hypervisor = ParavirtualHypervisor(
      tarwin: true, clock: true, stealTime: true, kick: false, yield: false,
      stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    var readback = UInt64(0)
    var missed = false
    measure {
      for round in UInt64(0)..<128 {
        for cpu in UInt64(0)..<4_096 {
          let address = 0x1000 + ((cpu + round) << 5)
          guard let plan = X64ParavirtualRegistration.systemTime(
            address: address, physicalBits: 48, hypervisor: hypervisor)
          else {
            missed = true
            continue
          }
          let outcome = X64ParavirtualRegistrationExecution.invokeSystemTime(
            plan,
            writeMSR: { _, value in
              readback = value
              return true
            },
            readMSR: { _ in readback })
          if outcome != .completed { missed = true }
        }
      }
    }
    XCTAssertFalse(missed)
  }
}
