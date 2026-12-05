import Foundation
import TarwinObject
import TarwinPower
import TarwinPowerKernel
import TarwinSyscall
import XCTest

/// §26.4 rule 2 with 16-libtessera section 18: the power service publishes
/// the PowerInfo baseline facts it owns through `Power.publishInfo`, and
/// the page keeps the kernel's thermal band and CPU throttle whatever the
/// service states (decision PW-135).
final class PowerPublishInfoCallTests: XCTestCase {
  private func service(_ host: Host) -> Service {
    Service(host, Resources(host))
  }

  /// The service facts of the host's baseline, packed as the wire carries
  /// them: percent low and state high in the first word, external low and
  /// low-power high in the second, then the two times, then draw low and
  /// GPU throttle high.
  private func words(
    _ power: UInt64, percent: UInt64 = 84, state: UInt64 = 2, external: UInt64 = 1,
    lowPower: UInt64 = 1, timeToEmpty: UInt64 = 7_200, timeToFull: UInt64 = 0,
    drawMilliwatts: UInt64 = 5_100, gpuThrottle: UInt64 = 0
  ) -> [UInt64] {
    [
      power, percent | state << 32, external | lowPower << 32, timeToEmpty, timeToFull,
      drawMilliwatts | gpuThrottle << 32,
    ]
  }

  private func sample(_ host: Host) -> PowerSample? {
    readPowerPage(UnsafeRawBufferPointer(host.page))
  }

  func testPublishInfoWritesTheServiceFactsAndStampsTheClock() {
    let host = Host()
    var service = service(host)
    host.read { $0.boot = 42_000 }
    let result = service.calls.call(TarwinCall.powerPublishInfo, words(service.power))
    XCTAssertEqual(result.status, 0)
    let published = sample(host)
    XCTAssertEqual(published?.percent, 84)
    XCTAssertEqual(published?.state, 2)
    XCTAssertEqual(published?.external, 1)
    XCTAssertEqual(published?.lowPower, true)
    XCTAssertEqual(published?.timeToEmpty, 7_200)
    XCTAssertEqual(published?.drawMilliwatts, 5_100)
    XCTAssertEqual(published?.updated, 42_000, "the kernel's clock stamps the publication")
    XCTAssertEqual(host.read { $0.infoPublications }, 1, "the publication hook ran")
  }

  func testPublishInfoPreservesTheKernelThermalFields() {
    let host = Host()
    var service = service(host)
    // A thermal revision of the baseline: the band and the CPU throttle are
    // the kernel's, and no publication of the service may erase them.
    host.read { $0.boot = 20_000 }
    XCTAssertTrue(
      host.powerPage.pointee.reviseThermal(.serious, cpuThrottle: 40, at: 20_000, notify: {}))
    host.read { $0.boot = 30_000 }
    XCTAssertEqual(service.calls.call(TarwinCall.powerPublishInfo, words(service.power)).status, 0)
    let published = sample(host)
    XCTAssertEqual(published?.thermal, .serious)
    XCTAssertEqual(published?.cpuThrottle, 40)
    XCTAssertEqual(published?.percent, 84)
    XCTAssertEqual(published?.updated, 30_000)
  }

  func testFieldsOutsideTheRangeAreInvalidAndChangeNothing() {
    let host = Host()
    var service = service(host)
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerPublishInfo, words(service.power, percent: 101)).status, status(1),
      "a percentage over 100 is only the unknown value")
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerPublishInfo, words(service.power, percent: UInt64(UInt32.max))).status, 0,
      "all ones is the unknown battery percentage")
    let settled = sample(host)
    XCTAssertEqual(settled?.percent, UInt32.max)
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerPublishInfo, words(service.power, state: 5)).status, status(1))
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerPublishInfo, words(service.power, external: 5)).status, status(1))
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerPublishInfo, words(service.power, lowPower: 2)).status, status(1))
    XCTAssertEqual(
      service.calls.call(
        TarwinCall.powerPublishInfo, words(service.power, gpuThrottle: 101)).status, status(1))
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerPublishInfo, [service.power, 1]).status, status(1),
      "the argument count is exact")
    XCTAssertEqual(sample(host)?.percent, settled?.percent)
    XCTAssertEqual(sample(host)?.updated, settled?.updated)
  }

  func testOnlyTheRegisteredPowerResourcePublishes() {
    let host = Host()
    let resources = Resources(host)
    var service = Service(host, resources)
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerPublishInfo, words(0)).status, status(2),
      "a handle the caller does not hold")
    let clock = service.client.install(resources.clock, rights: ResourceDirectory.maximumRights)
    XCTAssertEqual(
      service.calls.call(TarwinCall.powerPublishInfo, words(clock)).status, status(4),
      "another resource is not the Power resource's authority")
    XCTAssertEqual(host.read { $0.infoPublications }, 0)
  }
}
