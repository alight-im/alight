/// Bounded scanning of the RAS error-record system-register bank.
///
/// `RAS.swift` decodes individual records and `MachineCheck.swift` decides
/// what their memory dispositions mean for the interrupted context. This file
/// is the missing mechanics between them: select every implemented record in
/// bounded index order, read syndrome belonging to one record, report it to
/// the composition before acknowledgement, and clear exactly that syndrome so
/// a following error can be recorded. It deliberately does not look up page
/// ownership, count corrected errors, retire memory or terminate processes;
/// those remain composition operations supplied through the observation
/// callback.

/// Register access the scan needs. A test or hosted machine can supply a
/// model; target kernel code uses `ArmRASLocalErrorRegisters`. The mutating
/// requirements make register-selection ownership explicit: one scan owns the
/// CPU's ERRSELR/ERX* sequence while interrupts or other readers are excluded
/// by the caller.
public protocol ArmRASErrorRegisterBank {
  /// ERRIDR.NUM: the number of error-record indexes implemented for this CPU.
  @_semantics("tarwin.context.any")
  mutating func errorRecordCount() -> UInt16
  /// Select `index`, returning false when the implementation did not accept
  /// the selection. Selection is proven by readback where the hardware does so.
  @_semantics("tarwin.context.any")
  mutating func selectErrorRecord(_ index: UInt16) -> Bool
  /// Read the currently selected record's feature, status and address words.
  @_semantics("tarwin.context.any")
  mutating func readSelectedErrorRecord() -> (
    feature: ArmRASErrorFeature, status: ArmRASErrorStatus, address: ArmRASErrorAddress
  )
  /// Write the acknowledgement for `status` and report whether the selected
  /// record is invalid after the write. A true result means this exact
  /// acknowledgement completed; false means valid syndrome remains and must
  /// be read again rather than retried blindly with stale bits.
  @_semantics("tarwin.context.any")
  mutating func acknowledgeSelectedErrorRecord(_ status: ArmRASErrorStatus) -> Bool
}

/// Result of selecting and reading one RAS error record.
public enum ArmRASErrorRecordRead: Equatable, Sendable {
  /// The index is implemented but currently holds no valid syndrome.
  case empty
  /// Syndrome that stayed stable across the post-address status readback.
  case record(ArmRASErrorRecord)
  /// The record kept changing while it was read. No address is claimed for
  /// the last syndrome because the syndrome words may not belong together.
  case unstable
  /// Hardware or firmware did not accept selection of an index its own
  /// ERRIDR.NUM said was implemented. The scan cannot trust later indexes:
  /// selection state is inconsistent evidence, not a hole to skip.
  case selectionFailed
}

/// Select and read error record `index`. The feature and address words are
/// read between two status reads. Only bit-for-bit identical status proves
/// that those words describe the same valid record. Two unstable generations
/// are enough evidence to stop: continuing a polling loop while errors are
/// being overwritten would make exception handling unbounded and still would
/// not recover the lost syndrome.
@_semantics("tarwin.context.any")
public func armReadRASErrorRecord<R: ArmRASErrorRegisterBank>(
  _ index: UInt16, registers: inout R
) -> ArmRASErrorRecordRead {
  guard registers.selectErrorRecord(index) else { return .selectionFailed }
  var attempt: UInt8 = 0
  while attempt < 2 {
    let first = registers.readSelectedErrorRecord()
    guard first.status.valid else { return .empty }
    let second = registers.readSelectedErrorRecord()
    if second.status == first.status {
      return .record(
        ArmRASErrorRecord(
          index: index, feature: first.feature,
          status: first.status, address: first.address))
    }
    guard second.status.valid else { return .empty }
    attempt += 1
  }
  return .unstable
}

/// Acknowledge one exact record returned by `armReadRASErrorRecord`. False
/// means the record did not become invalid after the write; the caller scans
/// it again as new or unresolved evidence. The acknowledgement write itself
/// is idempotent for the fields already read because the RAS W1C semantics
/// clear only bits set in the write.
@_semantics("tarwin.context.any")
public func armAcknowledgeRASErrorRecord<R: ArmRASErrorRegisterBank>(
  _ record: ArmRASErrorRecord, registers: inout R
) -> Bool {
  guard registers.selectErrorRecord(record.index) else { return false }
  let current = registers.readSelectedErrorRecord()
  guard current.status == record.status, current.status.valid else { return false }
  return registers.acknowledgeSelectedErrorRecord(record.status)
}

/// Why a scan stopped before every implemented record was read and cleared.
public enum ArmRASErrorScanIncomplete: Equatable, Sendable {
  /// ERRIDR.NUM admitted the index but selection did not stick.
  case selectionFailed(UInt16)
  /// Syndrome kept changing while feature/address/status were being read.
  case unstableRead(UInt16)
  /// The acknowledgement did not leave the record invalid. The syndrome is
  /// reread by a later scan; retrying it inline could be unbounded on a machine
  /// that is actively taking errors.
  case acknowledgementUnstable(UInt16)
}

