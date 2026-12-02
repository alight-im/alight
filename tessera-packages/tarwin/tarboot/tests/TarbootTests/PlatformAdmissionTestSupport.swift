import Tarboot

func admittedTestPlatform() -> PlatformAdmission {
  let facts = PlatformFacts(
    mobile: false, uefi: true, verified: true,
    firmwareMajor: 2, firmwareMinor: 9,
    tableMajor: 6, tableMinor: 4,
    iommuCoversAll: true, protectedRoot: true,
    monotonicCounter: true, sealedStorage: true,
    entropySource: true,
    memoryBytes: 17_179_869_184,
    storageBytes: 256_000_000_000,
    nvme: true, storageMajor: 1, storageMinor: 4)
  var processors = CpuIntersection(count: 0, common: 0, refused: false)
  precondition(addProcessor(&processors, mandatory: true, optional: 0x33))
  guard let admission = admitTarwinPlatform(facts: facts, processors: processors) else {
    preconditionFailure("valid test platform must admit")
  }
  return admission
}
