import TarwinLoader
import TarwinSecurity
import TarwinSecurityKernel

// A process's entitlements, from the loader's admission of its executable
// to the end of the process (Tarwin.md sections 7.2, 9.5 and 25.4). The
// mask `LoaderExecutionAdmission.admitted` carries is stored once, in the
// protected entitlement records; the word process creation is given
// (`executableEntitlements`) is read back from that record, so no kernel
// memory outside the protected pages is the source of what an executable is
// entitled to.

/// A process's record in the protected entitlement table.
public struct ProcessEntitlementRecord: Equatable, Sendable {
  public let slot: UInt32
  /// The process's kernel object identifier.
  public let owner: UInt64
  /// What the executable's signed note grants, as the record holds it: the
  /// word process creation takes. The process's effective entitlements are
  /// this within its job's ceilings.
  public let executableEntitlements: UInt64
}

public enum ProcessEntitlementAdmission: Equatable {
  case recorded(ProcessEntitlementRecord)
  /// The loader refused the executable: there is no process to record.
  case imageRefused(LoaderAdmissionRefusal)
  case refused(EntitlementInstallation)
}

extension KernelProtectedData {
  /// Records the entitlements of the process `owner`, which is being created
  /// to run the executable `admission` judged, in a job whose entitlement
  /// ceiling is `jobCeiling`. One store; the cost does not depend on how
  /// many processes exist.
  public func recordProcess(
    owner: UInt64, admission: LoaderExecutionAdmission, jobCeiling: UInt64
  ) -> ProcessEntitlementAdmission {
    let signed: KernelEntitlements
    switch admission {
    case .admitted(_, let entitlements): signed = entitlements
    case .refused(let refusal): return .imageRefused(refusal)
    }
    let installation = installEntitlements(owner: owner, signed: signed, jobCeiling: jobCeiling)
    guard case .installed(let slot) = installation else { return .refused(installation) }
    let first = Int(slot) * EntitlementRecord.wordCount
    let pages = entitlementPages
    guard let record = EntitlementRecord(load: { pages.load(first + $0) }), record.owner == owner
    else {
      // The record just stored does not read back: grant nothing.
      _ = removeEntitlements(slot: slot, owner: owner)
      return .refused(.refused(.writeFailed))
    }
    return .recorded(
      ProcessEntitlementRecord(
        slot: slot, owner: owner, executableEntitlements: record.signedMask))
  }

  /// Whether the process's record grants `entitlement` now. Asked wherever
  /// the kernel enforces one (section 25.4); a read of one record.
  public func granted(
    _ entitlement: KernelEntitlement, to process: ProcessEntitlementRecord
  ) -> Bool {
    granted(entitlement, slot: process.slot, owner: process.owner)
  }

  /// The job's ceiling was lowered: the process keeps no bit outside it.
  public func narrow(
    _ process: ProcessEntitlementRecord, jobCeiling: UInt64
  ) -> GatedWriteOutcome {
    narrowEntitlements(slot: process.slot, owner: process.owner, jobCeiling: jobCeiling)
  }

  /// The process has terminated: its record grants nothing and its slot is
  /// free.
  public func endProcess(_ process: ProcessEntitlementRecord) -> GatedWriteOutcome {
    removeEntitlements(slot: process.slot, owner: process.owner)
  }
}