/// Accounting of one bounded scan. Counts cover records examined in this scan,
/// not machine lifetime, so they cannot grow with error or uptime history.
public struct ArmRASErrorScanReport: Equatable, Sendable {
  public private(set) var implementedRecords: UInt16 = 0
  public private(set) var examinedRecords: UInt16 = 0
  public private(set) var validRecords: UInt16 = 0
  public private(set) var overflowingRecords: UInt16 = 0
  public private(set) var acknowledgedRecords: UInt16 = 0
  public private(set) var incomplete: ArmRASErrorScanIncomplete? = nil

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  mutating func noteImplemented(_ count: UInt16) { implementedRecords = count }

  @_semantics("tarwin.context.any")
  mutating func noteExamined() { examinedRecords += 1 }

  @_semantics("tarwin.context.any")
  mutating func noteValid(overflowing: Bool) {
    validRecords += 1
    if overflowing { overflowingRecords += 1 }
  }

  @_semantics("tarwin.context.any")
  mutating func noteAcknowledged() { acknowledgedRecords += 1 }

  @_semantics("tarwin.context.any")
  mutating func stop(_ reason: ArmRASErrorScanIncomplete) { incomplete = reason }

  /// The scan reached every implemented index and every valid record it
  /// reported became invalid after acknowledgement. Only then does a machine
  /// check handler have the scan completeness `ArmMachineCheckEvent` requires
  /// before deciding that uncorrected damage was contained.
  @_semantics("tarwin.context.any")
  public var complete: Bool { incomplete == nil }

  /// At least one record said earlier error syndrome was lost. This is exact
  /// diagnostic evidence; it does not by itself make the scan incomplete,
  /// because the overflow bit is architectural proof that the loss happened.
  @_semantics("tarwin.context.any")
  public var lostErrorEvidence: Bool { overflowingRecords != 0 }
}

/// Scan every implemented RAS error record in ascending index order.
///
/// `observe` is invoked for each stable valid record before any acknowledge is
/// attempted. The observer owns page lookup, `armMemoryErrorAction`, side
/// effects and `ArmMachineCheckEvent.note`. Continuation and proxy records are
/// observed too: their kind prevents them being interpreted as independent
/// memory syndrome, while their valid state still has to be acknowledged by
/// the same error-record ownership discipline. Scanning stops at the first
/// inconsistent hardware boundary rather than skipping it and producing a
/// falsely complete answer.
@_semantics("tarwin.context.any")
public func armScanRASErrorRecords<R: ArmRASErrorRegisterBank>(
  registers: inout R,
  observe: (ArmRASErrorRecord) -> Void
) -> ArmRASErrorScanReport {
  var report = ArmRASErrorScanReport()
  let count = registers.errorRecordCount()
  report.noteImplemented(count)
  var index: UInt16 = 0
  while index < count {
    switch armReadRASErrorRecord(index, registers: &registers) {
    case .empty:
      break
    case .unstable:
      report.stop(.unstableRead(index))
      return report
    case .selectionFailed:
      report.stop(.selectionFailed(index))
      return report
    case .record(let record):
      report.noteValid(overflowing: record.status.overflow)
      observe(record)
      if armAcknowledgeRASErrorRecord(record, registers: &registers) {
        report.noteAcknowledged()
      } else {
        report.stop(.acknowledgementUnstable(index))
        return report
      }
    }
    report.noteExamined()
    index = index &+ 1
  }
  return report
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The running CPU's RAS system registers. Only kernel code that owns the
  /// CPU's machine-check or polling path constructs this value; the caller's
  /// serialization contract is the one documented on
  /// `ArmRASSystemRegisters.readSelected`.
  public struct ArmRASLocalErrorRegisters: ArmRASErrorRegisterBank {
    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public func errorRecordCount() -> UInt16 {
      ArmRASSystemRegisters.errorRecordCount()
    }

    @_semantics("tarwin.context.any")
    public func selectErrorRecord(_ index: UInt16) -> Bool {
      ArmRASSystemRegisters.select(record: index)
    }

    @_semantics("tarwin.context.any")
    public func readSelectedErrorRecord() -> (
      feature: ArmRASErrorFeature, status: ArmRASErrorStatus, address: ArmRASErrorAddress
    ) {
      ArmRASSystemRegisters.readSelected()
    }

    @_semantics("tarwin.context.any")
    public func acknowledgeSelectedErrorRecord(_ status: ArmRASErrorStatus) -> Bool {
      ArmRASSystemRegisters.acknowledgeSelected(status)
    }
  }
#endif
