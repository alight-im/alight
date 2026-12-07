import Tarboot
import TarwinBoot
import Testing

private func evidenceFacts(
  mobile: Bool = false,
  uefi: Bool = true,
  verified: Bool = true,
  firmwareMajor: UInt16 = 2,
  firmwareMinor: UInt16 = 9,
  tableMajor: UInt16 = 6,
  tableMinor: UInt16 = 4,
  iommuCoversAll: Bool = true,
  protectedRoot: Bool = true,
  monotonicCounter: Bool = true,
  sealedStorage: Bool = true,
  entropySource: Bool = true,
  memoryBytes: UInt64 = 17_179_869_184,
  storageBytes: UInt64 = 256_000_000_000,
  nvme: Bool = true,
  storageMajor: UInt16 = 1,
  storageMinor: UInt16 = 4
) -> PlatformFacts {
  PlatformFacts(
    mobile: mobile, uefi: uefi, verified: verified,
    firmwareMajor: firmwareMajor, firmwareMinor: firmwareMinor,
    tableMajor: tableMajor, tableMinor: tableMinor,
    iommuCoversAll: iommuCoversAll, protectedRoot: protectedRoot,
    monotonicCounter: monotonicCounter, sealedStorage: sealedStorage,
    entropySource: entropySource, memoryBytes: memoryBytes,
    storageBytes: storageBytes, nvme: nvme,
    storageMajor: storageMajor, storageMinor: storageMinor)
}

private func admittedProcessors(_ count: UInt32 = 1) -> CpuIntersection {
  var processors = CpuIntersection(count: 0, common: 0, refused: false)
  for _ in 0..<count {
    precondition(addProcessor(&processors, mandatory: true, optional: UInt64.max))
  }
  return processors
}

@Test func exactEvidenceReportsVerifiedBootBeforeLaterRows() {
  let facts = evidenceFacts(
    verified: false, firmwareMajor: 1, tableMajor: 1, iommuCoversAll: false,
    memoryBytes: 0, storageBytes: 0)
  #expect(platformRequirementRefusal(facts) == .verifiedBootMissing)
}

@Test func exactEvidenceSeparatesUEFIFirmwareTableAndSoCTableRows() {
  #expect(platformRequirementRefusal(evidenceFacts(firmwareMajor: 2, firmwareMinor: 8)) == .uefiTooOld)
}

@Test func exactEvidenceReportsACPISeparatelyFromFirmware() {
  #expect(platformRequirementRefusal(evidenceFacts(tableMajor: 6, tableMinor: 3)) == .acpiTooOld)
}

@Test func exactEvidenceReportsDeviceTreeBeforeUnsupportedFormFactor() {
  #expect(
    platformRequirementRefusal(
      evidenceFacts(mobile: false, uefi: false, tableMajor: 0, tableMinor: 3)) == .deviceTreeTooOld)
}

@Test func exactEvidenceSeparatesMonotonicCounterFromSealedStorage() {
  #expect(
    platformRequirementRefusal(evidenceFacts(monotonicCounter: false)) == .monotonicCounterMissing)
}

@Test func exactEvidenceSeparatesSealedStorageFromMonotonicCounter() {
  #expect(platformRequirementRefusal(evidenceFacts(sealedStorage: false)) == .sealedStorageMissing)
}

@Test func exactEvidenceUsesMobileMemoryFloorForRawPayloads() {
  let facts = evidenceFacts(
    mobile: true, uefi: false, tableMajor: 0, tableMinor: 4, memoryBytes: 8_589_934_591,
    nvme: false, storageMajor: 4, storageMinor: 0)
  #expect(platformRequirementRefusal(facts) == .insufficientMemory)
}

@Test func exactEvidenceReportsMissingOrSmallStorageBeforeStorageVersion() {
  #expect(
    platformRequirementRefusal(
      evidenceFacts(storageBytes: 255_999_999_999, storageMajor: 0, storageMinor: 0))
      == .bootStorageTooSmall)
}

@Test func exactEvidenceReportsUFSVersionWithUFSRule() {
  #expect(
    platformRequirementRefusal(
      evidenceFacts(nvme: false, storageMajor: 3, storageMinor: 9)) == .bootStorageTooOld)
}

