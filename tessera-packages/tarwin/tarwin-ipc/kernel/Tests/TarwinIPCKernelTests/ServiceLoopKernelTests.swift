import TarwinIPC
import TarwinIPCServices
import TarwinSched
import XCTest

/// The direct `ServiceLoopChannel` adapter over the kernel's synchronous
/// service calls used by these tests. In a user process the same adapter is
/// a thin wrapper around LibTessera; keeping the shape explicit here means
/// the loop's ordering is tested against `KernelServiceContext`, direct
/// switching and the real fused `Service.reply`, not only against a scripted
/// transport.
private struct KernelServiceLoopChannel: ServiceLoopChannel {
  var thread: ServiceThread
  let channel: UInt64

  private func copy(
    _ bytes: [UInt8], into message: UnsafeMutableRawBufferPointer,
    handles names: [UInt64], into handleBuffer: UnsafeMutableBufferPointer<UInt64>
  ) {
    precondition(bytes.count <= message.count && names.count <= handleBuffer.count)
    for index in bytes.indices { message[index] = bytes[index] }
    for index in names.indices { handleBuffer[index] = names[index] }
  }

  mutating func receive(
    into message: UnsafeMutableRawBufferPointer,
    handles handleBuffer: UnsafeMutableBufferPointer<UInt64>
  ) -> (transaction: UInt64, bytes: Int, handles: Int)? {
    let request = thread.receive(
      channel, capacity: UInt64(message.count), handleCapacity: UInt64(handleBuffer.count))
    guard request.status == 0 else { return nil }
    copy(request.bytes, into: message, handles: request.names, into: handleBuffer)
    return (request.transaction, request.bytes.count, request.names.count)
  }

  mutating func replyAndReceive(
    transaction: UInt64,
    message: UnsafeMutableRawBufferPointer,
    responseBytes: Int,
    responseHandles: Int,
    handles handleBuffer: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopNext {
    let response = Array(UnsafeRawBufferPointer(start: message.baseAddress, count: responseBytes))
    let responseNames = Array(
      UnsafeBufferPointer(start: handleBuffer.baseAddress, count: responseHandles))
    let outcome = thread.replyAndReceive(
      channel, transaction: transaction, response, handles: responseNames,
      capacity: UInt64(message.count), handleCapacity: UInt64(handleBuffer.count))
    guard outcome.request.status == 0 else { return .failed }
    guard outcome.request.transaction != 0 else { return .replied }
    copy(
      outcome.request.bytes, into: message, handles: outcome.request.names,
      into: handleBuffer)
    return .request(
      transaction: outcome.request.transaction,
      bytes: outcome.request.bytes.count,
      handles: outcome.request.names.count)
  }

  mutating func closeUndispatchedHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
  ) {
    for index in 0..<count { _ = thread.close(handles[index]) }
  }
}

/// The one-way kernel transport edge used by `ServiceEventWriter`. It is
/// deliberately the same composed kernel channel syscall user code reaches;
/// no test-only event wire format exists beside it.
private struct KernelServiceEventChannel: ServiceEventChannel {
  var thread: ServiceThread
  let channel: UInt64

  mutating func writeEvent(
    _ message: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<UInt64>
  ) -> Bool {
    thread.write(channel, Array(message), handles: Array(handles)) == 0
  }
}

private struct KernelEventBody: ServiceEventBodyEncoder {
  mutating func encodeEventBody(
    into body: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> (bytes: Int, handles: Int)? {
    body[0] = 0x5A
    body[1] = 0xA5
    return (2, 0)
  }
}

/// A method implementation small enough to show what the loop owns: it sees
/// no header and no transaction, only the ordinal, body and handles; the loop
/// owns the response header that the client receives.
private struct KernelEchoLoopHandler: ServiceLoopHandler {
  mutating func handle(
    ordinal: UInt64,
    version: UInt32,
    requestBody: UnsafeRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    responseBody: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopAnswer {
    for index in requestBody.indices { responseBody[index] = requestBody[index] &+ 1 }
    return .reply(bodyBytes: requestBody.count, handles: 0)
  }
}

final class ServiceLoopKernelTests: XCTestCase {
  private let server = 0
  private let client = 1

