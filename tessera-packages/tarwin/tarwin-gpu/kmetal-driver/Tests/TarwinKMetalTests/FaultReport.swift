import TarwinKMetal
import XCTest

private func report(
  scope: KMetalFaultScope, adapter: UInt64 = 31, context: UInt64 = 44,
  queue: UInt64 = 9, serial: UInt64 = 0, kind: KMetalFaultKind = .memory,
  addressClass: KMetalFaultAddressClass = .gpuVirtual, recoveryPossible: Bool = true
) -> KMetalFaultReport? {
  KMetalFaultReport(
    scope: scope, adapter: adapter, context: context, queue: queue, serial: serial,
    kind: kind, addressClass: addressClass, recoveryPossible: recoveryPossible)
}

final class KMetalFaultReportTests: XCTestCase {
  func testIdentityShapeIsExactForEveryScope() {
    XCTAssertNil(report(scope: .command))
    XCTAssertNil(report(scope: .command, context: 0, serial: 1))
    XCTAssertNil(report(scope: .command, queue: 0, serial: 1))
    XCTAssertEqual(report(scope: .command, serial: 7)?.recoveryScope, .context)

    XCTAssertNotNil(report(scope: .queue))
    XCTAssertNil(report(scope: .queue, context: 0))
    XCTAssertNil(report(scope: .queue, queue: 0))
    XCTAssertNil(report(scope: .queue, serial: 7), "a queue report pretended one command was exact")

    XCTAssertNotNil(report(scope: .context, queue: 0))
    XCTAssertNotNil(report(scope: .context, queue: 9), "a known queue is honest evidence")
    XCTAssertNil(report(scope: .context, context: 0))
    XCTAssertNil(report(scope: .context, serial: 7))

    XCTAssertNotNil(report(scope: .engine, context: 0, queue: 0))
    XCTAssertNotNil(report(scope: .engine, context: 44, queue: 9))
    XCTAssertNotNil(report(scope: .device, context: 0, queue: 0))
    XCTAssertNil(report(scope: .engine, serial: 7))
    XCTAssertNil(report(scope: .device, serial: 7))
    XCTAssertNil(report(scope: .device, adapter: 0, context: 0, queue: 0))
    XCTAssertEqual(report(scope: .engine, context: 0, queue: 0)?.recoveryScope, .engine)
    XCTAssertEqual(report(scope: .device, context: 0, queue: 0)?.recoveryScope, .device)
  }

  func testReportCarriesNoPayloadOrFaultAddressSurface() {
    guard
      let report = report(
        scope: .command, serial: 7, kind: .memory, addressClass: .sharedVirtual,
        recoveryPossible: false)
    else { return XCTFail() }
    XCTAssertEqual(report.scope, .command)
    XCTAssertEqual(report.adapter, 31)
    XCTAssertEqual(report.context, 44)
    XCTAssertEqual(report.queue, 9)
    XCTAssertEqual(report.serial, 7)
    XCTAssertEqual(report.kind, .memory)
    XCTAssertEqual(report.addressClass, .sharedVirtual)
    XCTAssertFalse(report.recoveryPossible)
  }

  func testReportBufferRetainsOldestFirstAndNeverOverwritesEvidence() {
    var storage = [KMetalFaultReportBuffer.Slot](
      repeating: KMetalFaultReportBuffer.Slot(), count: 2)
    storage.withUnsafeMutableBufferPointer { storage in
      guard var buffer = KMetalFaultReportBuffer(slots: storage),
        let first = report(scope: .device, context: 0, queue: 0, kind: .hang),
        let second = report(scope: .command, serial: 2, kind: .command),
        let third = report(scope: .queue, kind: .reset)
      else { return XCTFail() }
      XCTAssertTrue(buffer.publish(first))
      XCTAssertTrue(buffer.publish(second))
      XCTAssertFalse(buffer.publish(third), "the newest fault overwrote unreported evidence")
      XCTAssertEqual(buffer.retained, 2)
      XCTAssertTrue(buffer.isFull)
      XCTAssertEqual(buffer.take(), first)
      XCTAssertEqual(buffer.take(), second)
      XCTAssertNil(buffer.take())
      XCTAssertTrue(buffer.isEmpty)
      XCTAssertTrue(
        buffer.publish(third), "a ring position was not reusable after complete drain")
      XCTAssertEqual(buffer.take(), third)
    }
  }

  func testReportBufferStorageCostDoesNotGrowWithHistory() {
    var storage = [KMetalFaultReportBuffer.Slot](
      repeating: KMetalFaultReportBuffer.Slot(), count: 4)
    storage.withUnsafeMutableBufferPointer { storage in
      guard var buffer = KMetalFaultReportBuffer(slots: storage),
        let report = report(scope: .device, context: 0, queue: 0, kind: .reset)
      else { return XCTFail() }
      for _ in 0..<10_000 {
        XCTAssertTrue(buffer.publish(report))
        while !buffer.isFull {
          XCTAssertTrue(buffer.publish(report))
        }
        while buffer.take() != nil {}
        XCTAssertTrue(buffer.isEmpty)
      }
      XCTAssertEqual(buffer.retained, 0)
    }
  }
}
