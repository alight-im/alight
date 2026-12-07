import TarwinIPC
import TarwinIPCServices
import XCTest

private func putUInt64(_ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
  for index in 0..<8 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

private func putUInt32(_ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
  for index in 0..<4 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
  }
}

private final class ScriptedClientChannel: ServiceClientChannel {
  enum Mode {
    case wireResponse
    case serviceError(ServiceWireError)
    case failure(ServiceWireError)
    case counts(bytes: Int, handles: Int)
  }

  var mode: Mode = .wireResponse
  var responseTransactionDelta: UInt64 = 0
  var responseOrdinalDelta: UInt64 = 0
  var responseFlags: UInt32 = ServiceWireFormat.responseFlag
  var responseVersion: UInt32 = 202610
  var responseBodyBytes = 1
  var responseHandlesToInstall = 0
  var responseError = ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0)
  var writeResponseError = false
  var mintsTransaction = true

  private var nextTransaction: UInt64 = 1
  private(set) var calls = 0
  private(set) var requests: [[UInt8]] = []
  private(set) var requestHandles: [[UInt64]] = []
  private(set) var closedHandles: [UInt64] = []

  func call(
    request: UnsafeMutableRawBufferPointer,
    requestHandles inputHandles: UnsafeBufferPointer<UInt64>,
    response: UnsafeMutableRawBufferPointer,
    responseHandles outputHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceClientTransportOutcome {
    if mintsTransaction {
      putUInt64(nextTransaction, into: request, at: 0)
      nextTransaction &+= 1
      if nextTransaction == 0 { nextTransaction = 1 }
    }
    calls += 1
    requests.append(Array(request))
    requestHandles.append(Array(inputHandles))

    switch mode {
    case .serviceError(let error): return .serviceError(error)
    case .failure(let error): return .failure(error)
    case .counts(let bytes, let handles): return .response(bytes: bytes, handles: handles)
    case .wireResponse: break
    }

    for index in 0..<response.count { response[index] = 0 }
    var transaction: UInt64 = 0
    var ordinal: UInt64 = 0
    for index in 0..<8 {
      transaction |= UInt64(request[index]) << UInt64(index * 8)
      ordinal |= UInt64(request[8 + index]) << UInt64(index * 8)
    }
    transaction &+= responseTransactionDelta
    ordinal &+= responseOrdinalDelta
    putUInt64(transaction, into: response, at: 0)
    putUInt64(ordinal, into: response, at: 8)
    putUInt32(responseFlags, into: response, at: 16)
    putUInt32(responseVersion, into: response, at: 20)

    let bodyBytes: Int
    if writeResponseError {
      let packed = UInt64(responseError.code) | UInt64(responseError.subsystem) << 32
        | UInt64(responseError.flags) << 48
      putUInt64(packed, into: response, at: ServiceWireFormat.headerBytes)
      putUInt64(responseError.detail, into: response, at: ServiceWireFormat.headerBytes + 8)
      bodyBytes = 16
    } else {
      if responseBodyBytes > 0 { response[ServiceWireFormat.headerBytes] = 0xA5 }
      bodyBytes = responseBodyBytes
    }
    let padding = ServiceWireFormat.padding(before: bodyBytes, alignment: 8)!
    let byteCount = ServiceWireFormat.headerBytes + bodyBytes + padding
    for index in 0..<min(responseHandlesToInstall, outputHandles.count) {
      outputHandles[index] = UInt64(900 + index)
    }
    return .response(bytes: byteCount, handles: responseHandlesToInstall)
  }

  func closeUndispatchedResponseHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
  ) {
    for index in 0..<count { closedHandles.append(handles[index]) }
  }
}

private struct OneByteRequest: ServiceClientRequestEncoder {
  var byte: UInt8 = 0x5A
  var handle: UInt64? = nil
  var overrideCounts: (bytes: Int, handles: Int)? = nil
  var writes = 0

  mutating func encodeRequestBody(
    into body: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> (bytes: Int, handles: Int)? {
    writes += 1
    if let overrideCounts { return overrideCounts }
    body[0] = byte
    if let handle {
      handles[0] = handle
      return (1, 1)
    }
    return (1, 0)
  }
}

private struct NilRequest: ServiceClientRequestEncoder {
  mutating func encodeRequestBody(
    into body: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> (bytes: Int, handles: Int)? { nil }
}

final class ServiceClientTests: XCTestCase {
  private func withBuffers<R>(
    _ body: (
      UnsafeMutableRawBufferPointer,
      UnsafeMutableBufferPointer<UInt64>,
      UnsafeMutableRawBufferPointer,
      UnsafeMutableBufferPointer<UInt64>
    ) -> R
  ) -> R {
    let request = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    request.initializeMemory(as: UInt8.self, repeating: 0xEE)
    let response = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    response.initializeMemory(as: UInt8.self, repeating: 0xEE)
    let requestHandles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    requestHandles.initialize(repeating: 0)
    let responseHandles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    responseHandles.initialize(repeating: 0)
    defer {
      request.deallocate()
      response.deallocate()
      requestHandles.deallocate()
      responseHandles.deallocate()
    }
    return body(request, requestHandles, response, responseHandles)
  }

