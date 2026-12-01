import TarwinArchAarch64
import Testing

private func rasRecord(
  feature: UInt64 = 1, status: UInt64, address: UInt64 = 0
) -> ArmRASErrorRecord {
  ArmRASErrorRecord(
    index: 2,
    feature: ArmRASErrorFeature(rawValue: feature),
    status: ArmRASErrorStatus(rawValue: status),
    address: ArmRASErrorAddress(rawValue: address))
}

@Test func rasStatusDecodesTheArchitectedV1P1FieldsExactly() {
  let raw = (UInt64(1) << 31) | (UInt64(1) << 30) | (UInt64(1) << 29)
    | (UInt64(1) << 28) | (UInt64(1) << 27) | (UInt64(1) << 26)
    | (UInt64(3) << 24) | (UInt64(1) << 23) | (UInt64(1) << 22)
    | (UInt64(2) << 20) | (UInt64(1) << 19) | (UInt64(1) << 18)
    | (UInt64(1) << 17) | (UInt64(0x5a) << 8) | UInt64(0x0c)
  let status = ArmRASErrorStatus(rawValue: raw)
  #expect(status.addressValid)
  #expect(status.valid)
  #expect(status.uncorrected)
  #expect(status.errorReported)
  #expect(status.overflow)
  #expect(status.miscellaneousValid)
  #expect(status.corrected == .persistent)
  #expect(status.deferred)
  #expect(status.poison)
  #expect(status.uncorrectedType == .latentOrRestartable)
  #expect(status.critical)
  #expect(status.resetValid)
  #expect(status.resetValid2)
  #expect(status.implementationErrorCode == 0x5a)
  #expect(status.primaryErrorCode == .externalMemoryData)
  #expect(status.primaryErrorCode.isArchitecturallyDefined)
}

@Test func rasAcknowledgmentWritesOnesToNonzeroW1CFieldsAndZeroToSyndrome() {
  let raw = (UInt64(1) << 31) | (UInt64(1) << 30) | (UInt64(1) << 29)
    | (UInt64(1) << 28) | (UInt64(1) << 27) | (UInt64(1) << 26)
    | (UInt64(3) << 24) | (UInt64(1) << 23) | (UInt64(1) << 22)
    | (UInt64(2) << 20) | (UInt64(1) << 19) | (UInt64(1) << 18)
    | (UInt64(1) << 17) | (UInt64(0x5a) << 8) | UInt64(0x0c)
  let expected = (UInt64(1) << 31) | (UInt64(1) << 30) | (UInt64(1) << 29)
    | (UInt64(1) << 28) | (UInt64(1) << 27) | (UInt64(1) << 26)
    | (UInt64(3) << 24) | (UInt64(1) << 23) | (UInt64(1) << 22)
    | (UInt64(3) << 20) | (UInt64(1) << 19) | (UInt64(1) << 18)
    | (UInt64(1) << 17)
  #expect(ArmRASErrorStatus(rawValue: raw).acknowledgmentValue() == expected)
  #expect(ArmRASErrorStatus(rawValue: 0).acknowledgmentValue() == 0)
}

@Test func rasFeatureDecodesNormalContinuationProxyAndReservedKinds() {
  #expect(ArmRASErrorFeature(rawValue: 1).kind == .normalFirst)
  #expect(ArmRASErrorFeature(rawValue: 2).kind == .normalFirst)
  #expect(ArmRASErrorFeature(rawValue: 0).kind == .normalSubordinate)
  #expect(ArmRASErrorFeature(rawValue: 1 << 2).kind == .continuation)
  #expect(ArmRASErrorFeature(rawValue: 3 | (1 << 2)).kind == .proxy)
  #expect(ArmRASErrorFeature(rawValue: 3).kind == .reserved)
  #expect(ArmRASErrorFeature(rawValue: 1).isNormalRecord)
  #expect(!ArmRASErrorFeature(rawValue: 1 << 2).isNormalRecord)
}

@Test func rasAddressIsUsableOnlyAsAProvenCorrectNonSecurePhysicalAddress() {
  let paddr: UInt64 = 0x0000_0002_3456_7800
  let good = UInt64(1) << 63 | paddr
  #expect(ArmRASErrorAddress(rawValue: good).usableNonSecurePhysicalAddress == paddr)
  #expect(ArmRASErrorAddress(rawValue: paddr).usableNonSecurePhysicalAddress == nil)
  #expect(ArmRASErrorAddress(rawValue: good | (UInt64(1) << 62)).usableNonSecurePhysicalAddress == nil)
  #expect(ArmRASErrorAddress(rawValue: good | (UInt64(1) << 61)).usableNonSecurePhysicalAddress == nil)
  #expect(ArmRASErrorAddress(rawValue: good | (UInt64(1) << 60)).usableNonSecurePhysicalAddress == nil)
  #expect(ArmRASErrorAddress(rawValue: good | (UInt64(1) << 59)).usableNonSecurePhysicalAddress == nil)
}

