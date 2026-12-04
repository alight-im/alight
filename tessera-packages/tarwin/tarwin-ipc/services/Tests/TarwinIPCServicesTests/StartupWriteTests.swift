import TarwinABI
import TarwinIPCServices
import XCTest

/// The privileged startup write: shape before reserve, reserve before
/// preflight, preflight before publish, and nothing visible on any failure.
final class StartupWriteTests: XCTestCase {

  private func entryArrays(
    _ entries: [(UInt32, UInt64)]
  ) -> (UnsafeMutableBufferPointer<UInt32>, UnsafeMutableBufferPointer<UInt64>) {
    let tags = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: entries.count)
    let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: entries.count)
    for (index, entry) in entries.enumerated() {
      tags[index] = entry.0
      handles[index] = entry.1
    }
    return (tags, handles)
  }

  private func scratch() -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer.allocate(byteCount: 48 + 8 * 64, alignment: 8)
  }

  func testWritePublishesOneDecodableStartupMessage() {
    let harness = BootHarness()
    var writer = HarnessWriter(harness: harness, end: 9)
    let (tags, handles) = entryArrays([(15, 1001), (4096, 1002)])
    let scratch = scratch()
    let identity = harness.makeIdentity()

    let outcome = StartupWritePlan.write(
      identity: identity,
      tags: UnsafeBufferPointer(tags), handles: UnsafeBufferPointer(handles),
      scratch: scratch, authority: { _ in true }, transport: &writer)
    guard case .written(let byteCount) = outcome else {
      return XCTFail("write failed: \(outcome)")
    }
    XCTAssertEqual(byteCount, 48 + 8 * 2)

    // The wire bytes are exactly what StartupIdentity decodes back, with the
    // entries in handle-array order — the kernel's write and the user-side
    // library read the one contract.
    guard let published = harness.published[9] else { return XCTFail("nothing published") }
    XCTAssertEqual(published.bytes.count, byteCount)
    XCTAssertEqual(published.handles, [1001, 1002])
    let output = UnsafeMutableBufferPointer<StartupEntry>.allocate(capacity: 2)
    defer { output.deallocate() }
    let decoded = published.bytes.withUnsafeBytes { bytes in
      published.handles.withUnsafeBufferPointer { received in
        StartupIdentity.decode(bytes, received: received, into: output)
      }
    }
    XCTAssertNotNil(decoded)
    XCTAssertEqual(decoded?.process, 42)
    XCTAssertEqual(output[0].tag, 15)
    XCTAssertEqual(output[0].name, 1001)
    XCTAssertEqual(output[1].tag, 4096)
    XCTAssertEqual(output[1].name, 1002)
  }

  func testPreflightRunsAfterReserveAndBeforePublish() {
    let harness = BootHarness()
    var writer = HarnessWriter(harness: harness, end: 9)
    let (tags, handles) = entryArrays([(15, 77)])
    let scratch = scratch()
    var preflights: [UInt64] = []
    var eventsInOrder: [String] = []

    harness.events.removeAll()
    let outcome = StartupWritePlan.write(
      identity: harness.makeIdentity(),
      tags: UnsafeBufferPointer(tags), handles: UnsafeBufferPointer(handles),
      scratch: scratch,
      authority: { handle in
        preflights.append(handle)
        return true
      }, transport: &writer)
    guard case .written = outcome else { return XCTFail() }
    XCTAssertEqual(preflights, [77])
    for event in harness.events {
      switch event {
      case .reserve: eventsInOrder.append("reserve")
      case .publish: eventsInOrder.append("publish")
      default: break
      }
    }
    XCTAssertEqual(eventsInOrder, ["reserve", "publish"])
  }

  func testUntransferableHandleLeavesNothingVisible() {
    let harness = BootHarness()
    var writer = HarnessWriter(harness: harness, end: 9)
    let (tags, handles) = entryArrays([(15, 1001), (4096, 1002), (4097, 1003)])
    let scratch = scratch()

    // The second handle may not leave its table: the reservation must be
    // withdrawn, nothing published and no handle moved.
    let outcome = StartupWritePlan.write(
      identity: harness.makeIdentity(),
      tags: UnsafeBufferPointer(tags), handles: UnsafeBufferPointer(handles),
      scratch: scratch,
      authority: { $0 != 1002 }, transport: &writer)
    XCTAssertEqual(outcome, .untransferable(1))
    XCTAssertNil(harness.published[9])
    XCTAssertTrue(
      harness.events.contains(.withdraw(end: 9)), "reservation survived: \(harness.events)")
    XCTAssertFalse(
      harness.events.contains { if case .publish = $0 { return true }; return false })
  }

  func testMalformedShapesNeverReserve() {
    let harness = BootHarness()
    var writer = HarnessWriter(harness: harness, end: 9)
    let scratch = scratch()

    for entries: [(UInt32, UInt64)] in [
      [(0, 1)],  // tag zero is not a startup tag
      [(17, 1)],  // tags 17...4095 are not valid
      [(15, 0)],  // a zero handle
      [(15, 1), (15, 2)],  // one tag twice
    ] {
      let (tags, handles) = entryArrays(entries)
      harness.events.removeAll()
      let outcome = StartupWritePlan.write(
        identity: harness.makeIdentity(),
        tags: UnsafeBufferPointer(tags), handles: UnsafeBufferPointer(handles),
        scratch: scratch, authority: { _ in true }, transport: &writer)
      XCTAssertEqual(outcome, .invalidShape, "entries \(entries)")
      XCTAssertTrue(harness.events.isEmpty, "the transport was touched for \(entries)")
    }
  }

  func testFullChannelReportsNoSpaceAndMovesNothing() {
    final class FullWriter: StartupWriteTransport {
      struct Reservation {}
      var published = false
      func reserve(byteCount: Int, handles: UnsafeBufferPointer<UInt64>) -> Reservation? { nil }
      func withdraw(_ reservation: Reservation) {}
      func publish(
        _ reservation: Reservation, bytes: UnsafeRawBufferPointer,
        handles: UnsafeBufferPointer<UInt64>
      ) { published = true }
    }
    var writer = FullWriter()
    let (tags, handles) = entryArrays([(15, 1)])
    let scratch = scratch()
    let harness = BootHarness()
    let outcome = StartupWritePlan.write(
      identity: harness.makeIdentity(),
      tags: UnsafeBufferPointer(tags), handles: UnsafeBufferPointer(handles),
      scratch: scratch, authority: { _ in true }, transport: &writer)
    XCTAssertEqual(outcome, .noSpace)
    XCTAssertFalse(writer.published)
  }
}
