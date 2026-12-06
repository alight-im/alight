/// Replay the SHA-256 extend chains of Tarwin's runtime measurement PCRs in
/// one pass over an already well-formed crypto-agile log. Type-3 events are
/// informational no-action records exactly as they are for
/// `replayMeasuredPCR`; every other event on one of the three registers
/// extends that register's chain.
@available(macOS 26, *)
func replayRuntimeMeasurementPCRs(
  _ log: UnsafeRawBufferPointer, format: EventLogFormat
) -> (
  pcr10: InlineArray<32, UInt8>, pcr11: InlineArray<32, UInt8>,
  pcr12: InlineArray<32, UInt8>
)? {
  var pcr10 = InlineArray<32, UInt8>(repeating: 0)
  var pcr11 = InlineArray<32, UInt8>(repeating: 0)
  var pcr12 = InlineArray<32, UInt8>(repeating: 0)
  var pos = format.firstEvent
  while pos < log.count {
    guard let event = format.event(log, at: pos) else { return nil }
    if event.type != 3 {
      var digest = InlineArray<32, UInt8>(repeating: 0)
      for i in 0..<32 { digest[i] = log[event.sha256 + i] }
      switch event.pcr {
      case 10: pcr10 = extendSHA256PCR(previous: pcr10, event: digest)
      case 11: pcr11 = extendSHA256PCR(previous: pcr11, event: digest)
      case 12: pcr12 = extendSHA256PCR(previous: pcr12, event: digest)
      default: break
      }
    }
    pos = event.payload.upperBound
  }
  return pos == log.count ? (pcr10, pcr11, pcr12) : nil
}

/// The machine's one writable continuation of the measured-boot event log.
///
/// Revision 1 of the boot-information block names the handed log's used byte
/// extent but no append capacity, and the handed bytes are immutable handoff
/// evidence. The early-boot composition therefore copies the exact verified
/// prefix into caller-pinned continuation memory with spare capacity and
/// issues this noncopyable owner exactly once. The object tracks the PCR 10,
/// 11 and 12 extend chains established by that prefix, so appending a runtime
/// measurement does not parse or replay the whole log again: admission pays
/// one linear validation and copy, while each measurement costs the input hash,
/// the bounded TPM transaction and the bytes of its own event.
///
/// The caller pins the memory for the life of the kernel and transfers write
/// ownership to this object. Reads through `byteAt` copy individual bytes for
/// attestation and verification without lending the buffer to another writer.
/// A measurement failure is terminal for the same reason as the low-level TPM
/// operations: the machine transaction may have committed even when its answer
/// is uncertain, so continuing the log could make measurements and software
/// disagree.
public struct BootMeasurementLog: ~Copyable, @unchecked Sendable {
  private let base: UnsafeMutableRawPointer
  /// Total pinned continuation capacity in bytes, including the copied prefix.
  public let capacityBytes: Int
  private var state: MeasurementLog
  private let banks: UInt32
  private let digestListBytes: Int
  /// The tracked SHA-256 extend-chain value of PCR 10 after every published
  /// event in this log. It is evidence for measurement ordering, not a
  /// substitute for the live TPM read each transaction performs.
  public private(set) var pcr10: InlineArray<32, UInt8>
  /// The tracked SHA-256 extend-chain value of PCR 11.
  public private(set) var pcr11: InlineArray<32, UInt8>
  /// The tracked SHA-256 extend-chain value of PCR 12.
  public private(set) var pcr12: InlineArray<32, UInt8>

  init(
    base: UnsafeMutableRawPointer, capacityBytes: Int, usedBytes: Int,
    banks: UInt32, digestListBytes: Int,
    pcr10: InlineArray<32, UInt8>, pcr11: InlineArray<32, UInt8>,
    pcr12: InlineArray<32, UInt8>
  ) {
    self.base = base
    self.capacityBytes = capacityBytes
    state = MeasurementLog(used: UInt64(usedBytes), stopped: false)
    self.banks = banks
    self.digestListBytes = digestListBytes
    self.pcr10 = pcr10
    self.pcr11 = pcr11
    self.pcr12 = pcr12
  }

  /// Bytes of the copied prefix and published events. Unwritten spare
  /// capacity is never part of the log.
  public var usedBytes: UInt64 { state.used }

  /// Whether an uncertain or terminal measurement failure has closed the log.
  public var stopped: Bool { state.stopped }

