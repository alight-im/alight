import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

struct CallTestMemory: RingSubmissionMemory {
  let memory: UnsafeMutableRawBufferPointer

  private func slice(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer? {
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

struct CallTestTransfers: ChannelPageTransfers {
  var pageSize: UInt64 = 4096
  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    .invalidUser
  }
  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool { false }
  mutating func releaseCopyOnWrite(_ token: UInt64) {}
}

final class CallTestEvents: RingChannelEvents {
  func invalidateHandle(_ name: UInt64) {}
  func retireObject(_ header: UnsafePointer<ObjectHeader>) {}
  func notifyChannel(_ header: UnsafePointer<ObjectHeader>) {}
}

final class CallTestWake: RingChannelCallWake {
  var wakes: [UInt64] = []
  func wakeOne(port: UInt64) { wakes.append(port) }
}

final class RingCallFixture: RingChannelCallLookup {
  let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 4)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 256)
  let transferSlots = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 6)
  let transactionSlots = UnsafeMutableBufferPointer<ServiceTransactionSlot>.allocate(capacity: 1)
  let callSlots = UnsafeMutableBufferPointer<ChannelCallSlot>.allocate(capacity: 1)
  let portSlots = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
  let scratch = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
  let userMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  var pair: ChannelPair
  var table: HandleTable
  var calls: ChannelCallTable
  var queue: CompletionPort
  var finished = false

  init() {
    let ids = KoidSource()
    for i in 0..<2 {
      (headers + i).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: 1, kind: TarwinKind.channel,
          maximumRights: TarwinRights.defaultCreated)!)
    }
    lengths.initialize(repeating: ChannelSize())
    transferSlots.initialize(repeating: 0)
    transactionSlots.initialize(repeating: ServiceTransactionSlot())
    callSlots.initialize(repeating: ChannelCallSlot())
    portSlots.initialize(repeating: PortSlot())
    userMemory.initializeMemory(as: UInt8.self, repeating: 0)
    table = HandleTable(storage: cells, salt: 3)!
    calls = ChannelCallTable(transactions: transactionSlots, calls: callSlots)!
    queue = CompletionPort(storage: portSlots)!
    let toA = ChannelQueue(
      lengths: .init(start: lengths.baseAddress!, count: 2),
      bytes: .init(start: payload.baseAddress!, count: 2048),
      grants: .init(start: grants.baseAddress!, count: 128),
      transfers: .init(start: transferSlots.baseAddress!, count: 2))!
    let toB = ChannelQueue(
      lengths: .init(start: lengths.baseAddress! + 2, count: 2),
      bytes: .init(start: payload.baseAddress! + 2048, count: 2048),
      grants: .init(start: grants.baseAddress! + 128, count: 128),
      transfers: .init(start: transferSlots.baseAddress! + 2, count: 2))!
    pair = ChannelPair(a: headers, b: headers + 1, toA: consume toA, toB: consume toB)!
  }

  func install(_ index: Int) -> UInt64 {
    guard case .installed(let name) = table.install(.init(headers + index), rights: TarwinRights.defaultCreated)
    else { fatalError() }
    return name
  }

  var userBase: UInt64 { UInt64(UInt(bitPattern: userMemory.baseAddress!)) }

  func word(_ value: UInt64, at offset: Int) {
    userMemory.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt64.self).pointee = value
  }

  func request(transaction: UInt64, flags: UInt32 = 0, at offset: Int = 0) {
    word(transaction, at: offset)
    word(0x1122, at: offset + 8)
    userMemory.baseAddress!.advanced(by: offset + 16).assumingMemoryBound(to: UInt32.self).pointee = flags
    userMemory.baseAddress!.advanced(by: offset + 20).assumingMemoryBound(to: UInt32.self).pointee = 202610
  }

  func parameters(
    requestOffset: Int = 0, responseOffset: Int = 1024, at offset: Int = 512
  ) -> UInt64 {
    let values: [UInt64] = [
      userBase + UInt64(requestOffset), 24, 0, 0,
      userBase + UInt64(responseOffset), 128, 0, 0,
    ]
    for (index, value) in values.enumerated() { word(value, at: offset + index * 8) }
    return userBase + UInt64(offset)
  }

  func withChannelCall<Value>(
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

  func fillQueue() {
    let empty = UnsafeRawBufferPointer(start: nil, count: 0)
    let names = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    for _ in 0..<2 {
      XCTAssertEqual(
        pair.send(
          from: .a, empty, names: names, table: &table,
          invalidate: { _ in }, retire: { _ in }, notify: { _ in }),
        .ok)
    }
  }

  func finish() {
    guard !finished else { return }
    finished = true
    pair.close(.a, retire: { _ in }, notify: { _ in })
    pair.close(.b, retire: { _ in }, notify: { _ in })
    table.drain { _ in }
    for i in 0..<2 { XCTAssertEqual((headers + i).pointee.release(), .destroy) }
    headers.deinitialize(count: 2)
    headers.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    grants.deallocate()
    transferSlots.deinitialize()
    transferSlots.deallocate()
    cells.deinitialize()
    cells.deallocate()
    transactionSlots.deinitialize()
    transactionSlots.deallocate()
    callSlots.deinitialize()
    callSlots.deallocate()
    portSlots.deinitialize()
    portSlots.deallocate()
    scratch.deallocate()
    userMemory.deallocate()
  }

  deinit { finish() }
}

