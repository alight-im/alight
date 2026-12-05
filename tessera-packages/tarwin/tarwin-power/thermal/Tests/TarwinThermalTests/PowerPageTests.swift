import TarwinPower
import TarwinThermal
import XCTest

final class ThermalPowerPageTests: XCTestCase {
  private func baseline(_ updated: UInt64) -> PowerSample {
    PowerSample(
      percent: 81, state: 1, external: 0, thermal: .nominal, lowPower: false,
      timeToEmpty: 7_200, timeToFull: 0, drawMilliwatts: 2_400, cpuThrottle: 0,
      gpuThrottle: 3, updated: updated)!
  }

  private func evaluation(_ band: ThermalBand, complete: Bool) -> ThermalZoneEvaluation {
    ThermalZoneEvaluation(
      band: band, zoneCount: 3, skinZoneCount: 1, staleCount: complete ? 0 : 1,
      complete: complete)
  }

  func testACompleteEvaluationPublishesItsBandAndThrottleWithoutLosingPowerFacts() throws {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    var writer = PowerPageWriter(initializing: page)!
    XCTAssertTrue(writer.publish(baseline(100)) {})
    var notifications = 0

    XCTAssertTrue(
      writer.publishThermalEvaluation(evaluation(.serious, complete: true), cpuThrottle: 47, at: 160) {
        notifications += 1
        let published = readPowerPage(UnsafeRawBufferPointer(page))
        XCTAssertEqual(published?.thermal, .serious)
        XCTAssertEqual(published?.cpuThrottle, 47)
        XCTAssertEqual(published?.percent, 81)
        XCTAssertEqual(published?.timeToEmpty, 7_200)
        XCTAssertEqual(published?.gpuThrottle, 3)
        XCTAssertEqual(published?.updated, 160)
      })
    XCTAssertEqual(notifications, 1)
  }

  func testIncompleteInputIsCriticalToProcessesAndFailureLeavesThePageUnchanged() throws {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    var writer = PowerPageWriter(initializing: page)!

    // No power-service baseline: the thermal producer cannot invent one.
    XCTAssertFalse(
      writer.publishThermalEvaluation(evaluation(.nominal, complete: true), cpuThrottle: 0, at: 1) {})
    XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))

    XCTAssertTrue(writer.publish(baseline(100)) {})
    var notifications = 0
    XCTAssertTrue(
      writer.publishThermalEvaluation(evaluation(.nominal, complete: false), cpuThrottle: 100, at: 120) {
        notifications += 1
      })
    XCTAssertEqual(notifications, 1)
    XCTAssertEqual(readPowerPage(UnsafeRawBufferPointer(page))?.thermal, .critical)
    XCTAssertEqual(readPowerPage(UnsafeRawBufferPointer(page))?.cpuThrottle, 100)

    // Out-of-range input and time regression are refused without notification
    // or a partially changed user-visible record.
    XCTAssertFalse(
      writer.publishThermalEvaluation(evaluation(.fair, complete: true), cpuThrottle: 101, at: 121) {
        notifications += 1
      })
    XCTAssertFalse(
      writer.publishThermalEvaluation(evaluation(.fair, complete: true), cpuThrottle: 20, at: 119) {
        notifications += 1
      })
    XCTAssertEqual(notifications, 1)
    let published = try XCTUnwrap(readPowerPage(UnsafeRawBufferPointer(page)))
    XCTAssertEqual(published.thermal, .critical)
    XCTAssertEqual(published.cpuThrottle, 100)
    XCTAssertEqual(published.updated, 120)
  }
}
