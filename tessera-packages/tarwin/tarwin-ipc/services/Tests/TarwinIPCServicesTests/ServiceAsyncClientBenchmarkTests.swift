import TarwinIPC
import TarwinIPCServices
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Scale evidence for the asynchronous service-client runtime. Submission is
/// one fixed-width header write, generated body invocation and transport
/// entry; completion is one packet validation and fixed-width response parse.
/// No transaction table, ordinal registry or completion history exists here,
/// so cost must remain flat in completed-call history. Batch completion
/// indexes each packet's key directly, so its per-packet cost must stay flat
/// in table capacity as well as history. The lifecycle edges — epoch
/// transitions, close retries and their cancellation sweeps — are specified
/// as exactly one pass over the fixed slot array with one transport request
/// per live operation, so their cost per visited slot must stay flat in
/// capacity: a scan nested inside the sweep would grow superlinearly here.
final class ServiceAsyncClientBenchmarkTests: XCTestCase {

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private final class SubmittingChannel: ServiceAsyncClientChannel {
    var checksum: UInt64 = 0
    private var nextTransaction: UInt64 = 1

    func submitCall(
      request: UnsafeMutableRawBufferPointer,
      requestHandles: UnsafeBufferPointer<UInt64>,
      response: UnsafeMutableRawBufferPointer,
      responseHandles: UnsafeMutableBufferPointer<UInt64>,
      deadline: UInt64,
      key: UInt64
    ) -> ServiceAsyncClientSubmitOutcome {
      for index in 0..<8 {
        request[index] = UInt8(truncatingIfNeeded: nextTransaction >> UInt64(index * 8))
      }
      nextTransaction &+= 1
      if nextTransaction == 0 { nextTransaction = 1 }
      checksum &+= UInt64(request.count) &+ UInt64(requestHandles.count)
      return .submitted
    }

    func cancelCall(key: UInt64) -> ServiceAsyncClientCancelOutcome {
      checksum &+= key
      return .operations(1)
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

    putUInt64(0, into: response, at: 0)
    putUInt64(77, into: response, at: 8)
    putUInt32(ServiceWireFormat.responseFlag, into: response, at: 16)
    putUInt32(1, into: response, at: 20)
    response[ServiceWireFormat.headerBytes] = 2

    var channel = SubmittingChannel()
    var encoder = OneByteRequest()
    var checksum: UInt64 = 0
    let start = Self.nanoseconds()
    for _ in 0..<calls {
      let submitted = ServiceAsyncClient.submit(
        channel: &channel, ordinal: 77, version: 1,
        encoder: &encoder, request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles, deadline: .max, key: 17)
      guard case .submitted(let transaction) = submitted else {
        checksum &+= 1
        continue
      }
      putUInt64(transaction, into: response, at: 0)
      var completion = PortPacket()
      completion.kind = ServiceAsyncClient.completionKind
      completion.result0 = 32
      let outcome = ServiceAsyncClient.complete(
        channel: &channel, completion: completion, transaction: transaction, ordinal: 77,
        response: UnsafeRawBufferPointer(response), responseHandles: responseHandles)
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

  private func measureTable(calls: UInt64, capacity: Int, cancelEach: Bool = false) -> UInt64 {
    let slotStorage = UnsafeMutableBufferPointer<ServiceAsyncClientCallSlot>.allocate(
      capacity: capacity)
    slotStorage.initialize(repeating: ServiceAsyncClientCallSlot())
    let request = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    request.initializeMemory(as: UInt8.self, repeating: 0)
    let response = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    response.initializeMemory(as: UInt8.self, repeating: 0)
    let requestHandles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    requestHandles.initialize(repeating: 0)
    let responseHandles = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    responseHandles.initialize(repeating: 0)
    defer {
      slotStorage.deallocate()
      request.deallocate()
      response.deallocate()
      requestHandles.deallocate()
      responseHandles.deallocate()
    }
    guard var table = ServiceAsyncClientCallTable(slots: slotStorage) else {
      XCTFail("table refused pinned slots")
      return UInt64.max
    }

    putUInt64(77, into: response, at: 8)
    putUInt32(ServiceWireFormat.responseFlag, into: response, at: 16)
    putUInt32(1, into: response, at: 20)
    response[ServiceWireFormat.headerBytes] = 2

    var channel = SubmittingChannel()
    var encoder = OneByteRequest()
    var checksum: UInt64 = 0
    let start = Self.nanoseconds()
    for _ in 0..<calls {
      let submitted = table.submit(
        channel: &channel, ordinal: 77, version: 1, encoder: &encoder,
        request: request, requestHandles: requestHandles,
        response: response, responseHandles: responseHandles, deadline: .max)
      guard case .submitted(let key, let transaction) = submitted else {
        checksum &+= 1
        continue
      }
      putUInt64(transaction, into: response, at: 0)
      if cancelEach, case .unknownKey = table.cancel(channel: &channel, key: key) {
        checksum &+= 1
      }
      var completion = PortPacket()
      completion.kind = ServiceAsyncClient.completionKind
      completion.result0 = 32
      completion.key = key
      if case .completed(_, let outcome, _) = table.complete(
        channel: &channel, completion: completion),
        case .reply(let version, let flags, let bodyBytes, let handles) = outcome
      {
        checksum &+= UInt64(version) &+ UInt64(flags) &+ UInt64(bodyBytes) &+ UInt64(handles)
      } else {
        checksum &+= 1
      }
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertNotEqual(checksum, 0)
    XCTAssertEqual(table.count, 0)
    return elapsed / calls
  }

  func testSubmissionAndCompletionCostIsFlatInCompletedCallHistory() {
    let small = measure(calls: 256)
    let large = measure(calls: 16_384)
    print("async service client: \(small) ns/call over 256, \(large) ns/call over 16,384")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "asynchronous service-client cost grew with completed call history")
  }

  func testTableRoutingCostIsFlatInHistoryAndCapacity() {
    let small = measureTable(calls: 256, capacity: 16)
    let large = measureTable(calls: 16_384, capacity: 4_096)
    print(
      "async service client table: \(small) ns/call over 256/16, "
        + "\(large) ns/call over 16,384/4,096")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "asynchronous service-client table cost grew with history or capacity")
  }

  func testTableCancellationCostIsFlatInHistoryAndCapacity() {
    let small = measureTable(calls: 256, capacity: 16, cancelEach: true)
    let large = measureTable(calls: 16_384, capacity: 4_096, cancelEach: true)
    print(
      "async service client cancellation: \(small) ns/call over 256/16, "
        + "\(large) ns/call over 16,384/4,096")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "asynchronous service-client cancellation cost grew with history or capacity")
  }

  // MARK: - Lifecycle and batch scale evidence

  /// Pinned slab storage for a table benchmark: one 64-byte request and
  /// response slice per slot, so every live operation honors the pinning
  /// contract's mutually-unaliased rule rather than sharing scratch storage
  /// no production client could reuse.
  private final class TableFixture {
    let capacity: Int
    let slots: UnsafeMutableBufferPointer<ServiceAsyncClientCallSlot>
    let requests: UnsafeMutableRawBufferPointer
    let responses: UnsafeMutableRawBufferPointer
    /// One real handle cell shared as every operation's empty handle extent:
    /// the count passed with it is always zero, so no operation can write it
    /// and the zero-length extents never alias readable storage.
    let handleCell: UnsafeMutableBufferPointer<UInt64>
    var table: ServiceAsyncClientCallTable
    static let sliceBytes = 64

    init?(capacity: Int) {
      self.capacity = capacity
      slots = UnsafeMutableBufferPointer<ServiceAsyncClientCallSlot>.allocate(capacity: capacity)
      slots.initialize(repeating: ServiceAsyncClientCallSlot())
      requests = UnsafeMutableRawBufferPointer.allocate(
        byteCount: capacity * Self.sliceBytes, alignment: 8)
      requests.initializeMemory(as: UInt8.self, repeating: 0)
      responses = UnsafeMutableRawBufferPointer.allocate(
        byteCount: capacity * Self.sliceBytes, alignment: 8)
      responses.initializeMemory(as: UInt8.self, repeating: 0)
      handleCell = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
      handleCell.initialize(repeating: 0)
      guard let built = ServiceAsyncClientCallTable(slots: slots) else { return nil }
      table = built
    }

    deinit {
      slots.deallocate()
      requests.deallocate()
      responses.deallocate()
      handleCell.deallocate()
    }

    var emptyHandles: UnsafeMutableBufferPointer<UInt64> {
      UnsafeMutableBufferPointer(start: handleCell.baseAddress, count: 0)
    }

    func requestSlice(_ index: Int) -> UnsafeMutableRawBufferPointer {
      UnsafeMutableRawBufferPointer(
        start: requests.baseAddress!.advanced(by: index * Self.sliceBytes),
        count: Self.sliceBytes)
    }

    func responseSlice(_ index: Int) -> UnsafeMutableRawBufferPointer {
      UnsafeMutableRawBufferPointer(
        start: responses.baseAddress!.advanced(by: index * Self.sliceBytes),
        count: Self.sliceBytes)
    }

    /// Submit exactly one live operation per slot. Returns the minted keys
    /// and transactions in slot order, or nil on the first refusal.
    func fill(channel: inout SubmittingChannel) -> [(key: UInt64, transaction: UInt64)]? {
      var encoder = OneByteRequest()
      var keys: [(key: UInt64, transaction: UInt64)] = []
      keys.reserveCapacity(capacity)
      for index in 0..<capacity {
        let submitted = table.submit(
          channel: &channel, ordinal: 77, version: 1, encoder: &encoder,
          request: requestSlice(index), requestHandles: emptyHandles,
          response: responseSlice(index), responseHandles: emptyHandles,
          deadline: .max)
        guard case .submitted(let key, let transaction) = submitted else { return nil }
        keys.append((key: key, transaction: transaction))
      }
      return keys
    }

    private static func writeUInt64(
      _ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
    ) {
      for index in 0..<8 {
        bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
      }
    }

    private static func writeUInt32(
      _ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
    ) {
      for index in 0..<4 {
        bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
      }
    }

    /// Write a valid reply image for one operation into its own pinned
    /// response slice, as a real transport's completion would leave it.
    func primeResponse(_ index: Int, transaction: UInt64) {
      let response = responseSlice(index)
      response.initializeMemory(as: UInt8.self, repeating: 0)
      Self.writeUInt64(transaction, into: response, at: 0)
      Self.writeUInt64(77, into: response, at: 8)
      Self.writeUInt32(ServiceWireFormat.responseFlag, into: response, at: 16)
      Self.writeUInt32(1, into: response, at: 20)
      response[ServiceWireFormat.headerBytes] = 2
    }
  }

  /// Drain cost per completed packet when the table empties through
  /// `completeBatch` in fixed chunks. Keys index the slots directly, so this
  /// cost must be flat in table capacity and completed-call history: nothing
  /// in the batch path scans slots, transactions or prior completions.
  private func measureBatchDrain(rounds: Int, capacity: Int) -> UInt64 {
    guard let fixture = TableFixture(capacity: capacity) else {
      XCTFail("table refused pinned slots")
      return UInt64.max
    }
    var channel = SubmittingChannel()
    let batchSize = min(64, capacity)
    let packets = UnsafeMutableBufferPointer<PortPacket>.allocate(capacity: batchSize)
    packets.initialize(repeating: PortPacket())
    let outcomes = UnsafeMutableBufferPointer<ServiceAsyncClientTableCompletion>.allocate(
      capacity: batchSize)
    outcomes.initialize(repeating: .unknownKey)
    defer {
      packets.deallocate()
      outcomes.deallocate()
    }

    var checksum: UInt64 = 0
    var elapsed: UInt64 = 0
    var drained = 0
    for _ in 0..<rounds {
      guard let keys = fixture.fill(channel: &channel) else {
        XCTFail("fill did not enter the table")
        return UInt64.max
      }
      for index in 0..<capacity {
        fixture.primeResponse(index, transaction: keys[index].transaction)
      }
      var position = 0
      while position < capacity {
        let count = min(batchSize, capacity - position)
        for index in 0..<count {
          packets[index] = PortPacket()
          packets[index].kind = ServiceAsyncClient.completionKind
          packets[index].result0 = 32
          packets[index].key = keys[position + index].key
        }
        let start = Self.nanoseconds()
        let report = fixture.table.completeBatch(
          channel: &channel,
          completions: UnsafeBufferPointer(start: packets.baseAddress, count: count),
          outcomes: outcomes)
        elapsed += Self.nanoseconds() - start
        drained += count
        guard let report, report.completed == count, report.unknownKeys == 0 else {
          XCTFail("batch drain did not complete every packet")
          return UInt64.max
        }
        checksum &+= UInt64(report.completed)
        position += count
      }
      XCTAssertEqual(fixture.table.count, 0)
    }
    XCTAssertNotEqual(checksum, 0)
    return elapsed / UInt64(drained)
  }

  /// Cost of one lifecycle cancellation sweep over a fully live table. The
  /// sweep contract is exactly one pass over the fixed slot array with one
  /// transport cancellation per live operation, so cost per slot must be flat
  /// in capacity: a scan of scans would grow superlinearly here.
  private func measureSweepPerSlot(rounds: Int, capacity: Int, closeFirst: Bool) -> UInt64 {
    guard let fixture = TableFixture(capacity: capacity) else {
      XCTFail("table refused pinned slots")
      return UInt64.max
    }
    var channel = SubmittingChannel()
    guard fixture.fill(channel: &channel) != nil else {
      XCTFail("fill did not enter the table")
      return UInt64.max
    }
    if closeFirst {
      let edge = fixture.table.close(channel: &channel)
      XCTAssertTrue(edge.newlyClosed)
    }
    var checksum: UInt64 = 0
    var elapsed: UInt64 = 0
    for _ in 0..<rounds {
      let start = Self.nanoseconds()
      if closeFirst {
        // A repeated close on a terminally closed table is the exact
        // cancellation-retry form: one sweep, no new lifecycle edge.
        let edge = fixture.table.close(channel: &channel)
        checksum &+= UInt64(edge.cancellation.requests)
      } else {
        guard let edge = fixture.table.beginEpoch(channel: &channel) else {
          XCTFail("epoch transition refused a live table")
          return UInt64.max
        }
        checksum &+= UInt64(edge.cancellation.requests)
      }
      elapsed += Self.nanoseconds() - start
    }
    XCTAssertEqual(checksum, UInt64(capacity * rounds))
    XCTAssertEqual(fixture.table.count, capacity)
    return elapsed / UInt64(rounds * capacity)
  }

  func testBatchCompletionCostIsFlatInCapacityAndHistory() {
    let small = measureBatchDrain(rounds: 16, capacity: 16)
    let large = measureBatchDrain(rounds: 4, capacity: 4_096)
    print(
      "async client batch completion: \(small) ns/packet at capacity 16, "
        + "\(large) ns/packet at capacity 4,096")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 500),
      "batch completion cost per packet grew with table capacity or history")
  }

  func testEpochTransitionSweepCostIsLinearInVisitedSlots() {
    let small = measureSweepPerSlot(rounds: 64, capacity: 16, closeFirst: false)
    let large = measureSweepPerSlot(rounds: 64, capacity: 4_096, closeFirst: false)
    print(
      "async client epoch sweep: \(small) ns/slot at capacity 16, "
        + "\(large) ns/slot at capacity 4,096")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 200),
      "epoch transition sweep cost per slot grew with table capacity")
  }

  func testCloseRetrySweepCostIsLinearInVisitedSlots() {
    let small = measureSweepPerSlot(rounds: 64, capacity: 16, closeFirst: true)
    let large = measureSweepPerSlot(rounds: 64, capacity: 4_096, closeFirst: true)
    print(
      "async client close-retry sweep: \(small) ns/slot at capacity 16, "
        + "\(large) ns/slot at capacity 4,096")
    XCTAssertLessThanOrEqual(
      large, max(small * 8, 200),
      "close retry sweep cost per slot grew with table capacity")
  }
}
