/// The exact reason one handed-off measured-boot log cannot become the
/// composition's measurement evidence. Structural refusals are named apart
/// from live-machine disagreement: a log that cannot walk to its end, that
/// never measures the handed boot set in the required order, that measures
/// different bytes, or that carries the developer-mode statement in any form
/// but the exactly-one-behind-the-configuration measurement is corruption or
/// substitution evidence of the bytes themselves, while an unreadable or
/// disagreeing PCR is evidence about the machine the log claims to describe.
public enum MeasuredBootVerificationFailure: Error, Equatable {
  /// The handed boot set is not a valid measurement input. An admitted block
  /// always names a nonzero boot-set extent, so empty bytes here are caller
  /// substitution, never a measurement.
  case emptyBootSet
  /// The log is not a well-formed crypto-agile log or does not walk exactly
  /// to its end. Trailing garbage and truncated events are both malformed.
  case logMalformed
  /// The measurements of the boot set and boot configuration are absent,
  /// duplicated, out of order or on the wrong registers. A Tarwin boot
  /// records each exactly once, archive first, so any other shape is not a
  /// Tarwin boot's evidence.
  case bootSetMeasurementAbsent
  /// The boot-set measurement event carries a digest of different bytes
  /// than the handed boot set. The log then describes another boot set than
  /// the one in memory: exact substitution evidence. On a soft-reboot chain
  /// PCR 8 deliberately describes the original firmware boot set instead, so
  /// the handed replacement is authenticated through its final PCR 12 event.
  case bootSetDigestMismatch
  /// The developer-mode statement appears in any position, count or digest
  /// but exactly once directly behind the boot configuration with the fixed
  /// statement's own digest.
  case developerModeMeasurementMalformed
  /// An extend event on one of Tarwin's exact-software PCRs is outside the
  /// measurement contract for that register. PCRs 8, 9, 11 and 12 have
  /// closed event identities; PCR 10's labels are image-path evidence but
  /// every event must still be an extended measurement within the active
  /// kernel epoch. EV_NOACTION records never extend and are not events for
  /// this purpose.
  case unexpectedMeasuredEvent(pcr: UInt8)
  /// A PCR 12 measurement is not one canonical extended
  /// `Tarwin soft reboot boot set` event, appears before the prior kernel
  /// epoch measured a system snapshot, or uses the canonical soft-reboot
  /// event identity outside PCR 12.
  case softRebootMeasurementMalformed
  /// The handoff claims soft-reboot entry but the log contains no PCR 12
  /// soft-reboot measurement at all.
  case softRebootMeasurementAbsent
  /// The handoff claims soft-reboot entry, but the final log record is not
  /// the PCR 12 measurement of the replacement boot set. At the handoff
  /// instant no runtime measurement of the new kernel epoch can legitimately
  /// have been appended after that commit edge.
  case softRebootMeasurementNotFinal
  /// The final PCR 12 soft-reboot measurement names different bytes than the
  /// handed replacement boot set.
  case softRebootDigestMismatch
  /// The handoff does not claim soft-reboot entry, yet the log already
  /// contains a kernel runtime measurement on PCR 10 or PCR 11. A firmware
  /// boot hands control to the kernel before either measurement can exist;
  /// only a continuous soft-reboot chain can legitimately carry them.
  case unexpectedRuntimeMeasurement(pcr: UInt8)
  /// The handoff does not claim soft-reboot entry, yet the log extends
  /// PCR 12. On a firmware boot PCR 12 starts at zero and is reserved for
  /// soft reboots, so such a chain contradicts the handoff's security state.
  case unexpectedSoftRebootMeasurement
  /// The live PCR read for this index produced no value. Verification
  /// cannot substitute the replay for the machine's own answer.
  case pcrUnreadable(index: UInt8)
  /// The complete replay of the log for this PCR disagrees with the live
  /// register. The machine's measurements are not what the handed log
  /// records, so at least one of them is not evidence of this boot.
  case pcrMismatch(index: UInt8)
}

