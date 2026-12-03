import BootChainEvidence
import Testing

/// Behavioral tests of the machine-readable bootless artifact check evidence.
@Suite struct BoundaryValidationReportTests {
  @Test func rowsSerializeInRecordingOrderUnderTheHeader() {
    var report = BoundaryValidationReport()
    report.record(
      architecture: "aarch64", configuration: "staged-kernel", verdict: .agrees, detail: "-")
    report.record(
      architecture: "x64", configuration: "signed-w0", verdict: .stale,
      detail: "reached kernel, stopped before user-boot (no-report)")
    let lines = report.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    #expect(lines == [
      "architecture\tconfiguration\tverdict\tdetail",
      "aarch64\tstaged-kernel\tagrees\t-",
      "x64\tsigned-w0\tstale\treached kernel, stopped before user-boot (no-report)",
      "",
    ])
  }

  @Test func everyVerdictHasAMachineReadableName() {
    #expect(
      [
        BoundaryValidationReport.Verdict.agrees, .unrecorded, .regressed, .stale, .inconsistent,
      ].map(\.rawValue) == ["agrees", "unrecorded", "regressed", "stale", "inconsistent"])
  }

  @Test func anEmptyReportIsOnlyTheHeader() {
    #expect(BoundaryValidationReport().text == BoundaryValidationReport.header)
  }
}
