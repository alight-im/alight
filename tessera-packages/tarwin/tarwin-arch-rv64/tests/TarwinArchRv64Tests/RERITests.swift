import TarwinArchRv64
import Testing

private func bankInfo(_ count: UInt8 = 4) -> RvRERIBankInfo {
  guard let encoded = RvRERIBankInfo.encode(instanceID: 0x42, recordCount: count),
    let info = RvRERIBankInfo(rawValue: encoded)
  else { fatalError("test bank encoding") }
  return info
}

private func status(
  _ severity: RvRERIErrorClass, priority: UInt8 = 0, valid: Bool = true,
  containable: Bool = false, addressType: UInt8 = 1, errorCode: RvRERIErrorCode = .systemMemoryData,
  count: UInt16 = 0
) -> UInt64 {
  RvRERIStatus(
    severity: severity, priority: priority, containable: containable,
    transactionType: 4, addressType: addressType, infoValid: true,
    supplementalInfoValid: true, timestampValid: true, errorCode: errorCode,
    valid: valid, correctedErrorCount: count).rawValue
}

private struct UnavailableBank: RvRERIBankAccess {
  mutating func readRERI(at _: UInt64) -> UInt64? { nil }
  mutating func writeRERI(at _: UInt64, value _: UInt64) -> Bool { false }
}

private final class DictionaryBank: RvRERIBankAccess {
  var registers: [UInt64: UInt64]
  var writeRefusals: Set<UInt64> = []
  var narrowControlTo: UInt64?
  var afterInvalidate: (() -> Void)?

  init(_ registers: [UInt64: UInt64] = [:]) { self.registers = registers }

  func readRERI(at offset: UInt64) -> UInt64? { registers[offset] ?? 0 }

  func writeRERI(at offset: UInt64, value: UInt64) -> Bool {
    guard !writeRefusals.contains(offset) else { return false }
    var stored = value & ~RvRERIControl.writeCommandMask
    if let narrowControlTo { stored = (stored & ~UInt64(0xff)) | (value & narrowControlTo) }
    registers[offset] = stored
    if value & RvRERIControl.invalidateBit != 0 {
      let statusOffset = offset + 8
      let current = registers[statusOffset] ?? 0
      if current & RvRERIStatus.readInProgressBit != 0 {
        registers[statusOffset] = current & ~RvRERIStatus.validBit
      }
      afterInvalidate?()
    }
    if value & RvRERIControl.readInProgressBit != 0 {
      registers[offset + 8] = (registers[offset + 8] ?? 0) | RvRERIStatus.readInProgressBit
    }
    return true
  }
}

private func putRecord(
  _ bank: DictionaryBank, index: UInt8, control: UInt64 = 0, status: UInt64,
  address: UInt64 = 0x12345000, info: UInt64 = 0x11, supplemental: UInt64 = 0x22,
  timestamp: UInt64 = 0x33
) {
  guard let base = RvRERILayout.recordOffset(index: index) else { fatalError("record index") }
  bank.registers[base] = control
  bank.registers[base + 8] = status
  bank.registers[base + 16] = address
  bank.registers[base + 24] = info
  bank.registers[base + 32] = supplemental
  bank.registers[base + 40] = timestamp
}

@Test func reriLayoutAndBankHeaderAreExact() {
  #expect(RvRERILayout.bankBytes(recordCount: 1) == 128)
  #expect(RvRERILayout.bankBytes(recordCount: 63) == 4096)
  #expect(RvRERILayout.bankBytes(recordCount: 0) == nil)
  #expect(RvRERILayout.recordOffset(index: 0) == 64)
  #expect(RvRERILayout.recordOffset(index: 62) == 4032)
  #expect(RvRERILayout.recordOffset(index: 63) == nil)
  #expect(RvRERILayout.registerOffset(record: 2, register: .timestamp) == 232)

  let info = bankInfo(7)
  #expect(info.instanceID == 0x42)
  #expect(info.recordCount == 7)
  #expect(RvRERIBankInfo(rawValue: 0) == nil)
  #expect(RvRERIBankInfo(rawValue: UInt64(1) << 56) == nil)
  #expect(RvRERIBankInfo(rawValue: (UInt64(1) << 56) | (UInt64(1) << 22) | (UInt64(1) << 16)) == nil)

  #expect(RvRERIValidSummary(rawValue: 1 | (UInt64(1) << 1) | (UInt64(1) << 63)).recordIsValid(0) == true)
  #expect(RvRERIValidSummary(rawValue: 1 | (UInt64(1) << 63)).recordIsValid(62) == true)
  #expect(RvRERIValidSummary(rawValue: 0).recordIsValid(0) == nil)
  #expect(!RvRERIValidSummary(rawValue: 2).wellFormed)
}