/// The composition's measured-boot evidence: whether the verified log
/// records a developer-mode boot, whether this handoff is a soft reboot, the
/// exact digest its PCR 9 configuration event carries, and the exact PCR 8,
/// PCR 9 and PCR 12 values the complete log replays to. TPM admission proves
/// them equal to the live registers; DICE admission uses them as logical TCG
/// continuation state and performs its separate secure-element derivation
/// accounting because that machine has no PCRs to read.
///
/// In a firmware boot PCR 8 and PCR 9 describe the handed boot set and its
/// configuration, so `bootConfigurationDigestIsCurrent` is true. In a soft
/// reboot those registers still describe the original firmware boot chain;
/// the handed replacement boot set is instead bound by the final canonical
/// PCR 12 measurement. The flag prevents a later inventory layer from
/// treating the original chain's configuration digest as evidence about the
/// replacement configuration. The replacement archive digest covers its
/// configuration member as part of the complete measured boot-set bytes.
public struct MeasuredBootEvidence {
  public var developerMode: Bool
  public var softReboot: Bool
  public var bootConfigurationDigest: InlineArray<32, UInt8>
  public var bootConfigurationDigestIsCurrent: Bool
  public var pcr8: InlineArray<32, UInt8>
  public var pcr9: InlineArray<32, UInt8>
  public var pcr12: InlineArray<32, UInt8>

  public init(
    developerMode: Bool, softReboot: Bool,
    bootConfigurationDigest: InlineArray<32, UInt8>,
    bootConfigurationDigestIsCurrent: Bool,
    pcr8: InlineArray<32, UInt8>, pcr9: InlineArray<32, UInt8>,
    pcr12: InlineArray<32, UInt8>
  ) {
    self.developerMode = developerMode
    self.softReboot = softReboot
    self.bootConfigurationDigest = bootConfigurationDigest
    self.bootConfigurationDigestIsCurrent = bootConfigurationDigestIsCurrent
    self.pcr8 = pcr8
    self.pcr9 = pcr9
    self.pcr12 = pcr12
  }
}

/// The exact reason a DICE machine's handed measured-boot log cannot become
/// composition evidence. The TCG log shape and digest binding are the same as
/// a TPM machine's; the machine binding is the secure element's public
/// derivation state rather than live PCR reads.
public enum DiceMeasuredBootVerificationFailure: Error, Equatable {
  /// The TCG event log failed the shared Tarwin measurement-shape proof.
  case log(MeasuredBootVerificationFailure)
  /// BO-080 leaves derivation open at kernel entry so the kernel can continue
  /// runtime measurement. A locked element at handoff contradicts the boot
  /// chain's required state and cannot receive the measurements §6.4 assigns.
  case derivationLocked
  /// The element's derivation count is not exactly the initial boot-set
  /// derivation, plus one for a developer-mode statement and one for every
  /// extended runtime measurement recorded in the verified log. A mismatch
  /// means measurement state and software evidence diverge even though the
  /// public chain value cannot be recomputed across the firmware prefix.
  case derivationCountMismatch(expected: UInt64, actual: UInt32)
}

