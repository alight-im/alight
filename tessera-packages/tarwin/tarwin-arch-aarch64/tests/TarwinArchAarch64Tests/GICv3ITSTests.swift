import Testing
@testable import TarwinArchAarch64

private func itsTyper(
  physicalLPIs: Bool = true, pta: Bool = true,
  deviceIDBits: UInt8 = 20, interruptIDBits: UInt8 = 16,
  cil: Bool = true, cidBitsMinus1: UInt64 = 3
) -> ArmGICITSTyper {
  var raw: UInt64 = 0
  if physicalLPIs { raw |= 1 }
  raw |= UInt64(7) << 4 // ITT entry size 8
  raw |= UInt64(interruptIDBits - 1) << 8
  raw |= UInt64(deviceIDBits - 1) << 13
  if pta { raw |= 1 << 19 }
  if cil { raw |= UInt64(1) << 36 } else { raw |= cidBitsMinus1 << 32 }
  return ArmGICITSTyper(rawValue: raw)
}

@Test func itsTyperDecodesExactWidthsAndForms() {
  let typer = itsTyper()
  #expect(typer.supportsPhysicalLPIs)
  #expect(typer.ittEntrySize == 8)
  #expect(typer.deviceIDBits == 20)
  #expect(typer.interruptIDBits == 16)
  #expect(typer.targetsArePhysicalAddresses)
  #expect(typer.collectionIDLimit16)
  #expect(typer.collectionIDBits == 16)

  let narrow = itsTyper(cil: false, cidBitsMinus1: 3)
  #expect(!narrow.collectionIDLimit16)
  #expect(narrow.collectionIDBits == 4)

  #expect(ArmGICITSCapabilities(typer: typer) != nil)
  let noLPIs = itsTyper(physicalLPIs: false)
  #expect(ArmGICITSCapabilities(typer: noLPIs) == nil)
}

@Test func itsCapabilityWidthChecksAreExact() {
  let caps = ArmGICITSCapabilities(typer: itsTyper())!
  #expect(caps.deviceIDFits((1 << 20) - 1))
  #expect(!caps.deviceIDFits(1 << 20))
  #expect(caps.eventIDFits((1 << 16) - 1))
  #expect(!caps.eventIDFits(1 << 16))
  #expect(caps.collectionFits(0xffff))
  let narrowCaps = ArmGICITSCapabilities(typer: itsTyper(cil: false, cidBitsMinus1: 3))!
  #expect(narrowCaps.collectionFits(15))
  #expect(!narrowCaps.collectionFits(16))
}

@Test func gicv41DirectInjectionEvidenceIsMachineWideAndFailClosed() {
  // VIL clear means the architectural full sixteen-bit vPE identifier space.
  let full = ArmGICDistributorTyper2(rawValue: 0)
  #expect(!full.vpeIdentifierWidthLimited)
  #expect(full.vpeIdentifierBits == 16)
  // VIL set makes VID (bits [4:0], already in place) width−1.
  let narrow = ArmGICDistributorTyper2(rawValue: 1 << 7 | 7)
  #expect(narrow.vpeIdentifierWidthLimited)
  #expect(narrow.vpeIdentifierBits == 8)
  #expect(ArmGICDistributorTyper2(rawValue: 1 << 7 | 15).vpeIdentifierBits == 16)
  // The vPE command field is sixteen bits; evidence claiming more is malformed,
  // not a wider identifier space.
  #expect(ArmGICDistributorTyper2(rawValue: 1 << 7 | 16).vpeIdentifierBits == nil)
  #expect(ArmGICDistributorTyper2(rawValue: 1 << 7 | 31).vpeIdentifierBits == nil)

  func evidence(
    its: UInt64, redistributor: UInt64, distributor: UInt32
  ) -> ArmGICv41DirectInjectionCapabilities? {
    ArmGICv41DirectInjectionCapabilities(
      itsTyper: ArmGICITSTyper(rawValue: its),
      distributorTyper2: ArmGICDistributorTyper2(rawValue: distributor),
      redistributorTyperIntersection: ArmGICRedistributorTyper(rawValue: redistributor))
  }
  let virtualITS = UInt64(1) << 1
  let vmovp = UInt64(1) << 37
  let vmapp = UInt64(1) << 40
  let virtualRD = UInt64(1) << 1
  let rvpeid = UInt64(1) << 7

  let singleMove = evidence(
    its: virtualITS | vmovp | vmapp, redistributor: virtualRD | rvpeid,
    distributor: narrow.rawValue)
  #expect(singleMove != nil)
  #expect(singleMove?.vpeIdentifierBits == 8)
  #expect(singleMove?.vpeIdentifierLimit == 256)
  #expect(singleMove?.vpeIdentifierFits(255) == true)
  #expect(singleMove?.vpeIdentifierFits(256) == false)
  #expect(singleMove?.hasSingleVMOVPCommand == true)

  // Without VMOVP the architecture still has direct injection; movement uses
  // the multi-ITS list serialization rather than one command.
  let listMove = evidence(
    its: virtualITS | vmapp, redistributor: virtualRD | rvpeid,
    distributor: narrow.rawValue)
  #expect(listMove?.hasSingleVMOVPCommand == false)

  // Every architectural leg is mandatory evidence: virtual LPIs and VMAPP at
  // the ITS, virtual LPIs and RVPEID at every redistributor, and a valid width.
  #expect(evidence(its: vmovp | vmapp, redistributor: virtualRD | rvpeid, distributor: narrow.rawValue) == nil)
  #expect(evidence(its: virtualITS | vmovp, redistributor: virtualRD | rvpeid, distributor: narrow.rawValue) == nil)
  #expect(evidence(its: virtualITS | vmovp | vmapp, redistributor: rvpeid, distributor: narrow.rawValue) == nil)
  #expect(evidence(its: virtualITS | vmovp | vmapp, redistributor: virtualRD, distributor: narrow.rawValue) == nil)
  #expect(evidence(its: virtualITS | vmovp | vmapp, redistributor: virtualRD | rvpeid, distributor: 1 << 7 | 16) == nil)
}

