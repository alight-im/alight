import TarwinIPC
import TarwinIPCServices
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Scale evidence for the blocking service-client runtime: one call is a
/// fixed-width header write, generated body invocation, transport entry and
/// fixed-width response validation. There is no transaction table, ordinal
/// registry or history scan whose cost could grow with calls already made.
final class ServiceClientBenchmarkTests: XCTestCase {

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private final class ReplyingChannel: ServiceClientChannel {
    var checksum: UInt64 = 0
    private var nextTransaction: UInt64 = 1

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

    func call(
      request: UnsafeMutableRawBufferPointer,
      requestHandles: UnsafeBufferPointer<UInt64>,
      response: UnsafeMutableRawBufferPointer,
      responseHandles: UnsafeMutableBufferPointer<UInt64>
    ) -> ServiceClientTransportOutcome {
      putUInt64(nextTransaction, into: request, at: 0)
      nextTransaction &+= 1
      if nextTransaction == 0 { nextTransaction = 1 }
      memset(response.baseAddress, 0, response.count)
      for index in 0..<8 {
        response[index] = request[index]
        response[8 + index] = request[8 + index]
      }
      putUInt32(ServiceWireFormat.responseFlag, into: response, at: 16)
      putUInt32(1, into: response, at: 20)
      response[ServiceWireFormat.headerBytes] = request[ServiceWireFormat.headerBytes] &+ 1
      checksum &+= UInt64(request.count) &+ UInt64(requestHandles.count)
      return .response(bytes: ServiceWireFormat.headerBytes + 8, handles: 0)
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

    var channel = ReplyingChannel()
    var encoder = OneByteRequest()
    var checksum: UInt64 = 0
    let start = Self.nanoseconds()
    for _ in 0..<calls {
      let outcome = ServiceClient.call(
        channel: &channel, ordinal: 77, version: 1,
        encoder: &encoder, request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles)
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

  func testCallCostIsFlatInCompletedCallHistory() {
    let small = measure(calls: 256)
    let large = measure(calls: 16_384)
    print("service client: \(small) ns/call over 256, \(large) ns/call over 16,384")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "service-client cost grew with completed call history")
  }
}
