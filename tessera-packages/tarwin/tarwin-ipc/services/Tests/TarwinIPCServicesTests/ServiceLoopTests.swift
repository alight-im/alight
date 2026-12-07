import TarwinIPC
import TarwinIPCServices
import XCTest

private struct LoopRequest {
  var transaction: UInt64
  var ordinal: UInt64
  var version: UInt32
  var flags: UInt32 = 0
  var body: [UInt8] = []
  var handles: [UInt64] = []
  var byteCount: Int? = nil
  var transportTransaction: UInt64? = nil
}

private final class ScriptedLoopChannel: ServiceLoopChannel {
  enum Mode {
    case fused
    case unfused
    case failReply
  }

  let mode: Mode
  private var requests: [LoopRequest]
  private var next = 0
  private(set) var responses: [[UInt8]] = []
  private(set) var responseHandles: [[UInt64]] = []
  private(set) var replyTransactions: [UInt64] = []
  private(set) var replyOperations = 0
  private(set) var closedHandles: [UInt64] = []
  private(set) var closeOperations = 0

  init(mode: Mode = .fused, requests: [LoopRequest]) {
    self.mode = mode
    self.requests = requests
  }

  private func putUInt64(_ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
    for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8)) }
  }

  private func putUInt32(_ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
    for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8)) }
  }

  private func deliver(
    _ request: LoopRequest,
    into message: UnsafeMutableRawBufferPointer,
    handles outputHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> (transaction: UInt64, bytes: Int, handles: Int)? {
    let byteCount = request.byteCount ?? 24 + request.body.count
    guard byteCount <= message.count, request.handles.count <= outputHandles.count else { return nil }
    message.initializeMemory(as: UInt8.self, repeating: 0)
    putUInt64(request.transaction, into: message, at: 0)
    putUInt64(request.ordinal, into: message, at: 8)
    putUInt32(request.flags, into: message, at: 16)
    putUInt32(request.version, into: message, at: 20)
    for index in request.body.indices where 24 + index < byteCount {
      message[24 + index] = request.body[index]
    }
    for index in request.handles.indices { outputHandles[index] = request.handles[index] }
    return (request.transportTransaction ?? request.transaction, byteCount, request.handles.count)
  }

  func receive(
    into message: UnsafeMutableRawBufferPointer,
    handles outputHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> (transaction: UInt64, bytes: Int, handles: Int)? {
    guard next < requests.count else { return nil }
    let request = requests[next]
    next += 1
    return deliver(request, into: message, handles: outputHandles)
  }

  func replyAndReceive(
    transaction: UInt64,
    message: UnsafeMutableRawBufferPointer,
    responseBytes: Int,
    responseHandles responseHandleCount: Int,
    handles outputHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopNext {
    replyOperations += 1
    replyTransactions.append(transaction)
    responses.append(Array(UnsafeRawBufferPointer(start: message.baseAddress, count: responseBytes)))
    responseHandles.append(
      Array(UnsafeBufferPointer(start: outputHandles.baseAddress, count: responseHandleCount)))
    if mode == .failReply { return .failed }
    guard mode == .fused, next < requests.count else { return .replied }
    let request = requests[next]
    next += 1
    guard let delivered = deliver(request, into: message, handles: outputHandles) else { return .replied }
    return .request(
      transaction: delivered.transaction, bytes: delivered.bytes, handles: delivered.handles)
  }

  func closeUndispatchedHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
  ) {
    closeOperations += 1
    closedHandles.append(contentsOf: UnsafeBufferPointer(start: handles.baseAddress, count: count))
  }
}

private struct EchoLoopHandler: ServiceLoopHandler {
  var protocolFlags: UInt32 = 0
  var ordinals: [UInt64] = []
  var versions: [UInt32] = []
  var requestBodies: [[UInt8]] = []
  var requestHandles: [[UInt64]] = []

  mutating func handle(
    ordinal: UInt64,
    version: UInt32,
    requestBody: UnsafeRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    responseBody: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopAnswer {
    ordinals.append(ordinal)
    versions.append(version)
    requestBodies.append(Array(requestBody))
    self.requestHandles.append(Array(requestHandles))
    for index in requestBody.indices {
      responseBody[index] = requestBody[index] &+ 1
    }
    responseHandles[0] = 99
    if protocolFlags != 0 {
      return .replyWithProtocolFlags(
        bodyBytes: requestBody.count, handles: 1, protocolFlags: protocolFlags)
    }
    return .reply(bodyBytes: requestBody.count, handles: 1)
  }
}

private struct InvalidAnswerLoopHandler: ServiceLoopHandler {
  mutating func handle(
    ordinal: UInt64,
    version: UInt32,
    requestBody: UnsafeRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    responseBody: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopAnswer {
    .reply(bodyBytes: responseBody.count + 1, handles: 1)
  }
}

private struct UnpaddableAnswerLoopHandler: ServiceLoopHandler {
  mutating func handle(
    ordinal: UInt64,
    version: UInt32,
    requestBody: UnsafeRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    responseBody: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopAnswer {
    .reply(bodyBytes: responseBody.count - 1, handles: 0)
  }
}

private struct ErrorLoopHandler: ServiceLoopHandler {
  mutating func handle(
    ordinal: UInt64,
    version: UInt32,
    requestBody: UnsafeRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    responseBody: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopAnswer {
    .error(ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0))
  }
}

private struct ProtocolErrorLoopHandler: ServiceLoopHandler {
  mutating func handle(
    ordinal: UInt64,
    version: UInt32,
    requestBody: UnsafeRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    responseBody: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopAnswer {
    .errorWithProtocolFlags(
      ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0),
      protocolFlags: 0x4000_0000)
  }
}

private struct InvalidErrorLoopHandler: ServiceLoopHandler {
  mutating func handle(
    ordinal: UInt64,
    version: UInt32,
    requestBody: UnsafeRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    responseBody: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopAnswer {
    // ShouldWait is retryable by definition and has no detail word. Both
    // facts are omitted here, making the body ambiguous on the wire even
    // though its fields physically fit.
    .error(ServiceWireError(code: 24, subsystem: 2, flags: 0, detail: 1))
  }
}

private func loopBuffers(
  _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> Void
) {
  let message = UnsafeMutableRawBufferPointer.allocate(byteCount: 128, alignment: 8)
  message.initializeMemory(as: UInt8.self, repeating: 0)
  let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
  handles.initialize(repeating: 0)
  defer {
    message.deallocate()
    handles.deallocate()
  }
  body(message, handles)
}

private func littleEndian64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

private func littleEndian32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
  UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

final class ServiceLoopTests: XCTestCase {
  func testFusedRepliesPreserveHeaderAndDeliverNextRequestInOneOperation() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(requests: [
        LoopRequest(
          transaction: 100, ordinal: 7, version: 2, body: [9, 8, 7], handles: [44]),
        LoopRequest(
          transaction: 101, ordinal: 8, version: 2, body: [1, 2], handles: []),
      ])
      var handler = EchoLoopHandler(protocolFlags: 0x8000_0000)
      let report = ServiceLoop.run(
        channel: &channel, handler: &handler, message: message, handles: handles)

      XCTAssertEqual(
        report,
        {
          var expected = ServiceLoopReport()
          expected.received = 2
          expected.replies = 2
          expected.fusedReplies = 1
          expected.fallbackReceives = 1
          return expected
        }())
      XCTAssertEqual(handler.ordinals, [7, 8])
      XCTAssertEqual(handler.requestBodies, [[9, 8, 7], [1, 2]])
      XCTAssertEqual(handler.requestHandles, [[44], []])
      XCTAssertEqual(channel.replyTransactions, [100, 101])
      XCTAssertEqual(channel.replyOperations, 2)
      XCTAssertEqual(channel.responses.count, 2)

      let first = channel.responses[0]
      XCTAssertEqual(littleEndian64(first, at: 0), 100)
      XCTAssertEqual(littleEndian64(first, at: 8), 7)
      XCTAssertEqual(littleEndian32(first, at: 16), 0x8000_0001)
      XCTAssertEqual(littleEndian32(first, at: 20), 2)
      XCTAssertEqual(first.count, 32)
      XCTAssertEqual(Array(first[24...]), [10, 9, 8, 0, 0, 0, 0, 0])
      XCTAssertEqual(channel.responseHandles[0], [99])
    }
  }

  func testMalformedRequestIsNeverDispatchedAndItsHandlesAreClosed() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(requests: [
        LoopRequest(
          transaction: 100, ordinal: 7, version: 2, flags: 1,
          body: [1], handles: [44, 45]),
        LoopRequest(
          transaction: 101, ordinal: 7, version: 2, body: [5], handles: []),
      ])
      var handler = EchoLoopHandler()
      let report = ServiceLoop.run(
        channel: &channel, handler: &handler, message: message, handles: handles)

      XCTAssertEqual(report.received, 2)
      XCTAssertEqual(report.malformed, 1)
      XCTAssertEqual(report.replies, 1)
      XCTAssertEqual(channel.closeOperations, 1)
      XCTAssertEqual(channel.closedHandles, [44, 45])
      XCTAssertEqual(handler.ordinals, [7])
      XCTAssertEqual(handler.requestBodies, [[5]])
      XCTAssertEqual(channel.replyTransactions, [101])
    }
  }

  func testShortRequestIsMalformedRatherThanTrustedAsAHeader() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(requests: [
        LoopRequest(
          transaction: 100, ordinal: 7, version: 2, body: [], handles: [44],
          byteCount: 12)
      ])
      var handler = EchoLoopHandler()
      let report = ServiceLoop.run(
        channel: &channel, handler: &handler, message: message, handles: handles)

      XCTAssertEqual(report.malformed, 1)
      XCTAssertEqual(report.replies, 0)
      XCTAssertEqual(report.transportFailures, 0)
      XCTAssertEqual(channel.closedHandles, [44])
      XCTAssertTrue(handler.ordinals.isEmpty)
    }
  }

  func testTransportTransactionMismatchIsNeverDispatchedOrReplied() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(requests: [
        LoopRequest(
          transaction: 100, ordinal: 7, version: 2, body: [1], handles: [44],
          transportTransaction: 101),
        LoopRequest(
          transaction: 102, ordinal: 7, version: 2, body: [5], handles: []),
      ])
      var handler = EchoLoopHandler()
      let report = ServiceLoop.run(
        channel: &channel, handler: &handler, message: message, handles: handles)

      XCTAssertEqual(report.received, 2)
      XCTAssertEqual(report.malformed, 1)
      XCTAssertEqual(report.replies, 1)
      XCTAssertEqual(channel.closedHandles, [44])
      XCTAssertEqual(handler.requestBodies, [[5]])
      XCTAssertEqual(channel.replyTransactions, [102])
    }
  }

  func testErrorAnswerIsExactlyOneStructuredErrorAndKeepsRequestIdentity() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(requests: [
        LoopRequest(transaction: 100, ordinal: 9, version: 3, body: [1], handles: [])
      ])
      var handler = ErrorLoopHandler()
      let report = ServiceLoop.run(
        channel: &channel, handler: &handler, message: message, handles: handles)

      XCTAssertEqual(report.errors, 1)
      XCTAssertEqual(report.replies, 1)
      XCTAssertEqual(channel.responses.count, 1)
      let response = channel.responses[0]
      XCTAssertEqual(response.count, 40)
      XCTAssertEqual(littleEndian64(response, at: 0), 100)
      XCTAssertEqual(littleEndian64(response, at: 8), 9)
      XCTAssertEqual(littleEndian32(response, at: 16), 3)
      response.withUnsafeBytes { bytes in
        XCTAssertEqual(
          serviceResponseError(bytes),
          ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0))
      }
      XCTAssertEqual(channel.responseHandles[0], [])
    }
  }

  func testErrorAnswerCanCarryProtocolDefinedHighFlags() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(requests: [
        LoopRequest(transaction: 100, ordinal: 9, version: 3, body: [1], handles: [])
      ])
      var handler = ProtocolErrorLoopHandler()
      _ = ServiceLoop.run(channel: &channel, handler: &handler, message: message, handles: handles)

      let response = channel.responses[0]
      XCTAssertEqual(littleEndian32(response, at: 16), 0x4000_0003)
      response.withUnsafeBytes { bytes in
        XCTAssertEqual(
          serviceResponseError(bytes),
          ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0))
      }
    }
  }

  func testGeneratedTransportFlagCannotEscapeThroughProtocolBits() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(requests: [
        LoopRequest(transaction: 100, ordinal: 9, version: 3, body: [1], handles: [])
      ])
      var handler = EchoLoopHandler(protocolFlags: ServiceWireFormat.eventFlag)
      _ = ServiceLoop.run(channel: &channel, handler: &handler, message: message, handles: handles)

      let response = channel.responses[0]
      XCTAssertEqual(littleEndian32(response, at: 16), 3)
      response.withUnsafeBytes { bytes in
        XCTAssertEqual(
          serviceResponseError(bytes),
          ServiceWireError(code: 10, subsystem: 0, flags: 0, detail: 0))
      }
      XCTAssertEqual(channel.responseHandles[0], [])
    }
  }

  func testInvalidStructuredErrorCannotBePublishedAsTheServiceError() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(requests: [
        LoopRequest(transaction: 100, ordinal: 9, version: 3, body: [1], handles: [])
      ])
      var handler = InvalidErrorLoopHandler()
      let report = ServiceLoop.run(
        channel: &channel, handler: &handler, message: message, handles: handles)

      XCTAssertEqual(report.errors, 1)
      XCTAssertEqual(report.replies, 1)
      XCTAssertEqual(channel.responses.count, 1)
      let response = channel.responses[0]
      XCTAssertEqual(response.count, 40)
      XCTAssertEqual(littleEndian64(response, at: 0), 100)
      XCTAssertEqual(littleEndian64(response, at: 8), 9)
      response.withUnsafeBytes { bytes in
        // The malformed generated error never reaches the wire. The exact
        // substitute is Unsupported, the same refusal as every other handler
        // answer that violates the loop's output contract.
        XCTAssertEqual(
          serviceResponseError(bytes),
          ServiceWireError(code: 10, subsystem: 0, flags: 0, detail: 0))
      }
      XCTAssertEqual(channel.responseHandles[0], [])
    }
  }

  func testInvalidHandlerAnswerCannotPublishMalformedResponse() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(requests: [
        LoopRequest(transaction: 100, ordinal: 9, version: 3, body: [1], handles: [])
      ])
      var handler = InvalidAnswerLoopHandler()
      let report = ServiceLoop.run(
        channel: &channel, handler: &handler, message: message, handles: handles)

      XCTAssertEqual(report.errors, 1)
      XCTAssertEqual(report.replies, 1)
      XCTAssertEqual(channel.responses.count, 1)
      let response = channel.responses[0]
      XCTAssertEqual(response.count, 40)
      XCTAssertEqual(littleEndian64(response, at: 0), 100)
      XCTAssertEqual(littleEndian64(response, at: 8), 9)
      XCTAssertEqual(littleEndian32(response, at: 16), 3)
      response.withUnsafeBytes { bytes in
        XCTAssertEqual(
          serviceResponseError(bytes),
          ServiceWireError(code: 10, subsystem: 0, flags: 0, detail: 0))
      }
      XCTAssertEqual(channel.responseHandles[0], [])
    }
  }

  func testUnfusedTransportStillServesEveryReplyThroughFallbackReceives() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(mode: .unfused, requests: [
        LoopRequest(transaction: 100, ordinal: 7, version: 2, body: [9], handles: []),
        LoopRequest(transaction: 101, ordinal: 7, version: 2, body: [10], handles: []),
      ])
      var handler = EchoLoopHandler()
      let report = ServiceLoop.run(
        channel: &channel, handler: &handler, message: message, handles: handles)

      XCTAssertEqual(report.received, 2)
      XCTAssertEqual(report.replies, 2)
      XCTAssertEqual(report.fusedReplies, 0)
      XCTAssertEqual(report.fallbackReceives, 2)
      XCTAssertEqual(handler.requestBodies, [[9], [10]])
    }
  }

  func testReplyTransportFailureEndsWithoutCountingAReply() {
    loopBuffers { message, handles in
      var channel = ScriptedLoopChannel(mode: .failReply, requests: [
        LoopRequest(transaction: 100, ordinal: 7, version: 2, body: [9], handles: [])
      ])
      var handler = EchoLoopHandler()
      let report = ServiceLoop.run(
        channel: &channel, handler: &handler, message: message, handles: handles)

      XCTAssertEqual(report.received, 1)
      XCTAssertEqual(report.replies, 0)
      XCTAssertEqual(report.transportFailures, 1)
    }
  }
}