private func directInjectionCapabilities(vpeBits: UInt8 = 16) -> ArmGICv41DirectInjectionCapabilities {
  let virtualITS = UInt64(1) << 1
  let vmapp = UInt64(1) << 40
  let virtualRD = UInt64(1) << 1
  let rvpeid = UInt64(1) << 7
  let distributor = vpeBits == 16 ? UInt32(0) : UInt32(1 << 7 | UInt32(vpeBits - 1))
  return ArmGICv41DirectInjectionCapabilities(
    itsTyper: ArmGICITSTyper(rawValue: virtualITS | vmapp),
    distributorTyper2: ArmGICDistributorTyper2(rawValue: distributor),
    redistributorTyperIntersection: ArmGICRedistributorTyper(rawValue: virtualRD | rvpeid))!
}

@Test func gicv41VMAPPCommandsEncodeExactBytes() {
  let map = armGICv41MapVPECommand(
    vpe: 0x123, target: .physical(0x0802_0000), pendingTable: 0x0210_0000,
    configurationTable: 0x0220_0000, tableBits: 16, doorbell: 8192,
    allocate: true, pendingTableZeroed: true)
  #expect(map != nil)
  #expect(map?.word0 == 0x0000_0000_0220_0329)
  #expect(map?.word1 == 0x0000_0123_0000_2000)
  #expect(map?.word2 == 0x8000_0000_0802_0000)
  #expect(map?.word3 == 0x0000_0000_0210_000f)

  let shared = armGICv41MapVPECommand(
    vpe: 0x123, target: .physical(0x0802_0000), pendingTable: 0x0210_0000,
    configurationTable: 0x0220_0000, tableBits: 16, doorbell: 8192,
    allocate: false, pendingTableZeroed: false)
  #expect(shared?.word0 == 0x0000_0000_0220_0029)

  // The final unmap sets the architectural deallocation transition bit;
  // unmapping one ITS of several does not.
  let finalUnmap = armGICv41UnmapVPECommand(vpe: 0x123, deallocate: true)
  #expect(finalUnmap.word0 == 0x129)
  #expect(finalUnmap.word1 == UInt64(0x123) << 32)
  #expect(finalUnmap.word2 == 0)
  let sharedUnmap = armGICv41UnmapVPECommand(vpe: 0x123, deallocate: false)
  #expect(sharedUnmap.word0 == 0x29)

  // Misaligned tables or targets, an impossible table width and a non-LPI
  // doorbell never produce command bytes.
  #expect(armGICv41MapVPECommand(
    vpe: 1, target: .physical(0x0802_8000), pendingTable: 0x0210_0000,
    configurationTable: 0x0220_0000, tableBits: 16, doorbell: 8192,
    allocate: true, pendingTableZeroed: true) == nil)
  #expect(armGICv41MapVPECommand(
    vpe: 1, target: .physical(0x0802_0000), pendingTable: 0x0210_0000,
    configurationTable: 0x0220_0000, tableBits: 13, doorbell: 8192,
    allocate: true, pendingTableZeroed: true) == nil)
  #expect(armGICv41MapVPECommand(
    vpe: 1, target: .physical(0x0802_0000), pendingTable: 0x0210_0000,
    configurationTable: 0x0220_0000, tableBits: 16, doorbell: 1023,
    allocate: true, pendingTableZeroed: true) == nil)
}

@Test func gicv41VirtualRouteAndMovementCommandsEncodeExactBytes() {
  let map = armGICv41MapVirtualInterruptCommand(
    device: 0x42, event: 7, vpe: 0x123, virtualInterrupt: 8193)
  #expect(map != nil)
  #expect(map?.word0 == 0x2a | UInt64(0x42) << 32)
  #expect(map?.word1 == UInt64(0x123) << 32 | 7)
  #expect(map?.word2 == 0x0000_03ff_0000_2001)
  #expect(map?.word3 == 0)
  #expect(armGICv41MapVirtualInterruptCommand(
    device: 0x42, event: 7, vpe: 0x123, virtualInterrupt: 1023) == nil)

  let move = armGICv41MoveVirtualInterruptCommand(device: 0x42, event: 7, vpe: 0x124)
  #expect(move.word0 == 0x21 | UInt64(0x42) << 32)
  #expect(move.word1 == UInt64(0x124) << 32 | 7)
  #expect(move.word2 == 0x0000_03ff_0000_0001)

  let moveVPE = armGICv41MoveVPECommand(
    vpe: 0x123, target: .physical(0x0804_0000), sequence: 9, itsList: 3,
    doorbell: 8192)
  #expect(moveVPE != nil)
  #expect(moveVPE?.word0 == 0x22 | UInt64(9) << 32)
  #expect(moveVPE?.word1 == UInt64(0x123) << 32 | 3)
  #expect(moveVPE?.word2 == 0x8000_0000_0804_0000)
  #expect(moveVPE?.word3 == 8192)
  #expect(armGICv41MoveVPECommand(
    vpe: 0x123, target: .physical(0x0804_8000), sequence: 9, itsList: 3,
    doorbell: 8192) == nil)
  #expect(armGICv41MoveVPECommand(
    vpe: 0x123, target: .physical(0x0804_0000), sequence: 9, itsList: 3,
    doorbell: 1023) == nil)

  let sync = armGICv41SynchronizeCommand(vpe: 0x123)
  #expect(sync.word0 == 0x25)
  #expect(sync.word1 == UInt64(0x123) << 32)
  let invall = armGICv41InvalidateAllCommand(vpe: 0x123)
  #expect(invall.word0 == 0x2d)
  #expect(invall.word1 == UInt64(0x123) << 32)
}

