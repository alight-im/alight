import TarwinPanicRecovery
import Testing

// Tarwin §30.3 and PN-024: the recovery kernel's own bounded log, in the form
// diagnostics export. Behavior is asserted: chronology, overwrite policy,
// malformed-input rejection and constant append shape, not incidental magic.

@Test func memoryRecoveryLogExportsChronologicalNewestEntriesAtScale() {
  var backing = [UInt8](repeating: 0, count: recoveryLogHeaderBytes + 4 * recoveryLogEntryBytes)
  backing.withUnsafeMutableBytes { memory in
    guard var log = MemoryRecoveryLog(memory: memory) else {
      Issue.record("the log did not accept enough memory")
      return
    }
    #expect(log.byteCount() == UInt64(recoveryLogHeaderBytes))
    for index in 0..<20_000 {
      log.note(
        RecoveryAuditEvent(
          kind: .status, outcome: .answered, subject: UInt64(index), detail: 0x5a))
    }
    guard let count = log.byteCount() else {
      Issue.record("the log header became unreadable")
      return
    }
    #expect(count == UInt64(recoveryLogHeaderBytes + 4 * recoveryLogEntryBytes))
    var artifact = [UInt8](repeating: 0, count: Int(count))
    artifact.withUnsafeMutableBytes { output in
      let readOutcome = log.read(at: 0, into: output)
      #expect(readOutcome)
    }
    artifact.withUnsafeBytes { bytes in
      #expect(validateRecoveryLogArtifact(bytes))
      #expect(recoveryLogArtifactEntryCount(bytes) == 4)
      for retained in 0..<4 {
        let entry = readRecoveryLogArtifactEntry(bytes, index: UInt32(retained))
        #expect(entry?.sequence == UInt64(19_996 + retained))
        #expect(entry?.subject == UInt64(19_996 + retained))
        #expect(entry?.detail == 0x5a)
      }
    }
  }
}

@Test func memoryRecoveryLogReadsArtifactWindowsAcrossTheRing() {
  var backing = [UInt8](repeating: 0, count: recoveryLogHeaderBytes + 3 * recoveryLogEntryBytes)
  backing.withUnsafeMutableBytes { memory in
    guard var log = MemoryRecoveryLog(memory: memory) else {
      Issue.record("the log did not accept enough memory")
      return
    }
    for index in 0..<7 {
      log.note(RecoveryAuditEvent(kind: .export, outcome: .finished, subject: UInt64(index)))
    }
    guard let count = log.byteCount() else {
      Issue.record("the log header became unreadable")
      return
    }
    var whole = [UInt8](repeating: 0, count: Int(count))
    whole.withUnsafeMutableBytes { output in
      let readOutcome = log.read(at: 0, into: output)
      #expect(readOutcome)
    }
    // Start inside the second retained entry and finish inside the third, so
    // the read crosses one ring boundary when the logical entries are copied.
    let start = recoveryLogHeaderBytes + recoveryLogEntryBytes / 2
    let length = recoveryLogEntryBytes + 11
    var window = [UInt8](repeating: 0, count: length)
    window.withUnsafeMutableBytes { output in
      let windowRead = log.read(at: UInt64(start), into: output)
      #expect(windowRead)
    }
    #expect(window == Array(whole[start..<(start + length)]))
    var tooLong = [UInt8](repeating: 0, count: Int(count) + 1)
    tooLong.withUnsafeMutableBytes { output in
      let overlongRead = log.read(at: 0, into: output)
      #expect(!overlongRead)
    }
  }
}

@Test func recoveryLogValidationRejectsDamagedArtifacts() {
  var backing = [UInt8](repeating: 0, count: recoveryLogHeaderBytes + 2 * recoveryLogEntryBytes)
  backing.withUnsafeMutableBytes { memory in
    guard var log = MemoryRecoveryLog(memory: memory) else {
      Issue.record("the log did not accept enough memory")
      return
    }
    log.note(RecoveryAuditEvent(kind: .restart, outcome: .answered))
    guard let count = log.byteCount() else { return }
    var artifact = [UInt8](repeating: 0, count: Int(count))
    artifact.withUnsafeMutableBytes { output in
      let readOutcome = log.read(at: 0, into: output)
      #expect(readOutcome)
    }
    artifact.withUnsafeBytes { #expect(validateRecoveryLogArtifact($0)) }

    var reserved = artifact
    reserved[10] = 1
    reserved.withUnsafeBytes { #expect(!validateRecoveryLogArtifact($0)) }

    var sequence = artifact
    sequence[40] ^= 1
    sequence.withUnsafeBytes { #expect(!validateRecoveryLogArtifact($0)) }

    var trailing = artifact
    trailing.append(0)
    trailing.withUnsafeBytes { #expect(!validateRecoveryLogArtifact($0)) }

    var kind = artifact
    kind[recoveryLogHeaderBytes + 4] = 0xff
    kind[recoveryLogHeaderBytes + 5] = 0xff
    kind.withUnsafeBytes { #expect(!validateRecoveryLogArtifact($0)) }
  }
}

@Test func memoryRecoveryLogNeverExportsCredentialBytesItWasNotGiven() {
  var backing = [UInt8](repeating: 0, count: recoveryLogHeaderBytes + 2 * recoveryLogEntryBytes)
  backing.withUnsafeMutableBytes { memory in
    guard var log = MemoryRecoveryLog(memory: memory) else { return }
    // The operation supplies only its byte count as detail. A secret-looking
    // pattern absent from every field must remain absent from the artifact.
    log.note(RecoveryAuditEvent(kind: .erase, outcome: .started, subject: 4, detail: 32))
    guard let count = log.byteCount() else { return }
    var artifact = [UInt8](repeating: 0, count: Int(count))
    artifact.withUnsafeMutableBytes { output in
      let readOutcome = log.read(at: 0, into: output)
      #expect(readOutcome)
    }
    let secret: [UInt8] = [0xde, 0xad, 0xbe, 0xef]
    #expect(!artifact.windows(ofCount: secret.count).contains(secret))
  }
}

private extension Array where Element == UInt8 {
  func windows(ofCount count: Int) -> [[UInt8]] {
    guard self.count >= count else { return [] }
    return (0...(self.count - count)).map { Array(self[$0..<($0 + count)]) }
  }
}
