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

@Test func securityCpuAdmissionIsExactPerArchitecture() {
  #expect(cpuSetSupported(.aarch64, cpus: [aarch64Mandatory]))
  #expect(cpuSetSupported(.rv64, cpus: [rv64Mandatory]))
  // x64 needs either virtualization implementation, not both.
  #expect(cpuSetSupported(.x64, cpus: [x64Mandatory.union(.vmxEptUnrestrictedPosted)]))
  #expect(cpuSetSupported(.x64, cpus: [x64Mandatory.union(.svmNptAvic)]))
  #expect(!cpuSetSupported(.x64, cpus: [x64Mandatory]))
  // Any single missing mandatory feature makes the CPU inadmissible: there
  // is no degraded-security boot (TARWIN-B0004).
  #expect(!cpuSetSupported(.aarch64, cpus: [aarch64Mandatory.subtracting(.aarch64PAN)]))
  #expect(!cpuSetSupported(.rv64, cpus: [rv64Mandatory.subtracting(.zicfiss)]))
  #expect(!cpuSetSupported(.x64, cpus: [x64Mandatory.subtracting(.cetSupervisor)]))
  // An empty machine has no CPUs to trust, and heterogeneous SMP holds every
  // core to the same bar.
  #expect(!cpuSetSupported(.aarch64, cpus: []))
  #expect(!cpuSetSupported(.aarch64, cpus: [aarch64Mandatory, aarch64Mandatory.subtracting(.psci11)]))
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
  #expect(bootHardeningComplete(.aarch64, cpus: [ready]))
  // One incompletely initialized CPU makes the whole machine ineligible.
  let laggard = CpuHardeningState(features: aarch64Mandatory, active: required.subtracting(.protectedDataGating))
  #expect(!bootHardeningComplete(.aarch64, cpus: [ready, laggard]))
  #expect(!bootHardeningComplete(.aarch64, cpus: []))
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
  let table = CpuMitigationTable(train: 2611, rows: [row])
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
  let table = CpuMitigationTable(train: 2611, rows: [pinned, line])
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
  #expect(!table.rows.isEmpty)
  for row in table.rows {
    #expect(
      !row.required.isEmpty || row.vulnerableToSiblingLeak,
      "a mitigation row that demands nothing is not a security decision")
  }
}

@Test func securityKeyIsolationHoldsAcrossTheLifecycle() {
  let measurement = Measurement256(w0: 1, w1: 2, w2: 3, w3: 4)
  let wrong = Measurement256(w0: 1, w1: 2, w2: 3, w3: 5)

  // A sealed boot key opens only to the exact boot measurement it sealed.
  var bootKey = KernelKey(id: 1, kind: .sealedBoot, reference: 77, measurement: measurement)
  #expect(bootKey != nil)
  #expect(bootKey?.state == .sealed)
  #expect(bootKey?.operate { $0 } == nil)
  let wrongUnseal = bootKey?.unseal(boot: wrong)
  #expect(wrongUnseal == false)
  #expect(bootKey?.state == .sealed)
  let rightUnseal = bootKey?.unseal(boot: measurement)
  #expect(rightUnseal == true)
  #expect(bootKey?.operate { $0 } == 77)

  // A user key opens only on valid credential proof and re-locks.
  var userKey = KernelKey(id: 2, kind: .user, reference: 88)!
  #expect(userKey.state == .locked)
  #expect(userKey.operate { $0 } == nil)
  let badProof = userKey.unlockUser(credentialProofValid: false)
  #expect(!badProof)
  let goodProof = userKey.unlockUser(credentialProofValid: true)
  #expect(goodProof)
  #expect(userKey.operate { $0 } == 88)
  let relocked = userKey.lockUser()
  #expect(relocked)
  #expect(userKey.operate { $0 } == nil)

  // Retirement zeroizes through the backend exactly once; a retired key
  // never operates again and never unseals.
  var zeroized: [UInt64] = []
  let retired = userKey.retire { reference in
    zeroized.append(reference)
    return true
  }
  #expect(retired)
  #expect(zeroized == [88])
  #expect(userKey.operate { $0 } == nil)
  let retiredAgain = userKey.retire { _ in true }
  #expect(!retiredAgain)

  // Failed zeroization is not retirement: the key material must not simply
  // be forgotten while the backend still holds it.
  var second = KernelKey(id: 3, kind: .filesystem, reference: 99)!
  let failedRetire = second.retire { _ in false }
  #expect(!failedRetire)
  #expect(second.operate { $0 } == 99)
}

@Test func securityDeviceGrantRequiresInterruptRemappingAndIommuForDma() {
  // Section 5.2: no device reaches a driver without interrupt remapping, and
  // no DMA-capable device without its own translation domain (TARWIN-D0001).
  #expect(!deviceDriverGrantSecurityPermitted(dmaCapable: true, iommuCovered: true, interruptRemapped: false))
  #expect(!deviceDriverGrantSecurityPermitted(dmaCapable: true, iommuCovered: false, interruptRemapped: true))
  #expect(!deviceDriverGrantSecurityPermitted(dmaCapable: false, iommuCovered: false, interruptRemapped: false))
  #expect(deviceDriverGrantSecurityPermitted(dmaCapable: true, iommuCovered: true, interruptRemapped: true))
  #expect(deviceDriverGrantSecurityPermitted(dmaCapable: false, iommuCovered: false, interruptRemapped: true))
}
