import TarwinDevice
import TarwinDeviceKit
import TarwinDeviceSimulation
import XCTest

private struct RecordingTestLayout: RegisterLayout {
  static let byteCount: UInt64 = 64
}

final class RecordingBackedDeviceTests: XCTestCase {
  private func event(
    _ sequence: UInt64, _ timestamp: UInt64, _ payload: DeviceRecordingPayload
  ) -> DeviceRecordingEvent {
    DeviceRecordingEvent(sequence: sequence, timestamp: timestamp, group: 3, epoch: 5, payload: payload)
  }

  private func simulation(_ events: [DeviceRecordingEvent]) -> DeviceRecordingSimulation? {
    switch DeviceRecordingSimulation.load(events) {
    case .success(let simulation): return simulation
    case .failure(let error):
      XCTFail("simulation did not load: \(error)")
      return nil
    }
  }

  private func assertSuccess(_ result: Result<Void, DriverError>, _ message: String) {
    if case .failure(let error) = result { XCTFail("\(message): \(error)") }
  }

  private func deviceEvents() -> [DeviceRecordingEvent] {
    [
      event(
        1, 10,
        .configWrite(offset: 0x40, width: 4, value: 0x11, outcome: .completed)),
      event(
        2, 11,
        .mmioWrite(address: 0x4000_0010, width: 4, value: 0x22, outcome: .completed)),
      event(
        3, 12,
        .interrupt(vector: 8, object: 90, key: 91, outcome: .completed)),
      event(
        4, 13,
        .mmioRead(address: 0x4000_0014, width: 4, value: 0x7766_5544, outcome: .completed)),
      event(
        5, 14,
        .configRead(offset: 0x44, width: 2, value: 0x512, outcome: .completed)),
    ]
  }

  func testMmioAndConfigBackendsConsumeOneExactCrossInterfaceRecording() {
    guard let simulation = simulation(deviceEvents()) else { return }
    guard let mmio = simulation.mmioBackend(baseAddress: 0x4000_0000, byteCount: 64) else {
      return XCTFail("valid MMIO backend rejected")
    }
    guard let registers = Registers<RecordingTestLayout>(backend: mmio) else {
      return XCTFail("valid register block rejected")
    }
    let config = ConfigSpace(backend: simulation.configBackend())
    let control = RegisterDefinition(offset: 0x10, width: .u32, access: .readWrite, ordering: .release)!
    let status = RegisterDefinition(offset: 0x14, width: .u32, access: .readOnly, ordering: .acquire)!

    assertSuccess(config.write32(0x40, 0x11), "recorded config write failed")
    assertSuccess(registers.write32(control, 0x22), "recorded MMIO write failed")
    XCTAssertEqual(simulation.consumedCount, 2)

    if case .success = registers.read32(status) {
      XCTFail("driver operation consumed the pending interrupt's position")
    }
    XCTAssertEqual(simulation.consumedCount, 2)
    switch simulation.deliverInterrupt() {
    case .success(let interrupt):
      guard case .interrupt(let vector, let object, let key, _) = interrupt.payload else {
        return XCTFail("non-interrupt event delivered")
      }
      XCTAssertEqual(vector, 8)
      XCTAssertEqual(object, 90)
      XCTAssertEqual(key, 91)
    case .failure(let mismatch):
      XCTFail("recorded interrupt was not delivered: \(mismatch)")
    }

    XCTAssertEqual(registers.read32(status), .success(0x7766_5544))
    XCTAssertEqual(config.read16(0x44), .success(0x512))
    XCTAssertTrue(simulation.finished)
  }

