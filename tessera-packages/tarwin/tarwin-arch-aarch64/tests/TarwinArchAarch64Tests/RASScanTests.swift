import Foundation
import TarwinArchAarch64
import Testing

private struct ScanEntry {
  var feature: UInt64 = 1
  var status: UInt64
  var address: UInt64 = 0
  var selectionFails = false
  var acknowledgementSucceeds = true
  var changingStatuses: [UInt64] = []
}

private final class ScanLog {
  var acknowledgements = 0
}

private struct FakeRASBank: ArmRASErrorRegisterBank {
  var entries: [ScanEntry]
  let log = ScanLog()
  var selected: UInt16 = .max
  var selections: [UInt16] = []
  var acknowledgements: [UInt64] = []
  var reads: [UInt16] = []

  mutating func errorRecordCount() -> UInt16 { UInt16(entries.count) }

  mutating func selectErrorRecord(_ index: UInt16) -> Bool {
    selections.append(index)
    guard index < entries.count, !entries[Int(index)].selectionFails else { return false }
    selected = index
    return true
  }

  mutating func readSelectedErrorRecord() -> (
    feature: ArmRASErrorFeature, status: ArmRASErrorStatus, address: ArmRASErrorAddress
  ) {
    let entry = entries[Int(selected)]
    reads.append(selected)
    let status: UInt64
    if !entry.changingStatuses.isEmpty {
      status = entry.changingStatuses[reads.count % entry.changingStatuses.count]
    } else {
      status = entry.status
    }
    return (
      ArmRASErrorFeature(rawValue: entry.feature),
      ArmRASErrorStatus(rawValue: status),
      ArmRASErrorAddress(rawValue: entry.address))
  }

  mutating func acknowledgeSelectedErrorRecord(_ status: ArmRASErrorStatus) -> Bool {
    acknowledgements.append(status.acknowledgmentValue())
    log.acknowledgements += 1
    let entry = entries[Int(selected)]
    guard entry.acknowledgementSucceeds else { return false }
    entries[Int(selected)].status = 0
    entries[Int(selected)].changingStatuses = []
    return true
  }
}

private let validCorrectedOverflow: UInt64 = (UInt64(1) << 30) | (UInt64(1) << 27)
  | (UInt64(2) << 24)
private let validUncorrected: UInt64 = (UInt64(1) << 31) | (UInt64(1) << 30)
  | (UInt64(1) << 29) | (UInt64(3) << 20)

@Test func rasRecordReadRequiresStableSyndromeAcrossTheAddressReadback() {
  let address = (UInt64(1) << 63) | 0x1_8000
  var bank = FakeRASBank(entries: [ScanEntry(status: validCorrectedOverflow, address: address)])
  let read = armReadRASErrorRecord(0, registers: &bank)
  guard case .record(let record) = read else {
    Issue.record("stable valid RAS record did not decode")
    return
  }
  #expect(record.index == 0)
  #expect(record.feature.kind == .normalFirst)
  #expect(record.status.valid)
  #expect(record.address.usableNonSecurePhysicalAddress == 0x1_8000)
  #expect(bank.reads == [0, 0])
  #expect(armReadRASErrorRecord(1, registers: &bank) == .selectionFailed)
}

@Test func rasRecordReadBoundsChangingSyndromeAndClaimsNoRecord() {
  var bank = FakeRASBank(entries: [
    ScanEntry(
      status: validCorrectedOverflow,
      changingStatuses: [validCorrectedOverflow, validCorrectedOverflow | 1, validCorrectedOverflow | 2])
  ])
  #expect(armReadRASErrorRecord(0, registers: &bank) == .unstable)
  #expect(bank.reads.count == 4)
}

@Test func rasAcknowledgementRechecksTheExactStatusBeforeWriting() {
  var bank = FakeRASBank(entries: [ScanEntry(status: validCorrectedOverflow)])
  guard case .record(let record) = armReadRASErrorRecord(0, registers: &bank) else {
    Issue.record("stable valid RAS record did not decode")
    return
  }
  #expect(armAcknowledgeRASErrorRecord(record, registers: &bank))
  #expect(bank.acknowledgements == [record.status.acknowledgmentValue()])
  #expect(armReadRASErrorRecord(0, registers: &bank) == .empty)

  var changed = FakeRASBank(entries: [ScanEntry(status: validUncorrected)])
  #expect(!armAcknowledgeRASErrorRecord(record, registers: &changed))
  #expect(changed.acknowledgements.isEmpty)
}

