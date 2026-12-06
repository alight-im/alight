import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

/// One real channel pair in pinned host storage. The harness deliberately
/// uses the production bounded queue rather than recording bytes in a mock:
/// the transport test proves encoding, endpoint selection, backpressure and
/// exact decode together.
private final class ExceptionPairFixture {
  let koids = KoidSource()
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  let slots: Int
  let lengths: UnsafeMutableBufferPointer<ChannelSize>
  let payload: UnsafeMutableRawBufferPointer
  let grants: UnsafeMutableBufferPointer<ObjectGrant>
  let scratch: UnsafeMutableRawBufferPointer
  let output = UnsafeMutableRawBufferPointer.allocate(byteCount: 65_536, alignment: 8)
  var table: HandleTable
  var pair: ChannelPair
  var notified: [UInt64] = []

  init(slots: Int = 2, payloadBytesPerDirection: Int = 64 * 1024) {
    self.slots = slots
    for index in 0..<3 {
      (heads + index).initialize(
        to: ObjectHeader(
          source: koids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
    }
    table = HandleTable(storage: cells, salt: 12)!
    lengths = .allocate(capacity: 2 * slots)
    lengths.initialize(repeating: ChannelSize())
    payload = .allocate(byteCount: 2 * payloadBytesPerDirection, alignment: 4096)
    grants = .allocate(capacity: 2 * slots * 64)
    scratch = .allocate(byteCount: 16 * 1024, alignment: 8)
    let lengths = self.lengths
    let payload = self.payload
    let grants = self.grants
    func queue(_ index: Int) -> ChannelQueue {
      let first = index * slots
      let byteFirst = index * payloadBytesPerDirection
      return ChannelQueue(
        lengths: .init(rebasing: lengths[first..<first + slots]),
        bytes: .init(rebasing: payload[byteFirst..<byteFirst + payloadBytesPerDirection]),
        grants: .init(start: grants.baseAddress! + first * 64, count: slots * 64))!
    }
    pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: queue(0), toB: queue(1))!
  }

  deinit {
    pair.close(.a, retire: { _ in }, notify: { _ in })
    pair.close(.b, retire: { _ in }, notify: { _ in })
    table.drain { _ in }
    for index in 0..<3 { _ = (heads + index).pointee.release() }
    heads.deinitialize(count: 3)
    heads.deallocate()
    cells.deinitialize()
    cells.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
    grants.deallocate()
    scratch.deallocate()
    output.deallocate()
  }

  var endA: UnsafePointer<ObjectHeader> { .init(heads) }
  var endB: UnsafePointer<ObjectHeader> { .init(heads + 1) }
  var foreign: UnsafePointer<ObjectHeader> { .init(heads + 2) }

  func notify(_ header: UnsafePointer<ObjectHeader>) {
    notified.append(header.pointee.koid)
  }

  @discardableResult
  func offer(
    _ message: borrowing ExceptionMessage, exchange: UInt64 = 77,
    lane: ExceptionDestination = .process(processKoid: 44), handler: UnsafePointer<ObjectHeader>? = nil,
    scratch: UnsafeMutableRawBufferPointer? = nil
  ) -> Bool {
    writeExceptionOffer(
      message, exchange: exchange, lane: lane, to: handler ?? endA,
      pair: &pair, table: &table, scratch: scratch ?? self.scratch, notify: notify)
  }

  @discardableResult
  func receive(at end: ChannelEnd) -> ChannelStatus {
    var size = ChannelSize()
    let names = UnsafeMutableBufferPointer<UInt64>(start: nil, count: 0)
    return pair.receive(
      at: end, into: output, names: names, table: &table, size: &size, notify: notify)
  }

  func makeMessage(
    registers: UnsafeBufferPointer<UInt64>, backtrace: UnsafeBufferPointer<UInt64>
  ) -> ExceptionMessage? {
    ExceptionMessage(
      cause: .tagCheck, threadKoid: 33, processKoid: 44, faultingAddress: 0x5140,
      registers: registers, backtrace: backtrace)
  }
}


private struct DeadCopy: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? { fatalError() }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { fatalError() }
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool { fatalError() }
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool { fatalError() }
}

private struct DeadWord: PinnedWaitWord {
  var physical: WaitAddress { fatalError() }
  func load() -> UInt64? { fatalError() }
}

/// The smallest conforming machine needed to prove that a composition of
/// `ExceptionChannelMachine` receives the production `offerException` witness
/// rather than having to restate it. Every unrelated machine hook fatal-errors:
/// the test exercises only exception transport.
private final class OfferMachine: ExceptionChannelMachine {
  typealias Copy = DeadCopy
  typealias Word = DeadWord

