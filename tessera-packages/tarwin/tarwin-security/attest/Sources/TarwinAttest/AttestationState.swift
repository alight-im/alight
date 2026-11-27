import TarwinBoot
import TarwinSecurity

/// Proof that the tarboot half of measured boot was validated against the
/// handed-off event log. Values of this type can originate only from
/// `verifyTarbootMeasurementHandoff` in this module; their measurements are
/// therefore not caller-invented claims.
public struct TarbootMeasurementHandoff: Equatable, Sendable {
  public let pcrs: AttestationPCRState
  public let bootSetDigest: InlineArray<32, UInt8>
  public let bootConfigurationDigest: InlineArray<32, UInt8>
  public let developerModeMeasured: Bool

  init(
    pcrs: AttestationPCRState,
    bootSetDigest: InlineArray<32, UInt8>,
    bootConfigurationDigest: InlineArray<32, UInt8>,
    developerModeMeasured: Bool
  ) {
    self.pcrs = pcrs
    self.bootSetDigest = bootSetDigest
    self.bootConfigurationDigest = bootConfigurationDigest
    self.developerModeMeasured = developerModeMeasured
  }

  public static func == (
    left: TarbootMeasurementHandoff, right: TarbootMeasurementHandoff
  ) -> Bool {
    left.pcrs == right.pcrs
      && sameDigest(left.bootSetDigest, right.bootSetDigest)
      && sameDigest(left.bootConfigurationDigest, right.bootConfigurationDigest)
      && left.developerModeMeasured == right.developerModeMeasured
  }
}

/// Validate the measurement prefix tarboot owns: the boot set on PCR 8, the
/// boot configuration on PCR 9 and, in developer mode, the fixed developer
/// statement immediately behind it. At kernel handoff no kernel measurement
/// may exist yet. The whole log is still walked so malformed trailing bytes
/// cannot later become part of the evidence by prefix confusion.
public func verifyTarbootMeasurementHandoff(
  _ log: UnsafeRawBufferPointer,
  bootSetDigest: InlineArray<32, UInt8>,
  bootConfigurationDigest: InlineArray<32, UInt8>,
  expectDeveloperMode: Bool,
  livePCRs: AttestationPCRState? = nil
) -> Result<TarbootMeasurementHandoff, MeasuredBootRejection> {
  guard let format = EventLogFormat(log) else { return .failure(.malformedLog) }
  var pcrs = AttestationPCRState()
  var sawBootSet = false
  var sawConfiguration = false
  var developerModeSeen = false
  var configurationImmediatelyBefore = false

  var position = format.firstEvent
  while position < log.count {
    guard let event = format.event(log, at: position) else { return .failure(.malformedLog) }
    defer { position = event.payload.upperBound }
    if event.type == 3 { continue }
    guard let measuredPCR = pcr(of: event) else { continue }
    let digest = eventDigest(log, event)
    switch measuredPCR {
    case .bootSet:
      guard event.type == 13, !sawBootSet, !sawConfiguration,
        eventPayloadIs(log, event, "Tarwin boot set"),
        sameDigest(digest, bootSetDigest)
      else { return .failure(.invalidBootSetEvent) }
      sawBootSet = true
    case .bootConfiguration:
      if eventPayloadIs(log, event, "Tarwin boot configuration") {
        guard event.type == 13, sawBootSet, !sawConfiguration,
          sameDigest(digest, bootConfigurationDigest)
        else { return .failure(.invalidBootConfigurationEvent) }
        sawConfiguration = true
        configurationImmediatelyBefore = true
      } else if eventPayloadIs(log, event, "Tarwin developer mode") {
        guard event.type == 13, expectDeveloperMode, sawConfiguration,
          configurationImmediatelyBefore, !developerModeSeen,
          let expected = tarwinDeveloperModeDigest(),
          sameDigest(digest, expected)
        else { return .failure(.invalidDeveloperModeEvent) }
        developerModeSeen = true
        configurationImmediatelyBefore = false
      } else {
        return .failure(.unexpectedMeasuredEvent)
      }
    case .earlyProcesses, .systemSnapshot, .softRebootBootSet:
      return .failure(.unexpectedMeasuredEvent)
    }
    pcrs.extend(measuredPCR, with: digest)
  }
  guard position == log.count, sawBootSet, sawConfiguration,
    (!expectDeveloperMode || developerModeSeen)
  else { return .failure(.incompleteBootChain) }

  if let livePCRs, !validAttestationPCRs(live: livePCRs, replayed: pcrs) {
    return .failure(.livePCRMismatch)
  }
  return .success(
    TarbootMeasurementHandoff(
      pcrs: pcrs,
      bootSetDigest: bootSetDigest,
      bootConfigurationDigest: bootConfigurationDigest,
      developerModeMeasured: developerModeSeen))
}