typealias CallExecutor = RingChannelCallExecutor<
  RingCallFixture, CallTestMemory, CallTestTransfers, CallTestEvents, CallTestWake
>

func makeCallExecutor(_ fixture: RingCallFixture) -> CallExecutor {
  CallExecutor(
    lookup: fixture, memory: CallTestMemory(memory: fixture.userMemory),
    transfers: CallTestTransfers(), events: CallTestEvents(), wake: CallTestWake(),
    handleScratch: fixture.scratch)!
}

final class RingChannelCallExecutorTests: XCTestCase {
  func testSuccessfulCallReservesServiceCompletionBeforeWritingRequest() {
    let fixture = RingCallFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    var executor = makeCallExecutor(fixture)
    fixture.request(transaction: 77)
    let block = fixture.parameters()

    XCTAssertEqual(
      executor.callChannel(
        process: 9, object: endA, parameterBlock: block, deadline: .max,
        key: 55, table: &fixture.table, at: 10, port: 70, queue: &fixture.queue),
      .submitted)
    XCTAssertEqual(fixture.calls.count, 1)
    XCTAssertEqual(fixture.queue.available, 0)
    XCTAssertEqual(fixture.pair.peek(at: .b)?.bytes, 24)
    XCTAssertEqual(executor.wake.wakes, [])
  }

  func testRejectedServiceRequestDoesNotReserveOrWrite() {
    let fixture = RingCallFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    var executor = makeCallExecutor(fixture)
    fixture.request(transaction: 77, flags: 1)
    let block = fixture.parameters()

    XCTAssertEqual(
      executor.callChannel(
        process: 9, object: endA, parameterBlock: block, deadline: .max,
        key: 55, table: &fixture.table, at: 10, port: 70, queue: &fixture.queue),
      .failure(1))
    XCTAssertEqual(fixture.calls.count, 0)
    XCTAssertNil(fixture.pair.peek(at: .b))
    XCTAssertEqual(fixture.queue.available, 0)
  }

  func testFullRequestChannelCompletesOwnedCallAndWakesPortWorkPool() {
    let fixture = RingCallFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    var executor = makeCallExecutor(fixture)
    fixture.fillQueue()
    fixture.request(transaction: 78)
    let block = fixture.parameters()

    XCTAssertEqual(
      executor.callChannel(
        process: 9, object: endA, parameterBlock: block, deadline: .max,
        key: 55, table: &fixture.table, at: 10, port: 70, queue: &fixture.queue),
      .submitted)
    XCTAssertEqual(fixture.calls.count, 0)
    XCTAssertEqual(executor.wake.wakes, [70])
    guard let completion = fixture.queue.take() else { return XCTFail("missing completion") }
    XCTAssertEqual(completion.key, 55)
    XCTAssertEqual(completion.kind, 10)
    XCTAssertEqual(completion.error, 24)
    XCTAssertEqual(completion.subsystem, 1)
    XCTAssertEqual(completion.errorFlags, 4)
    XCTAssertEqual(
      validateChannelCallCompletion(completion),
      .failure(ServiceWireError(code: 24, subsystem: 1, flags: 4, detail: 0), neededHandles: 0))
  }


  func testRingCallSubmissionCostDoesNotGrowAtScale() {
    func nanoseconds() -> UInt64 {
      var ts = timespec()
      clock_gettime(CLOCK_MONOTONIC, &ts)
      return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
    }
    let fixture = RingCallFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    var executor = makeCallExecutor(fixture)
    fixture.fillQueue()
    fixture.request(transaction: 90)
    let block = fixture.parameters()
    let iterations = 2000
    let batch = 100
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = nanoseconds()
    for iteration in 0..<iterations {
      if executor.callChannel(
        process: 9, object: endA, parameterBlock: block, deadline: .max,
        key: UInt64(iteration + 1), table: &fixture.table, at: UInt64(iteration),
        port: 70, queue: &fixture.queue) != .submitted
      { failures &+= 1 }
      guard let completion = fixture.queue.take() else {
        failures &+= 1
        continue
      }
      if completion.error != 24 || fixture.calls.count != 0 { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    if let (first, last) = steadyEnds(batchTimes) {
      print("ring Channel.call synchronous failure: \(Double(last) / Double(batch)) ns per operation")
      print("ring Channel.call batch times (ns per \(batch)): \(batchTimes)")
      XCTAssertLessThanOrEqual(last, first * 3)
    }
  }

  func testFullFixedCallTableAppliesRingCapacityBackpressure() {
    let fixture = RingCallFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    var executor = makeCallExecutor(fixture)
    fixture.request(transaction: 79)
    let block = fixture.parameters()
    XCTAssertEqual(
      executor.callChannel(
        process: 9, object: endA, parameterBlock: block, deadline: .max,
        key: 55, table: &fixture.table, at: 10, port: 70, queue: &fixture.queue),
      .submitted)

    fixture.request(transaction: 80)
    XCTAssertEqual(
      executor.callChannel(
        process: 9, object: endA, parameterBlock: block, deadline: .max,
        key: 56, table: &fixture.table, at: 11, port: 70, queue: &fixture.queue),
      .capacity)
    XCTAssertEqual(fixture.calls.count, 1)
    XCTAssertEqual(fixture.queue.available, 0)
  }
}
