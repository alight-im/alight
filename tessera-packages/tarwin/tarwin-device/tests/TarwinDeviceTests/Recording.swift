import TarwinDevice
import XCTest

final class RecordingTests: XCTestCase {
  private let lease = GroupLease(node: 7, group: 3, process: 11, epoch: 5)

  private func start(_ recorder: inout DeviceRecorder, filter: DeviceRecordingFilter = .all)
    -> DeviceRecordingSession?
  {
    switch recorder.start(
      deviceRoot: true, developerMode: true, lease: lease, filter: filter, at: 100,
      activate: { _, _ in true })
    {
    case .success(let session): return session
    case .failure(let error):
      XCTFail("start failed: \(error)")
      return nil
    }
  }

  func testStartRequiresDeviceRootDeveloperModeAndPlatformCapture() {
    var recorder = DeviceRecorder(capacity: 16)!
    var activations = 0
    let activate: (GroupLease, DeviceRecordingFilter) -> Bool = { _, _ in
      activations += 1
      return true
    }
    XCTAssertEqual(
      recorder.start(
        deviceRoot: false, developerMode: true, lease: lease, filter: .all, at: 1,
        activate: activate),
      .failure(.notDeviceRoot))
    XCTAssertEqual(
      recorder.start(
        deviceRoot: true, developerMode: false, lease: lease, filter: .all, at: 1,
        activate: activate),
      .failure(.notDeveloperMode))
    XCTAssertEqual(
      recorder.start(
        deviceRoot: true, developerMode: true,
        lease: GroupLease(node: 0, group: 3, process: 11, epoch: 5), filter: .all, at: 1,
        activate: activate),
      .failure(.invalidLease))
    XCTAssertEqual(
      recorder.start(
        deviceRoot: true, developerMode: true, lease: lease, filter: [], at: 1,
        activate: activate),
      .failure(.emptyFilter))
    XCTAssertEqual(activations, 0)
    XCTAssertEqual(
      recorder.start(
        deviceRoot: true, developerMode: true, lease: lease, filter: .all, at: 1,
        activate: { _, _ in false }),
      .failure(.platformRefused))
    XCTAssertNil(recorder.session(for: lease))
  }

  func testExactLeaseAndFilterGateEvents() {
    var recorder = DeviceRecorder(capacity: 16)!
    XCTAssertNotNil(start(&recorder, filter: [.mmio, .dma]))
    XCTAssertTrue(
      recorder.recordMmioWrite(
        lease: lease, address: 0x4000_0100, width: 4, value: 0xdead_beef,
        outcome: .completed, timestamp: 101))
    XCTAssertTrue(
      recorder.recordMmioRead(
        lease: lease, address: 0x4000_0100, width: 4, value: 0xdead_beef,
        outcome: .completed, timestamp: 102))
    XCTAssertTrue(
      recorder.recordDmaMap(
        lease: lease, iova: 0x80_0000, memory: 91,
        span: DmaSpan(offset: 0x2000, bytes: 0x1000, access: .both),
        outcome: .completed, timestamp: 103))
    XCTAssertFalse(
      recorder.recordInterrupt(
        lease: lease, vector: 8, object: 44, key: 9, outcome: .completed, timestamp: 104))

    let stale = GroupLease(node: 7, group: 3, process: 11, epoch: 6)
    XCTAssertFalse(
      recorder.recordMmioRead(
        lease: stale, address: 0x4000_0100, width: 4, value: 0,
        outcome: .completed, timestamp: 105))
    XCTAssertEqual(recorder.eventCount, 3)
    let events = recorder.events()
    XCTAssertEqual(events.map(\.sequence), [1, 2, 3])
    XCTAssertEqual(events.map(\.timestamp), [101, 102, 103])
    XCTAssertEqual(events[0].group, 3)
    XCTAssertEqual(events[0].epoch, 5)
  }

