import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

private struct WaitWork: PortNotifications {
  var events: [PortQueueEvent] = []
  var wakes: [UInt64] = []
  mutating func portEvent(_ event: PortQueueEvent) { events.append(event) }
  mutating func wakeOne(port: UInt64) { wakes.append(port) }
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

private final class WaitPortFixture: PortNamespace {
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 3)
  let slab = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 8)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
  var table: HandleTable
  var entry: PortObject
  var work = WaitWork()
  var now: UInt64 = 100
  let userRange: Range<UInt64> = 0x4000..<0x4200
  init() {
    let ids = KoidSource()
    for i in headers.indices {
      (headers.baseAddress! + i).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: 4,
          kind: i == 2 ? TarwinKind.event : TarwinKind.port,
          maximumRights: PortObject.initialRights)!)
    }
    slab.initialize(repeating: PortSlot())
    table = HandleTable(storage: cells, salt: 9)!
    entry = PortObject(header: .init(headers.baseAddress!), storage: slab)!
  }
  deinit {
    table.drain { _ in XCTFail() }
    for i in headers.indices { XCTAssertEqual(headers[i].release(), .destroy) }
    headers.deinitialize()
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
    slab.deinitialize()
    slab.deallocate()
  }
  func publishedPort() -> UInt64 {
    var calls = PortCalls(context: self)
    let result = [UInt64(0)].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.portCreate, words: $0)
    }
    XCTAssertEqual(result.status, 0)
    return result.first
  }
  func install(_ index: Int, rights: UInt64) -> UInt64 {
    guard case .installed(let name) = table.install(.init(headers.baseAddress! + index), rights: rights)
    else {
      XCTFail()
      return 0
    }
    return name
  }
  func withNewPort(_ body: (inout PortObject, inout HandleTable) -> CallResult) -> CallResult {
    body(&entry, &table)
  }
  func withPort(
    named: UInt64,
    _ body: (inout PortObject, borrowing HandleTable, inout WaitWork, UInt64) -> CallResult
  ) -> CallResult {
    body(&entry, table, &work, now)
  }
  func readWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }
  func post(key: UInt64 = 7) {
    var packet = PortPacket()
    packet.key = key
    packet.error = 7
    packet.subsystem = 0x1234
    packet.errorFlags = 0xabcd
    packet.detail = 0x1122_3344_5566_7788
    packet.kind = 0
    packet.flags = 0
    packet.result0 = 0xaa
    packet.result1 = 0xbb
    packet.aux = 0xcc
    packet.timestamp = now
    XCTAssertTrue(entry.withQueue(notify: { work.portEvent($0) }, { $0.post(packet) }))
  }
}

private final class WaitOutput: PortWaitUserOutput {
  let userRange: Range<UInt64> = 0x4000..<0x4200
  let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
  var calls = 0
  var permit = true
  deinit { storage.deallocate() }
  func withWritableCompletions(
    _ bytes: Range<UInt64>, _ body: (UnsafeMutableRawBufferPointer) -> CallResult
  ) -> CallResult? {
    calls += 1
    guard permit, bytes.lowerBound == 0x4000, bytes.upperBound <= userRange.upperBound else {
      return nil
    }
    return body(UnsafeMutableRawBufferPointer(rebasing: storage.prefix(Int(bytes.count))))
  }
  func u64(_ offset: Int) -> UInt64 { storage.baseAddress!.load(fromByteOffset: offset, as: UInt64.self) }
  func u32(_ offset: Int) -> UInt32 { storage.baseAddress!.load(fromByteOffset: offset, as: UInt32.self) }
  func u16(_ offset: Int) -> UInt16 { storage.baseAddress!.load(fromByteOffset: offset, as: UInt16.self) }
}

private final class WaitScheduler: PortWaitScheduler {
  struct Ticket: Equatable {
    let port: UInt64
    let deadline: UInt64
  }
  var enrolled: [Ticket] = []
  var parked: [Ticket] = []
  var permit = true
  var end: PortWaitEnd = .woken
  var beforeWake: (() -> Void)?
  func enrollWaiter(on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64) -> Ticket? {
    guard permit else { return nil }
    let ticket = Ticket(port: port.pointee.koid, deadline: deadline)
    enrolled.append(ticket)
    return ticket
  }
  func parkWaiter(_ ticket: Ticket) -> PortWaitEnd {
    parked.append(ticket)
    if end == .woken { beforeWake?() }
    return end
  }
  var passed: [Ticket] = []
  func passWake(_ ticket: Ticket) { passed.append(ticket) }
}

