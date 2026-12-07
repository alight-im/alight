import LibTesseraNative
import LibTesseraServiceTransport
import LibTesseraTarwin
import TarwinABI
import TarwinIPC
import TarwinIPCServices
import TarwinSched
import Testing

// The user-space adapters of `LibTesseraServiceTransport` running the
// production service loop and event writer over the kernel's real channel
// and synchronous-service objects. These tests pin behavior rather than a
// second transport encoding: the bytes on the wire, handle movement and the
// fused reply/receive edges all come from `ServiceKernel`.

private let transportVersion: UInt32 = 202_610
private let transportServerSlot = 0
private let transportClientSlot = 1

/// One request whose transaction field is left for `Channel.call` to stamp.
private func transportRequest(body: [UInt8], ordinal: UInt64 = 0x5E71) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: MessageHeader.byteCount + body.count)
  bytes.withUnsafeMutableBytes { raw in
    MessageHeader(ordinal: ordinal, version: transportVersion).encode(into: raw)
    for index in body.indices { raw[MessageHeader.byteCount + index] = body[index] }
  }
  return bytes
}

/// One blocking request/response exchange through a client kernel thread.
private struct TransportClient: ~Copyable {
  var tessera: LibTessera<ServiceGate>
  let ids = TransactionIds()

  struct Reply {
    var bytes: [UInt8]
    var handles: [Handle]
  }

  mutating func call(
    _ endpoint: Handle, body: [UInt8], moving: [Handle] = []
  ) throws -> Reply {
    var request = transportRequest(body: body)
    var moving = moving
    var response = [UInt8](repeating: 0, count: 256)
    var responseHandles = [Handle](repeating: .invalid, count: 4)
    return try request.withUnsafeMutableBytes { request in
      try moving.withUnsafeBufferPointer { moving in
        try response.withUnsafeMutableBytes { response in
          try responseHandles.withUnsafeMutableBufferPointer { responseHandles in
            let counts = try tessera.channelCall(
              endpoint, request: request, requestHandles: moving,
              response: response, responseHandles: responseHandles,
              deadline: Deadline.never, transactions: ids)
            return Reply(
              bytes: Array(response[..<counts.bytes]),
              handles: Array(responseHandles[..<counts.handles]))
          }
        }
      }
    }
  }
}

/// Echoes its request body and moves every received handle back in the
/// response. The production loop owns validation and header publication;
/// this handler intentionally touches only the method body.
private struct TransportEchoHandler: ServiceLoopHandler {
  var bodies: [[UInt8]] = []
  var handleCounts: [Int] = []

  mutating func handle(
    ordinal: UInt64,
    version: UInt32,
    requestBody: UnsafeRawBufferPointer,
    requestHandles: UnsafeBufferPointer<UInt64>,
    responseBody: UnsafeMutableRawBufferPointer,
    responseHandles: UnsafeMutableBufferPointer<UInt64>
  ) -> ServiceLoopAnswer {
    bodies.append(Array(requestBody))
    handleCounts.append(requestHandles.count)
    guard ordinal == 0x5E71, version == transportVersion,
      requestBody.count <= responseBody.count,
      requestHandles.count <= responseHandles.count
    else { return .error(ServiceWireError(code: 1, subsystem: 0, flags: 0, detail: 0)) }
    for index in requestBody.indices { responseBody[index] = requestBody[index] }
    for index in requestHandles.indices { responseHandles[index] = requestHandles[index] }
    return .reply(bodyBytes: requestBody.count, handles: requestHandles.count)
  }
}

