import Testing

@testable import TarwinArchRv64

@Test func rvPredictionBarrierIsTakenBetweenJobsAndForUnknownJobs() {
  #expect(!rvProcessPredictionBarrierRequired(fromJob: 7, toJob: 7))
  #expect(rvProcessPredictionBarrierRequired(fromJob: 7, toJob: 8))
  #expect(rvProcessPredictionBarrierRequired(fromJob: 0, toJob: 0))
  #expect(rvProcessPredictionBarrierRequired(fromJob: 0, toJob: 7))
  #expect(rvProcessPredictionBarrierRequired(fromJob: 7, toJob: 0))
}

@Test func rvEntryControlWordKeepsBothCountsApart() {
  let both = RvEntrySpeculationControl.overwrite(branchHistoryIterations: 0x1234, returnStackDepth: 0xabcd)
  #expect(both?.branchHistoryIterations == 0x1234)
  #expect(both?.returnStackDepth == 0xabcd)
  let historyOnly = RvEntrySpeculationControl.overwrite(branchHistoryIterations: 9, returnStackDepth: 0)
  #expect(historyOnly?.branchHistoryIterations == 9 && historyOnly?.returnStackDepth == 0)
  let returnsOnly = RvEntrySpeculationControl.overwrite(branchHistoryIterations: 0, returnStackDepth: 9)
  #expect(returnsOnly?.branchHistoryIterations == 0 && returnsOnly?.returnStackDepth == 9)
  // The entry treats a zero word as nothing to do, so no overwrite form may
  // be zero and a form that overwrites nothing does not exist.
  #expect(historyOnly?.rawValue != 0 && returnsOnly?.rawValue != 0)
  #expect(RvEntrySpeculationControl.overwrite(branchHistoryIterations: 0, returnStackDepth: 0) == nil)
  #expect(RvEntrySpeculationControl.none.rawValue == 0)
  let unidentified = RvEntrySpeculationControl.unidentified
  #expect(unidentified.branchHistoryIterations != 0 && unidentified.returnStackDepth != 0)
}

@Test func rvAdmissionRefusesWhatTheTableDoesNotKnow() {
  // No identity at all, and a commercial vendor without a row.
  #expect(rvSpeculationAdmission(nil) == .unsupported(.unknownModel))
  let commercial = RvMachineIdentity(vendor: 0x489, architecture: 1, implementation: 1)
  #expect(rvSpeculationAdmission(commercial) == .unsupported(.unknownModel))
  // A commercial vendor is not matched by the open-source identifiers.
  let commercialRocketNumber = RvMachineIdentity(vendor: 0x5b7, architecture: 5, implementation: 0)
  #expect(rvSpeculationAdmission(commercialRocketNumber) == .unsupported(.unknownModel))
}

@Test func rvAdmissionOfNonCommercialImplementationsFollowsTheirArchitecture() {
  func open(_ architecture: UInt64, _ implementation: UInt64 = 0) -> RvSpeculationAdmission {
    rvSpeculationAdmission(
      RvMachineIdentity(vendor: 0, architecture: architecture, implementation: implementation))
  }
  // Out-of-order models with trainable indirect targets cannot be mitigated,
  // whatever their revision.
  #expect(open(2) == .unsupported(.trainableIndirectTargets))
  #expect(open(25, 3) == .unsupported(.trainableIndirectTargets))
  // Every other one is mitigated, and with a form that overwrites both
  // predictors: in-order cores, simulators,
  for architecture: UInt64 in [1, 5] {
    guard case .mitigated(let control) = open(architecture, 0x2020_0101) else {
      Issue.record("vendor-zero model \(architecture) refused")
      continue
    }
    #expect(control.branchHistoryIterations != 0 && control.returnStackDepth != 0)
  }
  // and an emulator reporting zero or its own version.
  #expect(open(0) == .mitigated(.unidentified))
  #expect(open(0x0008_0200, 0x0008_0200) == .mitigated(.unidentified))
}

@Test func rvModelTableRowsAreAllReachable() {
  // A row shadowed by an earlier one could never apply: every row is the
  // first match for the identity it describes.
  var index = 0
  while let model = RvSpeculationModelTable.model(at: index) {
    let identity = RvMachineIdentity(
      vendor: model.vendor, architecture: model.architecture ?? 0x7fff_0000, implementation: 0)
    #expect(RvSpeculationModelTable.lookup(identity) == model)
    index += 1
  }
  #expect(index == RvSpeculationModelTable.count)
  #expect(RvSpeculationModelTable.model(at: -1) == nil)
}

@Test func rvControlBlockStartsOverMitigatedAndTakesTheAdmittedWord() {
  let count = Rv64PerCPULayout.minimumSize / 8
  let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
  defer { words.deallocate() }
  words.initialize(repeating: 0)
  let top: UInt64 = 0xffff_8000_0010_0000
  let ssp: UInt64 = 0xffff_8000_0020_0000
  #expect(initializeRv64PerCPUControlBlock(words, exceptionStackTop: top, kernelSSP: ssp))
  #expect(words[Rv64PerCPULayout.speculation / 8] == RvEntrySpeculationControl.unidentified.rawValue)

  #expect(publishRv64EntrySpeculation(words, .none))
  #expect(words[Rv64PerCPULayout.speculation / 8] == 0)
  // Nothing else in the block moved.
  #expect(words[Rv64PerCPULayout.exceptionStackTop / 8] == top)
  #expect(words[Rv64PerCPULayout.kernelSSP / 8] == ssp)

  let short = UnsafeMutableBufferPointer<UInt64>(rebasing: words[0..<(count - 1)])
  #expect(!publishRv64EntrySpeculation(short, .unidentified))
  #expect(words[Rv64PerCPULayout.speculation / 8] == 0)

  let chosen = RvEntrySpeculationControl.overwrite(branchHistoryIterations: 24, returnStackDepth: 16)!
  #expect(initializeRv64PerCPUControlBlock(
    words, exceptionStackTop: top, kernelSSP: ssp, speculation: chosen))
  #expect(words[Rv64PerCPULayout.speculation / 8] == chosen.rawValue)
}