final class PortWaitTests: XCTestCase {
  private func begin(
    _ fixture: WaitPortFixture, _ output: WaitOutput, _ scheduler: WaitScheduler,
    _ words: [UInt64]
  ) -> PortWaitBegin<WaitScheduler.Ticket> {
    var space = fixture
    var memory = output
    var scheduler = scheduler
    return words.withUnsafeBufferPointer {
      SplitPortWaitCalls.begin(space: &space, memory: &memory, scheduler: &scheduler, words: $0)
    }
  }

  func testValidationAndAuthority() {
    let f = WaitPortFixture()
    let out = WaitOutput()
    let scheduler = WaitScheduler()
    let name = f.publishedPort()
    for words in [
      [name, 0x4000, 0, 0],
      [name, 0x4001, 1, 0],
      [name, 0x3000, 1, 0],
      [name, 0x4100, 5, 0],
    ] {
      guard case .completed(let result) = begin(f, out, scheduler, words) else {
        return XCTFail()
      }
      XCTAssertEqual(result.code, 1)
    }
    XCTAssertEqual(out.calls, 0)
    let other = f.install(1, rights: 1 << 7)
    let wrong = f.install(2, rights: 1 << 7)
    let denied = f.install(0, rights: 0)
    for (handle, code): (UInt64, UInt32) in [(0, 2), (other, 2), (wrong, 3), (denied, 4)] {
      guard case .completed(let result) = begin(f, out, scheduler, [handle, 0x4000, 1, 0]) else {
        return XCTFail()
      }
      XCTAssertEqual(result.code, code)
    }
  }

  func testHandleAuthorityPrecedesUserOutputPinning() {
    let f = WaitPortFixture()
    let out = WaitOutput()
    let scheduler = WaitScheduler()
    let name = f.publishedPort()
    let other = f.install(1, rights: 1 << 7)
    let wrong = f.install(2, rights: 1 << 7)
    let denied = f.install(0, rights: 0)
    out.permit = false
    for (handle, code): (UInt64, UInt32) in [(0, 2), (other, 2), (wrong, 3), (denied, 4)] {
      guard case .completed(let result) = begin(f, out, scheduler, [handle, 0x4000, 1, 0]) else {
        return XCTFail()
      }
      XCTAssertEqual(result.code, code)
    }
    XCTAssertEqual(out.calls, 0, "unauthorized waits reached the user-memory pin")
    guard case .completed(let fault) = begin(f, out, scheduler, [name, 0x4000, 1, 0]) else {
      return XCTFail()
    }
    XCTAssertEqual(fault.code, 1)
    XCTAssertEqual(out.calls, 1)
  }

  func testPollTimeoutAndDequeueSerialization() {
    let f = WaitPortFixture()
    let out = WaitOutput()
    let scheduler = WaitScheduler()
    let name = f.publishedPort()
    guard case .completed(let empty) = begin(f, out, scheduler, [name, 0x4000, 1, 0]) else {
      return XCTFail()
    }
    XCTAssertEqual(empty.code, 25)
    XCTAssertEqual(empty.first, 0)
    f.post(key: 77)
    guard case .completed(let result) = begin(f, out, scheduler, [name, 0x4000, 1, 0]) else {
      return XCTFail()
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 1)
    XCTAssertEqual(out.u64(0), 77)
    XCTAssertEqual(out.u32(8), 7)
    XCTAssertEqual(out.u16(12), 0x1234)
    XCTAssertEqual(out.u16(14), 0xabcd)
    XCTAssertEqual(out.u64(16), 0x1122_3344_5566_7788)
    XCTAssertEqual(out.u32(24), 0)
    XCTAssertEqual(out.u64(32), 0xaa)
    XCTAssertEqual(out.u64(40), 0xbb)
    XCTAssertEqual(out.u64(48), 0xcc)
    XCTAssertEqual(out.u64(56), f.now)
    XCTAssertEqual(f.headers[0].signals, 0)
    XCTAssertTrue(scheduler.enrolled.isEmpty)
  }

