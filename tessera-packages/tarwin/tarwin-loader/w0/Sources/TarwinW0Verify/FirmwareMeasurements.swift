import TarwinBoot

/// The exact reason the handed-off firmware measurement log cannot be used
/// as evidence for an authorized W1 boot set.
public enum W1FirmwareMeasurementFailure: Error, Equatable {
  /// The log is not a well-formed crypto-agile log or does not walk exactly
  /// to its end.
  case logMalformed
  /// The boot-set and boot-configuration measurements are absent,
  /// duplicated, out of order, on the wrong registers or not extend events.
  case bootSetMeasurementAbsent
  /// The boot-set event carries a digest of bytes other than the exact
  /// archive that was authorized.
  case archiveDigestMismatch
  /// The boot-configuration event carries a digest of bytes other than the
  /// exact authorized `boot.json` member.
  case configurationDigestMismatch
  /// The developer-mode statement appears in any position, count or digest
  /// but exactly once directly behind the boot configuration with the fixed
  /// digest.
  case developerModeMeasurementMalformed
  /// The live PCR read produced no value.
  case pcrUnreadable(index: UInt8)
  /// The complete replay of the log disagrees with the live PCR.
  case pcrMismatch(index: UInt8)
}

/// Measured-boot evidence admitted for a W1 user boot set. `logSHA256` binds
/// the exact verified prefix bytes. PCR 8 and 9 are the complete-log replay
/// values after equality with the live registers; `pcr10BeforeInit` is the
/// replayed value the kernel must extend with the authorized init image's
/// digest before entry.
public struct W1FirmwareMeasurementEvidence {
  public let developerMode: Bool
  public let logSHA256: InlineArray<32, UInt8>
  public let pcr8, pcr9, pcr10BeforeInit: InlineArray<32, UInt8>
}

private func measurementLabel(
  _ log: UnsafeRawBufferPointer, _ event: EventLogFormat.Entry, _ label: StaticString
) -> Bool {
  guard label.utf8CodeUnitCount == event.payload.count else { return false }
  for at in 0..<event.payload.count
  where log[event.payload.lowerBound + at] != label.utf8Start[at] {
    return false
  }
  return true
}

private func measurementDigestEqual(
  _ log: UnsafeRawBufferPointer, _ event: EventLogFormat.Entry,
  _ expected: InlineArray<32, UInt8>
) -> Bool {
  for at in 0..<32 where log[event.sha256 + at] != expected[at] { return false }
  return true
}

/// Verification over digests already authenticated as archive and boot.json
/// measurements. Kept inside the module so public callers must bind the log
/// to an authorized `W1BootSet` rather than supplying unauthenticated bytes.
func verifyW1FirmwareMeasurements(
  log: UnsafeRawBufferPointer,
  archiveSHA256: InlineArray<32, UInt8>, configurationSHA256: InlineArray<32, UInt8>,
  readPCR: (UInt8) -> InlineArray<32, UInt8>?
) -> Result<W1FirmwareMeasurementEvidence, W1FirmwareMeasurementFailure> {
  guard let format = EventLogFormat(log),
    let developerDigest = developerModeMeasurementDigest()
  else { return .failure(.logMalformed) }

  var position = format.firstEvent
  var nextMeasurement: UInt32 = 8
  var configurationSeen = false
  var configurationEnd = 0
  var developerMode = false
  while position < log.count {
    guard let event = format.event(log, at: position) else {
      return .failure(.logMalformed)
    }
    let archive = measurementLabel(log, event, "Tarwin boot set")
    let configuration = measurementLabel(log, event, "Tarwin boot configuration")
    if archive || configuration {
      guard event.type == 13, event.pcr == nextMeasurement,
        event.pcr == (archive ? 8 : 9)
      else { return .failure(.bootSetMeasurementAbsent) }
      if archive {
        guard measurementDigestEqual(log, event, archiveSHA256) else {
          return .failure(.archiveDigestMismatch)
        }
      } else {
        guard measurementDigestEqual(log, event, configurationSHA256) else {
          return .failure(.configurationDigestMismatch)
        }
        configurationSeen = true
        configurationEnd = event.payload.upperBound
      }
      nextMeasurement += 1
    }
    if measurementLabel(log, event, developerModeMeasurementLabel) {
      guard event.type == 13, event.pcr == 9, configurationSeen, !developerMode,
        position == configurationEnd,
        measurementDigestEqual(log, event, developerDigest)
      else { return .failure(.developerModeMeasurementMalformed) }
      developerMode = true
    }
    position = event.payload.upperBound
  }
  guard position == log.count, nextMeasurement == 10 else {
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
    for at in 0..<32 where replayed[at] != live[at] { equal = false }
    guard equal else { return .failure(.pcrMismatch(index: index)) }
    if index == 8 { pcr8 = replayed } else { pcr9 = replayed }
  }
  guard let pcr10 = replayMeasuredPCR(log, index: 10, initial: zero) else {
    return .failure(.logMalformed)
  }
  return .success(
    W1FirmwareMeasurementEvidence(
      developerMode: developerMode, logSHA256: measurementDigest(log),
      pcr8: pcr8, pcr9: pcr9, pcr10BeforeInit: pcr10))
}

extension W1BootSet {
  /// Verify the handed-off firmware event log against this authorized boot
  /// set and the machine's live PCRs.
  ///
  /// The log is walked once, exactly to its end. It must record exactly one
  /// extend event labelled `Tarwin boot set` on PCR 8 followed by exactly one
  /// labelled `Tarwin boot configuration` on PCR 9; their SHA-256 bank
  /// digests must be this set's authenticated archive and authorized
  /// `boot.json` digests respectively. The developer-mode statement must be
  /// absent or exactly once directly behind the configuration. PCRs 8 and 9
  /// are then replayed over the complete log and compared with the live
  /// values the caller reads through `readPCR`: replay alone is never
  /// authentication. PCR 10 is replayed but not compared, because the kernel
  /// has not yet extended it with this set's init image. The evidence carries
  /// the verified log's digest so the pre-entry measurement can bind the same
  /// exact prefix, but this neither measures init nor publishes the log.
  public func verifyFirmwareMeasurements(
    log: UnsafeRawBufferPointer,
    readPCR: (UInt8) -> InlineArray<32, UInt8>?
  ) -> Result<W1FirmwareMeasurementEvidence, W1FirmwareMeasurementFailure> {
    verifyW1FirmwareMeasurements(
      log: log, archiveSHA256: archiveSHA256, configurationSHA256: configurationSHA256,
      readPCR: readPCR)
  }
}
