import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct EnterWork: PortRingWork {
  var captured = 0
  mutating func capture(
    process: UInt64, port: UInt64, record: borrowing RingRecord,
    table: inout HandleTable, at now: UInt64, queue: inout CompletionPort
  ) -> Bool {
    captured += 1
    return true
  }
  mutating func portEvent(_ event: PortQueueEvent) {}
  mutating func wakeOne(port: UInt64) {}
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

private final class EnterScheduler: PortWaitScheduler {
  struct Ticket: Equatable {
    let port: UInt64
    let deadline: UInt64
  }
  var enrolled: [Ticket] = []
  var permit = true
  var end: PortWaitEnd = .woken
  func enrollWaiter(on port: UnsafePointer<ObjectHeader>, deadline: UInt64, now: UInt64) -> Ticket? {
    guard permit else { return nil }
    let ticket = Ticket(port: port.pointee.koid, deadline: deadline)
    enrolled.append(ticket)
    return ticket
  }
  func parkWaiter(_ ticket: Ticket) -> PortWaitEnd { end }
}

private final class EnterFixture: PortEnterCaller, PortNamespace {
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 2)
  let slab = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 8)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  var table: HandleTable
  var entry: PortObject
  var work = EnterWork()
  var scheduler = EnterScheduler()
  var process: UInt64 = 22
  var now: UInt64 = 100

  init() {
    let ids = KoidSource()
    for i in headers.indices {
      (headers.baseAddress! + i).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: 4,
          kind: i == 1 ? TarwinKind.event : TarwinKind.port,
          maximumRights: PortObject.initialRights)!)
    }
    slab.initialize(repeating: PortSlot())
    table = HandleTable(storage: cells, salt: 9)!
    entry = PortObject(header: .init(headers.baseAddress!), storage: slab)!
  }
  deinit {
    table.drain { _ in }
    for i in headers.indices { XCTAssertEqual(headers[i].release(), .destroy) }
    headers.deinitialize()
    headers.deallocate()
    cells.deinitialize()
    cells.deallocate()
    slab.deinitialize()
    slab.deallocate()
  }

  func bindRing(_ memory: SharedMemory) { XCTAssertTrue(entry.bindFreshRing(process: 22, words: memory.view)) }

  func install(_ index: Int, rights: UInt64) -> UInt64 {
    guard case .installed(let name) = table.install(.init(headers.baseAddress! + index), rights: rights)
    else { fatalError() }
    return name
  }

  func post() {
    var packet = PortPacket()
    packet.key = 5
    XCTAssertTrue(entry.withQueue(notify: { _ in }, { $0.post(packet) }))
  }

  func withPort(
    named: UInt64,
    _ body: (inout PortObject, inout HandleTable, UInt64, inout EnterWork, inout EnterScheduler, UInt64) ->
      PortEnterOutcome<EnterScheduler.Ticket>
  ) -> PortEnterOutcome<EnterScheduler.Ticket> {
    body(&entry, &table, process, &work, &scheduler, now)
  }

  // PortNamespace, used only to publish the fixture's port through the real
  // Port.create path.
  func withNewPort(_ body: (inout PortObject, inout HandleTable) -> CallResult) -> CallResult {
    body(&entry, &table)
  }
  func withPort(
    named: UInt64,
    _ body: (inout PortObject, borrowing HandleTable, inout EnterWork, UInt64) -> CallResult
  ) -> CallResult {
    body(&entry, table, &work, now)
  }
  let userRange: Range<UInt64> = 0x4000..<0x4200
  func readWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  func published() -> UInt64 {
    var calls = PortCalls(context: self)
    let result = [UInt64(0)].withUnsafeBufferPointer {
      calls.invoke(number: TarwinCall.portCreate, words: $0)
    }
    XCTAssertEqual(result.status, 0)
    return result.first
  }
  func park(_ ticket: EnterScheduler.Ticket) -> PortWaitEnd { scheduler.parkWaiter(ticket) }

  func invoke(_ calls: inout PortEnterCalls<EnterFixture>, _ words: [UInt64]) -> CallResult {
    words.withUnsafeBufferPointer { calls.invoke(number: TarwinCall.portEnter, words: $0) }
  }
}

final class PortEnterCallsTests: XCTestCase {
  private func fixture() -> (EnterFixture, SharedMemory) {
    let f = EnterFixture()
    let m = SharedMemory(stride: 64)
    f.bindRing(m)
    return (f, m)
  }

  func testValidationAuthorityAndRinglessPorts() {
    let (f, m) = fixture()
    defer { withExtendedLifetime(m) {} }
    var calls = PortEnterCalls(context: f)
    XCTAssertEqual(calls.argumentCount(for: TarwinCall.portEnter), 2)
    XCTAssertNil(calls.argumentCount(for: TarwinCall.portWait))
    XCTAssertEqual(f.invoke(&calls, []).code, 1)
    XCTAssertEqual(f.invoke(&calls, [0]).code, 1)
    let name = f.published()
    XCTAssertEqual(f.invoke(&calls, [0, 0]).code, 2)
    let event = f.install(1, rights: 1 << 7)
    XCTAssertEqual(f.invoke(&calls, [event, 0]).code, 3)
    let narrow = f.install(0, rights: 0)
    XCTAssertEqual(f.invoke(&calls, [narrow, 0]).code, 4)
    // A ring owned by another process cannot be entered.
    f.process = 23
    XCTAssertEqual(f.invoke(&calls, [name, 0]).code, 4)
    f.process = 22
    // A port without a ring is Unsupported.
    let ringless = EnterFixture()
    let plain = ringless.published()
    var plainCalls = PortEnterCalls(context: ringless)
    XCTAssertEqual(ringless.invoke(&plainCalls, [plain, 0]).code, 10)
  }

