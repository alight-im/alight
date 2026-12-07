import Foundation
import Synchronization
import Testing

@testable import TarwinTrace

/// A kernel log in test storage, with the logger service's view of its ring.
final class TestLog {
  let storage: RingStorage
  let log: KernelLog
  let view: KernelLogRingView
  var drain: KernelLogDrain

  init?(capacity: UInt64, filter: KernelLogFilter = KernelLogFilter(defaultLevel: .trace)) {
    guard let bytes = KernelLog.storageBytes(capacity: capacity) else { return nil }
    let storage = RingStorage(bytes: bytes)
    guard let log = KernelLog(storage: storage.buffer, capacity: capacity, filter: filter),
      let view = KernelLogRingView(mapping: log.ringRegion),
      let drain = KernelLogDrain(capacity: view.capacity)
    else { return nil }
    self.storage = storage
    self.log = log
    self.view = view
    self.drain = drain
  }

  // Forwarders: test macros cannot capture a noncopyable value.
  func write(
    _ category: KernelCategory, _ level: KernelLogLevel, cpu: UInt64, at: () -> UInt64,
    _ text: String
  ) -> KernelLogWriteResult {
    let bytes = Array(text.utf8)
    return log.log(
      category, level, cpu: cpu, at: at, length: UInt64(bytes.count),
      byte: { bytes[Int($0)] })
  }
  func writeDetailed(
    _ category: KernelCategory, _ level: KernelLogLevel, cpu: UInt64, at: () -> UInt64,
    _ text: String
  ) -> KernelLogWrite {
    let bytes = Array(text.utf8)
    return log.logDetailed(
      category, level, cpu: cpu, at: at, length: UInt64(bytes.count),
      byte: { bytes[Int($0)] })
  }
  func report(_ report: TarwinDiagnosticReport, cpu: UInt64, at: UInt64) -> KernelLogWriteResult {
    log.report(report, cpu: cpu, at: { at })
  }
  func install(_ filter: KernelLogFilter, cpu: UInt64) -> Bool { log.install(filter, cpu: cpu) }
  func installWire(length: UInt64, byte: @escaping (UInt64) -> UInt8, cpu: UInt64)
    -> KernelLogListInstallResult
  {
    log.installListWire(length: length, byte: byte, cpu: cpu)
  }
  func unattended(_ unattended: Bool) -> Bool { log.setUnattended(unattended, cpu: 0) }
  func capacity() -> Int { Int(log.capacity) }
  var tail: [UInt8] { (0..<log.tailBytes).map { log.tailByte($0) } }

  /// What the logger service takes from the ring now.
  func take() -> (entries: [(UInt64, KernelCategory, KernelLogLevel, String)], end: KernelLogDrainResult)
  {
    var entries = [(UInt64, KernelCategory, KernelLogLevel, String)]()
    while true {
      let result = drain.step(
        head: view.head(), copyByte: { view.copyByte($0, $1) },
        sink: { entry in
          let text = (0..<Int(entry.length)).map { entry.bytes[$0] }
          entries.append(
            (entry.monotonicNanos, entry.category, entry.level, String(decoding: text, as: UTF8.self)))
          return true
        },
        releaseTail: { view.releaseTail($0) })
      if result != .progress { return (entries, result) }
    }
  }
}

@Test func entriesLoggedOnAnyCPUReachTheLoggerServiceThroughTheSharedRingInOrder() throws {
  let box = try #require(TestLog(capacity: 64))
  let written: [(UInt64, KernelCategory, KernelLogLevel, String)] = [
    (0, .boot, .info, "memory map accepted"),
    (3, .sched, .debug, "cpu 3 online"),
    (1, .device, .error, "driver left"),
    (0, .panic, .fault, ""),
  ]
  var clock: UInt64 = 500
  for (cpu, category, level, text) in written {
    clock += 7
    #expect(box.write(category, level, cpu: cpu, at: { clock }, text) == .stored)
  }
  let taken = box.take()
  #expect(taken.end == .empty)
  #expect(taken.entries.map(\.0) == [507, 514, 521, 528])
  #expect(taken.entries.map(\.1) == written.map(\.1))
  #expect(taken.entries.map(\.2) == written.map(\.2))
  #expect(taken.entries.map(\.3) == written.map(\.3))
  #expect(box.view.lost == 0)
}

