import BootChainEvidence
import Foundation
import Testing

private func report(_ lines: [String]) -> GuestReport {
  GuestReport(console: Array(lines.map { GuestReport.prefix + $0 + "\r\n" }.joined().utf8))
}

/// A guest that got as far as tarboot's firmware checks and was refused.
private func refused(_ observations: [String]) -> GuestReport {
  report(["entered", "boot-services"] + observations + ["firmware-admission-refused", "power-off"])
}

private let healthy = [
  "uefi-revision \(String(PlatformMinimum.uefiRevision, radix: 16))", "secure-boot 1",
  "setup-mode 0", "acpi-rsdp 1", "memory-map-regions 40", "acpi-major \(PlatformMinimum.acpiVersion.major)",
  "acpi-minor \(PlatformMinimum.acpiVersion.minor)",
]

@Suite struct GuestReportTests {
  @Test func markersSurviveFirmwareNoise() {
    let console =
      "\u{1b}[2J\u{1b}[0mBdsDxe: starting Boot0001\r\nTARWIN-E2E entered\r\n"
      + "garbage TARWIN-E2 TARWIN-E2E uefi-revision 2005a\r\n\u{1b}[1;1H"
      + "TTARWIN-E2E boot-services\n"
    let parsed = GuestReport(console: Array(console.utf8))
    #expect(parsed.markers.map(\.name) == ["entered", "uefi-revision", "boot-services"])
    #expect(parsed.value("uefi-revision") == 0x2005a)
    #expect(parsed.value("entered") == nil)
  }

  @Test func aLineCutOffBeforeItsTerminatorIsNotEvidence() {
    let parsed = GuestReport(console: Array("TARWIN-E2E entered\r\nTARWIN-E2E firmware-admis".utf8))
    #expect(parsed.markers.map(\.name) == ["entered"])
    #expect(!parsed.has("firmware-admission"))
  }

  @Test func malformedMarkerLinesAreIgnored() {
    let parsed = report(["uefi-revision xyz", "Bad_Name", "a b c", "secure-boot 1"])
    #expect(parsed.markers == [GuestReport.Marker(name: "secure-boot", value: 1)])
  }
}

@Suite struct ChainResultTests {
  @Test func aSilentConsoleStopsBeforeFirmwareStart() {
    let result = GuestReport(console: Array("BdsDxe: failed to load Boot0001\r\n".utf8)).chainResult()
    #expect(result.reached == nil)
    #expect(result.boundary == .firmwareStart)
    #expect(result.reasons == [.noReport])
  }

  @Test func aGuestThatStopsReportingIsNotPastTheNextStage() {
    let hung = report(["entered"]).chainResult()
    #expect(hung.reached == .firmwareStart)
    #expect(hung.boundary == .bootServices)
    #expect(hung.reasons == [.reportEnded])

    let later = report(["entered", "boot-services", "uefi-revision 20046"]).chainResult()
    #expect(later.reached == .bootServices)
    #expect(later.boundary == .firmwareAdmission)
    #expect(later.reasons == [.reportEnded])
  }

  @Test func eachMissedPlatformRequirementIsNamed() {
    var old = healthy
    old[0] = "uefi-revision \(String(PlatformMinimum.uefiRevision - 1, radix: 16))"
    #expect(refused(old).chainResult().reasons == [.uefiRevisionBelowMinimum])

    var insecure = healthy
    insecure[1] = "secure-boot 0"
    insecure[2] = "setup-mode 1"
    #expect(
      Set(refused(insecure).chainResult().reasons)
        == [.secureBootNotEnforcing, .firmwareInSetupMode])

    var tableless = healthy
    tableless[3] = "acpi-rsdp 0"
    #expect(refused(tableless).chainResult().reasons.contains(.acpiTablesAbsent))

    let modeless = [healthy[0], "firmware-mode-unreadable"] + healthy[3...]
    #expect(refused(modeless).chainResult().reasons == [.firmwareModeUnreadable])

    var stale = healthy
    stale[5] = "acpi-major \(PlatformMinimum.acpiVersion.major - 1)"
    stale[6] = "acpi-minor ff"
    #expect(refused(stale).chainResult().reasons == [.acpiVersionBelowMinimum])

