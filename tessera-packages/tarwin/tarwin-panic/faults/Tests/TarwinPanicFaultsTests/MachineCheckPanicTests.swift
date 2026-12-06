import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinPanic
import Testing

@testable import TarwinPanicFaults

// Machine-check conversion is behavioral evidence preservation: once an
// architecture port has decided the error is fatal, the panic cause must carry
// the architectural syndrome without inventing missing location evidence.

@Suite struct X64MachineCheckPanicTests {
  private func status(valid: Bool = true, address: Bool = true, misc: Bool = true) -> UInt64 {
    (valid ? UInt64(1) << 63 : 0)
      | UInt64(1) << 61
      | (misc ? UInt64(1) << 59 : 0)
      | (address ? UInt64(1) << 58 : 0)
      | 0x8bad_f00d
  }

  @Test func aFatalValidRecordCarriesTheThreeArchitecturalRegisters() {
    let raw = status()
    let record = X64MachineCheckRecord(
      bank: 7, status: X64MCAStatus(rawValue: raw),
      address: 0x0000_003f_7000_4000, misc: 0x1122_3344_5566_7788)
    let cause = x64MachineCheckPanicCause(cpu: 5, outcome: .panic, record: record)
    #expect(
      cause
        == .uncorrectableMemoryError(
          cpu: 5, physicalAddress: 0x0000_003f_7000_4000,
          record: raw, detail: 0x1122_3344_5566_7788))
  }

  @Test func invalidLocationOrMiscellaneousEvidenceIsNotInvented() {
    let raw = status(address: false, misc: false)
    let record = X64MachineCheckRecord(
      bank: 2, status: X64MCAStatus(rawValue: raw),
      address: 0xdead_beef, misc: 0xfeed_face)
    let cause = x64MachineCheckPanicCause(cpu: 1, outcome: .panic, record: record)
    #expect(cause?.address == 0)
    #expect(cause?.subject == raw)
    #expect(cause?.detail == 0)
  }

  @Test func absentEvidenceAndSurvivableOutcomesDoNotBecomePanicCauses() {
    let missing = x64MachineCheckPanicCause(cpu: 1, outcome: .panic, record: nil)
    #expect(
      missing == .uncorrectableMemoryError(cpu: 1, physicalAddress: 0, record: 0, detail: 0))
    let invalid = X64MachineCheckRecord(
      bank: 0, status: X64MCAStatus(rawValue: 0), address: 1, misc: 2)
    #expect(
      x64MachineCheckPanicCause(cpu: 1, outcome: .panic, record: invalid)
        == .uncorrectableMemoryError(cpu: 1, physicalAddress: 0, record: 0, detail: 0))
    #expect(x64MachineCheckPanicCause(cpu: 1, outcome: .resume, record: nil) == nil)
    #expect(
      x64MachineCheckPanicCause(cpu: 1, outcome: .terminateInterruptedThread, record: nil) == nil)
    #expect(x64MachineCheckPanicCause(cpu: 1, outcome: .copyFixup(0x4000), record: nil) == nil)
  }
}

@Suite struct ArmMachineCheckPanicTests {
  private func record(
    index: UInt16 = 4, feature: UInt64 = 1, status: UInt64? = nil,
    address: UInt64? = nil
  ) -> ArmRASErrorRecord {
    ArmRASErrorRecord(
      index: index,
      feature: ArmRASErrorFeature(rawValue: feature),
      status: ArmRASErrorStatus(rawValue: status ?? (UInt64(1) << 30 | 0x0c)),
      address: ArmRASErrorAddress(
        rawValue: address ?? (UInt64(1) << 63 | 0x0000_00f0_1234_5000)))
  }

