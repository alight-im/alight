import TarwinIPC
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

  private final class RepeatingReadChannel: ServiceEventReadChannel {
    let wire: [UInt8]
    var checksum: UInt64 = 0

    init() {
      var bytes = [UInt8](repeating: 0, count: 32)
      bytes[8] = 1
      bytes[16] = 4
      bytes[24] = 1
      wire = bytes
    }

    func readEvent(
      into message: UnsafeMutableRawBufferPointer,
      handles: UnsafeMutableBufferPointer<UInt64>
    ) -> ServiceEventTransportRead {
      for index in 0..<32 { message[index] = wire[index] }
      checksum &+= 1
      return .message(bytes: 32, handles: 0)
    }

    func closeUndispatchedEventHandles(
      _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
    ) {
      checksum &+= UInt64(count)
    }
  }

  private final class AcceptingDispatcher: ServiceEventDispatcher {
    var checksum: UInt64 = 0
    func dispatchEvent(
      _ event: ServiceEventMessage,
      handles: UnsafeBufferPointer<UInt64>
    ) -> Bool {
      checksum &+= event.ordinal &+ UInt64(handles.count)
      return true
    }
  }

  private func measureReads(events: UInt64) -> UInt64 {
    let message = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    message.initializeMemory(as: UInt8.self, repeating: 0)
    let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    handles.initialize(repeating: 0)
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = RepeatingReadChannel()
    var dispatcher = AcceptingDispatcher()
    let start = Self.nanoseconds()
    for _ in 1...events {
      XCTAssertEqual(
        ServiceEventReader.receive(
          channel: &channel, dispatcher: &dispatcher, message: message, handles: handles),
        .dispatched(ordinal: 1, version: 0, flags: 0, bodyBytes: 8, handles: 0))
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(channel.checksum, events)
    XCTAssertNotEqual(dispatcher.checksum, 0)
    return elapsed / events
  }

  func testEventReceiveCostIsFlatInCompletedEventHistory() {
    let small = measureReads(events: 256)
    let large = measureReads(events: 16_384)
    print("service event receive: \(small) ns/event over 256, \(large) ns/event over 16,384")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "event receive cost grew with completed event history")
  }

  private func measureDrain(events: Int) -> UInt64 {
    let message = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    message.initializeMemory(as: UInt8.self, repeating: 0)
    let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    handles.initialize(repeating: 0)
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = RepeatingReadChannel()
    var dispatcher = AcceptingDispatcher()
    let start = Self.nanoseconds()
    let report = ServiceEventReader.drain(
      channel: &channel, dispatcher: &dispatcher, message: message, handles: handles,
      limit: events)
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(report.dispatched, events)
    XCTAssertFalse(report.reachedEmpty)
    XCTAssertNotEqual(dispatcher.checksum, 0)
    return elapsed / UInt64(events)
  }

  func testEventDrainCostPerEventIsFlatInCompletedEventHistory() {
    let small = measureDrain(events: 256)
    let large = measureDrain(events: 16_384)
    print("service event drain: \(small) ns/event over 256, \(large) ns/event over 16,384")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "bounded event-drain cost grew per event with completed event history")
  }
}
