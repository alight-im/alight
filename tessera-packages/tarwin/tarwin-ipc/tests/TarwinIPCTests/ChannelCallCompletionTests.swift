import TarwinIPC
import XCTest

final class ChannelCallCompletionTests: XCTestCase {
  func testTerminalPacketShape() {
    let timeout = channelCallTerminalPacket(.timeout)
    XCTAssertEqual(
      [timeout.error, UInt32(timeout.subsystem), UInt32(timeout.errorFlags)],
      [25, 1, 0])
    XCTAssertEqual([timeout.detail, timeout.result0, timeout.result1], [0, 0, 0])
    XCTAssertEqual(channelCallTerminalPacket(.bufferTooSmall(requiredBytes: 512)).detail, 512)
    XCTAssertEqual(channelCallTerminalPacket(.peerClosed).error, 27)
    XCTAssertEqual(channelCallTerminalPacket(.invalidArgument).error, 1)
    XCTAssertEqual(channelCallTerminalPacket(.handleLimit).error, 33)
    XCTAssertEqual(channelCallTerminalPacket(.transferFailed).error, 90)
  }

  func testExpiredDrainFinishesTimeoutExactlyOnceInDeadlineOrder() {
    let harness = ChannelCallHarness()
    guard let _ = harness.open(1, deadline: 20, object: 101),
      let _ = harness.open(2, deadline: 10, object: 102),
      let _ = harness.open(3, object: 103)
    else { return XCTFail("opens failed") }

    let drain = drainExpiredChannelCalls(from: &harness.table, at: 10, queue: &harness.port)
    XCTAssertEqual(drain, ChannelCallDrain(completed: 1, wake: 1))
    XCTAssertEqual(drainExpiredChannelCalls(from: &harness.table, at: 10, queue: &harness.port), ChannelCallDrain())
    let packet = harness.port.take()
    XCTAssertNotNil(packet)
    XCTAssertEqual([UInt64(packet?.error ?? 0), UInt64(packet?.kind ?? 0), packet?.key ?? 0], [25, 10, 90])
    XCTAssertEqual([packet?.result0 ?? 1, packet?.result1 ?? 1], [0, 0])
    XCTAssertNil(harness.port.take())
    XCTAssertEqual(harness.table.count, 2)
  }

  func testPeerCloseDrainFinishesEveryLiveCallPeerClosed() {
    let harness = ChannelCallHarness()
    guard let _ = harness.open(1, object: 101), let _ = harness.open(2, object: 102)
    else { return XCTFail("opens failed") }
    let drain = drainPeerClosedChannelCalls(from: &harness.table, at: 30, queue: &harness.port)
    XCTAssertEqual(drain.completed, 2)
    XCTAssertEqual(drain.wake, 2)
    XCTAssertEqual(harness.port.take()?.error, 27)
    XCTAssertEqual(harness.port.take()?.error, 27)
    XCTAssertNil(harness.port.take())
    XCTAssertEqual(harness.table.count, 0)
  }

  func testCancellationCompletionUsesCancellationPathAndWinsExactlyOnce() {
    let harness = ChannelCallHarness()
    guard let (_, operation) = harness.open(4, object: 104) else {
      return XCTFail("open failed")
    }
    var pending: PendingChannelCall?
    XCTAssertEqual(
      harness.port.cancel(key: 90) { operation in
        pending = harness.table.cancelOperation(operation)
      }, 1)
    guard let pending else { return XCTFail("table cancellation missed operation") }
    XCTAssertEqual(pending.operation, operation)
    XCTAssertEqual(finishCancelledChannelCall(pending, at: 44, queue: &harness.port), 1)
    let packet = harness.port.take()
    XCTAssertEqual([UInt64(packet?.error ?? 0), UInt64(packet?.subsystem ?? 0), packet?.key ?? 0], [26, 1, 90])
    // A later terminal finish cannot commit the same operation again.
    XCTAssertEqual(finishChannelCall(pending, error: .timeout, at: 45, queue: &harness.port), 0)
    XCTAssertNil(harness.port.take())
  }
}
