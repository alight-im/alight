import TarwinBoot
import TarwinObserveSites
import TarwinTrace
import Testing

@Test func bootSetFailuresBecomeTheirExactBootDiagnostics() {
  let signature = TarwinDiagnosticReport(
    bootSetAuthenticated: false, version: 7, floor: 3, slot: 1)
  #expect(signature?.diagnostic == .bootSetSignatureInvalid)
  #expect(signature?.subject == 1 && signature?.detail == 7)

  let rollback = TarwinDiagnosticReport(
    bootSetAuthenticated: true, version: 2, floor: 5, slot: 0)
  #expect(rollback?.diagnostic == .bootSetBelowAntiRollback)
  #expect(rollback?.subject == 0 && rollback?.detail == 5)

  #expect(
    TarwinDiagnosticReport(bootSetAuthenticated: true, version: 5, floor: 5, slot: 0) == nil)
}

@Test func anOrdinarySlotFallbackIsReportedOnlyWhenTriesAreExhausted() {
  let exhausted = SlotState(tries: 0, confirmed: false)
  let other = SlotState(tries: 2, confirmed: false)
  let selection = chooseSlot(0, a: exhausted, b: other, recover: false)
  let report = TarwinDiagnosticReport(
    slotFallbackActive: 0, a: exhausted, b: other, recover: false, selection: selection)
  #expect(report?.diagnostic == .slotTriesExhausted)
  #expect(report?.subject == 0 && report?.detail == 1)

  let recovery = TarwinDiagnosticReport(
    slotFallbackActive: 0, a: exhausted, b: other, recover: true,
    selection: chooseSlot(0, a: exhausted, b: other, recover: true))
  #expect(recovery == nil)
  let confirmed = SlotState(tries: 0, confirmed: true)
  #expect(
    TarwinDiagnosticReport(
      slotFallbackActive: 0, a: confirmed, b: other, recover: false,
      selection: chooseSlot(0, a: confirmed, b: other, recover: false)) == nil)
}

@Test func missingMandatoryStartupFeaturesAreReportedInTableOrder() {
  #expect(
    TarwinDiagnosticReport(
      missingRequiredStartupFeaturesIn: CPUStartupSecurityFeatureSet(), family: .arm64, cpu: 2)?
      .detail == UInt64(CPUStartupSecurityFeature.pan.rawValue))
  var present = CPUStartupSecurityFeatureSet()
  present.insert(.pan)
  present.insert(.bti)
  present.insert(.pacKeys)
  #expect(
    TarwinDiagnosticReport(
      missingRequiredStartupFeaturesIn: present, family: .arm64, cpu: 2) == nil)
}