@Test func reriControlPublicationUsesExactWarlReadback() {
  let configuration = RvRERIErrorReportingConfiguration(
    loggingEnabled: true, correctedCountingEnabled: true,
    correctedSignal: .lowPriority, deferredSignal: .highPriority,
    uncorrectedSignal: .platformSpecific)
  #expect(configuration.bits == 0xe7)
  #expect(RvRERIErrorReportingConfiguration(bits: 0xe7) == configuration)

  let info = bankInfo()
  guard let controlOffset = RvRERILayout.registerOffset(record: 1, register: .control)
  else { fatalError("control offset") }
  let customPreserved = UInt64(0x5) << 32 | UInt64(0xa) << 60
  var access = DictionaryBank([controlOffset: customPreserved | 0x80])

  #expect(rvRERIPublishErrorReporting(
    bank: info, record: 1, configuration: configuration, access: &access) == .exact)
  let written = access.registers[controlOffset] ?? 0
  #expect(written & 0xff == configuration.bits)
  #expect(written & ~(UInt64(0xff) | RvRERIControl.writeCommandMask) == customPreserved)
  #expect(written & RvRERIControl.writeCommandMask == 0)

  var narrowed = DictionaryBank([controlOffset: customPreserved])
  narrowed.narrowControlTo = 0x83
  #expect(
    rvRERIPublishErrorReporting(
      bank: info, record: 1, configuration: configuration, access: &narrowed)
      == .notAccepted(readback: configuration.bits & 0x83))

  var refusing = DictionaryBank([controlOffset: customPreserved])
  refusing.writeRefusals = [controlOffset]
  #expect(
    rvRERIPublishErrorReporting(
      bank: info, record: 1, configuration: configuration, access: &refusing) == .writeRefused)
  #expect(
    rvRERIPublishErrorReporting(
      bank: info, record: 4, configuration: configuration, access: &access) == .unavailable)
}

@Test func reriStatusDecodingAndHardwareOverwriteRulesAreArchitectural() {
  let firstCE = RvRERIStatus.hardwareWrite(existing: 0, new: status(.corrected, priority: 1))
  let first = RvRERIStatus(rawValue: firstCE)
  #expect(first.valid && first.corrected && !first.uncorrectedDeferred && !first.uncorrected)
  #expect(first.readInProgress && !first.multipleOccurrence)
  #expect(first.highestSeverity == .corrected && first.correctedErrorCount == 1)

  let repeated = RvRERIStatus.hardwareWrite(
    existing: firstCE, new: status(.corrected, priority: 1, errorCode: .cacheData))
  let same = RvRERIStatus(rawValue: repeated)
  #expect(same.multipleOccurrence && !same.readInProgress)
  #expect(same.errorCode == .systemMemoryData)
  #expect(same.correctedErrorCount == 2)

  let highPriority = RvRERIStatus.hardwareWrite(
    existing: repeated, new: status(.corrected, priority: 2, errorCode: .cacheData))
  let high = RvRERIStatus(rawValue: highPriority)
  #expect(high.errorCode == .cacheData && high.priority == 2)
  #expect(high.multipleOccurrence && high.correctedErrorCount == 3)

  let deferredWrite = RvRERIStatus.hardwareWrite(
    existing: highPriority, new: status(.uncorrectedDeferred, priority: 0, errorCode: .systemMemoryCommandAddress))
  let deferred = RvRERIStatus(rawValue: deferredWrite)
  #expect(deferred.highestSeverity == .uncorrectedDeferred)
  #expect(deferred.corrected && deferred.uncorrectedDeferred)
  #expect(!deferred.multipleOccurrence && deferred.errorCode == .systemMemoryCommandAddress)
  #expect(deferred.correctedErrorCount == 3)

  let urgentWrite = RvRERIStatus.hardwareWrite(
    existing: deferredWrite, new: status(.uncorrected, priority: 3, containable: true))
  let urgent = RvRERIStatus(rawValue: urgentWrite)
  #expect(urgent.highestSeverity == .uncorrected)
  #expect(urgent.corrected && urgent.uncorrectedDeferred && urgent.uncorrected)
  #expect(urgent.containable && urgent.priority == 3)

  let fullCount = RvRERIStatus.hardwareWrite(
    existing: status(.corrected, valid: false, count: UInt16.max), new: status(.corrected))
  #expect(RvRERIStatus(rawValue: fullCount).correctedCounterOverflow)
  #expect(RvRERIStatus(rawValue: fullCount).correctedErrorCount == 0)

  #expect(RvRERIErrorCode.systemMemoryData.isStandard)
  #expect(RvRERIErrorCode.pcieOrCXLDetected.rawValue == 27)
  #expect(RvRERIErrorCode(rawValue: 28).isReservedStandard)
  #expect(RvRERIErrorCode(rawValue: 64).isNonstandard)
}