  private var bytes: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: base, count: capacityBytes)
  }

  /// Copy one byte of the published log. No caller receives the writable
  /// buffer itself, so this read cannot manufacture a second writer.
  public func byteAt(_ offset: UInt64) -> UInt8? {
    guard offset < state.used, offset <= UInt64(Int.max) else { return nil }
    return base.load(fromByteOffset: Int(offset), as: UInt8.self)
  }

  /// Measure but do not authorize or enter one early process image.
  ///
  /// The caller supplies the exact immutable authorized image bounded by
  /// platform policy and serializes TPM access. The image is hashed once as
  /// required by the measurement itself; the log prefix is not replayed or
  /// reparsed because continuation admission already validated it and this
  /// object owns the memory. The event is published only after the TPM's
  /// sequence digest proves the same SHA-256 image digest and the live PCR
  /// proves the tracked post-extension value. Any failure stops the log.
  @available(macOS 26, *)
  @unsafe public mutating func measureEarlyProcess<P: TpmPort>(
    _ image: UnsafeRawBufferPointer, port: inout P, label: StaticString
  ) -> Bool {
    var digest = InlineArray<32, UInt8>(repeating: 0)
    if validMeasurementInput(image) { digest = firmwareSHA256(image) }
    let expected = PCR10Expectation(
      imageSHA256: digest, previousPCR: pcr10,
      replayedPCR: extendSHA256PCR(previous: pcr10, event: digest))
    let before = pcr10
    let continuationBase = base
    let continuationCapacity = capacityBytes
    let logBuffer = UnsafeMutableRawBufferPointer(
      start: continuationBase, count: continuationCapacity)
    let logBanks = banks
    let logDigestListBytes = digestListBytes
    let completed = measureEarlyProcessInValidatedLog(
      image, expected: expected, port: &port, state: &state, log: logBuffer,
      label: label, banks: logBanks, digestListBytes: logDigestListBytes)
    if completed {
      pcr10 = extendSHA256PCR(previous: before, event: digest)
    }
    return completed
  }

  /// Measure a system snapshot only when its observed root is exactly the
  /// root the authenticated boot set named. The caller independently pins the
  /// snapshot through mount; this operation performs no mount authorization.
  /// Root measurements use Tarwin's single-SHA-256-bank runtime form because
  /// their input is already one SHA-256 root digest rather than bytes a TPM
  /// hash sequence can extend into every bank.
  @available(macOS 26, *)
  @unsafe public mutating func measureSystemSnapshotRoot<P: TpmPort>(
    expected: borrowing InlineArray<32, UInt8>, observed: borrowing InlineArray<32, UInt8>,
    port: inout P, label: StaticString
  ) -> Bool {
    guard !state.stopped else { return false }
    var difference: UInt8 = 0
    for i in 0..<32 { difference |= expected[i] ^ observed[i] }
    guard banks == 2, difference == 0 else {
      state.stop()
      return false
    }
    let continuationBase = base
    let continuationCapacity = capacityBytes
    let logBuffer = UnsafeMutableRawBufferPointer(
      start: continuationBase, count: continuationCapacity)
    guard let after = measureRootInValidatedSHA256Log(
      .systemSnapshot, digest: observed, before: pcr11, port: &port,
      state: &state, log: logBuffer, label: label)
    else { return false }
    pcr11 = after
    return true
  }

  /// Measure the exact authorized and retained boot-set bytes before a soft
  /// reboot. The caller authenticates and pins those bytes through reboot and
  /// keeps them disjoint from the TPM transaction buffer. This operation only
  /// measures; it never authorizes or enters the next kernel.
  @available(macOS 26, *)
  @unsafe public mutating func measureSoftRebootBootSet<P: TpmPort>(
    archive: UnsafeRawBufferPointer, port: inout P, label: StaticString
  ) -> Bool {
    guard !state.stopped else { return false }
    let continuationBase = base
    let continuationCapacity = capacityBytes
    let logBuffer = UnsafeMutableRawBufferPointer(
      start: continuationBase, count: continuationCapacity)
    guard banks == 2, validMeasurementInput(archive),
      disjointBootBuffers(archive, destination: logBuffer)
    else {
      state.stop()
      return false
    }
    let digest = firmwareSHA256(archive)
    guard let after = measureRootInValidatedSHA256Log(
      .softReboot, digest: digest, before: pcr12, port: &port,
      state: &state, log: logBuffer, label: label)
    else { return false }
    pcr12 = after
    return true
  }
}
