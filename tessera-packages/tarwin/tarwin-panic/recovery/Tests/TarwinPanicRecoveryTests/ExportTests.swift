import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate
import Testing

// Tarwin §30.3: "export diagnostics".

private func content(_ seed: UInt8, _ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ Int(seed)) }
}

private func source() -> ModelDiagnostics {
  var source = ModelDiagnostics()
  source.held[DiagnosticArtifact.panicRecord.rawValue] = content(1, 10_000)
  source.held[DiagnosticArtifact.kernelDump.rawValue] = content(2, 5000)
  source.held[DiagnosticArtifact.measurementLog.rawValue] = content(3, 700)
  source.held[DiagnosticArtifact.recoveryLog.rawValue] = content(4, 64)
  return source
}

private func export(
  _ device: RecoveryWorld, _ session: borrowing RecoverySession, _ source: inout ModelDiagnostics,
  _ sink: inout ModelSink, scratch: Int = 512, watchdogResetIndication: Bool? = nil
) -> DiagnosticExportReport {
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: scratch, alignment: 8)
  defer { memory.deallocate() }
  return exportDiagnostics(
    session: session, source: &source, sink: &sink, authority: device.world.authority,
    bootSets: &device.world.bootSets, slots: &device.world.slots,
    watchdogResetIndication: watchdogResetIndication, scratch: memory)
}

@Suite struct ExportTests {
  @Test func aReleaseKernelExportsEverythingButTheDumpByteForByte() {
    let device = RecoveryWorld()
    let session = recoverySession(.release)
    var from = source()
    var sink = ModelSink()
    let before = device.contents
    let report = export(device, session, &from, &sink)

    for artifact in [DiagnosticArtifact.panicRecord, .measurementLog, .recoveryLog] {
      #expect(report.contains(report.exported, artifact))
      #expect(sink.kept[artifact.rawValue] == from.held[artifact.rawValue])
      #expect(sink.digests[artifact.rawValue] == digest(from.held[artifact.rawValue]!))
    }
    #expect(report.contains(report.exported, .slotState))
    #expect(report.contains(report.withheld, .kernelDump))
    #expect(sink.kept[DiagnosticArtifact.kernelDump.rawValue] == nil)
    #expect(!from.asked.contains(.kernelDump))
    #expect(report.failed == 0 && report.absent == 0)
    #expect(sink.abandoned.isEmpty)
    // Exporting reads; it consumes nothing.
    #expect(device.contentsUnchanged(since: before))
    #expect(device.world.slots.writes == 0)
  }

  @Test func aDebugKernelExportsTheDumpToo() {
    let device = RecoveryWorld()
    let session = recoverySession(.debug)
    var from = source()
    var sink = ModelSink()
    let report = export(device, session, &from, &sink)
    #expect(report.contains(report.exported, .kernelDump))
    #expect(sink.kept[DiagnosticArtifact.kernelDump.rawValue] == content(2, 5000))
    #expect(report.withheld == 0)
  }

  @Test func whatIsExportedDoesNotDependOnTheScratchSize() {
    let device = RecoveryWorld()
    let session = recoverySession(.debug)
    var kept: [[UInt8: [UInt8]]] = []
    for scratch in [56, 100, 4096, 65536] {
      var from = source()
      var sink = ModelSink()
      _ = export(device, session, &from, &sink, scratch: scratch)
      kept.append(sink.kept)
    }
    #expect(kept.allSatisfy { $0 == kept[0] && $0.count == 5 })
  }

  @Test func anAbsentOrUnreadableArtifactDoesNotStopTheOthers() {
    let device = RecoveryWorld()
    let session = recoverySession()
    var from = source()
    from.held[DiagnosticArtifact.panicRecord.rawValue] = nil
    from.unreadable.insert(DiagnosticArtifact.measurementLog.rawValue)
    var sink = ModelSink()
    let report = export(device, session, &from, &sink)
    #expect(report.contains(report.absent, .panicRecord))
    #expect(report.contains(report.failed, .measurementLog))
    #expect(sink.abandoned == [.measurementLog])
    #expect(sink.kept[DiagnosticArtifact.measurementLog.rawValue] == nil)
    #expect(report.contains(report.exported, .recoveryLog))
    #expect(report.contains(report.exported, .slotState))
  }

  @Test func aSinkThatStopsTakingBytesKeepsNothingPartial() {
    let device = RecoveryWorld()
    let session = recoverySession()
    var from = source()
    var sink = ModelSink()
    sink.refuseWrites = true
    let report = export(device, session, &from, &sink)
    #expect(report.exported == 0)
    #expect(sink.kept.isEmpty)
    #expect(sink.open == nil)
  }

