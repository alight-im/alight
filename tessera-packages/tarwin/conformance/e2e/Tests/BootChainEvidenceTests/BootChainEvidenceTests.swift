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

  @Test func missingKeysAreReportedInTheOrderAsked() {
    var ledger = BoundaryLedger()
    ledger.record(atAdmission, for: key)
    let absent: [BoundaryLedger.Key] = [
      .init(architecture: .x64, configuration: "stock"),
      .init(architecture: .aarch64, configuration: "stock"),
      .init(architecture: .rv64, configuration: "stock"),
    ]
    #expect(ledger.missing(absent) == [absent[0], absent[2]])
    #expect(ledger.missing([key]).isEmpty)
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

@Suite struct TarbootConsoleTests {
  private func console(_ lines: [String]) -> TarbootConsole {
    TarbootConsole(console: Array(lines.map { $0 + "\r\n" }.joined().utf8))
  }
  private let installed = [
    "tarboot: raw payload", "tarboot: platform admitted", "tarboot: kernel measured and installed",
  ]

  @Test func thePlatformStandInReportIsSeparateFromTarbootsSteps() {
    let report = "platform stand-in: the chain's firmware evidence"
    let alone = console([report])
    #expect(alone.platformStandIn)
    #expect(!alone.started)
    let chain = console([report] + installed)
    #expect(chain.platformStandIn)
    #expect(chain.started)
    #expect(chain.kernelInstalled)
  }

  @Test func theSecureChainRejectsADirectTarbootStart() throws {
    let direct = console(installed)
    #expect(throws: TarbootConsole.SecureUEFIStartError.platformStandInMissing) {
      try TarbootConsole.validateSecureUEFIStart(console: direct)
    }
    try TarbootConsole.validateSecureUEFIStart(
      console: console(["platform stand-in: the chain's firmware evidence"] + installed))
    // Firmware noise without tarboot is evaluated as firmware never starting
    // it, not mistaken for a direct start.
    try TarbootConsole.validateSecureUEFIStart(console: console(["BdsDxe: loading Boot0001"]))
  }

  @Test func aSilentConsoleStopsBeforeFirmwareStart() {
    let result = console(["BdsDxe: loading Boot0001"]).chainResult(build: .complete, stage: nil)
    #expect(result.reached == nil)
    #expect(result.boundary == .firmwareStart)
  }

  @Test func aMachineRefusalStopsAtAdmissionAndNamesItsCode() {
    let result = console(["\u{1b}[2Jtarboot", "TARWIN-B0004", "tarboot: firmware is older"])
      .chainResult(build: .complete, stage: nil)
    #expect(result.reached == .bootServices)
    #expect(result.boundary == .firmwareAdmission)
    #expect(result.reasons == [.mandatoryHardwareMissing])
  }

  @Test func aRefusedSignatureStopsAtAuthentication() {
    let lines = Array(installed.prefix(2))
    let signature = console(lines + ["TARWIN-B0001", "tarboot: refused"])
      .chainResult(build: .complete, stage: nil)
    #expect(signature.boundary == .authentication)
    let rollback = console(lines + ["TARWIN-B0002", "tarboot: refused"])
      .chainResult(build: .complete, stage: nil)
    #expect(rollback.boundary == .authentication)
    #expect(signature.reasons != rollback.reasons)
    // Without a code the console does not say which step refused.
    let other = console(lines + ["tarboot: refused"]).chainResult(build: .complete, stage: nil)
    #expect(other.reached == .firmwareAdmission)
    #expect(other.boundary == .slotSelection)
  }

  @Test func anInstalledKernelIsNotEnteredUntilItPublishesAStage() {
    let quiet = console(installed).chainResult(build: .complete, stage: nil)
    #expect(quiet.reached == .kernelPlacement)
    #expect(quiet.boundary == .firmwareExit)
    let entered = console(installed).chainResult(build: .complete, stage: .physical)
    #expect(entered.reached == .kernelEntry)
    #expect(entered.boundary == .kernelBootstrap)
    let virtual = console(installed).chainResult(build: .complete, stage: .virtual)
    #expect(virtual.boundary == .kernelBootstrap)
    #expect(virtual.reasons != entered.reasons)
    let established = console(installed).chainResult(build: .complete, stage: .established)
    #expect(established.reached == .kernelBootstrap)
    #expect(established.boundary == .kernelCore)
    // A kernel that stopped at its memory stage is short of the same
    // boundary, for its own reason.
    let memory = console(installed).chainResult(build: .complete, stage: .memory)
    #expect(memory.boundary == established.boundary)
    #expect(memory.reasons != established.reasons)
    #expect(memory == stagedKernelResult(build: .complete, stage: .memory, exceptions: 0))
    // A kernel that stopped at its scheduler stage is short of it again.
    let scheduled = console(installed).chainResult(build: .complete, stage: .scheduled)
    #expect(scheduled.boundary == memory.boundary)
    #expect(scheduled.reasons != memory.reasons)
    #expect(scheduled.reasons != established.reasons)
    // A kernel that stopped at its heap stage is short of it once more.
    let heap = console(installed).chainResult(build: .complete, stage: .heap)
    #expect(heap.boundary == scheduled.boundary)
    #expect(heap.reasons != scheduled.reasons)
    #expect(heap.reasons != memory.reasons)
    // The processors stage is where the composed kernel sleeps: the same
    // boundary again, and the chain ending there rather than a stop.
    let processors = console(installed).chainResult(build: .complete, stage: .processors)
    #expect(processors.boundary == heap.boundary)
    #expect(processors.reasons != heap.reasons)
    #expect(processors.reasons != scheduled.reasons)
    #expect(processors == stagedKernelResult(build: .complete, stage: .processors, exceptions: 0))
  }

  @Test func aQuietAdmittedBootIsCreditedTheStageItsKernelPublished() {
    // The UEFI application says nothing after it exits boot services.
    let admitted = ["tarboot", "tarboot: platform admitted"]
    let quiet = console(admitted).chainResult(build: .complete, stage: nil)
    #expect(quiet.reached == .firmwareAdmission)
    let entered = console(admitted).chainResult(build: .complete, stage: .memory)
    #expect(entered == console(installed).chainResult(build: .complete, stage: .memory))
    // A refusal after admission stands, whatever memory holds.
    let refused = console(admitted + ["TARWIN-B0001", "tarboot: the boot set was refused"])
      .chainResult(build: .complete, stage: .memory)
    #expect(refused.boundary == .authentication)
  }

  @Test func aStageWithoutTarbootsStepsCreditsNothing() {
    // A published stage is evidence only after tarboot installed the kernel.
    let result = console(["tarboot: raw payload"]).chainResult(build: .complete, stage: .established)
    #expect(result.boundary == .firmwareAdmission)
  }

  @Test func aLineCutOffIsNotAStep() {
    let cut = TarbootConsole(console: Array("tarboot: raw payload\r\ntarboot: platform admitted".utf8))
    #expect(cut.started)
    #expect(!cut.platformAdmitted)
  }

  @Test func whatCouldNotBeBuiltBootsNothing() {
    for build in BuildOutcome.allCases {
      let result = console(installed).chainResult(build: build, stage: .established)
      let staged = stagedKernelResult(build: build, stage: .established, exceptions: 0)
      if build.refusal == nil {
        #expect(result.reached == .kernelBootstrap)
        #expect(staged.reached == .kernelBootstrap)
      } else {
        #expect(result.reached == nil)
        #expect(result.boundary == .firmwareStart)
        #expect(staged == result)
      }
    }
    // A partial composition is named even when it boots.
    let partial = stagedKernelResult(build: .partialKernel, stage: .established, exceptions: 0)
    let whole = stagedKernelResult(build: .complete, stage: .established, exceptions: 0)
    #expect(partial.boundary == whole.boundary)
    #expect(partial.reasons != whole.reasons)
  }
}

