import Foundation
import TarwinArchAarch64
import Testing

@Test func processPredictionBarrierIsRequiredOnlyAcrossDistinctValidJobs() {
  #expect(!armProcessPredictionBarrierRequired(fromJob: 42, toJob: 42))
  #expect(armProcessPredictionBarrierRequired(fromJob: 42, toJob: 43))
  #expect(armProcessPredictionBarrierRequired(fromJob: 1, toJob: UInt64.max))
}

@Test func processPredictionBarrierFailsClosedForUnknownJobIdentity() {
  #expect(armProcessPredictionBarrierRequired(fromJob: 0, toJob: 0))
  #expect(armProcessPredictionBarrierRequired(fromJob: 0, toJob: 42))
  #expect(armProcessPredictionBarrierRequired(fromJob: 42, toJob: 0))
}

private func midr(_ implementer: UInt64, _ part: UInt64, variant: UInt64 = 1, revision: UInt64 = 2)
  -> UInt64
{
  implementer << 24 | variant << 20 | 0xf << 16 | part << 4 | revision
}
private let csv2_1csv3: UInt64 = 1 << 56 | 1 << 60

@Test func entryMitigationPrefersArchitecturalEvidenceThenTableThenFirmware() {
  let x2 = midr(0x41, 0xd48)
  // CSV2_3 and ECBHB make even a listed core unexposed.
  #expect(
    armSpeculationAdmission(
      midr: x2, pfr0: 3 << 56 | 1 << 60, mmfr1: 0, isar2: 0, firmware: .required)
      == .mitigated(.none))
  #expect(
    armSpeculationAdmission(
      midr: x2, pfr0: csv2_1csv3, mmfr1: 1 << 40, isar2: 0, firmware: .required)
      == .mitigated(.none))
  // FEAT_CLRBHB precedes the loop.
  #expect(
    armSpeculationAdmission(
      midr: x2, pfr0: csv2_1csv3, mmfr1: 0, isar2: 1 << 28, firmware: .required)
      == .mitigated(.clearInstruction))
  // Table rows match every variant and revision and precede firmware.
  for (part, k): (UInt64, UInt16) in [
    (0xd48, 32), (0xd47, 32), (0xd49, 32), (0xd4d, 38), (0xd81, 38), (0xd4e, 132), (0xd4f, 132),
    (0xd0b, 24), (0xd08, 8),
  ] {
    let admission = armSpeculationAdmission(
      midr: midr(0x41, part, variant: 0, revision: 0), pfr0: csv2_1csv3, mmfr1: 0, isar2: 0,
      firmware: .required)
    #expect(admission == .mitigated(ArmEntrySpeculationControl.branchLoop(iterations: k)!))
  }
  #expect(
    armSpeculationAdmission(
      midr: midr(0xc0, 0xac3), pfr0: csv2_1csv3, mmfr1: 0, isar2: 0, firmware: .notSupported)
      == .mitigated(ArmEntrySpeculationControl.branchLoop(iterations: 11)!))
  // In-order cores are recorded as unexposed.
  #expect(
    armSpeculationAdmission(
      midr: midr(0x41, 0xd46), pfr0: csv2_1csv3, mmfr1: 0, isar2: 0, firmware: .notSupported)
      == .mitigated(.none))
  // The same part number from another implementer is not the listed model.
  #expect(
    armSpeculationAdmission(
      midr: midr(0x51, 0xd48), pfr0: csv2_1csv3, mmfr1: 0, isar2: 0, firmware: .required)
      == .mitigated(.firmwareWorkaround3))
}

@Test func entryMitigationFailsClosedForUnknownOrUnmitigableCPUs() {
  let unknown = midr(0x41, 0xfff)
  #expect(
    armSpeculationAdmission(
      midr: unknown, pfr0: csv2_1csv3, mmfr1: 0, isar2: 0, firmware: .notSupported)
      == .unsupported(.unknownBranchHistoryExposure))
  #expect(
    armSpeculationAdmission(
      midr: unknown, pfr0: 3 << 56, mmfr1: 0, isar2: 0, firmware: .required)
      == .unsupported(.speculativeFaultedLoads))
  #expect(
    armSpeculationAdmission(
      midr: unknown, pfr0: 1 << 60, mmfr1: 1 << 40, isar2: 1 << 28, firmware: .required)
      == .unsupported(.crossContextBranchTargets))
}

