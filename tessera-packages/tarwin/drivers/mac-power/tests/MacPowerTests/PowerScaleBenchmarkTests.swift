import XCTest
import HostedDeviceWire
import IOKit.pwr_mgt
import MacPowerWire
@testable import MacPowerHost
import MacPowerDriver
import TarwinPower

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// IOPS notifications, thermal transitions and sleep/wake reach the driver as
/// frames on the hosted power path: every one of them is decoded, validated and
/// republished into the PowerInfo page. That path must cost the same after
/// arbitrary history — monotonic timestamps, snapshot replacement and page
/// publication must never trigger a scan, allocation or compaction that grows
/// with the number of frames already carried.
final class PowerScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func assertConstantCost(
    _ label: String, iterations: Int, batch: Int, operation: () -> Void,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    var batchTimes: [UInt64] = []
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      operation()
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(batchTimes.count, iterations / batch, file: file, line: line)
    // Drop the first warm-up batch, then compare the least noisy batch in each
    // half. Positive interference from the shared host must not become a false
    // scale failure; a genuine history-dependent scan raises both minima.
    let half = batchTimes.count / 2
    guard batchTimes.count > 2, let first = batchTimes[1..<half].min(),
      let second = batchTimes[half...].min()
    else {
      XCTFail("not enough batches for \(label)", file: file, line: line)
      return
    }
    let perOperation = Double(second) / Double(batch)
    print("\(label): \(perOperation) ns per operation")
    print("\(label) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "\(label) minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations",
      file: file, line: line)
    XCTAssertLessThan(perOperation, 200_000, file: file, line: line)
  }

  private func makeDriver() -> (MacPowerDriver, any HostedDeviceChannel, UnsafeMutableRawBufferPointer) {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let (host, channel) = LoopbackChannel.pair()
    let driver = MacPowerDriver(channel: channel, initializing: page)!
    return (driver, host, page)
  }

  private func sourcesPayload(_ count: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4 + PowerSourceSample.recordSize * count)
    bytes.withUnsafeMutableBytes { p in
      Wire.write(UInt64(count), to: p, at: 0, width: 4)
      for index in 0..<count {
        let sample = PowerSourceSample(
          id: UInt32(index + 1), kind: index == 0 ? .battery : .ups, percent: 50,
          online: index == 0, charging: index == 0, timeToEmpty: 1_000_000_000,
          drawMilliwatts: 20_000)!
        sample.encode(into: UnsafeMutableRawBufferPointer(
          rebasing: p[(4 + PowerSourceSample.recordSize * index)..<(4 + PowerSourceSample.recordSize * (index + 1))]))
      }
    }
    return bytes
  }

  /// A full 32-source snapshot is the largest frame the power wire carries:
  /// validation walks every record and publication rewrites the page. Neither
  /// may scan frame or publication history.
  func testFullSnapshotPublishCostDoesNotGrowAtScale() {
    let (driver, host, page) = makeDriver()
    defer { page.deallocate() }
    let payload = sourcesPayload(32)
    var timestamp: UInt64 = 0
    assertConstantCost("power 32-source snapshot publish", iterations: 100_000, batch: 5_000) {
      timestamp &+= 1
      payload.withUnsafeBytes {
        PowerWire.send(host, kind: PowerKind.sources, timestampNs: timestamp, payload: $0)
      }
    }
    XCTAssertEqual(driver.sourceCount, 32)
    withExtendedLifetime(driver) {}
  }

  /// Environment frames are the small common case on the same path: thermal
  /// and low-power notifications republish the whole PowerInfo page.
  func testEnvironmentPublishCostDoesNotGrowAtScale() {
    let (driver, host, page) = makeDriver()
    defer { page.deallocate() }
    var environment = [UInt8](repeating: 0, count: 8)
    environment.withUnsafeMutableBytes { p in
      Wire.write(UInt64(2), to: p, at: 0, width: 4)
      Wire.write(UInt64(1), to: p, at: 4, width: 4)
    }
    var timestamp: UInt64 = 0
    assertConstantCost("power environment publish", iterations: 100_000, batch: 5_000) {
      timestamp &+= 1
      environment.withUnsafeBytes {
        PowerWire.send(host, kind: PowerKind.environment, timestampNs: timestamp, payload: $0)
      }
    }
    XCTAssertEqual(driver.thermalBand, .serious)
    withExtendedLifetime(driver) {}
  }

  /// A malformed snapshot is rejected after walking its records; rejection
  /// must not retain or scan anything from previous valid snapshots.
  func testRejectedSnapshotCostDoesNotGrowAtScale() {
    let (driver, host, page) = makeDriver()
    defer { page.deallocate() }
    var payload = sourcesPayload(32)
    // Duplicate the first record's ID only in the last record, so rejection
    // walks the duplicate scan of an almost-complete 32-record snapshot.
    payload.withUnsafeMutableBytes { p in
      Wire.write(UInt64(1), to: p, at: 4 + PowerSourceSample.recordSize * 31, width: 4)
    }
    var timestamp: UInt64 = 0
    assertConstantCost("power rejected duplicate snapshot", iterations: 100_000, batch: 5_000) {
      timestamp &+= 1
      payload.withUnsafeBytes {
        PowerWire.send(host, kind: PowerKind.sources, timestampNs: timestamp, payload: $0)
      }
    }
    XCTAssertEqual(driver.sourceCount, 0)
    withExtendedLifetime(driver) {}
  }

  /// The wire codec sits inside every host publication; encoding and decoding
  /// one record is fixed-width work with no history at all.
  func testSourceRecordCodecCostDoesNotGrowAtScale() {
    let sample = PowerSourceSample(
      id: 7, kind: .battery, percent: 64, online: true, charging: true,
      timeToFull: 900_000_000_000, drawMilliwatts: 31_000)!
    var storage = [UInt8](repeating: 0, count: PowerSourceSample.recordSize)
    assertConstantCost("power source record codec", iterations: 400_000, batch: 20_000) {
      storage.withUnsafeMutableBytes { sample.encode(into: $0) }
      storage.withUnsafeBytes { XCTAssertNotNil(PowerSourceSample($0)) }
    }
  }

  /// Assertion state transitions are rare but sit on the hosted machine's
  /// power-policy path. Each transition is one fixed dictionary insertion or
  /// removal and one IOKit call; repeated policy refreshes must not scan or
  /// retain assertion history.
  func testPowerAssertionTransitionCostDoesNotGrowAtScale() {
    var nextID = IOPMAssertionID(1)
    let controller = MacPowerAssertionController(create: { _, _, _, output in
      output.pointee = nextID
      nextID += 1
      return kIOReturnSuccess
    }, release: { _ in kIOReturnSuccess })
    assertConstantCost("power assertion transitions", iterations: 100_000, batch: 5_000) {
      try? controller.setActive(true, kind: .userIdleSystemSleep)
      try? controller.setActive(false, kind: .userIdleSystemSleep)
    }
    XCTAssertEqual(controller.unreleasedCount, 0)
  }

  /// Root power messages arrive on the host's power-notification thread and
  /// must be answered immediately. Handling one question or transition is a
  /// fixed decision plus at most one acknowledgement, with no scan of the
  /// notification history.
  @MainActor func testSystemPowerMessageCostDoesNotGrowAtScale() {
    let controller = MacSystemPowerController(
      registering: false,
      allowPowerChange: { _, _ in 0 },
      cancelPowerChange: { _, _ in 0 })
    controller.permitsIdleSleep = { true }
    assertConstantCost("power root-message handling", iterations: 200_000, batch: 10_000) {
      controller.receiveRootPowerMessage(
        messageType: MacSystemPowerMessage.canSleep, notificationID: 1)
      controller.receiveRootPowerMessage(
        messageType: MacSystemPowerMessage.willSleep, notificationID: 2)
      controller.receiveRootPowerMessage(
        messageType: MacSystemPowerMessage.willPowerOn, notificationID: 3)
      controller.receiveRootPowerMessage(
        messageType: MacSystemPowerMessage.hasPoweredOn, notificationID: 4)
    }
  }
}