@Test func anEntryTheLogListDisablesEvaluatesNothingAndPublishesNothing() throws {
  var filter = KernelLogFilter(defaultLevel: nil)
  filter.set(.net, minimum: .warning)
  let box = try #require(TestLog(capacity: 64, filter: filter))
  var evaluated = 0
  let disabled = box.log.log(
    .net, .info, cpu: 0,
    at: {
      evaluated += 1
      return 1
    }, length: 4,
    byte: { _ in
      evaluated += 1
      return 65
    })
  #expect(disabled == .filtered)
  #expect(box.write(.vm, .fault, cpu: 0, at: { 1 }, "x") == .filtered)
  #expect(evaluated == 0)
  #expect(box.view.head() == 0)
  #expect(box.view.lost == 0)
  #expect(box.write(.net, .warning, cpu: 0, at: { 2 }, "link down") == .stored)
  #expect(box.take().entries.map(\.3) == ["link down"])
}

@Test func aFullRingLosesEntriesAndCountsThemUntilTheServiceTakesRecords() throws {
  let box = try #require(TestLog(capacity: 64))
  for index in 0..<64 {
    #expect(box.write(.ipc, .info, cpu: 0, at: { UInt64(index) }, "entry \(index)") == .stored)
  }
  #expect(box.write(.ipc, .info, cpu: 0, at: { 64 }, "over") == .full)
  #expect(box.write(.ipc, .info, cpu: 1, at: { 65 }, "over") == .full)
  #expect(box.view.lost == 2)
  let first = box.take()
  #expect(first.entries.count == 64)
  #expect(first.entries.first?.3 == "entry 0")
  #expect(first.entries.last?.3 == "entry 63")
  #expect(box.write(.ipc, .info, cpu: 0, at: { 66 }, "after") == .stored)
  #expect(box.take().entries.map(\.3) == ["after"])
}

@Test func aTailNoConsumerCouldHaveReachedMakesTheRingFullAndNothingIsWritten() throws {
  let box = try #require(TestLog(capacity: 64))
  #expect(box.write(.alloc, .info, cpu: 0, at: { 1 }, "one") == .stored)
  let before = Array(box.log.ringRegion)
  box.view.releaseTail(2)
  #expect(box.write(.alloc, .info, cpu: 0, at: { 2 }, "two") == .full)
  box.view.releaseTail(UInt64.max)
  #expect(box.write(.alloc, .info, cpu: 0, at: { 3 }, "three") == .full)
  var after = Array(box.log.ringRegion)
  // Only the service's own tail word and the lost count differ.
  for offset in [KernelLogRingLayout.tailOffset, KernelLogRingLayout.lostOffset] {
    for index in 0..<8 { after[Int(offset) + index] = before[Int(offset) + index] }
  }
  #expect(after == before)
  #expect(box.view.lost == 2)
  box.view.releaseTail(1)
  #expect(box.write(.alloc, .info, cpu: 0, at: { 4 }, "four") == .stored)
}

@Test func aWriteThatInterruptsAWriteOnItsOwnCPUIsLostAndTheInterruptedEntryIsWhole() throws {
  let box = try #require(TestLog(capacity: 64))
  var inner: KernelLogWriteResult?
  let outer = box.write(
    .sched, .info, cpu: 2,
    at: {
      // An interrupt taken inside the write logs on the same CPU.
      inner = box.write(.device, .error, cpu: 2, at: { 9 }, "interrupt")
      return 10
    }, "interrupted")
  #expect(outer == .stored)
  #expect(inner == .busy)
  #expect(box.view.lost == 1)
  let taken = box.take()
  #expect(taken.entries.map(\.3) == ["interrupted"])
  #expect(taken.end == .empty)
  // The CPU can log again afterwards.
  #expect(box.write(.device, .error, cpu: 2, at: { 11 }, "later") == .stored)
}

@Test func aCPUThatNeverLeavesTheLogCostsOtherCPUsTheirEntriesNotTheirProgress() throws {
  let box = try #require(TestLog(capacity: 64))
  var other: KernelLogWriteResult?
  var installed: Bool?
  let outer = box.write(
    .sched, .info, cpu: 0,
    at: {
      // CPU 0 is inside its write for as long as CPU 1 tries.
      other = box.write(.sched, .info, cpu: 1, at: { 1 }, "blocked")
      installed = box.install(KernelLogFilter(defaultLevel: nil), cpu: 1)
      return 2
    }, "holder")
  #expect(outer == .stored)
  #expect(other == .busy)
  #expect(installed == false)
  #expect(box.view.lost == 1)
  #expect(box.take().entries.map(\.3) == ["holder"])
  // The refused list was not installed.
  #expect(box.write(.sched, .info, cpu: 1, at: { 3 }, "still recorded") == .stored)
}

