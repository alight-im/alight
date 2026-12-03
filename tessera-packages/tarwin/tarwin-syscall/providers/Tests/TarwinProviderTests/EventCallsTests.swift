import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// One event record (standalone or a linked pair) and the caller's table, as
/// the event registry hands them to the provider.
private final class Registry: EventNamespace {
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
  let record = UnsafeMutablePointer<EventEndpoints>.allocate(capacity: 1)
  let table = UnsafeMutablePointer<HandleTable>.allocate(capacity: 1)
  let pair: Bool
  var notified: [UInt32] = []

  init(pair: Bool) {
    self.pair = pair
    let ids = KoidSource()
    for i in 0..<2 {
      (heads + i).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: 1, kind: pair ? TarwinKind.eventPair : TarwinKind.event,
          maximumRights: EventEndpoints.initialRights)!)
    }
    record.initialize(to: EventEndpoints(first: .init(heads), second: pair ? .init(heads + 1) : nil)!)
    table.initialize(to: HandleTable(storage: cells, salt: 3)!)
  }

  deinit {
    table.pointee.drain { _ in }
    table.deinitialize(count: 1)
    table.deallocate()
    record.deinitialize(count: 1)
    record.deallocate()
    heads.deinitialize(count: 2)
    heads.deallocate()
    cells.deinitialize()
    cells.deallocate()
  }

  func signals(_ end: Int) -> UInt32 { heads[end].signals }

  func withNewEvent(
    pair: Bool, _ body: (inout EventEndpoints, inout HandleTable) -> CallResult
  ) -> CallResult {
    body(&record.pointee, &table.pointee)
  }
  func withEvent(
    named: UInt64,
    _ body: (borrowing EventEndpoints, borrowing HandleTable, (UnsafePointer<ObjectHeader>) -> Void)
      -> CallResult
  ) -> CallResult {
    body(record.pointee, table.pointee, { self.notified.append($0.pointee.signals) })
  }
}

final class EventCallsTests: XCTestCase {
  private func invoke(_ registry: Registry, _ number: UInt64, _ words: [UInt64]) -> CallResult {
    var calls = EventCalls(context: registry)
    return words.withUnsafeBufferPointer { calls.invoke(number: number, words: $0) }
  }

  func testEventCreateReturnsOneHandleCarryingTheInitialSignals() {
    let registry = Registry(pair: false)
    let created = invoke(registry, TarwinCall.eventCreate, [UInt64(TarwinSignal.user0)])
    XCTAssertEqual(created.status, 0)
    XCTAssertNotEqual(created.first, 0)
    XCTAssertEqual(registry.signals(0), TarwinSignal.user0)
    // A standalone event signals itself.
    let signaled = invoke(
      registry, TarwinCall.objectSignal,
      [created.first, UInt64(TarwinSignal.signaled), UInt64(TarwinSignal.user0)])
    XCTAssertEqual(signaled.status, 0)
    XCTAssertEqual(registry.signals(0), TarwinSignal.signaled)
    XCTAssertEqual(registry.notified, [TarwinSignal.signaled])
  }

  func testEventCreateRejectsSignalsAUserMayNotSet() {
    let registry = Registry(pair: false)
    XCTAssertEqual(
      invoke(registry, TarwinCall.eventCreate, [UInt64(TarwinSignal.peerClosed)]).code, 1)
    XCTAssertEqual(invoke(registry, TarwinCall.eventCreate, [1 << 32]).code, 1)
    XCTAssertEqual(invoke(registry, TarwinCall.eventCreate, []).code, 1)
    XCTAssertEqual(invoke(registry, TarwinCall.eventCreate, [0, 0]).code, 1)
    XCTAssertEqual(registry.table.pointee.freeCount, 4)
    // The record was not consumed by the refused attempts.
    XCTAssertEqual(invoke(registry, TarwinCall.eventCreate, [0]).status, 0)
  }

