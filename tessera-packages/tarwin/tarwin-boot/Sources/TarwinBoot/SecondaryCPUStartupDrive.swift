/// IM-039's bounded wait for a firmware-accepted secondary processor to
/// complete its security-first kernel-entry handshake. The clock supplied to
/// the drive is monotonic nanoseconds on the boot processor.
public let secondaryCPUOnlineTimeoutNanoseconds: UInt64 = 10_000_000_000

/// The exact terminal reason secondary-processor startup cannot complete.
/// An issue failure already carries the architecture transaction's own
/// evidence as its payload; the drive adds only the immutable inventory
/// identity of the processor whose start was being composed. Once startup
/// has failed the boot is terminal, so no state is rewritten to look unused.
public enum SecondaryCPUStartupDriveFailure<IssueFailure>: Error, Equatable
where IssueFailure: Error & Equatable {
  /// The inventory walk ended while at least one secondary had not entered.
  /// The controller's one-shot state can end here only when bytes outside
  /// the issued transitions were changed, so this is corruption evidence.
  case startupRequestUnavailable
  /// The architecture start transaction failed for this request. Whether it
  /// failed before or after a machine-visible doorbell is evidence inside
  /// the architecture failure; the drive never retries either form because a
  /// retry could start the same processor twice.
  case startupIssueFailure(inventoryIndex: Int, hardwareID: UInt64, failure: IssueFailure)
  /// Kernel-entry evidence became visible before the processor's security
  /// evidence had been admitted. Publication ordering is part of the startup
  /// contract: without it ordinary kernel code could have run before the
  /// mandatory security features were enabled.
  case kernelEntryBeforeSecurityEvidence(
    inventoryIndex: Int, hardwareID: UInt64, polls: UInt64)
  /// Firmware accepted the start but no usable security evidence arrived
  /// inside the ten-second online budget. `polls` counts evidence probes made
  /// after acceptance, including the probe that observed the timeout.
  case securityEvidenceTimeout(inventoryIndex: Int, hardwareID: UInt64, polls: UInt64)
  /// Security evidence was admitted but kernel-entry evidence did not arrive
  /// inside the same ten-second online budget.
  case kernelEntryTimeout(inventoryIndex: Int, hardwareID: UInt64, polls: UInt64)
  /// The startup controller refused the processor's security transition.
  case securityEvidenceTransition(CPUStartupTransitionFailure)
  /// The startup controller refused the processor's kernel-entry transition.
  case kernelEntryTransition(CPUStartupTransitionFailure)
}

/// Completion evidence of one secondary-startup drive.
public struct SecondaryCPUStartupDriveReport: Equatable, Sendable {
  /// The number of secondary processors that completed kernel entry. The
  /// boot processor is not counted: it was running before the drive began.
  public let enteredSecondaryCount: Int
  /// Total evidence probes made after firmware accepted startup operations.
  public let probeCount: UInt64

  /// Record one completed drive's evidence counts.
  public init(enteredSecondaryCount: Int, probeCount: UInt64) {
    self.enteredSecondaryCount = enteredSecondaryCount
    self.probeCount = probeCount
  }
}

/// Drive every secondary in immutable inventory order, one at a time, from
/// issuance through security evidence and kernel entry.
///
/// `issue` is the architecture transaction for one already admitted request.
/// It must return success only when firmware or the architectural doorbell
/// has accepted the start; acceptance is not online evidence. The two
/// evidence closures read the per-processor publication owned by the boot
/// composition: security evidence is the exact feature set the secondary
/// enabled before ordinary kernel code, and kernel-entry evidence is its
/// subsequent entry handshake. They are non-destructive polling readers,
/// not mutators of the startup controller or of the evidence they read.
/// The drive itself consumes both publications through the controller's
/// one-shot transitions, so evidence for the wrong processor,
/// repeated evidence, missing mandatory features and entry before security
/// remain exact refusal evidence rather than mutable boot state.
///
/// The ten-second budget begins when `issue` accepts the start and covers the
/// complete security-plus-entry handshake. Processors are not started in
/// parallel: a failure names exactly one processor and cannot be hidden by
/// unrelated startup activity. A terminal failure leaves the one-shot state
/// untouched after the failing transition, because boot refusal is terminal
/// and rewriting it could make a half-started machine look clean.
@_semantics("tarwin.context.any")
public func driveSecondaryCPUStartup<IssueFailure: Error & Equatable>(
  controller: inout CPUStartupController,
  issue: (CPUStartupRequest) -> Result<Void, IssueFailure>,
  securityEvidence: (CPUStartupRequest) -> CPUStartupSecurityFeatureSet?,
  kernelEntryEvidence: (CPUStartupRequest) -> Bool,
  now: () -> UInt64
) -> Result<SecondaryCPUStartupDriveReport, SecondaryCPUStartupDriveFailure<IssueFailure>> {
  var entered = 0
  var totalPolls: UInt64 = 0
  while !controller.allSecondaryKernelsEntered() {
    guard let request = controller.nextStartup() else {
      return .failure(.startupRequestUnavailable)
    }
    switch issue(request) {
    case .failure(let failure):
      return .failure(.startupIssueFailure(
        inventoryIndex: request.inventoryIndex, hardwareID: request.hardwareID, failure: failure))
    case .success:
      break
    }

    let acceptedAt = now()
    var polls: UInt64 = 0
    var securityAdmitted = false
    while true {
      polls &+= 1
      totalPolls &+= 1
      if !securityAdmitted, let features = securityEvidence(request) {
        switch controller.admitSecurityFeatures(request, features: features) {
        case .failure(let failure):
          return .failure(.securityEvidenceTransition(failure))
        case .success:
          securityAdmitted = true
        }
      }
      let kernelObserved = kernelEntryEvidence(request)
      if !securityAdmitted && kernelObserved {
        return .failure(.kernelEntryBeforeSecurityEvidence(
          inventoryIndex: request.inventoryIndex, hardwareID: request.hardwareID, polls: polls))
      }
      if securityAdmitted && kernelObserved {
        switch controller.admitKernelEntry(request) {
        case .failure(let failure):
          return .failure(.kernelEntryTransition(failure))
        case .success:
          break
        }
        entered += 1
        break
      }
      if now() &- acceptedAt >= secondaryCPUOnlineTimeoutNanoseconds {
        if securityAdmitted {
          return .failure(.kernelEntryTimeout(
            inventoryIndex: request.inventoryIndex, hardwareID: request.hardwareID, polls: polls))
        }
        return .failure(.securityEvidenceTimeout(
          inventoryIndex: request.inventoryIndex, hardwareID: request.hardwareID, polls: polls))
      }
    }
  }
  return .success(SecondaryCPUStartupDriveReport(
    enteredSecondaryCount: entered, probeCount: totalPolls))
}