@Test func gicv41RegisterValuesAndWidthValidationAreExact() {
  #expect(armGICv41InvalidateLPIRegisterValue(vpe: 0x123, virtualInterrupt: 8193)
    == 0x8000_0123_0000_2001)
  #expect(armGICv41InvalidateLPIRegisterValue(vpe: 0x123, virtualInterrupt: 8191) == nil)
  #expect(armGICv41InvalidateAllRegisterValue(vpe: 0x123) == 0x8000_0123_0000_0000)

  #expect(armGICv41VPEPendingBaseResidentValue(vpe: 0x123, group0: true, group1: true)
    == 0x8c00_0000_0000_0123)
  #expect(armGICv41VPEPendingBaseResidentValue(vpe: 0x123, group0: false, group1: true)
    == 0x8400_0000_0000_0123)
  #expect(armGICv41VPEPendingBaseNonResidentValue(requestDoorbell: true)
    == UInt64(1) << 62)
  #expect(armGICv41VPEPendingBaseNonResidentValue(requestDoorbell: false)
    == UInt64(1) << 61)
  let state = armGICv41VPEPendingBaseReadbackState(UInt64(3) << 60)
  #expect(state.dirty)
  #expect(state.pendingLast)

  let itsCaps = ArmGICITSCapabilities(typer: itsTyper())!
  let narrowDirect = directInjectionCapabilities(vpeBits: 8)
  #expect(ArmITSCommand.validatedMapVirtualPE(
    vpe: 255, target: .physical(0x0802_0000), pendingTable: 0x0210_0000,
    configurationTable: 0x0220_0000, tableBits: 16, doorbell: 8192,
    allocate: true, pendingTableZeroed: true,
    itsCapabilities: itsCaps, capabilities: narrowDirect) != nil)
  #expect(ArmITSCommand.validatedMapVirtualPE(
    vpe: 256, target: .physical(0x0802_0000), pendingTable: 0x0210_0000,
    configurationTable: 0x0220_0000, tableBits: 16, doorbell: 8192,
    allocate: true, pendingTableZeroed: true,
    itsCapabilities: itsCaps, capabilities: narrowDirect) == nil)
  // The target form is machine evidence, not a caller preference.
  let processorCaps = ArmGICITSCapabilities(typer: itsTyper(pta: false))!
  let processorMap = ArmITSCommand.validatedMapVirtualPE(
    vpe: 255, target: .processorNumber(3), pendingTable: 0x0210_0000,
    configurationTable: 0x0220_0000, tableBits: 16, doorbell: 8192,
    allocate: true, pendingTableZeroed: true,
    itsCapabilities: processorCaps, capabilities: narrowDirect)
  #expect(processorMap != nil)
  #expect(processorMap?.word2 == UInt64(1) << 63 | UInt64(3) << 16)
  #expect(ArmITSCommand.validatedMapVirtualPE(
    vpe: 255, target: .physical(0x0802_0000), pendingTable: 0x0210_0000,
    configurationTable: 0x0220_0000, tableBits: 16, doorbell: 8192,
    allocate: true, pendingTableZeroed: true,
    itsCapabilities: processorCaps, capabilities: narrowDirect) == nil)
  #expect(ArmITSCommand.validatedMapVirtualPE(
    vpe: 255, target: .processorNumber(3), pendingTable: 0x0210_0000,
    configurationTable: 0x0220_0000, tableBits: 16, doorbell: 8192,
    allocate: true, pendingTableZeroed: true,
    itsCapabilities: itsCaps, capabilities: narrowDirect) == nil)
  #expect(ArmITSCommand.validatedMoveVirtualPE(
    vpe: 255, target: .physical(0x0802_0000), sequence: 1, itsList: 0,
    doorbell: 8192, itsCapabilities: processorCaps, capabilities: narrowDirect) == nil)

  #expect(ArmITSCommand.validatedMapVirtualInterrupt(
    device: 0x42, event: 7, vpe: 255, virtualInterrupt: 8193, tableBits: 16,
    itsCapabilities: itsCaps, directCapabilities: narrowDirect) != nil)
  #expect(ArmITSCommand.validatedMapVirtualInterrupt(
    device: 0x42, event: 7, vpe: 256, virtualInterrupt: 8193, tableBits: 16,
    itsCapabilities: itsCaps, directCapabilities: narrowDirect) == nil)
  #expect(ArmITSCommand.validatedMapVirtualInterrupt(
    device: 0x42, event: 7, vpe: 255, virtualInterrupt: 16_384, tableBits: 14,
    itsCapabilities: itsCaps, directCapabilities: narrowDirect) == nil)
  #expect(ArmITSCommand.validatedMoveVirtualInterrupt(
    device: 0x42, event: 7, vpe: 256,
    itsCapabilities: itsCaps, directCapabilities: narrowDirect) == nil)
  #expect(ArmITSCommand.validatedVirtualSynchronize(vpe: 256, capabilities: narrowDirect) == nil)
  #expect(ArmITSCommand.validatedInvalidateVirtualAll(vpe: 256, capabilities: narrowDirect) == nil)
}

@Test func itsMapCollectionEncodesExactPhysicalTarget() {
  let caps = ArmGICITSCapabilities(typer: itsTyper())!
  let command = ArmITSCommand.validatedMapCollection(
    collection: 5, target: .physical(0x0802_0000), valid: true, capabilities: caps)
  #expect(command != nil)
  #expect(command?.word0 == 0x09)
  #expect(command?.word1 == 0)
  #expect(command?.word2 == 0x8000_0000_0802_0005)
  #expect(command?.word3 == 0)

  let invalid = ArmITSCommand.validatedMapCollection(
    collection: 5, target: .physical(0x0802_0000), valid: false, capabilities: caps)
  #expect(invalid?.word2 == 0x0000_0000_0802_0005)
}