@Test func rasScanObservesBeforeAcknowledgingAndReportsOverflowEvidence() {
  var bank = FakeRASBank(entries: [
    ScanEntry(status: 0),
    ScanEntry(status: validCorrectedOverflow),
    ScanEntry(status: 0),
    ScanEntry(feature: 1 << 2, status: validUncorrected),
  ])
  var observed: [ArmRASErrorRecord] = []
  var acknowledgementsAtObservation: [Int] = []
  let log = bank.log
  let report = armScanRASErrorRecords(registers: &bank) { record in
    observed.append(record)
    acknowledgementsAtObservation.append(log.acknowledgements)
  }
  #expect(report.complete)
  #expect(report.implementedRecords == 4)
  #expect(report.examinedRecords == 4)
  #expect(report.validRecords == 2)
  #expect(report.acknowledgedRecords == 2)
  #expect(report.overflowingRecords == 1)
  #expect(report.lostErrorEvidence)
  #expect(observed.map(\.index) == [1, 3])
  #expect(observed[1].feature.kind == .continuation)
  // No acknowledgement had happened when either observation ran.
  #expect(acknowledgementsAtObservation == [0, 1])
  #expect(bank.entries.allSatisfy { $0.status == 0 })
  #expect(bank.acknowledgements.count == 2)
}

@Test func rasScanStopsAtInconsistentSelectionRatherThanClaimingCompleteness() {
  var bank = FakeRASBank(entries: [
    ScanEntry(status: validCorrectedOverflow),
    ScanEntry(status: validCorrectedOverflow, selectionFails: true),
    ScanEntry(status: validCorrectedOverflow),
  ])
  var observed = 0
  let report = armScanRASErrorRecords(registers: &bank) { _ in observed += 1 }
  #expect(!report.complete)
  #expect(report.incomplete == .selectionFailed(1))
  #expect(report.examinedRecords == 1)
  #expect(report.validRecords == 1)
  #expect(observed == 1)
}

@Test func rasScanStopsAtUnstableReadOrUnstableAcknowledgement() {
  var unstableRead = FakeRASBank(entries: [
    ScanEntry(status: validCorrectedOverflow, changingStatuses: [validCorrectedOverflow, validUncorrected])
  ])
  let readReport = armScanRASErrorRecords(registers: &unstableRead) { _ in }
  #expect(readReport.incomplete == .unstableRead(0))
  #expect(!readReport.complete)

  var unstableAcknowledgement = FakeRASBank(entries: [
    ScanEntry(status: validCorrectedOverflow, acknowledgementSucceeds: false)
  ])
  var observed = 0
  let acknowledgementReport = armScanRASErrorRecords(registers: &unstableAcknowledgement) { _ in
    observed += 1
  }
  #expect(acknowledgementReport.incomplete == .acknowledgementUnstable(0))
  #expect(acknowledgementReport.validRecords == 1)
  #expect(acknowledgementReport.acknowledgedRecords == 0)
  #expect(observed == 1)
}

@Test func incompleteScanCompletionIsFatalEvenWhenOneRecordProvedContainment() {
  var event = ArmMachineCheckEvent(
    exception: ArmMemoryErrorException(
      kind: .sError(.architected(.recoverable)), fromUser: false))
  event.note(
    ArmMemoryErrorAction(
      physicalPage: 0x4000, retirePage: true, terminateUserMappings: true))
  event.finishRecordScan(complete: true)
  #expect(event.outcome(instructionPointer: 0, copyFaults: ArmExpectedUserCopyFaults()) == .resume)

  var partial = ArmMachineCheckEvent(
    exception: ArmMemoryErrorException(
      kind: .sError(.architected(.recoverable)), fromUser: false))
  partial.note(
    ArmMemoryErrorAction(
      physicalPage: 0x4000, retirePage: true, terminateUserMappings: true))
  partial.finishRecordScan(complete: false)
  #expect(partial.outcome(instructionPointer: 0, copyFaults: ArmExpectedUserCopyFaults()) == .panic)
}

/// Scanning is linear in implemented records and never retries unstable
/// records inline. This large fake machine exercises the bounded loop at
/// scale without introducing allocation or hardware dependence.
@Test func rasScanScalesLinearlyInImplementedErrorRecords() {
  let count = 20_000
  var entries: [ScanEntry] = []
  entries.reserveCapacity(count)
  for index in 0..<count {
    entries.append(ScanEntry(status: index % 3 == 0 ? validCorrectedOverflow : 0))
  }
  var bank = FakeRASBank(entries: entries)
  var observed = 0
  var report = ArmRASErrorScanReport()
  let elapsed = ContinuousClock().measure {
    report = armScanRASErrorRecords(registers: &bank) { _ in observed += 1 }
  }
  print("RAS scan: \(count) implemented records in \(elapsed)")
  #expect(elapsed < .seconds(5))
  #expect(report.complete)
  #expect(report.implementedRecords == UInt16(count))
  #expect(report.examinedRecords == UInt16(count))
  #expect(report.validRecords == observed)
  #expect(report.acknowledgedRecords == observed)
}
