import TarwinIPC
import TarwinIPCServices
import XCTest

private func eventWire(
  ordinal: UInt64 = 91,
  transaction: UInt64 = 0,
  flags: UInt32 = ServiceWireFormat.eventFlag,
  version: UInt32 = 202610,
  body: [UInt8] = [1, 2, 3]
) -> [UInt8] {
  let padding = ServiceWireFormat.padding(before: body.count, alignment: 8)!
  var bytes = [UInt8](repeating: 0, count: 24 + body.count + padding)
  for index in 0..<8 {
    bytes[index] = UInt8(truncatingIfNeeded: transaction >> UInt64(index * 8))
    bytes[8 + index] = UInt8(truncatingIfNeeded: ordinal >> UInt64(index * 8))
  }
  for index in 0..<4 {
    bytes[16 + index] = UInt8(truncatingIfNeeded: flags >> UInt32(index * 8))
    bytes[20 + index] = UInt8(truncatingIfNeeded: version >> UInt32(index * 8))
  }
  for (index, byte) in body.enumerated() { bytes[24 + index] = byte }
  return bytes
}

private final class ScriptedEventReadChannel: ServiceEventReadChannel {
  enum Mode {
    case wire([UInt8], [UInt64])
    case counts(bytes: Int, handles: Int)
    case empty
    case failed
  }

  var mode: Mode
  var reads = 0
  var closed: [UInt64] = []

  init(_ mode: Mode) { self.mode = mode }

  func readEvent(
    into message: UnsafeMutableRawBufferPointer,
    handles output: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceEventTransportRead {
    reads += 1
    switch mode {
    case .empty: return .empty
    case .failed: return .failed
    case .counts(let bytes, let handles): return .message(bytes: bytes, handles: handles)
    case .wire(let bytes, let names):
      for index in 0..<min(bytes.count, message.count) { message[index] = bytes[index] }
      for index in 0..<min(names.count, output.count) { output[index] = names[index] }
      return .message(bytes: bytes.count, handles: names.count)
    }
  }

  func closeUndispatchedEventHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
  ) {
    for index in 0..<count { closed.append(handles[index]) }
  }
}

private final class RecordingEventWriteChannel: ServiceEventChannel {
  var written: [([UInt8], [UInt64])] = []
  func writeEvent(
    _ message: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    written.append((Array(message), Array(handles)))
    return true
  }
}

private struct ThreeByteEventBody: ServiceEventBodyEncoder {
  mutating func encodeEventBody(
    into body: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> (bytes: Int, handles: Int)? {
    body[0] = 1
    body[1] = 2
    body[2] = 3
    handles[0] = 0x700
    handles[1] = 0x701
    return (3, 2)
  }
}

private final class RecordingDispatcher: ServiceEventDispatcher {
  var accepted: Set<UInt64>
  var events: [(ordinal: UInt64, version: UInt32, flags: UInt32, body: [UInt8], handles: [UInt64])] = []

  init(accepted: Set<UInt64>) { self.accepted = accepted }

  func dispatchEvent(
    _ event: ServiceEventMessage,
    handles: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    events.append((event.ordinal, event.version, event.flags, Array(event.body), Array(handles)))
    return accepted.contains(event.ordinal)
  }
}

final class ServiceEventReaderTests: XCTestCase {
  private func buffers() -> (
    UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>
  ) {
    let message = UnsafeMutableRawBufferPointer.allocate(byteCount: 128, alignment: 8)
    message.initializeMemory(as: UInt8.self, repeating: 0)
    let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
    handles.initialize(repeating: 0)
    return (message, handles)
  }

  func testWireEventIsDispatchedWithIdentityAndBody() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = ScriptedEventReadChannel(.wire(eventWire(), []))
    var dispatcher = RecordingDispatcher(accepted: [91])

    let outcome = ServiceEventReader.receive(
      channel: &channel, dispatcher: &dispatcher, message: message, handles: handles)

    XCTAssertEqual(
      outcome,
      .dispatched(ordinal: 91, version: 202610, flags: 0, bodyBytes: 8, handles: 0))
    XCTAssertEqual(dispatcher.events.count, 1)
    XCTAssertEqual(dispatcher.events.first?.ordinal, 91)
    XCTAssertEqual(dispatcher.events.first?.version, 202610)
    XCTAssertEqual(dispatcher.events.first?.body, [1, 2, 3, 0, 0, 0, 0, 0])
    XCTAssertEqual(channel.closed, [])
  }

