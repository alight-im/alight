import Testing
import TarwinArchX64

private let amdSNPCPUID: UInt64 = X64AMDMemoryEncryptionFeature.secureEncryptedVirtualization
  | X64AMDMemoryEncryptionFeature.encryptedState
  | X64AMDMemoryEncryptionFeature.secureNestedPaging
  | X64AMDMemoryEncryptionFeature.secureTSC
  | X64AMDMemoryEncryptionFeature.rmpRead

private let amdSNPStatus: UInt64 = 1 | (UInt64(1) << 1) | (UInt64(1) << 2)
private let amdSNPConfig: UInt64 = X64AMDSysConfigMemoryEncryption.memoryEncryptionBit
  | X64AMDSysConfigMemoryEncryption.secureNestedPagingBit

private func amdEvidence(
  eax: UInt64 = amdSNPCPUID,
  ebx: UInt64 = 51 | (UInt64(5) << 6),
  status: UInt64 = amdSNPStatus,
  config: UInt64 = amdSNPConfig
) -> X64AMDConfidentialEvidence {
  X64AMDConfidentialEvidence(
    cpuidEAX: eax, cpuidEBX: ebx, sevStatusMSR: status, sysConfigMSR: config)
}

@Test func amdMemoryEncryptionCPUIDDecodesFeatureAndGeometryBits() {
  let allFeatureBits: UInt64 = (1 << 0) | (1 << 1) | (1 << 2) | (1 << 3) | (1 << 4)
    | (1 << 8) | (1 << 9) | (1 << 10) | (1 << 14) | (1 << 21) | (1 << 23) | (1 << 27)
    | (1 << 28) | (1 << 30)
  let evidence = X64AMDMemoryEncryptionCPUID(eax: allFeatureBits, ebx: 43 | (UInt64(9) << 6))
  #expect(evidence.secureMemoryEncryption)
  #expect(evidence.secureEncryptedVirtualization)
  #expect(evidence.vmPageFlushMSR)
  #expect(evidence.encryptedState)
  #expect(evidence.secureNestedPaging)
  #expect(evidence.secureTSC)
  #expect(evidence.virtualTSCAux)
  #expect(evidence.coherentEncryption)
  #expect(evidence.debugSwap)
  #expect(evidence.rmpRead)
  #expect(evidence.segmentedRMP)
  #expect(evidence.allowedSEVFeatures)
  #expect(evidence.svsm)
  #expect(evidence.hypervisorOwnedInUseWriteAllowed)
  #expect(evidence.encryptionBitPosition == 43)
  #expect(evidence.physicalAddressReduction == 9)
  #expect(evidence.encryptionBitMask == UInt64(1) << 43)
}

@Test func amdEncryptionGeometryCoversEverySixBitPositionAndReduction() {
  for value in UInt64(0)...UInt64(63) {
    let evidence = X64AMDMemoryEncryptionCPUID(eax: 0, ebx: value | (value << 6))
    #expect(evidence.encryptionBitPosition == UInt8(value))
    #expect(evidence.physicalAddressReduction == UInt8(value))
    #expect(evidence.encryptionBitMask == UInt64(1) << value)
  }
}

@Test func amdEncryptedWidthAppliesReductionWithoutClamping() {
  let evidence = X64AMDMemoryEncryptionCPUID(eax: 0, ebx: 51 | (UInt64(4) << 6))
  #expect(evidence.encryptedPhysicalAddressBits(hostAddressBits: 52) == 48)
  #expect(evidence.encryptedPhysicalAddressBits(hostAddressBits: 40) == 36)
  #expect(evidence.encryptedPhysicalAddressBits(hostAddressBits: 36) == 32)
  #expect(evidence.encryptedPhysicalAddressBits(hostAddressBits: 35) == nil)
  #expect(evidence.encryptedPhysicalAddressBits(hostAddressBits: 31) == nil)
  #expect(evidence.encryptedPhysicalAddressBits(hostAddressBits: 53) == nil)
  let excessive = X64AMDMemoryEncryptionCPUID(eax: 0, ebx: 51 | (UInt64(63) << 6))
  #expect(excessive.encryptedPhysicalAddressBits(hostAddressBits: 52) == nil)
}

@Test func amdSEVStatusAndSysConfigDecodeExactMachineBits() {
  let status = X64AMDSEVStatus(msr: 0x7f)
  #expect(status.secureEncryptedVirtualizationEnabled)
  #expect(status.encryptedStateEnabled)
  #expect(status.secureNestedPagingEnabled)
  #expect(status.virtualizedTOM)
  #expect(status.reflectVC)
  #expect(status.restrictedInjection)
  #expect(status.alternateInjection)

  let config = X64AMDSysConfigMemoryEncryption(
    msr: X64AMDSysConfigMemoryEncryption.memoryEncryptionBit
      | X64AMDSysConfigMemoryEncryption.secureNestedPagingBit
      | X64AMDSysConfigMemoryEncryption.vmplBit)
  #expect(config.memoryEncryptionEnabled)
  #expect(config.secureNestedPagingEnabled)
  #expect(config.vmplEnabled)
}

