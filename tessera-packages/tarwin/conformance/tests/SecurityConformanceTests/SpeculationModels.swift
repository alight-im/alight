import TarwinArchAarch64
import TarwinArchX64
import TarwinSecurity
import Testing

// Section 25.8 keeps one table of CPU models and their mitigations. It is
// held in two halves: the security package says which mitigation classes a
// model requires, and each architecture package says how its entry path
// carries them out on that model. These tests hold the halves together: a
// CPU the architecture half can mitigate must have a class decision, or the
// kernel would refuse a machine it knows how to protect.

private let running: UInt32 = 2611

@Test func securityEveryArmModelTheEntryPathMitigatesHasAClassDecision() {
  let table = seedMitigationTable(train: running)
  for index in 0..<ArmSpeculationModelTable.count {
    guard let model = ArmSpeculationModelTable.model(at: index) else {
      Issue.record("aarch64 model table has no row \(index)")
      continue
    }
    // Every variant and revision of the part is covered, as in the
    // architecture half.
    for (variant, revision) in [(UInt8(0), UInt8(0)), (3, 1), (15, 15)] {
      let decision = table.model(
        for: .aarch64(
          implementer: model.implementer, part: model.part, variant: variant, revision: revision),
        runningTrain: running)
      #expect(
        decision != nil,
        "implementer \(model.implementer) part \(model.part) is mitigated at entry but unknown to the class table")
      #expect(decision?.required.contains(.branchHistoryClearOnEntry) == true)
    }
  }
}

@Test func securityEveryX64ModelTheEntryPathMitigatesHasAClassDecision() {
  let table = seedMitigationTable(train: running)
  for index in 0..<X64SpeculationModelTable.count {
    guard let model = X64SpeculationModelTable.model(at: index) else {
      Issue.record("x64 model table has no row \(index)")
      continue
    }
    let vendor = model.vendor == .intel ? x64VendorIntel : x64VendorAMD
    for number in [model.firstModel, model.lastModel] {
      let decision = table.model(
        for: .x64(vendor: vendor, family: model.family, model: number, stepping: 0),
        runningTrain: running)
      #expect(
        decision != nil,
        "family \(model.family) model \(number) is mitigated at entry but unknown to the class table")
      // A model whose returns can be trained from user mode needs the return
      // predictions overwritten or barred; one that needs a branch-history
      // sequence needs the clearing class.
      if model.trainableReturns {
        #expect(decision?.required.contains(.returnStackFill) == true)
      }
      if model.branchHistory != .none {
        #expect(decision?.required.contains(.branchHistoryClearOnEntry) == true)
      }
      #expect(decision?.required.contains(.processPredictorBarrier) == true)
    }
  }
}

@Test func securityAModelNeitherHalfKnowsIsRefusedByBoth() {
  let table = seedMitigationTable(train: running)
  // An Arm-implementer part number no row names, with no architectural
  // immunity and no firmware answer.
  let midr: UInt64 = 0x41 << 24 | 0xf << 16 | 0x999 << 4
  #expect(ArmSpeculationModelTable.lookup(midr: midr) == nil)
  #expect(
    table.model(for: .aarch64(implementer: 0x41, part: 0x999, variant: 0, revision: 0)) == nil)
}
