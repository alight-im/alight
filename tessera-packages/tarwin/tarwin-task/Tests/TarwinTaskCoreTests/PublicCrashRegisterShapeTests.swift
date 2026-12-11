import TarwinTaskCore
import Testing

private func withShapeWords<T>(
  count: Int, _ body: (UnsafeBufferPointer<UInt64>) throws -> T
) rethrows -> T {
  try [UInt64](repeating: 0, count: count).withUnsafeBufferPointer(body)
}

private func publicVector(_ isa: TaskISA) -> PublicCrashRegisterVector? {
  withShapeWords(count: PublicCrashRegisterShape.wordCount(for: isa)) { words in
    PublicCrashRegisterVector(isa: isa, words: words)
  }
}

@Test func publicCrashRegisterWidthsMatchEveryISA() {
  #expect(PublicCrashRegisterShape.wordCount(for: .aarch64) == 34)
  #expect(PublicCrashRegisterShape.wordCount(for: .x64) == 27)
  #expect(PublicCrashRegisterShape.wordCount(for: .rv64) == 32)
  for isa in [TaskISA.aarch64, .x64, .rv64] {
    let count = PublicCrashRegisterShape.wordCount(for: isa)
    withShapeWords(count: count) { words in
      #expect(PublicCrashRegisterShape.validate(isa: isa, words: words))
      #expect(PublicCrashRegisterVector(isa: isa, words: words) != nil)
    }
    withShapeWords(count: count - 1) { words in
      #expect(!PublicCrashRegisterShape.validate(isa: isa, words: words))
      #expect(PublicCrashRegisterVector(isa: isa, words: words) == nil)
    }
  }
}

@Test func diagnosticProjectionUsesExactPublicOrderWhereComplete() {
  let aarch64Diagnostic = (0..<40).map { UInt64($0) }
  aarch64Diagnostic.withUnsafeBufferPointer { diagnostic in
    guard let vector = PublicCrashRegisterVector(projectingDiagnostic: .aarch64, words: diagnostic)
    else {
      Issue.record("aarch64 diagnostic projection refused")
      return
    }
    #expect(vector.wordCount == 34)
    #expect(vector.word(at: 0) == 0)
    #expect(vector.word(at: 30) == 30)
    #expect(vector.word(at: 31) == 31)
    #expect(vector.word(at: 32) == 32)
    #expect(vector.word(at: 33) == 33)
    #expect(vector.word(at: 34) == nil)
  }

  let rv64Diagnostic = (100..<137).map { UInt64($0) }
  rv64Diagnostic.withUnsafeBufferPointer { diagnostic in
    guard let vector = PublicCrashRegisterVector(projectingDiagnostic: .rv64, words: diagnostic)
    else {
      Issue.record("rv64 diagnostic projection refused")
      return
    }
    #expect(vector.wordCount == 32)
    #expect(vector.word(at: 0) == diagnostic[31])
    #expect(vector.word(at: 1) == diagnostic[0])
    #expect(vector.word(at: 31) == diagnostic[30])
    #expect(vector.word(at: 32) == nil)
  }

  let x64Diagnostic = [UInt64](repeating: 1, count: 27)
  x64Diagnostic.withUnsafeBufferPointer { diagnostic in
    // Equal width is not semantic equality: x64's diagnostic snapshot is in
    // trap-frame order and lacks several public user-register words.
    #expect(PublicCrashRegisterVector(projectingDiagnostic: .x64, words: diagnostic) == nil)
  }
}

