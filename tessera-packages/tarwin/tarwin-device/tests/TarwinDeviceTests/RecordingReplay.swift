import TarwinDevice
import TarwinDeviceSimulation
import XCTest

final class RecordingReplayTests: XCTestCase {
  private func event(
    _ sequence: UInt64, _ timestamp: UInt64, _ payload: DeviceRecordingPayload,
    group: UInt64 = 3, epoch: UInt64 = 5
  ) -> DeviceRecordingEvent {
    DeviceRecordingEvent(
      sequence: sequence, timestamp: timestamp, group: group, epoch: epoch, payload: payload)
  }

  private func load(_ events: [DeviceRecordingEvent]) -> DeviceRecordingReplay? {
    switch DeviceRecordingReplay.load(events) {
    case .success(let replay): return replay
    case .failure(let error):
      XCTFail("recording did not load: \(error)")
      return nil
    }
  }

  private func loadError(_ events: [DeviceRecordingEvent]) -> DeviceRecordingReplayLoadError? {
    switch DeviceRecordingReplay.load(events) {
    case .success: return nil
    case .failure(let error): return error
    }
  }

  func testExactDriverOperationsConsumeRecordedResponses() {
    let events = [
      event(
        1, 10,
        .mmioWrite(address: 0x4000_0000, width: 4, value: 0x89ab_cdef, outcome: .completed)),
      event(
        2, 11,
        .mmioRead(address: 0x4000_0004, width: 2, value: 0xace1, outcome: .completed)),
      event(
        3, 12,
        .configWrite(offset: 0x40, width: 4, value: 0x1, outcome: .completed)),
      event(
        4, 13,
        .configRead(offset: 0x44, width: 2, value: 0x927, outcome: .completed)),
    ]
    guard var replay = load(events) else { return }
    XCTAssertEqual(replay.group, 3)
    XCTAssertEqual(replay.epoch, 5)
    XCTAssertEqual(replay.eventCount, 4)

    for operation in [
      DeviceRecordingReplayOperation.mmioWrite(address: 0x4000_0000, width: 4, value: 0x89ab_cdef),
      .mmioRead(address: 0x4000_0004, width: 2),
      .configWrite(offset: 0x40, width: 4, value: 1),
      .configRead(offset: 0x44, width: 2),
    ] {
      switch replay.perform(operation) {
      case .success: break
      case .failure(let mismatch): XCTFail("operation did not match: \(mismatch)")
      }
    }
    XCTAssertTrue(replay.finished)
    XCTAssertEqual(replay.perform(.mmioRead(address: 0, width: 1)), .failure(.endOfRecording))
  }

  func testResponseMatchingReturnsRecordedReadValueAndOutcomeWithoutGuessing() {
    let expected = event(
      1, 20,
      .mmioRead(address: 0x5000_0008, width: 8, value: 0x8877_6655_4433_2211, outcome: .faulted))
    guard var replay = load([expected]) else { return }
    switch replay.perform(.mmioRead(address: 0x5000_0008, width: 8)) {
    case .success(let response):
      XCTAssertEqual(response, expected)
    case .failure(let mismatch):
      XCTFail("read did not match: \(mismatch)")
    }
  }

  func testDmaMapMatchesPortableSpanAndReturnsRecordedIova() {
    let expected = event(
      1, 30,
      .dmaMap(
        iova: 0x71_0000, memory: 91, offset: 0x2000, length: 0x3000,
        access: .both, outcome: .completed))
    guard var replay = load([expected]) else { return }
    // The original Memory KOID and kernel-selected IOVA are execution facts,
    // not inputs a later simulator process can reproduce. The exact pinned
    // span and direction are the portable response match.
    switch replay.perform(.dmaMap(offset: 0x2000, length: 0x3000, access: .both)) {
    case .success(let response):
      XCTAssertEqual(response, expected)
    case .failure(let mismatch):
      XCTFail("DMA map did not match: \(mismatch)")
    }
  }

  func testMismatchDoesNotAdvanceAndExactRetryConsumes() {
    let expected = event(
      1, 40,
      .mmioWrite(address: 0x6000_0010, width: 4, value: 7, outcome: .completed))
    guard var replay = load([expected]) else { return }
    let wrong = DeviceRecordingReplayOperation.mmioWrite(
      address: 0x6000_0010, width: 4, value: 8)
    XCTAssertEqual(replay.perform(wrong), .failure(.mismatchedOperation(expected: expected)))
    XCTAssertEqual(replay.consumedCount, 0)
    XCTAssertEqual(
      replay.perform(.mmioWrite(address: 0x6000_0010, width: 4, value: 7)), .success(expected))
    XCTAssertTrue(replay.finished)
  }

