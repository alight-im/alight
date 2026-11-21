import Testing

@testable import TarwinTrace

private func code(_ diagnostic: TarwinDiagnostic) -> String {
  var bytes: [UInt8] = []
  diagnostic.writeCode { bytes.append($0) }
  return String(decoding: bytes, as: UTF8.self)
}

@Test
func diagnosticCatalogueIsExactAndRoundTrips() {
  let rows: [(TarwinDiagnostic, String, TarwinDiagnosticResponse)] = [
    (.kernelSleepInAnyContext, "TARWIN-K0001", .buildError),
    (.kernelStackDepth, "TARWIN-K0002", .buildError),
    (.unsafeWithoutInvariant, "TARWIN-K0003", .buildError),
    (.systemCallOutsideLibTessera, "TARWIN-S0001", .terminateProcess),
    (.codeSignatureFailureAtPageIn, "TARWIN-S0002", .terminateProcess),
    (.writableExecutableMapping, "TARWIN-S0003", .refuseOperation),
    (.entitlementMissing, "TARWIN-S0004", .refuseOperation),
    (.footprintLimitExceeded, "TARWIN-S0010", .jetsamProcess),
    (.bootSetSignatureInvalid, "TARWIN-B0001", .rejectBootSet),
    (.bootSetBelowAntiRollback, "TARWIN-B0002", .rejectBootSet),
    (.slotTriesExhausted, "TARWIN-B0003", .fallBackToOtherSlot),
    (.mandatoryHardwareMissing, "TARWIN-B0004", .refuseBoot),
    (.deviceWithoutIommuCoverage, "TARWIN-D0001", .refuseDeviceGrant),
    (.driverRestart, "TARWIN-D0002", .restartDriver),
    (.dmaFault, "TARWIN-D0003", .restartDriver),
    (.hypervisorFeatureUnavailable, "TARWIN-H0001", .reportFeatureUnavailable),
    (.unexpectedKernelFault, "TARWIN-P0001", .panicKernel),
    (.kernelAssertionFailed, "TARWIN-P0002", .panicKernel),
    (.kernelMemoryCorruption, "TARWIN-P0003", .panicKernel),
    (.lockOrderCycle, "TARWIN-P0004", .panicKernel),
    (.systemCriticalProcessLost, "TARWIN-P0005", .panicKernel),
    (.lockupDetected, "TARWIN-P0006", .panicKernel),
    (.uncorrectableMemoryError, "TARWIN-P0007", .panicKernel),
  ]
  #expect(rows.count == 23)
  for (diagnostic, spelling, response) in rows {
    #expect(code(diagnostic) == spelling)
    #expect(diagnostic.response == response)
    #expect(tarwinDiagnostic(area: diagnostic.area, number: diagnostic.number) == diagnostic)
  }
  #expect(tarwinDiagnostic(area: .kernel, number: 4) == nil)
  #expect(tarwinDiagnostic(area: .security, number: 5) == nil)
  #expect(tarwinDiagnostic(area: .panic, number: 8) == nil)
}

@Test
func diagnosticParserAcceptsOnlyExactCatalogueSpellings() {
  let valid = Array("TARWIN-P0003".utf8)
  #expect(
    parseTarwinDiagnosticCode(length: UInt64(valid.count), byte: { valid[Int($0)] })
      == .kernelMemoryCorruption)
  #expect(
    parseTarwinDiagnosticCode(length: UInt64(valid.count - 1), byte: { valid[Int($0)] }) == nil)
  #expect(
    parseTarwinDiagnosticCode(length: UInt64(valid.count + 1), byte: { valid[Int($0)] }) == nil)
  for spelling in ["TARWIN-X0001", "TARWIN-P0008", "TARWIN-P000a"] {
    let bytes = Array(spelling.utf8)
    #expect(parseTarwinDiagnosticCode(length: UInt64(bytes.count), byte: { bytes[Int($0)] }) == nil)
  }
}

@Test
func diagnosticsUseTheirOwningLogCategories() {
  #expect(TarwinDiagnostic.writableExecutableMapping.logCategory == .security)
  #expect(TarwinDiagnostic.slotTriesExhausted.logCategory == .boot)
  #expect(TarwinDiagnostic.dmaFault.logCategory == .device)
  #expect(TarwinDiagnostic.hypervisorFeatureUnavailable.logCategory == .hypervisor)
  #expect(TarwinDiagnostic.lockupDetected.logCategory == .panic)
}
