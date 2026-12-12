import TarwinABI
import TarwinDiagnosticsKernel
import TarwinKernelCalls
import TarwinSyscall
import TarwinTrace
import XCTest

/// The six `Trace` calls over the kernel's diagnostics space (LibTessera
/// 20.1; Tarwin §28.2).
final class TraceTests: XCTestCase {
  /// What tarwin-trace's parser, the trace service's, makes of a slot.
  private struct Event: Equatable {
    var process: UInt64
    var thread: UInt64
    var kind: UserTraceKind
    var time: UInt64
    var value: UInt64
    var phase: UInt8
    var category: String
    var name: String
    var args: [UInt8]
  }

  private func parse(_ slot: [UInt8], file: StaticString = #filePath, line: UInt = #line) -> Event? {
    let record = Array(slot[16...])
    guard let header = parseUserTraceRecord({ record[Int($0)] }) else {
      XCTFail("the trace service's parser refuses the record", file: file, line: line)
      return nil
    }
    func bytes(_ offset: UInt64, _ count: UInt64) -> [UInt8] {
      Array(record[Int(offset)..<Int(offset + count)])
    }
    func word(_ at: Int) -> UInt64 {
      slot[at..<at + 8].reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
    return Event(
      process: word(0), thread: word(8), kind: header.kind, time: header.monotonicNanos,
      value: header.value, phase: header.phase,
      category: String(decoding: bytes(header.categoryOffset, header.categoryBytes), as: UTF8.self),
      name: String(decoding: bytes(header.nameOffset, header.nameBytes), as: UTF8.self),
      args: bytes(header.argsOffset, header.argsBytes))
  }

  /// A category nobody records is disabled: its events leave nothing and
  /// are not counted as lost.
  func testADisabledCategoryRecordsNothing() {
    let host = Host()
    XCTAssertEqual(host.trace(TarwinCall.traceEnabled, "render").first, 0)
    XCTAssertEqual(host.trace(TarwinCall.traceBegin, "render", name: "frame").status, 0)
    XCTAssertEqual(host.trace(TarwinCall.traceEnd, "render").status, 0)
    XCTAssertTrue(host.slots().isEmpty)
    XCTAssertEqual(host.lostEvents(), 0)
    XCTAssertEqual(host.traceWakes, 0)
  }

  /// Once the trace service sets the category's bit, each of the five event
  /// calls writes a record its parser reads back, stamped with the time and
  /// the calling process and thread.
  func testEveryEventOfARecordedCategoryReachesTheTraceService() {
    let host = Host()
    host.record("render")
    XCTAssertEqual(host.trace(TarwinCall.traceEnabled, "render").first, 1)
    let args: [UInt8] = [1, 2, 3, 4, 5]
    host.clock = 10
    host.trace(TarwinCall.traceBegin, "render", name: "frame", args: args, process: 3, thread: 4)
    host.clock = 20
    host.trace(TarwinCall.traceInstant, "render", name: "vsync")
    host.clock = 30
    host.trace(TarwinCall.traceCounter, "render", name: "queued", tail: [UInt64(bitPattern: -5)])
    host.clock = 40
    host.trace(TarwinCall.traceFlow, "render", name: "present", tail: [0xABCD, 2])
    host.clock = 50
    host.trace(TarwinCall.traceEnd, "render")

    let events = host.slots().compactMap { parse($0) }
    XCTAssertEqual(
      events,
      [
        Event(process: 3, thread: 4, kind: .begin, time: 10, value: 0, phase: 0, category: "render", name: "frame", args: args),
        Event(process: 7, thread: 9, kind: .instant, time: 20, value: 0, phase: 0, category: "render", name: "vsync", args: []),
        Event(process: 7, thread: 9, kind: .counter, time: 30, value: UInt64(bitPattern: -5), phase: 0, category: "render", name: "queued", args: []),
        Event(process: 7, thread: 9, kind: .flow, time: 40, value: 0xABCD, phase: 2, category: "render", name: "present", args: []),
        Event(process: 7, thread: 9, kind: .end, time: 50, value: 0, phase: 0, category: "render", name: "", args: []),
      ])
    XCTAssertEqual(host.lostEvents(), 0)
    XCTAssertTrue(host.canariesIntact)
  }

  /// The longest category and name with the arguments that still fit make
  /// a record the parser accepts; a reused slot carries nothing of the
  /// event that was there before.
  func testTheLargestEventFillsARecordAndAReusedSlotIsClean() {
    let host = Host(cpus: 1)
    let category = String(repeating: "c", count: 64)
    let name = String(repeating: "n", count: 128)
    host.record(category)
    let args = [UInt8](repeating: 0x7F, count: 32)
    for _ in 0..<64 { host.trace(TarwinCall.traceBegin, category, name: name, args: args) }
    let first = host.slots().compactMap { parse($0) }
    XCTAssertEqual(first.count, 64)
    XCTAssertEqual(first.last?.args, args)
    XCTAssertEqual(first.last?.name, name)

    host.record("x")
    host.trace(TarwinCall.traceEnd, "x")
    let reused = host.slots().compactMap { parse($0) }
    XCTAssertEqual(reused.map(\.category), ["x"])
    XCTAssertEqual(reused.map(\.kind), [.end])
  }

  /// A process without `tessera.trace` sees every category disabled and
  /// writes nothing.
  func testWithoutTheEntitlementNothingIsRecorded() {
    let host = Host()
    host.record("render")
    host.mayTrace = false
    XCTAssertEqual(host.trace(TarwinCall.traceEnabled, "render").first, 0)
    XCTAssertEqual(host.trace(TarwinCall.traceInstant, "render", name: "vsync").status, 0)
    XCTAssertTrue(host.slots().isEmpty)
    host.mayTrace = true
    XCTAssertEqual(host.trace(TarwinCall.traceEnabled, "render").first, 1)
  }

  /// Clearing the bit stops the recording.
  func testClearingTheBitDisablesTheCategory() {
    let host = Host()
    host.record("render")
    host.trace(TarwinCall.traceInstant, "render", name: "a")
    host.record("render", false)
    host.trace(TarwinCall.traceInstant, "render", name: "b")
    XCTAssertEqual(host.slots().compactMap { parse($0) }.map(\.name), ["a"])
    XCTAssertEqual(host.trace(TarwinCall.traceEnabled, "render").first, 0)
  }

  /// Unconsumed events are never overwritten: with the ring full a new
  /// event is counted as lost, and room the service makes is used again.
  func testAFullRingCountsNewEventsAsLost() {
    let host = Host(cpus: 1, traceCapacity: 64)
    host.record("io")
    for index in 0..<70 {
      host.trace(TarwinCall.traceCounter, "io", name: "n", tail: [UInt64(index)])
    }
    XCTAssertEqual(host.lostEvents(), 6)
    let kept = host.slots().compactMap { parse($0) }
    XCTAssertEqual(kept.map(\.value), Array(0..<64))

    host.trace(TarwinCall.traceCounter, "io", name: "n", tail: [99])
    XCTAssertEqual(host.slots().compactMap { parse($0) }.map(\.value), [99])
    XCTAssertEqual(host.lostEvents(), 6)
  }

  /// An event a record cannot hold (arguments beyond its room, no name) is
  /// counted as lost and writes nothing.
  func testAnEventThatDoesNotFitARecordIsLost() {
    let host = Host()
    host.record("render")
    let tooLong = [UInt8](repeating: 1, count: 256 - 32 - 6 - 5 + 1)
    XCTAssertEqual(host.trace(TarwinCall.traceBegin, "render", name: "frame", args: tooLong).status, 0)
    XCTAssertEqual(host.trace(TarwinCall.traceInstant, "render", name: "").status, 0)
    XCTAssertTrue(host.slots().isEmpty)
    XCTAssertEqual(host.lostEvents(), 2)
    let fits = [UInt8](repeating: 1, count: 256 - 32 - 6 - 5)
    host.trace(TarwinCall.traceBegin, "render", name: "frame", args: fits)
    XCTAssertEqual(host.slots().compactMap { parse($0) }.map(\.args), [fits])
  }

  /// A tail the service cannot have reached does not send the kernel
  /// outside the ring: the event is counted as lost.
  func testAnImpossibleTailIsTreatedAsAFullRing() {
    let host = Host(cpus: 1)
    host.record("io")
    host.trace(TarwinCall.traceEnd, "io")
    let region = host.space.pointee.traceRegion
    let tail = TarwinDiagnosticsKernel.UserTraceRingLayout.pageBytes + TarwinDiagnosticsKernel.UserTraceRingLayout.tailOffset
    for bogus in [UInt64(5), UInt64(1) << 40, UInt64(1) << 63] {
      region.storeBytes(of: bogus.littleEndian, toByteOffset: tail, as: UInt64.self)
      host.trace(TarwinCall.traceEnd, "io")
    }
    XCTAssertEqual(host.lostEvents(), 3)
    XCTAssertTrue(host.canariesIntact)
  }

  /// Events go to the ring of the CPU the call ran on.
  func testEachCpuWritesItsOwnRing() {
    let host = Host(cpus: 2)
    host.record("io")
    host.trace(TarwinCall.traceInstant, "io", name: "zero")
    host.cpu = 1
    host.trace(TarwinCall.traceInstant, "io", name: "one")
    XCTAssertEqual(host.slots(ring: 0).compactMap { parse($0) }.map(\.name), ["zero"])
    XCTAssertEqual(host.slots(ring: 1).compactMap { parse($0) }.map(\.name), ["one"])
  }

  /// The trace service is woken only when it said it was going to sleep.
  func testTheTraceServiceIsWokenOnlyWhenItWaits() {
    let host = Host()
    host.record("io")
    host.trace(TarwinCall.traceEnd, "io")
    XCTAssertEqual(host.traceWakes, 0)
    UserTraceReader(mapping: host.space.pointee.traceRegion)!.announceWaiting()
    host.trace(TarwinCall.traceEnd, "other")
    XCTAssertEqual(host.traceWakes, 0)
    host.trace(TarwinCall.traceEnd, "io")
    host.trace(TarwinCall.traceEnd, "io")
    XCTAssertEqual(host.traceWakes, 1)
    XCTAssertEqual(host.logWakes, 0)
  }

  /// An empty category is no category: never enabled, even with every bit
  /// of the bitmap set.
  func testAnEmptyCategoryIsNeverEnabled() {
    let host = Host()
    host.space.pointee.enableRegion.initializeMemory(as: UInt8.self, repeating: 0xFF)
    XCTAssertEqual(host.trace(TarwinCall.traceEnabled, "").first, 0)
    XCTAssertEqual(host.trace(TarwinCall.traceEnabled, "anything").first, 1)
    host.trace(TarwinCall.traceEnd, "")
    XCTAssertTrue(host.slots().isEmpty)
  }
}
