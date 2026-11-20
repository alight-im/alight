import TarwinSecurity
import Testing

// §34.1 security suite continued: CPU admission, boot hardening, the
// speculative-execution mitigation table and key isolation.

private let aarch64Mandatory: CpuFeatures = [
  .aarch64Base, .aarch64VHE, .aarch64PAN, .aarch64PAN2, .aarch64TGran16,
  .gicv3, .genericTimer, .psci11,
]
private let x64Mandatory: CpuFeatures = [
  .x64v3, .cetUser, .cetSupervisor, .smep, .smap, .umip, .x2apic,
  .invariantTsc, .tscDeadline,
]
private let rv64Mandatory: CpuFeatures = [
  .rv64Base, .riscvH, .sstc, .svpbmt, .svinval, .svnapot, .sv48,
  .zicfiss, .zicfilp, .aia, .sbi2,
]

private func cpuListSupported(_ architecture: CpuArchitecture, cpus: [CpuFeatures]) -> Bool {
  cpus.withUnsafeBufferPointer { cpuSetSupported(architecture, cpus: $0) }
}

private func bootHardeningListComplete(
  _ architecture: CpuArchitecture, cpus: [CpuHardeningState]
) -> Bool {
  cpus.withUnsafeBufferPointer { bootHardeningComplete(architecture, cpus: $0) }
}

@Test func securityCpuAdmissionIsExactPerArchitecture() {
  #expect(cpuListSupported(.aarch64, cpus: [aarch64Mandatory]))
  #expect(cpuListSupported(.rv64, cpus: [rv64Mandatory]))
  // x64 needs either virtualization implementation, not both.
  #expect(cpuListSupported(.x64, cpus: [x64Mandatory.union(.vmxEptUnrestrictedPosted)]))
  #expect(cpuListSupported(.x64, cpus: [x64Mandatory.union(.svmNptAvic)]))
  #expect(!cpuListSupported(.x64, cpus: [x64Mandatory]))
  // Any single missing mandatory feature makes the CPU inadmissible: there
  // is no degraded-security boot (TARWIN-B0004).
  #expect(!cpuListSupported(.aarch64, cpus: [aarch64Mandatory.subtracting(.aarch64PAN)]))
  #expect(!cpuListSupported(.rv64, cpus: [rv64Mandatory.subtracting(.zicfiss)]))
  #expect(!cpuListSupported(.x64, cpus: [x64Mandatory.subtracting(.cetSupervisor)]))
  // An empty machine has no CPUs to trust, and heterogeneous SMP holds every
  // core to the same bar.
  #expect(!cpuListSupported(.aarch64, cpus: []))
  #expect(!cpuListSupported(.aarch64, cpus: [aarch64Mandatory, aarch64Mandatory.subtracting(.psci11)]))
}

@Test func securityBootHardeningIsAllOrNothingAcrossCpus() {
  guard let required = requiredKernelHardening(.aarch64, features: aarch64Mandatory) else {
    Issue.record("a supported CPU must have a hardening requirement")
    return
  }
  // AArch64 always signs code pointers; MTE tagging is mandatory exactly
  // when the hardware offers it, because no security feature ships weakened.
  #expect(required.contains(.codePointerAuthentication))
  #expect(!required.contains(.memoryTagging))
  let mteRequired = requiredKernelHardening(.aarch64, features: aarch64Mandatory.union(.mte))
  #expect(mteRequired?.contains(.memoryTagging) == true)
  // x64 and rv64 quarantine freed kernel heap memory in software.
  let x64Required = requiredKernelHardening(.x64, features: x64Mandatory.union(.vmxEptUnrestrictedPosted))
  #expect(x64Required?.contains(.heapQuarantine) == true)
  #expect(x64Required?.contains(.codePointerAuthentication) == false)
  // An unsupported CPU has no requirement at all: booting it is not a
  // weaker mode, it is not a boot.
  #expect(requiredKernelHardening(.aarch64, features: []) == nil)

  let ready = CpuHardeningState(features: aarch64Mandatory, active: required)
  #expect(bootHardeningListComplete(.aarch64, cpus: [ready]))
  // One incompletely initialized CPU makes the whole machine ineligible.
  let laggard = CpuHardeningState(features: aarch64Mandatory, active: required.subtracting(.protectedDataGating))
  #expect(!bootHardeningListComplete(.aarch64, cpus: [ready, laggard]))
  #expect(!bootHardeningListComplete(.aarch64, cpus: []))
  // No process ever negotiates out of a hardening mechanism.
  #expect(!processHardeningExceptionPermitted())
}

@Test func securityRandomizationIsCompleteOrNotRandomization() {
  #expect(kernelAddressRandomizationComplete(.complete))
  for surface in [
    KernelRandomizationSurfaces.kernelVirtualBase, .kernelPhysicalPlacement,
    .directMap, .allocatorRegions, .perCpuAreas,
  ] {
    #expect(!kernelAddressRandomizationComplete(.complete.subtracting(surface)))
  }
  #expect(!kernelAddressRandomizationComplete([]))
}

