import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import XCTest

private struct Memory: RingSubmissionMemory {
  let memory: UnsafeMutableRawBufferPointer
  func slice(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer? {
    if count == 0 { return UnsafeMutableRawBufferPointer(start: nil, count: 0) }
    guard count >= 0, let base = memory.baseAddress else { return nil }
    let bottom = UInt64(UInt(bitPattern: base))
    guard address >= bottom, address - bottom <= UInt64(memory.count),
      UInt64(count) <= UInt64(memory.count) - (address - bottom)
    else { return nil }
    return UnsafeMutableRawBufferPointer(start: base + Int(address - bottom), count: count)
  }
  mutating func withReadableBytes<Value>(
    address: UInt64, count: Int, _ body: (UnsafeRawBufferPointer) -> Value
  ) -> Value? {
    guard let bytes = slice(address, count) else { return nil }
    return body(UnsafeRawBufferPointer(bytes))
  }
  mutating func withWritableMessage<Value>(
    bytesAddress: UInt64, byteCount: Int, handlesAddress: UInt64, handleCount: Int,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> Value
  ) -> Value? {
    guard let bytes = slice(bytesAddress, byteCount) else { return nil }
    return body(bytes, UnsafeMutableBufferPointer(start: nil, count: 0))
  }
}

private final class Events: RingChannelEvents {
  var invalidated: [UInt64] = []
  func invalidateHandle(_ name: UInt64) { invalidated.append(name) }
  func retireObject(_ header: UnsafePointer<ObjectHeader>) {}
  func notifyChannel(_ header: UnsafePointer<ObjectHeader>) {}
}

private final class Wake: RingChannelCallWake {
  var wakes: [UInt64] = []
  func wakeOne(port: UInt64) { wakes.append(port) }
}

private struct Backend: PortRingChannelBackend {
  var writes = 0
  mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    writes += 1
    return .success(result0: message.byteCount, result1: message.handleCount)
  }
  mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome { .failure(24) }
  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome { .failure(24) }
}

