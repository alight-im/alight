import Foundation
import TarwinObject
import TarwinPower
import TarwinPowerKernel
import TarwinSyscall
import XCTest

/// §9.4: the power service's CPU power policy can place a frequency
/// ceiling under what thermal management allows. `Power.setFrequencyCeiling`
/// is how that decision reaches the cluster governors (decision PW-113).
final class PowerFrequencyCallTests: XCTestCase {
  private static func nanoseconds() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

  private func service(_ host: Host) -> Service {
    Service(host, Resources(host))
  }

  func testACeilingProgramsTheClusterBelowItsThermalMaximumAndZeroClearsIt() {
    let host = Host()
    var service = service(host)
    XCTAssertEqual(host.frequencyClusters[0].maximumHz, 2_000_000_000)
    XCTAssertEqual(host.frequencyClusters[0].policyCeilingHz, 0)

    let result = service.calls.call(
      TarwinCall.powerSetFrequencyCeiling, [service.power, 0, 1_250_000_000])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(host.frequencyClusters[0].policyCeilingHz, 1_200_000_000)
    XCTAssertEqual(host.frequencyClusters[0].maximumHz, 1_200_000_000)
    XCTAssertEqual(host.read { $0.programmedMaximums[0] }, 1_200_000_000)

    // A ceiling above the band's certified maximum does not raise the
    // cluster: thermal management still owns that bound.
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetFrequencyCeiling, [service.power, 0, 3_000_000_000]).status, 0)
    XCTAssertEqual(host.frequencyClusters[0].maximumHz, 2_000_000_000)
    XCTAssertEqual(host.read { $0.programmedMaximums[0] }, 2_000_000_000)

    // Zero is no policy ceiling; the thermal band's maximum is programmed.
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerSetFrequencyCeiling, [service.power, 0, 0]).status, 0)
    XCTAssertEqual(host.frequencyClusters[0].policyCeilingHz, 0)
    XCTAssertEqual(host.frequencyClusters[0].maximumHz, 2_000_000_000)
    XCTAssertEqual(host.read { $0.programmedMaximums[0] }, 2_000_000_000)
  }

  func testCeilingsArePerClusterAndAnUnknownClusterIsInvalid() {
    let host = Host()
    var service = service(host)
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetFrequencyCeiling, [service.power, 1, 800_000_000]).status, 0)
    XCTAssertEqual(host.frequencyClusters[1].maximumHz, 800_000_000)
    XCTAssertEqual(host.frequencyClusters[0].policyCeilingHz, 0)
    XCTAssertEqual(host.frequencyClusters[0].maximumHz, 2_000_000_000)

    let unknown = service.calls.call(
      TarwinCall.powerSetFrequencyCeiling, [service.power, 2, 700_000_000])
    XCTAssertEqual(unknown.status, status(1), "no such frequency cluster")
    XCTAssertNil(host.read { $0.programmedMaximums[2] })
    // A cluster word must fit the machine's 32-bit cluster naming.
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetFrequencyCeiling,
        [service.power, UInt64(UInt32.max) + 1, 700_000_000]).status,
      status(1))
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerSetFrequencyCeiling, [service.power, 0]).status,
      status(1), "the argument count is exact")
    // Lower than every certified control point: nothing is programmed.
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetFrequencyCeiling, [service.power, 0, 499_999_999]).status,
      status(1))
  }

  func testOnlyTheRegisteredPowerResourceSetsTheCeiling() {
    let host = Host()
    let resources = Resources(host)
    var service = Service(host, resources)
    let clock = service.client.install(resources.clock, rights: ResourceDirectory.maximumRights)
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetFrequencyCeiling, [clock, 0, 1_000_000_000]).status,
      status(4))
    let weak = service.client.install(resources.power, rights: TarwinRights.transfer)
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetFrequencyCeiling, [weak, 0, 1_000_000_000]).status,
      status(4))
    let port = host.port(packets: 2)
    let notResource = service.client.install(port)
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetFrequencyCeiling, [notResource, 0, 1_000_000_000]).status,
      status(3))
    XCTAssertEqual(host.frequencyClusters[0].policyCeilingHz, 0)
    XCTAssertNil(host.read { $0.programmedMaximums[0] })
  }

  func testAnActuatorRefusalIsBadStateAndLeavesTheClusterFailClosed() {
    let host = Host()
    var service = service(host)
    host.read { $0.refuseFrequencyActuator = true }
    let refused = service.calls.call(
      TarwinCall.powerSetFrequencyCeiling, [service.power, 0, 900_000_000])
    XCTAssertEqual(refused.status, status(23), "the actuator did not take the ceiling")
    // The ceiling was not raised silently: a failed reprogramming admits no
    // new dispatch slices until a later programming succeeds.
    XCTAssertEqual(host.frequencyClusters[0].maximumHz, 0)
    XCTAssertEqual(host.frequencyClusters[0].reserve(.interactive, now: 2_000, wanted: 100), 0)

    host.read { $0.refuseFrequencyActuator = false }
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerSetFrequencyCeiling, [service.power, 0, 900_000_000]).status, 0)
    XCTAssertEqual(host.frequencyClusters[0].policyCeilingHz, 800_000_000)
    XCTAssertEqual(host.frequencyClusters[0].maximumHz, 800_000_000)
    XCTAssertGreaterThan(
      host.frequencyClusters[0].reserve(.interactive, now: 3_000, wanted: 100), 0)
  }

  /// Nanoseconds for one ceiling change, the fastest of equal batches, on a
  /// machine with `clusters` frequency clusters.
  private func measure(clusters: Int) -> Double {
    let host = Host(clusters: clusters)
    host.recording = false
    var service = service(host)
    var best = UInt64.max
    for round in 0..<400 {
      let cluster = UInt64(round % clusters)
      let hertz: UInt64 = round & 1 == 0 ? 900_000_000 : 0
      let start = Self.nanoseconds()
      let result = service.calls.call(
        TarwinCall.powerSetFrequencyCeiling, [service.power, cluster, hertz])
      best = min(best, Self.nanoseconds() - start)
      guard result.status == 0 else {
        XCTFail("the ceiling change was refused")
        return .infinity
      }
    }
    return Double(best)
  }

  func testACeilingChangeDoesNotSlowDownWithTheNumberOfClusters() {
    let small = measure(clusters: 16)
    let large = measure(clusters: 4096)
    print("power service ns/op with 16 and 4096 clusters: ceiling \(small) \(large)")
    // 256 times the clusters; a scan of the machine's clusters would cost
    // far more.
    XCTAssertLessThan(large, small * 6 + 2_000)
  }
}