@Test func itsMapCollectionEncodesExactProcessorNumberTarget() {
  let caps = ArmGICITSCapabilities(typer: itsTyper(pta: false))!
  let command = ArmITSCommand.validatedMapCollection(
    collection: 5, target: .processorNumber(3), valid: true, capabilities: caps)
  #expect(command?.word0 == 0x09)
  #expect(command?.word2 == 0x8000_0000_0003_0005)

  // The wrong form for the machine is unrepresentable in both directions.
  #expect(ArmITSCommand.validatedMapCollection(
    collection: 5, target: .physical(0x0802_0000), valid: true, capabilities: caps) == nil)
  let ptaCaps = ArmGICITSCapabilities(typer: itsTyper())!
  #expect(ArmITSCommand.validatedMapCollection(
    collection: 5, target: .processorNumber(3), valid: true, capabilities: ptaCaps) == nil)

  // Misaligned or zero redistributor bases never produce bytes.
  #expect(armGICITSTargetField(.physical(0)) == nil)
  #expect(armGICITSTargetField(.physical(0x0802_8000)) == nil)
  #expect(armGICITSTargetField(.physical(UInt64(1) << 52)) == nil)
}

@Test func itsGICRProcessorNumberFieldIsExact() {
  // GICR_TYPER bits [23:8] carry the processor number.
  #expect(armGICRedistributorProcessorNumber(UInt64(0x2a) << 8) == 0x2a)
  #expect(armGICRedistributorProcessorNumber(UInt64(0xffff) << 8) == 0xffff)
  #expect(armGICRedistributorProcessorNumber(UInt64(0x1_0000) << 8) == 0)
}

@Test func itsValidatedCommandsEncodeExactBytes() {
  let caps = ArmGICITSCapabilities(typer: itsTyper())!

  let mapti = ArmITSCommand.validatedMapEvent(
    device: 0x42, event: 7, physicalInterrupt: 8192, collection: 3, capabilities: caps)
  #expect(mapti != nil)
  #expect(mapti?.word0 == 0x0a | UInt64(0x42) << 32)
  #expect(mapti?.word1 == 7 | UInt64(8192) << 32)
  #expect(mapti?.word2 == 3)
  #expect(mapti?.word3 == 0)

  let movi = ArmITSCommand.validatedMoveInterrupt(
    device: 0x42, event: 7, collection: 9, capabilities: caps)
  #expect(movi?.word0 == 0x01 | UInt64(0x42) << 32)
  #expect(movi?.word1 == 7)
  #expect(movi?.word2 == 9)

  let int = ArmITSCommand.validatedInterrupt(device: 0x42, event: 7, capabilities: caps)
  #expect(int?.word0 == 0x03 | UInt64(0x42) << 32)
  #expect(int?.word1 == 7)
  #expect(int?.word2 == 0)

  let clear = ArmITSCommand.validatedClear(device: 0x42, event: 7, capabilities: caps)
  #expect(clear?.word0 == 0x04 | UInt64(0x42) << 32)

  let discard = ArmITSCommand.validatedDiscard(device: 0x42, event: 7, capabilities: caps)
  #expect(discard?.word0 == 0x0f | UInt64(0x42) << 32)

  // INV carries only device and event; the collection is whatever the
  // mapping itself names, so word2 stays zero.
  let inv = ArmITSCommand.validatedInvalidate(device: 0x42, event: 7, capabilities: caps)
  #expect(inv?.word0 == 0x0c | UInt64(0x42) << 32)
  #expect(inv?.word1 == 7)
  #expect(inv?.word2 == 0)

  let invall = ArmITSCommand.validatedInvalidateAll(collection: 11, capabilities: caps)
  #expect(invall?.word0 == 0x0d)
  #expect(invall?.word2 == 11)
}

@Test func itsValidatedCommandsRejectWidthsTheMachineCannotRepresent() {
  let caps = ArmGICITSCapabilities(typer: itsTyper(deviceIDBits: 8, interruptIDBits: 8))!
  #expect(ArmITSCommand.validatedInterrupt(device: 255, event: 255, capabilities: caps) != nil)
  #expect(ArmITSCommand.validatedInterrupt(device: 256, event: 0, capabilities: caps) == nil)
  #expect(ArmITSCommand.validatedInterrupt(device: 0, event: 256, capabilities: caps) == nil)
  #expect(ArmITSCommand.validatedDiscard(device: 256, event: 0, capabilities: caps) == nil)
  #expect(ArmITSCommand.validatedInvalidate(device: 0, event: 256, capabilities: caps) == nil)
  #expect(ArmITSCommand.validatedMoveInterrupt(
    device: 0, event: 0, collection: 3, capabilities: caps) != nil)

  // A non-LPI physical ID is never a translation target.
  #expect(ArmITSCommand.validatedMapEvent(
    device: 0, event: 0, physicalInterrupt: 1023, collection: 0, capabilities: caps) == nil)
  #expect(ArmITSCommand.validatedMapEvent(
    device: 0, event: 0, physicalInterrupt: 33, collection: 0, capabilities: caps) == nil)
}