private final class Fixture {
  let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 2, alignment: 1)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
  let transferSlots = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
  let serverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let callerCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let transactionSlots = UnsafeMutableBufferPointer<ServiceTransactionSlot>.allocate(capacity: 256)
  let callSlots = UnsafeMutableBufferPointer<ChannelCallSlot>.allocate(capacity: 256)
  let portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 512)
  let scratch = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  var pair: ChannelPair
  var serverTable: HandleTable
  var callerTable: HandleTable
  var calls: ChannelCallTable
  var queue: CompletionPort
  var finished = false
  var targetOpens = 0

  init() {
    let ids = KoidSource()
    for i in 0..<2 {
      (headers + i).initialize(to: ObjectHeader(
        source: ids, ownerJob: 1, kind: TarwinKind.channel,
        maximumRights: TarwinRights.defaultCreated)!)
    }
    (headers + 2).initialize(to: ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.event,
      maximumRights: TarwinRights.defaultCreated)!)
    lengths.initialize(repeating: ChannelSize())
    transferSlots.initialize(repeating: 0)
    transactionSlots.initialize(repeating: ServiceTransactionSlot())
    callSlots.initialize(repeating: ChannelCallSlot())
    portSlots.initialize(repeating: PortSlot())
    memory.initializeMemory(as: UInt8.self, repeating: 0)
    serverTable = HandleTable(storage: serverCells, salt: 13)!
    callerTable = HandleTable(storage: callerCells, salt: 17)!
    calls = ChannelCallTable(transactions: transactionSlots, calls: callSlots)!
    queue = CompletionPort(storage: portSlots)!
    let toA = ChannelQueue(
      lengths: .init(start: lengths.baseAddress!, count: 1),
      bytes: .init(start: bytes.baseAddress!, count: 1),
      grants: .init(start: grants.baseAddress!, count: 64),
      transfers: .init(start: transferSlots.baseAddress!, count: 1))!
    let toB = ChannelQueue(
      lengths: .init(start: lengths.baseAddress! + 1, count: 1),
      bytes: .init(start: bytes.baseAddress! + 1, count: 1),
      grants: .init(start: grants.baseAddress! + 64, count: 64),
      transfers: .init(start: transferSlots.baseAddress! + 1, count: 1))!
    pair = ChannelPair(a: headers, b: headers + 1, toA: consume toA, toB: consume toB)!
  }

  var base: UInt64 { UInt64(UInt(bitPattern: memory.baseAddress!)) }
  func install(_ index: Int, rights: UInt64 = TarwinRights.defaultCreated) -> UInt64 {
    guard case .installed(let name) = serverTable.install(.init(headers + index), rights: rights)
    else { fatalError() }
    return name
  }
  func word(_ value: UInt64, at offset: Int) {
    memory.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt64.self).pointee = value
  }
  func response(_ transaction: UInt64, at offset: Int = 0, byteCount: Int = 32) {
    for i in 0..<byteCount { memory[offset + i] = 0 }
    for i in 0..<8 { memory[offset + i] = UInt8(truncatingIfNeeded: transaction >> UInt64(i * 8)) }
    memory[offset + 16] = 1
    if byteCount > 24 { for i in 24..<byteCount { memory[offset + i] = 0xA5 } }
  }
  func reserveCall(
    _ transaction: UInt64, callerEnd: UInt64, deadline: UInt64 = .max,
    byteCapacity: UInt64 = 128, handleCapacity: UInt64 = 1
  ) {
    let response = ChannelCallResponse(
      process: 9, bytesAddress: base + 1024, byteCapacity: byteCapacity,
      handlesAddress: base + 1152, handleCapacity: handleCapacity)
    guard case .reserved(let reservation) = calls.begin(
      transaction: transaction, deadline: deadline, port: 70, key: 55,
      response: response, now: 0)
    else { fatalError() }
    let owner = OperationHandle(process: 9, name: callerEnd)!
    guard let operation = queue.reserve(
      object: pair.endpointKoid(.a), key: 55, kind: 10, owner: owner,
      attachment: reservation.attachment)
    else { fatalError() }
    XCTAssertTrue(calls.activate(reservation, operation: operation))
  }
  func finish() {
    guard !finished else { return }
    finished = true
    pair.close(.a, retire: { _ in }, notify: { _ in })
    pair.close(.b, retire: { _ in }, notify: { _ in })
    serverTable.drain { _ in }
    callerTable.drain { _ in }
    for i in 0..<3 { XCTAssertEqual((headers + i).pointee.release(), .destroy) }
    headers.deinitialize(count: 3); headers.deallocate()
    lengths.deinitialize(); lengths.deallocate(); bytes.deallocate(); grants.deallocate()
    transferSlots.deinitialize(); transferSlots.deallocate()
    serverCells.deinitialize(); serverCells.deallocate()
    callerCells.deinitialize(); callerCells.deallocate()
    transactionSlots.deinitialize(); transactionSlots.deallocate()
    callSlots.deinitialize(); callSlots.deallocate()
    portSlots.deinitialize(); portSlots.deallocate()
    scratch.deallocate(); memory.deallocate()
  }
  deinit { finish() }
}

extension Fixture: RingChannelResponseLookup {
  func withChannelResponse<Value>(
    process: UInt64, object: UInt64, right: UInt64, table: inout HandleTable,
    _ body: (inout ChannelPair, ChannelEnd, inout ChannelCallTable, inout HandleTable) -> Value
  ) -> RingChannelLookupResult<Value> {
    switch table.reader.pinWithinEpoch(object, kind: TarwinKind.channel, need: right) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .denied
    case .found(let grant):
      guard let end = pair.end(of: grant.header) else {
        grant.drop { _ in }
        return .unavailable
      }
      let value = body(&pair, end, &calls, &table)
      grant.drop { _ in }
      return .value(value)
    }
  }
}

extension Fixture: RingChannelResponseTarget {
  func withResponseTarget<Value>(
    process: UInt64, bytesAddress: UInt64, byteCount: Int,
    handlesAddress: UInt64, handleCount: Int,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>, inout HandleTable) -> Value
  ) -> Value? {
    guard process == 9 else { return nil }
    targetOpens += 1
    let memoryView = Memory(memory: memory)
    guard let bytes = memoryView.slice(bytesAddress, byteCount),
      let rawHandles = memoryView.slice(handlesAddress, handleCount * 8)
    else { return nil }
    let handles: UnsafeMutableBufferPointer<UInt64>
    if handleCount == 0 {
      handles = UnsafeMutableBufferPointer(start: nil, count: 0)
    } else {
      guard handlesAddress & 7 == 0, let base = rawHandles.baseAddress else { return nil }
      handles = UnsafeMutableBufferPointer(
        start: base.assumingMemoryBound(to: UInt64.self), count: handleCount)
    }
    return body(bytes, handles, &callerTable)
  }
}