  func testReadyWhenCompletionsWaitAndTimeoutWhenEmpty() {
    let (f, m) = fixture()
    defer { withExtendedLifetime(m) {} }
    var calls = PortEnterCalls(context: f)
    let name = f.published()
    // Nothing queued: an expired deadline is a Timeout without parking.
    XCTAssertEqual(f.invoke(&calls, [name, 0]).code, 25)
    XCTAssertTrue(f.scheduler.enrolled.isEmpty)
    // A completion in the port makes the entry immediately ready.
    f.post()
    XCTAssertEqual(f.invoke(&calls, [name, 0]).status, 0)
  }

  /// A dedicated polling CPU uses the kernel-owned port reference, not a
  /// user handle. Even before the port is published, one polling turn consumes
  /// a valid submission record and acknowledges it in the shared ring.
  func testDedicatedPollingTurnConsumesWithoutUserHandle() {
    let (f, m) = fixture()
    defer { withExtendedLifetime(m) {} }
    var record = RingRecord()
    record.words[0] = 77
    for index in 0..<16 {
      m.cells[1024 + index].store(record.words[index], ordering: .relaxed)
    }
    m.cells[16].store(1, ordering: .releasing)
    XCTAssertEqual(
      f.entry.pollRing(process: 22, table: &f.table, now: 1, work: &f.work), .wouldSleep)
    XCTAssertEqual(f.work.captured, 1)
    XCTAssertEqual(m.cells[32].load(ordering: .acquiring), 1)
    XCTAssertEqual(
      f.entry.pollRing(process: 23, table: &f.table, now: 2, work: &f.work), .error(4))
    let ringless = EnterFixture()
    XCTAssertEqual(
      ringless.entry.pollRing(process: 22, table: &ringless.table, now: 2, work: &ringless.work),
      .error(10))
    f.entry.withQueue(notify: { _ in }) { $0.close() }
    XCTAssertEqual(
      f.entry.pollRing(process: 22, table: &f.table, now: 3, work: &f.work), .error(2))
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// One operation is a dedicated-CPU ring polling turn that consumes one
  /// submission. The ring cursors advance for the whole run; a backward scan,
  /// handle authorization or waiter enrollment would show up in later batches.
  func testDedicatedPollingTurnCostDoesNotGrowAtScale() {
    let (f, m) = fixture()
    defer { withExtendedLifetime(m) {} }
    var record = RingRecord()
    record.words[0] = 91
    for index in 0..<16 {
      m.cells[1024 + index].store(record.words[index], ordering: .relaxed)
    }
    let iterations = 4000
    let batch = 500
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      m.cells[16].store(UInt32(iteration + 1), ordering: .releasing)
      if f.entry.pollRing(process: 22, table: &f.table, now: UInt64(iteration), work: &f.work)
        != .wouldSleep
      { failures &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(f.work.captured, iterations)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    guard let first = batchTimes.first, let last = batchTimes.last else { return }
    let perTurn = Double(last) / Double(batch)
    print("dedicated port-ring poll: \(perTurn) ns per submission-consuming turn")
    print("dedicated port-ring poll batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "polling cost grew from \(first) to \(last) ns per batch over \(iterations) iterations")
    XCTAssertLessThan(
      perTurn, 200_000,
      "polling turn cost \(perTurn) ns exceeds the constant-time bound for the state machine")
  }

  func testParkingTimeoutCancelAndWake() {
    let (f, m) = fixture()
    defer { withExtendedLifetime(m) {} }
    var calls = PortEnterCalls(context: f)
    let name = f.published()
    f.scheduler.end = .timeout
    XCTAssertEqual(f.invoke(&calls, [name, .max]).code, 25)
    XCTAssertEqual(f.scheduler.enrolled.count, 1)
    f.scheduler.end = .cancelled
    XCTAssertEqual(f.invoke(&calls, [name, .max]).code, 26)
    // A wake re-enters: the posted completion is then visible and the call
    // returns ready.
    f.scheduler.end = .woken
    f.post()
    XCTAssertEqual(f.invoke(&calls, [name, .max]).status, 0)
    // Enrollment exhaustion is OutOfMemory, never a lost waiter.
    f.scheduler.permit = false
    let empty = EnterFixture()
    // (the fixture above already carries a completion; use a fresh empty one)
    var calls2 = PortEnterCalls(context: empty)
    let m2 = SharedMemory(stride: 64)
    empty.bindRing(m2)
    defer { withExtendedLifetime(m2) {} }
    empty.scheduler.permit = false
    let name2 = empty.published()
    XCTAssertEqual(empty.invoke(&calls2, [name2, .max]).code, 30)
  }
}
