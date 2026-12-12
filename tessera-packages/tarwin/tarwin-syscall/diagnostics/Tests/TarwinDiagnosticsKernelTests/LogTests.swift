import TarwinABI
import TarwinDiagnosticsKernel
import TarwinKernelCalls
import TarwinSyscall
import XCTest

/// `Log.write` over the kernel's diagnostics space (LibTessera 20.1).
final class LogTests: XCTestCase {
  /// A record reaches the logger's end with the fields the caller gave and
  /// the time, process and thread the kernel stamped.
  func testAWrittenRecordReachesTheLoggerStampedByTheKernel() {
    let host = Host()
    host.clock = 5_000_000
    XCTAssertEqual(host.log(4, "com.example.app", "net", Array("link down".utf8), process: 31, thread: 44).status, 0)

    XCTAssertEqual(
      host.entries(),
      [
        Entry(
          level: 4, sequence: 0, time: 5_000_000, process: 31, thread: 44,
          subsystem: "com.example.app", category: "net", message: Array("link down".utf8))
      ])
    XCTAssertTrue(host.canariesIntact)
  }

  /// Records keep their order and each its own time; empty fields and the
  /// longest fields are both records.
  func testRecordsOfEverySizeKeepTheirOrder() {
    let host = Host()
    let long = [UInt8](repeating: 0x61, count: 4096)
    let name = String(repeating: "s", count: 64)
    host.log(0, "", "", [])
    host.clock = 2000
    host.log(6, name, name, long)
    host.clock = 3000
    host.log(2, "a", "b", [1, 2, 3])

    let entries = host.entries()
    XCTAssertEqual(entries.map(\.sequence), [0, 1, 2])
    XCTAssertEqual(entries.map(\.time), [1000, 2000, 3000])
    XCTAssertEqual(entries.map(\.level), [0, 6, 2])
    XCTAssertEqual(entries[0].message, [])
    XCTAssertEqual(entries[0].subsystem, "")
    XCTAssertEqual(entries[1].subsystem, name)
    XCTAssertEqual(entries[1].category, name)
    XCTAssertEqual(entries[1].message, long)
    XCTAssertEqual(entries[2].message, [1, 2, 3])
  }

  /// A full ring drops its oldest records, never the newest (EX-017): after
  /// far more than the ring holds, a reader finds an unbroken run of whole
  /// records ending at the last one written. The messages are printable
  /// ASCII varying with the record index because `Log.write` admits only
  /// valid UTF-8: a repeated byte above 0x7F is malformed encoding the
  /// provider rightly refuses, which is not what the overwrite evidence here
  /// is about.
  func testAFullRingDropsItsOldestRecords() {
    let host = Host()
    let total = 500
    for index in 0..<total {
      let size = (index * 37) % 900
      host.log(3, "sub", "cat", [UInt8](repeating: UInt8(0x21 + index % 0x5E), count: size))
    }

    let entries = host.entries()
    XCTAssertGreaterThan(entries.count, 4)
    XCTAssertLessThan(entries.count, total)
    XCTAssertEqual(entries.last?.sequence, UInt64(total - 1))
    XCTAssertEqual(entries.map(\.sequence), Array(entries[0].sequence...UInt64(total - 1)))
    for entry in entries {
      let index = Int(entry.sequence)
      XCTAssertEqual(
        entry.message, [UInt8](repeating: UInt8(0x21 + index % 0x5E), count: (index * 37) % 900))
      XCTAssertEqual(entry.subsystem, "sub")
    }
    XCTAssertTrue(host.canariesIntact)
  }

  /// A reader that fell behind what the ring still holds continues at the
  /// oldest whole record, and the gap in the sequence is what it lost.
  func testAReaderLeftBehindContinuesAtTheOldestRecord() {
    let host = Host()
    host.log(3, "s", "c", [1])
    var position: UInt64 = 0
    XCTAssertEqual(host.entries(from: &position).map(\.sequence), [0])
    for _ in 0..<40 { host.log(3, "s", "c", [UInt8](repeating: 2, count: 4000)) }

    let later = host.entries(from: &position)
    XCTAssertGreaterThan(later.first!.sequence, 1)
    XCTAssertEqual(later.last?.sequence, 40)
    XCTAssertEqual(later.map(\.sequence), Array(later[0].sequence...40))
    XCTAssertTrue(host.entries(from: &position).isEmpty)
  }

  /// A record is written to the ring of the CPU the call ran on, and each
  /// ring numbers its own records.
  func testEachCpuWritesItsOwnRing() {
    let host = Host(cpus: 3)
    host.log(1, "s", "c", [1])
    host.cpu = 2
    host.log(1, "s", "c", [2])
    host.log(1, "s", "c", [3])

    XCTAssertEqual(host.entries(ring: 0).map(\.message), [[1]])
    XCTAssertTrue(host.entries(ring: 1).isEmpty)
    XCTAssertEqual(host.entries(ring: 2).map(\.message), [[2], [3]])
    XCTAssertEqual(host.entries(ring: 2).map(\.sequence), [0, 1])
  }