@Test func securitySpeculationTableUnknownCpuIsUnsupportedNeverWeaker() {
  let row = CpuMitigationRow(
    architecture: .x64, x64Vendor: x64VendorIntel, x64Family: 6, x64ModelLow: 0x8e,
    required: [.branchHistoryClearOnEntry, .userIndexMasking], vulnerableToSiblingLeak: true)
  var table = CpuMitigationTable(train: 2611)
  let appendedRow = table.append(row)
  #expect(appendedRow)
  let known = table.model(for: .x64(vendor: x64VendorIntel, family: 6, model: 0x8e, stepping: 0))
  #expect(known != nil)
  #expect(known?.required.contains(.branchHistoryClearOnEntry) == true)
  #expect(known?.vulnerableToSiblingLeak == true)
  // A CPU the table does not know is unsupported; guessing mitigations would
  // be a weaker fallback, and section 25.8 admits none.
  #expect(table.model(for: .x64(vendor: x64VendorAMD, family: 6, model: 0x8e, stepping: 0)) == nil)
  #expect(table.model(for: .aarch64(implementer: 0x41, part: 0xd03, variant: 0, revision: 0)) == nil)
  // The table versions with the train: a stale or future table is never
  // evidence about the running kernel.
  #expect(table.model(
    for: .x64(vendor: x64VendorIntel, family: 6, model: 0x8e, stepping: 0),
    runningTrain: 2611) != nil)
  #expect(table.model(
    for: .x64(vendor: x64VendorIntel, family: 6, model: 0x8e, stepping: 0),
    runningTrain: 2612) == nil)
}

@Test func securitySpeculationTableFirstMatchWinsAndSteppingPinsTighten() {
  let line = CpuMitigationRow(
    architecture: .x64, x64Vendor: x64VendorIntel, x64Family: 6, x64ModelLow: 0x8e,
    x64ModelHigh: 0x9e, required: [.branchHistoryClearOnEntry], vulnerableToSiblingLeak: false)
  let pinned = CpuMitigationRow(
    architecture: .x64, x64Vendor: x64VendorIntel, x64Family: 6, x64ModelLow: 0x8e,
    x64Stepping: 3, required: [.branchHistoryClearOnEntry, .returnStackFill],
    vulnerableToSiblingLeak: false)
  var table = CpuMitigationTable(train: 2611)
  let appendedPinned = table.append(pinned)
  let appendedLine = table.append(line)
  #expect(appendedPinned)
  #expect(appendedLine)
  // The specific stepping row placed first tightens exactly that revision.
  let stepping3 = table.model(for: .x64(vendor: x64VendorIntel, family: 6, model: 0x8e, stepping: 3))
  #expect(stepping3?.required.contains(.returnStackFill) == true)
  // Every other stepping of the line falls through to the product-line row.
  let stepping4 = table.model(for: .x64(vendor: x64VendorIntel, family: 6, model: 0x8e, stepping: 4))
  #expect(stepping4?.required.contains(.returnStackFill) == false)
  // The range row covers the span inclusively and nothing outside it.
  #expect(table.model(for: .x64(vendor: x64VendorIntel, family: 6, model: 0x9e, stepping: 0)) != nil)
  #expect(table.model(for: .x64(vendor: x64VendorIntel, family: 6, model: 0x9f, stepping: 0)) == nil)
}

@Test func securitySeededMitigationTableCoversEveryReferenceClass() {
  let table = seedMitigationTable(train: 2611)
  #expect(table.train == 2611)
  // The seed must not be an empty promise: a table with no rows would make
  // every CPU unknown and no boot possible, which is a missing mechanism
  // rather than a security decision. Every row must demand at least the
  // user-to-kernel entry mitigation of section 25.8's first boundary or
  // explain its absence by carrying the sibling-leak core-scheduling need.
  #expect(table.rowCount != 0)
  for index in 0..<table.rowCount {
    let row = table.row(at: index)
    #expect(row != nil)
    #expect(
      row?.required.isEmpty == false || row?.vulnerableToSiblingLeak == true,
      "a mitigation row that demands nothing is not a security decision")
  }
  #expect(table.row(at: table.rowCount) == nil)
}

