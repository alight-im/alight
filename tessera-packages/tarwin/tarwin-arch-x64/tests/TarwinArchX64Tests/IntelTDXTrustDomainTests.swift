import Testing

@testable import TarwinArchX64

private func tdxGeometry() -> X64IntelMemoryEncryptionGeometry {
  guard let geometry = X64IntelMemoryEncryptionGeometry(hostAddressBits: 48, keyIDBits: 4)
  else {
    Issue.record("valid test encryption geometry refused")
    return X64IntelMemoryEncryptionGeometry(hostAddressBits: 48, keyIDBits: 4)!
  }
  return geometry
}

private func tdxPartition() -> X64IntelKeyIDPartition? {
  // A 4-bit KeyID width admits fifteen nonzero keys; one MKTME key leaves
  // keys 2...15 to TDX, the first of which is the module global key.
  X64IntelKeyIDPartition(
    partitioningMSR: 1 | UInt64(14) << 32, keyIDBits: 4)
}

@Suite("Intel TDX trust-domain operands and lifecycle ordering")
struct IntelTDXTrustDomainTests {
  @Test("Trust-domain leaf numbers are exact architectural constants")
  func leafNumbers() {
    let leaves: [UInt16] = [
      X64TDXTrustDomainSEAMCallLeaf.vpEnter,
      X64TDXTrustDomainSEAMCallLeaf.managerAddCX,
      X64TDXTrustDomainSEAMCallLeaf.memoryPageAdd,
      X64TDXTrustDomainSEAMCallLeaf.memorySEPTAdd,
      X64TDXTrustDomainSEAMCallLeaf.vpAddCX,
      X64TDXTrustDomainSEAMCallLeaf.memoryPageRelocate,
      X64TDXTrustDomainSEAMCallLeaf.memoryPageAugment,
      X64TDXTrustDomainSEAMCallLeaf.memoryRangeBlock,
      X64TDXTrustDomainSEAMCallLeaf.managerKeyConfigure,
      X64TDXTrustDomainSEAMCallLeaf.managerCreate,
      X64TDXTrustDomainSEAMCallLeaf.vpCreate,
      X64TDXTrustDomainSEAMCallLeaf.managerRead,
      X64TDXTrustDomainSEAMCallLeaf.memoryRead,
      X64TDXTrustDomainSEAMCallLeaf.managerWrite,
      X64TDXTrustDomainSEAMCallLeaf.memoryWrite,
      X64TDXTrustDomainSEAMCallLeaf.memoryPageDemote,
      X64TDXTrustDomainSEAMCallLeaf.measurementExtend,
      X64TDXTrustDomainSEAMCallLeaf.measurementFinalize,
      X64TDXTrustDomainSEAMCallLeaf.vpFlush,
      X64TDXTrustDomainSEAMCallLeaf.managerVPFlushDone,
      X64TDXTrustDomainSEAMCallLeaf.managerKeyFreeID,
      X64TDXTrustDomainSEAMCallLeaf.managerInit,
      X64TDXTrustDomainSEAMCallLeaf.vpInit,
      X64TDXTrustDomainSEAMCallLeaf.memoryPagePromote,
      X64TDXTrustDomainSEAMCallLeaf.physicalMemoryPageReadMetadata,
      X64TDXTrustDomainSEAMCallLeaf.memorySEPTRead,
      X64TDXTrustDomainSEAMCallLeaf.vpRead,
      X64TDXTrustDomainSEAMCallLeaf.physicalMemoryPageReclaim,
      X64TDXTrustDomainSEAMCallLeaf.memoryPageRemove,
      X64TDXTrustDomainSEAMCallLeaf.memorySEPTRemove,
      X64TDXTrustDomainSEAMCallLeaf.memoryTrack,
      X64TDXTrustDomainSEAMCallLeaf.memoryRangeUnblock,
      X64TDXTrustDomainSEAMCallLeaf.vpWrite,
    ]
    #expect(Set(leaves).count == leaves.count)
    #expect(X64TDXTrustDomainSEAMCallLeaf.managerCreate == 9)
    #expect(X64TDXTrustDomainSEAMCallLeaf.measurementFinalize == 17)
    #expect(X64TDXTrustDomainSEAMCallLeaf.vpFlush == 18)
    #expect(X64TDXTrustDomainSEAMCallLeaf.managerVPFlushDone == 19)
    #expect(X64TDXTrustDomainSEAMCallLeaf.managerKeyFreeID == 20)
    #expect(X64TDXTrustDomainSEAMCallLeaf.managerInit == 21)
    #expect(X64TDXTrustDomainSEAMCallLeaf.vpInit == 22)
    #expect(X64TDXTrustDomainSEAMCallLeaf.memoryPagePromote == 23)
    #expect(X64TDXTrustDomainSEAMCallLeaf.physicalMemoryPageReadMetadata == 24)
    #expect(X64TDXTrustDomainSEAMCallLeaf.memorySEPTRead == 25)
    #expect(X64TDXTrustDomainSEAMCallLeaf.vpRead == 26)
    #expect(X64TDXTrustDomainSEAMCallLeaf.physicalMemoryPageReclaim == 28)
    #expect(X64TDXTrustDomainSEAMCallLeaf.memoryPageRemove == 29)
    #expect(X64TDXTrustDomainSEAMCallLeaf.memorySEPTRemove == 30)
    #expect(X64TDXTrustDomainSEAMCallLeaf.memoryTrack == 38)
    #expect(X64TDXTrustDomainSEAMCallLeaf.memoryRangeUnblock == 39)
    #expect(X64TDXTrustDomainSEAMCallLeaf.vpWrite == 43)
  }