/// Verify one pinned handed-off event log against the pinned boot set it
/// must measure and the machine's live PCRs.
///
/// The log is walked exactly once: it must be a well-formed crypto-agile
/// log walking exactly to its end, recording exactly one "Tarwin boot set"
/// measurement on PCR 8 followed by exactly one "Tarwin boot configuration"
/// measurement on PCR 9, with the developer-mode statement absent or exactly
/// once directly behind the configuration carrying the fixed statement's
/// digest. When `softReboot` is false the PCR 8 digest must be the SHA-256
/// of the handed boot set and no kernel runtime measurement may yet exist on
/// PCRs 10 through 12. When it
/// is true PCR 8 is evidence of the original firmware boot chain rather than
/// the replacement archive; the log must instead end at a canonical extended
/// `Tarwin soft reboot boot set` event on PCR 12 carrying the handed boot
/// set's SHA-256, and every PCR 12 extension must be such a canonical event
/// preceded by a system-snapshot measurement of the kernel epoch it leaves.
/// Independent of entry mode, extend events on PCRs 8 through 12 are restricted
/// to the measurement contract of each register: PCR 8 and PCR 9 admit only
/// their closed firmware-chain identities, PCR 10 admits extended in-epoch
/// process measurements, PCR 11 admits the canonical system-snapshot identity
/// and PCR 12 admits only the canonical soft-reboot boundary. PCR 10 and
/// PCR 11 history is admissible only in the continuous chain of a soft reboot;
/// at a firmware handoff the kernel has not yet had an opportunity to measure
/// either kind of runtime object.
///
/// PCRs 8, 9 and 12 are then replayed from their zero initial values over
/// the complete log and each must equal the caller's live read of the same
/// register: replay alone never authenticates anything, because a substituted
/// log replays to substituted values. `readPCR` answers the live SHA-256
/// register value for those indices or nothing when the TPM read fails.
@unsafe public func verifyMeasuredBootLog(
  _ log: UnsafeRawBufferPointer, bootSet: UnsafeRawBufferPointer,
  readPCR: (UInt8) -> InlineArray<32, UInt8>?, softReboot: Bool = false
) -> Result<MeasuredBootEvidence, MeasuredBootVerificationFailure> {
  verifyMeasuredBootLogShape(
    log, bootSet: bootSet, readPCR: readPCR, softReboot: softReboot,
    requireLivePCRProof: true, runtimeMeasurementCount: nil)
}

