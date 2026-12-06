import TarwinIPCServices
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Scale evidence for the production service loop: its per-request cost is
/// validation, dispatch, one fixed-width header write and one reply operation.
/// It must not grow merely because many unrelated requests were served before
/// the measured one; there is no allocation, ordinal registry or history scan
/// hidden in the loop.
final class ServiceLoopBenchmarkTests: XCTestCase {

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private final class GeneratedChannel: ServiceLoopChannel {
    private var next: UInt64 = 1
    private let limit: UInt64
    private(set) var checksum: UInt64 = 0

    init(limit: UInt64) { self.limit = limit }

    private func putUInt64(
      _ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
    ) {
      for index in 0..<8 {
        bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
      }
    }

    private func deliver(
      _ transaction: UInt64,
      into message: UnsafeMutableRawBufferPointer,
      handles: UnsafeMutableBufferPointer<UInt64>
    ) -> (transaction: UInt64, bytes: Int, handles: Int) {
      message.initializeMemory(as: UInt8.self, repeating: 0)
      putUInt64(transaction, into: message, at: 0)
      putUInt64(3, into: message, at: 8)
      message[24] = UInt8(truncatingIfNeeded: transaction)
      return (transaction, 25, 0)
    }

    func receive(
      into message: UnsafeMutableRawBufferPointer,
      handles outputHandles: UnsafeMutableBufferPointer<UInt64>
    ) -> (transaction: UInt64, bytes: Int, handles: Int)? {
      guard next <= limit else { return nil }
      let transaction = next
      next += 1
      return deliver(transaction, into: message, handles: outputHandles)
    }

    func replyAndReceive(
      transaction: UInt64,
      message: UnsafeMutableRawBufferPointer,
      responseBytes: Int,
      responseHandles: Int,
      handles outputHandles: UnsafeMutableBufferPointer<UInt64>
    ) -> ServiceLoopNext {
      checksum &+= UInt64(responseBytes) &+ UInt64(responseHandles) &+ transaction
      guard next <= limit else { return .replied }
      let following = next
      next += 1
      let delivered = deliver(following, into: message, handles: outputHandles)
      return .request(
        transaction: delivered.transaction, bytes: delivered.bytes, handles: delivered.handles)
    }

    func closeUndispatchedHandles(
      _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
    ) {
      checksum &+= UInt64(count)
    }
  }

  private struct OneByteHandler: ServiceLoopHandler {
    mutating func handle(
      ordinal: UInt64,
      version: UInt32,
      requestBody: UnsafeRawBufferPointer,
      requestHandles: UnsafeBufferPointer<UInt64>,
      responseBody: UnsafeMutableRawBufferPointer,
      responseHandles: UnsafeMutableBufferPointer<UInt64>
    ) -> ServiceLoopAnswer {
      responseBody[0] = requestBody[0] &+ 1
      return .reply(bodyBytes: 1, handles: 0)
    }
  }

  private func measure(requests: UInt64) -> UInt64 {
    let message = UnsafeMutableRawBufferPointer.allocate(byteCount: 128, alignment: 8)
    message.initializeMemory(as: UInt8.self, repeating: 0)
    let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    handles.initialize(repeating: 0)
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = GeneratedChannel(limit: requests)
    var handler = OneByteHandler()
    let start = Self.nanoseconds()
    let report = ServiceLoop.run(
      channel: &channel, handler: &handler, message: message, handles: handles)
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(report.replies, requests)
    XCTAssertNotEqual(channel.checksum, 0)
    return elapsed / requests
  }

  func testServingCostIsFlatInCompletedRequestHistory() {
    let small = measure(requests: 256)
    let large = measure(requests: 16_384)
    print("service loop: \(small) ns/request over 256, \(large) ns/request over 16,384")
    // Machine load on the shared builder is broad, so exact equality is not
    // the contract. A scan of prior work or an allocation whose cost grows
    // with history would diverge by orders of magnitude; this factor only
    // admits cache and scheduling noise.
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "service loop cost grew with completed request history")
  }
}