@Test func aSilentImageSeenOutsideMemoryWasStarted() {
  let silent = TarbootConsole(console: Array("".utf8))
  let trapped = silent.chainResult(build: .complete, stage: nil, leftMemory: true)
  #expect(trapped.reached == .firmwareStart)
  #expect(trapped.boundary == .bootServices)
  #expect(trapped != silent.chainResult(build: .complete, stage: nil))
  // An image that reported is placed by what it reported.
  let refused = TarbootConsole(console: Array("tarboot\nTARWIN-B0004\ntarboot: no\n".utf8))
  #expect(
    refused.chainResult(build: .complete, stage: nil, leftMemory: true)
      == refused.chainResult(build: .complete, stage: nil))
}

@Suite struct KernelStageTests {
  /// A kernel's declaration of its stages, in the given order from 1.
  private func table(_ names: [String]) -> KernelStageTable {
    var source = "let before = 3\n\npublic enum BootStage: UInt8 {\n"
    for (index, name) in names.enumerated() {
      source += "  /// What \(name) means, case other = 99 in a comment.\n  case \(name) = \(index + 1)\n"
    }
    source += "}\n\nenum Later: UInt8 {\n  case heap = 1\n}\n"
    return KernelStageTable(declaration: source)!
  }
  private var kernel: KernelStageTable {
    table(["physical", "virtual", "established", "memory", "scheduled", "heap", "processors", "preempted"])
  }

