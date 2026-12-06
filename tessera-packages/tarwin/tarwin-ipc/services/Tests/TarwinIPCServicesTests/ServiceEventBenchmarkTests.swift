import TarwinIPCServices
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Scale evidence for event publication: encoding the shared header and
/// validating counts is one fixed-width operation. Cost must not grow with
/// the number of events already published because nothing in the writer is a
/// history scan, allocation or registry update.
final class ServiceEventBenchmarkTests: XCTestCase {

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private final class AcceptingChannel: ServiceEventChannel {
    var checksum: UInt64 = 0
    func writeEvent(
      _ message: UnsafeRawBufferPointer,
      handles: UnsafeBufferPointer<UInt64>
    ) -> Bool {
      checksum &+= UInt64(message.count) &+ UInt64(handles.count)
      return true
    }
  }

  private struct OneByteBody: ServiceEventBodyEncoder {
    mutating func encodeEventBody(
      into body: UnsafeMutableRawBufferPointer,
      handles: UnsafeMutableBufferPointer<UInt64>
    ) -> (bytes: Int, handles: Int)? {
      body[0] = 1
      return (1, 0)
    }
  }

  private func measure(events: UInt64) -> UInt64 {
    let message = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    message.initializeMemory(as: UInt8.self, repeating: 0)
    let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    handles.initialize(repeating: 0)
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = AcceptingChannel()
    var encoder = OneByteBody()
    let start = Self.nanoseconds()
    for ordinal in 1...events {
      XCTAssertEqual(
        ServiceEventWriter.write(
          channel: &channel, ordinal: ordinal, version: 1, encoder: &encoder,
          message: message, handles: handles),
        .written)
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertNotEqual(channel.checksum, 0)
    return elapsed / events
  }

  func testPublicationCostIsFlatInCompletedEventHistory() {
    let small = measure(events: 256)
    let large = measure(events: 16_384)
    print("service event: \(small) ns/event over 256, \(large) ns/event over 16,384")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "event publication cost grew with completed event history")
  }
}