  @Test func aFatalNormalRecordCarriesAddressStatusIndexAndRecordKind() {
    let ras = record(index: 9, feature: 1)
    let cause = armMachineCheckPanicCause(
      cpu: 6, outcome: .panic, record: ras, exceptionSyndrome: 0xaaaa)
    let expectedDetail = UInt64(9) | UInt64(1) << 16 | UInt64(1) << 20
    #expect(
      cause
        == .uncorrectableMemoryError(
          cpu: 6, physicalAddress: 0x0000_00f0_1234_5000,
          record: UInt64(1) << 30 | 0x0c, detail: expectedDetail))
  }

  @Test func anUnusableRecordAddressIsNotReportedAsPhysicalEvidence() {
    // A correct physical address in the low bits is still unusable while the
    // record says it is not in the non-secure physical address space.
    let ras = record(address: 0x0000_00f0_1234_5000)
    let cause = armMachineCheckPanicCause(
      cpu: 0, outcome: .panic, record: ras, exceptionSyndrome: 0)
    #expect(cause?.address == 0)
    #expect(cause?.subject == UInt64(1) << 30 | 0x0c)
    #expect(cause?.detail == UInt64(4) | UInt64(1) << 16 | UInt64(1) << 20)
  }

  @Test func nonNormalOrAbsentRecordsKeepTheExceptionSyndromeInstead() {
    // ED=0, ERT=1 is continuation syndrome for another record, never a
    // primary memory-error record.
    let continuation = record(feature: 4)
    let cause = armMachineCheckPanicCause(
      cpu: 3, outcome: .panic, record: continuation, exceptionSyndrome: 0x9600_0010)
    #expect(
      cause
        == .uncorrectableMemoryError(
          cpu: 3, physicalAddress: 0, record: 0x9600_0010, detail: UInt64(1) << 21))
    #expect(
      armMachineCheckPanicCause(
        cpu: 3, outcome: .panic, record: nil, exceptionSyndrome: 0x9600_0010) == cause)
  }

  @Test func survivableOutcomesDoNotBecomePanicCauses() {
    #expect(
      armMachineCheckPanicCause(
        cpu: 3, outcome: .resume, record: record(), exceptionSyndrome: 1) == nil)
    #expect(
      armMachineCheckPanicCause(
        cpu: 3, outcome: .terminateInterruptedThread, record: record(), exceptionSyndrome: 1)
        == nil)
    #expect(
      armMachineCheckPanicCause(
        cpu: 3, outcome: .copyFixup(0x8000), record: record(), exceptionSyndrome: 1) == nil)
  }
}

@Suite struct RvMemoryErrorPanicTests {
  @Test func aFatalActionCarriesNormalizedEvidenceAndTheOpaquePlatformSyndrome() {
    let action = RvMemoryErrorAction(physicalPage: 0x10_0000, panic: true)
    let cause = rvMemoryErrorPanicCause(
      cpu: 2, action: action, severity: .uncorrected,
      physicalAddress: 0x0000_000f_0010_3456, granularityLog2: 12,
      physicalBits: 48, ownership: .kernel, platformSyndrome: 0xc001_d00d_5eed_0001)
    let normalized = UInt64(RvMemoryErrorSeverity.uncorrected.rawValue)
      | UInt64(RvMemoryErrorOwnership.kernel.rawValue) << 2
      | UInt64(12) << 8
      | UInt64(48) << 16
      | UInt64(1) << 24
    #expect(
      cause
        == .uncorrectableMemoryError(
          cpu: 2, physicalAddress: 0x0000_000f_0010_3456,
          record: normalized, detail: 0xc001_d00d_5eed_0001))
  }

  @Test func absentPhysicalEvidenceIsMarkedInTheNormalizedWord() throws {
    let action = RvMemoryErrorAction(physicalPage: nil, panic: true)
    let cause = try #require(
      rvMemoryErrorPanicCause(
        cpu: 0, action: action, severity: .uncorrected,
        physicalAddress: nil, granularityLog2: 0,
        physicalBits: 0, ownership: .unknown, platformSyndrome: 0x99))
    #expect(cause.address == 0)
    #expect((cause.subject & (UInt64(1) << 24)) == 0)
    #expect(cause.detail == 0x99)
  }

  @Test func containableCorrectedAndDiagnosticActionsDoNotPanic() {
    for action in [
      RvMemoryErrorAction(physicalPage: 0x1000, retirePage: true, terminateUserMappings: true),
      RvMemoryErrorAction(physicalPage: 0x1000, countCorrected: true),
      RvMemoryErrorAction(physicalPage: nil, diagnosticOnly: true),
    ] {
      #expect(
        rvMemoryErrorPanicCause(
          cpu: 0, action: action, severity: .corrected,
          physicalAddress: 0x1000, granularityLog2: 12,
          physicalBits: 48, ownership: .userOnly, platformSyndrome: 0) == nil)
    }
  }
}