  func testEnrollmentIsInsideEmptyCheckAndSynchronousWaitRetries() {
    let f = WaitPortFixture()
    let out = WaitOutput()
    let scheduler = WaitScheduler()
    let name = f.publishedPort()
    guard case .blocked(let ticket) = begin(f, out, scheduler, [name, 0x4000, 1, .max]) else {
      return XCTFail()
    }
    XCTAssertEqual(ticket.port, f.headers[0].koid)
    scheduler.beforeWake = { f.post(key: 91) }
    var provider = PortWaitCalls(space: f, memory: out, scheduler: scheduler)
    let result = [name, 0x4000, 1, UInt64.max].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.portWait, words: $0)
    }
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 1)
    XCTAssertEqual(out.u64(0), 91)
    XCTAssertEqual(scheduler.parked.count, 1)
    XCTAssertTrue(scheduler.passed.isEmpty)
  }

  /// A waiter woken for a completion that then fails without taking it hands
  /// the wake on, so the completion is not left to sleeping waiters.
  func testAWokenWaiterThatTakesNothingPassesTheWakeOn() {
    let f = WaitPortFixture()
    let out = WaitOutput()
    let scheduler = WaitScheduler()
    let name = f.publishedPort()
    scheduler.beforeWake = {
      f.post(key: 92)
      out.permit = false
    }
    var provider = PortWaitCalls(space: f, memory: out, scheduler: scheduler)
    let result = [name, 0x4000, 1, UInt64.max].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.portWait, words: $0)
    }
    XCTAssertNotEqual(result.status, 0)
    XCTAssertEqual(scheduler.passed, scheduler.parked)
    // The completion is still the port's.
    out.permit = true
    scheduler.beforeWake = nil
    let again = [name, 0x4000, 1, UInt64(0)].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.portWait, words: $0)
    }
    XCTAssertEqual(again.first, 1)
    XCTAssertEqual(out.u64(0), 92)
  }

  func testParkTerminalResultsAndEnrollmentLimit() {
    let f = WaitPortFixture()
    let out = WaitOutput()
    let scheduler = WaitScheduler()
    scheduler.end = .timeout
    let name = f.publishedPort()
    var provider = PortWaitCalls(space: f, memory: out, scheduler: scheduler)
    let timeout = [name, 0x4000, 1, UInt64.max].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.portWait, words: $0)
    }
    XCTAssertEqual(timeout.code, 25)
    scheduler.end = .cancelled
    let cancelled = [name, 0x4000, 1, UInt64.max].withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.portWait, words: $0)
    }
    XCTAssertEqual(cancelled.code, 26)
    scheduler.permit = false
    scheduler.end = .woken
    guard case .completed(let limit) = begin(f, out, scheduler, [name, 0x4000, 1, .max]) else {
      return XCTFail()
    }
    XCTAssertEqual(limit.code, 30)
  }

  func testExpiredAbsoluteDeadlineDoesNotEnroll() {
    let f = WaitPortFixture()
    let out = WaitOutput()
    let scheduler = WaitScheduler()
    let name = f.publishedPort()
    guard case .completed(let result) = begin(f, out, scheduler, [name, 0x4000, 1, 100]) else {
      return XCTFail()
    }
    XCTAssertEqual(result.code, 25)
    XCTAssertTrue(scheduler.enrolled.isEmpty)
  }

  func testRingBoundPortBusy() {
    let f = WaitPortFixture()
    let out = WaitOutput()
    let scheduler = WaitScheduler()
    let memory = SharedMemory(stride: 64)
    defer { withExtendedLifetime(memory) {} }
    XCTAssertTrue(f.entry.bindFreshRing(process: 5, words: memory.view))
    let name = f.publishedPort()
    guard case .completed(let result) = begin(f, out, scheduler, [name, 0x4000, 1, 0]) else {
      return XCTFail()
    }
    XCTAssertEqual(result.code, 22)
  }
}