public enum AttestationReadiness: Equatable, Sendable {
  /// tarboot is measured; early processes or the first system snapshot are not.
  case booting
  /// The running kernel and first system snapshot are measured. Statements may
  /// be produced from this state.
  case ready
  /// PCR 12 has been extended for a soft reboot. Until the new kernel runs,
  /// the registers no longer describe only the running software, so this
  /// kernel produces no attestation.
  case handingOff
  /// An extension transaction may have committed without the corresponding
  /// software transition. The safe terminal state is no attestation.
  case measurementFailed
}

/// One backend transition: extend `pcr` with `eventDigest`, taking the PCR
/// bytes from `before` to `after`. The platform backend must perform the TPM
/// extend or DICE derivation and verify the backend state before `commit` is
/// allowed to advance the kernel's attestation state.
public struct PCRTransition: Equatable, Sendable {
  public let pcr: AttestationPCR
  public let eventDigest: InlineArray<32, UInt8>
  public let before: InlineArray<32, UInt8>
  public let after: InlineArray<32, UInt8>

  init(
    pcr: AttestationPCR, eventDigest: InlineArray<32, UInt8>,
    before: InlineArray<32, UInt8>, after: InlineArray<32, UInt8>
  ) {
    self.pcr = pcr
    self.eventDigest = eventDigest
    self.before = before
    self.after = after
  }

  public static func == (left: PCRTransition, right: PCRTransition) -> Bool {
    left.pcr == right.pcr
      && sameDigest(left.eventDigest, right.eventDigest)
      && sameDigest(left.before, right.before)
      && sameDigest(left.after, right.after)
  }
}

/// The kernel/security-service attestation measurement state.
///
/// This is the authoritative software-transition half of measured boot. It
/// does not write a TPM or secure element itself; the caller supplies a
/// backend operation that performs the extend/derivation, appends the same
/// TCG event and verifies the backend's new state. If that operation fails
/// after it may have extended, the state becomes `measurementFailed`: the
/// measurements may now describe software that never ran, and section 6.4
/// leaves no safe way to continue attesting this boot.
///
/// The type is a value serialized by its owner (the kernel's security lock or
/// the security service's single measurement owner). It deliberately does no
/// allocation and keeps no event history: the PCR chain state is the complete
/// attestation measurement state, so a statement costs the same after years
/// of uptime and any number of updates.
public struct TarwinAttestationState: Equatable, Sendable {
  public private(set) var pcrs: AttestationPCRState
  public private(set) var readiness: AttestationReadiness
  public let bootSecurity: BootSecurityState
  public let earlyProcessCount: Int
  public private(set) var earlyProcessesMeasured: Int
  public private(set) var systemSnapshotsMeasured: Int

  public init?(
    handoff: TarbootMeasurementHandoff,
    bootSecurity: BootSecurityState,
    earlyProcessCount: Int
  ) {
    guard earlyProcessCount >= 0,
      bootSecurity.developerMode == handoff.developerModeMeasured,
      !bootSecurity.softReboot
    else { return nil }
    pcrs = handoff.pcrs
    readiness = .booting
    self.bootSecurity = bootSecurity
    self.earlyProcessCount = earlyProcessCount
    earlyProcessesMeasured = 0
    systemSnapshotsMeasured = 0
  }

  /// Initialize the kernel entered by a soft reboot, or any kernel whose
  /// complete log has already been verified up to its mounted system
  /// snapshot. Because a successful verification ends in a complete kernel
  /// epoch, this state begins ready; later live-activation snapshots still
  /// extend PCR 11 through the normal transition operation.
  public init?(
    verification: MeasuredBootVerification,
    bootSecurity: BootSecurityState
  ) {
    guard bootSecurity.developerMode == verification.developerModeMeasured,
      bootSecurity.softReboot == (verification.softRebootCount != 0),
      verification.currentEpochEarlyProcessesMeasured
        == verification.currentEpochEarlyProcessCount
    else { return nil }
    pcrs = verification.pcrs
    readiness = .ready
    self.bootSecurity = bootSecurity
    earlyProcessCount = verification.currentEpochEarlyProcessCount
    earlyProcessesMeasured = verification.currentEpochEarlyProcessesMeasured
    systemSnapshotsMeasured = verification.systemSnapshotCount
  }