  let fixture: ExceptionPairFixture
  init(fixture: ExceptionPairFixture) { self.fixture = fixture }

  var copy: DeadCopy { DeadCopy() }
  var userRange: Range<UInt64> { 0..<0x8000 }
  var cpuSlot: Int { 0 }
  var threadSlot: Int { 0 }
  var exceptionScratch: UnsafeMutableRawBufferPointer { fixture.scratch }

  func withExceptionChannel<R>(
    _ handler: UnsafePointer<ObjectHeader>,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) -> R
  ) -> R? {
    guard handler == fixture.endA || handler == fixture.endB else { return nil }
    return body(&fixture.pair, &fixture.table, fixture.notify)
  }

  func recordCrash(_ message: borrowing ExceptionMessage) { fatalError() }
  func sendCrashReport(
    _ message: borrowing ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool { fatalError() }

  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (DeadWord) -> R) -> R? { fatalError() }
  func critical<R>(_ body: () -> R) -> R { body() }
  func monotonic() -> UInt64 { fatalError() }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { fatalError() }
  func schedule(_ event: AddressChange, deadline: UInt64) { fatalError() }
  func park(_ ticket: SleepTicket) -> WaitEnd { fatalError() }
  func destroy(_ header: UnsafePointer<ObjectHeader>) { fatalError() }
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome { fatalError() }
  func lastHandleClosed(koid: UInt64, kind: UInt32) { fatalError() }
  func invalidated(process: UInt64, name: UInt64) { fatalError() }
  func signalsChanged(_ object: UnsafePointer<ObjectHeader>) { fatalError() }
  func kick(process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func exitCurrentThread(code: Int64) { fatalError() }
  func terminated(process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation { fatalError() }
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) { fatalError() }
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult { fatalError() }
}

final class ExceptionOfferTests: XCTestCase {

  func testMachineCompositionReceivesTheDefaultOfferTransport() throws {
    let fixture = ExceptionPairFixture()
    let machine = OfferMachine(fixture: fixture)
    let registerStorage: [UInt64] = [9]
    try registerStorage.withUnsafeBufferPointer { registers in
      let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: empty))
      XCTAssertTrue(machine.offerException(message, exchange: 91, lane: .process(processKoid: 44), to: fixture.endA))
      XCTAssertNotNil(fixture.pair.peek(at: .a))
      XCTAssertNil(fixture.pair.peek(at: .b))
      XCTAssertEqual(fixture.receive(at: .a), .ok)
      XCTAssertTrue(machine.offerException(message, exchange: 92, lane: .process(processKoid: 44), to: fixture.endB))
      XCTAssertNotNil(fixture.pair.peek(at: .b))
      XCTAssertFalse(machine.offerException(message, exchange: 93, lane: .process(processKoid: 44), to: fixture.foreign))
    }
  }

  func testOfferIsCanonicalWireEventOnTheHandlerChannel() throws {
    let fixture = ExceptionPairFixture()
    let registerStorage: [UInt64] = [0x100, 0x200, 0x300, 0x400]
    let backtraceStorage: [UInt64] = [0x5000, 0x6000]
    try registerStorage.withUnsafeBufferPointer { registers in
      try backtraceStorage.withUnsafeBufferPointer { backtrace in
        let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: backtrace))
        XCTAssertTrue(fixture.offer(message, exchange: 0x1122_3344))

        let size = try XCTUnwrap(fixture.pair.peek(at: .a))
        XCTAssertEqual(size.handles, 0)
        XCTAssertEqual(size.bytes, try XCTUnwrap(exceptionWireByteCount(registers: 4, backtrace: 2)))
        XCTAssertEqual(fixture.receive(at: .a), .ok)
        let bytes = UnsafeRawBufferPointer(start: fixture.output.baseAddress, count: size.bytes)
        let decoded = try XCTUnwrap(decodeExceptionMessage(bytes: bytes))
        XCTAssertEqual(decoded.exchange, 0x1122_3344)
        XCTAssertEqual(decoded.cause, .tagCheck)
        XCTAssertEqual(decoded.lane, .process(processKoid: 44))
        XCTAssertEqual(decoded.threadKoid, 33)
        XCTAssertEqual(decoded.processKoid, 44)
        XCTAssertEqual(decoded.faultingAddress, 0x5140)
        XCTAssertEqual(decoded.registers.count, 4)
        XCTAssertEqual(decoded.registers.word(at: 0), 0x100)
        XCTAssertEqual(decoded.registers.word(at: 3), 0x400)
        XCTAssertEqual(decoded.backtrace.count, 2)
        XCTAssertEqual(decoded.backtrace.word(at: 0), 0x5000)
        XCTAssertEqual(decoded.backtrace.word(at: 1), 0x6000)
      }
    }
    XCTAssertEqual(fixture.notified, [fixture.endA.pointee.koid, fixture.endA.pointee.koid])
  }

  func testMalformedForeignOrOversizedOffersConsumeNothing() throws {
    let fixture = ExceptionPairFixture()
    let registerStorage: [UInt64] = [1]
    try registerStorage.withUnsafeBufferPointer { registers in
      let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: empty))

      XCTAssertFalse(fixture.offer(message, handler: fixture.foreign))
      XCTAssertNil(fixture.pair.peek(at: .a))
      XCTAssertNil(fixture.pair.peek(at: .b))

      let tiny = UnsafeMutableRawBufferPointer.allocate(byteCount: 8, alignment: 8)
      defer { tiny.deallocate() }
      XCTAssertFalse(fixture.offer(message, scratch: tiny))
      XCTAssertNil(fixture.pair.peek(at: .a))
      XCTAssertNil(fixture.pair.peek(at: .b))

      XCTAssertFalse(fixture.offer(message, exchange: 0))
      XCTAssertNil(fixture.pair.peek(at: .a))
      XCTAssertNil(fixture.pair.peek(at: .b))
    }
  }

  func testBackpressureAndPeerCloseMoveRoutingToTheNextLane() throws {
    let fixture = ExceptionPairFixture(slots: 2, payloadBytesPerDirection: 1024)
    let registerStorage: [UInt64] = [1]
    try registerStorage.withUnsafeBufferPointer { registers in
      let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: empty))
      XCTAssertTrue(fixture.offer(message, exchange: 1))
      XCTAssertTrue(fixture.offer(message, exchange: 2))
      XCTAssertFalse(fixture.offer(message, exchange: 3))
      XCTAssertEqual(fixture.pair.peek(at: .a)?.bytes, try XCTUnwrap(exceptionWireByteCount(registers: 1, backtrace: 0)))
      XCTAssertEqual(fixture.receive(at: .a), .ok)
      XCTAssertEqual(fixture.receive(at: .a), .ok)
    }

    fixture.pair.close(.b, retire: { _ in XCTFail("fixture owns a reference") }, notify: { _ in })
    try registerStorage.withUnsafeBufferPointer { registers in
      let empty = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
      let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: empty))
      XCTAssertFalse(fixture.offer(message, exchange: 4))
    }
  }
}