@Test func itsSynchronizeAndMoveAllEncodeExactTargets() {
  let caps = ArmGICITSCapabilities(typer: itsTyper())!
  let sync = ArmITSCommand.validatedSynchronize(target: .physical(0x0802_0000), capabilities: caps)
  #expect(sync?.word0 == 0x05)
  #expect(sync?.word1 == 0)
  #expect(sync?.word2 == 0x0000_0000_0802_0000)
  #expect(sync?.word3 == 0)

  let movall = ArmITSCommand.validatedMoveAll(
    from: .physical(0x0802_0000), to: .physical(0x0804_0000), capabilities: caps)
  #expect(movall?.word0 == 0x0e)
  #expect(movall?.word2 == 0x0000_0000_0802_0000)
  #expect(movall?.word3 == 0x0000_0000_0804_0000)

  // MOVALL is undefined on a PTA=0 machine.
  let processorCaps = ArmGICITSCapabilities(typer: itsTyper(pta: false))!
  #expect(ArmITSCommand.validatedMoveAll(
    from: .physical(0x0802_0000), to: .physical(0x0804_0000),
    capabilities: processorCaps) == nil)
  let processorSync = ArmITSCommand.validatedSynchronize(
    target: .processorNumber(2), capabilities: processorCaps)
  #expect(processorSync?.word2 == 0x0000_0000_0002_0000)
}

@Test func itsValidatedMapDeviceAndMapInterruptAreExact() {
  let caps = ArmGICITSCapabilities(typer: itsTyper())!
  let mapd = ArmITSCommand.validatedMapDevice(
    device: 0x42, interruptTranslationTablePhysical: 0x0200_0000, entriesLog2: 12,
    valid: true, capabilities: caps)
  #expect(mapd != nil)
  #expect(mapd?.word0 == 0x08 | UInt64(0x42) << 32)
  #expect(mapd?.word1 == 11)
  #expect(mapd?.word2 == (UInt64(1) << 63) | 0x0200_0000)
  #expect(mapd?.word3 == 0)

  // Event width beyond the machine's input width is unrepresentable.
  #expect(ArmITSCommand.validatedMapDevice(
    device: 0x42, interruptTranslationTablePhysical: 0x0200_0000, entriesLog2: 17,
    valid: true, capabilities: caps) == nil)
  let narrowCaps = ArmGICITSCapabilities(typer: itsTyper(deviceIDBits: 8))!
  #expect(ArmITSCommand.validatedMapDevice(
    device: 256, interruptTranslationTablePhysical: 0x0200_0000, entriesLog2: 4,
    valid: true, capabilities: narrowCaps) == nil)
  // Misaligned ITT memory never produces bytes.
  #expect(ArmITSCommand.validatedMapDevice(
    device: 0x42, interruptTranslationTablePhysical: 0x0200_0080, entriesLog2: 4,
    valid: true, capabilities: caps) == nil)

  let mapi = ArmITSCommand.validatedMapInterrupt(
    device: 0x42, event: 7, collection: 3, capabilities: caps)
  #expect(mapi != nil)
  #expect(mapi?.word0 == 0x0b | UInt64(0x42) << 32)
  #expect(mapi?.word1 == 7)
  #expect(mapi?.word2 == 3)
  #expect(mapi?.word3 == 0)
  // Device 0x42 fits eight bits, so the narrow machine accepts it; 256 does not.
  #expect(ArmITSCommand.validatedMapInterrupt(
    device: 0x42, event: 7, collection: 3, capabilities: narrowCaps) != nil)
  #expect(ArmITSCommand.validatedMapInterrupt(
    device: 256, event: 7, collection: 3, capabilities: narrowCaps) == nil)
}

@Test func itsCommandWriterAndReaderArithmeticIsExact() {
  #expect(armGICITSCommandWriterValue(byteOffset: 0, queueBytes: 4096) == 0)
  #expect(armGICITSCommandWriterValue(byteOffset: 64, queueBytes: 4096) == 64)
  #expect(armGICITSCommandWriterValue(byteOffset: 4064, queueBytes: 4096) == 4064)
  #expect(armGICITSCommandWriterValue(byteOffset: 4096, queueBytes: 4096) == nil)
  #expect(armGICITSCommandWriterValue(byteOffset: 33, queueBytes: 4096) == nil)
  #expect(armGICITSCommandWriterValue(byteOffset: 32, queueBytes: 0) == nil)

  let stalled = armGICITSCommandReaderValue(0x61)
  #expect(stalled?.byteOffset == 0x60)
  #expect(stalled?.stalled == true)
  let clean = armGICITSCommandReaderValue(0x1fc0)
  #expect(clean?.byteOffset == 0x1fc0)
  #expect(clean?.stalled == false)
  // Reserved upper bits or non-command low bits are never progress.
  #expect(armGICITSCommandReaderValue(0x10_0000) == nil)
  #expect(armGICITSCommandReaderValue(0x62) == nil)
  #expect(armGICITSCommandReaderValue(UInt64(1) << 40) == nil)
}

@Test func itsCommandQueueRingArithmeticWrapsAndAccountsExactly() {
  #expect(armGICITSCommandQueueAdvance(byteOffset: 0, queueBytes: 4096) == 32)
  #expect(armGICITSCommandQueueAdvance(byteOffset: 4064, queueBytes: 4096) == 0)
  #expect(armGICITSCommandQueueAdvance(byteOffset: 4096 - 64, queueBytes: 4096) == 4064)
  #expect(armGICITSCommandQueueAdvance(byteOffset: 4096, queueBytes: 4096) == nil)
  #expect(armGICITSCommandQueueAdvance(byteOffset: 16, queueBytes: 4096) == nil)

  // Empty queue: writer == reader, one entry always reserved.
  #expect(armGICITSCommandQueueFreeBytes(writer: 0, reader: 0, queueBytes: 4096) == 4064)
  // One command written, none consumed: free drops by one entry.
  #expect(armGICITSCommandQueueFreeBytes(writer: 32, reader: 0, queueBytes: 4096) == 4032)
  // Full-but-one: writer one entry behind reader.
  #expect(armGICITSCommandQueueFreeBytes(writer: 0, reader: 32, queueBytes: 4096) == 0)
  #expect(armGICITSCommandQueueFreeBytes(writer: 64, reader: 96, queueBytes: 4096) == 0)
  // Wrap-around accounting.
  #expect(armGICITSCommandQueueFreeBytes(writer: 4064, reader: 32, queueBytes: 4096) == 32)
  #expect(armGICITSCommandQueueFreeBytes(writer: 96, reader: 64, queueBytes: 4096) == 4032)
  #expect(armGICITSCommandQueueFreeBytes(writer: 16, reader: 0, queueBytes: 4096) == nil)
}