  private func memory(pages: Int, words: [(page: Int, word: UInt64)]) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: pages * KernelStage.pageGranule)
    for (page, word) in words {
      let offset = page * KernelStage.pageGranule + KernelStage.wordOffsetInPage
      for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: word >> (8 * UInt64(index))) }
    }
    return bytes
  }

  @Test func theWordIsFoundWhereTheKernelPublishedIt() {
    let bytes = memory(pages: 64, words: [(41, KernelStage.mark | 2)])
    let found = bytes.withUnsafeBytes { KernelStage.find(inPages: $0, table: kernel) }
    #expect(found?.stage == .virtual)
    #expect(found?.offset == 41 * KernelStage.pageGranule + KernelStage.wordOffsetInPage)
  }

  @Test func otherMemoryIsNotAStage() {
    // The mark without a stage (the constant in the kernel's own code), a
    // stage without the mark, and the mark elsewhere in a page.
    var bytes = memory(pages: 8, words: [(1, KernelStage.mark), (2, 3), (3, KernelStage.mark | 0x103)])
    for index in 0..<8 { bytes[5 * KernelStage.pageGranule + index] = bytes[3 * KernelStage.pageGranule + KernelStage.wordOffsetInPage + index] }
    #expect(bytes.withUnsafeBytes { KernelStage.find(inPages: $0, table: kernel) } == nil)
  }

  @Test func aStageIsTheOneTheKernelNamesWhateverItsNumber() {
    // A kernel that gains a stage in the middle renumbers the later ones;
    // the same published word then means another stage.
    let earlier = table(["physical", "virtual", "established", "memory", "scheduled", "preempted"])
    let word = KernelStage.mark | 6
    #expect(KernelStage(word: word, table: earlier) == .preempted)
    #expect(KernelStage(word: word, table: kernel) == .heap)
    #expect(KernelStage(word: KernelStage.mark | 8, table: kernel) == .preempted)
    for name in ["physical", "virtual", "established", "memory", "scheduled", "heap", "processors", "preempted"] {
      #expect(KernelStage(name: name)?.name == name)
    }
  }

  @Test func aStageTheHarnessDoesNotKnowIsNotTakenForOneItDoes() {
    let grown = table(["physical", "virtual", "drivers"])
    let named = KernelStage(word: KernelStage.mark | 3, table: grown)
    let undeclared = KernelStage(word: KernelStage.mark | 9, table: grown)
    #expect(named == .other(3, name: "drivers"))
    #expect(undeclared == .other(9, name: nil))
    #expect(named?.name != undeclared?.name)
    for stage in [named, undeclared] {
      let result = stagedKernelResult(build: .complete, stage: stage, exceptions: 0)
      #expect(result.reasons.contains(.kernelStageUnknown))
      #expect(stage?.settled == false)
    }
    #expect(KernelStage(name: "drivers") == nil)
  }

  @Test func aSourceWithoutTheDeclarationGivesNoTable() {
    #expect(KernelStageTable(declaration: "enum Other: UInt8 {\n  case heap = 1\n}\n") == nil)
    #expect(KernelStageTable(declaration: "enum BootStage: UInt8 {\n}\n") == nil)
    #expect(KernelStageTable(declaration: "enum BootStage: UInt8 {\n  case a = 1\n  case b = 1\n}\n") == nil)
  }

  @Test func onlyTheLastStageOfACompositionIsSettled() {
    #expect(KernelStage.processors.settled)
    #expect(KernelStage.preempted.settled)
    for stage in [KernelStage.physical, .virtual, .established, .memory, .scheduled, .heap] {
      #expect(!stage.settled)
      #expect(!stagedKernelResult(build: .complete, stage: stage, exceptions: 0).reasons.contains(.chainEnds))
    }
  }

  @Test func twoWordsAreAmbiguous() {
    let bytes = memory(pages: 8, words: [(1, KernelStage.mark | 1), (6, KernelStage.mark | 3)])
    #expect(bytes.withUnsafeBytes { KernelStage.find(inPages: $0, table: kernel) } == nil)
  }

  @Test func aStagedKernelIsCreditedOnlyWhatItPublished() {
    let silent = stagedKernelResult(build: .complete, stage: nil, exceptions: 0)
    #expect(silent.reached == nil)
    #expect(silent.boundary == .kernelEntry)
    let faulted = stagedKernelResult(build: .complete, stage: .virtual, exceptions: 2)
    let stopped = stagedKernelResult(build: .complete, stage: .virtual, exceptions: 0)
    #expect(faulted.boundary == .kernelBootstrap)
    #expect(stopped.boundary == .kernelBootstrap)
    #expect(faulted.reasons != stopped.reasons)
  }
}