  @Test("PAMT page types carry exact architectural numbers")
  func pamtPageTypes() {
    #expect(X64TDXPAMTPageType.notDirectlyAssigned.rawValue == 0)
    #expect(X64TDXPAMTPageType.reserved.rawValue == 1)
    #expect(X64TDXPAMTPageType.trustDomainRoot.rawValue == 2)
    #expect(X64TDXPAMTPageType.trustDomainControl.rawValue == 3)
    #expect(X64TDXPAMTPageType.virtualProcessorRoot.rawValue == 4)
    #expect(X64TDXPAMTPageType.virtualProcessorControl.rawValue == 5)
    #expect(X64TDXPAMTPageType.regularPrivate.rawValue == 6)
    #expect(X64TDXPAMTPageType.secureEPT.rawValue == 7)
  }

  @Test("Control-structure page arithmetic is the exact page ceiling")
  func controlStructurePages() {
    #expect(x64TDXControlStructurePages(baseBytes: 4096) == 1)
    #expect(x64TDXControlStructurePages(baseBytes: 12288) == 3)
    #expect(x64TDXControlStructurePages(baseBytes: 4097) == 2)
    #expect(x64TDXControlStructurePages(baseBytes: 2048) == 1)
    #expect(x64TDXControlStructurePages(baseBytes: 65535) == 16)
    #expect(x64TDXControlStructurePages(baseBytes: 61441) == 16)
  }

  @Test("Physical operands distinguish data pages from KeyID-preserving host pages")
  func physicalOperandValidation() {
    let geometry = tdxGeometry()
    #expect(x64TDXDataPhysicalPageOperand(0x1000_0000, geometry: geometry))
    #expect(!x64TDXDataPhysicalPageOperand(0, geometry: geometry))
    #expect(!x64TDXDataPhysicalPageOperand(0x1000_0800, geometry: geometry))
    // Bit 44 is the first KeyID bit in a 48-bit host with a 4-bit width.
    #expect(!x64TDXDataPhysicalPageOperand(UInt64(1) << 44, geometry: geometry))
    #expect(x64TDXDataPhysicalPageOperand((UInt64(1) << 44) - 4096, geometry: geometry))

    let keyed = geometry.encode(dataPhysical: 0x1000_0000, keyID: 1)
    #expect(keyed != nil)
    if let keyed {
      #expect(!x64TDXDataPhysicalPageOperand(keyed, geometry: geometry))
      #expect(x64TDXHostPhysicalPageOperand(keyed, geometry: geometry))
    }
    #expect(!x64TDXHostPhysicalPageOperand(0, geometry: geometry))
    #expect(!x64TDXHostPhysicalPageOperand(0x1000_0800, geometry: geometry))
    #expect(!x64TDXHostPhysicalPageOperand(UInt64(1) << 48, geometry: geometry))
  }