/// Population scaling for the production kernel-event write. The measured
/// round trip always drains one FIFO message, so occupancy is constant: what
/// changes is only the amount of unrelated history already in the bounded
/// queue. An implementation that scans or compacts that history fails the
/// comparison immediately.
final class ExceptionOfferBenchmarks: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(population: Int) throws -> Double {
    let fixture = ExceptionPairFixture(slots: 2048, payloadBytesPerDirection: 256 * 1024)
    let filler = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
    defer { filler.deallocate() }
    let emptyNames = UnsafeBufferPointer<UInt64>(start: nil, count: 0)
    for _ in 0..<population {
      let written = fixture.pair.send(
        from: .b, UnsafeRawBufferPointer(filler), names: emptyNames, table: &fixture.table,
        invalidate: { _ in }, retire: { _ in }, notify: { _ in })
      guard written == .ok else {
        XCTFail("population fill hit backpressure")
        return .infinity
      }
    }

    let registerStorage: [UInt64] = [1, 2, 3, 4]
    let backtraceStorage: [UInt64] = [5, 6]
    return try registerStorage.withUnsafeBufferPointer { registers in
      try backtraceStorage.withUnsafeBufferPointer { backtrace in
        let message = try XCTUnwrap(fixture.makeMessage(registers: registers, backtrace: backtrace))
        let batches = 16
        let rounds = 400
        var best = UInt64.max
        for _ in 0..<batches {
          let start = Self.nanoseconds()
          for index in 0..<rounds {
            guard fixture.offer(message, exchange: UInt64(index + 1)) else {
              XCTFail("measured offer hit backpressure")
              return .infinity
            }
            guard fixture.receive(at: .a) == .ok else {
              XCTFail("measured drain failed")
              return .infinity
            }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        return Double(best) / Double(rounds)
      }
    }
  }

  func testOfferCostDoesNotGrowWithUnreadChannelHistory() throws {
    let small = try measure(population: 1)
    let large = try measure(population: 1000)
    print("exception offer round trip: \(small) ns at 1 queued, \(large) ns at 1000")
    XCTAssertLessThan(large, small * 4)
  }
}