@Test func diagnosticMessagesAndBackingEvidenceUseTotalProjectionOnly() {
  for isa in [TaskISA.aarch64, .rv64] {
    let diagnosticCount = ExceptionRegisterSnapshotShape.wordCount(for: isa)
    let diagnostic = (0..<diagnosticCount).map { UInt64($0 + 1) }
    diagnostic.withUnsafeBufferPointer { registers in
      withShapeWords(count: 0) { backtrace in
        guard let message = ExceptionMessage(
          kind: .breakpoint, faultingAddress: 0x1000,
          registers: registers, backtrace: backtrace)
        else {
          Issue.record("diagnostic message constructor refused exact input")
          return
        }
        #expect(message.copyPublicCrashRegisters(isa: isa) != nil)
        #expect(BackingFailureEvidence(
          projectingDiagnostic: isa, faultingAddress: 0x1000,
          diagnosticRegisters: registers, backtrace: backtrace) != nil)
      }
    }
  }

  let x64Diagnostic = [UInt64](repeating: 1, count: ExceptionRegisterSnapshotShape.wordCount(for: .x64))
  x64Diagnostic.withUnsafeBufferPointer { registers in
    withShapeWords(count: 0) { backtrace in
      guard let message = ExceptionMessage(
        kind: .breakpoint, faultingAddress: 0x1000,
        registers: registers, backtrace: backtrace)
      else {
        Issue.record("x64 diagnostic message constructor refused exact input")
        return
      }
      #expect(message.copyPublicCrashRegisters(isa: .x64) == nil)
      #expect(BackingFailureEvidence(
        projectingDiagnostic: .x64, faultingAddress: 0x1000,
        diagnosticRegisters: registers, backtrace: backtrace) == nil)
    }
  }
}

@Test func isaCheckedOfferWriteRejectsWrongISABeforeByteOne() {
  var bytes = [UInt8](repeating: 0xA5, count: 256)
  let outcome = withShapeWords(count: 0) { backtrace -> ExceptionOfferWireWriteOutcome? in
    guard let vector = publicVector(.x64) else { return nil }
    return bytes.withUnsafeMutableBytes { output in
      ExceptionOfferWire.write(
        exchange: 1, kind: .breakpoint, isa: .aarch64,
        lane: .thread(threadKoid: 10), threadKoid: 10, processKoid: 20,
        faultingAddress: 0, registers: vector, backtrace: backtrace,
        into: output)
    }
  }
  #expect(outcome == .refused(.registerWidthMismatch(expected: 34, actual: 27)))
  #expect(bytes.allSatisfy { $0 == 0xA5 })
}

@Test func isaCheckedCrashReportWriteRejectsWrongISABeforeByteOne() {
  var bytes = [UInt8](repeating: 0xA5, count: 256)
  let outcome = withShapeWords(count: 0) { backtrace -> CrashReportWireWriteOutcome? in
    guard let vector = publicVector(.rv64) else { return nil }
    return bytes.withUnsafeMutableBytes { output in
      CrashReportWire.write(
        cause: .memoryError, isa: .x64, threadKoid: 10,
        faultingAddress: 0, registers: vector, backtrace: backtrace,
        into: output)
    }
  }
  #expect(outcome == .refused(.registerWidthMismatch(expected: 27, actual: 32)))
  #expect(bytes.allSatisfy { $0 == 0xA5 })
}

@Test func isaCheckedWritersAcceptEveryExactVector() {
  for isa in [TaskISA.aarch64, .x64, .rv64] {
    var offerBytes = [UInt8](repeating: 0xA5, count: 512)
    var reportBytes = [UInt8](repeating: 0xA5, count: 512)
    let outcomes = withShapeWords(count: 0) { backtrace -> (
      ExceptionOfferWireWriteOutcome, CrashReportWireWriteOutcome
    )? in
      guard let vector = publicVector(isa) else { return nil }
      let offer = offerBytes.withUnsafeMutableBytes { output in
        ExceptionOfferWire.write(
          exchange: 1, kind: .breakpoint, isa: isa,
          lane: .thread(threadKoid: 10), threadKoid: 10, processKoid: 20,
          faultingAddress: 0, registers: vector, backtrace: backtrace,
          into: output)
      }
      let report = reportBytes.withUnsafeMutableBytes { output in
        CrashReportWire.write(
          cause: .exception(.breakpoint), isa: isa, threadKoid: 10,
          faultingAddress: 0, registers: vector, backtrace: backtrace,
          into: output)
      }
      return (offer, report)
    }
    guard let outcomes, case .written = outcomes.0, case .written = outcomes.1 else {
      Issue.record("ISA-checked writes refused: \(String(describing: outcomes))")
      continue
    }
  }
}
