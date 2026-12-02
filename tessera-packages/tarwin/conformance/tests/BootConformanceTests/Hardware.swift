import Tarboot
import Testing

private func conformingFacts(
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

@Test func section5HardwareAdmissionIsFailClosedAtEveryBoundary() {
  #expect(admitsPlatform(conformingFacts()))
  #expect(admitsPlatform(conformingFacts(firmwareMajor: 3, firmwareMinor: 0)))
  #expect(admitsPlatform(conformingFacts(tableMajor: 7, tableMinor: 0)))
  #expect(!admitsPlatform(conformingFacts(firmwareMajor: 2, firmwareMinor: 8)))
  #expect(!admitsPlatform(conformingFacts(tableMajor: 6, tableMinor: 3)))

  // A raw SoC chain is a mobile verified-boot platform with a device tree;
  // there is no non-mobile raw-payload carve-out.
  #expect(
    admitsPlatform(conformingFacts(
      mobile: true, uefi: false, tableMajor: 0, tableMinor: 4,
      memoryBytes: 8_589_934_592)))
  #expect(
    !admitsPlatform(conformingFacts(
      mobile: true, uefi: false, tableMajor: 0, tableMinor: 3,
      memoryBytes: 8_589_934_592)))
  #expect(!admitsPlatform(conformingFacts(uefi: false, tableMajor: 0, tableMinor: 4)))
}

@Test func section5IsolationRootsEntropyAndCapacityAreMandatory() {
  #expect(!admitsPlatform(conformingFacts(verified: false)))
  #expect(!admitsPlatform(conformingFacts(iommuCoversAll: false)))
  #expect(!admitsPlatform(conformingFacts(protectedRoot: false)))
  #expect(!admitsPlatform(conformingFacts(monotonicCounter: false)))
  #expect(!admitsPlatform(conformingFacts(sealedStorage: false)))
  #expect(!admitsPlatform(conformingFacts(entropySource: false)))

  #expect(!admitsPlatform(conformingFacts(memoryBytes: 17_179_869_183)))
  #expect(!admitsPlatform(conformingFacts(mobile: true, memoryBytes: 8_589_934_591)))
  #expect(!admitsPlatform(conformingFacts(storageBytes: 255_999_999_999)))

  // Storage is NVMe 1.4 or newer, or UFS 4.0 or newer; the other storage
  // family does not lower the minimum of the selected one.
  #expect(!admitsPlatform(conformingFacts(nvme: true, storageMajor: 1, storageMinor: 3)))
  #expect(admitsPlatform(conformingFacts(nvme: true, storageMajor: 2, storageMinor: 0)))
  #expect(!admitsPlatform(conformingFacts(nvme: false, storageMajor: 3, storageMinor: 9)))
  #expect(admitsPlatform(conformingFacts(nvme: false, storageMajor: 4, storageMinor: 0)))
}

@Test func bootPreparationRequiresACompleteAdmittedProcessorInventory() {
  var cpus = CpuIntersection(count: 0, common: 0, refused: false)
  #expect(admitTarwinPlatform(facts: conformingFacts(), processors: cpus) == nil)

  // Mandatory evidence is per processor. Optional capabilities are the
  // intersection, never a union that would let one CPU execute another CPU's
  // feature-dependent kernel path.
  #expect(addProcessor(&cpus, mandatory: true, optional: 0b1101))
  #expect(addProcessor(&cpus, mandatory: true, optional: 0b0111))
  let admitted = admitTarwinPlatform(facts: conformingFacts(), processors: cpus)
  #expect(admitted?.processorCount == 2)
  #expect(admitted?.commonOptionalFeatures == 0b0101)
  #expect(admitTarwinPlatform(facts: conformingFacts(entropySource: false), processors: cpus) == nil)

  #expect(!addProcessor(&cpus, mandatory: false, optional: UInt64.max))
  #expect(cpus.refused)
  #expect(admitTarwinPlatform(facts: conformingFacts(), processors: cpus) == nil)
}
