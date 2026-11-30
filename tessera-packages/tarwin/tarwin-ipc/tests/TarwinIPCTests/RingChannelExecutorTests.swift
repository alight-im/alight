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

private struct RingTestMemory: RingSubmissionMemory {
  let memory: UnsafeMutableRawBufferPointer

  private func slice(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer? {
    guard count >= 0 else { return nil }
    if count == 0 { return UnsafeMutableRawBufferPointer(start: nil, count: 0) }
    guard let base = memory.baseAddress else { return nil }
    let bottom = UInt64(UInt(bitPattern: base))
    guard address >= bottom, address - bottom <= UInt64(memory.count),
      UInt64(count) <= UInt64(memory.count) - (address - bottom)
    else { return nil }
    return UnsafeMutableRawBufferPointer(start: base + Int(address - bottom), count: count)
  }

  mutating func withReadableBytes<Value>(
    address: UInt64, count: Int,
    _ body: (UnsafeRawBufferPointer) -> Value
  ) -> Value? {
    guard let bytes = slice(address, count) else { return nil }
    return body(UnsafeRawBufferPointer(bytes))
  }

  mutating func withWritableMessage<Value>(
    bytesAddress: UInt64, byteCount: Int,
    handlesAddress: UInt64, handleCount: Int,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> Value
  ) -> Value? {
    guard let bytes = slice(bytesAddress, byteCount),
      let rawHandles = slice(handlesAddress, handleCount * MemoryLayout<UInt64>.stride)
    else { return nil }
    if handleCount != 0 {
      guard handlesAddress & 7 == 0, let handleBase = rawHandles.baseAddress else { return nil }
      let handles = UnsafeMutableBufferPointer(
        start: handleBase.assumingMemoryBound(to: UInt64.self), count: handleCount)
      return body(bytes, handles)
    }
    return body(bytes, UnsafeMutableBufferPointer(start: nil, count: 0))
  }
}

private struct RingTestTransfers: ChannelPageTransfers {
  var pageSize: UInt64 = 4096
  var next: UInt64 = 1
  var captures: [(UInt64, Int)] = []
  var snapshots: [UInt64: [UInt8]] = [:]
  var captureFailure: ChannelCaptureResult?

  mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    captures.append((address, byteCount))
    if let captureFailure { return captureFailure }
    guard let base = UnsafeRawPointer(bitPattern: UInt(address)) else { return .invalidUser }
    let token = next
    next += 1
    snapshots[token] = Array(UnsafeRawBufferPointer(start: base, count: byteCount))
    return .captured(token)
  }
  mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let snapshot = snapshots[token], snapshot.count >= byteCount else { return false }
    for i in 0..<byteCount { output[i] = snapshot[i] }
    return true
  }
  mutating func releaseCopyOnWrite(_ token: UInt64) {
    XCTAssertNotNil(snapshots.removeValue(forKey: token))
  }
}

private final class RingTestEvents: RingChannelEvents {
  var invalidated: [UInt64] = []
  var retired: [UInt64] = []
  var notified: [UInt64] = []
  func invalidateHandle(_ name: UInt64) { invalidated.append(name) }
  func retireObject(_ header: UnsafePointer<ObjectHeader>) { retired.append(header.pointee.koid) }
  func notifyChannel(_ header: UnsafePointer<ObjectHeader>) { notified.append(header.pointee.koid) }
}

private struct RingUnsupportedCalls: PortRingCallBackend {
  mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    .failure(10)
  }
}