  /// Measurements for a statement, only while the chain describes exactly
  /// the running software. No value is produced while boot is incomplete,
  /// while PCR 12 names a not-yet-running kernel, or after a failed transition.
  public var attestationMeasurements: BootMeasurements? {
    readiness == .ready ? pcrs.bootMeasurements : nil
  }

  /// The installation facts section 25.5 requires attestation to report.
  /// Debug mode is measured through PCR 9's boot configuration and developer
  /// mode through its own PCR 9 extension; this tuple is a view of verified
  /// boot-chain state, not caller policy.
  public var attestationFacts: (kind: InstallationKind, developerMode: Bool, debugImage: Bool)? {
    guard readiness == .ready else { return nil }
    return (bootSecurity.installationKind, bootSecurity.developerMode, bootSecurity.debugImage)
  }

  private func transition(
    _ pcr: AttestationPCR, eventDigest: InlineArray<32, UInt8>
  ) -> PCRTransition {
    let before = pcrs.digest(pcr)
    var copy = pcrs
    copy.extend(pcr, with: eventDigest)
    return PCRTransition(
      pcr: pcr, eventDigest: eventDigest,
      before: before, after: copy.digest(pcr))
  }

  private mutating func commit(_ proposed: PCRTransition) {
    pcrs.replace(proposed.pcr, with: proposed.after)
  }

  /// Prepare the PCR 10 measurement of one early process. The caller must
  /// have already authenticated the image and must not run it unless the
  /// returned transition is committed.
  public func earlyProcessTransition(
    imageDigest: InlineArray<32, UInt8>
  ) -> PCRTransition? {
    guard readiness == .booting, earlyProcessesMeasured < earlyProcessCount
    else { return nil }
    return transition(.earlyProcesses, eventDigest: imageDigest)
  }

  /// Measure an authenticated early-process image before running it. The
  /// backend closure receives the exact before/after PCR values and must
  /// perform the platform extension, append the same event to the protected
  /// log and verify the platform state. It is called at most once.
  public mutating func measureEarlyProcess(
    imageDigest: InlineArray<32, UInt8>,
    extendAndVerify: (PCRTransition) -> Bool
  ) -> Bool {
    guard let proposed = earlyProcessTransition(imageDigest: imageDigest)
    else { return false }
    guard extendAndVerify(proposed) else {
      readiness = .measurementFailed
      return false
    }
    commit(proposed)
    earlyProcessesMeasured += 1
    return true
  }

  /// Prepare a PCR 11 measurement. The first snapshot of a boot requires all
  /// early processes to already be measured. Later snapshots (a live
  /// activation) are valid measurements too and extend the chain in order.
  public func systemSnapshotTransition(
    rootDigest: InlineArray<32, UInt8>
  ) -> PCRTransition? {
    switch readiness {
    case .booting:
      guard earlyProcessesMeasured == earlyProcessCount else { return nil }
    case .ready:
      break
    case .handingOff, .measurementFailed:
      return nil
    }
    return transition(.systemSnapshot, eventDigest: rootDigest)
  }

  /// Measure a system image snapshot root before the mount that uses it.
  public mutating func measureSystemSnapshot(
    rootDigest: InlineArray<32, UInt8>,
    extendAndVerify: (PCRTransition) -> Bool
  ) -> Bool {
    guard let proposed = systemSnapshotTransition(rootDigest: rootDigest)
    else { return false }
    guard extendAndVerify(proposed) else {
      readiness = .measurementFailed
      return false
    }
    commit(proposed)
    systemSnapshotsMeasured += 1
    readiness = .ready
    return true
  }

  /// Measure the next boot set before a soft reboot. Success ends this
  /// kernel's attestation readiness: until the new kernel is running, the
  /// measurement chain is ahead of the software in control.
  public mutating func measureSoftRebootBootSet(
    bootSetDigest: InlineArray<32, UInt8>,
    extendAndVerify: (PCRTransition) -> Bool
  ) -> Bool {
    guard readiness == .ready else { return false }
    let proposed = transition(.softRebootBootSet, eventDigest: bootSetDigest)
    guard extendAndVerify(proposed) else {
      readiness = .measurementFailed
      return false
    }
    commit(proposed)
    readiness = .handingOff
    return true
  }

  /// A soft reboot that fails after PCR 12 was extended cannot continue as an
  /// attested running system unless it passes through firmware and tarboot.
  public mutating func noteSoftRebootDidNotTransfer() {
    if readiness == .handingOff { readiness = .measurementFailed }
  }
}