/// Shared exact-once measurement-log proof. With `requireLivePCRProof` the
/// caller's live register reads must equal the replayed chain, as a TPM boot
/// requires. Without it the same shape and digest evidence is produced while
/// the caller performs the DICE secure-element machine binding separately.
/// When non-nil, `runtimeMeasurementCount` receives the number of extended
/// PCR 10, 11 and 12 events in the admitted history.
@unsafe private func verifyMeasuredBootLogShape(
  _ log: UnsafeRawBufferPointer, bootSet: UnsafeRawBufferPointer,
  readPCR: (UInt8) -> InlineArray<32, UInt8>?, softReboot: Bool,
  requireLivePCRProof: Bool, runtimeMeasurementCount: UnsafeMutablePointer<UInt64>?
) -> Result<MeasuredBootEvidence, MeasuredBootVerificationFailure> {
  guard let format = EventLogFormat(log) else { return .failure(.logMalformed) }
  guard let archiveDigest = bootMeasurementSHA256(bootSet) else {
    return .failure(.emptyBootSet)
  }
  guard let statement = developerModeMeasurementDigest() else {
    return .failure(.logMalformed)
  }
  func matches(_ event: EventLogFormat.Entry, _ label: StaticString) -> Bool {
    guard label.utf8CodeUnitCount == event.payload.count else { return false }
    for i in 0..<event.payload.count
    where log[event.payload.lowerBound + i] != label.utf8Start[i] {
      return false
    }
    return true
  }
  var pos = format.firstEvent
  var nextPCR: UInt32 = 8
  var configurationSeen = false
  var configurationImmediatelyPreceded = false
  var bootConfigurationDigest = InlineArray<32, UInt8>(repeating: 0)
  var developerMode = false
  var snapshotInEpoch = false
  var softRebootEventCount = 0
  var runtimeMeasurements: UInt64 = 0
  var finalSoftRebootDigest = InlineArray<32, UInt8>(repeating: 0)
  var lastEventWasSoftReboot = false
  while pos < log.count {
    guard let event = format.event(log, at: pos) else { return .failure(.logMalformed) }
    let isArchive = matches(event, "Tarwin boot set")
    let isConfiguration = matches(event, "Tarwin boot configuration")
    let isSystemSnapshot = matches(event, tarwinSystemSnapshotMeasurementLabel)
    let isSoftReboot = matches(event, tarwinSoftRebootBootSetMeasurementLabel)
    if isSoftReboot, event.pcr != 12 {
      return .failure(.softRebootMeasurementMalformed)
    }
    if isArchive || isConfiguration {
      guard event.type == 13, event.pcr == nextPCR, event.pcr == (isArchive ? 8 : 9)
      else { return .failure(.bootSetMeasurementAbsent) }
      if isArchive, !softReboot {
        for i in 0..<32 where log[event.sha256 + i] != archiveDigest[i] {
          return .failure(.bootSetDigestMismatch)
        }
      }
      if isConfiguration {
        configurationSeen = true
        for i in 0..<32 { bootConfigurationDigest[i] = log[event.sha256 + i] }
      }
      nextPCR += 1
    }
    if matches(event, developerModeMeasurementLabel) {
      guard event.type == 13, event.pcr == 9, configurationSeen,
        configurationImmediatelyPreceded, !developerMode
      else { return .failure(.developerModeMeasurementMalformed) }
      for i in 0..<32 where log[event.sha256 + i] != statement[i] {
        return .failure(.developerModeMeasurementMalformed)
      }
      developerMode = true
    }

    // PCRs 8 through 12 are exact-software registers, not a general-purpose
    // extension space. Admission cannot yet authenticate the variable early-
    // process digests (their archive inventory is proved later), but it can
    // and must reject an event whose register, type or epoch position cannot
    // be a Tarwin measurement at all. PCR 12 measurements are also the epoch
    // boundaries of §29.3. A replacement may be measured only after the
    // kernel epoch it leaves has mounted its initial system snapshot.
    // Earlier replacement digests are chain history rather than bytes this
    // kernel can inspect; the final one is bound to the handed archive below.
    // EV_NOACTION records never extend and do not count as measurement
    // boundaries.
    if event.type != 3 {
      if event.pcr >= 10, event.pcr <= 12 { runtimeMeasurements += 1 }
      switch event.pcr {
      case 8:
        guard event.type == 13, isArchive else {
          return .failure(.unexpectedMeasuredEvent(pcr: 8))
        }
      case 9:
        let isDeveloperMode = matches(event, developerModeMeasurementLabel)
        guard event.type == 13, isConfiguration || isDeveloperMode else {
          return .failure(.unexpectedMeasuredEvent(pcr: 9))
        }
      case 10:
        guard event.type == 13, configurationSeen, !snapshotInEpoch else {
          return .failure(.unexpectedMeasuredEvent(pcr: 10))
        }
        guard softReboot else { return .failure(.unexpectedRuntimeMeasurement(pcr: 10)) }
      case 11:
        guard event.type == 13, configurationSeen, isSystemSnapshot else {
          return .failure(.unexpectedMeasuredEvent(pcr: 11))
        }
        guard softReboot else { return .failure(.unexpectedRuntimeMeasurement(pcr: 11)) }
      default:
        break
      }
      if event.pcr == 11, event.type == 13, isSystemSnapshot {
        snapshotInEpoch = true
      }
      if event.pcr == 12 {
        guard event.type == 13, isSoftReboot, snapshotInEpoch else {
          return .failure(.softRebootMeasurementMalformed)
        }
        for i in 0..<32 { finalSoftRebootDigest[i] = log[event.sha256 + i] }
        softRebootEventCount += 1
        snapshotInEpoch = false
      }
    }
    lastEventWasSoftReboot = event.pcr == 12 && event.type == 13 && isSoftReboot
    configurationImmediatelyPreceded = isConfiguration
    pos = event.payload.upperBound
  }
  guard pos == log.count, nextPCR == 10 else {
    return .failure(.bootSetMeasurementAbsent)
  }
  if softReboot {
    guard softRebootEventCount != 0 else { return .failure(.softRebootMeasurementAbsent) }
    guard lastEventWasSoftReboot else { return .failure(.softRebootMeasurementNotFinal) }
    for i in 0..<32 where finalSoftRebootDigest[i] != archiveDigest[i] {
      return .failure(.softRebootDigestMismatch)
    }
  } else if softRebootEventCount != 0 {
    return .failure(.unexpectedSoftRebootMeasurement)
  }

  let zero = InlineArray<32, UInt8>(repeating: 0)
  var pcr8 = zero
  var pcr9 = zero
  var pcr12 = zero
  for index in [UInt8(8), UInt8(9), UInt8(12)] {
    guard let replayed = replayMeasuredPCR(log, index: index, initial: zero) else {
      return .failure(.logMalformed)
    }
    if requireLivePCRProof {
      guard let live = readPCR(index) else {
        return .failure(.pcrUnreadable(index: index))
      }
      var equal = true
      for i in 0..<32 where replayed[i] != live[i] { equal = false }
      guard equal else { return .failure(.pcrMismatch(index: index)) }
    }
    if index == 8 { pcr8 = replayed }
    else if index == 9 { pcr9 = replayed }
    else { pcr12 = replayed }
  }
  runtimeMeasurementCount?.pointee = runtimeMeasurements
  return .success(
    MeasuredBootEvidence(
      developerMode: developerMode, softReboot: softReboot,
      bootConfigurationDigest: bootConfigurationDigest,
      bootConfigurationDigestIsCurrent: !softReboot,
      pcr8: pcr8, pcr9: pcr9, pcr12: pcr12))
}