private final class RingChannelFixture: RingChannelLookup {
  let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
  let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 4)
  let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 40 * 1024, alignment: 16)
  let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 256)
  let transferSlots = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 10)
  let scratch = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 64)
  let userMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 70 * 1024, alignment: 4096)
  var pair: ChannelPair
  var table: HandleTable
  var finished = false

  init() {
    let ids = KoidSource()
    for i in 0..<2 {
      (headers + i).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: 1, kind: TarwinKind.channel,
          maximumRights: TarwinRights.defaultCreated)!)
    }
    (headers + 2).initialize(
      to: ObjectHeader(
        source: ids, ownerJob: 1, kind: TarwinKind.event,
        maximumRights: TarwinRights.defaultCreated)!)
    lengths.initialize(repeating: ChannelSize())
    transferSlots.initialize(repeating: 0)
    userMemory.initializeMemory(as: UInt8.self, repeating: 0)
    table = HandleTable(storage: cells, salt: 11)!
    let toA = ChannelQueue(
      lengths: .init(start: lengths.baseAddress!, count: 2),
      bytes: .init(start: payload.baseAddress!, count: 20 * 1024),
      grants: .init(start: grants.baseAddress!, count: 128),
      transfers: .init(start: transferSlots.baseAddress!, count: 2))!
    let toB = ChannelQueue(
      lengths: .init(start: lengths.baseAddress! + 2, count: 2),
      bytes: .init(start: payload.baseAddress! + 20 * 1024, count: 20 * 1024),
      grants: .init(start: grants.baseAddress! + 128, count: 128),
      transfers: .init(start: transferSlots.baseAddress! + 2, count: 2))!
    pair = ChannelPair(a: headers, b: headers + 1, toA: consume toA, toB: consume toB)!
  }

  func install(_ index: Int, rights: UInt64 = TarwinRights.defaultCreated) -> UInt64 {
    guard case .installed(let name) = table.install(.init(headers + index), rights: rights)
    else { fatalError() }
    return name
  }

  func finish() {
    guard !finished else { return }
    finished = true
    pair.close(.a, retire: { _ in }, notify: { _ in })
    pair.close(.b, retire: { _ in }, notify: { _ in })
    table.drain { _ in }
    for i in 0..<3 { XCTAssertEqual((headers + i).pointee.release(), .destroy) }
    headers.deinitialize(count: 3)
    headers.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    grants.deallocate()
    transferSlots.deinitialize()
    transferSlots.deallocate()
    cells.deinitialize()
    cells.deallocate()
    scratch.deallocate()
    userMemory.deallocate()
  }

  deinit { finish() }

  var userBase: UInt64 { UInt64(UInt(bitPattern: userMemory.baseAddress!)) }

  func writeUserBytes(_ bytes: [UInt8], at offset: Int) {
    for (i, byte) in bytes.enumerated() { userMemory[offset + i] = byte }
  }
  func writeUserWord(_ word: UInt64, at offset: Int) {
    userMemory.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt64.self).pointee = word
  }
  func userWord(at offset: Int) -> UInt64 {
    userMemory.baseAddress!.advanced(by: offset).assumingMemoryBound(to: UInt64.self).pointee
  }

  func withChannel<Value>(
    process: UInt64, object: UInt64, right: UInt64, table: inout HandleTable,
    _ body: (inout ChannelPair, ChannelEnd, inout HandleTable) -> Value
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
      let value = body(&pair, end, &table)
      grant.drop { _ in }
      return .value(value)
    }
  }
}

private typealias RingTestExecutor = RingChannelExecutor<
  RingChannelFixture, RingTestMemory, RingTestTransfers, RingTestEvents, RingUnsupportedCalls
>

private func makeExecutor(_ fixture: RingChannelFixture) -> RingTestExecutor {
  RingTestExecutor(
    lookup: fixture,
    memory: RingTestMemory(memory: fixture.userMemory),
    transfers: RingTestTransfers(), events: RingTestEvents(), calls: RingUnsupportedCalls(),
    handleScratch: fixture.scratch)!
}