  func testWriterAndReaderRoundTripOneCanonicalEvent() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var writeChannel = RecordingEventWriteChannel()
    var encoder = ThreeByteEventBody()
    XCTAssertEqual(
      ServiceEventWriter.write(
        channel: &writeChannel, ordinal: 91, version: 202610,
        protocolFlags: 0x8000_0000, encoder: &encoder,
        message: message, handles: handles),
      .written)
    guard let published = writeChannel.written.first else { return XCTFail("missing event") }

    var readChannel = ScriptedEventReadChannel(.wire(published.0, published.1))
    var dispatcher = RecordingDispatcher(accepted: [91])
    XCTAssertEqual(
      ServiceEventReader.receive(
        channel: &readChannel, dispatcher: &dispatcher, message: message, handles: handles),
      .dispatched(ordinal: 91, version: 202610, flags: 0x8000_0000, bodyBytes: 8, handles: 2))
    XCTAssertEqual(dispatcher.events.first?.body, [1, 2, 3, 0, 0, 0, 0, 0])
    XCTAssertEqual(dispatcher.events.first?.handles, [0x700, 0x701])
    XCTAssertEqual(readChannel.closed, [])
  }

  func testProtocolFlagsAndHandlesReachOnlyTheAcceptedDispatcher() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    let wire = eventWire(flags: ServiceWireFormat.eventFlag | 0x8000_0000)
    var channel = ScriptedEventReadChannel(.wire(wire, [0x700, 0x701]))
    var dispatcher = RecordingDispatcher(accepted: [91])

    XCTAssertEqual(
      ServiceEventReader.receive(
        channel: &channel, dispatcher: &dispatcher, message: message, handles: handles),
      .dispatched(ordinal: 91, version: 202610, flags: 0x8000_0000, bodyBytes: 8, handles: 2))
    XCTAssertEqual(dispatcher.events.first?.handles, [0x700, 0x701])
    XCTAssertEqual(channel.closed, [])
  }

  func testRejectedOrdinalClosesEveryUndispatchedHandle() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = ScriptedEventReadChannel(.wire(eventWire(), [0x700, 0x701]))
    var dispatcher = RecordingDispatcher(accepted: [])

    XCTAssertEqual(
      ServiceEventReader.receive(
        channel: &channel, dispatcher: &dispatcher, message: message, handles: handles),
      .rejected(ordinal: 91))
    XCTAssertEqual(channel.closed, [0x700, 0x701])
  }

  func testNonEventsAreNotDispatchedAndTheirHandlesAreClosed() {
    let cases: [(UInt64, UInt32)] = [
      (1, ServiceWireFormat.eventFlag),
      (0, ServiceWireFormat.eventFlag | ServiceWireFormat.responseFlag),
      (0, ServiceWireFormat.responseFlag),
      (0, 0),
    ]
    for (transaction, flags) in cases {
      let (message, handles) = buffers()
      defer {
        message.deallocate()
        handles.deallocate()
      }
      var channel = ScriptedEventReadChannel(
        .wire(eventWire(transaction: transaction, flags: flags), [0x700]))
      var dispatcher = RecordingDispatcher(accepted: [91])

      XCTAssertEqual(
        ServiceEventReader.receive(
          channel: &channel, dispatcher: &dispatcher, message: message, handles: handles),
        .malformedEvent)
      XCTAssertTrue(dispatcher.events.isEmpty)
      XCTAssertEqual(channel.closed, [0x700])
    }
  }

  func testTruncatedAndNonCanonicalBlockShapesAreMalformed() {
    for wire in [
      Array(eventWire().dropLast()),
      Array(eventWire().dropFirst(23)),
    ] {
      let (message, handles) = buffers()
      defer {
        message.deallocate()
        handles.deallocate()
      }
      var channel = ScriptedEventReadChannel(.wire(wire, [0x700]))
      var dispatcher = RecordingDispatcher(accepted: [91])
      XCTAssertEqual(
        ServiceEventReader.receive(
          channel: &channel, dispatcher: &dispatcher, message: message, handles: handles),
        .malformedEvent)
      XCTAssertTrue(dispatcher.events.isEmpty)
      XCTAssertEqual(channel.closed, [0x700])
    }
  }

  func testImpossibleTransportCountsAreContainedAndClosedOnlyToCapacity() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    handles[0] = 0x700
    handles[1] = 0x701
    var channel = ScriptedEventReadChannel(.counts(bytes: 999, handles: 99))
    var dispatcher = RecordingDispatcher(accepted: [91])

    XCTAssertEqual(
      ServiceEventReader.receive(
        channel: &channel, dispatcher: &dispatcher, message: message, handles: handles),
      .malformedTransport)
    XCTAssertEqual(channel.closed, [0x700, 0x701])
  }

  func testEmptyAndFailedTransportEdgesRemainDistinct() {
    for (mode, expected) in [
      (ScriptedEventReadChannel.Mode.empty, ServiceEventReception.empty),
      (ScriptedEventReadChannel.Mode.failed, ServiceEventReception.transportFailed),
    ] {
      let (message, handles) = buffers()
      defer {
        message.deallocate()
        handles.deallocate()
      }
      var channel = ScriptedEventReadChannel(mode)
      var dispatcher = RecordingDispatcher(accepted: [91])
      XCTAssertEqual(
        ServiceEventReader.receive(
          channel: &channel, dispatcher: &dispatcher, message: message, handles: handles),
        expected)
      XCTAssertTrue(dispatcher.events.isEmpty)
      XCTAssertEqual(channel.closed, [])
    }
  }
}