@Test func amdConfidentialAdmissionRequiresPairedCapabilityAndFirmwareEvidence() {
  #expect(amdEvidence().strongestAdmission == .secureNestedPaging)
  #expect(amdEvidence(status: 0).strongestAdmission == .unavailable)
  #expect(amdEvidence(eax: 0).strongestAdmission == .unavailable)

  let sevOnly = X64AMDMemoryEncryptionFeature.secureEncryptedVirtualization
  #expect(amdEvidence(eax: sevOnly, status: 1).strongestAdmission == .secureEncryptedVirtualization)
  let es = sevOnly | X64AMDMemoryEncryptionFeature.encryptedState
  #expect(amdEvidence(eax: es, status: 1).strongestAdmission == .secureEncryptedVirtualization)
  #expect(amdEvidence(eax: es, status: 1 | 2).strongestAdmission == .encryptedState)

  // A later SNP bit cannot leapfrog missing SEV or SEV-ES capability/status.
  let snpWithoutES = X64AMDMemoryEncryptionFeature.secureEncryptedVirtualization
    | X64AMDMemoryEncryptionFeature.secureNestedPaging
  #expect(amdEvidence(eax: snpWithoutES, status: 1 | 4).strongestAdmission == .secureEncryptedVirtualization)
  #expect(amdEvidence(eax: amdSNPCPUID, status: 1 | 4).strongestAdmission == .secureEncryptedVirtualization)
}

@Test func amdSNPDependentInstructionsRequireTheCompleteChain() {
  #expect(amdEvidence().secureTSCUsable)
  #expect(amdEvidence().rmpReadUsable)
  let withoutSecureTSC = amdEvidence(
    eax: amdSNPCPUID & ~X64AMDMemoryEncryptionFeature.secureTSC)
  #expect(!withoutSecureTSC.secureTSCUsable)
  #expect(withoutSecureTSC.rmpReadUsable)
  let withoutRMPREAD = amdEvidence(
    eax: amdSNPCPUID & ~X64AMDMemoryEncryptionFeature.rmpRead)
  #expect(withoutRMPREAD.secureTSCUsable)
  #expect(!withoutRMPREAD.rmpReadUsable)
  let onlySEV = amdEvidence(
    eax: X64AMDMemoryEncryptionFeature.secureEncryptedVirtualization
      | X64AMDMemoryEncryptionFeature.secureTSC
      | X64AMDMemoryEncryptionFeature.rmpRead,
    status: 1)
  #expect(!onlySEV.secureTSCUsable)
  #expect(!onlySEV.rmpReadUsable)
}

@Test func amdSNPControlPublicationIsExactAndSeparateFromAdmission() {
  #expect(amdEvidence().snpControlPublicationComplete)
  #expect(!amdEvidence(config: 0).snpControlPublicationComplete)
  #expect(!amdEvidence(config: X64AMDSysConfigMemoryEncryption.memoryEncryptionBit)
    .snpControlPublicationComplete)
  #expect(!amdEvidence(config: X64AMDSysConfigMemoryEncryption.secureNestedPagingBit)
    .snpControlPublicationComplete)
  #expect(amdEvidence(config: 0).strongestAdmission == .secureNestedPaging)
}

@Test func amdEvidenceIntersectionPreservesOnlySharedCapabilitiesAndGeometry() {
  let first = amdEvidence(
    eax: amdSNPCPUID | X64AMDMemoryEncryptionFeature.coherentEncryption,
    status: amdSNPStatus | (UInt64(1) << 3),
    config: amdSNPConfig | X64AMDSysConfigMemoryEncryption.vmplBit)
  let second = amdEvidence()
  let intersection = first.intersected(with: second)
  #expect(intersection?.strongestAdmission == .secureNestedPaging)
  #expect(intersection?.cpuid.coherentEncryption == false)
  #expect(intersection?.firmwareStatus.virtualizedTOM == false)
  #expect(intersection?.sysConfig.vmplEnabled == false)
  #expect(intersection?.cpuid.encryptionBitPosition == 51)
  #expect(intersection?.cpuid.physicalAddressReduction == 5)
}

@Test func amdEvidenceIntersectionRejectsOnlyIncompatibleEncryptionBitPositions() {
  let first = amdEvidence(ebx: 48 | (UInt64(4) << 6))
  let differentPosition = amdEvidence(ebx: 49 | (UInt64(4) << 6))
  let differentReduction = amdEvidence(ebx: 48 | (UInt64(5) << 6))
  #expect(first.intersected(with: differentPosition) == nil)
  let narrowed = first.intersected(with: differentReduction)
  #expect(narrowed?.cpuid.encryptionBitPosition == 48)
  #expect(narrowed?.cpuid.physicalAddressReduction == 5)
  #expect(narrowed?.strongestAdmission == .secureNestedPaging)
  #expect(first.intersected(with: amdEvidence(ebx: 48 | (UInt64(4) << 6))) != nil)
}