  @Test func nothingIsExportedDuringAnErase() {
    let device = RecoveryWorld()
    var session = recoverySession(.debug)
    var element = ModelEraseDevice()
    element.failing = (.destroyKeys, 1)
    let stopped = Array("correct horse".utf8).withUnsafeBytes {
      eraseDevice(session: &session, credential: $0, device: &element)
    }
    #expect(stopped == .stopped(at: .destroyKeys))
    var from = source()
    var sink = ModelSink()
    let report = export(device, session, &from, &sink)
    #expect(report.exported == 0 && sink.kept.isEmpty && from.asked.isEmpty)
  }

  @Test func theSlotStateArtifactSaysWhatEachSlotIs() throws {
    let device = RecoveryWorld()
    let session = recoverySession()
    #expect(device.repair(session, .b) == .bootsNext(slot: .b, slotStateRebuilt: false))
    // Slot A's boot set no longer verifies.
    device.world.bootSets.stored[0]![60] ^= 2

    var from = source()
    var sink = ModelSink()
    _ = export(device, session, &from, &sink)
    let record = try #require(sink.kept[DiagnosticArtifact.slotState.rawValue])
    #expect(record.count == slotStateArtifactBytes)
    // The slot state it carries decodes to the device's, by tarwin-boot's decoder.
    let decoded = record[8..<(8 + protectedSlotFormatBytes)].withUnsafeBytes {
      decodeProtectedSlotConfiguration($0)
    }
    #expect(decoded == device.world.slots.configuration)
    func word(_ offset: Int) -> UInt64 {
      (0..<8).reduce(0) { $0 | UInt64(record[offset + $1]) << ($1 * 8) }
    }
    #expect(record[5] == 0b101)
    #expect(word(24) == device.world.authority.floor)
    #expect(word(32) == 0)
    #expect(word(40) == device.forB.decoded.securityVersion)

    // With slot state unreadable the record says so rather than inventing one.
    device.world.slots.configuration = nil
    var again = ModelSink()
    _ = export(device, session, &from, &again)
    let second = try #require(again.kept[DiagnosticArtifact.slotState.rawValue])
    #expect(second[5] & 1 == 0)
    #expect(second[8..<24].allSatisfy { $0 == 0 })
  }

  @Test func theSlotStateArtifactCarriesOnlyAKnownWatchdogResetIndication() throws {
    let device = RecoveryWorld()
    let session = recoverySession()
    for answer in [true, false] {
      var from = source()
      var sink = ModelSink()
      _ = export(device, session, &from, &sink, watchdogResetIndication: answer)
      let record = try #require(sink.kept[DiagnosticArtifact.slotState.rawValue])
      #expect(record[4] == 2)
      #expect(record[5] & 8 == 8)
      #expect(record[48] == (answer ? 1 : 0))
      let report = record.withUnsafeBytes { readSlotStateArtifact($0) }
      #expect(report?.watchdogReset == answer)
    }

    var from = source()
    var unknown = ModelSink()
    _ = export(device, session, &from, &unknown)
    let record = try #require(unknown.kept[DiagnosticArtifact.slotState.rawValue])
    #expect(record[5] & 8 == 0)
    #expect(record[48] == 0)
    #expect(record.withUnsafeBytes { readSlotStateArtifact($0) }?.watchdogReset == nil)

    // A torn indication byte or trailing field makes the evidence unreadable
    // rather than letting a host guess at the previous reset.
    var damaged = record
    damaged[5] |= 8
    damaged[48] = 2
    #expect(damaged.withUnsafeBytes { readSlotStateArtifact($0) } == nil)
    damaged[48] = 0
    damaged[55] = 1
    #expect(damaged.withUnsafeBytes { readSlotStateArtifact($0) } == nil)
    var reserved = record
    reserved[48] = 1
    #expect(reserved.withUnsafeBytes { readSlotStateArtifact($0) } == nil)

    // Revision 1 remains readable as older evidence and has no watchdog fact.
    let old = Array(record[0..<48])
    var revisionOne = old
    revisionOne[4] = 1
    revisionOne[5] &= 7
    let decoded = revisionOne.withUnsafeBytes { readSlotStateArtifact($0) }
    #expect(decoded != nil)
    #expect(decoded?.watchdogReset == nil)
  }

  @Test func scratchTooSmallForTheSlotStateArtifactExportsNothing() {
    let device = RecoveryWorld()
    let session = recoverySession(.debug)
    var from = source()
    var sink = ModelSink()
    let report = export(device, session, &from, &sink, scratch: slotStateArtifactBytes - 1)
    #expect(report.exported == 0)
    #expect(sink.kept.isEmpty)
    #expect(from.asked.isEmpty)
  }
}
