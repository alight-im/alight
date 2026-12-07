import KCore

/// Byte-buffer adapter over the continuation's pinned memory. The object
/// itself lends no writable pointer to measurement code; this value exposes
/// only bounded ordered byte writes through the `ByteBuffer` contract.
private struct ContinuationMeasurementBuffer: ByteBuffer {
  let bytes: UnsafeMutableRawBufferPointer

  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 { UInt64(bytes.count) }

  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }

  @_semantics("tarwin.context.any")
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
}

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

/// Why the continuation's geometry refuses an early-process measurement
/// before any TPM command or log byte is attempted. These are caller or
/// memory-shape refusals, not uncertain machine transactions; a composition
/// validates them pre-flight so they never stop the machine's measurement log.
public enum EarlyProcessMeasurementRejection: Equatable, Sendable {
  case logStopped
  /// DICE runtime evidence is SHA-256 only. A continuation of a multi-bank
  /// firmware log is valid history, but a secure-element derivation cannot
  /// manufacture digests for banks whose measurements were never taken.
  case unsupportedDigestBank
  case invalidImage
  case imageOverlapsLog
  case tpmWindowTooSmall
  case invalidLabel
  case insufficientLogCapacity(required: Int, available: Int)
}

/// Why the continuation's geometry refuses a system-root measurement before
/// any TPM command or log byte is attempted. Root digests are fixed-size
/// values, so these cases cover only machine-log state, digest-bank shape,
/// transaction-window size and event capacity.
public enum SystemRootMeasurementRejection: Equatable, Sendable {
  case logStopped
  /// Root measurement writes Tarwin's single-SHA-256-bank runtime event
  /// form. A continuation of a multi-bank firmware log is structurally valid
  /// evidence, but this runtime mechanism cannot append the same root digest
  /// to banks whose measurements were never taken.
  case unsupportedDigestBank
  case tpmWindowTooSmall
  case invalidLabel
  case insufficientLogCapacity(required: Int, available: Int)
}

/// Why the continuation's geometry refuses a soft-reboot boot-set
/// measurement before any TPM command or log byte is attempted. Unlike the
/// fixed-size root digest input, the archive is measured byte input, so its
/// nonempty bounded extent and disjointness from the writable log are exact
/// caller-shape evidence. These cases are pre-machine refusals: correcting
/// them must never stop the machine's one measurement log.
public enum SoftRebootMeasurementRejection: Equatable, Sendable {
  case logStopped
  /// Runtime root measurements use Tarwin's single-SHA-256-bank event form;
  /// a multi-bank firmware prefix is valid history but cannot receive a
  /// digest only measured in one bank.
  case unsupportedDigestBank
  case invalidArchive
  case archiveOverlapsLog
  case tpmWindowTooSmall
  case invalidLabel
  case insufficientLogCapacity(required: Int, available: Int)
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

  /// Validate every measurement input whose shape the caller can correct
  /// before a machine transaction begins. The composition uses this as a
  /// pre-flight: bad geometry must never consume or stop the one measurement
  /// log, while a TPM failure after validation remains terminal uncertainty.
  func earlyProcessMeasurementRejection<L: ByteSource>(
    image: UnsafeRawBufferPointer, label: L, portByteCount: UInt64
  ) -> EarlyProcessMeasurementRejection? {
    guard !state.stopped else { return .logStopped }
    guard validMeasurementInput(image) else { return .invalidImage }
    guard disjointBootBuffers(image, destination: bytes) else { return .imageOverlapsLog }
    guard portByteCount >= 256 else { return .tpmWindowTooSmall }
    let labelBytes = label.byteCount()
    guard labelBytes >= 1, labelBytes <= 256 else { return .invalidLabel }
    guard state.used <= UInt64(capacityBytes) else { return .insufficientLogCapacity(required: Int.max, available: 0) }
    let available = capacityBytes - Int(state.used)
    let required = 12 + digestListBytes + Int(labelBytes)
    guard required <= available else {
      return .insufficientLogCapacity(required: required, available: available)
    }
    return nil
  }

