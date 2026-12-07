import TarwinBoot
import TarwinDebugImage
import TarwinPanic
import TarwinPanicRecovery
import TarwinTrace
import TarwinUpdate
import Testing

// Tarwin §30.3, "export diagnostics", from what `tarboot` hands the recovery
// kernel: the boot information block, its memory map and the memory they
// name.

/// One valid kernel log record, then another, oldest first.
private func validLogTail() -> [UInt8] {
  var bytes: [UInt8] = []
  for stamp in [100, 200] as [UInt64] {
    let entry = KernelLogEntry(
      monotonicNanos: stamp, category: .boot, level: .info, length: 0, truncated: false)
    var record = [UInt8](repeating: 0, count: Int(KernelLogWireLayout.recordBytes))
    encodeKernelLogRecord(entry) { record[Int($0)] = $1 }
    bytes += record
  }
  // The panic composition's appended cause record ends the tail. The trace
  // validator proves its fixed shape; recovery decodes this payload as the
  // lockup the record's fixed cause section names.
  let terminal = KernelLogEntry(
    monotonicNanos: 300, category: .panic, level: .fault, length: 56, truncated: false)
  var record = [UInt8](repeating: 0, count: Int(KernelLogWireLayout.recordBytes))
  encodeKernelLogRecord(terminal) { record[Int($0)] = $1 }
  let cause = PanicCause.lockup(.hard, cpu: 1, detectedBy: 0, stalledNanoseconds: 900)
  PanicCauseEncoding.encode(cause, time: 300) { record[32 + $0] = $1 }
  bytes += record
  return bytes
}

/// One valid trace-tail row of `cpuCount` CPUs, in CPU order.
private func validTraceTail(cpuCount: UInt32 = 4) -> [UInt8] {
  var bytes: [UInt8] = []
  for cpu in 0..<cpuCount {
    for index in 0..<4 {
      bytes.append(UInt8(truncatingIfNeeded: cpu >> (index * 8)))
    }
    var record = [UInt8](repeating: 0, count: Int(KernelTraceWireLayout.recordBytes))
    let encoded = encodeKernelTraceRecord(
      TraceRecord(monotonicNanos: 100 + UInt64(cpu), kind: .contextSwitch, subject: 1, value: 2)
    ) { record[Int($0)] = $1 }
    precondition(encoded)
    bytes += record
  }
  return bytes
}

/// A stopped machine of `cpuCount` CPUs for `capturePanic`.
private struct Stopped: PanicSnapshots {
  var cpuCount: UInt32 = 4
  var logTail: [UInt8]
  var traceTail: [UInt8]

  init(logTail: [UInt8] = validLogTail(), traceTail: [UInt8] = validTraceTail()) {
    self.logTail = logTail
    self.traceTail = traceTail
  }

  var logBytes: UInt64 { UInt64(logTail.count) }
  var traceBytes: UInt64 { UInt64(traceTail.count) }
  func registerByteCount(cpu: UInt32) -> UInt32 { 264 }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    if offset == 0 { return UInt8(truncatingIfNeeded: cpu + 1) }
    return UInt8(truncatingIfNeeded: cpu &* 31 &+ offset)
  }
  func frameCount(cpu: UInt32) -> UInt16 { 12 }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 { 0xffff_8000_0000_0000 + UInt64(index) * 8 }
  func logByte(_ offset: UInt64) -> UInt8 { logTail[Int(offset)] }
  func traceByte(_ offset: UInt64) -> UInt8 { traceTail[Int(offset)] }
}

/// Physical memory: a few extents, each read counted, everything else not
/// memory.
private final class Machine {
  var extents: [(base: UInt64, bytes: [UInt8])] = []
  /// Every address a read touched.
  var touched: [ClosedRange<UInt64>] = []
  var unreadable: [ClosedRange<UInt64>] = []

  func place(_ bytes: [UInt8], at base: UInt64) { extents.append((base, bytes)) }

