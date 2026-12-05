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
  /// the one in memory: exact substitution evidence.
  case bootSetDigestMismatch
  /// The developer-mode statement appears in any position, count or digest
  /// but exactly once directly behind the boot configuration with the fixed
  /// statement's own digest.
  case developerModeMeasurementMalformed
  /// The live PCR read for this index produced no value. Verification
  /// cannot substitute the replay for the machine's own answer.
  case pcrUnreadable(index: UInt8)
  /// The complete replay of the log for this PCR disagrees with the live
  /// register. The machine's measurements are not what the handed log
  /// records, so at least one of them is not evidence of this boot.
  case pcrMismatch(index: UInt8)
}

/// The composition's measured-boot evidence: whether the verified log
/// records a developer-mode boot and the exact PCR 8 and 9 values the
/// complete log replays to, proven equal to the live registers at admission.
public struct MeasuredBootEvidence {
  public var developerMode: Bool
  public var pcr8: InlineArray<32, UInt8>
  public var pcr9: InlineArray<32, UInt8>

  public init(
    developerMode: Bool, pcr8: InlineArray<32, UInt8>, pcr9: InlineArray<32, UInt8>
  ) {
    self.developerMode = developerMode
    self.pcr8 = pcr8
    self.pcr9 = pcr9
  }
}

/// Verify one pinned handed-off event log against the pinned boot set it
/// must measure and the machine's live PCRs.
///
/// The log is walked exactly once: it must be a well-formed crypto-agile
/// log walking exactly to its end, recording exactly one "Tarwin boot set"
/// measurement of the handed boot-set bytes on PCR 8 followed by exactly
/// one "Tarwin boot configuration" measurement on PCR 9, with the
/// developer-mode statement absent or exactly once directly behind the
/// configuration carrying the fixed statement's digest. PCRs 8 and 9 are
/// then replayed from their zero initial values over the complete log and
/// each must equal the caller's live read of the same register: replay
/// alone never authenticates anything, because a substituted log replays to
/// substituted values. `readPCR` answers the live SHA-256 register value
/// for indices 8 and 9 or nothing when the TPM read fails.
@unsafe public func verifyMeasuredBootLog(
  _ log: UnsafeRawBufferPointer, bootSet: UnsafeRawBufferPointer,
  readPCR: (UInt8) -> InlineArray<32, UInt8>?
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
  var developerMode = false
  while pos < log.count {
    guard let event = format.event(log, at: pos) else { return .failure(.logMalformed) }
    let isArchive = matches(event, "Tarwin boot set")
    let isConfiguration = matches(event, "Tarwin boot configuration")
    if isArchive || isConfiguration {
      guard event.type == 13, event.pcr == nextPCR, event.pcr == (isArchive ? 8 : 9)
      else { return .failure(.bootSetMeasurementAbsent) }
      if isArchive {
        for i in 0..<32 where log[event.sha256 + i] != archiveDigest[i] {
          return .failure(.bootSetDigestMismatch)
        }
      }
      if isConfiguration { configurationSeen = true }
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
    configurationImmediatelyPreceded = isConfiguration
    pos = event.payload.upperBound
  }
  guard pos == log.count, nextPCR == 10 else {
    return .failure(.bootSetMeasurementAbsent)
  }
  let zero = InlineArray<32, UInt8>(repeating: 0)
  var pcr8 = zero
  var pcr9 = zero
  for index in [UInt8(8), UInt8(9)] {
    guard let replayed = replayMeasuredPCR(log, index: index, initial: zero) else {
      return .failure(.logMalformed)
    }
    guard let live = readPCR(index) else {
      return .failure(.pcrUnreadable(index: index))
    }
    var equal = true
    for i in 0..<32 where replayed[i] != live[i] { equal = false }
    guard equal else { return .failure(.pcrMismatch(index: index)) }
    if index == 8 { pcr8 = replayed } else { pcr9 = replayed }
  }
  return .success(MeasuredBootEvidence(developerMode: developerMode, pcr8: pcr8, pcr9: pcr9))
}