/// Verify the handed event log of a DICE secure-element boot against the
/// pinned boot set and the element's public measurement state.
///
/// The TCG log has the same closed shape, digest and soft-reboot rules as a
/// TPM boot because BO-080 deliberately keeps one attestation format for both
/// roots of trust. The machine binding differs. A DICE element has no PCRs to
/// read: tarboot's boot-set and boot-configuration digests are inputs to one
/// compound-device-identifier derivation, with developer mode a second
/// derivation, and every runtime measurement is one later derivation. The
/// kernel cannot recompute the public chain across the pre-handoff firmware
/// measurement prefix, but it can prove exact accounting: the element must be
/// unlocked and its derivation count must be one initial boot derivation,
/// plus one when the verified log records developer mode, plus one for every
/// extended runtime measurement in the continuous history. Anything else is
/// exact divergence between machine measurement state and software evidence.
///
/// The returned PCR values are the logical TCG replay values used by the
/// event-log continuation. On a DICE machine they are not claimed to be live
/// PCRs, because no such registers exist.
@available(macOS 26, *)
@unsafe public func verifyDiceMeasuredBootLog(
  _ log: UnsafeRawBufferPointer, bootSet: UnsafeRawBufferPointer,
  secureElementState state: borrowing SecureElementState, softReboot: Bool = false
) -> Result<MeasuredBootEvidence, DiceMeasuredBootVerificationFailure> {
  var runtimeMeasurements: UInt64 = 0
  let inspected = verifyMeasuredBootLogShape(
    log, bootSet: bootSet, readPCR: { _ in nil }, softReboot: softReboot,
    requireLivePCRProof: false, runtimeMeasurementCount: &runtimeMeasurements)
  let evidence: MeasuredBootEvidence
  switch inspected {
  case .failure(let failure): return .failure(.log(failure))
  case .success(let value): evidence = value
  }
  guard !state.derivationLocked else { return .failure(.derivationLocked) }
  let expected = 1 + (evidence.developerMode ? UInt64(1) : 0) + runtimeMeasurements
  guard UInt64(state.derivations) == expected else {
    return .failure(.derivationCountMismatch(expected: expected, actual: state.derivations))
  }
  return .success(evidence)
}
