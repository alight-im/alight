import TarwinIPC
import TarwinIPCServices
import XCTest

private func putAsyncUInt64(_ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
  for index in 0..<8 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

private func putAsyncUInt32(_ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
  for index in 0..<4 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
  }
}

private final class ScriptedAsyncChannel: ServiceAsyncClientChannel {
  var submitOutcome: ServiceAsyncClientSubmitOutcome = .submitted
  var mintsTransaction = true
  private var nextTransaction: UInt64 = 1
  private(set) var calls = 0
  private(set) var requests: [[UInt8]] = []
  private(set) var requestHandles: [[UInt64]] = []
  private(set) var closedHandles: [UInt64] = []
  private(set) var keys: [UInt64] = []
  private(set) var deadlines: [UInt64] = []
  private(set) var cancelKeys: [UInt64] = []
  var cancelOutcome: ServiceAsyncClientCancelOutcome = .operations(1)
  var cancelOutcomes: [UInt64: ServiceAsyncClientCancelOutcome] = [:]

  func submitCall(
    request: UnsafeMutableRawBufferPointer,
    requestHandles inputHandles: UnsafeBufferPointer<UInt64>,
    response: UnsafeMutableRawBufferPointer,
    responseHandles outputHandles: UnsafeMutableBufferPointer<UInt64>,
    deadline: UInt64,
    key: UInt64
  ) -> ServiceAsyncClientSubmitOutcome {
    if mintsTransaction {
      putAsyncUInt64(nextTransaction, into: request, at: 0)
      nextTransaction &+= 1
      if nextTransaction == 0 { nextTransaction = 1 }
    }
    calls += 1
    keys.append(key)
    deadlines.append(deadline)
    requests.append(Array(request))
    requestHandles.append(Array(inputHandles))
    return submitOutcome
  }

  func cancelCall(key: UInt64) -> ServiceAsyncClientCancelOutcome {
    cancelKeys.append(key)
    return cancelOutcomes[key] ?? cancelOutcome
  }

  func closeUndispatchedResponseHandles(
    _ handles: UnsafeMutableBufferPointer<UInt64>, count: Int
  ) {
    for index in 0..<count { closedHandles.append(handles[index]) }
  }
}

private struct AsyncOneByteRequest: ServiceClientRequestEncoder {
  var handle: UInt64? = nil
  var overrideCounts: (bytes: Int, handles: Int)? = nil

  mutating func encodeRequestBody(
    into body: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> (bytes: Int, handles: Int)? {
    if let overrideCounts { return overrideCounts }
    body[0] = 0x5A
    if let handle {
      handles[0] = handle
      return (1, 1)
    }
    return (1, 0)
  }
}

private struct AsyncNilRequest: ServiceClientRequestEncoder {
  mutating func encodeRequestBody(
    into body: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>
  ) -> (bytes: Int, handles: Int)? { nil }
}

private func writeAsyncResponse(
  into response: UnsafeMutableRawBufferPointer,
  transaction: UInt64,
  ordinal: UInt64,
  flags: UInt32 = ServiceWireFormat.responseFlag,
  version: UInt32 = 202610,
  bodyBytes: Int = 1,
  error: ServiceWireError? = nil
) -> Int {
  for index in 0..<response.count { response[index] = 0 }
  putAsyncUInt64(transaction, into: response, at: 0)
  putAsyncUInt64(ordinal, into: response, at: 8)
  putAsyncUInt32(flags, into: response, at: 16)
  putAsyncUInt32(version, into: response, at: 20)
  let logicalBody: Int
  if let error {
    let packed = UInt64(error.code) | UInt64(error.subsystem) << 32 | UInt64(error.flags) << 48
    putAsyncUInt64(packed, into: response, at: ServiceWireFormat.headerBytes)
    putAsyncUInt64(error.detail, into: response, at: ServiceWireFormat.headerBytes + 8)
    logicalBody = 16
  } else {
    if bodyBytes != 0 { response[ServiceWireFormat.headerBytes] = 0xA5 }
    logicalBody = bodyBytes
  }
  let padding = ServiceWireFormat.padding(before: logicalBody, alignment: 8)!
  return ServiceWireFormat.headerBytes + logicalBody + padding
}

private func asyncPacket(error: ServiceWireError? = nil, bytes: Int = 0, handles: Int = 0) -> PortPacket {
  var packet = PortPacket()
  packet.kind = ServiceAsyncClient.completionKind
  if let error {
    packet.error = error.code
    packet.subsystem = error.subsystem
    packet.errorFlags = error.flags
    packet.detail = error.detail
  } else {
    packet.result0 = UInt64(bytes)
    packet.result1 = UInt64(handles)
  }
  return packet
}

private final class AsyncBufferSet {
  let request = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
  let requestHandles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
  let response = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
  let responseHandles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)

  init() {
    request.initializeMemory(as: UInt8.self, repeating: 0)
    response.initializeMemory(as: UInt8.self, repeating: 0)
    requestHandles.initialize(repeating: 0)
    responseHandles.initialize(repeating: 0)
  }

  deinit {
    request.deallocate()
    requestHandles.deallocate()
    response.deallocate()
    responseHandles.deallocate()
  }
}

final class ServiceAsyncClientTests: XCTestCase {
  private func withBuffers<R>(
    _ body: (
      UnsafeMutableRawBufferPointer,
      UnsafeMutableBufferPointer<UInt64>,
      UnsafeMutableRawBufferPointer,
      UnsafeMutableBufferPointer<UInt64>
    ) -> R
  ) -> R {
    let request = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    request.initializeMemory(as: UInt8.self, repeating: 0xEE)
    let response = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    response.initializeMemory(as: UInt8.self, repeating: 0xEE)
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
    return body(request, requestHandles, response, responseHandles)
  }