    let versionless = Array(healthy.prefix(5)) + ["acpi-version-unavailable"]
    #expect(refused(versionless).chainResult().reasons == [.acpiVersionUnavailable])
  }

  @Test func aRefusalTheObservationsDoNotExplainIsStillARefusal() {
    let result = refused(healthy).chainResult()
    #expect(result.boundary == .firmwareAdmission)
    #expect(result.reasons == [.firmwareRefused])
  }

  @Test func theVerdictIsTarbootsNotTheObservations() {
    // Observations below the minimums do not refuse a boot tarboot admitted.
    var old = healthy
    old[0] = "uefi-revision 1"
    let result = report(["entered", "boot-services"] + old + ["firmware-admission"]).chainResult()
    #expect(result.reached == .firmwareAdmission)
    #expect(result.boundary == .slotSelection)
  }

  @Test func onlyAConfirmedSelfTestCreditsTheKernel() {
    for outcome in KernelEntryOutcome.allCases {
      let result = outcome.chainResult
      if outcome == .selfTestPassed {
        #expect(result.reached == .kernelCore)
        #expect(result.boundary == .earlyProcesses)
      } else {
        #expect(result.reached == nil)
        #expect(result.boundary == .firmwareStart)
      }
    }
    let reasons = KernelEntryOutcome.allCases.map(\.chainResult.reasons)
    #expect(Set(reasons).count == reasons.count)
  }

  @Test func stagesAreOrderedAsTheChainRuns() {
    var stage = BootStage.allCases.first
    var walked: [BootStage] = []
    while let current = stage {
      if let last = walked.last { #expect(last < current) }
      walked.append(current)
      stage = current.next
    }
    #expect(walked == BootStage.allCases)
  }
}

@Suite struct BoundaryLedgerTests {
  private let key = BoundaryLedger.Key(architecture: .aarch64, configuration: "stock")
  private let atAdmission = ChainResult(
    reached: .bootServices, boundary: .firmwareAdmission,
    reasons: [.uefiRevisionBelowMinimum, .secureBootNotEnforcing])

  @Test func textRoundTrips() throws {
    var ledger = BoundaryLedger()
    ledger.record(atAdmission, for: key)
    ledger.record(
      ChainResult(reached: nil, boundary: .firmwareStart, reasons: [.noReport]),
      for: .init(architecture: .rv64, configuration: "stock"))
    ledger.record(
      ChainResult(reached: .systemServices, boundary: nil, reasons: []),
      for: .init(architecture: .x64, configuration: "secure"))
    let again = try BoundaryLedger(text: "# comment\n\n" + ledger.text)
    #expect(again.entries == ledger.entries)
    #expect(again.text == ledger.text)
  }

  @Test func malformedAndDuplicateLinesAreRefused() {
    let line = BoundaryLedger.line(atAdmission, for: key)
    #expect(throws: BoundaryLedger.Malformed.duplicate(2)) {
      try BoundaryLedger(text: line + "\n" + line + "\n")
    }
    #expect(throws: BoundaryLedger.Malformed.line(1)) {
      try BoundaryLedger(text: line.replacingOccurrences(of: "aarch64", with: "sparc") + "\n")
    }
    #expect(throws: BoundaryLedger.Malformed.line(1)) {
      try BoundaryLedger(text: line + "\textra\n")
    }
    #expect(throws: BoundaryLedger.Malformed.line(1)) {
      try BoundaryLedger(text: line + ",not-a-reason\n")
    }
  }

  @Test func comparisonTellsProgressFromRegression() {
    var ledger = BoundaryLedger()
    ledger.record(atAdmission, for: key)
    #expect(ledger.compare(atAdmission, for: key) == .agrees)
    #expect(
      ledger.compare(
        ChainResult(reached: .firmwareAdmission, boundary: .slotSelection, reasons: [.chainEnds]),
        for: key) == .advanced(from: atAdmission))
    #expect(
      ledger.compare(
        ChainResult(reached: .systemServices, boundary: nil, reasons: []), for: key)
        == .advanced(from: atAdmission))
    #expect(
      ledger.compare(
        ChainResult(reached: nil, boundary: .firmwareStart, reasons: [.noReport]), for: key)
        == .regressed(from: atAdmission))
    #expect(
      ledger.compare(
        ChainResult(
          reached: .bootServices, boundary: .firmwareAdmission,
          reasons: [.uefiRevisionBelowMinimum]), for: key)
        == .reasonsChanged(from: atAdmission))
    #expect(
      ledger.compare(atAdmission, for: .init(architecture: .x64, configuration: "stock"))
        == .unrecorded)
  }
}
