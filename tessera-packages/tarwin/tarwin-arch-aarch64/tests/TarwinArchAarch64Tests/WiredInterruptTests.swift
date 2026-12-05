import TarwinArchAarch64
import Testing

private func wiredTyper(spiBlocksMinusOne: UInt32 = 1, extendedBlocksMinusOne: UInt32 = 0)
  -> ArmGICDistributorTyper
{
  ArmGICDistributorTyper(
    rawValue: spiBlocksMinusOne | (1 << 8) | (extendedBlocksMinusOne << 27))
}

@Test func wiredSPIAdmissionUsesDistributorEvidenceAndCanonicalPriority() {
  let typer = wiredTyper()
  #expect(typer.spiCount == 64)
  #expect(typer.extendedSPICount == 32)
  #expect(armGICWiredSPIImplemented(32, typer: typer))
  #expect(armGICWiredSPIImplemented(95, typer: typer))
  #expect(!armGICWiredSPIImplemented(96, typer: typer))
  #expect(armGICWiredSPIImplemented(4096, typer: typer))
  #expect(armGICWiredSPIImplemented(4127, typer: typer))
  #expect(!armGICWiredSPIImplemented(4128, typer: typer))
  #expect(!armGICWiredSPIImplemented(16, typer: typer))
  #expect(!armGICWiredSPIImplemented(8192, typer: typer))

  guard let space = ArmGICPrioritySpace(implementedBits: 4) else {
    Issue.record("priority space")
    return
  }
  #expect(
    ArmGICWiredSPI(
      interruptID: 34, trigger: .level, priority: 0xa0,
      distributorTyper: typer, prioritySpace: space) != nil)
  #expect(
    ArmGICWiredSPI(
      interruptID: 34, trigger: .level, priority: 0xa4,
      distributorTyper: typer, prioritySpace: space) == nil)
  #expect(
    ArmGICWiredSPI(
      interruptID: 96, trigger: .edge, priority: 0xa0,
      distributorTyper: typer, prioritySpace: space) == nil)
}

@Test func wiredSPIRegisterIndexingDistinguishesArchitecturalAndExtendedSpaces() {
  let ordinary = armGICWiredRegisterBit(63)
  #expect(ordinary?.word == 1)
  #expect(ordinary?.mask == 0x8000_0000)
  let extended = armGICWiredRegisterBit(4096 + 1023)
  #expect(extended?.word == 31)
  #expect(extended?.mask == 0x8000_0000)
  #expect(armGICWiredRegisterBit(1020) == nil)
  #expect(armGICWiredRegisterBit(8192) == nil)

  let pending = armGICWiredPendingOffset(for: 63, set: true)
  #expect(pending?.offset == 0x204)
  #expect(pending?.mask == 0x8000_0000)
  let clear = armGICWiredPendingOffset(for: 63, set: false)
  #expect(clear?.offset == 0x284)
  let extendedPending = armGICWiredPendingOffset(for: 5119, set: true)
  #expect(extendedPending?.offset == 0x1600 + 31 * 4)
  #expect(extendedPending?.mask == 0x8000_0000)

  let firstPending = armGICWiredPendingOffset(for: 32, set: true)
  #expect(firstPending?.offset == 0x204)
  #expect(firstPending?.mask == 1)
  let active = armGICWiredActiveOffset(for: 32, set: true)
  #expect(active?.offset == 0x304)
  #expect(active?.mask == 1)
  let extendedActive = armGICWiredActiveOffset(for: 4096, set: false)
  #expect(extendedActive?.offset == 0x1c00)
  #expect(extendedActive?.mask == 1)
}

@Test func wiredSPIGroupTriggerPriorityAndRouterOffsetsAreExact() {
  let group = armGICWiredGroupOffset(for: 34, modifier: false)
  #expect(group?.offset == 0x84)
  #expect(group?.mask == 4)
  let modifier = armGICWiredGroupOffset(for: 34, modifier: true)
  #expect(modifier?.offset == 0xd04)
  #expect(modifier?.mask == 4)
  let extendedModifier = armGICWiredGroupOffset(for: 4097, modifier: true)
  #expect(extendedModifier?.offset == 0x3400)
  #expect(extendedModifier?.mask == 2)

  let ordinaryConfiguration = armGICWiredConfigurationOffset(for: 34)
  #expect(ordinaryConfiguration?.offset == 0xc08)
  #expect(ordinaryConfiguration?.indexInWord == 2)
  let extendedConfiguration = armGICWiredConfigurationOffset(for: 4096 + 17)
  #expect(extendedConfiguration?.offset == 0x3004)
  #expect(extendedConfiguration?.indexInWord == 1)

  #expect(armGICDistributorPriorityOffset(for: 34) == 0x422)
  #expect(armGICDistributorPriorityOffset(for: 4096) == 0x2000)
  #expect(armGICWiredRouterOffset(for: 34) == 0x6000 + 34 * 8)
  #expect(armGICWiredRouterOffset(for: 4096) == 0x8000)
  #expect(armGICWiredRouterOffset(for: 4097) == 0x8008)
  #expect(armGICWiredRouterOffset(for: 16) == nil)
}