  func testMalformedPayloadsAreRejected() {
    var recorder = DeviceRecorder(capacity: 16)!
    XCTAssertNotNil(start(&recorder))
    for width: UInt8 in [0, 3, 16] {
      XCTAssertFalse(
        recorder.recordMmioRead(
          lease: lease, address: 0x1000, width: width, value: 0,
          outcome: .completed, timestamp: 1))
    }
    XCTAssertFalse(
      recorder.recordMmioRead(
        lease: lease, address: 0x1000, width: 4, value: 0x1_0000_0000,
        outcome: .completed, timestamp: 1))
    XCTAssertFalse(
      recorder.recordDmaMap(
        lease: lease, iova: 0x1000, memory: 1,
        span: DmaSpan(offset: .max, bytes: 2, access: .deviceRead),
        outcome: .completed, timestamp: 1))
    XCTAssertFalse(
      recorder.recordDmaUnmap(
        lease: lease, iova: 0x2000, length: 0, outcome: .completed, timestamp: 1))
    XCTAssertFalse(
      recorder.recordConfigRead(
        lease: lease, offset: 4096, width: 4, value: 0, outcome: .completed, timestamp: 1))
    XCTAssertFalse(
      recorder.recordConfigWrite(
        lease: lease, offset: 0x61, width: 4, value: 0, outcome: .completed, timestamp: 1))
    // Zero is a representable device address and IOVA; only geometry and
    // object identity validate here.
    XCTAssertTrue(
      recorder.recordMmioRead(
        lease: lease, address: 0, width: 1, value: 0, outcome: .completed, timestamp: 1))
    XCTAssertTrue(
      recorder.recordDmaUnmap(
        lease: lease, iova: 0, length: 0x1000, outcome: .completed, timestamp: 2))
    XCTAssertTrue(
      recorder.recordConfigRead(
        lease: lease, offset: 0x60, width: 4, value: 0, outcome: .completed, timestamp: 3))
    XCTAssertEqual(recorder.eventCount, 3)
  }

  func testFullRingOverwritesOldestWithExplicitSequenceGap() {
    var recorder = DeviceRecorder(capacity: 16)!
    XCTAssertNotNil(start(&recorder))
    for i in 0..<20 {
      XCTAssertTrue(
        recorder.recordDmaUnmap(
          lease: lease, iova: UInt64(0x1000 + i * 0x1000), length: 0x1000,
          outcome: .completed, timestamp: UInt64(200 + i)))
    }
    XCTAssertEqual(recorder.eventCount, 16)
    XCTAssertEqual(recorder.overwritten, 4)
    let events = recorder.events()
    XCTAssertEqual(events.count, 16)
    XCTAssertEqual(events.first?.sequence, 5)
    XCTAssertEqual(events.last?.sequence, 20)
    XCTAssertEqual(events.first?.timestamp, 204)
    XCTAssertEqual(events.last?.timestamp, 219)
  }

  func testOneSessionPerGroupAndFailedDeactivationKeepsGroupFenced() {
    var recorder = DeviceRecorder(capacity: 16)!
    guard let session = start(&recorder) else { return }
    XCTAssertEqual(
      recorder.start(
        deviceRoot: true, developerMode: true,
        lease: GroupLease(node: 8, group: 3, process: 12, epoch: 6), filter: .all, at: 200,
        activate: { _, _ in true }),
      .failure(.groupAlreadyRecorded))

    var deactivations: [GroupLease] = []
    XCTAssertFalse(recorder.stop(session.id) { lease in
      deactivations.append(lease)
      return false
    })
    XCTAssertNotNil(recorder.session(for: lease))
    XCTAssertTrue(
      recorder.recordMmioWrite(
        lease: lease, address: 0x5000, width: 1, value: 0xff,
        outcome: .completed, timestamp: 201))
    XCTAssertTrue(recorder.stop(session.id) { lease in
      deactivations.append(lease)
      return true
    })
    XCTAssertNil(recorder.session(for: lease))
    XCTAssertEqual(deactivations, [lease, lease])
    XCTAssertFalse(
      recorder.recordMmioWrite(
        lease: lease, address: 0x5000, width: 1, value: 0,
        outcome: .completed, timestamp: 202))
  }

  func testEndGroupMatchesExactEpochOnly() {
    var recorder = DeviceRecorder(capacity: 16)!
    XCTAssertNotNil(start(&recorder))
    XCTAssertFalse(recorder.endGroup(group: 3, epoch: 6) { _ in true })
    XCTAssertNotNil(recorder.session(for: lease))
    XCTAssertFalse(recorder.endGroup(group: 3, epoch: 5) { _ in false })
    XCTAssertNotNil(recorder.session(for: lease))
    XCTAssertTrue(recorder.endGroup(group: 3, epoch: 5) { ended in
      XCTAssertEqual(ended, lease)
      return true
    })
    XCTAssertNil(recorder.session(for: lease))

    let replacement = GroupLease(node: 7, group: 3, process: 11, epoch: 6)
    switch recorder.start(
      deviceRoot: true, developerMode: true, lease: replacement, filter: .all, at: 300,
      activate: { _, _ in true })
    {
    case .success: break
    case .failure(let error): XCTFail("replacement failed: \(error)")
    }
    XCTAssertFalse(
      recorder.recordInterrupt(
        lease: lease, vector: 1, object: 2, key: 3, outcome: .completed, timestamp: 301))
    XCTAssertTrue(
      recorder.recordInterrupt(
        lease: replacement, vector: 1, object: 2, key: 3, outcome: .completed, timestamp: 302))
  }
}
