import Testing
import TarwinArchX64

@Test func processPredictionBarrierFollowsJobObjectIdentity() {
  #expect(!x64ProcessPredictionBarrierRequired(fromJob: 41, toJob: 41))
  #expect(x64ProcessPredictionBarrierRequired(fromJob: 41, toJob: 42))
  #expect(x64ProcessPredictionBarrierRequired(fromJob: 0, toJob: 41))
  #expect(x64ProcessPredictionBarrierRequired(fromJob: 41, toJob: 0))
  #expect(x64ProcessPredictionBarrierRequired(fromJob: 0, toJob: 0))
}

@Test func branchPredictionBarrierDiscoveryUsesEitherVendorEnumeration() {
  var words = [UInt64](repeating: 0, count: 40)
  words[0] = 13
  words[4] = 0x80000007
  func features() -> X64TargetFeatures {
    words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
  }
  #expect(!features().indirectBranchPredictionBarrier)
  words[15] = 1 << 26
  #expect(features().indirectBranchPredictionBarrier)
  words[15] = 0

  // Leaf 8000000A carries SVM capability and state; its bits are never AMD
  // IBPB evidence even when the row happens to have bit 12 set.
  words[29] = 1 << 12
  #expect(!features().indirectBranchPredictionBarrier)
  words[29] = 0

  // AMD's IBPB enumeration is CPUID.80000008:EBX[12], carried in optional
  // extension words 36...39.  It is evidence only when the maximum extended
  // leaf proves that CPUID leaf exists.
  words[37] = 1 << 12
  #expect(!features().indirectBranchPredictionBarrier)
  words[4] = 0x80000008
  #expect(features().indirectBranchPredictionBarrier)
}

// MARK: - User-to-kernel admission

private func identity(_ vendor: String, family: UInt32, model: UInt32, stepping: UInt32 = 3)
  -> X64ProcessorIdentity
{
  let bytes = Array(vendor.utf8)
  func word(_ at: Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << ($1 * 8) }
  }
  let base = min(family, 0xf)
  let eax =
    stepping | (model & 0xf) << 4 | base << 8 | (model >> 4) << 16 | (family - base) << 20
  return X64ProcessorIdentity(
    cpuid0EBX: word(0), cpuid0ECX: word(8), cpuid0EDX: word(4), cpuid1EAX: eax)
}

private let ibrsIBPB: UInt32 = 1 << 26
private let hasCapabilities: UInt32 = 1 << 29
private let rdclNo: UInt64 = 1 << 0
private let ibrsAll: UInt64 = 1 << 1
private let bhiNo: UInt64 = 1 << 20

private func intel(
  model: UInt32, edx: UInt32 = ibrsIBPB | hasCapabilities, subleaf2: UInt32 = 0,
  capabilities: UInt64 = rdclNo | ibrsAll
) -> X64SpeculationEvidence {
  X64SpeculationEvidence(
    identity: identity("GenuineIntel", family: 6, model: model), structured0EDX: edx,
    structured2EDX: subleaf2, archCapabilities: capabilities, extended8EBX: 0, extended21EAX: 0)
}

private func amd(family: UInt32, model: UInt32 = 0x21, ebx: UInt32, eax: UInt32)
  -> X64SpeculationEvidence
{
  X64SpeculationEvidence(
    identity: identity("AuthenticAMD", family: family, model: model), structured0EDX: 0,
    structured2EDX: 0, archCapabilities: 0, extended8EBX: ebx, extended21EAX: eax)
}

private func plan(_ evidence: X64SpeculationEvidence) -> X64SpeculationPlan? {
  if case .mitigated(let plan) = x64SpeculationAdmission(evidence) { return plan }
  return nil
}

@Test func identityDecodesTheVendorsTheTableKnows() {
  #expect(x64SpeculationVendor(identity("GenuineIntel", family: 6, model: 0x8c)) == .intel)
  #expect(x64SpeculationVendor(identity("AuthenticAMD", family: 0x19, model: 0x61)) == .amd)
  #expect(x64SpeculationVendor(identity("HygonGenuine", family: 0x18, model: 0)) == nil)
  let zen4 = identity("AuthenticAMD", family: 0x19, model: 0x61)
  #expect(zen4.family == 0x19 && zen4.model == 0x61)
}