  private func ordinal() -> UInt64 {
    Array("tessera.resolver".utf8).withUnsafeBytes { service in
      Array("resolve".utf8).withUnsafeBytes { method in
        serviceWireOrdinal(service: service, method: method)
      }
    }
  }

  func testSubmissionWritesCanonicalRequestAndCompletionValidatesReply() {
    withBuffers { request, requestHandles, response, responseHandles in
      var channel = ScriptedAsyncChannel()
      var encoder = AsyncOneByteRequest(handle: 77)
      let serviceOrdinal = ordinal()
      let submitted = ServiceAsyncClient.submit(
        channel: &channel, ordinal: serviceOrdinal, version: 202610,
        protocolFlags: 0x8000_0000, encoder: &encoder, request: request,
        requestHandles: requestHandles, response: response, responseHandles: responseHandles,
        deadline: .max, key: 17)
      guard case .submitted(let transaction) = submitted else {
        return XCTFail("submission failed: \(submitted)")
      }
      XCTAssertEqual(transaction, 1)
      XCTAssertEqual(channel.calls, 1)
      XCTAssertEqual(channel.requestHandles, [[77]])
      let wire = channel.requests.first ?? []
      XCTAssertEqual(wire.count, 32)
      XCTAssertEqual(Array(wire[16..<20]), [0, 0, 0, 0x80])
      XCTAssertEqual(Array(wire[20..<24]), [0x72, 0x17, 0x03, 0])
      XCTAssertEqual(wire[24], 0x5A)
      XCTAssertEqual(Array(wire[25..<32]), Array(repeating: 0, count: 7))

      let responseBytes = writeAsyncResponse(
        into: response, transaction: transaction, ordinal: serviceOrdinal,
        flags: ServiceWireFormat.responseFlag | 0x4000_0000)
      let outcome = ServiceAsyncClient.complete(
        channel: &channel,
        completion: asyncPacket(bytes: responseBytes),
        transaction: transaction, ordinal: serviceOrdinal,
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      XCTAssertEqual(outcome, .reply(version: 202610, flags: 0x4000_0000, bodyBytes: 8, handles: 0))
      XCTAssertEqual(channel.closedHandles, [])
    }
  }

  func testSubmissionRefusalsAndMissingTransactionMintingAreDistinct() {
    withBuffers { request, requestHandles, response, responseHandles in
      var encoder = AsyncOneByteRequest()
      var channel = ScriptedAsyncChannel()
      let refusal = ServiceWireError(code: 24, subsystem: 1, flags: 4, detail: 0)
      channel.submitOutcome = .failure(refusal)
      let refused = ServiceAsyncClient.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles, deadline: .max, key: 17)
      XCTAssertEqual(refused, .failed(.transport(refusal)))

      channel.submitOutcome = .failure(ServiceWireError(code: 24, subsystem: 1, flags: 0, detail: 0))
      let malformed = ServiceAsyncClient.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles, deadline: .max, key: 17)
      XCTAssertEqual(malformed, .failed(.malformedTransport))

      channel.submitOutcome = .submitted
      channel.mintsTransaction = false
      let zeroTransaction = ServiceAsyncClient.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles, deadline: .max, key: 17)
      XCTAssertEqual(zeroTransaction, .failed(.malformedTransport))
    }
  }

  func testMalformedRequestNeverEntersAsynchronousTransport() {
    withBuffers { request, requestHandles, response, responseHandles in
      var channel = ScriptedAsyncChannel()
      var nilEncoder = AsyncNilRequest()
      let nilOutcome = ServiceAsyncClient.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &nilEncoder,
        request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles, deadline: .max, key: 17)
      XCTAssertEqual(nilOutcome, .failed(.malformedRequest))

      var badCounts = AsyncOneByteRequest(overrideCounts: (65_536, 0))
      let countsOutcome = ServiceAsyncClient.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &badCounts,
        request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles, deadline: .max, key: 17)
      XCTAssertEqual(countsOutcome, .failed(.malformedRequest))

      var encoder = AsyncOneByteRequest()
      let lowFlags = ServiceAsyncClient.submit(
        channel: &channel, ordinal: ordinal(), version: 1,
        protocolFlags: ServiceWireFormat.eventFlag, encoder: &encoder,
        request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles, deadline: .max, key: 17)
      XCTAssertEqual(lowFlags, .failed(.malformedRequest))
      XCTAssertEqual(channel.calls, 0)
    }
  }

  func testKernelAndServiceCompletionErrorsKeepTheirLayers() {
    withBuffers { _, _, response, responseHandles in
      var channel = ScriptedAsyncChannel()
      let transport = ServiceWireError(code: 25, subsystem: 1, flags: 0, detail: 0)
      let kernelOutcome = ServiceAsyncClient.complete(
        channel: &channel, completion: asyncPacket(error: transport),
        transaction: 1, ordinal: ordinal(),
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      XCTAssertEqual(kernelOutcome, .failed(.transport(transport)))

      let service = ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0)
      let serviceOutcome = ServiceAsyncClient.complete(
        channel: &channel, completion: asyncPacket(error: service),
        transaction: 1, ordinal: ordinal(),
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      XCTAssertEqual(serviceOutcome, .serviceError(service))

      var capacity = asyncPacket(error: ServiceWireError(code: 7, subsystem: 1, flags: 0, detail: 48))
      capacity.result1 = 2
      let capacityOutcome = ServiceAsyncClient.complete(
        channel: &channel, completion: capacity,
        transaction: 1, ordinal: ordinal(),
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      XCTAssertEqual(
        capacityOutcome,
        .failed(
          .transport(
            ServiceWireError(code: 7, subsystem: 1, flags: 0, detail: 48), neededHandles: 2)))

      let transfer = ServiceWireError(code: 90, subsystem: 1, flags: 2, detail: 77)
      let transferOutcome = ServiceAsyncClient.complete(
        channel: &channel, completion: asyncPacket(error: transfer),
        transaction: 1, ordinal: ordinal(),
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      XCTAssertEqual(transferOutcome, .failed(.transport(transfer)))

      var missingFlags = asyncPacket(error: transfer)
      missingFlags.errorFlags = 0
      let inexactTransfer = ServiceAsyncClient.complete(
        channel: &channel, completion: missingFlags,
        transaction: 1, ordinal: ordinal(),
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      XCTAssertEqual(inexactTransfer, .failed(.malformedTransport))

      var objectsInError = asyncPacket(error: service)
      objectsInError.result0 = 1
      let malformed = ServiceAsyncClient.complete(
        channel: &channel, completion: objectsInError,
        transaction: 1, ordinal: ordinal(),
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      XCTAssertEqual(malformed, .failed(.malformedTransport))
    }
  }

  func testExactWireErrorInSuccessfulCompletionIsServiceError() {
    withBuffers { _, _, response, responseHandles in
      var channel = ScriptedAsyncChannel()
      let serviceOrdinal = ordinal()
      let error = ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0)
      let bytes = writeAsyncResponse(
        into: response, transaction: 7, ordinal: serviceOrdinal,
        flags: ServiceWireFormat.responseFlag | ServiceWireFormat.errorFlag,
        error: error)
      let outcome = ServiceAsyncClient.complete(
        channel: &channel, completion: asyncPacket(bytes: bytes),
        transaction: 7, ordinal: serviceOrdinal,
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      XCTAssertEqual(outcome, .serviceError(error))

      let inexact = ServiceWireError(code: 24, subsystem: 2, flags: 0, detail: 0)
      _ = writeAsyncResponse(
        into: response, transaction: 7, ordinal: serviceOrdinal,
        flags: ServiceWireFormat.responseFlag | ServiceWireFormat.errorFlag,
        error: inexact)
      let malformed = ServiceAsyncClient.complete(
        channel: &channel, completion: asyncPacket(bytes: bytes),
        transaction: 7, ordinal: serviceOrdinal,
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      XCTAssertEqual(malformed, .failed(.malformedResponse))
    }
  }

  func testMismatchedOrContaminatedReplyClosesMovedHandles() {
    withBuffers { _, _, response, responseHandles in
      for mutation in 0..<4 {
        var channel = ScriptedAsyncChannel()
        responseHandles[0] = 900
        let flags: UInt32
        var transaction: UInt64 = 7
        var responseOrdinal = ordinal()
        switch mutation {
        case 0: transaction = 8; flags = ServiceWireFormat.responseFlag
        case 1: responseOrdinal &+= 1; flags = ServiceWireFormat.responseFlag
        case 2: flags = 0
        default: flags = ServiceWireFormat.eventFlag
        }
        let bytes = writeAsyncResponse(
          into: response, transaction: transaction, ordinal: responseOrdinal, flags: flags)
        let outcome = ServiceAsyncClient.complete(
          channel: &channel, completion: asyncPacket(bytes: bytes, handles: 1),
          transaction: 7, ordinal: ordinal(),
          response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
        if mutation <= 1 {
          XCTAssertEqual(outcome, .failed(.responseIdentityMismatch))
        } else {
          XCTAssertEqual(outcome, .failed(.malformedResponse))
        }
        XCTAssertEqual(channel.closedHandles, [900])
        responseHandles[0] = 0
      }
    }
  }

  func testContradictoryCompletionMetadataIsMalformedTransport() {
    withBuffers { _, _, response, responseHandles in
      var channel = ScriptedAsyncChannel()
      for mutation in 0..<7 {
        var packet = asyncPacket(bytes: 32)
        switch mutation {
        case 0: packet.kind = 3
        case 1: packet.flags = ServiceAsyncClient.multishotFlag
        case 2: packet.detail = 1
        case 3: packet.subsystem = 1
        case 4: packet.errorFlags = 1
        case 5: packet.flags = 0x8000_0000
        default: packet.aux = 1
        }
        let outcome = ServiceAsyncClient.complete(
          channel: &channel, completion: packet,
          transaction: 1, ordinal: ordinal(),
          response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
        XCTAssertEqual(outcome, .failed(.malformedTransport))
      }
    }
  }

  func testImpossibleOrTruncatedSuccessCountsAreContained() {
    withBuffers { _, _, response, responseHandles in
      var channel = ScriptedAsyncChannel()
      responseHandles[0] = 42
      var impossible = PortPacket()
      impossible.kind = ServiceAsyncClient.completionKind
      impossible.result0 = UInt64.max
      impossible.result1 = 9
      let outcome = ServiceAsyncClient.complete(
        channel: &channel, completion: impossible,
        transaction: 1, ordinal: ordinal(),
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
      XCTAssertEqual(outcome, .failed(.malformedTransport))
      XCTAssertEqual(channel.closedHandles, [42])

      for bytes in [0, 23, 25] {
        let truncated = ServiceAsyncClient.complete(
          channel: &channel, completion: asyncPacket(bytes: bytes),
          transaction: 1, ordinal: ordinal(),
          response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
        XCTAssertEqual(truncated, .failed(.malformedResponse))
      }
    }
  }

  private func withTable<R>(
    capacity: Int,
    _ body: (inout ServiceAsyncClientCallTable) -> R
  ) -> R {
    let storage = UnsafeMutableBufferPointer<ServiceAsyncClientCallSlot>.allocate(capacity: capacity)
    storage.initialize(repeating: ServiceAsyncClientCallSlot())
    defer { storage.deallocate() }
    guard var table = ServiceAsyncClientCallTable(slots: storage) else {
      XCTFail("table refused its pinned slots")
      fatalError()
    }
    return body(&table)
  }

  func testTableRoutesLiveCompletionsByKeyAndReusesSlotsExactly() {
    withTable(capacity: 2) { table in
      var channel = ScriptedAsyncChannel()
      let first = AsyncBufferSet()
      let second = AsyncBufferSet()
      let third = AsyncBufferSet()
      var encoder = AsyncOneByteRequest()

      let one = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: first.request, requestHandles: first.requestHandles,
        response: first.response, responseHandles: first.responseHandles,
        deadline: 100)
      let two = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: second.request, requestHandles: second.requestHandles,
        response: second.response, responseHandles: second.responseHandles,
        deadline: 200)
      guard case .submitted(let firstKey, let firstTransaction) = one,
        case .submitted(let secondKey, _) = two
      else { return XCTFail("submissions failed: \(one), \(two)") }
      XCTAssertNotEqual(firstKey, secondKey)
      XCTAssertEqual(channel.keys, [firstKey, secondKey])
      XCTAssertEqual(channel.deadlines, [100, 200])
      XCTAssertEqual(table.count, 2)

      var fullEncoder = AsyncOneByteRequest()
      let full = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &fullEncoder,
        request: third.request, requestHandles: third.requestHandles,
        response: third.response, responseHandles: third.responseHandles,
        deadline: 300)
      XCTAssertEqual(full, .noSpace)
      XCTAssertEqual(channel.calls, 2)

      let responseBytes = writeAsyncResponse(
        into: first.response, transaction: firstTransaction, ordinal: ordinal())
      var packet = asyncPacket(bytes: responseBytes)
      packet.key = firstKey
      let completed = table.complete(channel: &channel, completion: packet)
      XCTAssertEqual(
        completed,
        .completed(
          key: firstKey,
          outcome: .reply(version: 202610, flags: 0, bodyBytes: 8, handles: 0),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: false)))
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(table.complete(channel: &channel, completion: packet), .unknownKey)

      let error = ServiceWireError(code: 20, subsystem: 2, flags: 0, detail: 0)
      var errorPacket = asyncPacket(error: error)
      errorPacket.key = secondKey
      XCTAssertEqual(
        table.complete(channel: &channel, completion: errorPacket),
        .completed(
          key: secondKey, outcome: .serviceError(error),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: false)))
      XCTAssertEqual(table.count, 0)

      var reuseEncoder = AsyncOneByteRequest()
      let reused = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &reuseEncoder,
        request: first.request, requestHandles: first.requestHandles,
        response: first.response, responseHandles: first.responseHandles,
        deadline: 400)
      guard case .submitted(let reusedKey, _) = reused else {
        return XCTFail("reuse failed: \(reused)")
      }
      XCTAssertNotEqual(reusedKey, firstKey)
      XCTAssertEqual(table.complete(channel: &channel, completion: packet), .unknownKey)
    }
  }

  func testTableCompletionUsesPinnedResponseStorageForContainment() {
    withTable(capacity: 1) { table in
      var channel = ScriptedAsyncChannel()
      let buffers = AsyncBufferSet()
      var encoder = AsyncOneByteRequest()
      let submitted = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: buffers.request, requestHandles: buffers.requestHandles,
        response: buffers.response, responseHandles: buffers.responseHandles,
        deadline: .max)
      guard case .submitted(let key, _) = submitted else {
        return XCTFail("submission failed: \(submitted)")
      }
      buffers.responseHandles[0] = 913
      _ = writeAsyncResponse(
        into: buffers.response, transaction: 88, ordinal: ordinal())
      var packet = asyncPacket(bytes: 32, handles: 1)
      packet.key = key
      let completed = table.complete(channel: &channel, completion: packet)
      XCTAssertEqual(
        completed,
        .completed(
          key: key, outcome: .failed(.responseIdentityMismatch),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: false)))
      XCTAssertEqual(channel.closedHandles, [913])
      XCTAssertEqual(table.count, 0)
    }
  }

  func testMalformedTableRequestDoesNotConsumeASlotOrEnterTheChannel() {
    withTable(capacity: 1) { table in
      var channel = ScriptedAsyncChannel()
      let buffers = AsyncBufferSet()
      var encoder = AsyncNilRequest()
      let outcome = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: buffers.request, requestHandles: buffers.requestHandles,
        response: buffers.response, responseHandles: buffers.responseHandles,
        deadline: .max)
      XCTAssertEqual(outcome, .failed(.malformedRequest))
      XCTAssertEqual(table.count, 0)
      XCTAssertEqual(channel.calls, 0)
    }
  }

  func testDirectCancellationValidatesTransportAndKeepsCompletionOwnership() {
    var channel = ScriptedAsyncChannel()
    XCTAssertEqual(ServiceAsyncClient.cancel(channel: &channel, key: 77), .operations(1))
    XCTAssertEqual(channel.cancelKeys, [77])

    let exactFailure = ServiceWireError(code: 3, subsystem: 1, flags: 0, detail: 0)
    channel.cancelOutcome = .failure(exactFailure)
    XCTAssertEqual(
      ServiceAsyncClient.cancel(channel: &channel, key: 78),
      .failed(.transport(exactFailure)))

    channel.cancelOutcome = .failure(ServiceWireError(code: 24, subsystem: 2, flags: 0, detail: 0))
    XCTAssertEqual(
      ServiceAsyncClient.cancel(channel: &channel, key: 79), .failed(.malformedTransport))
  }

  func testTableCancellationLeavesSlotLiveUntilTerminalCompletion() {
    withTable(capacity: 1) { table in
      var channel = ScriptedAsyncChannel()
      let buffers = AsyncBufferSet()
      var encoder = AsyncOneByteRequest()
      let submitted = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: buffers.request, requestHandles: buffers.requestHandles,
        response: buffers.response, responseHandles: buffers.responseHandles,
        deadline: .max)
      guard case .submitted(let key, _) = submitted else {
        return XCTFail("submission failed: \(submitted)")
      }

      XCTAssertEqual(table.cancel(channel: &channel, key: key + 1), .unknownKey)
      XCTAssertEqual(channel.cancelKeys, [])
      XCTAssertEqual(
        table.cancel(channel: &channel, key: key),
        .requested(key: key, outcome: .operations(1)))
      XCTAssertEqual(channel.cancelKeys, [key])
      XCTAssertEqual(table.count, 1)

      let cancelled = ServiceWireError(code: 26, subsystem: 1, flags: 0, detail: 0)
      var terminal = asyncPacket(error: cancelled)
      terminal.key = key
      XCTAssertEqual(
        table.complete(channel: &channel, completion: terminal),
        .completed(
          key: key, outcome: .failed(.transport(cancelled)),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: false)))
      XCTAssertEqual(table.count, 0)
      XCTAssertEqual(table.cancel(channel: &channel, key: key), .unknownKey)
      XCTAssertEqual(channel.cancelKeys, [key])
    }
  }

  func testTableCompletionPreservesBufferTooSmallHandleEvidence() {
    withTable(capacity: 1) { table in
      var channel = ScriptedAsyncChannel()
      let buffers = AsyncBufferSet()
      var encoder = AsyncOneByteRequest()
      let submitted = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: buffers.request, requestHandles: buffers.requestHandles,
        response: buffers.response, responseHandles: buffers.responseHandles,
        deadline: .max)
      guard case .submitted(let key, _) = submitted else {
        return XCTFail("submission failed: \(submitted)")
      }

      let capacity = ServiceWireError(code: 7, subsystem: 1, flags: 0, detail: 48)
      var packet = asyncPacket(error: capacity)
      packet.key = key
      packet.result1 = 2
      XCTAssertEqual(
        table.complete(channel: &channel, completion: packet),
        .completed(
          key: key,
          outcome: .failed(.transport(capacity, neededHandles: 2)),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: false)))
      XCTAssertEqual(table.count, 0)
    }
  }

  private func submitTwoTableOperations(
    table: inout ServiceAsyncClientCallTable,
    channel: inout ScriptedAsyncChannel,
    first: AsyncBufferSet,
    second: AsyncBufferSet
  ) -> (firstKey: UInt64, firstTransaction: UInt64, secondKey: UInt64, secondTransaction: UInt64)? {
    var firstEncoder = AsyncOneByteRequest()
    var secondEncoder = AsyncOneByteRequest()
    let one = table.submit(
      channel: &channel, ordinal: ordinal(), version: 1, encoder: &firstEncoder,
      request: first.request, requestHandles: first.requestHandles,
      response: first.response, responseHandles: first.responseHandles,
      deadline: 100)
    let two = table.submit(
      channel: &channel, ordinal: ordinal(), version: 1, encoder: &secondEncoder,
      request: second.request, requestHandles: second.requestHandles,
      response: second.response, responseHandles: second.responseHandles,
      deadline: 200)
    guard case .submitted(let firstKey, let firstTransaction) = one,
      case .submitted(let secondKey, let secondTransaction) = two
    else { return nil }
    return (firstKey, firstTransaction, secondKey, secondTransaction)
  }

  func testBatchCompletionConsumesPacketsInOrderAndPreservesUnknownKeys() {
    withTable(capacity: 2) { table in
      var channel = ScriptedAsyncChannel()
      let first = AsyncBufferSet()
      let second = AsyncBufferSet()
      guard let submitted = submitTwoTableOperations(
        table: &table, channel: &channel, first: first, second: second)
      else { return XCTFail("the submissions did not enter the table") }

      let firstBytes = writeAsyncResponse(
        into: first.response, transaction: submitted.firstTransaction, ordinal: ordinal())
      let secondBytes = writeAsyncResponse(
        into: second.response, transaction: submitted.secondTransaction, ordinal: ordinal())
      var firstPacket = asyncPacket(bytes: firstBytes)
      firstPacket.key = submitted.firstKey
      var unknownPacket = asyncPacket(bytes: 32)
      unknownPacket.key = submitted.secondKey + 100
      var secondPacket = asyncPacket(bytes: secondBytes)
      secondPacket.key = submitted.secondKey
      let packets = [firstPacket, unknownPacket, secondPacket]
      let outcomeStorage = UnsafeMutableBufferPointer<ServiceAsyncClientTableCompletion>.allocate(
        capacity: packets.count)
      outcomeStorage.initialize(repeating: .unknownKey)
      defer { outcomeStorage.deallocate() }

      let report = packets.withUnsafeBufferPointer { packetBuffer in
        table.completeBatch(
          channel: &channel, completions: packetBuffer, outcomes: outcomeStorage)
      }
      XCTAssertEqual(
        report,
        ServiceAsyncClientBatchCompletionReport(
          completed: 2, unknownKeys: 1, retiringCompleted: 0, newlyDrained: false))
      XCTAssertEqual(
        outcomeStorage[0],
        .completed(
          key: submitted.firstKey,
          outcome: .reply(version: 202610, flags: 0, bodyBytes: 8, handles: 0),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: false)))
      XCTAssertEqual(outcomeStorage[1], .unknownKey)
      XCTAssertEqual(
        outcomeStorage[2],
        .completed(
          key: submitted.secondKey,
          outcome: .reply(version: 202610, flags: 0, bodyBytes: 8, handles: 0),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: false)))
      XCTAssertEqual(table.count, 0)
    }
  }

  func testBatchCompletionReportsTerminalLifecycleAndDrainEdgeOnce() {
    withTable(capacity: 2) { table in
      var channel = ScriptedAsyncChannel()
      let retiring = AsyncBufferSet()
      let current = AsyncBufferSet()
      let later = AsyncBufferSet()
      var retiringEncoder = AsyncOneByteRequest()
      let old = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &retiringEncoder,
        request: retiring.request, requestHandles: retiring.requestHandles,
        response: retiring.response, responseHandles: retiring.responseHandles,
        deadline: 100)
      guard case .submitted(let oldKey, let oldTransaction) = old else {
        return XCTFail("old-epoch submission failed: \(old)")
      }
      XCTAssertNotNil(table.beginEpoch(channel: &channel))

      var currentEncoder = AsyncOneByteRequest()
      let replacement = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &currentEncoder,
        request: current.request, requestHandles: current.requestHandles,
        response: current.response, responseHandles: current.responseHandles,
        deadline: 200)
      guard case .submitted(let currentKey, let currentTransaction) = replacement else {
        return XCTFail("new-epoch submission failed: \(replacement)")
      }

      let currentPacket = terminalSuccessPacket(
        key: currentKey, transaction: currentTransaction, response: current.response)
      let retiringPacket = terminalSuccessPacket(
        key: oldKey, transaction: oldTransaction, response: retiring.response)
      let packets = [currentPacket, retiringPacket]
      let outcomes = UnsafeMutableBufferPointer<ServiceAsyncClientTableCompletion>.allocate(
        capacity: packets.count)
      outcomes.initialize(repeating: .unknownKey)
      defer { outcomes.deallocate() }
      let report = packets.withUnsafeBufferPointer { packetBuffer in
        table.completeBatch(channel: &channel, completions: packetBuffer, outcomes: outcomes)
      }
      XCTAssertEqual(
        report,
        ServiceAsyncClientBatchCompletionReport(
          completed: 2, unknownKeys: 0, retiringCompleted: 1, newlyDrained: true))
      XCTAssertEqual(
        outcomes[0],
        .completed(
          key: currentKey,
          outcome: .reply(version: 202610, flags: 0, bodyBytes: 8, handles: 0),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 2, retiring: false)))
      XCTAssertEqual(
        outcomes[1],
        .completed(
          key: oldKey,
          outcome: .reply(version: 202610, flags: 0, bodyBytes: 8, handles: 0),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: true)))
      XCTAssertTrue(table.lifecycle.drained)

      var laterEncoder = AsyncOneByteRequest()
      let next = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &laterEncoder,
        request: later.request, requestHandles: later.requestHandles,
        response: later.response, responseHandles: later.responseHandles,
        deadline: 300)
      guard case .submitted(let laterKey, let laterTransaction) = next else {
        return XCTFail("post-drain submission failed: \(next)")
      }
      let laterPacket = terminalSuccessPacket(
        key: laterKey, transaction: laterTransaction, response: later.response)
      let laterPackets = [laterPacket]
      let laterOutcomes = UnsafeMutableBufferPointer<ServiceAsyncClientTableCompletion>.allocate(
        capacity: 1)
      laterOutcomes.initialize(repeating: .unknownKey)
      defer { laterOutcomes.deallocate() }
      let repeated = laterPackets.withUnsafeBufferPointer { packetBuffer in
        table.completeBatch(
          channel: &channel, completions: packetBuffer, outcomes: laterOutcomes)
      }
      XCTAssertEqual(
        repeated,
        ServiceAsyncClientBatchCompletionReport(
          completed: 1, unknownKeys: 0, retiringCompleted: 0, newlyDrained: false))
      XCTAssertEqual(
        laterOutcomes[0],
        .completed(
          key: laterKey,
          outcome: .reply(version: 202610, flags: 0, bodyBytes: 8, handles: 0),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 2, retiring: false)))
    }
  }

  func testBatchCompletionRefusesShortOutcomeStorageBeforeConsumingAnything() {
    withTable(capacity: 2) { table in
      var channel = ScriptedAsyncChannel()
      let first = AsyncBufferSet()
      let second = AsyncBufferSet()
      guard let submitted = submitTwoTableOperations(
        table: &table, channel: &channel, first: first, second: second)
      else { return XCTFail("the submissions did not enter the table") }
      var firstPacket = asyncPacket(bytes: 32)
      firstPacket.key = submitted.firstKey
      var secondPacket = asyncPacket(bytes: 32)
      secondPacket.key = submitted.secondKey
      let packets = [firstPacket, secondPacket]
      let outcomeStorage = UnsafeMutableBufferPointer<ServiceAsyncClientTableCompletion>.allocate(
        capacity: 1)
      outcomeStorage.initialize(repeating: .unknownKey)
      defer { outcomeStorage.deallocate() }

      let report = packets.withUnsafeBufferPointer { packetBuffer in
        table.completeBatch(
          channel: &channel, completions: packetBuffer, outcomes: outcomeStorage)
      }
      XCTAssertNil(report)
      XCTAssertEqual(table.count, 2)
      XCTAssertEqual(channel.closedHandles, [])
    }
  }

  func testCancellationSweepRequestsEveryLiveKeyButReleasesNone() {
    withTable(capacity: 3) { table in
      var channel = ScriptedAsyncChannel()
      let first = AsyncBufferSet()
      let second = AsyncBufferSet()
      guard let submitted = submitTwoTableOperations(
        table: &table, channel: &channel, first: first, second: second)
      else { return XCTFail("the submissions did not enter the table") }
      channel.cancelOutcomes[submitted.firstKey] = .operations(1)
      channel.cancelOutcomes[submitted.secondKey] = .operations(0)

      var audited: [(UInt64, ServiceAsyncClientCancellation)] = []
      let sweep = table.cancelAll(channel: &channel) { key, outcome in
        audited.append((key, outcome))
      }
      XCTAssertEqual(
        sweep,
        ServiceAsyncClientCancellationSweep(
          live: 2, requests: 2, acceptedOperations: 1, alreadyTerminal: 1, failed: 0))
      XCTAssertEqual(channel.cancelKeys, [submitted.firstKey, submitted.secondKey])
      XCTAssertEqual(
        audited.map { $0.0 }, [submitted.firstKey, submitted.secondKey])
      XCTAssertEqual(audited.map { $0.1 }, [.operations(1), .operations(0)])
      XCTAssertEqual(table.count, 2)

      let emptySweep = withTable(capacity: 2) { empty in
        empty.cancelAll(channel: &channel)
      }
      XCTAssertEqual(
        emptySweep,
        ServiceAsyncClientCancellationSweep(
          live: 0, requests: 0, acceptedOperations: 0, alreadyTerminal: 0, failed: 0))
    }
  }

  func testTableCancellationTreatsAnImpossibleMultiOperationKeyAsMalformed() {
    withTable(capacity: 2) { table in
      var channel = ScriptedAsyncChannel()
      let first = AsyncBufferSet()
      let second = AsyncBufferSet()
      guard let submitted = submitTwoTableOperations(
        table: &table, channel: &channel, first: first, second: second)
      else { return XCTFail("the submissions did not enter the table") }
      channel.cancelOutcomes[submitted.firstKey] = .operations(2)
      let exactFailure = ServiceWireError(code: 4, subsystem: 1, flags: 0, detail: 0)
      channel.cancelOutcomes[submitted.secondKey] = .failure(exactFailure)

      XCTAssertEqual(
        table.cancel(channel: &channel, key: submitted.firstKey),
        .requested(key: submitted.firstKey, outcome: .failed(.malformedTransport)))
      var audited: [ServiceAsyncClientCancellation] = []
      let sweep = table.cancelAll(channel: &channel) { _, outcome in
        audited.append(outcome)
      }
      XCTAssertEqual(
        sweep,
        ServiceAsyncClientCancellationSweep(
          live: 2, requests: 2, acceptedOperations: 0, alreadyTerminal: 0, failed: 2))
      XCTAssertEqual(audited, [.failed(.malformedTransport), .failed(.transport(exactFailure))])
      XCTAssertEqual(table.count, 2)
    }
  }

  private func terminalSuccessPacket(
    key: UInt64,
    transaction: UInt64,
    response: UnsafeMutableRawBufferPointer
  ) -> PortPacket {
    let bytes = writeAsyncResponse(into: response, transaction: transaction, ordinal: ordinal())
    var packet = asyncPacket(bytes: bytes)
    packet.key = key
    return packet
  }

  func testEpochTransitionRetiresOldOperationsWithoutBlockingTheNewEpoch() {
    withTable(capacity: 3) { table in
      var channel = ScriptedAsyncChannel()
      let first = AsyncBufferSet()
      let second = AsyncBufferSet()
      let third = AsyncBufferSet()
      guard let submitted = submitTwoTableOperations(
        table: &table, channel: &channel, first: first, second: second)
      else { return XCTFail("the submissions did not enter the table") }

      XCTAssertEqual(
        table.lifecycle,
        ServiceAsyncClientLifecycleState(epoch: 1, live: 2, retiring: 0, accepting: true))
      XCTAssertEqual(
        table.operationLifecycle(for: submitted.firstKey),
        ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: false))

      let transition = table.beginEpoch(channel: &channel)
      XCTAssertEqual(
        transition,
        ServiceAsyncClientEpochTransition(
          epoch: 2, newlyRetiring: 2, retiring: 2,
          cancellation: ServiceAsyncClientCancellationSweep(
            live: 2, requests: 2, acceptedOperations: 2, alreadyTerminal: 0, failed: 0)))
      XCTAssertEqual(channel.cancelKeys, [submitted.firstKey, submitted.secondKey])
      XCTAssertEqual(table.count, 2)
      XCTAssertEqual(
        table.operationLifecycle(for: submitted.firstKey),
        ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: true))
      XCTAssertEqual(table.lifecycle.retiring, 2)
      XCTAssertFalse(table.lifecycle.drained)

      var encoder = AsyncOneByteRequest()
      let three = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: third.request, requestHandles: third.requestHandles,
        response: third.response, responseHandles: third.responseHandles,
        deadline: 300)
      guard case .submitted(let thirdKey, let thirdTransaction) = three else {
        return XCTFail("new-epoch submission failed: \(three)")
      }
      XCTAssertEqual(
        table.operationLifecycle(for: thirdKey),
        ServiceAsyncClientOperationLifecycle(epoch: 2, retiring: false))
      XCTAssertEqual(
        table.lifecycle,
        ServiceAsyncClientLifecycleState(epoch: 2, live: 3, retiring: 2, accepting: true))

      let firstPacket = terminalSuccessPacket(
        key: submitted.firstKey, transaction: submitted.firstTransaction,
        response: first.response)
      XCTAssertEqual(
        table.complete(channel: &channel, completion: firstPacket),
        .completed(
          key: submitted.firstKey,
          outcome: .reply(version: 202610, flags: 0, bodyBytes: 8, handles: 0),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: true)))
      XCTAssertEqual(table.lifecycle.live, 2)
      XCTAssertEqual(table.lifecycle.retiring, 1)
      XCTAssertNil(table.operationLifecycle(for: submitted.firstKey))

      let thirdPacket = terminalSuccessPacket(
        key: thirdKey, transaction: thirdTransaction, response: third.response)
      XCTAssertEqual(
        table.complete(channel: &channel, completion: thirdPacket),
        .completed(
          key: thirdKey,
          outcome: .reply(version: 202610, flags: 0, bodyBytes: 8, handles: 0),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 2, retiring: false)))
      XCTAssertEqual(table.lifecycle.live, 1)
      XCTAssertEqual(table.lifecycle.retiring, 1)
      XCTAssertFalse(table.lifecycle.drained)

      let secondPacket = terminalSuccessPacket(
        key: submitted.secondKey, transaction: submitted.secondTransaction,
        response: second.response)
      XCTAssertEqual(
        table.complete(channel: &channel, completion: secondPacket),
        .completed(
          key: submitted.secondKey,
          outcome: .reply(version: 202610, flags: 0, bodyBytes: 8, handles: 0),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: true)))
      XCTAssertEqual(
        table.lifecycle,
        ServiceAsyncClientLifecycleState(epoch: 2, live: 0, retiring: 0, accepting: true))
      XCTAssertTrue(table.lifecycle.drained)
    }
  }

  func testRepeatedEpochTransitionsRetryOldCancellationsWithoutDoubleCounting() {
    withTable(capacity: 2) { table in
      var channel = ScriptedAsyncChannel()
      let first = AsyncBufferSet()
      let second = AsyncBufferSet()
      var firstEncoder = AsyncOneByteRequest()
      let one = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &firstEncoder,
        request: first.request, requestHandles: first.requestHandles,
        response: first.response, responseHandles: first.responseHandles,
        deadline: 100)
      guard case .submitted(let firstKey, _) = one else {
        return XCTFail("first submission failed: \(one)")
      }

      let refused = ServiceWireError(code: 3, subsystem: 1, flags: 0, detail: 0)
      channel.cancelOutcome = .failure(refused)
      let firstTransition = table.beginEpoch(channel: &channel)
      XCTAssertEqual(firstTransition?.newlyRetiring, 1)
      XCTAssertEqual(firstTransition?.cancellation.failed, 1)
      XCTAssertEqual(table.lifecycle.retiring, 1)

      channel.cancelOutcome = .operations(1)
      var secondEncoder = AsyncOneByteRequest()
      let two = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &secondEncoder,
        request: second.request, requestHandles: second.requestHandles,
        response: second.response, responseHandles: second.responseHandles,
        deadline: 200)
      guard case .submitted(let secondKey, _) = two else {
        return XCTFail("second submission failed: \(two)")
      }

      let secondTransition = table.beginEpoch(channel: &channel)
      XCTAssertEqual(
        secondTransition,
        ServiceAsyncClientEpochTransition(
          epoch: 3, newlyRetiring: 1, retiring: 2,
          cancellation: ServiceAsyncClientCancellationSweep(
            live: 2, requests: 2, acceptedOperations: 2, alreadyTerminal: 0, failed: 0)))
      XCTAssertEqual(channel.cancelKeys, [firstKey, firstKey, secondKey])
      XCTAssertEqual(
        table.operationLifecycle(for: firstKey),
        ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: true))
      XCTAssertEqual(
        table.operationLifecycle(for: secondKey),
        ServiceAsyncClientOperationLifecycle(epoch: 2, retiring: true))
    }
  }

  func testCloseSealsSubmissionsAndDrainsOnlyThroughTerminalCompletions() {
    withTable(capacity: 2) { table in
      var channel = ScriptedAsyncChannel()
      let buffers = AsyncBufferSet()
      var encoder = AsyncOneByteRequest()
      let submitted = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: buffers.request, requestHandles: buffers.requestHandles,
        response: buffers.response, responseHandles: buffers.responseHandles,
        deadline: 100)
      guard case .submitted(let key, let transaction) = submitted else {
        return XCTFail("submission failed: \(submitted)")
      }

      let close = table.close(channel: &channel)
      XCTAssertEqual(
        close,
        ServiceAsyncClientCloseTransition(
          newlyClosed: true, epoch: 2, newlyRetiring: 1, retiring: 1,
          cancellation: ServiceAsyncClientCancellationSweep(
            live: 1, requests: 1, acceptedOperations: 1, alreadyTerminal: 0, failed: 0)))
      XCTAssertEqual(
        table.lifecycle,
        ServiceAsyncClientLifecycleState(epoch: 2, live: 1, retiring: 1, accepting: false))

      let callsBeforeCloseSubmission = channel.calls
      let late = AsyncBufferSet()
      let refused = table.submit(
        channel: &channel, ordinal: ordinal(), version: 1, encoder: &encoder,
        request: late.request, requestHandles: late.requestHandles,
        response: late.response, responseHandles: late.responseHandles,
        deadline: 100)
      XCTAssertEqual(refused, .closed)
      XCTAssertEqual(channel.calls, callsBeforeCloseSubmission)
      XCTAssertNil(table.beginEpoch(channel: &channel))

      let retry = table.close(channel: &channel)
      XCTAssertFalse(retry.newlyClosed)
      XCTAssertEqual(retry.newlyRetiring, 0)
      XCTAssertEqual(retry.retiring, 1)
      XCTAssertEqual(retry.cancellation.live, 1)
      XCTAssertEqual(channel.cancelKeys, [key, key])
      XCTAssertEqual(table.count, 1)

      let packet = terminalSuccessPacket(
        key: key, transaction: transaction, response: buffers.response)
      XCTAssertEqual(
        table.complete(channel: &channel, completion: packet),
        .completed(
          key: key, outcome: .reply(version: 202610, flags: 0, bodyBytes: 8, handles: 0),
          lifecycle: ServiceAsyncClientOperationLifecycle(epoch: 1, retiring: true)))
      XCTAssertEqual(
        table.lifecycle,
        ServiceAsyncClientLifecycleState(epoch: 2, live: 0, retiring: 0, accepting: false))
      XCTAssertTrue(table.lifecycle.drained)

      let emptyRetry = table.close(channel: &channel)
      XCTAssertFalse(emptyRetry.newlyClosed)
      XCTAssertEqual(
        emptyRetry.cancellation,
        ServiceAsyncClientCancellationSweep(
          live: 0, requests: 0, acceptedOperations: 0, alreadyTerminal: 0, failed: 0))
    }
  }
}