@Suite struct KernelProbeTests {
  /// A tails word: cause flag, interrupt records, context switches, entries.
  private func tails(_ cause: UInt64, _ interrupts: UInt64, _ switches: UInt64, _ entries: UInt64) -> UInt64 {
    cause << 48 | interrupts << 32 | switches << 16 | entries
  }

  private func probe(
    _ probe: KernelProbe, _ stage: KernelStage?, panic: UInt64? = 0, tails: UInt64? = nil,
    digits: UInt64? = nil, exceptions: Int = 0, build: BuildOutcome = .complete
  ) -> ChainResult {
    kernelProbeResult(
      build: build, probe: probe, stage: stage, previousPanic: panic, tails: tails,
      panicDigits: digits, exceptions: exceptions)
  }

  /// The observations of a probe that did what it is built to do.
  private func passing(_ kind: KernelProbe, build: BuildOutcome = .complete) -> ChainResult {
    switch kind {
    case .preempt: return probe(.preempt, .preempted, build: build)
    case .panic, .guard:
      return probe(kind, .processors, panic: panicCodePrefix, exceptions: 3, build: build)
    case .shootdown:
      return probe(.shootdown, .crossProcessor, panic: panicCodePrefix, exceptions: 3, build: build)
    case .observe:
      return probe(
        .observe, .preempted, panic: panicCodePrefix, tails: tails(1, 5, 7, 9), exceptions: 2,
        build: build)
    case .lockup:
      return probe(
        .lockup, .processors, panic: panicCodePrefix, digits: hardLockupPanicDigits,
        build: build)
    }
  }

  @Test func aProbeThatPassedStopsWhereTheCompositionDoes() {
    let composition = stagedKernelResult(build: .complete, stage: .processors, exceptions: 0)
    for kind in KernelProbe.allCases { #expect(passing(kind) == composition) }
  }

  @Test func preemptionIsCreditedOnlyWhenTheKernelPublishedIt() {
    let passed = passing(.preempt)
    let idle = probe(.preempt, .processors)
    #expect(idle.boundary == passed.boundary)
    #expect(idle.reasons != passed.reasons)
    // A fault on the way is still a fault.
    #expect(probe(.preempt, .preempted, exceptions: 1).reasons != passed.reasons)
    // A probe that stopped before the composition's last stage is the composition's stop.
    for stage in [KernelStage.memory, .scheduled, .heap] {
      #expect(probe(.preempt, stage) == stagedKernelResult(build: .complete, stage: stage, exceptions: 0))
    }
    #expect(probe(.preempt, nil) == stagedKernelResult(build: .complete, stage: nil, exceptions: 0))
  }

  @Test func aPanicIsCreditedOnlyWithItsFaultAndItsRecord() {
    let passed = passing(.panic)
    let noFault = probe(.panic, .processors, panic: panicCodePrefix, exceptions: 0)
    let noRecord = probe(.panic, .processors, panic: 0, exceptions: 1)
    let unreadable = probe(.panic, .processors, panic: nil, exceptions: 1)
    let otherWord = probe(.panic, .processors, panic: panicCodePrefix + 1, exceptions: 1)
    for failed in [noFault, noRecord, unreadable, otherWord] {
      #expect(failed.boundary == passed.boundary)
      #expect(failed.reasons != passed.reasons)
    }
    #expect(noFault.reasons != noRecord.reasons)
    #expect(noRecord == unreadable)
    #expect(noRecord == otherWord)
    // The fault it is built to take does not count against an earlier stop.
    #expect(
      probe(.panic, .virtual, exceptions: 4)
        == stagedKernelResult(build: .complete, stage: .virtual, exceptions: 0))
  }

  @Test func aGuardPageIsCreditedOnlyWithTheFaultAtItAndTheRecord() {
    let passed = passing(.guard)
    // A write past the allocation that did not fault left no record.
    let wrote = probe(.guard, .processors, panic: 0, exceptions: 0)
    let noRecord = probe(.guard, .processors, panic: 0, exceptions: 1)
    for failed in [wrote, noRecord] {
      #expect(failed.boundary == passed.boundary)
      #expect(failed.reasons != passed.reasons)
    }
    #expect(wrote.reasons != noRecord.reasons)
    // It runs no threads to preempt: it is not asked for the preempted stage.
    #expect(probe(.guard, .preempted, panic: panicCodePrefix, exceptions: 1) == passed)
  }

