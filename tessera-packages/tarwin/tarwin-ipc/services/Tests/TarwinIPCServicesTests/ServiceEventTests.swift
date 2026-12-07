import TarwinIPC
import TarwinIPCServices
import XCTest

/// Behavioral tests of service-event publication. The wire assertions are
/// contract behavior: an event must be distinguishable from a reply by its
/// zero transaction and EVENT-only routing bits, and malformed generated
/// counts must never become channel traffic.
final class ServiceEventTests: XCTestCase {

  private final class RecordingChannel: ServiceEventChannel {
    var written: [([UInt8], [UInt64])] = []
    var accept = true

    func writeEvent(
      _ message: UnsafeRawBufferPointer,
      handles: UnsafeBufferPointer<UInt64>
    ) -> Bool {
      written.append((Array(message), Array(handles)))
      return accept
    }
  }

  private struct CopyBody: ServiceEventBodyEncoder {
    var bytes: [UInt8]
    var handleCount: Int
    var declaredBytes: Int?
    var declaredHandles: Int?
    var returnNil = false

    mutating func encodeEventBody(
      into body: UnsafeMutableRawBufferPointer,
      handles: UnsafeMutableBufferPointer<UInt64>
    ) -> (bytes: Int, handles: Int)? {
      for index in bytes.indices where index < body.count { body[index] = bytes[index] }
      for index in 0..<min(handleCount, handles.count) { handles[index] = UInt64(0x900 + index) }
      if returnNil { return nil }
      return (declaredBytes ?? bytes.count, declaredHandles ?? handleCount)
    }
  }

  private func buffers(byteCount: Int = 128, handleCount: Int = 4) -> (
    UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>
  ) {
    let message = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: 8)
    message.initializeMemory(as: UInt8.self, repeating: 0)
    let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: handleCount)
    handles.initialize(repeating: 0)
    return (message, handles)
  }

  func testPublishedEventHasEventIdentityAndExactBodyAndHandles() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = RecordingChannel()
    var encoder = CopyBody(bytes: [7, 8, 9], handleCount: 2)

    let outcome = ServiceEventWriter.write(
      channel: &channel, ordinal: 0x1122_3344_5566_7788, version: 0x0102_0304,
      protocolFlags: 0x8000_0000, encoder: &encoder, message: message, handles: handles)

    XCTAssertEqual(outcome, .written)
    XCTAssertEqual(channel.written.count, 1)
    guard let event = channel.written.first else { return }
    XCTAssertEqual(event.0.count, 32)
    XCTAssertEqual(Array(event.0[0..<8]), [UInt8](repeating: 0, count: 8))
    XCTAssertEqual(
      Array(event.0[8..<16]), [0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11])
    XCTAssertEqual(Array(event.0[16..<20]), [4, 0, 0, 0x80])
    XCTAssertEqual(Array(event.0[20..<24]), [4, 3, 2, 1])
    XCTAssertEqual(Array(event.0[24..<32]), [7, 8, 9, 0, 0, 0, 0, 0])
    XCTAssertEqual(event.1, [0x900, 0x901])
  }

  func testNilBodyEncodingNeverReachesTheTransport() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = RecordingChannel()
    var encoder = CopyBody(bytes: [1], handleCount: 1, returnNil: true)

    XCTAssertEqual(
      ServiceEventWriter.write(
        channel: &channel, ordinal: 1, version: 1, encoder: &encoder,
        message: message, handles: handles),
      .malformedBody)
    XCTAssertTrue(channel.written.isEmpty)
  }

  func testOutOfCapacityBodyCountNeverReachesTheTransport() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = RecordingChannel()
    var encoder = CopyBody(bytes: [1], handleCount: 0, declaredBytes: 999)

    XCTAssertEqual(
      ServiceEventWriter.write(
        channel: &channel, ordinal: 1, version: 1, encoder: &encoder,
        message: message, handles: handles),
      .malformedBody)
    XCTAssertTrue(channel.written.isEmpty)
  }

  func testOutOfCapacityHandleCountNeverReachesTheTransport() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = RecordingChannel()
    var encoder = CopyBody(bytes: [1], handleCount: 0, declaredHandles: 99)

    XCTAssertEqual(
      ServiceEventWriter.write(
        channel: &channel, ordinal: 1, version: 1, encoder: &encoder,
        message: message, handles: handles),
      .malformedBody)
    XCTAssertTrue(channel.written.isEmpty)
  }

  func testWellFormedEventReportsTransportRefusalExactly() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = RecordingChannel()
    channel.accept = false
    var encoder = CopyBody(bytes: [1], handleCount: 1)

    XCTAssertEqual(
      ServiceEventWriter.write(
        channel: &channel, ordinal: 1, version: 1, encoder: &encoder,
        message: message, handles: handles),
      .transportFailed)
    XCTAssertEqual(channel.written.count, 1)
  }

  func testPublishedEventParsesBackToItsIdentityAndBody() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = RecordingChannel()
    var encoder = CopyBody(bytes: [7, 8, 9], handleCount: 0)
    XCTAssertEqual(
      ServiceEventWriter.write(
        channel: &channel, ordinal: 91, version: 2, protocolFlags: 0x4000_0000,
        encoder: &encoder, message: message, handles: handles),
      .written)
    guard let written = channel.written.first else { return XCTFail("missing event") }
    let parsed = written.0.withUnsafeBytes { unsafe ServiceEventMessage(parsing: $0) }
    XCTAssertEqual(parsed?.ordinal, 91)
    XCTAssertEqual(parsed?.version, 2)
    XCTAssertEqual(parsed?.flags, 0x4000_0000)
    XCTAssertEqual(parsed.map { Array($0.body) }, [7, 8, 9, 0, 0, 0, 0, 0])
  }

  func testTransportFlagInProtocolBitsNeverReachesTheTransport() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = RecordingChannel()
    var encoder = CopyBody(bytes: [1], handleCount: 0)

    XCTAssertEqual(
      ServiceEventWriter.write(
        channel: &channel, ordinal: 1, version: 1,
        protocolFlags: ServiceWireFormat.responseFlag, encoder: &encoder,
        message: message, handles: handles),
      .malformedBody)
    XCTAssertTrue(channel.written.isEmpty)
  }

  func testEventParserRefusesRepliesErrorsTransactionsAndTruncation() {
    func parse(transaction: UInt64, flags: UInt32, count: Int = 24) -> ServiceEventMessage? {
      var bytes = [UInt8](repeating: 0, count: count)
      for index in 0..<min(8, count) {
        bytes[index] = UInt8(truncatingIfNeeded: transaction >> UInt64(index * 8))
      }
      for index in 0..<4 where 16 + index < count {
        bytes[16 + index] = UInt8(truncatingIfNeeded: flags >> UInt32(index * 8))
      }
      return bytes.withUnsafeBytes { unsafe ServiceEventMessage(parsing: $0) }
    }
    XCTAssertNotNil(parse(transaction: 0, flags: 4))
    XCTAssertNil(parse(transaction: 0, flags: 4, count: 23))
    XCTAssertNil(parse(transaction: 1, flags: 4))
    XCTAssertNil(parse(transaction: 0, flags: 5))
    XCTAssertNil(parse(transaction: 0, flags: 6))
    XCTAssertNil(parse(transaction: 1, flags: 1))
    XCTAssertNil(parse(transaction: 1, flags: 3))
  }
}
