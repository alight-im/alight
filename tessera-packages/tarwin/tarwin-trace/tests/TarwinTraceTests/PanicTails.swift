import Testing

@testable import TarwinTrace

/// The fixed-shape log record the panic composition appends after the live
/// ring's own tail. These tests of the trace tail format need only the
/// record's shape; the panic package owns and tests the payload's encoding.
private func terminalCauseRecord() -> [UInt8] {
  guard var writer = KernelLogProducer(capacity: 64) else {
    preconditionFailure("a one-record producer must exist")
  }
  var record = [UInt8](repeating: 0, count: Int(KernelLogWireLayout.recordBytes))
  let result = writer.recordBytes(
    .panic, .fault, filter: KernelLogFilter(defaultLevel: .trace), monotonic: { 900 },
    length: 56, readByte: { _ in 0 }, tail: { 0 },
    writeByte: { slot, index, value in
      if slot == 0, index < KernelLogWireLayout.recordBytes { record[Int(index)] = value }
    }, publish: { _ in })
  guard case .stored = result else { preconditionFailure("the terminal record must compose") }
  return record
}

/// A stopped two-ring machine: the live kernel log and trace rings behind the
/// snapshot interface the panic record is written from.
private final class Machine: PanicSnapshots {
  let log: TestLog
  let rings: TestRings
  var trace: KernelTraceTail
  let cpus: UInt32
  let terminalLogRecord = terminalCauseRecord()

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
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    if offset == 0 { return UInt8(truncatingIfNeeded: (cpu % 4) + 1) }
    return UInt8(truncatingIfNeeded: cpu)
  }
  func frameCount(cpu: UInt32) -> UInt16 { 1 }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 { 0xffff_8000_0000_0000 }
  var ringLogBytes: UInt64 { log.log.tailBytes }
  var logBytes: UInt64 { ringLogBytes + UInt64(terminalLogRecord.count) }
  var traceBytes: UInt64 { trace.byteCount }
  func logByte(_ offset: UInt64) -> UInt8 {
    if offset < ringLogBytes { return log.log.tailByte(offset) }
    return terminalLogRecord[Int(offset - ringLogBytes)]
  }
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
    panicLogTailEntry(length: length, fromNewest: index, byte: { tail[Int($0)] }).flatMap { entry in
      if index == 0, entry.category == .panic, entry.level == .fault, entry.length == 56 {
        return nil
      }
      return String(decoding: (0..<Int(entry.length)).map { entry.bytes[$0] }, as: UTF8.self)
    }
  }
}