  @Test("Manager creation operands validate the TDR page and guest HKID")
  func managerCreateOperands() {
    let geometry = tdxGeometry()
    guard let partition = tdxPartition() else {
      Issue.record("valid test partition refused")
      return
    }
    let create = X64TDXManagerCreateOperands(
      tdrPhysical: 0x20_0000, keyID: 3, partition: partition, geometry: geometry)
    #expect(create?.rcx == 0x20_0000)
    #expect(create?.rdx == 3)
    // Key 2 is the module-global key and key 1 belongs to MKTME.
    #expect(X64TDXManagerCreateOperands(
      tdrPhysical: 0x20_0000, keyID: 2, partition: partition, geometry: geometry) == nil)
    #expect(X64TDXManagerCreateOperands(
      tdrPhysical: 0x20_0000, keyID: 1, partition: partition, geometry: geometry) == nil)
    #expect(X64TDXManagerCreateOperands(
      tdrPhysical: UInt64(1) << 44, keyID: 3, partition: partition, geometry: geometry) == nil)
  }

  @Test("Control-addition operands require distinct validated pages")
  func controlAdditionOperands() {
    let geometry = tdxGeometry()
    let manager = X64TDXManagerAddControlOperands(
      controlPagePhysical: 0x40_0000, tdrPhysical: 0x20_0000, geometry: geometry)
    #expect(manager?.rcx == 0x40_0000)
    #expect(manager?.rdx == 0x20_0000)
    #expect(X64TDXManagerAddControlOperands(
      controlPagePhysical: 0x20_0000, tdrPhysical: 0x20_0000, geometry: geometry) == nil)

    let create = X64TDXVPCreateOperands(
      tdvprPhysical: 0x50_0000, tdrPhysical: 0x20_0000, geometry: geometry)
    #expect(create?.rcx == 0x50_0000)
    #expect(create?.rdx == 0x20_0000)
    #expect(X64TDXVPCreateOperands(
      tdvprPhysical: 0x20_0000, tdrPhysical: 0x20_0000, geometry: geometry) == nil)

    let vpAdd = X64TDXVPAddControlOperands(
      controlPagePhysical: 0x60_0000, tdvprPhysical: 0x50_0000, geometry: geometry)
    #expect(vpAdd?.rcx == 0x60_0000)
    #expect(vpAdd?.rdx == 0x50_0000)
    #expect(X64TDXVPFlushOperands(tdvprPhysical: 0x50_0000, geometry: geometry)?.rcx
      == 0x50_0000)
  }

  @Test("Manager initialization operands encode TD_PARAMS and exact event filters")
  func managerInitOperands() {
    let geometry = tdxGeometry()
    let keyedParams = geometry.encode(dataPhysical: 0x80_0000, keyID: 1)!
    let plain = X64TDXManagerInitOperands(
      tdrPhysical: 0x20_0000, tdParamsPhysical: keyedParams,
      eventFiltering: nil, geometry: geometry)
    #expect(plain?.rcx == 0x20_0000)
    #expect(plain?.rdx == keyedParams)
    #expect(plain?.r8 == 0)
    // TD_PARAMS is 1024-byte aligned shared memory; page alignment is not
    // required, but KeyID bits are preserved rather than rejected.
    #expect(X64TDXManagerInitOperands(
      tdrPhysical: 0x20_0000, tdParamsPhysical: 0x80_0400,
      eventFiltering: nil, geometry: geometry) != nil)
    #expect(X64TDXManagerInitOperands(
      tdrPhysical: 0x20_0000, tdParamsPhysical: 0x80_0200,
      eventFiltering: nil, geometry: geometry) == nil)

    let keyedArray = geometry.encode(dataPhysical: 0x90_0000, keyID: 1)!
    guard let filter = X64TDXEventFilterOperands(
      entryCount: 7, arrayPhysical: keyedArray, maximumEntries: 8, geometry: geometry)
    else {
      Issue.record("valid event filter refused")
      return
    }
    #expect(filter.encodedR8 == keyedArray | 7)
    let filtered = X64TDXManagerInitOperands(
      tdrPhysical: 0x20_0000, tdParamsPhysical: keyedParams,
      eventFiltering: filter, geometry: geometry)
    #expect(filtered?.rcx == 0x20_0001)
    #expect(filtered?.r8 == keyedArray | 7)
    #expect(X64TDXEventFilterOperands(
      entryCount: 0, arrayPhysical: keyedArray, maximumEntries: 8, geometry: geometry) == nil)
    #expect(X64TDXEventFilterOperands(
      entryCount: 9, arrayPhysical: keyedArray, maximumEntries: 8, geometry: geometry) == nil)
    #expect(X64TDXEventFilterOperands(
      entryCount: 1, arrayPhysical: keyedArray | 0x800, maximumEntries: 8,
      geometry: geometry) == nil)
  }

  @Test("Memory page addition uses the architectural GPA,TDR,target,source layout")
  func memoryPageAddOperands() {
    let geometry = tdxGeometry()
    let keyedSource = geometry.encode(dataPhysical: 0x100_0000, keyID: 1)!
    let add = X64TDXMemoryPageAddOperands(
      sourcePhysical: keyedSource, guestPhysical: 0x4000,
      tdrPhysical: 0x20_0000, destinationPhysical: 0x200_0000, geometry: geometry)
    #expect(add?.rcx == 0x4000)
    #expect(add?.rdx == 0x20_0000)
    #expect(add?.r8 == 0x200_0000)
    #expect(add?.r9 == keyedSource)
    // In-place conversion is architectural: source and target may coincide.
    #expect(X64TDXMemoryPageAddOperands(
      sourcePhysical: 0x200_0000, guestPhysical: 0x4000,
      tdrPhysical: 0x20_0000, destinationPhysical: 0x200_0000, geometry: geometry) != nil)
    // The guest mapping must be 4 KiB granular and inside the 52-bit GPA field.
    #expect(X64TDXMemoryPageAddOperands(
      sourcePhysical: keyedSource, guestPhysical: 0x4800,
      tdrPhysical: 0x20_0000, destinationPhysical: 0x200_0000, geometry: geometry) == nil)
    #expect(X64TDXMemoryPageAddOperands(
      sourcePhysical: keyedSource, guestPhysical: UInt64(1) << 52,
      tdrPhysical: 0x20_0000, destinationPhysical: 0x200_0000, geometry: geometry) == nil)
    // The target and TDR require zero HKID bits even though the source may
    // preserve them.
    #expect(X64TDXMemoryPageAddOperands(
      sourcePhysical: keyedSource, guestPhysical: 0x4000,
      tdrPhysical: 0x20_0000, destinationPhysical: keyedSource, geometry: geometry) == nil)
    #expect(X64TDXMemoryPageAddOperands(
      sourcePhysical: keyedSource, guestPhysical: 0x4000,
      tdrPhysical: keyedSource, destinationPhysical: 0x200_0000, geometry: geometry) == nil)
  }

  @Test("Secure-EPT addition encodes level in RCX and TDR flags in RDX")
  func memorySEPTAddOperands() {
    let geometry = tdxGeometry()
    let sept = X64TDXMemorySEPTAddOperands(
      guestPhysical: 0x20_0000, level: 1, secureEPTLevels: 4,
      tdrPhysical: 0x30_0000, septPagePhysical: 0x300_0000,
      allowExisting: true, geometry: geometry)
    #expect(sept?.rcx == 0x20_0001)
    #expect(sept?.rdx == 0x30_0001)
    #expect(sept?.r8 == 0x300_0000)
    // A level-one entry covers 2 MiB, so a merely page-aligned GPA is not
    // aligned for the encoded range.
    #expect(X64TDXMemorySEPTAddOperands(
      guestPhysical: 0x1000, level: 1, secureEPTLevels: 4,
      tdrPhysical: 0x30_0000, septPagePhysical: 0x300_0000, geometry: geometry) == nil)
    // Leaf level zero cannot reference a further table.
    #expect(X64TDXMemorySEPTAddOperands(
      guestPhysical: 0x20_0000, level: 0, secureEPTLevels: 4,
      tdrPhysical: 0x30_0000, septPagePhysical: 0x300_0000, geometry: geometry) == nil)
    // Four-level translation ends at level three; five-level translation
    // admits level four with 256 TiB alignment.
    #expect(X64TDXMemorySEPTAddOperands(
      guestPhysical: UInt64(1) << 48, level: 4, secureEPTLevels: 4,
      tdrPhysical: 0x30_0000, septPagePhysical: 0x300_0000, geometry: geometry) == nil)
    #expect(X64TDXMemorySEPTAddOperands(
      guestPhysical: UInt64(1) << 48, level: 4, secureEPTLevels: 5,
      tdrPhysical: 0x30_0000, septPagePhysical: 0x300_0000, geometry: geometry)?.rcx
      == (UInt64(1) << 48) | 4)
  }

  @Test("Runtime memory operands encode mapping level, alignment and TDR exactly")
  func runtimeMemoryOperands() {
    let geometry = tdxGeometry()
    let augment = X64TDXMemoryPageAugmentOperands(
      guestPhysical: 0x20_0000, level: 1,
      tdrPhysical: 0x30_0000, targetPhysical: 0x200_0000, geometry: geometry)
    #expect(augment?.rcx == 0x20_0001)
    #expect(augment?.rdx == 0x30_0000)
    #expect(augment?.r8 == 0x200_0000)
    // A 2 MiB target must itself be 2 MiB aligned.
    #expect(X64TDXMemoryPageAugmentOperands(
      guestPhysical: 0x20_0000, level: 1,
      tdrPhysical: 0x30_0000, targetPhysical: 0x200_1000, geometry: geometry) == nil)
    #expect(X64TDXMemoryPageAugmentOperands(
      guestPhysical: 0x4000, level: 0,
      tdrPhysical: 0x30_0000, targetPhysical: 0x200_0000, geometry: geometry) != nil)

    let range = X64TDXMemoryRangeOperands(
      guestPhysical: 0x20_0000, level: 1, secureEPTLevels: 4,
      tdrPhysical: 0x30_0000, geometry: geometry)
    #expect(range?.rcx == 0x20_0001)
    #expect(range?.rdx == 0x30_0000)
    #expect(X64TDXMemoryRangeOperands(
      guestPhysical: 0x1000, level: 0, secureEPTLevels: 4,
      tdrPhysical: 0x30_0000, geometry: geometry)?.rcx == 0x1000)

    let remove = X64TDXMemoryPageRemoveOperands(
      guestPhysical: 0x4000_0000, level: 2,
      tdrPhysical: 0x30_0000, geometry: geometry)
    #expect(remove?.rcx == 0x4000_0002)
    #expect(remove?.rdx == 0x30_0000)
    // Removal has leaf-page levels zero through two only; the removed HPA is
    // an output and never an input.
    #expect(X64TDXMemoryPageRemoveOperands(
      guestPhysical: UInt64(1) << 39, level: 3,
      tdrPhysical: 0x30_0000, geometry: geometry) == nil)
  }

  @Test("Measurement extension names a 256-byte guest chunk and the TDR")
  func measurementOperands() {
    let geometry = tdxGeometry()
    let extend = X64TDXMeasurementExtendOperands(
      chunkGuestPhysical: 0x8100, tdrPhysical: 0x20_0000, geometry: geometry)
    #expect(extend?.rcx == 0x8100)
    #expect(extend?.rdx == 0x20_0000)
    // Chunks are 256-byte granular, not page granular.
    #expect(X64TDXMeasurementExtendOperands(
      chunkGuestPhysical: 0x8080, tdrPhysical: 0x20_0000, geometry: geometry) == nil)
    #expect(X64TDXMeasurementExtendOperands(
      chunkGuestPhysical: UInt64(1) << 52, tdrPhysical: 0x20_0000,
      geometry: geometry) == nil)
    #expect(X64TDXMeasurementExtendOperands(
      chunkGuestPhysical: 0x8100, tdrPhysical: UInt64(1) << 44,
      geometry: geometry) == nil)
  }

  @Test("Register images carry validated operands and architectural zero")
  func registerImages() {
    let geometry = tdxGeometry()
    var storage = [UInt64](repeating: 0xffff_ffff_ffff_ffff, count: 8)
    storage.withUnsafeMutableBufferPointer { registers in
      guard let key = X64TDXTDRAddressOperands(tdrPhysical: 0x20_0000, geometry: geometry)
      else {
        Issue.record("valid key operands refused")
        return
      }
      #expect(x64TDXWriteTDRAddressRegisterImage(key, into: registers))
      #expect(registers[0] == 0x20_0000)
      #expect(registers[1] == 0)
      #expect(registers[5] == 0)

      let keyedSource = geometry.encode(dataPhysical: 0x100_0000, keyID: 1)!
      guard let add = X64TDXMemoryPageAddOperands(
        sourcePhysical: keyedSource, guestPhysical: 0x8000,
        tdrPhysical: 0x20_0000, destinationPhysical: 0x200_0000, geometry: geometry)
      else {
        Issue.record("valid page-add operands refused")
        return
      }
      #expect(x64TDXWriteMemoryPageAddRegisterImage(add, into: registers))
      #expect(registers[0] == 0x8000)
      #expect(registers[1] == 0x20_0000)
      #expect(registers[2] == 0x200_0000)
      #expect(registers[3] == keyedSource)
      #expect(registers[4] == 0)
      #expect(registers[5] == 0)

      // Stale cells from an earlier image never leak into the next.
      #expect(x64TDXWriteTDRAddressRegisterImage(key, into: registers))
      #expect(registers[1] == 0)
      #expect(registers[2] == 0)
      #expect(registers[3] == 0)

      guard let extend = X64TDXMeasurementExtendOperands(
        chunkGuestPhysical: 0x8100, tdrPhysical: 0x20_0000, geometry: geometry)
      else {
        Issue.record("valid measurement operands refused")
        return
      }
      #expect(x64TDXWriteMeasurementExtendRegisterImage(extend, into: registers))
      #expect(registers[0] == 0x8100)
      #expect(registers[1] == 0x20_0000)
      #expect(registers[2] == 0)
      #expect(registers[5] == 0)

      guard let initOperands = X64TDXVPInitOperands(
        tdvprPhysical: 0x50_0000, initialRCX: 0xfeed_0000,
        x2APICID: 0x1234, geometry: geometry)
      else {
        Issue.record("valid VP initialization operands refused")
        return
      }
      #expect(initOperands.abiVersion == 1)
      #expect(x64TDXWriteVPInitRegisterImage(initOperands, into: registers))
      #expect(registers[0] == 0x50_0000)
      #expect(registers[1] == 0xfeed_0000)
      #expect(registers[2] == 0x1234)
      #expect(registers[3] == 0)
    }
  }

  @Test("Trust-domain lifecycle enforces construction before measurement close")
  func trustDomainConstructionLifecycle() {
    // Two TDCS pages must be added through TDH.MNG.ADDCX; the TDR itself is
    // created by TDH.MNG.CREATE and is not counted as an addition.
    guard var lifecycle = X64TDXTrustDomainLifecycle(controlStructurePages: 2)
    else {
      Issue.record("valid lifecycle construction refused")
      return
    }
    #expect(lifecycle.phase == .created)
    #expect(!lifecycle.initializationPermitted)
    #expect(lifecycle.controlStructureAdditionPermitted)
    let transition1 = lifecycle.recordInitializationSuccess()
    #expect(!transition1)
    let transition2 = lifecycle.recordFinalizationSuccess()
    #expect(!transition2)

    let transition3 = lifecycle.recordControlStructureAddition()
    #expect(transition3)
    #expect(lifecycle.phase == .controlStructureBuilding)
    #expect(!lifecycle.initializationPermitted)
    let transition4 = lifecycle.recordControlStructureAddition()
    #expect(transition4)
    #expect(!lifecycle.controlStructureAdditionPermitted)
    let transition5 = lifecycle.recordControlStructureAddition()
    #expect(!transition5)
    #expect(lifecycle.initializationPermitted)

    let transition6 = lifecycle.recordInitializationSuccess()
    #expect(transition6)
    #expect(lifecycle.phase == .initialized)
    #expect(lifecycle.measuredMemoryAdditionPermitted)
    let transition7 = lifecycle.recordInitializationSuccess()
    #expect(!transition7)

    let transition8 = lifecycle.recordFinalizationSuccess()
    #expect(transition8)
    #expect(lifecycle.phase == .finalized)
    #expect(lifecycle.virtualProcessorEntryPermitted)
    #expect(!lifecycle.measuredMemoryAdditionPermitted)
    let transition9 = lifecycle.recordFinalizationSuccess()
    #expect(!transition9)
  }

  @Test("Trust-domain teardown enforces flush, writeback, key-free and reclaim order")
  func trustDomainTeardownLifecycle() {
    guard var lifecycle = X64TDXTrustDomainLifecycle(controlStructurePages: 1)
    else {
      Issue.record("valid lifecycle construction refused")
      return
    }
    let transition10 = lifecycle.recordControlStructureAddition()
    #expect(transition10)
    let transition11 = lifecycle.recordInitializationSuccess()
    #expect(transition11)
    let transition12 = lifecycle.recordFinalizationSuccess()
    #expect(transition12)
    let transition13 = lifecycle.beginTeardown()
    #expect(transition13)
    #expect(!lifecycle.virtualProcessorEntryPermitted)
    let transition14 = lifecycle.recordControlStructureAddition()
    #expect(!transition14)
    let transition15 = lifecycle.beginTeardown()
    #expect(!transition15)

    // Writeback and key release are premature before domain-wide VP flush
    // evidence, and page reclaim is premature before the key is released.
    let transition16 = lifecycle.recordCacheWritebackCompletion()
    #expect(!transition16)
    #expect(!lifecycle.keyFreePermitted)
    let transition17 = lifecycle.recordKeyFreeSuccess()
    #expect(!transition17)
    let transition18 = lifecycle.recordPageReclaim()
    #expect(!transition18)
    let transition19 = lifecycle.recordVirtualProcessorFlushDone(virtualProcessorCount: 2)
    #expect(!transition19)

    let transition20 = lifecycle.recordVirtualProcessorFlush()
    #expect(transition20)
    let transition21 = lifecycle.recordVirtualProcessorFlushDone(virtualProcessorCount: 2)
    #expect(!transition21)
    let transition22 = lifecycle.recordVirtualProcessorFlush()
    #expect(transition22)
    let transition23 = lifecycle.recordVirtualProcessorFlushDone(virtualProcessorCount: 2)
    #expect(transition23)
    let transition24 = lifecycle.recordVirtualProcessorFlush()
    #expect(!transition24)
    let transition25 = lifecycle.recordVirtualProcessorFlushDone(virtualProcessorCount: 2)
    #expect(!transition25)

    // The architectural order is writeback completion before KEY.FREEID.
    #expect(!lifecycle.keyFreePermitted)
    let transition26 = lifecycle.recordKeyFreeSuccess()
    #expect(!transition26)
    let transition27 = lifecycle.recordCacheWritebackCompletion()
    #expect(transition27)
    let transition28 = lifecycle.recordCacheWritebackCompletion()
    #expect(!transition28)
    let transition29 = lifecycle.recordCacheWritebackNotRequired()
    #expect(!transition29)
    #expect(lifecycle.keyFreePermitted)
    let transition30 = lifecycle.recordKeyFreeSuccess()
    #expect(transition30)
    #expect(lifecycle.phase == .keyReleased)

    // KEY.FREEID precedes page reclamation; the TDR is terminal after the
    // exact count of allocated non-root pages.
    let transition31 = lifecycle.recordPageReclaim()
    #expect(transition31)
    #expect(lifecycle.phase == .reclaiming)
    let transition32 = lifecycle.recordPageReclaim()
    #expect(transition32)
    let transition33 = lifecycle.recordRootReclaim(reclaimableNonRootPageCount: 1)
    #expect(!transition33)
    let transition34 = lifecycle.recordRootReclaim(reclaimableNonRootPageCount: 2)
    #expect(transition34)
    #expect(lifecycle.phase == .reclaimed)
    let transition35 = lifecycle.beginTeardown()
    #expect(!transition35)
    let transition36 = lifecycle.recordPageReclaim()
    #expect(!transition36)
    let transition37 = lifecycle.recordKeyFreeSuccess()
    #expect(!transition37)
  }

  @Test("Architecturally skipped writeback still requires the flush proof")
  func teardownWritebackSkipLifecycle() {
    guard var lifecycle = X64TDXTrustDomainLifecycle(controlStructurePages: 1)
    else {
      Issue.record("valid lifecycle construction refused")
      return
    }
    let transition38 = lifecycle.beginTeardown()
    #expect(transition38)
    let transition39 = lifecycle.recordCacheWritebackNotRequired()
    #expect(!transition39)
    // A domain with zero VCPUs can prove the zero-count flush edge exactly.
    let transition40 = lifecycle.recordVirtualProcessorFlushDone(virtualProcessorCount: 0)
    #expect(transition40)
    let transition41 = lifecycle.recordCacheWritebackNotRequired()
    #expect(transition41)
    #expect(lifecycle.teardownWritebackEvidence == .architecturallySkipped)
    #expect(lifecycle.keyFreePermitted)
    let transition42 = lifecycle.recordKeyFreeSuccess()
    #expect(transition42)
    let transition43 = lifecycle.recordRootReclaim(reclaimableNonRootPageCount: 0)
    #expect(transition43)
    #expect(lifecycle.phase == .reclaimed)
  }

  @Test("Malformed domain widths are refused rather than rounded")
  func lifecycleConstructionRefusals() {
    #expect(X64TDXTrustDomainLifecycle(controlStructurePages: 0) == nil)
    #expect(X64TDXVCPULifecycle(controlStructurePages: 0) == nil)
    guard var single = X64TDXTrustDomainLifecycle(controlStructurePages: 1)
    else {
      Issue.record("valid single-page lifecycle refused")
      return
    }
    // One required TDCS page means exactly one ADDCX before initialization.
    #expect(!single.initializationPermitted)
    let transition44 = single.recordControlStructureAddition()
    #expect(transition44)
    #expect(single.initializationPermitted)
    let transition45 = single.recordInitializationSuccess()
    #expect(transition45)
  }

  @Test("Package key configuration saturates exactly and never silently")
  func packageKeyConfiguration() {
    #expect(X64TDXKeyPackageConfiguration(physicalPackageCount: 0) == nil)
    guard var keys = X64TDXKeyPackageConfiguration(physicalPackageCount: 2)
    else {
      Issue.record("valid package configuration refused")
      return
    }
    #expect(!keys.fullyConfigured)
    #expect(keys.configurationPermitted)
    let transition46 = keys.recordPackageConfigurationSuccess()
    #expect(transition46)
    #expect(!keys.fullyConfigured)
    let transition47 = keys.recordPackageConfigurationSuccess()
    #expect(transition47)
    #expect(keys.fullyConfigured)
    #expect(!keys.configurationPermitted)
    let transition48 = keys.recordPackageConfigurationSuccess()
    #expect(!transition48)
    #expect(keys.configuredPackages == 2)
  }

  @Test("Virtual-processor lifecycle enforces construction before entry and flush")
  func virtualProcessorLifecycle() {
    guard var vcpu = X64TDXVCPULifecycle(controlStructurePages: 2)
    else {
      Issue.record("valid VCPU lifecycle construction refused")
      return
    }
    #expect(vcpu.phase == .created)
    #expect(!vcpu.initializationPermitted)
    #expect(!vcpu.entryPrerequisiteMet)
    let transition49 = vcpu.recordInitializationSuccess()
    #expect(!transition49)
    // A created but uninitialized VP has no successful flush transition.
    let transition50 = vcpu.recordFlush()
    #expect(!transition50)

    let transition51 = vcpu.recordControlStructureAddition()
    #expect(transition51)
    #expect(!vcpu.controlStructureAdditionPermitted)
    #expect(vcpu.initializationPermitted)
    let transition52 = vcpu.recordInitializationSuccess()
    #expect(transition52)
    #expect(vcpu.phase == .initialized)
    #expect(vcpu.entryPrerequisiteMet)
    let transition53 = vcpu.recordControlStructureAddition()
    #expect(!transition53)
    let transition54 = vcpu.recordInitializationSuccess()
    #expect(!transition54)

    let transition55 = vcpu.recordFlush()
    #expect(transition55)
    #expect(vcpu.phase == .flushed)
    #expect(!vcpu.entryPrerequisiteMet)
    let transition56 = vcpu.recordFlush()
    #expect(!transition56)
  }
}
