import TarwinBoot
import TarwinSecurity

public enum MeasuredBootRejection: Error, Equatable, Sendable {
  case malformedLog
  case invalidBootSetEvent
  case invalidBootConfigurationEvent
  case invalidDeveloperModeEvent
  case invalidEarlyProcessEvent
  case invalidSystemSnapshotEvent
  case invalidSoftRebootEvent
  case unexpectedMeasuredEvent
  case incompleteBootChain
  case livePCRMismatch
  case invalidPCRReadResponse
  case tpmPCRReadError
}

/// The verified result of replaying a complete TCG measurement log.
///
/// Counts are part of the evidence: PCR 10 and PCR 11 are extend chains, so
/// their final values depend on every early process, mounted snapshot and
/// soft reboot since the firmware boot. A verifier must therefore validate
/// the sequence, not merely hash every event it finds.
public struct MeasuredBootVerification: Equatable, Sendable {
  public let pcrs: AttestationPCRState
  public let earlyProcessCount: Int
  public let systemSnapshotCount: Int
  public let softRebootCount: Int
  public let developerModeMeasured: Bool
  /// The authenticated process count of the kernel epoch the log ends in, and
  /// how many of those measurements were present. In a successful verification
  /// they are equal; carrying both makes that completeness explicit.
  public let currentEpochEarlyProcessCount: Int
  public let currentEpochEarlyProcessesMeasured: Int

  public var measurements: BootMeasurements { pcrs.bootMeasurements }
}

func eventPayloadIs(
  _ log: UnsafeRawBufferPointer, _ event: EventLogFormat.Entry, _ label: StaticString
) -> Bool {
  guard event.payload.count == label.utf8CodeUnitCount else { return false }
  for index in 0..<event.payload.count
  where log[event.payload.lowerBound + index] != label.utf8Start[index] {
    return false
  }
  return true
}

func eventDigest(
  _ log: UnsafeRawBufferPointer, _ event: EventLogFormat.Entry
) -> InlineArray<32, UInt8> {
  var digest = InlineArray<32, UInt8>(repeating: 0)
  for index in 0..<32 { digest[index] = log[event.sha256 + index] }
  return digest
}

func sameDigest(
  _ left: InlineArray<32, UInt8>, _ right: InlineArray<32, UInt8>
) -> Bool {
  for index in 0..<32 where left[index] != right[index] { return false }
  return true
}

func pcr(of event: EventLogFormat.Entry) -> AttestationPCR? {
  switch event.pcr {
  case 8: return .bootSet
  case 9: return .bootConfiguration
  case 10: return .earlyProcesses
  case 11: return .systemSnapshot
  case 12: return .softRebootBootSet
  default: return nil
  }
}