@Suite struct ServiceTransportTests {
  @Test(arguments: 0..<3)
  func serviceLoopRunsOverLibTesserasFusedTransport(index: Int) throws {
    let isa: CallISA = [.aarch64, .x64, .rv64][index]
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let firstGift = kernel.channel(kernel.client, kernel.client)
    let secondGift = kernel.channel(kernel.client, kernel.client)
    let firstGiftKoid = try #require(kernel.koid(of: firstGift.b, in: kernel.client))
    let secondGiftKoid = try #require(kernel.koid(of: secondGift.b, in: kernel.client))

    // Queue both callers before the server exists. Then the first accepted
    // reply deterministically has a second blocked caller to receive in the
    // same kernel entry; a sequential client can never exercise that edge.
    let firstCalling = kernel.thread(transportClientSlot, qos: SchedClass.background) {
      () -> (TransportClient.Reply?, UInt64?, Int) in
      var client = TransportClient(
        tessera: kernel.tessera(kernel.client, slot: transportClientSlot, isa: isa))
      let reply = try? client.call(channel.a, body: [1, 2, 3, 4], moving: [firstGift.b])
      var closeError = 0
      var returnedKoid: UInt64?
      if let returned = reply?.handles.first {
        returnedKoid = kernel.koid(of: returned, in: kernel.client)
        do { try client.tessera.handleClose(returned) } catch { closeError += 1 }
      } else {
        closeError += 1
      }
      return (reply, returnedKoid, closeError)
    }
    let secondClientSlot = 2
    let secondCalling = kernel.thread(secondClientSlot, qos: SchedClass.background) {
      () -> (TransportClient.Reply?, UInt64?, Int) in
      var client = TransportClient(
        tessera: kernel.tessera(kernel.client, slot: secondClientSlot, isa: isa))
      let reply = try? client.call(channel.a, body: [9, 8, 7], moving: [secondGift.b])
      var closeError = 0
      var returnedKoid: UInt64?
      if let returned = reply?.handles.first {
        returnedKoid = kernel.koid(of: returned, in: kernel.client)
        do { try client.tessera.handleClose(returned) } catch { closeError += 1 }
      } else {
        closeError += 1
      }
      return (reply, returnedKoid, closeError)
    }
    eventually { kernel.isBlocked(transportClientSlot) && kernel.isBlocked(secondClientSlot) }

    let serving = kernel.thread(transportServerSlot, qos: SchedClass.interactive) {
      () -> (ServiceLoopReport, TransportEchoHandler)? in
      var transport = LibTesseraServiceChannel(
        tessera: kernel.tessera(kernel.server, slot: transportServerSlot, isa: isa),
        endpoint: channel.b)
      var handler = TransportEchoHandler()
      var message = [UInt8](repeating: 0, count: 256)
      var handles = [UInt64](repeating: 0, count: 4)
      return message.withUnsafeMutableBytes { message in
        handles.withUnsafeMutableBufferPointer { handles in
          let report = ServiceLoop.run(
            channel: &transport, handler: &handler,
            message: message, handles: handles)
          return (report, handler)
        }
      }
    }

    let firstCalled = try #require(firstCalling.result())
    let secondCalled = try #require(secondCalling.result())
    let first = try #require(firstCalled.0)
    let second = try #require(secondCalled.0)

    // Both client calls have returned. No caller is using their shared
    // endpoint name now, so a short kernel thread closes it and the server's
    // fallback receive ends with peer death rather than leaking the loop.
    let closingSlot = 3
    let closing = kernel.thread(closingSlot, qos: SchedClass.background) { () -> TesseraError? in
      var client = TransportClient(
        tessera: kernel.tessera(kernel.client, slot: closingSlot, isa: isa))
      do { try client.tessera.handleClose(channel.a); return nil }
      catch { return error as? TesseraError }
    }
    #expect(try #require(closing.result()) == nil)
    let served = try #require(serving.result())

    // The production loop served both requests through the real kernel
    // service transport. The first fused reply met the second blocked
    // caller; the second accepted its reply before peer close ended the
    // following wait, producing exactly one fallback receive.
    #expect(served.0.received == 2)
    #expect(served.0.replies == 2)
    #expect(served.0.fusedReplies == 1)
    #expect(served.0.fallbackReceives == 1)
    #expect(served.0.malformed == 0 && served.0.transportFailures == 0)
    #expect(served.1.bodies.count == 2)
    #expect(served.1.bodies.contains([1, 2, 3, 4]))
    #expect(served.1.bodies.contains([9, 8, 7]))
    #expect(served.1.handleCounts == [1, 1])

    // The response header belongs to the stamped transactions, while the
    // body and moved capability round-trip without a second representation.
    for reply in [first, second] {
      let header = try #require(reply.bytes.withUnsafeBytes { MessageHeader(wire: $0) })
      #expect(header.flags.contains(.response) && !header.flags.contains(.event))
      #expect(header.ordinal == 0x5E71 && header.version == transportVersion)
    }
    #expect(Array(first.bytes.dropFirst(MessageHeader.byteCount).prefix(4)) == [1, 2, 3, 4])
    #expect(Array(second.bytes.dropFirst(MessageHeader.byteCount).prefix(3)) == [9, 8, 7])
    #expect(first.handles.count == 1 && second.handles.count == 1)
    #expect(firstCalled.1 == firstGiftKoid && secondCalled.1 == secondGiftKoid)
    #expect(firstCalled.2 == 0 && secondCalled.2 == 0)
  }