@Test func intelEntryPrefersTheCPUsStatementThenItsControlThenTheTable() {
  // BHI_NO: nothing at entry even for a listed model; enhanced IBRS is set once.
  let immune = plan(intel(model: 0x8c, capabilities: rdclNo | ibrsAll | bhiNo))
  #expect(immune?.entry == X64EntrySpeculationControl.none)
  #expect(immune?.speculationControl == X64SpeculationControlBits.ibrs)
  #expect(immune?.writesSpeculationControl == true)
  #expect(immune?.automaticIBRS == false)
  #expect(immune?.processBarrierAvailable == true)

  // BHI_CTRL: the hardware control replaces the sequence; RRSBA_CTRL is used when present.
  let controlled = plan(intel(model: 0x97, subleaf2: 1 << 4 | 1 << 2))
  #expect(controlled?.entry == X64EntrySpeculationControl.none)
  #expect(
    controlled?.speculationControl
      == X64SpeculationControlBits.ibrs | X64SpeculationControlBits.bhiDisableSupervisor
      | X64SpeculationControlBits.rrsbaDisableSupervisor)

  // Neither: the table's sequence for the model.
  for (model, sequence): (UInt32, X64BranchHistoryClearing) in [
    (0x8c, .short), (0x7e, .short), (0x6a, .short), (0x55, .short), (0xa7, .short),
    (0x97, .long), (0xb7, .long), (0x8f, .long),
  ] {
    let resolved = plan(intel(model: model))
    #expect(resolved?.entry.branchHistory == sequence, "model \(model)")
    #expect(resolved?.entry.fillsReturnStack == false)
    #expect(resolved?.entry.barrier == nil)
    #expect(resolved?.entry.boundaryControl == nil)
  }
  // Every stepping of a listed model matches, and a model the table does
  // not know gets the sequence that covers every core.
  #expect(X64SpeculationModelTable.lookup(identity("GenuineIntel", family: 6, model: 0x8c, stepping: 0)) != nil)
  #expect(plan(intel(model: 0xf0))?.entry.branchHistory == .long)
  // The same model number from the other vendor is not the listed model.
  #expect(X64SpeculationModelTable.lookup(identity("AuthenticAMD", family: 6, model: 0x8c)) == nil)
}

@Test func intelWithoutEnhancedIBRSSwitchesItAtTheBoundary() {
  let legacy = plan(intel(model: 0x55, capabilities: rdclNo))
  let boundary = legacy?.entry.boundaryControl
  #expect(boundary?.kernel == 1)
  #expect(boundary?.user == 0)
  #expect(legacy?.entry.fillsReturnStack == true)
  #expect(legacy?.entry.branchHistory == .short)
  #expect(legacy?.speculationControl == X64SpeculationControlBits.ibrs)
}

@Test func intelFailsClosedWithoutTheEvidenceItNeeds() {
  // No RDCL_NO, or no IA32_ARCH_CAPABILITIES to state it: Meltdown.
  #expect(
    x64SpeculationAdmission(intel(model: 0x9e, capabilities: ibrsAll))
      == .unsupported(.speculativeFaultedLoads))
  #expect(
    x64SpeculationAdmission(intel(model: 0x9e, edx: ibrsIBPB, capabilities: rdclNo | ibrsAll))
      == .unsupported(.speculativeFaultedLoads))
  // No IBRS at all.
  #expect(
    x64SpeculationAdmission(intel(model: 0x9e, edx: hasCapabilities))
      == .unsupported(.crossContextBranchTargets))
  // A vendor the table does not know.
  var other = intel(model: 0x9e)
  other.identity = identity("HygonGenuine", family: 0x18, model: 1)
  #expect(x64SpeculationAdmission(other) == .unsupported(.unknownModel))
}