  @Test func aShootdownIsCreditedOnlyAfterEveryProcessorAndTheFaultRecord() {
    let passed = passing(.shootdown)
    // Memory only on the boot processor, or a second read that did not
    // fault, or a fault whose record did not survive, is not the shootdown.
    let localOnly = probe(.shootdown, .processors, panic: panicCodePrefix, exceptions: 3)
    let stillMapped = probe(.shootdown, .crossProcessor, panic: 0, exceptions: 0)
    let noRecord = probe(.shootdown, .crossProcessor, panic: 0, exceptions: 1)
    for failed in [localOnly, stillMapped, noRecord] {
      #expect(failed.boundary == passed.boundary)
      #expect(failed.reasons != passed.reasons)
    }
    #expect(localOnly.reasons != stillMapped.reasons)
    #expect(stillMapped.reasons != noRecord.reasons)
    // It runs no threads to preempt: the preempted stage does not stand in
    // for remote reads on every processor.
    #expect(probe(.shootdown, .preempted, panic: panicCodePrefix, exceptions: 1) == localOnly)
  }

  @Test func aHardLockupIsCreditedOnlyWithItsOwnPanicRecord() {
    let passed = passing(.lockup)
    // No record at all is the panic record mechanism failing; a record of
    // another cause, an unreadable digit word or a boot that did not reach
    // the end of the composition is not evidence that the detector fired.
    let noRecord = probe(.lockup, .processors, panic: 0, digits: hardLockupPanicDigits)
    let otherPanic = probe(.lockup, .processors, panic: panicCodePrefix, digits: 0)
    let unreadableDigits = probe(.lockup, .processors, panic: panicCodePrefix, digits: nil)
    let wrongStage = probe(
      .lockup, .preempted, panic: panicCodePrefix, digits: hardLockupPanicDigits)
    for failed in [noRecord, otherPanic, unreadableDigits, wrongStage] {
      #expect(failed.boundary == passed.boundary)
      #expect(failed.reasons != passed.reasons)
    }
    #expect(noRecord.reasons != otherPanic.reasons)
    #expect(otherPanic == unreadableDigits)
    #expect(otherPanic == wrongStage)
    // A detector panic is not a fault the probe itself has to take: timer
    // interrupts and the panic path do not count against it.
    #expect(
      probe(
        .lockup, .processors, panic: panicCodePrefix, digits: hardLockupPanicDigits,
        exceptions: 2) == passed)
  }

  @Test func anObservationIsCreditedOnlyWithItsLogAndBothTraces() {
    let passed = passing(.observe)
    func observed(_ stage: KernelStage = .preempted, panic: UInt64? = panicCodePrefix, tails: UInt64?, exceptions: Int = 1) -> ChainResult {
      probe(.observe, stage, panic: panic, tails: tails, exceptions: exceptions)
    }
    let full = tails(1, 5, 7, 9)
    let noTails = [
      observed(tails: nil), observed(tails: 0), observed(tails: tails(0, 5, 7, 9)),
      observed(tails: tails(1, 0, 7, 9)), observed(tails: tails(1, 5, 0, 9)),
      observed(tails: tails(1, 5, 7, 0)),
    ]
    for failed in noTails {
      #expect(failed.boundary == passed.boundary)
      #expect(failed.reasons != passed.reasons)
      #expect(failed == noTails[0])
    }
    // Each earlier step that is missing is its own reason.
    let unpreempted = observed(.processors, tails: full)
    let noFault = observed(tails: full, exceptions: 0)
    let noRecord = observed(panic: 0, tails: full)
    let reasons = [passed, noTails[0], unpreempted, noFault, noRecord].map(\.reasons)
    for (index, one) in reasons.enumerated() {
      for other in reasons[(index + 1)...] { #expect(one != other) }
    }
    #expect(unpreempted == probe(.preempt, .processors))
    #expect(noRecord == probe(.panic, .processors, panic: 0, exceptions: 1))
  }

  @Test func aProbeThatDoesNotBuildBootsNothing() {
    for kind in KernelProbe.allCases {
      #expect(passing(kind, build: .kernelUnbuildable) == stagedKernelResult(build: .kernelUnbuildable, stage: nil, exceptions: 0))
      #expect(passing(kind, build: .partialKernel) == stagedKernelResult(build: .partialKernel, stage: .processors, exceptions: 0))
    }
  }
}