@Test func itsCommandBatchPreservesExactPublicationPrefixAndCompletionEvidence() {
  var batch = ArmGICITSCommandBatch()
  #expect(batch.count == 0)
  #expect(batch.command(at: 0) == nil)
  #expect(!batch.endsInSynchronize)

  let interrupt = ArmITSCommand(word0: 0x03, word1: 7, word2: 0x1122, word3: 0x3344)
  let firstAppend = batch.append(interrupt)
  #expect(firstAppend)
  #expect(batch.count == 1)
  #expect(batch.command(at: 0) == interrupt)
  #expect(batch.command(at: 1) == nil)
  #expect(batch.command(at: -1) == nil)
  #expect(!batch.endsInSynchronize)

  let sync = ArmITSCommand(word0: ArmITSCommandOpcode.synchronize.rawValue, word2: 0x0802_0000)
  let syncAppend = batch.append(sync)
  #expect(syncAppend)
  #expect(batch.command(at: 1) == sync)
  #expect(batch.endsInSynchronize)

  let copy = batch
  #expect(copy == batch)
  var shorter = ArmGICITSCommandBatch()
  let shorterAppend = shorter.append(interrupt)
  #expect(shorterAppend)
  #expect(shorter != batch)

  let thirdAppend = batch.append(interrupt)
  let fourthAppend = batch.append(interrupt)
  #expect(thirdAppend)
  #expect(fourthAppend)
  #expect(batch.count == ArmGICITSCommandBatch.capacity)
  let overflowAppend = batch.append(interrupt)
  #expect(!overflowAppend)
  #expect(batch.count == ArmGICITSCommandBatch.capacity)

  var virtual = ArmGICITSCommandBatch()
  let virtualAppend = virtual.append(
    ArmITSCommand(word0: ArmITSCommandOpcode.virtualSynchronize.rawValue))
  #expect(virtualAppend)
  #expect(virtual.endsInSynchronize)
}

@Test func itsPhysicalCommandSequenceBatchesOrderExactCommands() throws {
  let caps = ArmGICITSCapabilities(typer: itsTyper())!
  let target = ArmGICITSTarget.physical(0x0802_0000)
  let mapping = try #require(ArmGICITSCommandBatch.physicalMapping(
    device: 0x42, interruptTranslationTablePhysical: 0x0200_0000, entriesLog2: 12,
    collection: 3, target: target,
    event: 7, physicalInterrupt: 8192, capabilities: caps))

  #expect(mapping.count == 4)
  #expect(mapping.endsInSynchronize)
  #expect(mapping.command(at: 0)?.word0 == 0x08 | UInt64(0x42) << 32)
  #expect(mapping.command(at: 0)?.word1 == 11)
  #expect(mapping.command(at: 0)?.word2 == UInt64(1) << 63 | 0x0200_0000)
  #expect(mapping.command(at: 1)?.word0 == 0x09)
  #expect(mapping.command(at: 1)?.word2 == 0x8000_0000_0802_0003)
  #expect(mapping.command(at: 2)?.word0 == 0x0a | UInt64(0x42) << 32)
  #expect(mapping.command(at: 2)?.word1 == 7 | UInt64(8192) << 32)
  #expect(mapping.command(at: 2)?.word2 == 3)
  #expect(mapping.command(at: 3)?.word0 == 0x05)
  #expect(mapping.command(at: 3)?.word2 == 0x0000_0000_0802_0000)
  #expect(mapping.command(at: 4) == nil)

  let retarget = try #require(ArmGICITSCommandBatch.physicalRetarget(
    device: 0x42, event: 7, collection: 9,
    synchronizationTarget: target, capabilities: caps))
  #expect(retarget.count == 2)
  #expect(retarget.command(at: 0)?.word0 == 0x01 | UInt64(0x42) << 32)
  #expect(retarget.command(at: 0)?.word1 == 7)
  #expect(retarget.command(at: 0)?.word2 == 9)
  #expect(retarget.command(at: 1)?.word0 == 0x05)
  #expect(retarget.command(at: 1)?.word2 == 0x0000_0000_0802_0000)
  #expect(retarget.endsInSynchronize)
}

@Test func itsPhysicalCommandSequenceBatchesRefuseMachineMismatches() {
  let caps = ArmGICITSCapabilities(typer: itsTyper(deviceIDBits: 8))!
  let target = ArmGICITSTarget.physical(0x0802_0000)
  #expect(ArmGICITSCommandBatch.physicalMapping(
    device: 256, interruptTranslationTablePhysical: 0x0200_0000, entriesLog2: 12,
    collection: 3, target: target,
    event: 7, physicalInterrupt: 8192, capabilities: caps) == nil)

  let processorCaps = ArmGICITSCapabilities(typer: itsTyper(pta: false))!
  #expect(ArmGICITSCommandBatch.physicalMapping(
    device: 0x42, interruptTranslationTablePhysical: 0x0200_0000, entriesLog2: 12,
    collection: 3, target: target,
    event: 7, physicalInterrupt: 8192, capabilities: processorCaps) == nil)
  #expect(ArmGICITSCommandBatch.physicalRetarget(
    device: 0x42, event: 7, collection: 9,
    synchronizationTarget: target, capabilities: processorCaps) == nil)
}