@Test func securityKeyIsolationHoldsAcrossTheLifecycle() {
  let measurement = Measurement256(w0: 1, w1: 2, w2: 3, w3: 4)
  let wrongMeasurement = Measurement256(w0: 1, w1: 2, w2: 3, w3: 5)
  func measurements(_ bootSet: Measurement256) -> BootMeasurements {
    BootMeasurements(
      bootSet: bootSet, bootConfiguration: measurement, earlyProcesses: measurement,
      systemSnapshot: measurement, softRebootBootSet: measurement)
  }
  let sealedMeasurements = measurements(measurement)
  let wrongMeasurements = measurements(wrongMeasurement)

  // A sealed boot key opens only when both the complete measurement state
  // and the hardware-backed unseal proof match this exact opaque reference.
  var bootKey = KernelKey(id: 1, kind: .sealedBoot, reference: 77, sealedTo: sealedMeasurements)
  #expect(bootKey != nil)
  #expect(bootKey?.state == .sealed)
  #expect(bootKey?.operate { $0 } == nil)
  var backendCalls: [(reference: UInt64, measurements: BootMeasurements)] = []
  let wrongUnseal = bootKey?.unseal(boot: wrongMeasurements) { reference, proofMeasurements in
    backendCalls.append((reference, proofMeasurements))
    return true
  }
  #expect(wrongUnseal == false)
  #expect(backendCalls.isEmpty)
  #expect(bootKey?.state == .sealed)
  let backendRefusal = bootKey?.unseal(boot: sealedMeasurements) { reference, proofMeasurements in
    backendCalls.append((reference, proofMeasurements))
    return false
  }
  #expect(backendRefusal == false)
  #expect(bootKey?.state == .sealed)
  let rightUnseal = bootKey?.unseal(boot: sealedMeasurements) { reference, proofMeasurements in
    backendCalls.append((reference, proofMeasurements))
    return reference == 77 && proofMeasurements == sealedMeasurements
  }
  #expect(rightUnseal == true)
  #expect(backendCalls.count == 2)
  #expect(backendCalls.allSatisfy { $0.reference == 77 && $0.measurements == sealedMeasurements })
  #expect(bootKey?.operate { $0 } == 77)

  // A user key opens only on credential proof for this exact key object and
  // re-locks. A proof minted for another reference is not unlock evidence.
  var userKey = KernelKey(id: 2, kind: .user, reference: 88)!
  #expect(userKey.state == .locked)
  #expect(userKey.operate { $0 } == nil)
  var provedReferences: [UInt64] = []
  let badProof = userKey.unlockUser { reference in
    provedReferences.append(reference)
    return false
  }
  #expect(!badProof)
  let wrongReferenceProof = userKey.unlockUser { reference in
    provedReferences.append(reference)
    return reference == 99
  }
  #expect(!wrongReferenceProof)
  let goodProof = userKey.unlockUser { reference in
    provedReferences.append(reference)
    return reference == 88
  }
  #expect(goodProof)
  #expect(provedReferences == [88, 88, 88])
  #expect(userKey.operate { $0 } == 88)
  let relocked = userKey.lockUser()
  #expect(relocked)
  #expect(userKey.operate { $0 } == nil)

  // Retirement zeroizes through the backend exactly once and makes the
  // object unusable even when backend destruction is uncertain. The false
  // result reports that uncertainty; it never leaves a usable key behind.
  var zeroized: [UInt64] = []
  let retired = userKey.retire { reference in
    zeroized.append(reference)
    return true
  }
  #expect(retired)
  #expect(zeroized == [88])
  #expect(userKey.state == .retired)
  #expect(userKey.operate { $0 } == nil)
  let retiredAgain = userKey.retire { _ in true }
  #expect(!retiredAgain)
  #expect(zeroized == [88])

  var uncertain = KernelKey(id: 3, kind: .filesystem, reference: 99)!
  var uncertainZeroized: [UInt64] = []
  let failedRetire = uncertain.retire { reference in
    uncertainZeroized.append(reference)
    return false
  }
  #expect(!failedRetire)
  #expect(uncertainZeroized == [99])
  #expect(uncertain.state == .retired)
  #expect(uncertain.operate { $0 } == nil)
}

@Test func securityDeviceGrantRequiresInterruptRemappingAndExactIommuCoverage() {
  // Section 5.2: no device reaches a driver without interrupt remapping or
  // supported-IOMMU placement. A DMA-capable device additionally needs its
  // own translation domain (TARWIN-D0001); placement behind a shared or
  // unattributed IOMMU is enough only for a device that cannot issue DMA.
  #expect(!deviceDriverGrantSecurityPermitted(
    dmaCapable: true, coverage: .deviceDomain(.smmuv3), interruptRemapped: false))
  #expect(!deviceDriverGrantSecurityPermitted(
    dmaCapable: true, coverage: .none, interruptRemapped: true))
  #expect(!deviceDriverGrantSecurityPermitted(
    dmaCapable: true, coverage: .behindIommu(.smmuv3), interruptRemapped: true))
  #expect(!deviceDriverGrantSecurityPermitted(
    dmaCapable: true, coverage: .deviceDomain(.unsupported), interruptRemapped: true))
  #expect(deviceDriverGrantSecurityPermitted(
    dmaCapable: true, coverage: .deviceDomain(.smmuv3), interruptRemapped: true))

  #expect(!deviceDriverGrantSecurityPermitted(
    dmaCapable: false, coverage: .none, interruptRemapped: true))
  #expect(!deviceDriverGrantSecurityPermitted(
    dmaCapable: false, coverage: .behindIommu(.unsupported), interruptRemapped: true))
  #expect(!deviceDriverGrantSecurityPermitted(
    dmaCapable: false, coverage: .behindIommu(.smmuv3), interruptRemapped: false))
  #expect(deviceDriverGrantSecurityPermitted(
    dmaCapable: false, coverage: .behindIommu(.smmuv3), interruptRemapped: true))
  #expect(deviceDriverGrantSecurityPermitted(
    dmaCapable: false, coverage: .deviceDomain(.smmuv3), interruptRemapped: true))
}
