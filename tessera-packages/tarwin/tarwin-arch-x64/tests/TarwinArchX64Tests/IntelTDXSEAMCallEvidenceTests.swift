import Testing

@testable import TarwinArchX64

@Suite("Intel TDX SEAMCALL selector and status evidence")
struct IntelTDXSEAMCallEvidenceTests {
  @Test("Selectors round-trip every architectural field while reserved bits fail closed")
  func selectorEncodingRoundTripsOnlyArchitecturalFields() {
    let selector = X64TDXSEAMCallSelector(
      leaf: X64TDXSEAMCallLeaf.memoryRegionInitialize,
      abiVersion: 3,
      pendingInterruptDetection: true,
      persistentSEAMLoader: false)

    #expect(selector.encodedRAX & 0xffff == UInt64(X64TDXSEAMCallLeaf.memoryRegionInitialize))
    #expect(selector.encodedRAX & 0xff0000 == UInt64(3) << 16)
    #expect(selector.encodedRAX & (UInt64(1) << 24) != 0)
    #expect(selector.encodedRAX & (UInt64(1) << 63) == 0)
    #expect(X64TDXSEAMCallSelector(encodedRAX: selector.encodedRAX) == selector)

    let loader = X64TDXSEAMCallSelector(
      leaf: 7, abiVersion: 0, persistentSEAMLoader: true)
    #expect(X64TDXSEAMCallSelector(encodedRAX: loader.encodedRAX) == loader)

    for reservedBit in [UInt64(25), 32, 47, 62] {
      #expect(
        X64TDXSEAMCallSelector(encodedRAX: selector.encodedRAX | UInt64(1) << reservedBit) == nil)
    }
  }

  @Test("Initialization lifecycle leaf constants remain module selectors rather than capability evidence")
  func lifecycleLeafConstantsConstructModuleSelectors() {
    let leaves = [
      X64TDXSEAMCallLeaf.systemRead,
      X64TDXSEAMCallLeaf.systemInitialize,
      X64TDXSEAMCallLeaf.logicalProcessorInitialize,
      X64TDXSEAMCallLeaf.systemConfigure,
      X64TDXSEAMCallLeaf.memoryRegionInitialize,
      X64TDXSEAMCallLeaf.keyConfigure,
      X64TDXSEAMCallLeaf.physicalMemoryCacheWriteback,
      X64TDXSEAMCallLeaf.physicalMemoryPageWriteback,
      X64TDXSEAMCallLeaf.physicalMemoryPAMTAdd,
      X64TDXSEAMCallLeaf.physicalMemoryPAMTRemove,
      X64TDXSEAMCallLeaf.systemShutdown,
      X64TDXSEAMCallLeaf.systemUpdate,
      X64TDXSEAMCallLeaf.systemDisable,
    ]

    #expect(Set(leaves).count == leaves.count)
    for leaf in leaves {
      let selector = X64TDXSEAMCallSelector(leaf: leaf, abiVersion: 0)
      #expect(selector.encodedRAX == UInt64(leaf))
      #expect(!selector.persistentSEAMLoader)
    }
  }

  @Test("Status decoding separates error severity class and low detail")
  func statusDecodingSeparatesArchitecturalFields() {
    let invalid = X64TDXSEAMCallStatus(
      rawValue: X64TDXSEAMCallStatusValue.operandInvalid | UInt64(X64TDXOperandID.rcx))

    #expect(invalid.error)
    #expect(invalid.nonRecoverable)
    #expect(invalid.statusClass == 0x01)
    #expect(invalid.detail == UInt32(X64TDXOperandID.rcx))
    #expect(!invalid.succeeded)
    #expect(!invalid.instructionEntryFailure)
    #expect(!invalid.entropyRetry)
    #expect(!invalid.resumableInterruption)

    let resumable = X64TDXSEAMCallStatus(
      rawValue: X64TDXSEAMCallStatusValue.interruptedResumable)
    #expect(resumable.error)
    #expect(!resumable.nonRecoverable)
    #expect(resumable.resumableInterruption)
    #expect(!resumable.entropyRetry)

    let noKeyWaiting = X64TDXSEAMCallStatus(
      rawValue: X64TDXSEAMCallStatusValue.noHKIDReadyToWritebackCache)
    #expect(!noKeyWaiting.error)
    #expect(!noKeyWaiting.succeeded)
    #expect(noKeyWaiting.noHKIDReadyToWritebackCache)
    #expect(!noKeyWaiting.resumableInterruption)

    #expect(X64TDXSEAMCallStatus(rawValue: 0).succeeded)
    #expect(!X64TDXSEAMCallStatus(rawValue: 0).noHKIDReadyToWritebackCache)
  }

  @Test("Only exact architectural entropy and resumable statuses select those behaviors")
  func retryAndResumeBehaviorIsExactNotGeneralized() {
    let entropy = X64TDXSEAMCallStatus(rawValue: X64TDXSEAMCallStatusValue.randomNoEntropy)
    #expect(entropy.entropyRetry)
    #expect(!entropy.resumableInterruption)

    for raw in [
      X64TDXSEAMCallStatusValue.systemBusy,
      X64TDXSEAMCallStatusValue.operandBusy,
      X64TDXSEAMCallStatusValue.operandInvalid,
      X64TDXSEAMCallStatusValue.interruptedResumable | 1,
    ] {
      let status = X64TDXSEAMCallStatus(rawValue: raw)
      #expect(!status.entropyRetry)
      #expect(!status.resumableInterruption)
    }
  }

  @Test("Reserved-class instruction entry failures never masquerade as module status")
  func instructionEntryFailureIsReservedClassEvidence() {
    for raw in [
      X64TDXSEAMCallStatusValue.vmFailInvalid,
      X64TDXSEAMCallStatusValue.generalProtectionFault,
      X64TDXSEAMCallStatusValue.undefinedInstruction,
    ] {
      let status = X64TDXSEAMCallStatus(rawValue: raw)
      #expect(status.error)
      #expect(status.instructionEntryFailure)
      #expect(!status.succeeded)
    }

    let moduleError = X64TDXSEAMCallStatus(rawValue: X64TDXSEAMCallStatusValue.operandInvalid)
    #expect(!moduleError.instructionEntryFailure)
  }
}

/// Operand detail identifiers used in the low 32 bits of applicable TDX
/// status values. These are architectural detail selectors, not policy.
private enum X64TDXOperandID {
  static let rcx: UInt64 = 0x01
}
