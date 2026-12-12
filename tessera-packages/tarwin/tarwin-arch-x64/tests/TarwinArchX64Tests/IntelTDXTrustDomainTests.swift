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

@Suite("Intel TDX trust-domain operands and lifecycle ordering")
struct IntelTDXTrustDomainTests {
  @Test("Trust-domain leaf numbers are distinct architectural constants")
  func leafNumbersDistinct() {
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
      X64TDXTrustDomainSEAMCallLeaf.managerVPInitDone,
      X64TDXTrustDomainSEAMCallLeaf.vpInit,
      X64TDXTrustDomainSEAMCallLeaf.managerInit,
      X64TDXTrustDomainSEAMCallLeaf.physicalMemoryPageReadMetadata,
      X64TDXTrustDomainSEAMCallLeaf.memorySEPTRead,
      X64TDXTrustDomainSEAMCallLeaf.memorySEPTRemove,
      X64TDXTrustDomainSEAMCallLeaf.vpRead,
      X64TDXTrustDomainSEAMCallLeaf.vpWrite,
      X64TDXTrustDomainSEAMCallLeaf.managerKeyFreeID,
      X64TDXTrustDomainSEAMCallLeaf.physicalMemoryPageReclaim,
      X64TDXTrustDomainSEAMCallLeaf.memoryPagePromote,
      X64TDXTrustDomainSEAMCallLeaf.memoryTrack,
      X64TDXTrustDomainSEAMCallLeaf.memoryRangeUnblock,
      X64TDXTrustDomainSEAMCallLeaf.memoryPageRemove,
    ]
    #expect(Set(leaves).count == leaves.count)
    #expect(X64TDXTrustDomainSEAMCallLeaf.managerCreate == 9)
    #expect(X64TDXTrustDomainSEAMCallLeaf.measurementFinalize == 17)
    #expect(X64TDXTrustDomainSEAMCallLeaf.managerKeyFreeID == 27)
    #expect(X64TDXTrustDomainSEAMCallLeaf.memoryPageRemove == 44)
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
    // A mid-page end still consumes its final partial page entirely.
    #expect(x64TDXControlStructurePages(baseBytes: 4097) == 2)
    #expect(x64TDXControlStructurePages(baseBytes: 2048) == 1)
    // The ceiling is exact at the width boundary without overflow.
    #expect(x64TDXControlStructurePages(baseBytes: 65535) == 16)
    #expect(x64TDXControlStructurePages(baseBytes: 61441) == 16)
  }

  @Test("Data-physical operands reject zero, misalignment and KeyID aliases")
  func dataPhysicalOperandValidation() {
    let geometry = tdxGeometry()
    #expect(x64TDXDataPhysicalPageOperand(0x1000_0000, geometry: geometry))
    #expect(!x64TDXDataPhysicalPageOperand(0, geometry: geometry))
    #expect(!x64TDXDataPhysicalPageOperand(0x1000_0800, geometry: geometry))
    // Bit 44 is the first KeyID bit in a 48-bit host with a 4-bit width.
    #expect(!x64TDXDataPhysicalPageOperand(UInt64(1) << 44, geometry: geometry))
    // The last representable data page below the alias bits is valid.
    #expect(x64TDXDataPhysicalPageOperand((UInt64(1) << 44) - 4096, geometry: geometry))
    // A page whose end overflows the address space cannot be encoded.
    #expect(!x64TDXDataPhysicalPageOperand(UInt64.max - 2048, geometry: geometry))
  }

  @Test("Key and single-page operands validate their one address")
  func keyAndSinglePageOperands() {
    let geometry = tdxGeometry()
    #expect(X64TDXTDRAddressOperands(tdrPhysical: 0x20_0000, geometry: geometry)?.rcx
      == 0x20_0000)
    #expect(X64TDXTDRAddressOperands(tdrPhysical: 0, geometry: geometry) == nil)
    #expect(X64TDXTDRAddressOperands(tdrPhysical: 0x20_0800, geometry: geometry) == nil)
    #expect(X64TDXSinglePageOperands(pagePhysical: 0x30_0000, geometry: geometry)?.rcx
      == 0x30_0000)
    #expect(X64TDXSinglePageOperands(pagePhysical: UInt64(1) << 44, geometry: geometry) == nil)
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
    #expect(X64TDXManagerAddControlOperands(
      controlPagePhysical: 0x40_0000, tdrPhysical: 0, geometry: geometry) == nil)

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

  @Test("Memory operands bind source, destination, TDR and guest address")
  func memoryOperands() {
    let geometry = tdxGeometry()
    let add = X64TDXMemoryPageAddOperands(
      sourcePhysical: 0x100_0000, guestPhysical: 0x4000,
      tdrPhysical: 0x20_0000, destinationPhysical: 0x200_0000, geometry: geometry)
    #expect(add?.rcx == 0x100_0000)
    #expect(add?.rdx == 0x4000)
    #expect(add?.r8 == 0x20_0000)
    #expect(add?.r9 == 0x200_0000)
    // Source and destination may not coincide.
    #expect(X64TDXMemoryPageAddOperands(
      sourcePhysical: 0x100_0000, guestPhysical: 0x4000,
      tdrPhysical: 0x20_0000, destinationPhysical: 0x100_0000, geometry: geometry) == nil)
    // The guest-physical address must be page aligned.
    #expect(X64TDXMemoryPageAddOperands(
      sourcePhysical: 0x100_0000, guestPhysical: 0x4800,
      tdrPhysical: 0x20_0000, destinationPhysical: 0x200_0000, geometry: geometry) == nil)
    // Guest-physical zero is a valid first page.
    #expect(X64TDXMemoryPageAddOperands(
      sourcePhysical: 0x100_0000, guestPhysical: 0,
      tdrPhysical: 0x20_0000, destinationPhysical: 0x200_0000, geometry: geometry) != nil)

    let sept = X64TDXMemorySEPTAddOperands(
      guestPhysical: 0x20_0000, level: 1,
      tdrPhysical: 0x20_0000 + 0x10_0000, septPagePhysical: 0x300_0000, geometry: geometry)
    #expect(sept?.rdx == 1)
    // Leaf level zero cannot reference a further table.
    #expect(X64TDXMemorySEPTAddOperands(
      guestPhysical: 0x20_0000, level: 0,
      tdrPhysical: 0x30_0000, septPagePhysical: 0x300_0000, geometry: geometry) == nil)
    // Levels above the four-level maximum do not exist.
    #expect(X64TDXMemorySEPTAddOperands(
      guestPhysical: 0x20_0000, level: 4,
      tdrPhysical: 0x30_0000, septPagePhysical: 0x300_0000, geometry: geometry) == nil)
    #expect(X64TDXMemorySEPTAddOperands(
      guestPhysical: 0x20_0000, level: 3,
      tdrPhysical: 0x30_0000, septPagePhysical: 0x300_0000, geometry: geometry) != nil)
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

      guard let add = X64TDXMemoryPageAddOperands(
        sourcePhysical: 0x100_0000, guestPhysical: 0x8000,
        tdrPhysical: 0x20_0000, destinationPhysical: 0x200_0000, geometry: geometry)
      else {
        Issue.record("valid page-add operands refused")
        return
      }
      #expect(x64TDXWriteMemoryPageAddRegisterImage(add, into: registers))
      #expect(registers[0] == 0x100_0000)
      #expect(registers[1] == 0x8000)
      #expect(registers[2] == 0x20_0000)
      #expect(registers[3] == 0x200_0000)
      #expect(registers[4] == 0)
      #expect(registers[5] == 0)

      // Stale cells from an earlier image never leak into the next.
      #expect(x64TDXWriteTDRAddressRegisterImage(key, into: registers))
      #expect(registers[1] == 0)
      #expect(registers[2] == 0)
      #expect(registers[3] == 0)

      guard let extend = X64TDXMeasurementExtendOperands(
        dataBufferPhysical: 0x400_0000, guestPhysical: 0x8000, geometry: geometry)
      else {
        Issue.record("valid measurement operands refused")
        return
      }
      #expect(x64TDXWriteMeasurementExtendRegisterImage(extend, into: registers))
      #expect(registers[0] == 0x400_0000)
      #expect(registers[1] == 0x8000)
      #expect(registers[2] == 0)
      #expect(registers[5] == 0)
    }
  }

  @Test("Measurement operands validate the buffer and the guest address")
  func measurementOperands() {
    let geometry = tdxGeometry()
    #expect(X64TDXMeasurementExtendOperands(
      dataBufferPhysical: 0x400_0000, guestPhysical: 0, geometry: geometry) != nil)
    // The buffer is host memory and must be a data-physical page.
    #expect(X64TDXMeasurementExtendOperands(
      dataBufferPhysical: 0x400_0800, guestPhysical: 0, geometry: geometry) == nil)
    #expect(X64TDXMeasurementExtendOperands(
      dataBufferPhysical: UInt64(1) << 44, guestPhysical: 0, geometry: geometry) == nil)
    // The measured guest address must be page granular.
    #expect(X64TDXMeasurementExtendOperands(
      dataBufferPhysical: 0x400_0000, guestPhysical: 0x8800, geometry: geometry) == nil)
  }

  @Test("Trust-domain lifecycle enforces the architectural construction order")
  func trustDomainLifecycle() {
    // Three control-structure pages total: the root exists at creation and
    // two further pages arrive through TDH.MNG.ADDCX.
    guard var lifecycle = X64TDXTrustDomainLifecycle(controlStructurePages: 3)
    else {
      Issue.record("valid lifecycle construction refused")
      return
    }
    #expect(lifecycle.phase == .created)
    #expect(!lifecycle.initializationPermitted)
    #expect(lifecycle.controlStructureAdditionPermitted)
    // Initialization cannot precede the complete control structure.
    #expect(!lifecycle.recordInitializationSuccess())
    // Finalization has no meaning before initialization.
    #expect(!lifecycle.recordFinalizationSuccess())

    #expect(lifecycle.recordControlStructureAddition())
    #expect(lifecycle.phase == .controlStructureBuilding)
    #expect(!lifecycle.initializationPermitted)
    #expect(lifecycle.recordControlStructureAddition())
    // Saturation: a third addition exceeds the architectural structure.
    #expect(!lifecycle.controlStructureAdditionPermitted)
    #expect(!lifecycle.recordControlStructureAddition())
    #expect(lifecycle.initializationPermitted)

    #expect(lifecycle.recordInitializationSuccess())
    #expect(lifecycle.phase == .initialized)
    #expect(lifecycle.measuredMemoryAdditionPermitted)
    // Initialization is one-shot.
    #expect(!lifecycle.recordInitializationSuccess())

    #expect(lifecycle.recordFinalizationSuccess())
    #expect(lifecycle.phase == .finalized)
    #expect(lifecycle.virtualProcessorEntryPermitted)
    #expect(!lifecycle.measuredMemoryAdditionPermitted)
    // Finalization is one-shot.
    #expect(!lifecycle.recordFinalizationSuccess())

    // VPINITDONE is one-shot finalized-phase evidence.
    #expect(lifecycle.recordVirtualProcessorInitializationDone())
    #expect(!lifecycle.recordVirtualProcessorInitializationDone())

    // Teardown closes every forward operation.
    #expect(lifecycle.beginTeardown())
    #expect(!lifecycle.virtualProcessorEntryPermitted)
    #expect(!lifecycle.recordControlStructureAddition())
    #expect(!lifecycle.beginTeardown())

    // The root and key are terminal: two of two virtual processors must be
    // flushed first.
    #expect(!lifecycle.recordRootReclaimAndKeyRelease(virtualProcessorCount: 2))
    #expect(lifecycle.recordVirtualProcessorFlush())
    #expect(!lifecycle.recordRootReclaimAndKeyRelease(virtualProcessorCount: 2))
    #expect(lifecycle.recordVirtualProcessorFlush())
    #expect(lifecycle.recordPageReclaim())
    #expect(lifecycle.recordRootReclaimAndKeyRelease(virtualProcessorCount: 2))
    #expect(lifecycle.phase == .keyReleased)
    // Terminal evidence has no operations left.
    #expect(!lifecycle.beginTeardown())
    #expect(!lifecycle.recordVirtualProcessorFlush())
    #expect(!lifecycle.recordPageReclaim())
  }

  @Test("Malformed domain widths are refused rather than rounded")
  func lifecycleConstructionRefusals() {
    #expect(X64TDXTrustDomainLifecycle(controlStructurePages: 0) == nil)
    #expect(X64TDXVCPULifecycle(controlStructurePages: 0) == nil)
    // A one-page control structure initializes immediately: only the root
    // exists and no ADDCX phase is required.
    guard var single = X64TDXTrustDomainLifecycle(controlStructurePages: 1)
    else {
      Issue.record("valid single-page lifecycle refused")
      return
    }
    #expect(!single.controlStructureAdditionPermitted)
    #expect(single.initializationPermitted)
    #expect(single.recordInitializationSuccess())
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
    #expect(keys.recordPackageConfigurationSuccess())
    #expect(!keys.fullyConfigured)
    #expect(keys.recordPackageConfigurationSuccess())
    #expect(keys.fullyConfigured)
    // A further success on a saturated machine is not lifecycle progress.
    #expect(!keys.configurationPermitted)
    #expect(!keys.recordPackageConfigurationSuccess())
    #expect(keys.configuredPackages == 2)
  }

  @Test("Virtual-processor lifecycle enforces construction before entry")
  func virtualProcessorLifecycle() {
    guard var vcpu = X64TDXVCPULifecycle(controlStructurePages: 2)
    else {
      Issue.record("valid VCPU lifecycle construction refused")
      return
    }
    #expect(vcpu.phase == .created)
    #expect(!vcpu.initializationPermitted)
    #expect(!vcpu.entryPrerequisiteMet)
    #expect(!vcpu.recordInitializationSuccess())

    #expect(vcpu.recordControlStructureAddition())
    #expect(!vcpu.controlStructureAdditionPermitted)
    #expect(vcpu.initializationPermitted)
    #expect(vcpu.recordInitializationSuccess())
    #expect(vcpu.phase == .initialized)
    #expect(vcpu.entryPrerequisiteMet)
    // Construction is closed after initialization.
    #expect(!vcpu.recordControlStructureAddition())
    #expect(!vcpu.recordInitializationSuccess())

    // Flush is one-way terminal evidence.
    #expect(vcpu.recordFlush())
    #expect(vcpu.phase == .flushed)
    #expect(!vcpu.entryPrerequisiteMet)
    #expect(!vcpu.recordFlush())
  }
}
