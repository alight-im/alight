import TarwinIPC
import XCTest

private func routedMessage(transaction: UInt64, flags: UInt32, byteCount: Int = 24) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: byteCount)
  guard byteCount >= 24 else { return bytes }
  for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: transaction >> (index * 8)) }
  for index in 0..<4 { bytes[16 + index] = UInt8(truncatingIfNeeded: flags >> (index * 8)) }
  return bytes
}

final class ChannelCallRoutingTests: XCTestCase {
  private func route(
    _ bytes: [UInt8], harness: ChannelCallHarness, now: UInt64 = 0
  ) -> ChannelCallResponseRouting {
    bytes.withUnsafeBytes { routeChannelCallResponse(bytes: $0, calls: &harness.table, at: now) }
  }

  func testLiveMatchingResponseIsConsumedExactlyOnce() {
    let harness = ChannelCallHarness()
    guard let (_, operation) = harness.open(77) else { return XCTFail("open failed") }
    guard case .matched(let pending) = route(routedMessage(transaction: 77, flags: 1), harness: harness)
    else { return XCTFail("live response did not match") }
    XCTAssertEqual(pending.operation, operation)
    XCTAssertEqual(route(routedMessage(transaction: 77, flags: 1), harness: harness), .ordinary)
  }

  func testUnrelatedNonresponseAndMalformedMessagesRemainOrdinary() {
    let harness = ChannelCallHarness()
    guard let _ = harness.open(77) else { return XCTFail("open failed") }
    XCTAssertEqual(route(routedMessage(transaction: 78, flags: 1), harness: harness), .ordinary)
    XCTAssertEqual(route(routedMessage(transaction: 77, flags: 0), harness: harness), .ordinary)
    XCTAssertEqual(route(routedMessage(transaction: 0, flags: 1), harness: harness), .ordinary)
    XCTAssertEqual(route(routedMessage(transaction: 77, flags: 1, byteCount: 23), harness: harness), .ordinary)
    XCTAssertEqual(harness.table.count, 1)
  }

  func testOversizedMessageCannotConsumeCall() {
    let harness = ChannelCallHarness()
    guard let _ = harness.open(77) else { return XCTFail("open failed") }
    XCTAssertEqual(
      route(routedMessage(transaction: 77, flags: 1, byteCount: 65_537), harness: harness),
      .ordinary)
    XCTAssertEqual(harness.table.count, 1)
  }

  func testExpiredTransactionIsTakenAndItsResponseIsDiscarded() {
    let harness = ChannelCallHarness()
    guard let _ = harness.open(77, deadline: 10) else { return XCTFail("open failed") }
    guard case .expiredDiscarded(let pending) = route(
      routedMessage(transaction: 77, flags: 1), harness: harness, now: 10)
    else { return XCTFail("expired response did not win timeout") }
    XCTAssertEqual(pending.transaction, 77)
    XCTAssertEqual(harness.table.count, 0)
    // The enum's distinct case is the consumption evidence: the composer
    // finishes Timeout and drops these exact response bytes. Replaying the
    // same bytes after the transaction is gone is ordinary input only because
    // they no longer identify a live cancelled call.
    XCTAssertEqual(
      route(routedMessage(transaction: 77, flags: 1), harness: harness, now: 10), .ordinary)
  }
}