  func read(_ address: UInt64, _ into: UnsafeMutableRawBufferPointer) -> Bool {
    guard into.count > 0 else { return true }
    let last = address + UInt64(into.count) - 1
    touched.append(address...last)
    guard !unreadable.contains(where: { $0.overlaps(address...last) }),
      let extent = extents.first(where: {
        address >= $0.base && last < $0.base + UInt64($0.bytes.count)
      })
    else { return false }
    let start = Int(address - extent.base)
    into.copyBytes(from: extent.bytes[start..<(start + into.count)])
    return true
  }

  func touchedAnything(in range: ClosedRange<UInt64>) -> Bool {
    touched.contains { $0.overlaps(range) }
  }
}

private struct DirectMap: DiagnosticMemory {
  let machine: Machine
  mutating func read(physical address: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    machine.read(address, bytes)
  }
}

private struct Held: DiagnosticBytes {
  var bytes: [UInt8]
  mutating func byteCount() -> UInt64? { UInt64(bytes.count) }
  mutating func read(at offset: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    guard Int(offset) + into.count <= bytes.count else { return false }
    into.copyBytes(from: bytes[Int(offset)..<(Int(offset) + into.count)])
    return true
  }
}

/// An in-memory dump partition written by the production polled-writer
/// layout. The test device is deliberately small; the evidence behavior is
/// the block format and its validation, not a controller model.
private struct MemoryDumpDevice: PolledBlockDevice, ~Copyable {
  let blockBytes: UInt64
  let blockCount: UInt64
  let transfer: UnsafeMutableRawBufferPointer
  var disk: [UInt8]

  mutating func write(block: UInt64, blocks: UInt64) -> Bool {
    guard blocks != 0, block <= blockCount, blocks <= blockCount - block,
      blocks * blockBytes <= UInt64(transfer.count), let base = transfer.baseAddress
    else { return false }
    let bytes = Int(blocks * blockBytes)
    let start = Int(block * blockBytes)
    disk.replaceSubrange(
      start..<(start + bytes), with: UnsafeRawBufferPointer(start: base, count: bytes))
    return true
  }

  mutating func flush() -> Bool { true }
}

/// A valid committed dump image in a partition with unused trailing blocks.
private func committedDumpImage() -> [UInt8] {
  let blockBytes: UInt64 = 512
  let blockCount: UInt64 = 64
  let transfer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 8192, alignment: 16)
  defer {
    transfer.deallocate()
    memory.deallocate()
  }
  for index in 0..<8192 {
    memory.storeBytes(of: UInt8(truncatingIfNeeded: index * 37 + 11), toByteOffset: index, as: UInt8.self)
  }
  var device = MemoryDumpDevice(
    blockBytes: blockBytes, blockCount: blockCount, transfer: transfer,
    disk: [UInt8](repeating: 0x5a, count: Int(blockBytes * blockCount)))
  let extents = [DumpExtent(base: 128, bytes: 1000), DumpExtent(base: 4096, bytes: 2000)]
  let result = writeKernelDump(
    debugImage: true, device: &device,
    context: DumpContext(
      architecture: .x64, imageBase: 0xffff_8000_0010_0000,
      directMapBase: 0xffff_9000_0000_0000, translationRoot: 0x3000,
      monotonic: 123_456),
    extentCount: UInt64(extents.count),
    extent: { extents[Int($0)] },
    map: { extent in
      guard extent.base <= 8192, extent.bytes <= 8192 - extent.base else { return nil }
      return UnsafeRawPointer(memory + Int(extent.base))
    })
  precondition(result == .written)
  return device.disk
}

/// The exact byte length of `committedDumpImage`'s committed dump, without
/// the trailing blocks its partition holds. The two test extents fit their
/// table in one block, so the payload starts at block two.
private func committedDumpExactBytes(_ image: [UInt8]) -> Int {
  guard
    let evidence = validateKernelDumpEvidence(capacity: UInt64(image.count), byte: {
      $0 < UInt64(image.count) ? image[Int($0)] : nil
    })
  else {
    Issue.record("the test writer did not produce a valid dump")
    return 0
  }
  return Int(evidence.bytes)
}