  private func ordinal() -> UInt64 {
    Array("tessera.resolver".utf8).withUnsafeBytes { service in
      Array("resolve".utf8).withUnsafeBytes { method in
        serviceWireOrdinal(service: service, method: method)
      }
    }
  }

  func testCallWritesCanonicalRequestAndValidatesSuccessfulReply() {
    withBuffers { request, requestHandles, response, responseHandles in
      var channel = ScriptedClientChannel()
      channel.responseFlags |= 0x8000_0000
      var encoder = OneByteRequest(handle: 77)
      let serviceOrdinal = ordinal()

      let first = ServiceClient.call(
        channel: &channel, ordinal: serviceOrdinal,
        version: 202610, protocolFlags: 0x8000_0000, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(
        first,
        .reply(
          version: 202610, flags: 0x8000_0000,
          bodyBytes: 8, handles: 0))
      XCTAssertEqual(channel.calls, 1)
      XCTAssertEqual(channel.requestHandles, [[77]])
      XCTAssertEqual(channel.closedHandles, [])

      let wire = channel.requests.first ?? []
      XCTAssertEqual(wire.count, 32)
      var transaction: UInt64 = 0
      var wireOrdinal: UInt64 = 0
      for index in 0..<8 {
        transaction |= UInt64(wire[index]) << UInt64(index * 8)
        wireOrdinal |= UInt64(wire[8 + index]) << UInt64(index * 8)
      }
      XCTAssertEqual(transaction, 1)
      XCTAssertEqual(wireOrdinal, serviceOrdinal)
      XCTAssertEqual(Array(wire[16..<20]), [0, 0, 0, 0x80])
      XCTAssertEqual(Array(wire[20..<24]), [0x72, 0x17, 0x03, 0])
      XCTAssertEqual(wire[24], 0x5A)
      XCTAssertEqual(Array(wire[25..<32]), Array(repeating: 0, count: 7))

      _ = ServiceClient.call(
        channel: &channel, ordinal: serviceOrdinal,
        version: 202610, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      let second = channel.requests[1]
      var secondTransaction: UInt64 = 0
      for index in 0..<8 {
        secondTransaction |= UInt64(second[index]) << UInt64(index * 8)
      }
      XCTAssertEqual(secondTransaction, 2)
    }
  }

  func testMismatchedOrContaminatedReplyIsNotDispatchedAndItsHandlesAreClosed() {
    withBuffers { request, requestHandles, response, responseHandles in
      for mutation in 0..<4 {
        var channel = ScriptedClientChannel()
        channel.responseHandlesToInstall = 1
        switch mutation {
        case 0: channel.responseTransactionDelta = 1
        case 1: channel.responseOrdinalDelta = 1
        case 2: channel.responseFlags = 0
        default: channel.responseFlags = ServiceWireFormat.eventFlag
        }
        var encoder = OneByteRequest()
        let outcome = ServiceClient.call(
          channel: &channel, ordinal: ordinal(),
          version: 1, encoder: &encoder, request: request,
          requestHandles: requestHandles, response: response, responseHandles: responseHandles)
        if mutation <= 1 {
          XCTAssertEqual(outcome, .failed(.responseIdentityMismatch))
        } else {
          XCTAssertEqual(outcome, .failed(.malformedResponse))
        }
        XCTAssertEqual(channel.closedHandles, [900])
        responseHandles[0] = 0
      }
    }
  }

  func testExactWireErrorReplyBecomesServiceErrorAndInexactOneIsMalformed() {
    withBuffers { request, requestHandles, response, responseHandles in
      var channel = ScriptedClientChannel()
      channel.responseFlags = ServiceWireFormat.responseFlag | ServiceWireFormat.errorFlag
      channel.writeResponseError = true
      var encoder = OneByteRequest()
      let exact = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(exact, .serviceError(ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0)))

      channel.responseError = ServiceWireError(code: 24, subsystem: 2, flags: 0, detail: 0)
      let malformed = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(malformed, .failed(.malformedResponse))

      channel.responseHandlesToInstall = 1
      channel.responseError = ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0)
      let withHandles = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(withHandles, .failed(.malformedResponse))
      XCTAssertEqual(channel.closedHandles, [900])
    }
  }