final class RingChannelExecutorTests: XCTestCase {
  func testRingWriteAndReadMoveBytesAndOneHandleExactlyOnce() {
    let fixture = RingChannelFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    let object = fixture.install(2, rights: TarwinRights.transfer)
    var executor = makeExecutor(fixture)
    fixture.writeUserBytes([9, 8, 7], at: 0)
    fixture.writeUserWord(object, at: 64)
    let write = ChannelMessageSubmission(
      bytesAddress: fixture.userBase, byteCount: 3,
      handlesAddress: fixture.userBase + 64, handleCount: 1)
    XCTAssertEqual(
      executor.writeChannel(process: 1, object: endA, message: write, key: 1, table: &fixture.table, at: 0),
      .success(result0: 3, result1: 1))
    XCTAssertEqual(executor.events.invalidated, [object])

    let read = ChannelMessageSubmission(
      bytesAddress: fixture.userBase + 128, byteCount: 8,
      handlesAddress: fixture.userBase + 192, handleCount: 1)
    XCTAssertEqual(
      executor.readChannel(process: 1, object: endB, message: read, key: 2, table: &fixture.table, at: 1),
      .success(result0: 3, result1: 1))
    XCTAssertEqual(Array(fixture.userMemory[128..<131]), [9, 8, 7])
    let moved = fixture.userWord(at: 192)
    XCTAssertNotEqual(moved, 0)
    XCTAssertNotEqual(moved, object)
    XCTAssertTrue(fixture.table.close(moved) { _ in })
    XCTAssertTrue(fixture.table.close(endA) { _ in })
    XCTAssertTrue(fixture.table.close(endB) { _ in })
  }

  func testRingBufferTooSmallReportsRequiredSizesAndLeavesMessageQueued() {
    let fixture = RingChannelFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    var executor = makeExecutor(fixture)
    fixture.writeUserBytes([1, 2, 3, 4, 5], at: 0)
    let write = ChannelMessageSubmission(
      bytesAddress: fixture.userBase, byteCount: 5,
      handlesAddress: fixture.userBase + 64, handleCount: 0)
    XCTAssertEqual(
      executor.writeChannel(process: 1, object: endA, message: write, key: 1, table: &fixture.table, at: 0),
      .success(result0: 5, result1: 0))
    let small = ChannelMessageSubmission(
      bytesAddress: fixture.userBase + 128, byteCount: 4,
      handlesAddress: fixture.userBase + 192, handleCount: 0)
    XCTAssertEqual(
      executor.readChannel(process: 1, object: endB, message: small, key: 2, table: &fixture.table, at: 1),
      .finished(error: 7, result0: 5, result1: 0, aux: 0, detail: 5))
    let enough = ChannelMessageSubmission(
      bytesAddress: fixture.userBase + 128, byteCount: 5,
      handlesAddress: fixture.userBase + 192, handleCount: 0)
    XCTAssertEqual(
      executor.readChannel(process: 1, object: endB, message: enough, key: 3, table: &fixture.table, at: 2),
      .success(result0: 5, result1: 0))
    XCTAssertTrue(fixture.table.close(endA) { _ in })
    XCTAssertTrue(fixture.table.close(endB) { _ in })
  }

  func testRingLargeWriteUsesCopyOnWriteCaptureAndReadReleasesIt() {
    let fixture = RingChannelFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    var executor = makeExecutor(fixture)
    for i in 0..<(16 * 1024) { fixture.userMemory[i] = UInt8(i & 0xff) }
    let write = ChannelMessageSubmission(
      bytesAddress: fixture.userBase, byteCount: 16 * 1024,
      handlesAddress: fixture.userBase + 64, handleCount: 0)
    XCTAssertEqual(
      executor.writeChannel(process: 1, object: endA, message: write, key: 1, table: &fixture.table, at: 0),
      .success(result0: 16 * 1024, result1: 0))
    XCTAssertEqual(executor.transfers.captures.count, 1)
    XCTAssertEqual(executor.transfers.captures.first?.0, fixture.userBase)
    XCTAssertEqual(executor.transfers.captures.first?.1, 16 * 1024)
    // Overwrite the source; a conforming capture must have snapshotted the old bytes.
    fixture.userMemory[0] = 0xaa
    let read = ChannelMessageSubmission(
      bytesAddress: fixture.userBase + 128, byteCount: 16 * 1024,
      handlesAddress: fixture.userBase + 192, handleCount: 0)
    XCTAssertEqual(
      executor.readChannel(process: 1, object: endB, message: read, key: 2, table: &fixture.table, at: 1),
      .success(result0: 16 * 1024, result1: 0))
    XCTAssertEqual(fixture.userMemory[128], 0)
    XCTAssertEqual(fixture.userMemory[129], 1)
    XCTAssertTrue(executor.transfers.snapshots.isEmpty)
    XCTAssertTrue(fixture.table.close(endA) { _ in })
    XCTAssertTrue(fixture.table.close(endB) { _ in })
  }
  func testRingCopyOnWriteUserFaultCompletesInvalidArgument() {
    let fixture = RingChannelFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    var executor = makeExecutor(fixture)
    executor.transfers.captureFailure = .invalidUser
    let write = ChannelMessageSubmission(
      bytesAddress: fixture.userBase, byteCount: 16 * 1024,
      handlesAddress: fixture.userBase + 64, handleCount: 0)
    XCTAssertEqual(
      executor.writeChannel(process: 1, object: endA, message: write, key: 1, table: &fixture.table, at: 0),
      .finished(error: 1, result0: 0, result1: 0, aux: 0, detail: 0))
    XCTAssertEqual(fixture.pair.peek(at: .b), nil)
    XCTAssertTrue(fixture.table.close(endA) { _ in })
  }