extension Fixture: RingChannelResponsePorts {
  func finishCall(port: UInt64, operation: PortOperation, at now: UInt64, packet: PortPacket) -> Int {
    guard port == 70 else { return 0 }
    return queue.finish(operation, at: now) { packet }
  }
}

private typealias Executor = RingChannelResponseExecutor<
  Fixture, Memory, Fixture, Fixture, Events, Wake, Backend
>
private func makeExecutor(_ fixture: Fixture) -> Executor {
  Executor(
    lookup: fixture, memory: Memory(memory: fixture.memory), target: fixture,
    ports: fixture, events: Events(), wake: Wake(), backend: Backend(),
    handleScratch: fixture.scratch)!
}

final class RingChannelResponseExecutorTests: XCTestCase {
  func testMatchedResponseCopiesBytesMovesHandleAndCompletesCall() {
    let fixture = Fixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    let object = fixture.install(2, rights: TarwinRights.transfer)
    fixture.reserveCall(77, callerEnd: endA)
    fixture.response(77)
    fixture.word(object, at: 128)
    var executor = makeExecutor(fixture)
    let message = ChannelMessageSubmission(
      bytesAddress: fixture.base, byteCount: 32,
      handlesAddress: fixture.base + 128, handleCount: 1)
    XCTAssertEqual(
      executor.writeChannel(
        process: 8, object: endB, message: message, key: 2,
        table: &fixture.serverTable, at: 20),
      .success(result0: 32, result1: 1))
    XCTAssertEqual(fixture.calls.count, 0)
    XCTAssertEqual(executor.events.invalidated, [object])
    XCTAssertEqual(executor.wake.wakes, [70])
    XCTAssertEqual(executor.backend.writes, 0)
    guard let completion = fixture.queue.take() else { return XCTFail("missing completion") }
    XCTAssertEqual(completion.key, 55)
    XCTAssertEqual(completion.kind, 10)
    XCTAssertEqual(completion.error, 0)
    XCTAssertEqual(completion.result0, 32)
    XCTAssertEqual(completion.result1, 1)
    XCTAssertEqual(fixture.memory[1024], 77)
    XCTAssertEqual(fixture.memory[1040], 1)
    XCTAssertEqual(fixture.memory[1048], 0xA5)
    let moved = fixture.memory.baseAddress!.advanced(by: 1152)
      .assumingMemoryBound(to: UInt64.self).pointee
    XCTAssertNotEqual(moved, 0)
    XCTAssertTrue(fixture.callerTable.close(moved) { _ in })
    XCTAssertTrue(fixture.serverTable.close(endA) { _ in })
    XCTAssertTrue(fixture.serverTable.close(endB) { _ in })
  }

  func testUnmatchedResponseDelegatesAsOrdinaryWrite() {
    let fixture = Fixture()
    defer { fixture.finish() }
    let endB = fixture.install(1)
    fixture.response(88)
    var executor = makeExecutor(fixture)
    let message = ChannelMessageSubmission(
      bytesAddress: fixture.base, byteCount: 32,
      handlesAddress: fixture.base + 128, handleCount: 0)
    XCTAssertEqual(
      executor.writeChannel(
        process: 8, object: endB, message: message, key: 2,
        table: &fixture.serverTable, at: 20),
      .success(result0: 32, result1: 0))
    XCTAssertEqual(executor.backend.writes, 1)
    XCTAssertEqual(fixture.queue.available, 0)
    XCTAssertTrue(fixture.serverTable.close(endB) { _ in })
  }