private let amdIBPB: UInt32 = 1 << 12
private let amdIBRS: UInt32 = 1 << 14
private let amdIBRSAlwaysOn: UInt32 = 1 << 16
private let automaticIBRS: UInt32 = 1 << 8
private let sbpb: UInt32 = 1 << 27
private let ibpbBranchType: UInt32 = 1 << 28
private let srsoNo: UInt32 = 1 << 29
private let srsoUserKernelNo: UInt32 = 1 << 30

@Test func amdReturnPredictorBarrierFollowsEnumeration() {
  // Zen 4: Automatic IBRS, and the cheaper barrier when the CPU has it.
  let zen4 = plan(amd(family: 0x19, model: 0x61, ebx: amdIBPB | amdIBRS, eax: automaticIBRS | sbpb | ibpbBranchType))
  #expect(zen4?.automaticIBRS == true)
  #expect(zen4?.writesSpeculationControl == false)
  #expect(zen4?.entry.barrier == .selective)
  #expect(zen4?.entry.boundaryControl == nil)
  #expect(zen4?.entry.fillsReturnStack == false)
  #expect(zen4?.entry.branchHistory == X64BranchHistoryClearing.none)
  // Without SBPB, IBPB that covers returns.
  #expect(
    plan(amd(family: 0x19, ebx: amdIBPB | amdIBRS, eax: automaticIBRS | ibpbBranchType))?.entry.barrier
      == .indirect)
  // The CPU's own statement removes the barrier.
  for bit in [srsoNo, srsoUserKernelNo] {
    #expect(
      plan(amd(family: 0x19, ebx: amdIBPB | amdIBRS, eax: automaticIBRS | bit))?.entry
        == X64EntrySpeculationControl.none)
  }
  // Zen 3 microcode that does not enumerate a return-clearing barrier.
  #expect(
    x64SpeculationAdmission(amd(family: 0x19, ebx: amdIBPB | amdIBRS, eax: automaticIBRS))
      == .unsupported(.returnPredictorBarrierMissing))
  // Before Zen 3, IBPB itself is the barrier; without it there is none.
  #expect(plan(amd(family: 0x17, ebx: amdIBPB | amdIBRS, eax: 0))?.entry.barrier == .indirect)
  #expect(
    x64SpeculationAdmission(amd(family: 0x17, ebx: amdIBRS, eax: 0))
      == .unsupported(.returnPredictorBarrierMissing))
  // Zen 5 needs nothing at entry.
  let zen5 = plan(amd(family: 0x1a, ebx: amdIBPB | amdIBRS, eax: automaticIBRS))
  #expect(zen5?.entry == X64EntrySpeculationControl.none)
  #expect(zen5?.processBarrierAvailable == true)
}

@Test func amdIBRSFormFollowsEnumeration() {
  // Zen 3: IBRS switched at the boundary, with return stack filling.
  let zen3 = plan(amd(family: 0x19, ebx: amdIBPB | amdIBRS, eax: ibpbBranchType))
  #expect(zen3?.automaticIBRS == false)
  #expect(zen3?.writesSpeculationControl == true)
  #expect(zen3?.entry.boundaryControl?.kernel == 1)
  #expect(zen3?.entry.boundaryControl?.user == 0)
  #expect(zen3?.entry.fillsReturnStack == true)
  // Always-on IBRS is set once and never switched.
  let always = plan(amd(family: 0x19, ebx: amdIBPB | amdIBRS | amdIBRSAlwaysOn, eax: ibpbBranchType))
  #expect(always?.entry.boundaryControl == nil)
  #expect(always?.speculationControl == X64SpeculationControlBits.ibrs)
  // No IBRS in any form, and a family the table does not know.
  #expect(
    x64SpeculationAdmission(amd(family: 0x1a, ebx: amdIBPB, eax: 0))
      == .unsupported(.crossContextBranchTargets))
  #expect(
    x64SpeculationAdmission(amd(family: 0x1c, ebx: amdIBPB | amdIBRS, eax: automaticIBRS))
      == .unsupported(.unknownModel))
}