  /// Validate every system-root measurement input whose shape can be known
  /// before a machine transaction begins. Boot composition uses this as a
  /// pre-flight: a wrong-size TPM window or insufficient continuation capacity
  /// must never consume or stop the one measurement log, while a TPM failure
  /// after validation remains terminal uncertainty.
  func systemRootMeasurementRejection(
    labelByteCount: UInt64, portByteCount: UInt64
  ) -> SystemRootMeasurementRejection? {
    guard !state.stopped else { return .logStopped }
    guard banks == 2 else { return .unsupportedDigestBank }
    guard portByteCount >= 65 else { return .tpmWindowTooSmall }
    guard labelByteCount >= 1, labelByteCount <= 256 else { return .invalidLabel }
    guard state.used <= UInt64(capacityBytes) else {
      return .insufficientLogCapacity(required: Int.max, available: 0)
    }
    let available = capacityBytes - Int(state.used)
    let required = 12 + digestListBytes + Int(labelByteCount)
    guard required <= available else {
      return .insufficientLogCapacity(required: required, available: available)
    }
    return nil
  }

  /// Validate every soft-reboot boot-set measurement input whose shape can
  /// be known before a machine transaction begins. Verification of the new
  /// archive remains the update composition's separate proof; this preflight
  /// covers only measurement geometry so a malformed extent, overlap,
  /// wrong-size TPM window or insufficient continuation capacity never
  /// consumes or stops the one measurement log.
  func softRebootMeasurementRejection(
    archive: UnsafeRawBufferPointer, labelByteCount: UInt64, portByteCount: UInt64
  ) -> SoftRebootMeasurementRejection? {
    guard !state.stopped else { return .logStopped }
    guard banks == 2 else { return .unsupportedDigestBank }
    guard validMeasurementInput(archive) else { return .invalidArchive }
    guard disjointBootBuffers(archive, destination: bytes) else { return .archiveOverlapsLog }
    guard portByteCount >= 65 else { return .tpmWindowTooSmall }
    guard labelByteCount >= 1, labelByteCount <= 256 else { return .invalidLabel }
    guard state.used <= UInt64(capacityBytes) else {
      return .insufficientLogCapacity(required: Int.max, available: 0)
    }
    let available = capacityBytes - Int(state.used)
    let required = 12 + digestListBytes + Int(labelByteCount)
    guard required <= available else {
      return .insufficientLogCapacity(required: required, available: available)
    }
    return nil
  }

  /// Validate the geometry of a DICE early-process measurement before the
  /// secure element is touched. Unlike the TPM form there is no transaction
  /// window to size, but the continuation must be single-SHA-256-bank because
  /// one software digest is the whole measurement evidence.
  func diceEarlyProcessMeasurementRejection<L: ByteSource>(
    image: UnsafeRawBufferPointer, label: L
  ) -> EarlyProcessMeasurementRejection? {
    guard !state.stopped else { return .logStopped }
    guard banks == 2 else { return .unsupportedDigestBank }
    guard validMeasurementInput(image) else { return .invalidImage }
    guard disjointBootBuffers(image, destination: bytes) else { return .imageOverlapsLog }
    let labelBytes = label.byteCount()
    guard labelBytes >= 1, labelBytes <= 256 else { return .invalidLabel }
    guard state.used <= UInt64(capacityBytes) else {
      return .insufficientLogCapacity(required: Int.max, available: 0)
    }
    let available = capacityBytes - Int(state.used)
    let required = 12 + digestListBytes + Int(labelBytes)
    guard required <= available else {
      return .insufficientLogCapacity(required: required, available: available)
    }
    return nil
  }

  /// Validate the geometry of a DICE system-root measurement before the
  /// secure element is touched.
  func diceSystemRootMeasurementRejection(
    labelByteCount: UInt64
  ) -> SystemRootMeasurementRejection? {
    guard !state.stopped else { return .logStopped }
    guard banks == 2 else { return .unsupportedDigestBank }
    guard labelByteCount >= 1, labelByteCount <= 256 else { return .invalidLabel }
    guard state.used <= UInt64(capacityBytes) else {
      return .insufficientLogCapacity(required: Int.max, available: 0)
    }
    let available = capacityBytes - Int(state.used)
    let required = 12 + digestListBytes + Int(labelByteCount)
    guard required <= available else {
      return .insufficientLogCapacity(required: required, available: available)
    }
    return nil
  }

