import TarwinIPC
import TarwinIPCServices
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Scale evidence for the asynchronous service-client runtime. Submission is
/// one fixed-width header write, generated body invocation and transport
/// entry; completion is one packet validation and fixed-width response parse.
/// No transaction table, ordinal registry or completion history exists here,
/// so cost must remain flat in completed-call history.
final class ServiceAsyncClientBenchmarkTests: XCTestCase {

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private final class SubmittingChannel: ServiceAsyncClientChannel {
    var checksum: UInt64 = 0
    private var nextTransaction: UInt64 = 1

    func submitCall(
      request: UnsafeMutableRawBufferPointer,
      requestHandles: UnsafeBufferPointer<UInt64>,
      response: UnsafeMutableRawBufferPointer,
      responseHandles: UnsafeMutableBufferPointer<UInt64>,
      deadline: UInt64,
      key: UInt64
    ) -> ServiceAsyncClientSubmitOutcome {
      for index in 0..<8 {
        request[index] = UInt8(truncatingIfNeeded: nextTransaction >> UInt64(index * 8))
      }
      nextTransaction &+= 1
      if nextTransaction == 0 { nextTransaction = 1 }
      checksum &+= UInt64(request.count) &+ UInt64(requestHandles.count)
      return .submitted
    }

    func cancelCall(key: UInt64) -> ServiceAsyncClientCancelOutcome {
      checksum &+= key
      return .operations(1)
    }

    func closeUndispatchedResponseHandles(
      _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
    ) {
      checksum &+= UInt64(count)
    }
  }

  private struct OneByteRequest: ServiceClientRequestEncoder {
    mutating func encodeRequestBody(
      into body: UnsafeMutableRawBufferPointer,
      handles: UnsafeMutableBufferPointer<UInt64>
    ) -> (bytes: Int, handles: Int)? {
      body[0] = 1
      return (1, 0)
    }
  }

  private func putUInt64(
    _ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    for index in 0..<8 {
      bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }

  private func putUInt32(
    _ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    for index in 0..<4 {
      bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
    }
  }

  private func measure(calls: UInt64) -> UInt64 {
    let request = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    request.initializeMemory(as: UInt8.self, repeating: 0)
    let response = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    response.initializeMemory(as: UInt8.self, repeating: 0)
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

    putUInt64(0, into: response, at: 0)
    putUInt64(77, into: response, at: 8)
    putUInt32(ServiceWireFormat.responseFlag, into: response, at: 16)
    putUInt32(1, into: response, at: 20)
    response[ServiceWireFormat.headerBytes] = 2

    var channel = SubmittingChannel()
    var encoder = OneByteRequest()
    var checksum: UInt64 = 0
    let start = Self.nanoseconds()
    for _ in 0..<calls {
      let submitted = ServiceAsyncClient.submit(
        channel: &channel, ordinal: 77, version: 1,
        encoder: &encoder, request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles, deadline: .max, key: 17)
      guard case .submitted(let transaction) = submitted else {
        checksum &+= 1
        continue
      }
      putUInt64(transaction, into: response, at: 0)
      var completion = PortPacket()
      completion.kind = ServiceAsyncClient.completionKind
      completion.result0 = 32
      let outcome = ServiceAsyncClient.complete(
        channel: &channel, completion: completion, transaction: transaction, ordinal: 77,
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      if case .reply(let version, let flags, let bodyBytes, let handles) = outcome {
        checksum &+= UInt64(version) &+ UInt64(flags) &+ UInt64(bodyBytes) &+ UInt64(handles)
      } else {
        checksum &+= 1
      }
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertNotEqual(checksum, 0)
    XCTAssertNotEqual(channel.checksum, 0)
    return elapsed / calls
  }

  private func measureTable(calls: UInt64, capacity: Int, cancelEach: Bool = false) -> UInt64 {
    let slotStorage = UnsafeMutableBufferPointer<ServiceAsyncClientCallSlot>.allocate(
      capacity: capacity)
    slotStorage.initialize(repeating: ServiceAsyncClientCallSlot())
    let request = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    request.initializeMemory(as: UInt8.self, repeating: 0)
    let response = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    response.initializeMemory(as: UInt8.self, repeating: 0)
    let requestHandles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    requestHandles.initialize(repeating: 0)
    let responseHandles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    responseHandles.initialize(repeating: 0)
    defer {
      slotStorage.deallocate()
      request.deallocate()
      response.deallocate()
      requestHandles.deallocate()
      responseHandles.deallocate()
    }
    guard var table = ServiceAsyncClientCallTable(slots: slotStorage) else {
      XCTFail("table refused pinned slots")
      return UInt64.max
    }

    putUInt64(77, into: response, at: 8)
    putUInt32(ServiceWireFormat.responseFlag, into: response, at: 16)
    putUInt32(1, into: response, at: 20)
    response[ServiceWireFormat.headerBytes] = 2

    var channel = SubmittingChannel()
    var encoder = OneByteRequest()
    var checksum: UInt64 = 0
    let start = Self.nanoseconds()
    for _ in 0..<calls {
      let submitted = table.submit(
        channel: &channel, ordinal: 77, version: 1, encoder: &encoder,
        request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles, deadline: .max)
      guard case .submitted(let key, let transaction) = submitted else {
        checksum &+= 1
        continue
      }
      putUInt64(transaction, into: response, at: 0)
      if cancelEach, case .unknownKey = table.cancel(channel: &channel, key: key) {
        checksum &+= 1
      }
      var completion = PortPacket()
      completion.kind = ServiceAsyncClient.completionKind
      completion.result0 = 32
      completion.key = key
      if case .completed(_, let outcome, _) = table.complete(
        channel: &channel, completion: completion),
        case .reply(let version, let flags, let bodyBytes, let handles) = outcome
      {
        checksum &+= UInt64(version) &+ UInt64(flags) &+ UInt64(bodyBytes) &+ UInt64(handles)
      } else {
        checksum &+= 1
      }
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertNotEqual(checksum, 0)
    XCTAssertEqual(table.count, 0)
    return elapsed / calls
  }

  func testSubmissionAndCompletionCostIsFlatInCompletedCallHistory() {
    let small = measure(calls: 256)
    let large = measure(calls: 16_384)
    print("async service client: \(small) ns/call over 256, \(large) ns/call over 16,384")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "asynchronous service-client cost grew with completed call history")
  }

  func testTableRoutingCostIsFlatInHistoryAndCapacity() {
    let small = measureTable(calls: 256, capacity: 16)
    let large = measureTable(calls: 16_384, capacity: 4_096)
    print(
      "async service client table: \(small) ns/call over 256/16, "
        + "\(large) ns/call over 16,384/4,096")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "asynchronous service-client table cost grew with history or capacity")
  }

  func testTableCancellationCostIsFlatInHistoryAndCapacity() {
    let small = measureTable(calls: 256, capacity: 16, cancelEach: true)
    let large = measureTable(calls: 16_384, capacity: 4_096, cancelEach: true)
    print(
      "async service client cancellation: \(small) ns/call over 256/16, "
        + "\(large) ns/call over 16,384/4,096")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "asynchronous service-client cancellation cost grew with history or capacity")
  }
}