  func testInterruptIsDeliveredExactlyAtItsRecordedPosition() {
    let write = event(
      1, 50,
      .mmioWrite(address: 0x7000, width: 1, value: 1, outcome: .completed))
    let interrupt = event(
      2, 51,
      .interrupt(vector: 4, object: 9, key: 77, outcome: .completed))
    let read = event(
      3, 52,
      .mmioRead(address: 0x7004, width: 1, value: 0, outcome: .completed))
    guard var replay = load([write, interrupt, read]) else { return }
    XCTAssertEqual(
      replay.perform(.mmioWrite(address: 0x7000, width: 1, value: 1)), .success(write))
    XCTAssertEqual(
      replay.perform(.mmioRead(address: 0x7004, width: 1)), .failure(.interruptPending(interrupt)))
    XCTAssertEqual(replay.consumedCount, 1)
    XCTAssertEqual(replay.deliverInterrupt(), .success(interrupt))
    XCTAssertEqual(replay.perform(.mmioRead(address: 0x7004, width: 1)), .success(read))
  }

  func testInterruptDeliveryCannotConsumeADriverOperation() {
    let read = event(
      1, 60,
      .mmioRead(address: 0x7100, width: 4, value: 1, outcome: .completed))
    guard var replay = load([read]) else { return }
    XCTAssertEqual(replay.deliverInterrupt(), .failure(.operationPending(read)))
    XCTAssertEqual(replay.consumedCount, 0)
  }

  func testLoadRejectsGapsMixedDevicesRewindingTimeAndMalformedEvents() {
    let read = DeviceRecordingPayload.mmioRead(
      address: 0x8000, width: 4, value: 0, outcome: .completed)
    XCTAssertEqual(loadError([]), .emptyRecording)
    XCTAssertEqual(
      loadError([event(1, 1, read), event(3, 2, read)]), .nonContiguousSequence)
    XCTAssertEqual(
      loadError([event(UInt64.max, 1, read), event(0, 2, read)]), .nonContiguousSequence)
    XCTAssertEqual(
      loadError([event(1, 2, read), event(2, 1, read)]), .nonMonotonicTimestamp)
    XCTAssertEqual(
      loadError([event(1, 1, read), event(2, 2, read, epoch: 6)]), .mixedDevice)
    let malformed = DeviceRecordingPayload.dmaUnmap(iova: 0x1000, length: 0, outcome: .completed)
    XCTAssertEqual(loadError([event(1, 1, malformed)]), .malformedRecordedEvent)
  }

  func testResetReplaysTheValidatedRecordingWithoutRevalidation() {
    let read = event(
      1, 70,
      .mmioRead(address: 0x8100, width: 4, value: 3, outcome: .completed))
    guard var replay = load([read]) else { return }
    XCTAssertEqual(replay.perform(.mmioRead(address: 0x8100, width: 4)), .success(read))
    XCTAssertTrue(replay.finished)
    replay.reset()
    XCTAssertFalse(replay.finished)
    XCTAssertEqual(replay.perform(.mmioRead(address: 0x8100, width: 4)), .success(read))
  }

  /// A simulator regression iteration consumes each scripted operation in
  /// constant cursor work. The generous debug-test bound catches accidental
  /// scans through recording history while leaving shared-machine scheduler
  /// noise outside the behavioral contract.
  func testReplayConsumptionBenchmarkAtRecordingScale() {
    let iterations = 4_096
    let events: [DeviceRecordingEvent] = (0..<iterations).map { index in
      event(
        UInt64(index + 1), UInt64(100 + index),
        .mmioWrite(
          address: 0x9000_0000, width: 4, value: UInt64(index),
          outcome: .completed))
    }
    guard var replay = load(events) else { return }
    let start = Self.nanoseconds()
    var observed: UInt64 = 0
    for index in 0..<iterations {
      switch replay.perform(
        .mmioWrite(address: 0x9000_0000, width: 4, value: UInt64(index)))
      {
      case .success(let response): observed &+= response.sequence
      case .failure(let mismatch): XCTFail("unexpected replay mismatch \(mismatch)")
      }
    }
    let elapsed = Self.nanoseconds() - start
    print("recording replay benchmark: \(elapsed) ns for \(iterations) operations")
    XCTAssertTrue(replay.finished)
    XCTAssertNotEqual(observed, 0)
    XCTAssertLessThan(elapsed, 1_000_000_000)
  }

  private static func nanoseconds() -> UInt64 {
    var timespec = timespec()
    clock_gettime(CLOCK_MONOTONIC, &timespec)
    return UInt64(timespec.tv_sec) * 1_000_000_000 + UInt64(timespec.tv_nsec)
  }
}