private let mapAddress: UInt64 = 0x1_0000
private let usableBase: UInt64 = 0x10_0000
private let regionBase: UInt64 = 0x4000_0000
private let regionBytes = 0x2_0000
private let eventLogAddress: UInt64 = 0x7000_0000

private func mapEntry(_ base: UInt64, _ length: UInt64, type: UInt32) -> [UInt8] {
  var entry: [UInt8] = []
  for word in [base, length, UInt64(type), 0] {
    entry += (0..<8).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
  }
  return entry
}

/// A committed record of a four-CPU panic, as `capturePanic` writes it.
private func committedRecord(capacity: Int = regionBytes, stopped: Stopped = Stopped()) -> [UInt8] {
  var region = [UInt8](repeating: 0, count: capacity)
  let result = capturePanic(
    .lockupDetected, stopped, capacity: UInt64(capacity), put: { region[Int($0)] = $1 },
    persist: {}, mirrorCommitted: { _ in false })
  precondition(result == .ramOnly)
  return region
}

/// A device whose panic-record extent holds `region` and whose boot
/// information block names `record` as the previous kernel's.
private func device(
  region: [UInt8], record: UInt64 = regionBase, eventLog: [UInt8] = content(9, 3000)
) -> (Machine, BootInfo) {
  let machine = Machine()
  let map =
    mapEntry(usableBase, 0x10_0000, type: 0)
    + mapEntry(regionBase, UInt64(region.count), type: 9)
    + mapEntry(0x5000_0000, 0x1000, type: 1)
  machine.place(map, at: mapAddress)
  machine.place([UInt8](repeating: 0x5a, count: 0x10_0000), at: usableBase)
  machine.place(region, at: regionBase)
  // What follows the extent in memory is not the record's.
  machine.place([UInt8](repeating: 0xee, count: 4096), at: regionBase + UInt64(region.count))
  machine.place(eventLog, at: eventLogAddress)
  var info = emptyBootInfo()
  info.mapAddress = mapAddress
  info.mapCount = 3
  info.panicRecord = record
  info.logAddress = eventLog.isEmpty ? 0 : eventLogAddress
  info.logSize = UInt64(eventLog.count)
  info.slot = 2
  return (machine, info)
}

private func content(_ seed: UInt8, _ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ Int(seed)) }
}

private typealias Source = BootDiagnosticSource<DirectMap, Held, NoDiagnosticBytes>
private typealias DumpSource = BootDiagnosticSource<DirectMap, Held, Held>

private func source(_ machine: Machine, _ info: BootInfo, log: [UInt8] = content(4, 900)) -> Source {
  BootDiagnosticSource(
    info: info, memory: DirectMap(machine: machine), recoveryLog: Held(bytes: log),
    kernelDump: NoDiagnosticBytes())
}

private func dumpSource(
  _ machine: Machine, _ info: BootInfo, dump: [UInt8], log: [UInt8] = content(4, 900)
) -> DumpSource {
  BootDiagnosticSource(
    info: info, memory: DirectMap(machine: machine), recoveryLog: Held(bytes: log),
    kernelDump: Held(bytes: dump))
}

private func export<Source: DiagnosticSource>(
  _ from: inout Source, scratch: Int = 512, image: KernelImageKind = .release
) -> (DiagnosticExportReport, ModelSink) {
  let world = RecoveryWorld()
  var sink = ModelSink()
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: scratch, alignment: 8)
  defer { memory.deallocate() }
  let report = exportDiagnostics(
    session: recoverySession(image), source: &from, sink: &sink, authority: world.world.authority,
    bootSets: &world.world.bootSets, slots: &world.world.slots, scratch: memory)
  return (report, sink)
}