@Test func anInstalledLogListDecidesEveryLaterEntry() throws {
  let box = try #require(TestLog(capacity: 64, filter: KernelLogFilter(defaultLevel: .error)))
  #expect(box.write(.trfs, .info, cpu: 0, at: { 1 }, "quiet") == .filtered)
  #expect(box.write(.trfs, .error, cpu: 0, at: { 2 }, "loud") == .stored)

  let rules = [
    KernelLogListEntry(category: .trfs, level: .info, action: .enable),
    KernelLogListEntry(category: .gpu, level: .debug, action: .sample),
  ]
  let list = try #require(
    KernelLogFilter(
      subsystemByteCount: KernelLogSubsystem.byteCount, subsystemByte: KernelLogSubsystem.byte,
      entryCount: UInt64(rules.count), entry: { rules[Int($0)] }))
  #expect(box.install(list, cpu: 1))
  #expect(box.write(.trfs, .info, cpu: 0, at: { 3 }, "now recorded") == .stored)
  #expect(box.write(.trfs, .error, cpu: 0, at: { 4 }, "no longer") == .filtered)
  // A sampled entry is admitted by the list and thinned by the producer.
  var sampled = 0
  for index in 0..<200 {
    if box.write(.gpu, .debug, cpu: 0, at: { UInt64(5 + index) }, "frame") == .stored {
      sampled += 1
    }
  }
  #expect(sampled > 0 && sampled < 200)
  #expect(box.take().entries.map(\.3).prefix(3) == ["loud", "now recorded", "frame"])
  #expect(box.view.lost == 0)
}

private func canonicalLogListWire(_ rules: [KernelLogListEntry]) -> [UInt8]? {
  guard let bytes = KernelLogListWireLayout.byteCount(entries: UInt64(rules.count)) else {
    return nil
  }
  var wire = [UInt8](repeating: 0, count: Int(bytes))
  guard
    encodeKernelLogListWire(
      entryCount: UInt64(rules.count), entry: { rules[Int($0)] },
      write: { index, byte in
        wire[Int(index)] = byte
        return true
      })
  else { return nil }
  return wire
}

@Test func canonicalWireLogListInstallsAtomicallyAsTheKernelControlInput() throws {
  let box = try #require(TestLog(capacity: 64, filter: KernelLogFilter(defaultLevel: .trace)))
  #expect(box.write(.gpu, .debug, cpu: 0, at: { 1 }, "before") == .stored)
  let wire = try #require(canonicalLogListWire([
    KernelLogListEntry(category: .gpu, level: .debug, action: .disable),
    KernelLogListEntry(category: .trfs, level: .info, action: .enable),
  ]))
  #expect(
    box.installWire(length: UInt64(wire.count), byte: { wire[Int($0)] }, cpu: 1) == .installed)
  #expect(box.write(.gpu, .debug, cpu: 0, at: { 2 }, "after") == .filtered)
  #expect(box.write(.trfs, .info, cpu: 0, at: { 3 }, "admitted") == .stored)
  #expect(box.take().entries.map(\.3) == ["before", "admitted"])
}

@Test func malformedWireLogListInstallsNothingAndLeavesAdmissionUnchanged() throws {
  let box = try #require(TestLog(capacity: 64, filter: KernelLogFilter(defaultLevel: .trace)))
  var wire = try #require(canonicalLogListWire([
    KernelLogListEntry(category: .gpu, level: .debug, action: .disable)
  ]))
  wire[4] = 2
  #expect(
    box.installWire(length: UInt64(wire.count), byte: { wire[Int($0)] }, cpu: 0) == .malformed)
  #expect(box.write(.gpu, .debug, cpu: 0, at: { 1 }, "still enabled") == .stored)
  wire[4] = KernelLogListWireLayout.version
  #expect(
    box.installWire(length: UInt64(wire.count - 1), byte: { wire[Int($0)] }, cpu: 0)
      == .malformed)
  #expect(box.write(.gpu, .debug, cpu: 0, at: { 2 }, "still enabled") == .stored)
}

@Test func aBusyLogRefusesWireInstallationWithoutReplacingTheList() throws {
  let box = try #require(TestLog(capacity: 64, filter: KernelLogFilter(defaultLevel: .trace)))
  let wire = try #require(canonicalLogListWire([
    KernelLogListEntry(category: .sched, level: .info, action: .disable)
  ]))
  var nested: KernelLogListInstallResult?
  let outer = box.write(
    .sched, .info, cpu: 0,
    at: {
      nested = box.installWire(length: UInt64(wire.count), byte: { wire[Int($0)] }, cpu: 1)
      return 1
    }, "holder")
  #expect(outer == .stored)
  #expect(nested == .busy)
  #expect(box.write(.sched, .info, cpu: 0, at: { 2 }, "unchanged") == .stored)
}