  func testInvalidResponseHandleDoesNotConsumeCall() {
    let fixture = Fixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    fixture.reserveCall(79, callerEnd: endA)
    fixture.response(79)
    fixture.word(999, at: 128)
    var executor = makeExecutor(fixture)
    let message = ChannelMessageSubmission(
      bytesAddress: fixture.base, byteCount: 32,
      handlesAddress: fixture.base + 128, handleCount: 1)
    XCTAssertEqual(
      executor.writeChannel(
        process: 8, object: endB, message: message, key: 2,
        table: &fixture.serverTable, at: 20),
      .failure(2))
    XCTAssertEqual(fixture.calls.count, 1)
    XCTAssertEqual(fixture.queue.available, 0)
    XCTAssertEqual(executor.backend.writes, 0)
    XCTAssertTrue(fixture.serverTable.close(endA) { _ in })
    XCTAssertTrue(fixture.serverTable.close(endB) { _ in })
  }

  func testSmallResponseCapacityDropsHandlesAndCompletesBufferTooSmall() {
    let fixture = Fixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    let object = fixture.install(2, rights: TarwinRights.transfer)
    fixture.reserveCall(80, callerEnd: endA, byteCapacity: 24)
    fixture.response(80)
    fixture.word(object, at: 128)
    var executor = makeExecutor(fixture)
    let message = ChannelMessageSubmission(
      bytesAddress: fixture.base, byteCount: 32,
      handlesAddress: fixture.base + 128, handleCount: 1)
    XCTAssertEqual(
      executor.writeChannel(
        process: 8, object: endB, message: message, key: 2,
        table: &fixture.serverTable, at: 20),
      .success(result0: 32, result1: 1))
    guard let completion = fixture.queue.take() else { return XCTFail("missing completion") }
    XCTAssertEqual(completion.error, 7)
    XCTAssertEqual(completion.subsystem, 1)
    XCTAssertEqual(completion.detail, 32)
    XCTAssertEqual(completion.result0, 0)
    XCTAssertEqual(completion.result1, 1)
    XCTAssertEqual(
      validateChannelCallCompletion(completion),
      .failure(ServiceWireError(code: 7, subsystem: 1, flags: 0, detail: 32), neededHandles: 1))
    XCTAssertEqual(executor.events.invalidated, [object])
    XCTAssertTrue(fixture.serverTable.close(endA) { _ in })
    XCTAssertTrue(fixture.serverTable.close(endB) { _ in })
  }

  func testStrictServiceErrorCopiesServiceErrorAndDropsHandles() {
    let fixture = Fixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    let object = fixture.install(2, rights: TarwinRights.transfer)
    fixture.reserveCall(81, callerEnd: endA, byteCapacity: 0, handleCapacity: 0)
    fixture.response(81, byteCount: 40)
    fixture.memory[16] = 3
    fixture.memory.baseAddress!.advanced(by: 24).assumingMemoryBound(to: UInt32.self).pointee = 24
    fixture.memory.baseAddress!.advanced(by: 28).assumingMemoryBound(to: UInt16.self).pointee = 6
    fixture.memory.baseAddress!.advanced(by: 30).assumingMemoryBound(to: UInt16.self).pointee = 4
    fixture.word(0, at: 32)
    fixture.word(object, at: 128)
    var executor = makeExecutor(fixture)
    let message = ChannelMessageSubmission(
      bytesAddress: fixture.base, byteCount: 40,
      handlesAddress: fixture.base + 128, handleCount: 1)
    XCTAssertEqual(
      executor.writeChannel(
        process: 8, object: endB, message: message, key: 2,
        table: &fixture.serverTable, at: 20),
      .success(result0: 40, result1: 1))
    guard let completion = fixture.queue.take() else { return XCTFail("missing completion") }
    XCTAssertEqual(completion.error, 24)
    XCTAssertEqual(completion.subsystem, 6)
    XCTAssertEqual(completion.errorFlags, 4)
    XCTAssertEqual(completion.detail, 0)
    XCTAssertEqual(completion.result0, 0)
    XCTAssertEqual(completion.result1, 0)
    XCTAssertEqual(fixture.targetOpens, 0)
    XCTAssertEqual(executor.events.invalidated, [object])
    XCTAssertTrue(fixture.serverTable.close(endA) { _ in })
    XCTAssertTrue(fixture.serverTable.close(endB) { _ in })
  }