  func testEventPairCreateReturnsTwoLinkedEnds() {
    let registry = Registry(pair: true)
    let pair = invoke(registry, TarwinCall.eventPairCreate, [])
    XCTAssertEqual(pair.status, 0)
    XCTAssertNotEqual(pair.first, 0)
    XCTAssertNotEqual(pair.second, 0)
    XCTAssertNotEqual(pair.first, pair.second)
    // Signalling one end raises the signal on the other, not on itself.
    XCTAssertEqual(
      invoke(registry, TarwinCall.objectSignal, [pair.first, UInt64(TarwinSignal.user0), 0]).status,
      0)
    XCTAssertEqual(registry.signals(0), 0)
    XCTAssertEqual(registry.signals(1), TarwinSignal.user0)
    XCTAssertEqual(
      invoke(registry, TarwinCall.objectSignal, [pair.second, UInt64(TarwinSignal.signaled), 0])
        .status, 0)
    XCTAssertEqual(registry.signals(0), TarwinSignal.signaled)
  }

  func testEventPairCreateTakesNoArgumentsAndNeedsTwoFreeHandles() {
    let registry = Registry(pair: true)
    XCTAssertEqual(invoke(registry, TarwinCall.eventPairCreate, [0]).code, 1)
    // Fill the table until one slot is left: a pair is all or nothing.
    let filler = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    filler.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.job,
        maximumRights: TarwinRights.defaultCreated)!)
    defer {
      _ = filler.pointee.release()
      filler.deinitialize(count: 1)
      filler.deallocate()
    }
    var names: [UInt64] = []
    while registry.table.pointee.freeCount > 1 {
      guard
        case .installed(let name) = registry.table.pointee.install(
          UnsafePointer(filler), rights: TarwinRights.defaultCreated)
      else { return XCTFail("table refused a handle while it had room") }
      names.append(name)
    }
    XCTAssertEqual(invoke(registry, TarwinCall.eventPairCreate, []).code, 33)
    XCTAssertEqual(registry.table.pointee.freeCount, 1)
    for name in names { XCTAssertTrue(registry.table.pointee.close(name) { _ in }) }
    XCTAssertEqual(invoke(registry, TarwinCall.eventPairCreate, []).status, 0)
  }

  func testARegistryRecordOfTheWrongShapeIsNeverPublished() {
    XCTAssertNotEqual(invoke(Registry(pair: false), TarwinCall.eventPairCreate, []).status, 0)
    let pairRecord = Registry(pair: true)
    XCTAssertNotEqual(invoke(pairRecord, TarwinCall.eventCreate, [0]).status, 0)
    XCTAssertEqual(pairRecord.table.pointee.freeCount, 4)
  }

  func testSignalChecksTheHandleItsRightAndTheMask() {
    let registry = Registry(pair: true)
    let pair = invoke(registry, TarwinCall.eventPairCreate, [])
    let user = UInt64(TarwinSignal.user0)
    XCTAssertEqual(invoke(registry, TarwinCall.objectSignal, [pair.first, user]).code, 1)
    XCTAssertEqual(invoke(registry, TarwinCall.objectSignal, [0xdead, user, 0]).code, 2)
    XCTAssertEqual(
      invoke(registry, TarwinCall.objectSignal, [pair.first, UInt64(TarwinSignal.peerClosed), 0])
        .code, 1)
    XCTAssertEqual(invoke(registry, TarwinCall.objectSignal, [pair.first, 1 << 32, 0]).code, 1)
    // A handle without Signal cannot signal.
    guard
      case .installed(let waitOnly) = registry.table.pointee.derive(
        pair.first, rights: TarwinRights.wait, duplicate: true)
    else { return XCTFail("could not derive a wait-only handle") }
    XCTAssertEqual(invoke(registry, TarwinCall.objectSignal, [waitOnly, user, 0]).code, 4)
    XCTAssertEqual(registry.signals(1), 0)
    XCTAssertTrue(registry.notified.isEmpty)
    XCTAssertEqual(invoke(registry, TarwinCall.eventCreate + 10_000, []).code, 10)
  }

  func testSignalBenchmark() {
    let registry = Registry(pair: true)
    let pair = invoke(registry, TarwinCall.eventPairCreate, [])
    var calls = EventCalls(context: registry)
    let set = [pair.first, UInt64(TarwinSignal.user0), 0]
    let clear = [pair.first, 0, UInt64(TarwinSignal.user0)]
    measure {
      registry.notified.removeAll(keepingCapacity: true)
      for i in 0..<200_000 {
        let words = i & 1 == 0 ? set : clear
        _ = words.withUnsafeBufferPointer {
          calls.invoke(number: TarwinCall.objectSignal, words: $0)
        }
      }
    }
    XCTAssertEqual(registry.signals(1), 0)
  }
}