@Test func aDiagnosticReportedThroughTheLogReachesTheServiceAsTheSameReport() throws {
  let box = try #require(TestLog(capacity: 64))
  let reports = [
    try #require(TarwinDiagnosticReport(.systemCallOutsideLibTessera, subject: 41, detail: 0x7000)),
    TarwinDiagnosticReport.driverRestart(device: 9, cause: .watchdogHung),
    try #require(TarwinDiagnosticReport(.kernelMemoryCorruption, subject: 3, detail: UInt64.max)),
  ]
  for (index, report) in reports.enumerated() {
    #expect(box.report(report, cpu: UInt64(index), at: UInt64(index)) == .stored)
  }
  var seen = [TarwinDiagnosticReport]()
  var position: UInt64 = 0
  while position < box.view.head() {
    let slot = position
    let entry = try #require(parseKernelLogRecord { box.view.copyByte(slot, $0) ?? 0xFF })
    seen.append(try #require(entry.diagnosticReport))
    position += 1
  }
  #expect(seen == reports)

  // The log list decides for diagnostics as for any other entry.
  var quiet = KernelLogFilter(defaultLevel: .trace)
  quiet.set(.device, minimum: nil)
  #expect(box.install(quiet, cpu: 0))
  #expect(box.report(reports[1], cpu: 0, at: 9) == .filtered)
  #expect(box.report(reports[0], cpu: 0, at: 9) == .stored)
}

@Test func theMappedRegionShowsTheServiceNothingTheKernelDidNotLog() throws {
  // The storage held 0xA5 before the log took it.
  let box = try #require(TestLog(capacity: 128))
  #expect(box.write(.loader, .notice, cpu: 0, at: { 1 }, "image") == .stored)
  let region = box.log.ringRegion
  #expect(UInt64(region.count) == KernelLogRingLayout.regionBytes(capacity: 128))
  let records = Int(KernelLogRingLayout.recordsOffset)
  let firstRecordEnd = records + Int(KernelLogWireLayout.recordBytes)
  #expect(region[firstRecordEnd...].allSatisfy { $0 == 0 })
  // A long message is cut at the record, marked, and leaves no byte behind it.
  let long = String(repeating: "m", count: 300)
  #expect(box.write(.loader, .notice, cpu: 0, at: { 2 }, long) == .stored)
  let second = try #require(parseKernelLogRecord { box.view.copyByte(1, $0) ?? 0xFF })
  #expect(second.truncated)
  #expect(Int(second.length) < long.utf8.count)
}

@Test func theServiceRefusesARegionThatIsNotAWholeLogRing() throws {
  let box = try #require(TestLog(capacity: 64))
  let region = box.log.ringRegion
  #expect(KernelLogRingView(mapping: region) != nil)
  // Too short for the capacity its header declares.
  #expect(
    KernelLogRingView(
      mapping: UnsafeMutableRawBufferPointer(rebasing: region[..<(region.count - 4096)])) == nil)
  // Every header byte is part of the contract: damage to any is refused.
  for offset in 0..<16 {
    let saved = region[offset]
    region[offset] = saved ^ 0x10
    #expect(KernelLogRingView(mapping: region) == nil, "header byte \(offset)")
    region[offset] = saved
  }
  // A trace ring is not a log ring.
  let trace = try #require(TestRings(cpus: 1, capacity: 64))
  #expect(KernelLogRingView(mapping: try #require(trace.region(0))) == nil)
  #expect(KernelTraceRingView(mapping: region) == nil)
}

@Test func logStorageMustBePageAlignedAndHoldTheWholeRing() throws {
  let bytes = try #require(KernelLog.storageBytes(capacity: 64))
  let storage = RingStorage(bytes: bytes + 4096)
  let filter = KernelLogFilter(defaultLevel: .trace)
  func made(_ buffer: UnsafeMutableRawBufferPointer, _ capacity: UInt64) -> Bool {
    KernelLog(storage: buffer, capacity: capacity, filter: filter) != nil
  }
  #expect(made(storage.buffer, 64))
  #expect(!made(UnsafeMutableRawBufferPointer(rebasing: storage.buffer[8...]), 64))
  #expect(!made(UnsafeMutableRawBufferPointer(rebasing: storage.buffer[..<Int(bytes - 1)]), 64))
  // §32 ring geometry.
  for capacity: UInt64 in [0, 32, 96, 131_072] {
    #expect(KernelLog.storageBytes(capacity: capacity) == nil)
    #expect(!made(storage.buffer, capacity))
  }
}