/// Verify the measured-boot meaning of a complete crypto-agile TCG event log
/// and replay SHA-256 PCRs 8 through 12 from their cold-boot zero values.
///
/// PCRs 8 through 12 are Tarwin's exact-software registers. An extend event
/// on one of them is accepted only as the measurement the specification
/// assigns to that register:
///
/// - PCR 8: exactly one `Tarwin boot set` EV_IPL event with the supplied
///   boot-set digest;
/// - PCR 9: exactly one `Tarwin boot configuration` event with the supplied
///   configuration digest, followed immediately in Tarwin measurement order
///   by the fixed developer-mode statement when `expectDeveloperMode` is
///   true;
/// - PCR 10: the early-process image digests of the current kernel epoch, in
///   boot-set order and before any snapshot of that epoch is measured;
/// - PCR 11: `Tarwin system snapshot` events whose digests the caller
///   authenticates in sequence (the first of a kernel epoch only after every
///   early process of that epoch; later ones include live activations);
/// - PCR 12: `Tarwin soft reboot boot set` events whose digests the caller
///   authenticates in sequence. Each starts a new kernel epoch, whose early
///   processes and first system snapshot must again be in order.
///
/// Events for other PCRs are outside Tarwin's measurement contract and do
/// not take part in the replay. EV_NOACTION records never extend a PCR and
/// are ignored. A malformed record, an unknown extend event on PCRs 8-12, a
/// missing input, a digest mismatch or a log ending while a soft-rebooted
/// kernel is still incomplete is a rejection, never a partial success.
///
/// The callbacks are authentication hooks, not policy stored here: their
/// answers must come from the verified boot set, the mounted TRFS root and
/// the update chain. This function then proves that exactly those inputs are
/// what the log describes.
public func verifyMeasuredBootLog(
  _ log: UnsafeRawBufferPointer,
  bootSetDigest: InlineArray<32, UInt8>,
  bootConfigurationDigest: InlineArray<32, UInt8>,
  expectDeveloperMode: Bool,
  earlyProcessCount: (_ epoch: Int) -> Int,
  earlyProcessDigest: (_ epoch: Int, _ index: Int) -> InlineArray<32, UInt8>?,
  systemSnapshotDigest: (_ sequenceIndex: Int) -> InlineArray<32, UInt8>?,
  softRebootBootSetDigest: (_ sequenceIndex: Int) -> InlineArray<32, UInt8>?
) -> Result<MeasuredBootVerification, MeasuredBootRejection> {
  guard let format = EventLogFormat(log) else { return .failure(.malformedLog) }

  var pcrs = AttestationPCRState()
  var sawBootSet = false
  var sawConfiguration = false
  var developerModeSeen = false
  var configurationImmediatelyBefore = false
  var epoch = 0
  var processCount = earlyProcessCount(0)
  var processIndex = 0
  var processesMeasured = 0
  var snapshotCount = 0
  var snapshotInEpoch = false
  var softRebootCount = 0

  var position = format.firstEvent
  while position < log.count {
    guard let event = format.event(log, at: position) else {
      return .failure(.malformedLog)
    }
    defer { position = event.payload.upperBound }

    // EV_NOACTION is a log record only; TPM PCR replay does not extend for it.
    if event.type == 3 { continue }
    guard let measuredPCR = pcr(of: event) else { continue }
    let digest = eventDigest(log, event)

    switch measuredPCR {
    case .bootSet:
      guard event.type == 13, !sawBootSet, !sawConfiguration, processesMeasured == 0,
        snapshotCount == 0, softRebootCount == 0,
        eventPayloadIs(log, event, "Tarwin boot set"),
        sameDigest(digest, bootSetDigest)
      else { return .failure(.invalidBootSetEvent) }
      sawBootSet = true
      configurationImmediatelyBefore = false

    case .bootConfiguration:
      if eventPayloadIs(log, event, "Tarwin boot configuration") {
        guard event.type == 13, sawBootSet, !sawConfiguration, epoch == 0,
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

    case .earlyProcesses:
      guard event.type == 13, sawConfiguration,
        !expectDeveloperMode || developerModeSeen,
        snapshotCount == 0 || !snapshotInEpoch,
        processIndex < processCount,
        let expected = earlyProcessDigest(epoch, processIndex),
        sameDigest(digest, expected)
      else { return .failure(.invalidEarlyProcessEvent) }
      processIndex += 1
      processesMeasured += 1
      configurationImmediatelyBefore = false

    case .systemSnapshot:
      guard event.type == 13, sawConfiguration, processIndex == processCount,
        eventPayloadIs(log, event, "Tarwin system snapshot"),
        let expected = systemSnapshotDigest(snapshotCount),
        sameDigest(digest, expected)
      else { return .failure(.invalidSystemSnapshotEvent) }
      snapshotCount += 1
      snapshotInEpoch = true
      configurationImmediatelyBefore = false

    case .softRebootBootSet:
      guard event.type == 13, snapshotInEpoch,
        eventPayloadIs(log, event, "Tarwin soft reboot boot set"),
        let expected = softRebootBootSetDigest(softRebootCount),
        sameDigest(digest, expected)
      else { return .failure(.invalidSoftRebootEvent) }
      softRebootCount += 1
      epoch += 1
      processCount = earlyProcessCount(epoch)
      processIndex = 0
      snapshotInEpoch = false
      configurationImmediatelyBefore = false
    }

    pcrs.extend(measuredPCR, with: digest)
  }

  guard position == log.count else { return .failure(.malformedLog) }
  guard sawBootSet, sawConfiguration, (!expectDeveloperMode || developerModeSeen),
    processIndex == processCount, snapshotInEpoch
  else { return .failure(.incompleteBootChain) }

  return .success(
    MeasuredBootVerification(
      pcrs: pcrs,
      earlyProcessCount: processesMeasured,
      systemSnapshotCount: snapshotCount,
      softRebootCount: softRebootCount,
      developerModeMeasured: developerModeSeen,
      currentEpochEarlyProcessCount: processCount,
      currentEpochEarlyProcessesMeasured: processIndex))
}

/// Verify a TPM platform's live PCR snapshot against the independent replay.
/// DICE platforms do not have these registers; their evidence is validated
/// through the certified derivation chain instead, so this PCR check is
/// deliberately a separate operation rather than a hidden optional inside
/// log validation.
public func verifyMeasuredBootTPMPCRs(
  _ verification: MeasuredBootVerification, live: AttestationPCRState
) -> Result<MeasuredBootVerification, MeasuredBootRejection> {
  validAttestationPCRs(live: live, replayed: verification.pcrs)
    ? .success(verification) : .failure(.livePCRMismatch)
}

/// SHA-256 of the fixed developer-mode statement of decision BO-077. The
/// helper lives here so validators do not duplicate the constant's encoding.
public func tarwinDeveloperModeDigest() -> InlineArray<32, UInt8>? {
  var result = InlineArray<32, UInt8>(repeating: 0)
  let label = developerModeMeasurementLabel
  let bytes = UnsafeRawBufferPointer(
    start: label.utf8Start, count: label.utf8CodeUnitCount)
  guard !bytes.isEmpty else { return nil }
  withUnsafeMutableBytes(of: &result) { output in
    sha256(bytes, into: output)
  }
  return result
}
