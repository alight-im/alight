import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinRecoveryInspect
import TarwinUpdate
import Testing

// Host inspection of recovery diagnostics: exact validation first, canonical
// rendering second. These tests pin the complete report text because operators
// and downstream tooling compare evidence reports byte-for-byte.

private func auditArtifact(_ events: [RecoveryAuditEvent], capacity entries: Int) -> [UInt8] {
  var backing = [UInt8](repeating: 0, count: recoveryLogHeaderBytes + entries * recoveryLogEntryBytes)
  var artifact: [UInt8] = []
  backing.withUnsafeMutableBytes { memory in
    guard var log = MemoryRecoveryLog(memory: memory) else { return }
    for event in events { log.note(event) }
    guard let count = log.byteCount() else { return }
    artifact = [UInt8](repeating: 0, count: Int(count))
    artifact.withUnsafeMutableBytes { output in
      _ = log.read(at: 0, into: output)
    }
  }
  return artifact
}

@Suite struct RecoveryInspectTests {
  @Test func recoveryLogRenderingIsCanonicalAndDecodesEveryOperation() throws {
    let artifact = auditArtifact(
      [
        RecoveryAuditEvent(kind: .boot, outcome: .started, subject: 2, detail: 1),
        RecoveryAuditEvent(kind: .status, outcome: .started, subject: 1, detail: 0),
        RecoveryAuditEvent(kind: .status, outcome: .answered),
        RecoveryAuditEvent(kind: .recover, outcome: .started, subject: 2, detail: 0),
        RecoveryAuditEvent(kind: .recover, outcome: .interrupted, subject: 0x301, detail: 0x2000),
        RecoveryAuditEvent(kind: .recover, outcome: .finished, subject: 1, detail: 0x10101),
        RecoveryAuditEvent(kind: .erase, outcome: .started, subject: 3, detail: 32),
        RecoveryAuditEvent(kind: .erase, outcome: .refused, subject: 1, detail: 2),
        RecoveryAuditEvent(kind: .erase, outcome: .interrupted, subject: 3, detail: 2),
        RecoveryAuditEvent(kind: .export, outcome: .finished, subject: 0x411, detail: 0x208),
        RecoveryAuditEvent(kind: .restart, outcome: .refused, subject: 1),
        RecoveryAuditEvent(kind: .rejected, outcome: .refused, subject: 3),
        RecoveryAuditEvent(kind: .erase, outcome: .finished, subject: 0),
      ], capacity: 16)
    let expected = """
      recovery-log revision=1 entries=13 first-sequence=0 next-sequence=13 dropped=0
      entry sequence=0 kind=boot outcome=started subject=0x2 detail=0x1 boot-slot=recovery image=debug
      entry sequence=1 kind=status outcome=started subject=0x1 detail=0x0 request=status payload-bytes=0
      entry sequence=2 kind=status outcome=answered subject=0x0 detail=0x0
      entry sequence=3 kind=recover outcome=started subject=0x2 detail=0x0 request=recover payload-bytes=0
      entry sequence=4 kind=recover outcome=interrupted subject=0x301 detail=0x2000 interrupted-slot=B artifact=system-delta offset=0x2000
      entry sequence=5 kind=recover outcome=finished subject=0x1 detail=0x10101 next-slot=B slot-a=restored slot-b=unrecovered slot-state-rebuilt=true
      entry sequence=6 kind=erase outcome=started subject=0x3 detail=0x20 request=erase payload-bytes=32
      entry sequence=7 kind=erase outcome=refused subject=0x1 detail=0x2 credential-verdict=locked-out
      entry sequence=8 kind=erase outcome=interrupted subject=0x3 detail=0x2 stopped-at=discard-user-data
      entry sequence=9 kind=export outcome=finished subject=0x411 detail=0x208 exported=panic-record+recovery-log absent=measurement-log withheld=slot-state failed=kernel-dump
      entry sequence=10 kind=restart outcome=refused subject=0x1 detail=0x0 restart-refused=true
      entry sequence=11 kind=rejected outcome=refused subject=0x3 detail=0x0 rejection=checksum
      entry sequence=12 kind=erase outcome=finished subject=0x0 detail=0x0 erased=true

      """
    #expect(artifact.withUnsafeBytes { renderRecoveryLogArtifact($0) } == expected)
  }