@Test func entryControlWordMatchesTheAssemblyEncoding() {
  #expect(ArmEntrySpeculationControl.none.rawValue == 0)
  #expect(ArmEntrySpeculationControl.clearInstruction.rawValue == 1)
  #expect(ArmEntrySpeculationControl.firmwareWorkaround3.rawValue == 3)
  #expect(ArmEntrySpeculationControl.branchLoop(iterations: 0) == nil)
  let loop = ArmEntrySpeculationControl.branchLoop(iterations: 132)!
  #expect(loop.rawValue == 2 | 132 << 8)
  #expect(loop.loopIterations == 132)
  #expect(ArmEntrySpeculationControl.none.loopIterations == nil)
  #expect(ArmEntrySpeculationControl.branchLoop(iterations: .max)!.rawValue >> 24 == 0)
}

@Test func speculationTableRowsAreUniqueAndComplete() {
  var seen: [UInt32] = []
  for index in 0..<ArmSpeculationModelTable.count {
    let model = ArmSpeculationModelTable.model(at: index)!
    let key = UInt32(model.implementer) << 16 | UInt32(model.part)
    #expect(!seen.contains(key))
    seen.append(key)
    #expect(model.part <= 0xfff)
  }
  #expect(ArmSpeculationModelTable.model(at: ArmSpeculationModelTable.count) == nil)
  #expect(ArmSpeculationModelTable.count == 23)
}

@Test func firmwareWorkaroundEvidenceDecodesTheSignedFeatureResult() {
  #expect(ArmSpeculationFirmwareCall.answer(featuresResult: 0) == .required)
  #expect(ArmSpeculationFirmwareCall.answer(featuresResult: 1) == .unaffected)
  #expect(ArmSpeculationFirmwareCall.answer(featuresResult: 0xffff_ffff) == .notSupported)
  #expect(ArmSpeculationFirmwareCall.answer(featuresResult: 2) == .notSupported)
  // Only the low 32 bits are the SMC32 result.
  #expect(ArmSpeculationFirmwareCall.answer(featuresResult: 0xdead_0000_0000_0000) == .required)
  #expect(ArmSpeculationFirmwareCall.workaround3 == 0x8000_3fff)
  #expect(
    armSpeculationAdmission(
      midr: 0x41 << 24 | 0xfff << 4, pfr0: 1 << 56 | 1 << 60, mmfr1: 0, isar2: 0,
      firmware: .unaffected) == .mitigated(.none))
}

@Test func entryControlWordAgreesWithTheAssemblyHeader() throws {
  let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let layout = try String(
    contentsOf: packageRoot.appendingPathComponent(
      "Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"), encoding: .utf8)
  #expect(layout.contains(".equ TARWIN_PERCPU_SPECULATION, \(ArmPerCPUExceptionLayout.speculation)"))
  #expect(layout.contains(".equ TARWIN_PERCPU_CONTROL_SIZE, \(ArmPerCPUExceptionLayout.minimumSize)"))
  #expect(
    layout.contains(
      ".equ TARWIN_SPECULATION_NONE, \(ArmEntrySpeculationControl.none.rawValue)"))
  #expect(
    layout.contains(
      ".equ TARWIN_SPECULATION_CLEAR_INSTRUCTION, \(ArmEntrySpeculationControl.clearInstruction.rawValue)"
    ))
  #expect(
    layout.contains(
      ".equ TARWIN_SPECULATION_BRANCH_LOOP, \(ArmEntrySpeculationControl.branchLoop(iterations: 1)!.rawValue & 0xff)"
    ))
  #expect(
    layout.contains(
      ".equ TARWIN_SPECULATION_FIRMWARE, \(ArmEntrySpeculationControl.firmwareWorkaround3.rawValue)"
    ))
}

/// Admission runs once per CPU at bring-up and on every hotplug; the table
/// walk is bounded by the fixed row count, so cost does not grow with the
/// number of CPUs already admitted.
@Test func speculationAdmissionScalesLinearlyInCPUsAdmitted() {
  let clock = ContinuousClock()
  var mitigated = 0
  let elapsed = clock.measure {
    for cpu in 0..<200_000 as Range<UInt64> {
      // Worst case: an unlisted model walks every row before firmware decides.
      let midr: UInt64 = 0x41 << 24 | (0xe00 + cpu & 0xff) << 4
      if case .mitigated = armSpeculationAdmission(
        midr: midr, pfr0: 1 << 56 | 1 << 60, mmfr1: 0, isar2: 0, firmware: .required)
      {
        mitigated += 1
      }
    }
  }
  #expect(mitigated == 200_000)
  print("speculation admission: 200000 worst-case lookups in \(elapsed)")
  #expect(elapsed < .seconds(5))
}