@Test func correctedMemoryErrorsAreCountedPerPageAndRetiredAtThreshold() {
  let status = (UInt64(1) << 31) | (UInt64(1) << 30) | (UInt64(3) << 24)
  let address = (UInt64(1) << 63) | 0x1_2345
  let record = rasRecord(status: status, address: address)

  let counted = armMemoryErrorAction(
    record: record, pageSize: 16384, ownership: .userOnly,
    correctedErrorCount: 1, retirementThreshold: 3)
  #expect(counted?.physicalPage == 0x1_0000)
  #expect(counted?.countCorrected == true)
  #expect(counted?.retirePage == false)
  #expect(counted?.panic == false)

  let retired = armMemoryErrorAction(
    record: record, pageSize: 16384, ownership: .userOnly,
    correctedErrorCount: 2, retirementThreshold: 3)
  #expect(retired?.physicalPage == 0x1_0000)
  #expect(retired?.countCorrected == true)
  #expect(retired?.retirePage == true)
}

@Test func uncorrectedUserMemoryErrorsTerminateMappingsAndRetireThePage() {
  let status = (UInt64(1) << 31) | (UInt64(1) << 30) | (UInt64(1) << 29)
    | (UInt64(3) << 20)
  let address = (UInt64(1) << 63) | 0x2_9001
  let record = rasRecord(status: status, address: address)
  let action = armMemoryErrorAction(
    record: record, pageSize: 16384, ownership: .userOnly,
    correctedErrorCount: 0, retirementThreshold: 4)
  #expect(action?.physicalPage == 0x2_8000)
  #expect(action?.terminateUserMappings == true)
  #expect(action?.retirePage == true)
  #expect(action?.panic == false)
}

@Test func uncorrectedKernelUnknownOrUnlocatedMemoryErrorsPanic() {
  let status = (UInt64(1) << 31) | (UInt64(1) << 30) | (UInt64(1) << 29)
  let address = (UInt64(1) << 63) | 0x8000
  let record = rasRecord(status: status, address: address)
  for ownership in [ArmMemoryErrorOwnership.kernel, .unknown] {
    let action = armMemoryErrorAction(
      record: record, pageSize: 16384, ownership: ownership,
      correctedErrorCount: 0, retirementThreshold: 4)
    #expect(action?.panic == true)
    #expect(action?.terminateUserMappings == false)
  }

  let incorrectAddress = rasRecord(status: status, address: (UInt64(1) << 63) | (UInt64(1) << 61) | 0x8000)
  let unlocated = armMemoryErrorAction(
    record: incorrectAddress, pageSize: 16384, ownership: .userOnly,
    correctedErrorCount: 0, retirementThreshold: 4)
  #expect(unlocated?.panic == true)
}

@Test func deferredErrorsReceiveTheSamePageIsolationUrgency() {
  let status = (UInt64(1) << 31) | (UInt64(1) << 30) | (UInt64(1) << 23)
  let address = (UInt64(1) << 63) | 0x4000
  let action = armMemoryErrorAction(
    record: rasRecord(status: status, address: address), pageSize: 16384,
    ownership: .userOnly, correctedErrorCount: 0, retirementThreshold: 4)
  #expect(action?.terminateUserMappings == true)
  #expect(action?.retirePage == true)
  #expect(action?.panic == false)
}

@Test func continuationProxyInvalidAndInertRecordsProduceNoMemoryAction() {
  let corrected = (UInt64(1) << 31) | (UInt64(1) << 30) | (UInt64(2) << 24)
  let address = (UInt64(1) << 63) | 0x4000
  for feature in [UInt64(1 << 2), UInt64(3 | (1 << 2)), UInt64(3)] {
    let action = armMemoryErrorAction(
      record: rasRecord(feature: feature, status: corrected, address: address),
      pageSize: 16384, ownership: .userOnly, correctedErrorCount: 0,
      retirementThreshold: 4)
    #expect(action == nil)
  }
  let invalid = armMemoryErrorAction(
    record: rasRecord(status: UInt64(2) << 24, address: address),
    pageSize: 16384, ownership: .userOnly, correctedErrorCount: 0,
    retirementThreshold: 4)
  #expect(invalid == nil)
  let inert = armMemoryErrorAction(
    record: rasRecord(status: UInt64(1) << 30, address: address),
    pageSize: 16384, ownership: .userOnly, correctedErrorCount: 0,
    retirementThreshold: 4)
  #expect(inert == nil)
}