private final class QueuedEventReadChannel: ServiceEventReadChannel {
  var modes: [ScriptedEventReadChannel.Mode]
  var closed: [UInt64] = []

  init(_ modes: [ScriptedEventReadChannel.Mode]) { self.modes = modes }

  func readEvent(
    into message: UnsafeMutableRawBufferPointer,
    handles output: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceEventTransportRead {
    guard !modes.isEmpty else { return .empty }
    let mode = modes.removeFirst()
    switch mode {
    case .empty: return .empty
    case .failed: return .failed
    case .counts(let bytes, let handles): return .message(bytes: bytes, handles: handles)
    case .wire(let bytes, let names):
      for index in 0..<min(bytes.count, message.count) { message[index] = bytes[index] }
      for index in 0..<min(names.count, output.count) { output[index] = names[index] }
      return .message(bytes: bytes.count, handles: names.count)
    }
  }

  func closeUndispatchedEventHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
  ) {
    for index in 0..<count { closed.append(handles[index]) }
  }
}

final class ServiceEventDrainTests: XCTestCase {
  private func buffers() -> (
    UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>
  ) {
    let message = UnsafeMutableRawBufferPointer.allocate(byteCount: 128, alignment: 8)
    message.initializeMemory(as: UInt8.self, repeating: 0)
    let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
    handles.initialize(repeating: 0)
    return (message, handles)
  }

  func testDrainConsumesBoundedEventsAndStopsAtEmpty() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var channel = QueuedEventReadChannel([
      .wire(eventWire(ordinal: 91), []),
      .wire(eventWire(ordinal: 92), [0x700]),
      .wire(eventWire(ordinal: 91, transaction: 1), [0x701]),
      .wire(eventWire(ordinal: 92), []),
    ])
    var dispatcher = RecordingDispatcher(accepted: [91])

    let report = ServiceEventReader.drain(
      channel: &channel, dispatcher: &dispatcher, message: message, handles: handles, limit: 8)

    XCTAssertEqual(report.dispatched, 1)
    XCTAssertEqual(report.rejected, 2)
    XCTAssertEqual(report.malformed, 1)
    XCTAssertTrue(report.reachedEmpty)
    XCTAssertFalse(report.transportFailed)
    // Every wire-valid event is offered to the dispatcher, because rejection
    // is the dispatcher's own answer; the malformed wire never reaches it.
    XCTAssertEqual(dispatcher.events.map(\.ordinal), [91, 92, 92])
    XCTAssertEqual(channel.closed, [0x700, 0x701])
  }

  func testDrainLimitLeavesAFullPassExplicitAndTransportFailureStops() {
    let (message, handles) = buffers()
    defer {
      message.deallocate()
      handles.deallocate()
    }
    var limitedChannel = QueuedEventReadChannel([
      .wire(eventWire(), []), .wire(eventWire(), []), .wire(eventWire(), []),
    ])
    var dispatcher = RecordingDispatcher(accepted: [91])
    let limited = ServiceEventReader.drain(
      channel: &limitedChannel, dispatcher: &dispatcher, message: message, handles: handles,
      limit: 2)
    XCTAssertEqual(limited.dispatched, 2)
    XCTAssertFalse(limited.reachedEmpty)
    XCTAssertFalse(limited.transportFailed)
    XCTAssertEqual(limitedChannel.modes.count, 1)

    var failedChannel = QueuedEventReadChannel([
      .wire(eventWire(), []), .failed, .wire(eventWire(), []),
    ])
    let failed = ServiceEventReader.drain(
      channel: &failedChannel, dispatcher: &dispatcher, message: message, handles: handles,
      limit: 4)
    XCTAssertEqual(failed.dispatched, 1)
    XCTAssertFalse(failed.reachedEmpty)
    XCTAssertTrue(failed.transportFailed)
    XCTAssertEqual(failedChannel.modes.count, 1)
  }
}