/// Keep a committed record well-formed after a test deliberately changes its
/// payload. This isolates tail-evidence validation from checksum validation.
private func resealPanicRecord(_ bytes: inout [UInt8]) {
  let length =
    Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
  var crc = crcByte(crcByte(0xffff_ffff, bytes[2]), bytes[3])
  for index in Int(PanicLayout.header)..<length {
    crc = crcByte(crc, bytes[index])
  }
  let digest = crc ^ 0xffff_ffff
  for index in 0..<4 {
    bytes[8 + index] = UInt8((digest >> (index * 8)) & 255)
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

// The collector finds both tails in a committed record without knowing how
// many CPUs it holds, and finds none in a record that is not committed whole.
@Test func aCommittedRecordSaysWhereItsTailsAre() throws {
  let machine = try #require(Machine(cpus: 3))
  #expect(machine.log.write(.boot, .info, cpu: 0, at: { 1 }, "started") == .stored)
  #expect(machine.wake(cpu: 2, thread: 9, at: 1) == .stored)
  machine.freeze()
  var bytes = [UInt8](repeating: 0, count: 65_536)
  #expect(
    capturePanic(
      .kernelAssertionFailed, machine, capacity: UInt64(bytes.count),
      put: { bytes[Int($0)] = $1 }, persist: {}, mirrorCommitted: { _ in false }) == .ramOnly)
  let tails = try #require(panicRecordTails(UInt64(bytes.count), { bytes[Int($0)] }))
  let whole = try #require(machine.capture(capacity: bytes.count))
  let log = Array(bytes[Int(tails.logOffset)..<Int(tails.logOffset + tails.logBytes)])
  let trace = Array(bytes[Int(tails.traceOffset)..<Int(tails.traceOffset + tails.traceBytes)])
  #expect(log == whole.log && trace == whole.trace)
  #expect(texts(in: log) == ["started"])
  #expect(threads(in: trace, cpus: 3) == [[], [], [9]])

  // One damaged byte anywhere in the tails, or a record never committed.
  var damaged = bytes
  damaged[Int(tails.traceOffset)] ^= 1
  #expect(panicRecordTails(UInt64(damaged.count), { damaged[Int($0)] }) == nil)
  var open = bytes
  open[0] = 0
  #expect(panicRecordTails(UInt64(open.count), { open[Int($0)] }) == nil)
}

// A checksum-valid record whose tail bytes are not canonical log or trace
// evidence is not archived or cleared as a boot-failure record.
@Test func archivalValidationRejectsMalformedTailEvidence() throws {
  let machine = try #require(Machine(cpus: 2))
  #expect(machine.log.write(.boot, .info, cpu: 0, at: { 1 }, "started") == .stored)
  #expect(machine.wake(cpu: 1, thread: 9, at: 1) == .stored)
  machine.freeze()
  var bytes = [UInt8](repeating: 0, count: 65_536)
  #expect(
    capturePanic(
      .kernelAssertionFailed, machine, capacity: UInt64(bytes.count),
      put: { bytes[Int($0)] = $1 }, persist: {}, mirrorCommitted: { _ in false }) == .ramOnly)
  let tails = try #require(panicRecordTails(UInt64(bytes.count), { bytes[Int($0)] }))
  #expect(validatePanicRecordEvidence(UInt64(bytes.count), { bytes[Int($0)] }) != nil)

  var malformedTrace = bytes
  let traceRecord = Int(
    tails.traceOffset + tails.traceBytes - PanicTraceTailLayout.itemBytes
      + PanicTraceTailLayout.cpuBytes)
  malformedTrace[traceRecord] = 0xff
  resealPanicRecord(&malformedTrace)
  #expect(panicSize(UInt64(malformedTrace.count), { malformedTrace[Int($0)] }) != 0)
  #expect(validatePanicRecordEvidence(UInt64(malformedTrace.count), { malformedTrace[Int($0)] }) == nil)

  var wrongCPU = bytes
  wrongCPU[Int(tails.traceOffset + tails.traceBytes - PanicTraceTailLayout.itemBytes)] = 0
  resealPanicRecord(&wrongCPU)
  #expect(panicSize(UInt64(wrongCPU.count), { wrongCPU[Int($0)] }) != 0)
  #expect(validatePanicRecordEvidence(UInt64(wrongCPU.count), { wrongCPU[Int($0)] }) == nil)

  var malformedLog = bytes
  let logRecord = Int(tails.logOffset + tails.logBytes - KernelLogWireLayout.recordBytes)
  malformedLog[logRecord] = 0xff
  resealPanicRecord(&malformedLog)
  #expect(panicSize(UInt64(malformedLog.count), { malformedLog[Int($0)] }) != 0)
  #expect(validatePanicRecordEvidence(UInt64(malformedLog.count), { malformedLog[Int($0)] }) == nil)

  // A structurally valid log tail whose last record is not the appended
  // panic-cause record is not the record composition's exact evidence.
  var wrongTerminal = bytes
  wrongTerminal[logRecord + 1] = KernelCategory.boot.rawValue
  resealPanicRecord(&wrongTerminal)
  #expect(panicSize(UInt64(wrongTerminal.count), { wrongTerminal[Int($0)] }) != 0)
  #expect(validatePanicRecordEvidence(UInt64(wrongTerminal.count), { wrongTerminal[Int($0)] }) == nil)

  var began = false
  var finished = false
  #expect(
    !collectPanic(
      UInt64(malformedTrace.count), { malformedTrace[Int($0)] },
      beginArchive: { _ in
        began = true
        return true
      },
      archiveByte: { _, _ in true },
      finishArchive: {
        finished = true
        return true
      },
      { _, _ in }, {}))
  #expect(!began && !finished)
  #expect(malformedTrace[0] == PanicLayout.committed)
}