  /// Section 10.3 makes a fault in the kernel's user-copy path InvalidArgument,
  /// not OutOfRange. Ring execution has no synchronous return, so the terminal
  /// completion carries that error and a failed read leaves its message queued.
  func testRingUserCopyFaultsCompleteInvalidArgument() {
    let fixture = RingChannelFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    var executor = makeExecutor(fixture)
    let outside = fixture.userBase + UInt64(fixture.userMemory.count) + 4096
    let badWrite = ChannelMessageSubmission(
      bytesAddress: outside, byteCount: 3,
      handlesAddress: fixture.userBase + 64, handleCount: 0)
    XCTAssertEqual(
      executor.writeChannel(process: 1, object: endA, message: badWrite, key: 1, table: &fixture.table, at: 0),
      .finished(error: 1, result0: 0, result1: 0, aux: 0, detail: 0))

    fixture.writeUserBytes([41], at: 0)
    let goodWrite = ChannelMessageSubmission(
      bytesAddress: fixture.userBase, byteCount: 1,
      handlesAddress: fixture.userBase + 64, handleCount: 0)
    XCTAssertEqual(
      executor.writeChannel(process: 1, object: endA, message: goodWrite, key: 2, table: &fixture.table, at: 1),
      .success(result0: 1, result1: 0))
    let badRead = ChannelMessageSubmission(
      bytesAddress: outside, byteCount: 1,
      handlesAddress: fixture.userBase + 192, handleCount: 0)
    XCTAssertEqual(
      executor.readChannel(process: 1, object: endB, message: badRead, key: 3, table: &fixture.table, at: 2),
      .finished(error: 1, result0: 0, result1: 0, aux: 0, detail: 0))
    XCTAssertEqual(fixture.pair.peek(at: .b)?.bytes, 1)
    XCTAssertTrue(fixture.table.close(endA) { _ in })
    XCTAssertTrue(fixture.table.close(endB) { _ in })
  }

  /// A payload fault does not rescue the write's handles: Channel.write moves
  /// a valid transferable list out of the sender even when the write fails,
  /// while a handle without Transfer still makes the whole write fail before
  /// anything moves.
  func testRingWritePayloadFaultConsumesOnlyTransferableHandles() {
    let fixture = RingChannelFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let movable = fixture.install(2, rights: TarwinRights.transfer)
    var executor = makeExecutor(fixture)
    fixture.writeUserWord(movable, at: 64)
    let outside = fixture.userBase + UInt64(fixture.userMemory.count) + 4096
    let write = ChannelMessageSubmission(
      bytesAddress: outside, byteCount: 3,
      handlesAddress: fixture.userBase + 64, handleCount: 1)
    XCTAssertEqual(
      executor.writeChannel(process: 1, object: endA, message: write, key: 1, table: &fixture.table, at: 0),
      .finished(error: 1, result0: 0, result1: 0, aux: 0, detail: 0))
    XCTAssertEqual(executor.events.invalidated, [movable])
    XCTAssertFalse(fixture.table.close(movable) { _ in })
    XCTAssertNil(fixture.pair.peek(at: .b))
    XCTAssertTrue(fixture.table.close(endA) { _ in })
  }