@Test func exactAdmissionReportsEmptyProcessorInventory() {
  let processors = CpuIntersection(count: 0, common: 0, refused: false)
  #expect(
    tarwinPlatformAdmissionRefusal(facts: evidenceFacts(), processors: processors)
      == .processorInventoryEmpty)
}

@Test func exactAdmissionReportsRefusedProcessorInventory() {
  var processors = CpuIntersection(count: 0, common: 0, refused: false)
  precondition(!addProcessor(&processors, mandatory: false, optional: 0))
  #expect(
    tarwinPlatformAdmissionRefusal(facts: evidenceFacts(), processors: processors)
      == .processorInventoryRefused)
}

@Test func exactAdmissionPublishesNoRefusalForValidEvidence() {
  #expect(
    tarwinPlatformAdmissionRefusal(facts: evidenceFacts(), processors: admittedProcessors()) == nil)
}

@Test func exactEvidenceAndCompatibilityPredicatesAgreeAcrossDamagedFacts() {
  let candidates = [
    evidenceFacts(verified: false),
    evidenceFacts(firmwareMajor: 2, firmwareMinor: 8),
    evidenceFacts(tableMajor: 6, tableMinor: 3),
    evidenceFacts(iommuCoversAll: false),
    evidenceFacts(protectedRoot: false),
    evidenceFacts(monotonicCounter: false),
    evidenceFacts(sealedStorage: false),
    evidenceFacts(entropySource: false),
    evidenceFacts(memoryBytes: 17_179_869_183),
    evidenceFacts(storageBytes: 255_999_999_999),
    evidenceFacts(storageMajor: 1, storageMinor: 3),
  ]
  #expect(candidates.allSatisfy { admitsPlatform($0) == (platformRequirementRefusal($0) == nil) })
}

@Test func processorIntersectionKeepsFeatureParityAtFourThousandNinetySixProcessors() {
  var processors = CpuIntersection(count: 0, common: 0, refused: false)
  var completed = true
  for index in 0..<4096 {
    completed = addProcessor(
      &processors, mandatory: true, optional: UInt64.max ^ UInt64(index & 1)) && completed
  }
  #expect(
    completed && processors.count == 4096 && !processors.refused
      && processors.common == UInt64.max - 1)
}

private func inventoryAdmission(
  _ entries: [FirmwareProcessor], bootHardwareID: UInt64
) -> BootProcessorInventoryAdmission {
  entries.withUnsafeBufferPointer { inventory in
    admitBootProcessorInventory(inventory, bootHardwareID: bootHardwareID)
  }
}

@Test func bootProcessorInventoryBindingFindsExactlyOneBootProcessor() {
  let entries = [
    FirmwareProcessor(hardwareID: 9, acpiUID: nil),
    FirmwareProcessor(hardwareID: 7, acpiUID: nil),
    FirmwareProcessor(hardwareID: 11, acpiUID: nil),
  ]
  #expect(inventoryAdmission(entries, bootHardwareID: 7) == .admitted(index: 1))
}

@Test func bootProcessorInventoryBindingSeparatesAbsenceDuplicationAndEmptyInput() {
  let entries = [FirmwareProcessor(hardwareID: 9, acpiUID: nil)]
  #expect(inventoryAdmission([], bootHardwareID: 9) == .emptyInventory)
  #expect(inventoryAdmission(entries, bootHardwareID: 7) == .bootProcessorAbsent)
  #expect(inventoryAdmission(entries + entries, bootHardwareID: 9) == .duplicateBootProcessor)
}

@Test func bootProcessorInventoryBindingScansTheCompleteSupportedInventory() {
  let entries = (0..<FirmwareProcessor.maximumCount).map {
    FirmwareProcessor(hardwareID: UInt64($0), acpiUID: nil)
  }
  let last = UInt64(FirmwareProcessor.maximumCount - 1)
  #expect(
    inventoryAdmission(entries, bootHardwareID: last)
      == .admitted(index: FirmwareProcessor.maximumCount - 1))
}

@Test func bootProcessorInventoryBindingRefusesInputBeyondTheSupportedInventory() {
  let entries = (0...FirmwareProcessor.maximumCount).map {
    FirmwareProcessor(hardwareID: UInt64($0), acpiUID: nil)
  }
  #expect(
    inventoryAdmission(entries, bootHardwareID: 0) == .inventoryExceedsSupportedBound)
}