  func testTransportErrorEdgesRemainDistinct() {
    withBuffers { request, requestHandles, response, responseHandles in
      var encoder = OneByteRequest()
      let service = ServiceWireError(code: 9, subsystem: 2, flags: 0, detail: 3)
      var channel = ScriptedClientChannel()
      channel.mode = .serviceError(service)
      let serviceOutcome = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(serviceOutcome, .serviceError(service))

      channel.mode = .serviceError(ServiceWireError(code: 24, subsystem: 2, flags: 0, detail: 0))
      let malformed = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(malformed, .failed(.malformedTransport))

      let failure = ServiceWireError(code: 10, subsystem: 0, flags: 0, detail: 0)
      channel.mode = .failure(failure)
      let failed = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(failed, .failed(.transport(failure)))

      channel.mode = .failure(ServiceWireError(code: 24, subsystem: 2, flags: 0, detail: 0))
      let malformedFailure = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(malformedFailure, .failed(.malformedTransport))
    }
  }

  func testEveryTransportOutcomeRequiresTheSentTransactionEdge() {
    withBuffers { request, requestHandles, response, responseHandles in
      var encoder = OneByteRequest()
      let serviceError = ServiceWireError(code: 9, subsystem: 2, flags: 0, detail: 3)
      let failure = ServiceWireError(code: 10, subsystem: 0, flags: 0, detail: 0)
      for mode in [
        ScriptedClientChannel.Mode.wireResponse,
        .serviceError(serviceError),
        .failure(failure),
      ] {
        var channel = ScriptedClientChannel()
        channel.mode = mode
        channel.mintsTransaction = false
        let outcome = ServiceClient.call(
          channel: &channel, ordinal: ordinal(),
          version: 1, encoder: &encoder, request: request,
          requestHandles: requestHandles, response: response, responseHandles: responseHandles)
        XCTAssertEqual(outcome, .failed(.malformedTransport))
      }
    }
  }

  func testMalformedRequestNeverEntersTheChannel() {
    withBuffers { request, requestHandles, response, responseHandles in
      var channel = ScriptedClientChannel()
      var nilEncoder = NilRequest()
      let nilOutcome = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &nilEncoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(nilOutcome, .failed(.malformedRequest))

      var badCounts = OneByteRequest(overrideCounts: (65_536, 0))
      let countOutcome = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &badCounts, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(countOutcome, .failed(.malformedRequest))

      var encoder = OneByteRequest()
      let lowFlagOutcome = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, protocolFlags: ServiceWireFormat.responseFlag, encoder: &encoder,
        request: request, requestHandles: requestHandles, response: response,
        responseHandles: responseHandles)
      XCTAssertEqual(lowFlagOutcome, .failed(.malformedRequest))

      XCTAssertEqual(channel.calls, 0)
      XCTAssertEqual(channel.requests, [])
    }
  }

  func testTransportThatDoesNotMintAFreshTransactionIsMalformed() {
    withBuffers { request, requestHandles, response, responseHandles in
      var encoder = OneByteRequest()
      var channel = ScriptedClientChannel()
      channel.mintsTransaction = false
      let outcome = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(outcome, .failed(.malformedTransport))
      XCTAssertEqual(channel.calls, 1)
    }
  }

  func testMalformedTransportCountsAreContained() {
    withBuffers { request, requestHandles, response, responseHandles in
      var encoder = OneByteRequest()
      responseHandles[0] = 42
      var channel = ScriptedClientChannel()
      channel.mode = .counts(bytes: 65_536, handles: 9)
      let outcome = ServiceClient.call(
        channel: &channel, ordinal: ordinal(),
        version: 1, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles)
      XCTAssertEqual(outcome, .failed(.malformedTransport))
      XCTAssertEqual(channel.closedHandles, [42])
    }
  }

  func testUnpaddedOrShortReplyShapeIsMalformed() {
    withBuffers { request, requestHandles, response, responseHandles in
      var encoder = OneByteRequest()
      for bytes in [0, 23, 25] {
        var channel = ScriptedClientChannel()
        channel.mode = .counts(bytes: bytes, handles: 0)
        let outcome = ServiceClient.call(
          channel: &channel, ordinal: ordinal(),
          version: 1, encoder: &encoder, request: request,
          requestHandles: requestHandles, response: response, responseHandles: responseHandles)
        XCTAssertEqual(outcome, .failed(.malformedResponse))
      }
    }
  }
}