@Suite struct BootDiagnosticsTests {
  @Test func thePreviousKernelsRecordIsExportedAsItWasCommitted() {
    let region = committedRecord()
    let length = Int(panicSize(UInt64(region.count)) { region[Int($0)] })
    #expect(length > 0 && length < region.count)
    let eventLog = content(9, 3000)
    let (machine, info) = device(region: region, eventLog: eventLog)
    var from = source(machine, info)
    let (report, sink) = export(&from)

    #expect(report.contains(report.exported, .panicRecord))
    let record = sink.kept[DiagnosticArtifact.panicRecord.rawValue]
    #expect(record == Array(region[0..<length]))
    #expect(sink.digests[DiagnosticArtifact.panicRecord.rawValue] == digest(Array(region[0..<length])))
    // What was exported is a record the next reader accepts whole.
    if let record {
      #expect(panicRecordCause(UInt64(record.count)) { record[Int($0)] } == .lockupDetected)
    }
    #expect(sink.kept[DiagnosticArtifact.measurementLog.rawValue] == eventLog)
    #expect(sink.kept[DiagnosticArtifact.recoveryLog.rawValue] == content(4, 900))
    #expect(report.contains(report.exported, .slotState))
    #expect(report.contains(report.withheld, .kernelDump))
    #expect(report.failed == 0 && report.absent == 0)
    // Exporting leaves the record for the next normal boot's logger.
    #expect(machine.extents.first { $0.base == regionBase }?.bytes == region)
    // Nothing but the map, the extent and the event log was read.
    #expect(!machine.touchedAnything(in: usableBase...(usableBase + 0xf_ffff)))
    let past = regionBase + UInt64(region.count)
    #expect(!machine.touchedAnything(in: past...(past + 4095)))
  }

  @Test func aChecksumValidRecordWithMalformedTailEvidenceIsNotExported() {
    // The bytes are committed with their checksum already covering these
    // malformed tails, so `panicSize` alone accepts the record. Exporting it
    // as boot-failure evidence would preserve a partial interpretation as
    // fact; the exact evidence reader refuses it before the first byte.
    let stopped = Stopped(logTail: content(7, 600), traceTail: content(9, 360))
    let region = committedRecord(stopped: stopped)
    #expect(panicSize(UInt64(region.count)) { region[Int($0)] } != 0)
    let (machine, info) = device(region: region)
    var from = source(machine, info)
    #expect(from.size(of: .panicRecord) == nil)
    let (report, sink) = export(&from)
    #expect(report.contains(report.absent, .panicRecord))
    #expect(sink.kept[DiagnosticArtifact.panicRecord.rawValue] == nil)
    #expect(report.contains(report.exported, .measurementLog))
  }

  @Test func theSameRecordIsExportedThroughAnyScratchSize() {
    let region = committedRecord()
    let (machine, info) = device(region: region)
    var kept: [[UInt8]?] = []
    for scratch in [48, 100, 4096, 1 << 17] {
      var from = source(machine, info)
      kept.append(export(&from, scratch: scratch).1.kept[DiagnosticArtifact.panicRecord.rawValue])
    }
    #expect(kept[0] != nil && kept.allSatisfy { $0 == kept[0] })
  }

  @Test func aRegionWithoutACommittedRecordHasNoneToExport() {
    let whole = committedRecord()
    let length = Int(panicSize(UInt64(whole.count)) { whole[Int($0)] })
    var torn = whole
    torn[length / 2] ^= 0x10
    var uncommitted = whole
    uncommitted[0] = 0
    // A record cut short by the end of the extent.
    let cut = Array(whole[0..<(length - 1)])
    for region in [[UInt8](repeating: 0, count: regionBytes), torn, uncommitted, cut] {
      let (machine, info) = device(region: region)
      var from = source(machine, info)
      #expect(from.size(of: .panicRecord) == nil)
      var byte: UInt8 = 0
      #expect(!withUnsafeMutableBytes(of: &byte) { from.read(.panicRecord, at: 0, into: $0) })
      let (report, sink) = export(&from)
      #expect(report.contains(report.absent, .panicRecord))
      #expect(sink.kept[DiagnosticArtifact.panicRecord.rawValue] == nil)
      // The rest still goes.
      #expect(report.contains(report.exported, .measurementLog))
      #expect(report.contains(report.exported, .recoveryLog))
      let past = regionBase + UInt64(region.count)
      #expect(!machine.touchedAnything(in: past...(past + 4095)))
    }
  }

