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
  _ sink: inout ModelSink, scratch: Int = 512
) -> DiagnosticExportReport {
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: scratch, alignment: 8)
  defer { memory.deallocate() }
  return exportDiagnostics(
    session: session, source: &source, sink: &sink, authority: device.world.authority,
    bootSets: &device.world.bootSets, slots: &device.world.slots, scratch: memory)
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
    for scratch in [48, 100, 4096, 65536] {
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
}