  /// A read's sizes are capacities. Anything past one maximum legal message
  /// is never accessed, so an attacker cannot make the pin's cost or failure
  /// depend on width the transport cannot write.
  func testRingReadClampsWideCapacitiesBeforePinning() {
    let fixture = RingChannelFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    let object = fixture.install(2, rights: TarwinRights.transfer)
    var executor = makeExecutor(fixture)
    fixture.writeUserBytes([41], at: 0)
    fixture.writeUserWord(object, at: 64)
    let write = ChannelMessageSubmission(
      bytesAddress: fixture.userBase, byteCount: 1,
      handlesAddress: fixture.userBase + 64, handleCount: 1)
    XCTAssertEqual(
      executor.writeChannel(process: 1, object: endA, message: write, key: 1, table: &fixture.table, at: 0),
      .success(result0: 1, result1: 1))

    let handles = fixture.userBase + UInt64(fixture.userMemory.count) - 512
    let read = ChannelMessageSubmission(
      bytesAddress: fixture.userBase + 128, byteCount: 100_000,
      handlesAddress: handles, handleCount: 65)
    XCTAssertEqual(
      executor.readChannel(process: 1, object: endB, message: read, key: 2, table: &fixture.table, at: 1),
      .success(result0: 1, result1: 1))
    let moved = fixture.userMemory.baseAddress!
      .advanced(by: fixture.userMemory.count - 512)
      .assumingMemoryBound(to: UInt64.self).pointee
    XCTAssertNotEqual(moved, 0)
    XCTAssertTrue(fixture.table.close(moved) { _ in })
    XCTAssertTrue(fixture.table.close(endA) { _ in })
    XCTAssertTrue(fixture.table.close(endB) { _ in })
  }

  func testRingExecutorWriteReadCostDoesNotGrowAtScale() {
    func nanoseconds() -> UInt64 {
      var ts = timespec()
      clock_gettime(CLOCK_MONOTONIC, &ts)
      return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
    }
    let fixture = RingChannelFixture()
    defer { fixture.finish() }
    let endA = fixture.install(0)
    let endB = fixture.install(1)
    var executor = makeExecutor(fixture)
    fixture.writeUserBytes([1, 2, 3, 4, 5, 6, 7, 8], at: 0)
    let write = ChannelMessageSubmission(
      bytesAddress: fixture.userBase, byteCount: 8,
      handlesAddress: fixture.userBase + 64, handleCount: 0)
    let read = ChannelMessageSubmission(
      bytesAddress: fixture.userBase + 128, byteCount: 8,
      handlesAddress: fixture.userBase + 192, handleCount: 0)
    let iterations = 2000
    let batch = 100
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = nanoseconds()
    for iteration in 0..<iterations {
      if executor.writeChannel(
        process: 1, object: endA, message: write, key: 1, table: &fixture.table, at: UInt64(iteration))
        != .success(result0: 8, result1: 0)
      { failures &+= 1 }
      if executor.readChannel(
        process: 1, object: endB, message: read, key: 2, table: &fixture.table, at: UInt64(iteration))
        != .success(result0: 8, result1: 0)
      { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    if let (first, last) = steadyEnds(batchTimes) {
      print("ring executor write+read: \(Double(last) / Double(batch)) ns per operation")
      print("ring executor batch times (ns per \(batch)): \(batchTimes)")
      XCTAssertLessThanOrEqual(last, first * 3)
    }
    XCTAssertTrue(fixture.table.close(endA) { _ in })
    XCTAssertTrue(fixture.table.close(endB) { _ in })
  }

}
