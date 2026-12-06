import TarwinBoot
import Testing

private func withSingleProcessor<T>(_ body: (UnsafeBufferPointer<FirmwareProcessor>) -> T) -> T {
  [FirmwareProcessor.empty].withUnsafeBufferPointer(body)
}

@Test func aarch64HoldProofRequiresPSCI11AndExactFreshStates() {
  withSingleProcessor { inventory in
    var queries: [UInt64] = []
    let hold = admitAArch64SecondaryCPUHold(
      inventory: inventory, bootHardwareID: 0, packedPSCIVersion: 0x0001_0001) { id in
        queries.append(id)
        return id == 0 ? .on : .off
      }
    #expect(hold?.processorCount == 1)
    #expect(hold?.bootHardwareID == 0)
    #expect(queries == [0])

    for version: UInt32 in [0x0001_0000, 0x0000_ffff, 0x8001_0001] {
      #expect(admitAArch64SecondaryCPUHold(
        inventory: inventory, bootHardwareID: 0, packedPSCIVersion: version) { _ in .on } == nil)
    }
    #expect(admitAArch64SecondaryCPUHold(
      inventory: inventory, bootHardwareID: 0, packedPSCIVersion: 0x0001_0001) { _ in .off } == nil)
    #expect(admitAArch64SecondaryCPUHold(
      inventory: inventory, bootHardwareID: 0, packedPSCIVersion: 0x0001_0001) { _ in nil } == nil)
    #expect(admitAArch64SecondaryCPUHold(
      inventory: inventory, bootHardwareID: 1, packedPSCIVersion: 0x0001_0001) { _ in .on } == nil)
  }
}

@Test func holdArtifactsDistinguishSameSizedInventorySubstitution() {
  let first = [
    FirmwareProcessor(hardwareID: 11, acpiUID: 11),
    FirmwareProcessor(hardwareID: 22, acpiUID: 22),
  ]
  let substituted = [
    FirmwareProcessor(hardwareID: 11, acpiUID: 11),
    FirmwareProcessor(hardwareID: 33, acpiUID: 33),
  ]
  first.withUnsafeBufferPointer { firstInventory in
    substituted.withUnsafeBufferPointer { substitutedInventory in
      let firstHold = admitX64ApplicationProcessorHold(
        inventory: firstInventory, bootHardwareID: 11,
        startState: { $0 == 11 ? .running : .notStarted })
      let substitutedHold = admitX64ApplicationProcessorHold(
        inventory: substitutedInventory, bootHardwareID: 11,
        startState: { $0 == 11 ? .running : .notStarted })
      #expect(firstHold != nil && substitutedHold != nil && firstHold != substitutedHold)
    }
  }
}

@Test func x64AndRV64HoldProofsCarryOnlyAdmittedInventoryEvidence() {
  withSingleProcessor { inventory in
    let x64 = admitX64ApplicationProcessorHold(inventory: inventory, bootHardwareID: 0) { id in
      id == 0 ? .running : .notStarted
    }
    #expect(x64?.processorCount == 1)
    #expect(x64?.bootHardwareID == 0)
    #expect(admitX64ApplicationProcessorHold(inventory: inventory, bootHardwareID: 0) { _ in
      .notStarted
    } == nil)

    let rv64 = admitRV64SecondaryHartHold(inventory: inventory, bootHardwareID: 0) { id in
      id == 0 ? .started : .stopped
    }
    #expect(rv64?.processorCount == 1)
    #expect(rv64?.bootHardwareID == 0)
    #expect(admitRV64SecondaryHartHold(inventory: inventory, bootHardwareID: 0) { _ in
      .stopped
    } == nil)

    if let x64, let rv64 {
      #expect(SecondaryProcessorHold.x64(x64) != .rv64(rv64))
    } else {
      Issue.record("both single-processor proofs must admit")
    }
  }
}