  /// Validate the geometry of a DICE soft-reboot boot-set measurement before
  /// the secure element is touched.
  func diceSoftRebootMeasurementRejection(
    archive: UnsafeRawBufferPointer, labelByteCount: UInt64
  ) -> SoftRebootMeasurementRejection? {
    guard !state.stopped else { return .logStopped }
    guard banks == 2 else { return .unsupportedDigestBank }
    guard validMeasurementInput(archive) else { return .invalidArchive }
    guard disjointBootBuffers(archive, destination: bytes) else { return .archiveOverlapsLog }
    guard labelByteCount >= 1, labelByteCount <= 256 else { return .invalidLabel }
    guard state.used <= UInt64(capacityBytes) else {
      return .insufficientLogCapacity(required: Int.max, available: 0)
    }
    let available = capacityBytes - Int(state.used)
    let required = 12 + digestListBytes + Int(labelByteCount)
    guard required <= available else {
      return .insufficientLogCapacity(required: required, available: available)
    }
    return nil
  }

  private func sameMeasurementDigest(
    _ left: borrowing InlineArray<32, UInt8>, _ right: borrowing InlineArray<32, UInt8>
  ) -> Bool {
    var difference: UInt8 = 0
    for index in 0..<32 { difference |= left[index] ^ right[index] }
    return difference == 0
  }

  /// Commit one already shaped runtime measurement through a DICE secure
  /// element and append the matching TCG event. Derivation comes first
  /// because `recordMeasurement` documents the secure element as already
  /// containing the measurement. A false derivation answer is uncertain and
  /// stops the log; after derivation any log or public-chain proof failure is
  /// terminal because measurement and software evidence may already diverge.
  @available(macOS 26, *)
  @unsafe private mutating func commitDiceMeasurement<R: SecureElementRegisters, L: ByteSource>(
    pcr: UInt8, digest: borrowing InlineArray<32, UInt8>,
    secureElement: inout SecureElementMailbox<R>, label: L
  ) -> Bool {
    guard !state.stopped, banks == 2, (10...12).contains(pcr) else { return false }
    let labelBytes = label.byteCount()
    guard labelBytes >= 1, labelBytes <= 256, state.used <= UInt64(capacityBytes) else {
      state.stop()
      return false
    }
    let required = 12 + digestListBytes + Int(labelBytes)
    guard required <= capacityBytes - Int(state.used) else {
      state.stop()
      return false
    }

    let digestCopy = copy digest
    var input = InlineArray<65, UInt8>(repeating: 0)
    guard withUnsafeMutableBytes(of: &input, {
      tarwinDiceKernelMeasurementInput(pcr: pcr, eventDigest: digestCopy, into: $0)
    }) else {
      state.stop()
      return false
    }
    guard let before = secureElement.state(), !before.derivationLocked,
      before.derivations != .max,
      let expectedChain = withUnsafeBytes(of: &input, {
        tarwinDiceExtendedMeasurementChain(before: before.chain, input: $0)
      })
    else { return false }

    guard withUnsafeBytes(of: &input, { secureElement.derive($0) }) else {
      state.stop()
      return false
    }

    var window = ContinuationMeasurementBuffer(bytes: bytes)
    let recorded = recordMeasurement(
      state: &state, log: &window, pcr: UInt32(pcr),
      digest: BootMeasurementDigestBytes(digest: digestCopy), event: label)
    guard recorded, let after = secureElement.state(), !after.derivationLocked,
      after.derivations == before.derivations + 1,
      sameMeasurementDigest(after.chain, expectedChain)
    else {
      state.stop()
      return false
    }

    let extended = extendSHA256PCR(
      previous: pcr == 10 ? pcr10 : pcr == 11 ? pcr11 : pcr12, event: digestCopy)
    switch pcr {
    case 10: pcr10 = extended
    case 11: pcr11 = extended
    default: pcr12 = extended
    }
    return true
  }

