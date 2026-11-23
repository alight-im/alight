import Testing

@testable import TarwinTrace

/// A stopped two-ring machine: the live kernel log and trace rings behind the
/// snapshot interface the panic record is written from.
private final class Machine: PanicSnapshots {
  let log: TestLog
  let rings: TestRings
  var trace: KernelTraceTail
  let cpus: UInt32

  init?(cpus: UInt64, logCapacity: UInt64 = 64, traceCapacity: UInt64 = 64) {
    guard let log = TestLog(capacity: logCapacity),
      let rings = TestRings(cpus: cpus, capacity: traceCapacity)
    else { return nil }
    self.log = log
    self.rings = rings
    self.cpus = UInt32(cpus)
    trace = rings.rings.tail()
    _ = rings.enable(.wake)
  }

  /// Every CPU but the panicking one is stopped: read the tails from here on.
  func freeze() { trace = rings.rings.tail() }

  func wake(cpu: UInt64, thread: UInt64, at: UInt64) -> KernelTraceEmitResult {
    rings.emit(.wake, cpu: cpu, at: { at }) { .wakeUp(thread: thread, wakerThread: 0) }
  }

  var cpuCount: UInt32 { cpus }
  func registerByteCount(cpu: UInt32) -> UInt32 { 8 }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 { UInt8(truncatingIfNeeded: cpu) }
  func frameCount(cpu: UInt32) -> UInt16 { 1 }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 { 0xffff_8000_0000_0000 }
  var logBytes: UInt64 { log.log.tailBytes }
  var traceBytes: UInt64 { trace.byteCount }
  func logByte(_ offset: UInt64) -> UInt8 { log.log.tailByte(offset) }
  func traceByte(_ offset: UInt64) -> UInt8 { trace.byte(offset) }

  /// The panic record written into `capacity` bytes, and its log and trace
  /// tail sections as the crash service finds them.
  func capture(capacity: Int) -> (log: [UInt8], trace: [UInt8])? {
    var bytes = [UInt8](repeating: 0, count: capacity)
    guard
      capturePanic(
        .kernelAssertionFailed, self, capacity: UInt64(capacity), put: { bytes[Int($0)] = $1 },
        persist: {}, mirrorCommitted: { _ in false }) == .ramOnly
    else { return nil }
    let size = Int(panicSize(UInt64(capacity), { bytes[Int($0)] }))
    var sections = [UInt8: [UInt8]]()
    var at = Int(PanicLayout.header)
    while at + 5 <= size {
      let length =
        Int(bytes[at + 1]) | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) << 16
        | Int(bytes[at + 4]) << 24
      guard at + 5 + length <= size else { return nil }
      sections[bytes[at]] = Array(bytes[(at + 5)..<(at + 5 + length)])
      at += 5 + length
    }
    guard let log = sections[3], let trace = sections[4] else { return nil }
    return (log, trace)
  }
}

/// The woken threads a trace tail holds for each CPU, newest first.
private func threads(in tail: [UInt8], cpus: Int) -> [[UInt64]] {
  var found = [[UInt64]](repeating: [], count: cpus)
  let length = UInt64(tail.count)
  for index in 0..<panicTraceTailItems(length: length) {
    guard
      let item = panicTraceTailItem(length: length, fromNewest: index, byte: { tail[Int($0)] }),
      case .wakeUp(let thread, _)? = KernelEvent(item.record), Int(item.cpu) < cpus
    else { continue }
    found[Int(item.cpu)].append(thread)
  }
  return found
}

/// The texts a log tail holds, newest first.
private func texts(in tail: [UInt8]) -> [String] {
  let length = UInt64(tail.count)
  return (0..<panicLogTailEntries(length: length)).compactMap { index in
    panicLogTailEntry(length: length, fromNewest: index, byte: { tail[Int($0)] }).map { entry in
      String(decoding: (0..<Int(entry.length)).map { entry.bytes[$0] }, as: UTF8.self)
    }
  }
}