@Test func amdConfidentialEvidenceSetPublishesOnlyMachineWideEvidence() {
  var set = X64AMDConfidentialEvidenceSet()
  #expect(set.cpuCount == 0)
  #expect(set.machineWideEvidence == nil)
  #expect(set.strongestAdmissionOnEveryCPU == .unavailable)
  #expect(!set.rmpReadUsableOnEveryCPU)
  #expect(!set.secureTSCUsableOnEveryCPU)
  #expect(!set.snpControlPublicationCompleteOnEveryCPU)
  #expect(set.encryptedPhysicalAddressBitsOnEveryCPU(hostAddressBits: 52) == nil)

  set.insert(
    amdEvidence(
      eax: amdSNPCPUID | X64AMDMemoryEncryptionFeature.coherentEncryption,
      ebx: 51 | (UInt64(4) << 6),
      status: amdSNPStatus | (UInt64(1) << 3),
      config: amdSNPConfig | X64AMDSysConfigMemoryEncryption.vmplBit))
  set.insert(amdEvidence(ebx: 51 | (UInt64(7) << 6)))

  #expect(set.cpuCount == 2)
  let evidence = set.machineWideEvidence
  #expect(evidence?.strongestAdmission == .secureNestedPaging)
  #expect(evidence?.cpuid.encryptionBitPosition == 51)
  #expect(evidence?.cpuid.physicalAddressReduction == 7)
  #expect(evidence?.cpuid.coherentEncryption == false)
  #expect(evidence?.firmwareStatus.virtualizedTOM == false)
  #expect(evidence?.sysConfig.vmplEnabled == false)
  #expect(set.strongestAdmissionOnEveryCPU == .secureNestedPaging)
  #expect(set.rmpReadUsableOnEveryCPU)
  #expect(set.secureTSCUsableOnEveryCPU)
  #expect(set.snpControlPublicationCompleteOnEveryCPU)
  #expect(set.encryptedPhysicalAddressBitsOnEveryCPU(hostAddressBits: 52) == 45)
}

@Test func amdConfidentialEvidenceSetNeverLetsALaterCPULeapfrogTheChain() {
  var set = X64AMDConfidentialEvidenceSet()
  set.insert(amdEvidence())
  set.insert(
    amdEvidence(
      eax: X64AMDMemoryEncryptionFeature.secureEncryptedVirtualization,
      status: 1,
      config: 0))

  #expect(set.strongestAdmissionOnEveryCPU == .secureEncryptedVirtualization)
  #expect(!set.rmpReadUsableOnEveryCPU)
  #expect(!set.secureTSCUsableOnEveryCPU)
  #expect(!set.snpControlPublicationCompleteOnEveryCPU)
}

@Test func amdConfidentialEvidenceSetPoisoningIsTerminalForMachineWideUse() {
  var set = X64AMDConfidentialEvidenceSet()
  set.insert(amdEvidence(ebx: 48 | (UInt64(4) << 6)))
  set.insert(amdEvidence(ebx: 49 | (UInt64(4) << 6)))
  #expect(set.cpuCount == 1)
  #expect(set.machineWideEvidence == nil)
  #expect(set.strongestAdmissionOnEveryCPU == .unavailable)

  // Once heterogeneous encryption encodings have been admitted into the same
  // machine set, adding another CPU with either encoding cannot repair the
  // machine-wide page-table representation.
  set.insert(amdEvidence(ebx: 48 | (UInt64(4) << 6)))
  #expect(set.machineWideEvidence == nil)
  #expect(set.strongestAdmissionOnEveryCPU == .unavailable)
}

/// Insertion is serialized CPU-admission work and must remain constant in
/// the evidence size: folding many CPUs never scans earlier CPU history.
@Test func amdConfidentialEvidenceSetInsertionCostIsFlat() {
  let first = amdEvidence(
    eax: amdSNPCPUID | X64AMDMemoryEncryptionFeature.coherentEncryption,
    ebx: 51 | (UInt64(4) << 6))
  let second = amdEvidence(ebx: 51 | (UInt64(6) << 6))
  var set = X64AMDConfidentialEvidenceSet()
  let clock = ContinuousClock()
  let elapsed = clock.measure {
    for index in 0..<100_000 {
      set.insert(index & 1 == 0 ? first : second)
    }
  }
  #expect(set.cpuCount == 100_000)
  #expect(set.strongestAdmissionOnEveryCPU == .secureNestedPaging)
  #expect(set.machineWideEvidence?.cpuid.coherentEncryption == false)
  #expect(set.machineWideEvidence?.cpuid.physicalAddressReduction == 6)
  print("x64 AMD confidential evidence: 100000 machine-wide insertions in \(elapsed)")
  #expect(elapsed < .seconds(20))
}
