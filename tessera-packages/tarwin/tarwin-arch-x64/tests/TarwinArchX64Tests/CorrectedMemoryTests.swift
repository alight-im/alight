import TarwinArchX64
import Testing

private let correctedStatus: UInt64 = 0x9c00_0000_0000_009f

private func correctedPage(
  _ status: UInt64, _ address: UInt64 = 0x1234_5004, _ misc: UInt64 = 0x80,
  _ bits: UInt8 = 36
) -> UInt64? {
  x64CorrectedMemoryPage(status: status, address: address, misc: misc, physicalBits: bits)
}

@Test func attributesOnlyUnambiguousCorrectedPhysicalMemoryReports() {
  #expect(correctedPage(correctedStatus) == 0x1234_5000)
  #expect(correctedPage(correctedStatus ^ 0x30, 0x1234_5fff, 0x8c) == 0x1234_5000)
  // Every memory-controller channel and the filter bit are architectural
  // memory-error encodings, as is corrected-error-count syndrome.
  #expect(correctedPage(0x9c00_0000_0000_0080) == 0x1234_5000)
  #expect(correctedPage(0x9c00_0000_0000_00ff) == 0x1234_5000)
  #expect(correctedPage(correctedStatus | 0x1000) == 0x1234_5000)
  #expect(correctedPage(correctedStatus | (UInt64(3) << 38)) == 0x1234_5000)
  // Model-specific syndrome does not make the physical page ambiguous.
  #expect(correctedPage(correctedStatus | (UInt64(1) << 16)) == 0x1234_5000)
  #expect(correctedPage(correctedStatus & ~(UInt64(1) << 60)) == 0x1234_5000)

  for bit in [63, 62, 61, 59, 58, 57, 56, 55, 8] {
    #expect(correctedPage(correctedStatus ^ (UInt64(1) << bit)) == nil)
  }
  #expect(correctedPage(correctedStatus, 1 << 36) == nil)
  #expect(correctedPage(correctedStatus, 0, 0) == nil)
  #expect(correctedPage(correctedStatus, 0, 0x8d) == nil)
  #expect(correctedPage(correctedStatus, 0, 0x80, 0) == nil)
}

private func action(
  _ status: UInt64 = correctedStatus, address: UInt64 = 0x1234_5004,
  misc: UInt64 = 0x80, bits: UInt8 = 36,
  evidence: X64MCAMemoryControllerEvidence = .intelArchitecturalErrorCode,
  ownership: X64MemoryErrorOwnership = .userOnly, count: UInt64 = 0, threshold: UInt64 = 3
) -> X64MemoryErrorAction? {
  x64MemoryErrorAction(
    status: status, address: address, misc: misc, physicalBits: bits,
    evidence: evidence, ownership: ownership, correctedErrorCount: count,
    retirementThreshold: threshold)
}

@Test func countsCorrectedIntelMemoryErrorsAndRetiresAtThreshold() {
  let counted = action(count: 1)
  #expect(
    counted
      == X64MemoryErrorAction(physicalPage: 0x1234_5000, countCorrected: true))

  let retired = action(count: 2)
  #expect(
    retired
      == X64MemoryErrorAction(
        physicalPage: 0x1234_5000, countCorrected: true, retirePage: true))

  // Overflow means preceding reports were lost, but this valid report is
  // still counted; the resulting value is deliberately conservative.
  #expect(action(correctedStatus | (UInt64(1) << 62), count: 2)?.retirePage == true)

  // Coarser-than-page granularity cannot be attributed to one frame.
  #expect(
    action(misc: 0x8d)
      == X64MemoryErrorAction(physicalPage: nil, diagnosticOnly: true))
}

@Test func uncorrectedMemoryErrorsFollowSection185Ownership() {
  let uncorrected = correctedStatus | (UInt64(1) << 61)
  #expect(
    action(uncorrected)
      == X64MemoryErrorAction(
        physicalPage: 0x1234_5000, retirePage: true, terminateUserMappings: true))

  for ownership in [X64MemoryErrorOwnership.kernel, .unknown] {
    #expect(
      action(uncorrected, ownership: ownership)
        == X64MemoryErrorAction(physicalPage: 0x1234_5000, panic: true))
  }
  #expect(
    action(uncorrected, misc: 0x8d)
      == X64MemoryErrorAction(physicalPage: nil, panic: true))

  // Processor-context corruption is never containable by user-page retirement.
  #expect(
    action(correctedStatus | (UInt64(1) << 57))
      == X64MemoryErrorAction(physicalPage: 0x1234_5000, panic: true))
}

@Test func amdUMCErrorsUseTrustedBankEvidenceAndDeferredPoisonSeverity() {
  #expect(
    action(evidence: .amdUnifiedMemoryController)?.countCorrected == true)
  #expect(
    action(evidence: .amdUnifiedMemoryController, count: 2)?.retirePage == true)

  for bit in [UInt8(44), 43] {
    let amdFatal = correctedStatus | (UInt64(1) << bit)
    #expect(
      action(amdFatal, evidence: .amdUnifiedMemoryController)
        == X64MemoryErrorAction(
          physicalPage: 0x1234_5000, retirePage: true, terminateUserMappings: true))
  }

  // Nonzero AMD XEC is not one of the memory-controller classes Tarwin can
  // contain, and the Intel architectural code is required on Intel evidence.
  #expect(
    action(
      correctedStatus | (UInt64(1) << 16), evidence: .amdUnifiedMemoryController)
      == nil)
  #expect(action(correctedStatus & ~UInt64(0x80)) == nil)
  #expect(action(threshold: 0) == nil)
}