  @Test func anAddressOutsideThePanicRecordExtentIsNotRead() {
    // A committed record sits in ordinary memory and the block points at it.
    let record = committedRecord(capacity: 0x1_0000)
    let (machine, info) = device(region: [UInt8](repeating: 0, count: regionBytes), record: usableBase)
    machine.extents.removeAll { $0.base == usableBase }
    machine.place(record + [UInt8](repeating: 0, count: 0xf_0000), at: usableBase)
    var from = source(machine, info)
    #expect(from.size(of: .panicRecord) == nil)
    #expect(!machine.touchedAnything(in: usableBase...(usableBase + 0xf_ffff)))

    // No address at all: the extent is not searched for a record.
    let (other, without) = device(region: committedRecord(), record: 0)
    var none = source(other, without)
    #expect(none.size(of: .panicRecord) == nil)
    #expect(!other.touchedAnything(in: regionBase...(regionBase + UInt64(regionBytes) - 1)))
  }

  @Test func aRecordThatStartsInsideTheExtentIsHeldToItsEnd() {
    let record = committedRecord(capacity: 0x8000)
    let length = Int(panicSize(0x8000) { record[Int($0)] })
    // Placed so that it ends exactly at the extent's end, and then one byte
    // further, where its last byte is outside the extent.
    for (shift, held) in [(0, true), (1, false)] {
      var region = [UInt8](repeating: 0, count: regionBytes)
      let start = regionBytes - length + shift
      region.replaceSubrange(start..<regionBytes, with: record[0..<(length - shift)])
      let (machine, info) = device(region: region, record: regionBase + UInt64(start))
      var from = source(machine, info)
      #expect((from.size(of: .panicRecord) != nil) == held)
      if held {
        #expect(export(&from).1.kept[DiagnosticArtifact.panicRecord.rawValue] == Array(record[0..<length]))
      }
      let past = regionBase + UInt64(regionBytes)
      #expect(!machine.touchedAnything(in: past...(past + 4095)))
    }
  }

  @Test func memoryThatCannotBeReadCostsOnlyItsOwnArtifact() {
    let region = committedRecord()
    let (machine, info) = device(region: region)
    // Part of the record is not readable: there is no record to export.
    machine.unreadable = [(regionBase + 256)...(regionBase + 300)]
    var from = source(machine, info)
    var (report, sink) = export(&from)
    #expect(report.contains(report.absent, .panicRecord))
    #expect(report.contains(report.exported, .measurementLog))

    // The event log stops being readable part of the way through.
    machine.unreadable = [(eventLogAddress + 2000)...(eventLogAddress + 2100)]
    from = source(machine, info)
    (report, sink) = export(&from)
    #expect(report.contains(report.exported, .panicRecord))
    #expect(report.contains(report.failed, .measurementLog))
    #expect(sink.abandoned == [.measurementLog])
    #expect(sink.kept[DiagnosticArtifact.measurementLog.rawValue] == nil)
    #expect(report.contains(report.exported, .recoveryLog))

    // A memory map that cannot be read: the block's address is not believed.
    machine.unreadable = [mapAddress...(mapAddress + 95)]
    from = source(machine, info)
    machine.touched = []
    #expect(from.size(of: .panicRecord) == nil)
    #expect(!machine.touchedAnything(in: regionBase...(regionBase + UInt64(regionBytes) - 1)))
  }