@Test func itsDirectInjectionVPEMappingBatchOrdersVMAPPBeforeVSYNC() throws {
  let itsCaps = ArmGICITSCapabilities(typer: itsTyper())!
  let direct = directInjectionCapabilities()
  let batch = try #require(ArmGICITSCommandBatch.directInjectionVPEMapping(
    vpe: 0x123, target: .physical(0x0802_0000),
    pendingTable: 0x0210_0000, configurationTable: 0x0220_0000,
    tableBits: 16, doorbell: 8192,
    allocate: true, pendingTableZeroed: true,
    itsCapabilities: itsCaps, directCapabilities: direct))

  #expect(batch.count == 2)
  #expect(batch.endsInSynchronize)
  #expect(batch.command(at: 0)?.word0 == 0x0000_0000_0220_0329)
  #expect(batch.command(at: 0)?.word1 == 0x0000_0123_0000_2000)
  #expect(batch.command(at: 0)?.word2 == 0x8000_0000_0802_0000)
  #expect(batch.command(at: 0)?.word3 == 0x0000_0000_0210_000f)
  #expect(batch.command(at: 1)?.word0 == 0x25)
  #expect(batch.command(at: 1)?.word1 == UInt64(0x123) << 32)
  #expect(batch.command(at: 2) == nil)
}

@Test func itsDirectInjectionPairsFixOperationBeforeVSYNC() throws {
  let itsCaps = ArmGICITSCapabilities(typer: itsTyper())!
  let direct = directInjectionCapabilities()
  let vpe = UInt16(0x123)

  let route = try #require(ArmGICITSCommandBatch.directInjectionRoute(
    device: 0x42, event: 7, vpe: vpe, virtualInterrupt: 8193, tableBits: 16,
    itsCapabilities: itsCaps, directCapabilities: direct))
  let moveRoute = try #require(ArmGICITSCommandBatch.directInjectionMoveRoute(
    device: 0x42, event: 7, vpe: vpe,
    itsCapabilities: itsCaps, directCapabilities: direct))
  let discard = try #require(ArmGICITSCommandBatch.directInjectionDiscard(
    device: 0x42, event: 7, vpe: vpe,
    itsCapabilities: itsCaps, directCapabilities: direct))
  let moveVPE = try #require(ArmGICITSCommandBatch.directInjectionMoveVPE(
    vpe: vpe, target: .physical(0x0804_0000), sequence: 9, itsList: 3,
    doorbell: 8192,
    itsCapabilities: itsCaps, directCapabilities: direct))
  let invalidateAll = try #require(ArmGICITSCommandBatch.directInjectionInvalidateAll(
    vpe: vpe, directCapabilities: direct))
  let sgiCapabilities = try #require(ArmGICv41VirtualSGICapabilities(
    directInjection: direct, cpuFeatureIntersection: .gicv4_1))
  let sgiConfiguration = try #require(ArmGICv41VirtualSGIConfiguration(
    interrupt: 3, priority: 0x80, group1: false, enabled: true))
  let virtualSGI = try #require(ArmGICITSCommandBatch.directInjectionVirtualSGI(
    vpe: vpe, configuration: sgiConfiguration, clearPending: false,
    capabilities: sgiCapabilities))
  let invalidateDoorbell = try #require(ArmGICITSCommandBatch.directInjectionInvalidateDoorbell(
    vpe: vpe, directCapabilities: direct))

  let cases: [(batch: ArmGICITSCommandBatch, opcode: UInt64)] = [
    (route, 0x2a), (moveRoute, 0x21), (discard, 0x0f), (moveVPE, 0x22),
    (invalidateAll, 0x2d), (virtualSGI, 0x23), (invalidateDoorbell, 0x2e),
  ]
  for pair in cases {
    #expect(pair.batch.count == 2)
    #expect(pair.batch.endsInSynchronize)
    #expect((pair.batch.command(at: 0)?.word0 ?? 0) & 0xff == pair.opcode)
    #expect(pair.batch.command(at: 1)?.word0 == 0x25)
    #expect(pair.batch.command(at: 1)?.word1 == UInt64(vpe) << 32)
  }

  #expect(moveVPE.command(at: 0)?.word0 == 0x22 | UInt64(9) << 32)
  #expect(moveVPE.command(at: 0)?.word1 == UInt64(vpe) << 32 | 3)
  #expect(moveVPE.command(at: 0)?.word2 == 0x8000_0000_0804_0000)
  #expect(moveVPE.command(at: 0)?.word3 == 8192)
  #expect(virtualSGI.command(at: 0)?.word0 == 0x0000_0003_0080_0123)
}

@Test func itsDirectInjectionBatchesRefuseMachineWidthMismatches() {
  let itsCaps = ArmGICITSCapabilities(typer: itsTyper())!
  let direct = directInjectionCapabilities(vpeBits: 8)
  let vpe = UInt16(256)

  #expect(ArmGICITSCommandBatch.directInjectionVPEMapping(
    vpe: vpe, target: .physical(0x0802_0000),
    pendingTable: 0x0210_0000, configurationTable: 0x0220_0000,
    tableBits: 16, doorbell: 8192,
    allocate: true, pendingTableZeroed: true,
    itsCapabilities: itsCaps, directCapabilities: direct) == nil)
  #expect(ArmGICITSCommandBatch.directInjectionRoute(
    device: 0x42, event: 7, vpe: vpe, virtualInterrupt: 8193, tableBits: 16,
    itsCapabilities: itsCaps, directCapabilities: direct) == nil)
  #expect(ArmGICITSCommandBatch.directInjectionMoveRoute(
    device: 0x42, event: 7, vpe: vpe,
    itsCapabilities: itsCaps, directCapabilities: direct) == nil)
  #expect(ArmGICITSCommandBatch.directInjectionDiscard(
    device: 0x42, event: 7, vpe: vpe,
    itsCapabilities: itsCaps, directCapabilities: direct) == nil)
  #expect(ArmGICITSCommandBatch.directInjectionMoveVPE(
    vpe: vpe, target: .physical(0x0804_0000), sequence: 9, itsList: 3,
    doorbell: 8192,
    itsCapabilities: itsCaps, directCapabilities: direct) == nil)
  #expect(ArmGICITSCommandBatch.directInjectionInvalidateAll(
    vpe: vpe, directCapabilities: direct) == nil)
  #expect(ArmGICITSCommandBatch.directInjectionInvalidateDoorbell(
    vpe: vpe, directCapabilities: direct) == nil)

  #expect(ArmGICITSCommandBatch.directInjectionRoute(
    device: 0x42, event: 7, vpe: 255, virtualInterrupt: 16_384, tableBits: 14,
    itsCapabilities: itsCaps, directCapabilities: direct) == nil)
  let processorCaps = ArmGICITSCapabilities(typer: itsTyper(pta: false))!
  #expect(ArmGICITSCommandBatch.directInjectionVPEMapping(
    vpe: 255, target: .physical(0x0802_0000),
    pendingTable: 0x0210_0000, configurationTable: 0x0220_0000,
    tableBits: 16, doorbell: 8192,
    allocate: true, pendingTableZeroed: true,
    itsCapabilities: processorCaps, directCapabilities: direct) == nil)
}

