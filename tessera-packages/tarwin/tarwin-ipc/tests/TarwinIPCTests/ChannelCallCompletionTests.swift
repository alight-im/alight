import TarwinIPC
import XCTest

final class ChannelCallCompletionTests: XCTestCase {
  func testTerminalPacketShape() {
    let timeout = channelCallTerminalPacket(.timeout)
    XCTAssertEqual(
      [timeout.error, UInt32(timeout.subsystem), UInt32(timeout.errorFlags)],
      [25, 1, 0])
    XCTAssertEqual([timeout.detail, timeout.result0, timeout.result1], [0, 0, 0])
    let capacity = channelCallTerminalPacket(
      .bufferTooSmall(requiredBytes: 512, requiredHandles: 2))
    XCTAssertEqual([capacity.detail, capacity.result1], [512, 2])
    XCTAssertEqual(channelCallTerminalPacket(.peerClosed).error, 27)
    XCTAssertEqual(channelCallTerminalPacket(.invalidArgument).error, 1)
    XCTAssertEqual(channelCallTerminalPacket(.handleLimit).error, 33)
    let transfer = channelCallTerminalPacket(.transferFailed)
    XCTAssertEqual([transfer.error, UInt32(transfer.errorFlags)], [90, 2])
    let busy = channelCallTerminalPacket(.busy)
    XCTAssertEqual([busy.error, UInt32(busy.errorFlags)], [22, 4])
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

  func testCompletionValidationAcceptsExactSuccessAndErrorEvidence() {
    var success = PortPacket()
    success.kind = channelCallCompletionKind
    success.result0 = 65_536
    success.result1 = 64
    XCTAssertEqual(
      validateChannelCallCompletion(success), .reply(bytes: 65_536, handles: 64))
    success.result0 = 24
    success.result1 = 0
    XCTAssertEqual(validateChannelCallCompletion(success), .reply(bytes: 24, handles: 0))

    var timeout = channelCallTerminalPacket(.timeout)
    timeout.kind = channelCallCompletionKind
    XCTAssertEqual(
      validateChannelCallCompletion(timeout),
      .failure(ServiceWireError(code: 25, subsystem: 1, flags: 0, detail: 0), neededHandles: 0))

    var capacity = channelCallTerminalPacket(
      .bufferTooSmall(requiredBytes: 65_536, requiredHandles: 64))
    capacity.kind = channelCallCompletionKind
    XCTAssertEqual(
      validateChannelCallCompletion(capacity),
      .failure(ServiceWireError(code: 7, subsystem: 1, flags: 0, detail: 65_536), neededHandles: 64))

    var transfer = channelCallTerminalPacket(.transferFailed)
    transfer.kind = channelCallCompletionKind
    XCTAssertEqual(
      validateChannelCallCompletion(transfer),
      .failure(ServiceWireError(code: 90, subsystem: 1, flags: 2, detail: 0), neededHandles: 0))

    var service = PortPacket()
    service.kind = channelCallCompletionKind
    service.error = 20
    service.subsystem = 2
    XCTAssertEqual(
      validateChannelCallCompletion(service),
      .failure(ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0), neededHandles: 0))
  }

  func testCompletionValidationRejectsContaminatedSuccessLanes() {
    for mutation in 0..<9 {
      var packet = PortPacket()
      packet.kind = channelCallCompletionKind
      packet.result0 = 32
      packet.result1 = 1
      switch mutation {
      case 0: packet.kind = 3
      case 1: packet.flags = 1
      case 2: packet.aux = 1
      case 3: packet.subsystem = 1
      case 4: packet.errorFlags = 1
      case 5: packet.detail = 1
      case 6: packet.result0 = 23
      case 7: packet.result0 = 65_537
      default: packet.result1 = 65
      }
      XCTAssertEqual(validateChannelCallCompletion(packet), .malformed)
    }
  }

  func testCompletionValidationRejectsImpossibleErrorEvidence() {
    for mutation in 0..<7 {
      var packet: PortPacket
      switch mutation {
      case 0:
        packet = channelCallTerminalPacket(.timeout)
        packet.result1 = 1
      case 1:
        packet = channelCallTerminalPacket(.timeout)
        packet.result0 = 1
      case 2:
        packet = channelCallTerminalPacket(
          .bufferTooSmall(requiredBytes: 65_537, requiredHandles: 1))
        packet.result1 = 1
      case 3:
        packet = channelCallTerminalPacket(
          .bufferTooSmall(requiredBytes: 65_536, requiredHandles: 64))
        packet.result1 = 65
      case 4:
        packet = channelCallTerminalPacket(
          .bufferTooSmall(requiredBytes: 0, requiredHandles: 0))
      case 5:
        packet = channelCallTerminalPacket(.transferFailed)
        packet.errorFlags = 0
      default:
        packet = PortPacket()
        packet.error = 20
        packet.subsystem = 2
        packet.result1 = 1
      }
      packet.kind = channelCallCompletionKind
      XCTAssertEqual(validateChannelCallCompletion(packet), .malformed)
    }
  }
}