@Test func thePanicTailIsTheNewestRecordsOldestFirstWhetherOrNotTheServiceTookThem() throws {
  let box = try #require(TestLog(capacity: 64))
  #expect(box.tail.isEmpty)
  for index in 0..<100 {
    #expect(box.write(.vm, .info, cpu: 0, at: { UInt64(index) }, "fault \(index)") == .stored)
    // The service keeps up, so the ring wraps.
    #expect(box.take().entries.count == 1)
  }
  let tail = box.tail
  let record = Int(KernelLogWireLayout.recordBytes)
  #expect(tail.count == 64 * record)
  var texts = [String]()
  for index in 0..<64 {
    let entry = try #require(parseKernelLogRecord { tail[index * record + Int($0)] })
    texts.append(
      String(decoding: (0..<Int(entry.length)).map { entry.bytes[$0] }, as: UTF8.self))
  }
  #expect(texts == (36..<100).map { "fault \($0)" })
  #expect(box.log.tailByte(UInt64(tail.count)) == 0)
}

@Test func writersOnManyCPUsNeverTearARecordOrLoseOneUncounted() throws {
  let box = try #require(TestLog(capacity: 1024))
  let cpus = 6
  let each = 2_000
  let stored = Atomic<Int>(0)
  let finished = Atomic<Int>(0)
  let clock = Atomic<UInt64>(0)
  nonisolated(unsafe) let shared = box
  let threads = (0..<cpus).map { cpu in
    Thread {
      for index in 0..<each {
        let result = shared.write(
          .ipc, .info, cpu: UInt64(cpu),
          at: { clock.add(1, ordering: .relaxed).newValue }, "cpu \(cpu) entry \(index)")
        if result == .stored { stored.add(1, ordering: .relaxed) }
      }
      finished.add(1, ordering: .relaxed)
    }
  }
  threads.forEach { $0.start() }
  var seen = [[Int]](repeating: [], count: cpus)
  var lastTime: UInt64 = 0
  var ordered = true
  var done = false
  while true {
    // Read the flag before the drain, so the last pass sees every record.
    done = finished.load(ordering: .relaxed) == cpus
    let taken = box.take()
    #expect(taken.end == .empty)
    for (time, _, _, text) in taken.entries {
      if time <= lastTime { ordered = false }
      lastTime = time
      let words = text.split(separator: " ")
      guard words.count == 4, let cpu = Int(words[1]), let index = Int(words[3]), cpu < cpus
      else {
        Issue.record("torn record: \(text)")
        continue
      }
      seen[cpu].append(index)
    }
    if done { break }
  }
  // Every record the kernel says it stored arrived once, whole, in each
  // CPU's own order and in the order of its timestamp.
  #expect(seen.map(\.count).reduce(0, +) == stored.load(ordering: .relaxed))
  #expect(seen.allSatisfy { $0 == $0.sorted() && Set($0).count == $0.count })
  #expect(ordered)
  #expect(Int(box.view.lost) == cpus * each - stored.load(ordering: .relaxed))
}

@Test func kernelLogWaitingPublicationIsExplicitAndExactlyOnce() throws {
  let box = try #require(TestLog(capacity: 64))
  #expect(!box.view.waiting)
  #expect(box.writeDetailed(.boot, .info, cpu: 0, at: { 1 }, "awake").result == .stored)

  box.view.announceWaiting()
  #expect(box.view.waiting)
  // A disabled entry is refused before touching the transport or its waiting word.
  var filter = KernelLogFilter(defaultLevel: nil)
  filter.set(.boot, minimum: .info)
  #expect(box.install(filter, cpu: 0))
  let disabled = box.writeDetailed(.boot, .debug, cpu: 0, at: { 3 }, "disabled")
  #expect(disabled.result == .filtered && !disabled.wakeReader && box.view.waiting)

  let waking = box.writeDetailed(.boot, .info, cpu: 0, at: { 4 }, "wake")
  #expect(waking.result == .stored && waking.wakeReader && !box.view.waiting)
  let second = box.writeDetailed(.boot, .info, cpu: 0, at: { 5 }, "again")
  #expect(second.result == .stored && !second.wakeReader && !box.view.waiting)
  #expect(box.view.head() == 3 && box.view.lost == 0)
}