  /// The logger is woken only when it said it was going to sleep, and once.
  func testTheLoggerIsWokenOnlyWhenItWaits() {
    let host = Host()
    host.log(1, "s", "c", [1])
    XCTAssertEqual(host.logWakes, 0)
    UserLogReader(mapping: host.space.pointee.logRegion)!.announceWaiting()
    host.log(1, "s", "c", [2])
    host.log(1, "s", "c", [3])
    XCTAssertEqual(host.logWakes, 1)
    XCTAssertEqual(host.traceWakes, 0)
  }

  /// A field the caller's memory does not hold, a field longer than its cap
  /// and a level that is not one are refused and leave no record.
  func testAMalformedCallLeavesNoRecord() {
    let host = Host()
    let invalid = syscallStatus(1, 1)
    var calls = LogCalls(context: host.context())
    let good = Host.userBase
    XCTAssertEqual(calls.call(TarwinCall.logWrite, [1, 0x10, 4, good, 1, good, 1]).status, invalid)
    XCTAssertEqual(calls.call(TarwinCall.logWrite, [1, good, 65, good, 1, good, 1]).status, invalid)
    XCTAssertEqual(calls.call(TarwinCall.logWrite, [1, good, 1, good, 1, good, 4097]).status, invalid)
    XCTAssertEqual(calls.call(TarwinCall.logWrite, [7, good, 1, good, 1, good, 1]).status, invalid)
    XCTAssertEqual(
      calls.call(TarwinCall.logWrite, [1, good, 1, good, 1, Host.userBase + (1 << 16) - 2, 8]).status,
      invalid)
    XCTAssertTrue(host.entries().isEmpty)
  }

  /// Bytes scribbled over the ring by whoever maps it cannot send the
  /// kernel outside it: writing goes on inside the region and a reader
  /// finds the records written afterwards.
  func testAScribbledRingStaysInsideItsRegion() {
    let host = Host(cpus: 1)
    for _ in 0..<12 { host.log(3, "s", "c", [UInt8](repeating: 1, count: 4000)) }
    let region = host.space.pointee.logRegion
    let records = UnsafeMutableRawBufferPointer(
      rebasing: region[(UserLogLayout.pageBytes + UserLogLayout.recordsOffset)...])
    records.initializeMemory(as: UInt8.self, repeating: 0xFF)

    for index in 0..<30 {
      host.log(3, "s", "c", [UInt8](repeating: UInt8(index), count: 3000))
    }

    XCTAssertTrue(host.canariesIntact)
    let entries = host.entries()
    XCTAssertEqual(entries.last?.sequence, 41)
    XCTAssertEqual(entries.last?.message, [UInt8](repeating: 29, count: 3000))
    XCTAssertEqual(entries.map(\.sequence), Array(entries[0].sequence...41))
  }

  /// A region that is not a log region, or is cut short, has no reader.
  func testAReaderRefusesWhatIsNotALogRegion() {
    let host = Host()
    let region = host.space.pointee.logRegion
    XCTAssertNil(UserLogReader(mapping: host.space.pointee.traceRegion))
    XCTAssertNil(
      UserLogReader(mapping: UnsafeMutableRawBufferPointer(rebasing: region[..<(region.count - 4096)])))
  }

  /// The space refuses storage smaller than its geometry needs.
  func testTheSpaceRefusesStorageThatIsTooSmall() {
    let cursors = UnsafeMutableBufferPointer<UserLogCursor>.allocate(capacity: 2)
    let traceCursors = UnsafeMutableBufferPointer<UserTraceCursor>.allocate(capacity: 2)
    let logBytes = UserLogLayout.regionBytes(rings: 2, capacity: 32_768)!
    let traceBytes = UserTraceRingLayout.regionBytes(rings: 2, capacity: 64)!
    let log = UnsafeMutableRawBufferPointer.allocate(byteCount: logBytes, alignment: 4096)
    let trace = UnsafeMutableRawBufferPointer.allocate(byteCount: traceBytes, alignment: 4096)
    let bitmap = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 4096)
    defer {
      cursors.deallocate()
      traceCursors.deallocate()
      log.deallocate()
      trace.deallocate()
      bitmap.deallocate()
    }
    func make(
      log: UnsafeMutableRawBufferPointer, trace: UnsafeMutableRawBufferPointer,
      bitmap: UnsafeMutableRawBufferPointer
    ) -> Bool {
      KernelDiagnosticsSpace(
        cpus: 2, logCapacity: 32_768, logRegion: log, logCursors: cursors, traceCapacity: 64,
        traceRegion: trace, traceCursors: traceCursors, enableRegion: bitmap) != nil
    }
    XCTAssertTrue(make(log: log, trace: trace, bitmap: bitmap))
    XCTAssertFalse(
      make(
        log: UnsafeMutableRawBufferPointer(rebasing: log[..<(logBytes - 4096)]), trace: trace,
        bitmap: bitmap))
    XCTAssertFalse(
      make(
        log: log, trace: UnsafeMutableRawBufferPointer(rebasing: trace[..<(traceBytes - 4096)]),
        bitmap: bitmap))
    XCTAssertFalse(
      make(log: log, trace: trace, bitmap: UnsafeMutableRawBufferPointer(rebasing: bitmap[..<24])))
  }
}