  func testMismatchDoesNotAdvanceSharedCursorAndExactOperationRetries() {
    let write = event(
      1, 20,
      .mmioWrite(address: 0x5000_0004, width: 2, value: 0x1234, outcome: .completed))
    guard let simulation = simulation([write]) else { return }
    guard let mmio = simulation.mmioBackend(baseAddress: 0x5000_0000, byteCount: 16) else {
      return XCTFail("valid MMIO backend rejected")
    }
    if case .success = mmio.store(offset: 4, width: .u16, value: 0x1235, ordering: .relaxed) {
      XCTFail("wrong write value matched the recording")
    }
    XCTAssertEqual(simulation.consumedCount, 0)
    assertSuccess(
      mmio.store(offset: 4, width: .u16, value: 0x1234, ordering: .relaxed),
      "exact retry failed")
    XCTAssertTrue(simulation.finished)
  }

  func testRecordedFailureOutcomeIsReturnedRatherThanConvertedToSuccess() {
    let read = event(
      1, 30,
      .mmioRead(address: 0x6000_0000, width: 4, value: 0, outcome: .faulted))
    guard let simulation = simulation([read]) else { return }
    guard let mmio = simulation.mmioBackend(baseAddress: 0x6000_0000, byteCount: 16) else {
      return XCTFail("valid MMIO backend rejected")
    }
    if case .success = mmio.load(offset: 0, width: .u32, ordering: .relaxed) {
      XCTFail("faulted recorded MMIO read became a successful response")
    }
    XCTAssertTrue(simulation.finished)
  }

  func testResetReplaysThroughEveryBackendAgain() {
    guard let simulation = simulation(deviceEvents()) else { return }
    guard let mmio = simulation.mmioBackend(baseAddress: 0x4000_0000, byteCount: 64) else {
      return XCTFail("valid MMIO backend rejected")
    }
    let config = simulation.configBackend()
    assertSuccess(
      config.write(offset: 0x40, width: .doubleWord, value: 0x11), "recorded config write failed")
    assertSuccess(
      mmio.store(offset: 0x10, width: .u32, value: 0x22, ordering: .relaxed),
      "recorded MMIO write failed")
    XCTAssertNotNil(try? simulation.deliverInterrupt().get())
    XCTAssertEqual(mmio.load(offset: 0x14, width: .u32, ordering: .acquire), .success(0x7766_5544))
    XCTAssertEqual(config.read(offset: 0x44, width: .word), .success(0x512))
    XCTAssertTrue(simulation.finished)

    simulation.reset()
    XCTAssertEqual(simulation.consumedCount, 0)
    assertSuccess(
      config.write(offset: 0x40, width: .doubleWord, value: 0x11), "replayed config write failed")
  }

  /// The shared-cursor backend adds only locked constant-time cursor work to
  /// replay. The bound is deliberately generous for a shared debug machine;
  /// the scale shape catches accidental rescanning or revalidation per access.
  func testRecordingBackedAccessBenchmarkAtRecordingScale() {
    let iterations = 4_096
    let events: [DeviceRecordingEvent] = (0..<iterations).map { index in
      event(
        UInt64(index + 1), UInt64(100 + index),
        .mmioWrite(
          address: 0x7000_0000, width: 4, value: UInt64(index), outcome: .completed))
    }
    guard let simulation = simulation(events) else { return }
    guard let mmio = simulation.mmioBackend(baseAddress: 0x7000_0000, byteCount: 16) else {
      return XCTFail("valid MMIO backend rejected")
    }
    let start = Self.nanoseconds()
    for index in 0..<iterations {
      assertSuccess(
        mmio.store(offset: 0, width: .u32, value: UInt64(index), ordering: .relaxed),
        "benchmark write failed")
    }
    let elapsed = Self.nanoseconds() - start
    print("recording-backed MMIO benchmark: \(elapsed) ns for \(iterations) operations")
    XCTAssertTrue(simulation.finished)
    XCTAssertLessThan(elapsed, 1_000_000_000)
  }

  private static func nanoseconds() -> UInt64 {
    var timespec = timespec()
    clock_gettime(CLOCK_MONOTONIC, &timespec)
    return UInt64(timespec.tv_sec) * 1_000_000_000 + UInt64(timespec.tv_nsec)
  }
}