// Section 28.4 with no logger or trace service running: the rings are
// unattended, so they keep the newest entries and the panic tails end at the
// moment of the panic rather than at the moment the rings first filled.
@Test func unattendedRingsKeepTheirNewestRecordsForThePanicTails() throws {
  let machine = try #require(Machine(cpus: 2))
  #expect(machine.log.unattended(true))
  #expect(machine.rings.unattended(true))
  let logCapacity = machine.log.capacity()
  let traceCapacity = machine.rings.capacity()
  let written = logCapacity * 3 + 5
  for index in 0..<written {
    #expect(machine.log.write(.sched, .info, cpu: 0, at: { UInt64(index) }, "entry \(index)") == .stored)
    #expect(machine.wake(cpu: 1, thread: UInt64(index + 1), at: UInt64(index)) == .stored)
  }
  machine.freeze()
  let record = try #require(machine.capture(capacity: 1 << 20))
  let kept = texts(in: record.log)
  #expect(kept.count == logCapacity)
  #expect(kept == (0..<logCapacity).map { "entry \(written - 1 - $0)" })
  let held = threads(in: record.trace, cpus: 2)
  #expect(held[0].isEmpty)
  #expect(held[1] == (0..<traceCapacity).map { UInt64(written - $0) })
  // Nothing was lost by the kernel's own account either.
  #expect(machine.log.view.lost == 0)
  #expect(try #require(machine.rings.view(1)).lost == 0)
}

// When a service starts reading, the rings stop giving up records: it finds
// whole records from the tail the kernel left, in order, and a ring it does
// not drain refuses new records again.
@Test func aServiceThatAttendsFindsTheNewestRecordsAndLosesNoneAfterwards() throws {
  let machine = try #require(Machine(cpus: 1))
  #expect(machine.rings.unattended(true))
  let capacity = machine.rings.capacity()
  for thread in 1...(capacity + 10) {
    #expect(machine.wake(cpu: 0, thread: UInt64(thread), at: UInt64(thread)) == .stored)
  }
  #expect(machine.rings.unattended(false))
  // Full, and now the service's to empty.
  #expect(machine.wake(cpu: 0, thread: 9_999, at: 9_999) == .full)
  let view = try #require(machine.rings.view(0))
  var tail = view.tail()
  let taken = drainRecords(view, from: &tail).compactMap { record -> UInt64? in
    guard case .wakeUp(let thread, _)? = KernelEvent(record) else { return nil }
    return thread
  }
  #expect(taken == ((capacity + 10 - taken.count + 1)...(capacity + 10)).map { UInt64($0) })
  #expect(taken.count >= capacity - 1)
  #expect(machine.wake(cpu: 0, thread: 10_000, at: 10_000) == .stored)

  #expect(machine.log.unattended(true))
  let logCapacity = machine.log.capacity()
  for index in 0..<(logCapacity + 3) {
    #expect(machine.log.write(.vm, .info, cpu: 0, at: { UInt64(index) }, "e\(index)") == .stored)
  }
  #expect(machine.log.unattended(false))
  #expect(machine.log.write(.vm, .info, cpu: 0, at: { 1_000 }, "late") == .full)
}

// A service that died after writing a tail the kernel never published does
// not stop an unattended ring from recording.
@Test func anUnattendedRingIgnoresATailBeyondItsHead() throws {
  let machine = try #require(Machine(cpus: 1))
  let view = try #require(machine.rings.view(0))
  view.releaseTail(1 << 40)
  machine.log.view.releaseTail(1 << 40)
  #expect(machine.wake(cpu: 0, thread: 1, at: 1) == .full)
  #expect(machine.rings.unattended(true) && machine.log.unattended(true))
  #expect(machine.wake(cpu: 0, thread: 2, at: 2) == .stored)
  #expect(machine.log.write(.vm, .info, cpu: 0, at: { 2 }, "kept") == .stored)
  machine.freeze()
  let record = try #require(machine.capture(capacity: 65_536))
  #expect(threads(in: record.trace, cpus: 1) == [[2]])
  #expect(texts(in: record.log) == ["kept"])
}