  @Test func recoveryLogRenderingKeepsNewestRingEntriesInSequenceAtScale() throws {
    let capacity = 1024
    let events = (0..<5000).map {
      RecoveryAuditEvent(kind: .status, outcome: .answered, subject: UInt64($0), detail: 0x5a)
    }
    let artifact = auditArtifact(events, capacity: capacity)
    let rendered = artifact.withUnsafeBytes { renderRecoveryLogArtifact($0) }
    let first = "entry sequence=3976 kind=status outcome=answered subject=0xf88 detail=0x5a\n"
    let last = "entry sequence=4999 kind=status outcome=answered subject=0x1387 detail=0x5a\n"
    #expect(
      rendered?.contains("entries=1024 first-sequence=3976 next-sequence=5000 dropped=3976") == true
        && rendered?.contains(first) == true && rendered?.hasSuffix(last) == true
        && rendered?.filter({ $0 == "\n" }).count == 1025)
  }

  @Test func recoveryLogRenderingRefusesDamagedEvidence() throws {
    var artifact = auditArtifact(
      [RecoveryAuditEvent(kind: .restart, outcome: .answered)], capacity: 2)
    artifact[recoveryLogHeaderBytes + 7] = 1
    #expect(artifact.withUnsafeBytes { renderRecoveryLogArtifact($0) } == nil)
  }

  @Test func slotStateRenderingIsCanonicalAndPreservesUnknownResetEvidence() throws {
    let device = RecoveryWorld()
    var artifact = [UInt8](repeating: 0, count: slotStateArtifactBytes)
    let written = artifact.withUnsafeMutableBytes { output in
      writeSlotStateArtifact(
        authority: device.world.authority, bootSets: &device.world.bootSets,
        slots: &device.world.slots, watchdogResetIndication: true, into: output)
    }
    #expect(written)
    let expected = """
      slot-state revision=2 protected-state=present slot-a-boot-set=verified slot-b-boot-set=verified watchdog-indication=known
      active-slot=A recovery-requested=false developer-mode=false
      slot A tries=0 confirmed=false boot-set-security-version=7
      slot B tries=0 confirmed=false boot-set-security-version=7
      security-floor=5
      watchdog-reset=true

      """
    #expect(artifact.withUnsafeBytes { renderSlotStateArtifact($0) } == expected)
  }

  @Test func slotStateRenderingReadsRevisionOneAndRefusesDamage() throws {
    let device = RecoveryWorld()
    var artifact = [UInt8](repeating: 0, count: slotStateArtifactBytes)
    _ = artifact.withUnsafeMutableBytes { output in
      writeSlotStateArtifact(
        authority: device.world.authority, bootSets: &device.world.bootSets,
        slots: &device.world.slots, watchdogResetIndication: false, into: output)
    }
    var revisionOne = Array(artifact[0..<48])
    revisionOne[4] = 1
    revisionOne[5] &= 7
    let rendered = revisionOne.withUnsafeBytes { renderSlotStateArtifact($0) }
    artifact[48] = 2
    #expect(
      rendered?.contains("slot-state revision=1") == true
        && rendered?.contains("watchdog-reset=unknown") == true
        && artifact.withUnsafeBytes { renderSlotStateArtifact($0) } == nil)
  }

  private static func littleEndian32(_ value: UInt32) -> [UInt8] {
    (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
  }

  private static func measurementLog() -> [UInt8] {
    let banks: [UInt8] = [11, 0, 32, 0]
    let spec = Array("Spec ID Event03".utf8) + [0] + littleEndian32(0) + [0, 2, 0, 2]
      + littleEndian32(1) + banks + [0]
    let header = littleEndian32(0) + littleEndian32(3) + Array(repeating: UInt8(0), count: 20)
      + littleEndian32(UInt32(spec.count)) + spec
    func event(_ pcr: UInt32, sha256Start: UInt8, descending: Bool, payload: [UInt8]) -> [UInt8] {
      littleEndian32(pcr) + littleEndian32(13) + littleEndian32(1) + [11, 0]
        + (0..<32).map { descending ? sha256Start &- UInt8($0) : sha256Start &+ UInt8($0) }
        + littleEndian32(UInt32(payload.count)) + payload
    }
    return header + event(8, sha256Start: 0, descending: false, payload: Array("Tarwin boot set".utf8))
      + event(9, sha256Start: 255, descending: true, payload: [0, 1, 2])
  }

  @Test func measurementLogRenderingIsCanonicalAndKeepsBinaryPayloadsRaw() throws {
    let log = Self.measurementLog()
    let expected = """
      measurement-log format=crypto-agile entries=2 first-event-offset=65
      event index=0 pcr=8 type=0x0000000d sha256=000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f payload-bytes=15 payload=54617277696e20626f6f7420736574 payload-text="Tarwin boot set"
      event index=1 pcr=9 type=0x0000000d sha256=fffefdfcfbfaf9f8f7f6f5f4f3f2f1f0efeeedecebeae9e8e7e6e5e4e3e2e1e0 payload-bytes=3 payload=000102

      """
    #expect(log.withUnsafeBytes { renderMeasurementLogArtifact($0) } == expected)
  }

  @Test func measurementLogRenderingRefusesTrailingOrDamagedEvidence() throws {
    var trailing = Self.measurementLog()
    trailing.append(0)
    var damaged = Self.measurementLog()
    damaged[65] = 24
    #expect(
      trailing.withUnsafeBytes { renderMeasurementLogArtifact($0) } == nil
        && damaged.withUnsafeBytes { renderMeasurementLogArtifact($0) } == nil)
  }
}