  @Test func aDeviceWithoutAnEventLogReportsItAbsent() {
    let (machine, info) = device(region: committedRecord(), eventLog: [])
    var from = source(machine, info)
    let (report, _) = export(&from)
    #expect(report.contains(report.absent, .measurementLog))
    #expect(report.contains(report.exported, .panicRecord))

    // An extent that wraps the address space names no memory.
    var wrapped = info
    wrapped.logAddress = UInt64.max - 10
    wrapped.logSize = 100
    var other = source(machine, wrapped)
    #expect(other.size(of: .measurementLog) == nil)
  }

  @Test func readsAreHeldToWhatTheArtifactHolds() {
    let region = committedRecord()
    let length = panicSize(UInt64(region.count)) { region[Int($0)] }
    let (machine, info) = device(region: region)
    var from = source(machine, info)
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 1)
    defer { buffer.deallocate() }
    let outcome1 = from.read(.panicRecord, at: length - 64, into: buffer)
    #expect(outcome1)
    let outcome2 = from.read(.panicRecord, at: length - 63, into: buffer)
    #expect(!outcome2)
    let outcome3 = from.read(.panicRecord, at: UInt64.max - 8, into: buffer)
    #expect(!outcome3)
    let outcome4 = from.read(.measurementLog, at: 3000 - 64, into: buffer)
    #expect(outcome4)
    let outcome5 = from.read(.measurementLog, at: 3000 - 63, into: buffer)
    #expect(!outcome5)
    let outcome6 = from.read(.measurementLog, at: UInt64.max - 8, into: buffer)
    #expect(!outcome6)
    let outcome7 = from.read(.kernelDump, at: 0, into: buffer)
    #expect(!outcome7)
  }

  @Test func aCommittedDumpIsExportedOnlyThroughItsExactImageLength() {
    let image = committedDumpImage()
    let exact = committedDumpExactBytes(image)
    #expect(exact > 0 && exact < image.count)
    let (machine, info) = device(region: committedRecord())
    var from = dumpSource(machine, info, dump: image)
    #expect(from.size(of: .kernelDump) == UInt64(exact))

    let (report, sink) = export(&from, image: .debug)
    #expect(report.contains(report.exported, .kernelDump))
    #expect(sink.kept[DiagnosticArtifact.kernelDump.rawValue] == Array(image[..<exact]))
    #expect(sink.kept[DiagnosticArtifact.kernelDump.rawValue]?.count != image.count)

    // Reads stop at the end of the committed image even though the partition
    // holds further blocks.
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 1)
    defer { buffer.deallocate() }
    let insideImage = from.read(.kernelDump, at: UInt64(exact - 32), into: buffer)
    let pastImage = from.read(.kernelDump, at: UInt64(exact - 31), into: buffer)
    #expect(insideImage)
    #expect(!pastImage)
  }

  @Test func aCorruptOrTornDumpIsAbsentEvidence() {
    let valid = committedDumpImage()
    var corrupt = valid
    // The two extents fit their table in one block, so the payload starts at
    // byte 1024. One flipped payload byte invalidates the whole image.
    corrupt[1024] ^= 0xff
    let torn = Array(valid[..<(committedDumpExactBytes(valid) - 1)])
    for image in [corrupt, torn] {
      let (machine, info) = device(region: committedRecord())
      var from = dumpSource(machine, info, dump: image)
      #expect(from.size(of: .kernelDump) == nil)
      var byte: UInt8 = 0
      #expect(!withUnsafeMutableBytes(of: &byte) { from.read(.kernelDump, at: 0, into: $0) })
      let (report, sink) = export(&from, image: .debug)
      #expect(report.contains(report.absent, .kernelDump))
      #expect(sink.kept[DiagnosticArtifact.kernelDump.rawValue] == nil)
      #expect(report.contains(report.exported, .panicRecord))
    }
  }
}