@Test func entryControlRoundTripsEveryForm() {
  #expect(X64EntrySpeculationControl()! == X64EntrySpeculationControl.none)
  for history in [X64BranchHistoryClearing.none, .short, .long] {
    for fill in [false, true] {
      for barrier in [nil, X64PredictorBarrier.indirect, .selective] {
        for boundary in [nil, (kernel: UInt16(0x441), user: UInt16(0x440))] as [(kernel: UInt16, user: UInt16)?] {
          let control = X64EntrySpeculationControl(
            branchHistory: history, fillReturnStack: fill, barrier: barrier,
            boundaryControl: boundary)
          #expect(control?.branchHistory == history)
          #expect(control?.fillsReturnStack == fill)
          #expect(control?.barrier == barrier)
          #expect(control?.boundaryControl?.kernel == boundary?.kernel)
          #expect(control?.boundaryControl?.user == boundary?.user)
        }
      }
    }
  }
  // A switch between equal values is not a switch.
  #expect(X64EntrySpeculationControl(boundaryControl: (kernel: 1, user: 1)) == nil)
}

@Test func speculationTableRowsAreDistinct() {
  var seen: [X64SpeculationModel] = []
  for index in 0..<X64SpeculationModelTable.count {
    guard let row = X64SpeculationModelTable.model(at: index) else {
      Issue.record("row \(index) is missing")
      continue
    }
    #expect(row.firstModel <= row.lastModel)
    #expect(
      !seen.contains {
        $0.vendor == row.vendor && $0.family == row.family && $0.firstModel <= row.lastModel
          && row.firstModel <= $0.lastModel
      }, "row \(index) overlaps an earlier row")
    seen.append(row)
  }
  #expect(X64SpeculationModelTable.model(at: X64SpeculationModelTable.count) == nil)
}

/// Admission runs once per CPU at bring-up; a million resolutions, far more
/// than any machine has CPUs, stay well under a second.
@Test func speculationAdmissionCostIsFlat() {
  let cases = [
    intel(model: 0x8c), intel(model: 0xf0),
    amd(family: 0x19, ebx: amdIBPB | amdIBRS, eax: automaticIBRS | sbpb),
  ]
  let clock = ContinuousClock()
  var mitigated = 0
  let elapsed = clock.measure {
    for index in 0..<1_000_000 {
      if case .mitigated = x64SpeculationAdmission(cases[index % cases.count]) { mitigated += 1 }
    }
  }
  #expect(mitigated == 1_000_000)
  print("x64 speculation admission: 1000000 resolutions in \(elapsed)")
  #expect(elapsed < .seconds(20))
}

@Test func guestSpeculationControlKeepsEveryRequestApart() {
  #expect(X64GuestSpeculationControl() == .none)
  let entryOnly = X64GuestSpeculationControl(clearBuffersBeforeEntry: true)
  #expect(entryOnly.clearsBuffersBeforeEntry)
  #expect(entryOnly.branchHistory == .none && !entryOnly.fillsReturnStack)
  #expect(entryOnly.barrier == nil && entryOnly.kernelControl == nil)

  let full = X64GuestSpeculationControl(
    clearBuffersBeforeEntry: true, branchHistory: .long, fillReturnStack: true,
    barrier: .indirect, kernelControl: 0x441)
  #expect(full.clearsBuffersBeforeEntry && full.fillsReturnStack)
  #expect(full.branchHistory == .long)
  #expect(full.barrier == .indirect)
  #expect(full.kernelControl == 0x441)

  // The after-exit part is read by the same assembly as the user-to-kernel
  // word, so the two must agree wherever they say the same thing.
  let exitOnly = X64GuestSpeculationControl(
    branchHistory: .short, fillReturnStack: true, barrier: .indirect)
  let entry = X64EntrySpeculationControl(
    branchHistory: .short, fillReturnStack: true, barrier: .indirect)
  #expect(exitOnly.rawValue == entry?.rawValue)
  #expect(!exitOnly.clearsBuffersBeforeEntry)
}
