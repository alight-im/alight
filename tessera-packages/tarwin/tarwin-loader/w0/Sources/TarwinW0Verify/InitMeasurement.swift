import TarwinBoot

// The W1 init measurement is the boundary after firmware-measurement
// verification and before the first user thread may run (Tarwin.md section
// 6.4 rule 2). The boot-set verifier has already bound the immutable init
// member and its SHA-256 bank digest; this composition uses that digest for
// the expectation instead of trusting a digest supplied beside the log.

@available(macOS 26, *)
func w1InitMeasurementExpectation(
  imageSHA256: InlineArray<32, UInt8>, logPrefix: UnsafeRawBufferPointer,
  evidence: W1FirmwareMeasurementEvidence
) -> PCR10Expectation? {
  let zero = InlineArray<32, UInt8>(repeating: 0)
  let logDigest = measurementDigest(logPrefix)
  guard let pcr8 = replayMeasuredPCR(logPrefix, index: 8, initial: zero),
    let pcr9 = replayMeasuredPCR(logPrefix, index: 9, initial: zero),
    let pcr10 = replayMeasuredPCR(logPrefix, index: 10, initial: zero)
  else { return nil }
  var exact = true
  for i in 0..<32 {
    exact = exact && logDigest[i] == evidence.logSHA256[i] && pcr8[i] == evidence.pcr8[i]
      && pcr9[i] == evidence.pcr9[i] && pcr10[i] == evidence.pcr10BeforeInit[i]
  }
  guard exact else { return nil }
  return PCR10Expectation(
    imageSHA256: imageSHA256, previousPCR: evidence.pcr10BeforeInit,
    replayedPCR: extendSHA256PCR(previous: evidence.pcr10BeforeInit, event: imageSHA256))
}

@available(macOS 26, *)
@unsafe func w1MeasureInitForEntry<P: TpmPort>(
  image: UnsafeRawBufferPointer, imageSHA256: InlineArray<32, UInt8>,
  evidence: W1FirmwareMeasurementEvidence, port: inout P,
  state: inout MeasurementLog, log: UnsafeMutableRawBufferPointer
) -> Bool {
  guard state.used <= UInt64(log.count), state.used <= UInt64(Int.max) else { return false }
  let whole = UnsafeRawBufferPointer(log)
  let prefix = UnsafeRawBufferPointer(rebasing: whole[..<Int(state.used)])
  guard let expected = w1InitMeasurementExpectation(
    imageSHA256: imageSHA256, logPrefix: prefix, evidence: evidence)
  else { return false }
  return measureEarlyProcess(
    image, expected: expected, port: &port, state: &state, log: log,
    label: "tessera.init")
}

extension W1BootSet {
  /// Derive the exact PCR 10 transaction for this set's authorized init
  /// member. `logPrefix` is the protected event log's current published
  /// prefix, never the spare capacity behind it. The evidence must have come
  /// from `verifyFirmwareMeasurements` for the same log: the exact digest
  /// and replayed PCR values are compared again here so evidence of one log
  /// cannot measure init into another. Nil means the inputs do not belong
  /// together; no TPM transaction or log mutation has been attempted.
  @available(macOS 26, *)
  public func initMeasurementExpectation(
    logPrefix: UnsafeRawBufferPointer,
    evidence: W1FirmwareMeasurementEvidence
  ) -> PCR10Expectation? {
    w1InitMeasurementExpectation(
      imageSHA256: initSHA256, logPrefix: logPrefix, evidence: evidence)
  }

  /// Measure this set's init image into PCR 10 and append its event to the
  /// protected log, exactly once before entry.
  ///
  /// `log` is the writable protected log allocation whose first `state.used`
  /// bytes are the published prefix verified with `evidence`; the rest is
  /// exclusive spare capacity. The event label is the member name
  /// `tessera.init`. Nil means the measurement did not complete and the image
  /// must not be entered. If the evidence and prefix do not belong together,
  /// nothing is attempted and `state` is unchanged. Once the TPM transaction
  /// begins, failure follows `measureEarlyProcess`: the log is stopped rather
  /// than continued behind a measurement of unknown outcome. A successful
  /// result is opaque typestate proof bound to this archive; the initial-entry
  /// gate requires that value, not a digest supplied beside the log.
  @available(macOS 26, *)
  @unsafe public func measureInitForEntry<P: TpmPort>(
    evidence: W1FirmwareMeasurementEvidence, port: inout P,
    state: inout MeasurementLog, log: UnsafeMutableRawBufferPointer
  ) -> W1InitMeasurementProof? {
    guard w1MeasureInitForEntry(
      image: process.bytes, imageSHA256: initSHA256, evidence: evidence,
      port: &port, state: &state, log: log)
    else { return nil }
    return W1InitMeasurementProof(archiveSHA256: archiveSHA256)
  }
}