@Test func reriConsumeInvalidatesAtomicallyAndPreservesWholeSnapshot() {
  let info = bankInfo()
  let initial = status(.corrected, priority: 1)
  let control: UInt64 = 0x55 | (UInt64(0x9) << 32)
  let access = DictionaryBank()
  putRecord(access, index: 2, control: control, status: initial)
  var variableAccess = access

  let result = rvRERIConsumeRecord(bank: info, record: 2, access: &variableAccess)
  #expect(result.outcome == .consumed)
  #expect(result.snapshot?.index == 2)
  #expect(result.snapshot?.status.rawValue == initial)
  #expect(result.snapshot?.control.rawValue == control)
  #expect(result.snapshot?.addressOrInfo == 0x12345000)
  #expect(result.snapshot?.info == 0x11)
  #expect(result.snapshot?.supplementalInfo == 0x22)
  #expect(result.snapshot?.timestamp == 0x33)
  #expect(result.finalStatus?.valid == false)
  #expect(result.finalStatus?.correctedErrorCount == 0)

  guard let controlOffset = RvRERILayout.registerOffset(record: 2, register: .control)
  else { fatalError("control offset") }
  #expect((access.registers[controlOffset] ?? 0) & RvRERIControl.writeCommandMask == 0)

  let invalid = rvRERIConsumeRecord(bank: info, record: 2, access: &variableAccess)
  #expect(invalid.outcome == .noValidRecord)
}

@Test func reriConsumeSeparatesOverwriteFromNewErrorArrival() {
  let info = bankInfo()
  let initial = status(.uncorrectedDeferred, priority: 1)
  let overwritten = status(.uncorrected, priority: 3, errorCode: .cacheData)
  let overwriteAccess = DictionaryBank()
  putRecord(overwriteAccess, index: 1, status: initial)
  guard let statusOffset = RvRERILayout.registerOffset(record: 1, register: .status)
  else { fatalError("status offset") }
  overwriteAccess.afterInvalidate = {
    overwriteAccess.registers[statusOffset] = overwritten & ~RvRERIStatus.readInProgressBit
  }
  var overwriting = overwriteAccess
  let overwrittenResult = rvRERIConsumeRecord(bank: info, record: 1, access: &overwriting)
  #expect(overwrittenResult.outcome == .overwrittenDuringRead)
  #expect(overwrittenResult.snapshot == nil)
  #expect(overwrittenResult.finalStatus?.valid == true)
  #expect(overwrittenResult.finalStatus?.readInProgress == false)
  #expect(rvRERIArmReadInProgress(bank: info, record: 1, access: &overwriting))
  #expect((overwriteAccess.registers[statusOffset] ?? 0) & RvRERIStatus.readInProgressBit != 0)

  let newErrorAccess = DictionaryBank()
  putRecord(newErrorAccess, index: 1, status: initial)
  newErrorAccess.afterInvalidate = {
    newErrorAccess.registers[statusOffset] = overwritten
  }
  var newErrorVariable = newErrorAccess
  let newResult = rvRERIConsumeRecord(bank: info, record: 1, access: &newErrorVariable)
  #expect(newResult.outcome == .consumedAndNewErrorValid)
  #expect(newResult.snapshot != nil)
  #expect(newResult.finalStatus?.valid == true)
  #expect(newResult.finalStatus?.readInProgress == true)
}

@Test func reriValidScanUsesSummaryOrBoundedStatusReads() {
  let info63 = bankInfo(63)
  var access = DictionaryBank()
  let rawStatus = status(.corrected)
  for index: UInt8 in [0, 2, 62] {
    putRecord(access, index: index, status: rawStatus)
  }
  let fallbackHeader = RvRERIBankHeader(
    vendorAndImplementation: 0, info: info63, validSummary: RvRERIValidSummary(rawValue: 0), custom: 0)
  #expect(
    rvRERIReadValidRecords(bank: fallbackHeader, access: &access)
      == .exact(bitmap: 1 | 4 | (UInt64(1) << 62)))

  var noStatusReads = DictionaryBank()
  let info3 = bankInfo(3)
  let exactSummary = RvRERIValidSummary(rawValue: 1 | (UInt64(1) << 1) | (UInt64(1) << 3))
  let exactHeader = RvRERIBankHeader(
    vendorAndImplementation: 0, info: info3, validSummary: exactSummary, custom: 0)
  #expect(
    rvRERIReadValidRecords(bank: exactHeader, access: &noStatusReads)
      == .exact(bitmap: 5))

  let staleSummary = RvRERIValidSummary(rawValue: 1 | (UInt64(1) << 4))
  let staleHeader = RvRERIBankHeader(
    vendorAndImplementation: 0, info: info3, validSummary: staleSummary, custom: 0)
  #expect(
    rvRERIReadValidRecords(bank: staleHeader, access: &noStatusReads)
      == .malformedSummary)

  var sweepAccess = access
  var consumed: [UInt8] = []
  let bitmap: UInt64 = 1 | 4 | (UInt64(1) << 62)
  let sweep = rvRERIConsumeValidRecords(
    bank: info63, validBitmap: bitmap, access: &sweepAccess
  ) { index, result in
    if result.snapshot != nil { consumed.append(index) }
  }
  #expect(consumed == [0, 2, 62])
  #expect(sweep.consumedBitmap == bitmap)
  #expect(sweep.complete)
}