// Section 28.4: the panic record holds the tail of the kernel log and of the
// kernel trace as the rings held them when the machine stopped.
@Test func aPanicRecordCarriesWhatTheLogAndEveryCPUsTraceRingHeld() throws {
  let machine = try #require(Machine(cpus: 3))
  for index in 0..<5 {
    #expect(machine.log.write(.sched, .info, cpu: 0, at: { UInt64(index) }, "tick \(index)") == .stored)
  }
  // CPU 0 traced four wake-ups, CPU 1 none, CPU 2 two.
  for thread in 10..<14 { #expect(machine.wake(cpu: 0, thread: UInt64(thread), at: 1) == .stored) }
  for thread in 20..<22 { #expect(machine.wake(cpu: 2, thread: UInt64(thread), at: 1) == .stored) }
  machine.freeze()

  let record = try #require(machine.capture(capacity: 65_536))
  #expect(texts(in: record.log) == ["tick 4", "tick 3", "tick 2", "tick 1", "tick 0"])
  #expect(threads(in: record.trace, cpus: 3) == [[13, 12, 11, 10], [], [21, 20]])
}

// The tails are what the rings hold, not what the services have yet to take:
// a record the service already read is still evidence.
@Test func recordsTheServicesAlreadyTookAreStillInThePanicTails() throws {
  let machine = try #require(Machine(cpus: 2))
  let view = try #require(machine.rings.view(1))
  var taken: UInt64 = 0
  for thread in 1...100 {
    #expect(machine.wake(cpu: 1, thread: UInt64(thread), at: UInt64(thread)) == .stored)
    #expect(drainRecords(view, from: &taken).count == 1)
  }
  machine.freeze()
  let record = try #require(machine.capture(capacity: 65_536))
  let held = threads(in: record.trace, cpus: 2)
  #expect(held[0].isEmpty)
  // The ring wrapped: it holds its newest records and nothing older.
  #expect(held[1].count == Int(machine.rings.rings.capacity))
  #expect(held[1] == (1...100).reversed().prefix(held[1].count).map { UInt64($0) })
}

// A record too small for the whole trace tail keeps every CPU's newest
// records, not the whole history of one CPU.
@Test func aCutTraceTailKeepsTheNewestRecordsOfEveryCPU() throws {
  let cpus = 4
  let machine = try #require(Machine(cpus: UInt64(cpus)))
  for cpu in 0..<cpus {
    for index in 0..<40 {
      #expect(machine.wake(cpu: UInt64(cpu), thread: UInt64(1_000 + cpu * 100 + index), at: 1) == .stored)
    }
  }
  machine.freeze()
  let whole = try #require(machine.capture(capacity: 65_536))
  #expect(threads(in: whole.trace, cpus: cpus).allSatisfy { $0.count == 40 })

  let cut = try #require(machine.capture(capacity: 1_024))
  #expect(cut.trace.count < whole.trace.count)
  let kept = threads(in: cut.trace, cpus: cpus)
  let fewest = try #require(kept.map(\.count).min())
  #expect(fewest >= 1)
  for cpu in 0..<cpus {
    // Each CPU keeps a run of its newest records, and no CPU keeps more than
    // one record beyond another.
    #expect(kept[cpu].count <= fewest + 1)
    #expect(kept[cpu] == (0..<kept[cpu].count).map { UInt64(1_000 + cpu * 100 + 39 - $0) })
  }
}

// A cut log tail is read from its end: the newest entries are whole.
@Test func aCutLogTailKeepsItsNewestEntriesWhole() throws {
  let machine = try #require(Machine(cpus: 1))
  for index in 0..<30 {
    #expect(machine.log.write(.vm, .info, cpu: 0, at: { UInt64(index) }, "fault \(index)") == .stored)
  }
  machine.freeze()
  let cut = try #require(machine.capture(capacity: 2_048))
  let kept = texts(in: cut.log)
  #expect(!kept.isEmpty && kept.count < 30)
  #expect(kept == (0..<kept.count).map { "fault \(29 - $0)" })
}

// Bytes that are not a tail's records are not read as records.
@Test func damagedTailBytesAreNotReadAsRecords() throws {
  let machine = try #require(Machine(cpus: 1))
  #expect(machine.wake(cpu: 0, thread: 7, at: 1) == .stored)
  #expect(machine.log.write(.vm, .info, cpu: 0, at: { 1 }, "fault") == .stored)
  machine.freeze()
  let record = try #require(machine.capture(capacity: 65_536))
  #expect(threads(in: record.trace, cpus: 1) == [[7]])
  var trace = record.trace
  trace[Int(PanicTraceTailLayout.cpuBytes)] ^= 0xff
  #expect(threads(in: trace, cpus: 1) == [[]])
  var log = record.log
  log[0] ^= 0xff
  #expect(texts(in: log).isEmpty)
  #expect(panicTraceTailItem(length: 0, fromNewest: 0, byte: { _ in 0 }) == nil)
  #expect(panicLogTailEntry(length: 0, fromNewest: 0, byte: { _ in 0 }) == nil)
}