@Test func itsCommandBatchWriterPreflightIsTransactionalAndExactAtWrap() {
  // One to four commands fit an empty 4 KiB queue and advance modulo the
  // queue end. Zero or five is not a bounded architecture batch.
  #expect(armGICITSCommandQueueBatchWriter(
    writer: 0, reader: 0, queueBytes: 4096, commandCount: 1) == 32)
  #expect(armGICITSCommandQueueBatchWriter(
    writer: 0, reader: 0, queueBytes: 4096, commandCount: 4) == 128)
  #expect(armGICITSCommandQueueBatchWriter(
    writer: 0, reader: 0, queueBytes: 4096, commandCount: 0) == nil)
  #expect(armGICITSCommandQueueBatchWriter(
    writer: 0, reader: 0, queueBytes: 4096, commandCount: 5) == nil)

  // writer 4064 with reader 64 has exactly two free entries: the first wraps
  // to zero and the final writer is 32. A third would overtake the reader.
  #expect(armGICITSCommandQueueFreeBytes(
    writer: 4064, reader: 64, queueBytes: 4096) == 64)
  #expect(armGICITSCommandQueueBatchWriter(
    writer: 4064, reader: 64, queueBytes: 4096, commandCount: 2) == 32)
  #expect(armGICITSCommandQueueBatchWriter(
    writer: 4064, reader: 64, queueBytes: 4096, commandCount: 3) == nil)

  // The reserved empty-entry invariant means a full-but-one queue cannot
  // accept even one more command, and malformed offsets fail closed.
  #expect(armGICITSCommandQueueBatchWriter(
    writer: 0, reader: 32, queueBytes: 4096, commandCount: 1) == nil)
  #expect(armGICITSCommandQueueBatchWriter(
    writer: 16, reader: 0, queueBytes: 4096, commandCount: 1) == nil)
  #expect(armGICITSCommandQueueBatchWriter(
    writer: 0, reader: 4096, queueBytes: 4096, commandCount: 1) == nil)
}

@Test func itsTableBaseReadbackRoundtripsTheExactEncoding() {
  let encoded4K = armGICITSTableBase(
    type: .device, physical: 0x0800_0000, entrySize: 8, pages: 2, pageSize: .page4K)
  #expect(encoded4K != nil)
  let readback4K = encoded4K.flatMap { ArmGICITSTableBaseReadback(rawValue: $0) }
  #expect(readback4K != nil)
  #expect(readback4K?.valid == true)
  #expect(readback4K?.indirect == false)
  #expect(readback4K?.type == ArmGICITSTableType.device.rawValue)
  #expect(readback4K?.entrySize == 8)
  #expect(readback4K?.pageSize == .page4K)
  #expect(readback4K?.pages == 2)
  #expect(readback4K?.physical == 0x0800_0000)
  #expect(readback4K?.tableBytes == 8192)
  #expect(readback4K?.entryCount == 1024)

  // 64 KiB pages carry physical bits [51:48] in register bits [15:12].
  let encoded64K = armGICITSTableBase(
    type: .collection, physical: 0x0001_0000_0000_0000, entrySize: 8, pages: 1,
    pageSize: .page64K)
  #expect(encoded64K != nil)
  let readback64K = encoded64K.flatMap { ArmGICITSTableBaseReadback(rawValue: $0) }
  #expect(readback64K?.physical == 0x0001_0000_0000_0000)
  #expect(readback64K?.pageSize == .page64K)
  #expect(readback64K?.tableBytes == 65536)

  // An entry size larger than the whole table has no entries.
  let tiny = armGICITSTableBase(
    type: .collection, physical: 0x0800_0000, entrySize: 8, pages: 1, pageSize: .page4K)
  #expect(tiny.flatMap { ArmGICITSTableBaseReadback(rawValue: $0) }?.entryCount == 512)
  var hostile = tiny!
  hostile = (hostile & ~(UInt64(0x1f) << 48)) | UInt64(31) << 48
  let hostileReadback = ArmGICITSTableBaseReadback(rawValue: hostile)
  #expect(hostileReadback?.entrySize == 32)
  #expect(hostileReadback?.entryCount == 128)
}

@Test func itsDeviceTableCoverageIsExact() {
  #expect(armGICITSDeviceTableEntries(deviceIDBits: 8) == 256)
  #expect(armGICITSDeviceTableEntries(deviceIDBits: 20) == 1 << 20)
  #expect(armGICITSDeviceTableEntries(deviceIDBits: 32) == UInt64(1) << 32)
}
