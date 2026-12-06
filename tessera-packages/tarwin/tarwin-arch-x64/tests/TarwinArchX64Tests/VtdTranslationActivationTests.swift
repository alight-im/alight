import Testing

@testable import TarwinArchX64

@Test func vtdRootTablePointerUsesOnlyValidatedPageEvidence() {
  #expect(x64VtdRootTablePointer(physical: 0x32000, hostAddressBits: 40) == 0x32000)
  #expect(x64VtdRootTablePointer(physical: 0x32001, hostAddressBits: 40) == nil)
  #expect(x64VtdRootTablePointer(physical: 0, hostAddressBits: 40) == nil)
  #expect(x64VtdRootTablePointer(physical: 4096, hostAddressBits: 31) == nil)
  #expect(x64VtdRootTablePointer(
    physical: (UInt64(1) << 32) - 4096, hostAddressBits: 32) != nil)
  #expect(x64VtdRootTablePointer(
    physical: (UInt64(1) << 32) - 2048, hostAddressBits: 32) == nil)
}

@Test func vtdColdTranslationStatusRefusesOnlyTranslationOwnership() {
  #expect(x64VtdColdTranslationStatus(0))
  #expect(x64VtdColdTranslationStatus(X64VtdGlobalControl.queuedInvalidationEnable))
  #expect(x64VtdColdTranslationStatus(X64VtdGlobalControl.interruptRemappingEnable))
  #expect(!x64VtdColdTranslationStatus(X64VtdGlobalControl.translationEnable))
  #expect(!x64VtdColdTranslationStatus(X64VtdGlobalControl.setRootTablePointer))
  #expect(!x64VtdColdTranslationStatus(
    X64VtdGlobalControl.translationEnable | X64VtdGlobalControl.setRootTablePointer))
}

@Test func vtdTranslationCommandPreservesPersistentStateWithoutReissuingOneShots() {
  let persistent = X64VtdGlobalControl.translationEnable
    | X64VtdGlobalControl.queuedInvalidationEnable
    | X64VtdGlobalControl.interruptRemappingEnable
  let stale = X64VtdGlobalControl.setRootTablePointer
    | X64VtdGlobalControl.setFaultLogPointer
    | X64VtdGlobalControl.writeBufferFlush
    | X64VtdGlobalControl.setInterruptRemappingTablePointer
  let status = persistent | stale
  #expect(x64VtdTranslationCommand(status: status, request: .setRootTablePointer)
    == persistent | X64VtdGlobalControl.setRootTablePointer)
  #expect(x64VtdTranslationCommand(status: status, request: .enableTranslation)
    == persistent | X64VtdGlobalControl.translationEnable)
}

@Test func vtdTranslationActivationStatesEnforceRootBeforeEnable() {
  #expect(X64VtdTranslationActivationState.writeRootTablePointer.next == .requestRootTablePointer)
  #expect(X64VtdTranslationActivationState.requestRootTablePointer.next == .awaitRootTablePointer)
  #expect(X64VtdTranslationActivationState.awaitRootTablePointer.next == .requestTranslationEnable)
  #expect(X64VtdTranslationActivationState.requestTranslationEnable.next == .awaitTranslationEnable)
  #expect(X64VtdTranslationActivationState.awaitTranslationEnable.next == .activated)
  #expect(X64VtdTranslationActivationState.activated.next == nil)
}

