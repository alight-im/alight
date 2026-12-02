import Tarboot
import Testing

private func facts(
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
    mobile: mobile, uefi: uefi, verified: verified, firmwareMajor: firmwareMajor,
    firmwareMinor: firmwareMinor, tableMajor: tableMajor, tableMinor: tableMinor,
    iommuCoversAll: iommuCoversAll, protectedRoot: protectedRoot,
    monotonicCounter: monotonicCounter, sealedStorage: sealedStorage,
    entropySource: entropySource, memoryBytes: memoryBytes, storageBytes: storageBytes,
    nvme: nvme, storageMajor: storageMajor, storageMinor: storageMinor)
}

@Test func platformAdmissionAcceptsOnlyMandatoryFirmwareAndTables() {
  #expect(admitsPlatform(facts()))
  #expect(admitsPlatform(facts(firmwareMajor: 3, firmwareMinor: 0, tableMajor: 7, tableMinor: 0)))
  #expect(!admitsPlatform(facts(verified: false)))
  #expect(!admitsPlatform(facts(firmwareMajor: 2, firmwareMinor: 8)))
  #expect(!admitsPlatform(facts(tableMajor: 6, tableMinor: 3)))

  #expect(admitsPlatform(facts(mobile: true, uefi: false, tableMajor: 0, tableMinor: 4, memoryBytes: 8_589_934_592)))
  #expect(!admitsPlatform(facts(mobile: true, uefi: false, tableMajor: 0, tableMinor: 3, memoryBytes: 8_589_934_592)))
  #expect(!admitsPlatform(facts(uefi: false, tableMajor: 0, tableMinor: 4)))
}

@Test func platformAdmissionRequiresIsolationRootEntropyMemoryAndStorage() {
  #expect(!admitsPlatform(facts(iommuCoversAll: false)))
  #expect(!admitsPlatform(facts(protectedRoot: false)))
  #expect(!admitsPlatform(facts(monotonicCounter: false)))
  #expect(!admitsPlatform(facts(sealedStorage: false)))
  #expect(!admitsPlatform(facts(entropySource: false)))

  #expect(admitsPlatform(facts(memoryBytes: 17_179_869_184)))
  #expect(!admitsPlatform(facts(memoryBytes: 17_179_869_183)))
  #expect(admitsPlatform(facts(mobile: true, memoryBytes: 8_589_934_592)))
  #expect(!admitsPlatform(facts(mobile: true, memoryBytes: 8_589_934_591)))
  #expect(admitsPlatform(facts(memoryBytes: UInt64(1) << 52)))
  #expect(admitsPlatform(facts(memoryBytes: (UInt64(1) << 52) + 4096)))
  #expect(admitsPlatform(facts(memoryBytes: UInt64.max)))

  #expect(admitsPlatform(facts(storageBytes: 256_000_000_000)))
  #expect(!admitsPlatform(facts(storageBytes: 255_999_999_999)))
}

@Test func platformAdmissionRequiresNVMe14OrUFS40() {
  #expect(admitsPlatform(facts(nvme: true, storageMajor: 1, storageMinor: 4)))
  #expect(admitsPlatform(facts(nvme: true, storageMajor: 2, storageMinor: 0)))
  #expect(!admitsPlatform(facts(nvme: true, storageMajor: 1, storageMinor: 3)))
  #expect(admitsPlatform(facts(nvme: false, storageMajor: 4, storageMinor: 0)))
  #expect(admitsPlatform(facts(nvme: false, storageMajor: 5, storageMinor: 0)))
  #expect(!admitsPlatform(facts(nvme: false, storageMajor: 3, storageMinor: 9)))
}

@Test func processorFeatureIntersectionFailsClosedAndKeepsOnlyCommonOptionalFeatures() {
  var cpus = CpuIntersection(count: 0, common: 0, refused: false)
  #expect(addProcessor(&cpus, mandatory: true, optional: 0b1101))
  #expect(addProcessor(&cpus, mandatory: true, optional: 0b0101))
  #expect(cpus.count == 2 && cpus.common == 0b0101 && !cpus.refused)
  #expect(!addProcessor(&cpus, mandatory: false, optional: UInt64.max))
  #expect(cpus.count == 2 && cpus.common == 0b0101 && cpus.refused)
  #expect(!addProcessor(&cpus, mandatory: true, optional: UInt64.max))

  cpus = CpuIntersection(count: 4095, common: 3, refused: false)
  #expect(addProcessor(&cpus, mandatory: true, optional: 7))
  #expect(cpus.count == 4096 && cpus.common == 3)
  #expect(!addProcessor(&cpus, mandatory: true, optional: 7))
  #expect(cpus.count == 4096 && cpus.refused)
}

@Test func platformAdmissionTokenRequiresPlatformAndCompleteProcessorEvidence() {
  var cpus = CpuIntersection(count: 0, common: 0, refused: false)
  #expect(admitTarwinPlatform(facts: facts(), processors: cpus) == nil)
  #expect(addProcessor(&cpus, mandatory: true, optional: 0b1101))
  #expect(addProcessor(&cpus, mandatory: true, optional: 0b0111))

  let admitted = admitTarwinPlatform(facts: facts(), processors: cpus)
  #expect(admitted?.processorCount == 2)
  #expect(admitted?.commonOptionalFeatures == 0b0101)
  #expect(admitTarwinPlatform(facts: facts(entropySource: false), processors: cpus) == nil)

  #expect(!addProcessor(&cpus, mandatory: false, optional: 0))
  #expect(admitTarwinPlatform(facts: facts(), processors: cpus) == nil)
}