  private struct TransportEventEncoder: ServiceEventBodyEncoder {
    var payload: [UInt8]
    var handle: UInt64

    mutating func encodeEventBody(
      into body: UnsafeMutableRawBufferPointer,
      handles: UnsafeMutableBufferPointer<UInt64>
    ) -> (bytes: Int, handles: Int)? {
      guard payload.count <= body.count, handles.count >= 1 else { return nil }
      for index in payload.indices { body[index] = payload[index] }
      handles[0] = handle
      return (payload.count, 1)
    }
  }

  @Test(arguments: 0..<3)
  func eventWriterPublishesThroughLibTesserasChannelTransport(index: Int) throws {
    let isa: CallISA = [.aarch64, .x64, .rv64][index]
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let gift = kernel.channel(kernel.client, kernel.server)
    let giftKoid = try #require(kernel.koid(of: gift.b, in: kernel.server))

    let publishing = kernel.thread(transportServerSlot, qos: SchedClass.interactive) {
      () -> ServiceEventWrite in
      var transport = LibTesseraEventChannel(
        tessera: kernel.tessera(kernel.server, slot: transportServerSlot, isa: isa),
        endpoint: channel.b)
      var encoder = TransportEventEncoder(payload: [5, 4, 3], handle: gift.b.raw)
      var message = [UInt8](repeating: 0, count: 128)
      var handles = [UInt64](repeating: 0, count: 2)
      return message.withUnsafeMutableBytes { message in
        handles.withUnsafeMutableBufferPointer { handles in
          ServiceEventWriter.write(
            channel: &transport, ordinal: 0xE0E7, version: transportVersion,
            encoder: &encoder, message: message, handles: handles)
        }
      }
    }

    // The receiving endpoint blocks until the publication above is written;
    // no ordering beyond the two kernel threads is needed.
    let receiving = kernel.thread(transportClientSlot, qos: SchedClass.background) {
      () -> (UInt64?, UInt32?, [UInt8]?, Int, UInt64?, TesseraError?) in
      var client = TransportClient(
        tessera: kernel.tessera(kernel.client, slot: transportClientSlot, isa: isa))
      var bytes = [UInt8](repeating: 0, count: 128)
      var names = [Handle](repeating: .invalid, count: 2)
      return bytes.withUnsafeMutableBytes { bytes in
        names.withUnsafeMutableBufferPointer { names in
          do {
            let counts = try client.tessera.channelRead(
              channel.a, bytes: bytes, handles: names)
            let event = ServiceEventMessage(
              parsing: UnsafeRawBufferPointer(rebasing: bytes[..<counts.bytes]))
            let received = counts.handles > 0 ? names[0] : .invalid
            let koid = received.isValid ? kernel.koid(of: received, in: kernel.client) : nil
            var closeError: TesseraError?
            if received.isValid {
              do { try client.tessera.handleClose(received) } catch { closeError = error as? TesseraError }
            }
            return (
              event?.ordinal, event?.version, event.map { Array($0.body) },
              counts.handles, koid, closeError)
          } catch {
            return (nil, nil, nil, 0, nil, error as? TesseraError)
          }
        }
      }
    }

    #expect(try #require(publishing.result()) == .written)
    let received = try #require(receiving.result())
    #expect(received.0 == 0xE0E7 && received.1 == transportVersion)
    #expect(Array(try #require(received.2).prefix(3)) == [5, 4, 3])
    #expect(received.3 == 1)
    #expect(received.4 == giftKoid)
    #expect(received.5 == nil)
  }
}