  func testInexactErrorShapeStillNeedsResponseByteCapacity() {
    let fixture = Fixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    fixture.reserveCall(84, callerEnd: endA, byteCapacity: 40, handleCapacity: 0)
    fixture.response(84, byteCount: 41)
    fixture.memory[16] = 3
    fixture.memory.baseAddress!.advanced(by: 24).assumingMemoryBound(to: UInt32.self).pointee = 0x4455
    fixture.memory.baseAddress!.advanced(by: 28).assumingMemoryBound(to: UInt16.self).pointee = 9
    fixture.memory.baseAddress!.advanced(by: 30).assumingMemoryBound(to: UInt16.self).pointee = 2
    var executor = makeExecutor(fixture)
    let message = ChannelMessageSubmission(
      bytesAddress: fixture.base, byteCount: 41,
      handlesAddress: fixture.base + 128, handleCount: 0)
    XCTAssertEqual(
      executor.writeChannel(
        process: 8, object: endB, message: message, key: 2,
        table: &fixture.serverTable, at: 20),
      .success(result0: 41, result1: 0))
    guard let completion = fixture.queue.take() else { return XCTFail("missing completion") }
    XCTAssertEqual(completion.error, 7)
    XCTAssertEqual(completion.detail, 41)
    XCTAssertEqual(completion.result0, 0)
    XCTAssertEqual(fixture.targetOpens, 0)
    XCTAssertTrue(fixture.serverTable.close(endA) { _ in })
    XCTAssertTrue(fixture.serverTable.close(endB) { _ in })
  }

  func testExpiredMatchedResponseIsDiscardedAndTimeoutWins() {
    let fixture = Fixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    fixture.reserveCall(82, callerEnd: endA, deadline: 10)
    fixture.response(82)
    var executor = makeExecutor(fixture)
    let message = ChannelMessageSubmission(
      bytesAddress: fixture.base, byteCount: 32,
      handlesAddress: fixture.base + 128, handleCount: 0)
    XCTAssertEqual(
      executor.writeChannel(
        process: 8, object: endB, message: message, key: 2,
        table: &fixture.serverTable, at: 10),
      .success(result0: 32, result1: 0))
    guard let completion = fixture.queue.take() else { return XCTFail("missing completion") }
    XCTAssertEqual(completion.error, 25)
    XCTAssertEqual(completion.subsystem, 1)
    XCTAssertEqual(completion.result0, 0)
    XCTAssertEqual(executor.backend.writes, 0)
    XCTAssertTrue(fixture.serverTable.close(endA) { _ in })
    XCTAssertTrue(fixture.serverTable.close(endB) { _ in })
  }
  func testMatchedResponseCostDoesNotGrowAtScale() {
    func nanoseconds() -> UInt64 {
      var ts = timespec()
      clock_gettime(CLOCK_MONOTONIC, &ts)
      return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
    }
    let fixture = Fixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    var executor = makeExecutor(fixture)
    let iterations = 1000
    let batch = 100
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = nanoseconds()
    for iteration in 0..<iterations {
      let transaction = UInt64(iteration + 1000)
      fixture.reserveCall(transaction, callerEnd: endA)
      fixture.response(transaction)
      let message = ChannelMessageSubmission(
        bytesAddress: fixture.base, byteCount: 32,
        handlesAddress: fixture.base + 128, handleCount: 0)
      if executor.writeChannel(
        process: 8, object: endB, message: message, key: 2,
        table: &fixture.serverTable, at: UInt64(iteration + 1))
        != .success(result0: 32, result1: 0)
      { failures &+= 1 }
      guard let completion = fixture.queue.take() else {
        failures &+= 1
        continue
      }
      if completion.error != 0 || completion.result0 != 32 || fixture.calls.count != 0 {
        failures &+= 1
      }
      if (iteration + 1) % batch == 0 {
        let end = nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    if let (first, last) = steadyEnds(batchTimes) {
      print("matched Channel.call response: \(Double(last) / Double(batch)) ns per operation")
      print("matched response batch times (ns per \(batch)): \(batchTimes)")
      XCTAssertLessThanOrEqual(last, first * 3)
    }
    XCTAssertTrue(fixture.serverTable.close(endA) { _ in })
    XCTAssertTrue(fixture.serverTable.close(endB) { _ in })
  }

}
