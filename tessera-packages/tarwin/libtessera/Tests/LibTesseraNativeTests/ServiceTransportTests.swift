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

  private struct TransportEventDispatcher: ServiceEventDispatcher {
    var ordinal: UInt64?
    var version: UInt32?
    var body: [UInt8]?
    var handles: [UInt64]?
    var accepts = true

    mutating func dispatchEvent(
      _ event: ServiceEventMessage,
      handles eventHandles: UnsafeBufferPointer<UInt64>
    ) -> Bool {
      guard accepts else { return false }
      ordinal = event.ordinal
      version = event.version
      body = Array(event.body)
      handles = Array(eventHandles)
      return true
    }
  }

  private struct TransportClientEncoder: ServiceClientRequestEncoder {
    var payload: [UInt8]
    var handle: UInt64?

    mutating func encodeRequestBody(
      into body: UnsafeMutableRawBufferPointer,
      handles: UnsafeMutableBufferPointer<UInt64>
    ) -> (bytes: Int, handles: Int)? {
      guard payload.count <= body.count else { return nil }
      for index in payload.indices { body[index] = payload[index] }
      guard let handle else { return (payload.count, 0) }
      guard !handles.isEmpty else { return nil }
      handles[0] = handle
      return (payload.count, 1)
    }
  }

  /// The production fixed-storage client runtime over LibTessera's blocking
  /// channel transport, including a moved handle in each direction.
  @Test(arguments: 0..<3)
  func serviceClientRunsOverLibTesserasBlockingTransport(index: Int) throws {
    let isa: CallISA = [.aarch64, .x64, .rv64][index]
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let gift = kernel.channel(kernel.client, kernel.client)
    let giftKoid = try #require(kernel.koid(of: gift.b, in: kernel.client))

    let serving = kernel.thread(transportServerSlot, qos: SchedClass.interactive) {
      () -> ServiceLoopReport in
      var transport = LibTesseraServiceChannel(
        tessera: kernel.tessera(kernel.server, slot: transportServerSlot, isa: isa),
        endpoint: channel.b)
      var handler = TransportEchoHandler()
      var message = [UInt8](repeating: 0, count: 256)
      var handles = [UInt64](repeating: 0, count: 4)
      return message.withUnsafeMutableBytes { message in
        handles.withUnsafeMutableBufferPointer { handles in
          ServiceLoop.run(
            channel: &transport, handler: &handler,
            message: message, handles: handles)
        }
      }
    }

    let calling = kernel.thread(transportClientSlot, qos: SchedClass.background) {
      () -> (ServiceClientOutcome, [UInt8], UInt64?, Int) in
      var transport = LibTesseraClientChannel(
        tessera: kernel.tessera(kernel.client, slot: transportClientSlot, isa: isa),
        endpoint: channel.a)
      var encoder = TransportClientEncoder(payload: [11, 22, 33, 44, 55], handle: gift.b.raw)
      var request = [UInt8](repeating: 0, count: 128)
      var requestHandles = [UInt64](repeating: 0, count: 2)
      var response = [UInt8](repeating: 0, count: 128)
      var responseHandles = [UInt64](repeating: 0, count: 2)
      return request.withUnsafeMutableBytes { request in
        requestHandles.withUnsafeMutableBufferPointer { requestHandles in
          response.withUnsafeMutableBytes { response in
            responseHandles.withUnsafeMutableBufferPointer { responseHandles in
              let outcome = ServiceClient.call(
                channel: &transport, ordinal: 0x5E71, version: transportVersion,
                encoder: &encoder, request: request, requestHandles: requestHandles,
                response: response, responseHandles: responseHandles)
              var returnedKoid: UInt64?
              var closeErrors = 0
              if case .reply(_, _, _, let handleCount) = outcome, handleCount == 1 {
                let returned = Handle(raw: responseHandles[0])
                returnedKoid = kernel.koid(of: returned, in: kernel.client)
                do { try transport.tessera.handleClose(returned) } catch { closeErrors += 1 }
              } else {
                closeErrors += 1
              }
              do { try transport.tessera.handleClose(channel.a) } catch { closeErrors += 1 }
              return (outcome, Array(response), returnedKoid, closeErrors)
            }
          }
        }
      }
    }

    let called = try #require(calling.result())
    let report = try #require(serving.result())
    #expect(report.received == 1 && report.replies == 1)
    #expect(report.malformed == 0 && report.transportFailures == 0)
    guard case .reply(let version, let flags, let bodyBytes, let handleCount) = called.0 else {
      Issue.record("expected a service reply, got \(called.0)")
      return
    }
    #expect(version == transportVersion && flags == 0)
    // The five payload bytes are canonically padded to one eight-byte body
    // block; the echo server returns that whole wire body.
    #expect(bodyBytes == 8 && handleCount == 1)
    #expect(Array(called.1[24..<29]) == [11, 22, 33, 44, 55])
    #expect(called.1[29] == 0 && called.1[30] == 0 && called.1[31] == 0)
    #expect(called.2 == giftKoid)
    #expect(called.3 == 0)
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

  /// A response whose identity does not match the request still moves its
  /// handles into the client. The production client runtime must therefore
  /// close them through the LibTessera transport, and the transport zeroes
  /// the consumed words after closing rather than leaving a second owner.
  @Test(arguments: 0..<3)
  func serviceClientClosesHandlesOfAnIdentityMismatchedResponse(index: Int) throws {
    let isa: CallISA = [.aarch64, .x64, .rv64][index]
    let kernel = ServiceKernel()
    let channel = kernel.channel()
    let gift = kernel.channel(kernel.server, kernel.server)

    let serving = kernel.thread(transportServerSlot, qos: SchedClass.interactive) {
      () -> Int in
      var tessera = kernel.tessera(kernel.server, slot: transportServerSlot, isa: isa)
      var request = [UInt8](repeating: 0, count: 256)
      var requestHandles = [Handle](repeating: .invalid, count: 2)
      var response = [UInt8](repeating: 0, count: 64)
      var moving = [gift.b]
      var failures = 0
      request.withUnsafeMutableBytes { requestBytes in
        requestHandles.withUnsafeMutableBufferPointer { handles in
          response.withUnsafeMutableBytes { responseBytes in
            moving.withUnsafeBufferPointer { movingHandles in
              do {
                let received = try tessera.serviceReceive(
                  channel.b, request: requestBytes, handles: handles)
                MessageHeader(
                  transactionId: received.transaction, ordinal: 0x5E72,
                  flags: .response, version: transportVersion
                ).encode(into: responseBytes)
                try tessera.serviceReply(
                  channel.b, transaction: received.transaction,
                  response: UnsafeRawBufferPointer(rebasing: responseBytes[..<24]),
                  handles: movingHandles)
              } catch {
                failures += 1
              }
            }
          }
        }
      }
      return failures
    }

    let calling = kernel.thread(transportClientSlot, qos: SchedClass.background) {
      () -> (ServiceClientOutcome, [UInt64]) in
      var transport = LibTesseraClientChannel(
        tessera: kernel.tessera(kernel.client, slot: transportClientSlot, isa: isa),
        endpoint: channel.a)
      var encoder = TransportClientEncoder(payload: [], handle: nil)
      var request = [UInt8](repeating: 0, count: 128)
      var requestHandles = [UInt64](repeating: 0, count: 1)
      var response = [UInt8](repeating: 0, count: 128)
      var responseHandles = [UInt64](repeating: 0xFFFF, count: 1)
      return request.withUnsafeMutableBytes { request in
        requestHandles.withUnsafeMutableBufferPointer { requestHandles in
          response.withUnsafeMutableBytes { response in
            responseHandles.withUnsafeMutableBufferPointer { responseHandles in
              let outcome = ServiceClient.call(
                channel: &transport, ordinal: 0x5E71, version: transportVersion,
                encoder: &encoder, request: request, requestHandles: requestHandles,
                response: response, responseHandles: responseHandles)
              return (outcome, Array(responseHandles))
            }
          }
        }
      }
    }

    #expect(try #require(serving.result()) == 0)
    let called = try #require(calling.result())
    #expect(called.0 == .failed(.responseIdentityMismatch))
    #expect(called.1 == [0])
  }

  /// The production fixed-storage event reader consumes the production event
  /// writer's publication through the two LibTessera transport adapters.
  @Test(arguments: 0..<3)
  func eventReaderReceivesLibTesserasPublishedEvent(index: Int) throws {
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
      var encoder = TransportEventEncoder(payload: [6, 7, 8, 9, 10], handle: gift.b.raw)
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
    #expect(try #require(publishing.result()) == .written)

    let receiving = kernel.thread(transportClientSlot, qos: SchedClass.background) {
      () -> (ServiceEventReception, TransportEventDispatcher, UInt64?, Int) in
      var transport = LibTesseraEventReadChannel(
        tessera: kernel.tessera(kernel.client, slot: transportClientSlot, isa: isa),
        endpoint: channel.a)
      var dispatcher = TransportEventDispatcher()
      var message = [UInt8](repeating: 0, count: 128)
      var handles = [UInt64](repeating: 0, count: 2)
      return message.withUnsafeMutableBytes { message in
        handles.withUnsafeMutableBufferPointer { handles in
          let reception = ServiceEventReader.receive(
            channel: &transport, dispatcher: &dispatcher,
            message: message, handles: handles)
          var returnedKoid: UInt64?
          var closeErrors = 0
          if let raw = dispatcher.handles?.first {
            let received = Handle(raw: raw)
            returnedKoid = kernel.koid(of: received, in: kernel.client)
            do { try transport.tessera.handleClose(received) } catch { closeErrors += 1 }
          } else {
            closeErrors += 1
          }
          return (reception, dispatcher, returnedKoid, closeErrors)
        }
      }
    }

    let received = try #require(receiving.result())
    guard case .dispatched(
      let ordinal, let version, let flags, let bodyBytes, let handleCount) = received.0
    else {
      Issue.record("expected the event to dispatch, got \(received.0)")
      return
    }
    #expect(ordinal == 0xE0E7 && version == transportVersion && flags == 0)
    #expect(bodyBytes == 8 && handleCount == 1)
    #expect(Array(try #require(received.1.body).prefix(5)) == [6, 7, 8, 9, 10])
    #expect(received.1.body?.count == 8)
    #expect(received.2 == giftKoid)
    #expect(received.3 == 0)
  }
}