@Test func reriBankHeaderReadFailsClosedOnLayoutEvidence() {
  var unavailable = UnavailableBank()
  #expect(rvRERIReadBankHeader(access: &unavailable) == .unavailable)

  let info = bankInfo(2)
  let summary = RvRERIValidSummary(rawValue: 1 | (UInt64(1) << 1))
  var access = DictionaryBank([
    RvRERILayout.vendorAndImplementationOffset: 0x1234_5678_9abc_def0,
    RvRERILayout.bankInfoOffset: info.rawValue,
    RvRERILayout.validSummaryOffset: summary.rawValue,
    RvRERILayout.customOffset: 0xaa55_cc33_1122_ee00,
  ])
  guard case .exact(let header) = rvRERIReadBankHeader(access: &access) else {
    Issue.record("valid RERI header refused")
    return
  }
  #expect(header.vendorID == 0x9abc_def0)
  #expect(header.implementationID == 0x1234_5678)
  #expect(header.info == info)
  #expect(header.validSummary == summary)
  #expect(header.custom == 0xaa55_cc33_1122_ee00)

  access.registers[RvRERILayout.bankInfoOffset] = 0
  #expect(rvRERIReadBankHeader(access: &access) == .malformed)
}

@Test func reriMemoryErrorNormalizationHonorsContainmentAndAddressAuthority() {
  func snapshot(
    severity: RvRERIErrorClass, containable: Bool = false, addressType: UInt8 = 1,
    multiple: Bool = false
  ) -> RvRERIRecordSnapshot {
    let raw = RvRERIStatus(
      severity: severity, containable: containable, addressType: addressType,
      errorCode: .systemMemoryData, multipleOccurrence: multiple).rawValue
    return RvRERIRecordSnapshot(
      index: 0, control: 0, status: raw, addressOrInfo: 0x12345_004,
      info: 0, supplementalInfo: 0, timestamp: 0)
  }
  func action(
    _ snap: RvRERIRecordSnapshot, ownership: RvMemoryErrorOwnership = .userOnly
  ) -> RvMemoryErrorAction? {
    rvRERIMemoryErrorAction(
      record: snap, granularityLog2: 6, physicalBits: 40, ownership: ownership,
      correctedErrorCount: 2, retirementThreshold: 3)
  }

  #expect(
    action(snapshot(severity: .corrected))
      == RvMemoryErrorAction(
        physicalPage: 0x12345_000, countCorrected: true, retirePage: true))
  #expect(
    action(snapshot(severity: .uncorrected, containable: true))
      == RvMemoryErrorAction(
        physicalPage: 0x12345_000, retirePage: true, terminateUserMappings: true))
  #expect(action(snapshot(severity: .uncorrected))?.panic == true)
  #expect(
    action(snapshot(severity: .uncorrected, containable: true), ownership: .kernel)?.panic == true)
  #expect(action(snapshot(severity: .informational)) == nil)
  #expect(
    action(snapshot(severity: .uncorrected, containable: true, addressType: 2))?.panic == true)
  #expect(action(snapshot(severity: .uncorrected, containable: true, multiple: true))?.panic == true)
}

@Test func reriFullBankScanIsArchitecturallyBounded() {
  let info = bankInfo(63)
  var access = DictionaryBank()
  for index in 0..<UInt8(63) {
    if index & 1 == 0 { putRecord(access, index: index, status: status(.corrected)) }
  }
  let started = ContinuousClock.now
  var scans = 0
  while scans < 1000 {
    let header = RvRERIBankHeader(
      vendorAndImplementation: 0, info: info,
      validSummary: RvRERIValidSummary(rawValue: 0), custom: 0)
    guard case .exact = rvRERIReadValidRecords(bank: header, access: &access) else {
      Issue.record("full-bank scan failed")
      return
    }
    scans += 1
  }
  print("rv64 RERI: 1000 full 63-record scans in \(ContinuousClock.now - started)")
}