  private func expectedResponse(_ transaction: UInt64, requestFill: UInt8, byteCount: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: requestFill &+ 1, count: byteCount)
    for index in 0..<24 { bytes[index] = 0 }
    for index in 0..<8 { bytes[index] = UInt8(truncatingIfNeeded: transaction >> UInt64(index * 8)) }
    bytes[16] = 1
    return bytes
  }

  /// The production loop serving through the production kernel context. The
  /// first receive is a plain `Service.receive`; every later request arrives
  /// in the same system call as the previous reply, and every call runs the
  /// server on its caller's scheduling context. This is the end-to-end edge
  /// IP-082 exists for: no server run occurs merely to park again.
  func testServiceLoopServesDirectCallsThroughTheKernelContext() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let rounds = 5

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (ServiceLoopReport, Int) in
      let thread = ServiceThread(rig, world.server, slot: self.server)
      var transport = KernelServiceLoopChannel(thread: thread, channel: channel.b)
      var handler = KernelEchoLoopHandler()
      let message = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 8)
      message.initializeMemory(as: UInt8.self, repeating: 0)
      let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
      handles.initialize(repeating: 0)
      defer {
        message.deallocate()
        handles.deallocate()
      }
      let report = ServiceLoop.run(
        channel: &transport, handler: &handler, message: message, handles: handles)
      return (report, rig.cpus[0].charging == 2 ? 1 : 0)
    }

    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> ([ServiceThread.Message], UInt64) in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      let replies = (1...rounds).map {
        thread.call(
          channel.a, serviceWire(UInt64($0), response: false, fill: UInt8($0 + 40)))
      }
      return (replies, thread.close(channel.a))
    }

    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0.received, UInt64(rounds))
    XCTAssertEqual(served.0.replies, UInt64(rounds))
    XCTAssertEqual(served.0.malformed, 0)
    XCTAssertEqual(served.0.transportFailures, 0)
    XCTAssertEqual(served.0.fusedReplies, UInt64(rounds - 1))
    XCTAssertEqual(served.0.fallbackReceives, 1)
    XCTAssertEqual(called.1, 0)
    for round in 1...rounds {
      XCTAssertEqual(
        called.0[round - 1],
        ServiceThread.Message(
          status: 0,
          bytes: expectedResponse(UInt64(round), requestFill: UInt8(round + 40), byteCount: 64),
          names: []))
    }
    // Direct switching remained the transport for the whole loop: the
    // channel queue never became a fallback path.
    XCTAssertEqual(rig.services.pointee.queuedCount, 0)
  }

  /// A service event produced by the shared writer travels as an ordinary
  /// kernel channel message. The receiver can distinguish it from both a
  /// request and a reply by the wire contract alone: transaction zero and
  /// EVENT set with RESPONSE and ERROR clear.
  func testServiceEventWriterPublishesThroughTheKernelChannelContext() {
    let world = ServiceWorld()
    let channel = world.channel()
    let writing = ServiceThread(world.rig, world.client, slot: client)
    var transport = KernelServiceEventChannel(thread: writing, channel: channel.a)
    var encoder = KernelEventBody()
    let message = UnsafeMutableRawBufferPointer.allocate(byteCount: 128, alignment: 8)
    message.initializeMemory(as: UInt8.self, repeating: 0)
    let handles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    handles.initialize(repeating: 0)
    defer {
      message.deallocate()
      handles.deallocate()
    }

    XCTAssertEqual(
      ServiceEventWriter.write(
        channel: &transport, ordinal: 0xAABB_CCDD_EEFF_0011, version: 2_026_12,
        encoder: &encoder, message: message, handles: handles),
      .written)

    var reading = ServiceThread(world.rig, world.server, slot: server)
    let received = reading.take(channel.b)
    XCTAssertEqual(received.status, 0)
    XCTAssertEqual(received.bytes.count, 32)
    XCTAssertTrue(received.names.isEmpty)
    XCTAssertEqual(Array(received.bytes[0..<8]), [UInt8](repeating: 0, count: 8))
    XCTAssertEqual(
      Array(received.bytes[8..<16]), [0x11, 0x00, 0xFF, 0xEE, 0xDD, 0xCC, 0xBB, 0xAA])
    XCTAssertEqual(Array(received.bytes[16..<20]), [4, 0, 0, 0])
    XCTAssertEqual(Array(received.bytes[24..<26]), [0x5A, 0xA5])
    XCTAssertEqual(Array(received.bytes[26..<32]), [UInt8](repeating: 0, count: 6))
  }
}