  /// Measure but do not authorize or enter one early process image whose
  /// event label is already canonical byte evidence. This internal form lets
  /// boot composition use the measured archive's own member-path bytes rather
  /// than a second caller-supplied identity string.
  @available(macOS 26, *)
  @unsafe mutating func measureEarlyProcess<P: TpmPort, L: ByteSource>(
    _ image: UnsafeRawBufferPointer, imageSHA256 digest: borrowing InlineArray<32, UInt8>,
    port: inout P, byteSourceLabel label: L
  ) -> Bool {
    let digestCopy = copy digest
    let expected = PCR10Expectation(
      imageSHA256: digestCopy, previousPCR: pcr10,
      replayedPCR: extendSHA256PCR(previous: pcr10, event: digestCopy))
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
      pcr10 = extendSHA256PCR(previous: before, event: digestCopy)
    }
    return completed
  }

  /// Measure but do not authorize or enter one early process image through a
  /// DICE secure element. The software image digest is canonical TCG evidence;
  /// the secure element receives the domain-separated runtime measurement
  /// before the matching event is appended. Geometry rejection in direct use
  /// is terminal exactly as it is for the TPM form, while boot composition
  /// pre-flights geometry before calling here.
  @available(macOS 26, *)
  @unsafe mutating func measureEarlyProcess<R: SecureElementRegisters, L: ByteSource>(
    _ image: UnsafeRawBufferPointer, imageSHA256 digest: borrowing InlineArray<32, UInt8>,
    secureElement: inout SecureElementMailbox<R>, byteSourceLabel label: L
  ) -> Bool {
    guard diceEarlyProcessMeasurementRejection(image: image, label: label) == nil else {
      state.stop()
      return false
    }
    return commitDiceMeasurement(
      pcr: 10, digest: digest, secureElement: &secureElement, label: label)
  }

  /// Measure one early process through a DICE secure element with a static
  /// event label. This is the public compatibility form of the composition's
  /// canonical byte-source label operation.
  @available(macOS 26, *)
  @unsafe public mutating func measureEarlyProcess<R: SecureElementRegisters>(
    _ image: UnsafeRawBufferPointer, secureElement: inout SecureElementMailbox<R>,
    label: StaticString
  ) -> Bool {
    measureEarlyProcess(
      image, imageSHA256: firmwareSHA256(image), secureElement: &secureElement,
      byteSourceLabel: StaticStringLabelBytes(label: label))
  }

  /// Measure a system snapshot through a DICE secure element only when the
  /// observed root is exactly the authenticated boot set's expectation. The
  /// derivation and TCG event use the same root digest.
  @available(macOS 26, *)
  @unsafe public mutating func measureSystemSnapshotRoot<R: SecureElementRegisters>(
    expected: borrowing InlineArray<32, UInt8>, observed: borrowing InlineArray<32, UInt8>,
    secureElement: inout SecureElementMailbox<R>, label: StaticString
  ) -> Bool {
    var difference: UInt8 = 0
    for index in 0..<32 { difference |= expected[index] ^ observed[index] }
    guard difference == 0,
      diceSystemRootMeasurementRejection(labelByteCount: UInt64(label.utf8CodeUnitCount)) == nil
    else {
      state.stop()
      return false
    }
    return commitDiceMeasurement(
      pcr: 11, digest: observed, secureElement: &secureElement,
      label: StaticStringLabelBytes(label: label))
  }

  /// Measure the exact authorized and retained replacement boot-set bytes
  /// through a DICE secure element before a soft reboot. This operation only
  /// measures; it never authorizes or enters the next kernel.
  @available(macOS 26, *)
  @unsafe public mutating func measureSoftRebootBootSet<R: SecureElementRegisters>(
    archive: UnsafeRawBufferPointer, secureElement: inout SecureElementMailbox<R>,
    label: StaticString
  ) -> Bool {
    measureSoftRebootBootSet(
      archive: archive, archiveSHA256: firmwareSHA256(archive),
      secureElement: &secureElement, label: label)
  }

  /// Measure a soft-reboot archive whose SHA-256 the caller has already had
  /// to compute for measurement continuity. This internal form keeps the
  /// archive pass exact-once while preserving the continuation's machine
  /// ordering.
  @available(macOS 26, *)
  @unsafe mutating func measureSoftRebootBootSet<R: SecureElementRegisters>(
    archive: UnsafeRawBufferPointer, archiveSHA256 digest: borrowing InlineArray<32, UInt8>,
    secureElement: inout SecureElementMailbox<R>, label: StaticString
  ) -> Bool {
    guard diceSoftRebootMeasurementRejection(
      archive: archive, labelByteCount: UInt64(label.utf8CodeUnitCount)) == nil
    else {
      state.stop()
      return false
    }
    return commitDiceMeasurement(
      pcr: 12, digest: digest, secureElement: &secureElement,
      label: StaticStringLabelBytes(label: label))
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
    measureEarlyProcess(
      image, imageSHA256: firmwareSHA256(image), port: &port,
      byteSourceLabel: StaticStringLabelBytes(label: label))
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
