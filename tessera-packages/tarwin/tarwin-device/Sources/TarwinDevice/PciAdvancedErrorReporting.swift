// PCI Express Advanced Error Reporting exact register ownership. The bit
// sets and sample shape live in TarwinDevice because they are architecture,
// not driver-facing policy: enumeration, the PCI family's configuration
// service and DeviceKit's event decision logic must all validate the same
// reserved bits. The reporter is the serialized sampling and RW1C
// acknowledgement machine; hardware interrupt delivery and the driver
// recovery or restart callback remain composition obligations.

/// The architecturally defined correctable-error bits of PCIe AER. Reserved
/// bits are never ignored: a device or composition that reports them is
/// malformed input and fails closed rather than being reinterpreted.
public struct PciCorrectableErrors: OptionSet, Equatable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  public static let receiver = PciCorrectableErrors(rawValue: 1 << 0)
  public static let badTlp = PciCorrectableErrors(rawValue: 1 << 6)
  public static let badDllp = PciCorrectableErrors(rawValue: 1 << 7)
  public static let replayNumberRollover = PciCorrectableErrors(rawValue: 1 << 8)
  public static let replayTimerTimeout = PciCorrectableErrors(rawValue: 1 << 12)
  public static let advisoryNonfatal = PciCorrectableErrors(rawValue: 1 << 13)
  public static let correctedInternal = PciCorrectableErrors(rawValue: 1 << 14)
  public static let headerLogOverflow = PciCorrectableErrors(rawValue: 1 << 15)

  public static let validBits: UInt32 = PciAdvancedErrorArchitecture.correctableValidBits

  public static func validated(_ rawValue: UInt32) -> PciCorrectableErrors? {
    rawValue & ~validBits == 0 ? PciCorrectableErrors(rawValue: rawValue) : nil
  }
}

/// The architecturally defined uncorrectable-error bits of PCIe AER. Bit 0
/// is architecturally undefined and bits 1...3 and 6...11 are reserved in the
/// current Driver API's PCI family contract, so neither is accepted as a valid error.
public struct PciUncorrectableErrors: OptionSet, Equatable, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  public static let dataLinkProtocol = PciUncorrectableErrors(rawValue: 1 << 4)
  public static let surpriseDown = PciUncorrectableErrors(rawValue: 1 << 5)
  public static let poisonedTlp = PciUncorrectableErrors(rawValue: 1 << 12)
  public static let flowControlProtocol = PciUncorrectableErrors(rawValue: 1 << 13)
  public static let completionTimeout = PciUncorrectableErrors(rawValue: 1 << 14)
  public static let completerAbort = PciUncorrectableErrors(rawValue: 1 << 15)
  public static let unexpectedCompletion = PciUncorrectableErrors(rawValue: 1 << 16)
  public static let receiverOverflow = PciUncorrectableErrors(rawValue: 1 << 17)
  public static let malformedTlp = PciUncorrectableErrors(rawValue: 1 << 18)
  public static let ecrc = PciUncorrectableErrors(rawValue: 1 << 19)
  public static let unsupportedRequest = PciUncorrectableErrors(rawValue: 1 << 20)
  public static let acsViolation = PciUncorrectableErrors(rawValue: 1 << 21)
  public static let internalError = PciUncorrectableErrors(rawValue: 1 << 22)
  public static let multicastBlockedTlp = PciUncorrectableErrors(rawValue: 1 << 23)
  public static let atomicOperationEgressBlocked = PciUncorrectableErrors(rawValue: 1 << 24)
  public static let tlpPrefixBlocked = PciUncorrectableErrors(rawValue: 1 << 25)
  public static let poisonedTlpEgressBlocked = PciUncorrectableErrors(rawValue: 1 << 26)
  public static let dmwrRequestEgressBlocked = PciUncorrectableErrors(rawValue: 1 << 27)
  public static let ideCheckFailed = PciUncorrectableErrors(rawValue: 1 << 28)
  public static let misroutedIdeTlp = PciUncorrectableErrors(rawValue: 1 << 29)
  public static let pcrcCheckFailed = PciUncorrectableErrors(rawValue: 1 << 30)
  public static let tlpTranslationEgressBlocked = PciUncorrectableErrors(rawValue: 1 << 31)

  public static let validBits: UInt32 = PciAdvancedErrorArchitecture.uncorrectableValidBits

  public static func validated(_ rawValue: UInt32) -> PciUncorrectableErrors? {
    rawValue & ~validBits == 0 ? PciUncorrectableErrors(rawValue: rawValue) : nil
  }
}

/// The Advanced Error Capabilities and Control dword. The First Error
/// Pointer and TLP-logging evidence are architecture-owned dynamic bits;
/// ECRC generation/checking capability bits are static hardware evidence;
/// the two enable bits are the only writable policy state this package
/// mediates. Reserved bits reject the whole sample fail-closed. An enable
/// bit set without its capability bit is malformed rather than meaningful
/// policy: the architecture makes that writable state conditional on the
/// capability being present.
public struct PciAdvancedErrorCapabilities: Equatable, Sendable {
  public static let firstErrorPointerMask: UInt32 = 0x0000_001f
  public static let ecrcGenerationCapableBit: UInt32 = 1 << 5
  public static let ecrcGenerationEnableBit: UInt32 = 1 << 6
  public static let ecrcCheckCapableBit: UInt32 = 1 << 7
  public static let ecrcCheckEnableBit: UInt32 = 1 << 8
  public static let multipleHeaderRecordingCapableBit: UInt32 = 1 << 9
  public static let multipleHeaderRecordingEnableBit: UInt32 = 1 << 10
  public static let tlpPrefixLogPresentBit: UInt32 = 1 << 11
  public static let completionTimeoutLogCapableBit: UInt32 = 1 << 12
  public static let tlpLoggedInFlitModeBit: UInt32 = 1 << 18
  public static let loggedTlpSizeMask: UInt32 = 0x00f8_0000
  public static let validBits: UInt32 = 0x00fc_1fff
  public static let ecrcEnableBits: UInt32 =
    ecrcGenerationEnableBit | ecrcCheckEnableBit

  public let rawValue: UInt32

  public init?(rawValue: UInt32) {
    guard rawValue & ~Self.validBits == 0 else { return nil }
    if rawValue & Self.ecrcGenerationEnableBit != 0,
      rawValue & Self.ecrcGenerationCapableBit == 0
    { return nil }
    if rawValue & Self.ecrcCheckEnableBit != 0,
      rawValue & Self.ecrcCheckCapableBit == 0
    { return nil }
    if rawValue & Self.multipleHeaderRecordingEnableBit != 0,
      rawValue & Self.multipleHeaderRecordingCapableBit == 0
    { return nil }
    self.rawValue = rawValue
  }

  /// The uncorrectable-error bit position hardware recorded as the first
  /// error. It is architectural evidence only while the matching status bit
  /// is still set; this type deliberately does not invent validity.
  public var firstErrorPointer: UInt8 {
    UInt8(rawValue & Self.firstErrorPointerMask)
  }
  public var ecrcGenerationCapable: Bool {
    rawValue & Self.ecrcGenerationCapableBit != 0
  }
  public var ecrcGenerationEnabled: Bool {
    rawValue & Self.ecrcGenerationEnableBit != 0
  }
  public var ecrcCheckCapable: Bool { rawValue & Self.ecrcCheckCapableBit != 0 }
  public var ecrcCheckEnabled: Bool { rawValue & Self.ecrcCheckEnableBit != 0 }
  public var multipleHeaderRecordingCapable: Bool {
    rawValue & Self.multipleHeaderRecordingCapableBit != 0
  }
  public var multipleHeaderRecordingEnabled: Bool {
    rawValue & Self.multipleHeaderRecordingEnableBit != 0
  }
  public var tlpPrefixLogPresent: Bool {
    rawValue & Self.tlpPrefixLogPresentBit != 0
  }
  public var completionTimeoutLogCapable: Bool {
    rawValue & Self.completionTimeoutLogCapableBit != 0
  }
  public var tlpLoggedInFlitMode: Bool {
    rawValue & Self.tlpLoggedInFlitModeBit != 0
  }
  /// The architecture's encoded logged-TLP-size field in Flit mode. It is
  /// preserved exactly rather than converted into bytes, because the size
  /// encoding belongs to the TLP-log format rather than AER ownership.
  public var loggedTlpSize: UInt8 {
    UInt8((rawValue & Self.loggedTlpSizeMask) >> 19)
  }

  /// The ECRC enable state exact policy asks the hardware to hold.
  public func ecrcEnableBits(for policy: PciAdvancedErrorEcrcPolicy) -> UInt32 {
    switch policy {
    case .disable: return 0
    case .enableSupported:
      return (ecrcGenerationCapable ? Self.ecrcGenerationEnableBit : 0)
        | (ecrcCheckCapable ? Self.ecrcCheckEnableBit : 0)
    }
  }
}

/// The four Header Log dwords captured before status acknowledgement. These
/// bytes are a TLP image or architectural zero fill; they have no reserved
/// bits for the owner to validate away. They are meaningful only when the
/// accompanying sample's first-error evidence says a TLP was logged.
public struct PciAdvancedErrorTlpLog: Equatable, Sendable {
  public let word0: UInt32
  public let word1: UInt32
  public let word2: UInt32
  public let word3: UInt32

  public init(word0: UInt32, word1: UInt32, word2: UInt32, word3: UInt32) {
    self.word0 = word0
    self.word1 = word1
    self.word2 = word2
    self.word3 = word3
  }

  public var isZero: Bool {
    word0 == 0 && word1 == 0 && word2 == 0 && word3 == 0
  }
}

/// The four TLP Prefix Log dwords captured before status acknowledgement.
/// They are the End-End TLP prefix bytes of the same first-error record the
/// Header Log belongs to and, like it, have no reserved bits for the owner
/// to validate away. They are meaningful only when the sample's validated
/// capabilities dword carries TLP Prefix Log Present beside first-error TLP
/// evidence: the bit is dynamic per-record validity, so capturing without it
/// would publish bytes hardware never vouched for.
public struct PciAdvancedErrorTlpPrefixLog: Equatable, Sendable {
  public let word0: UInt32
  public let word1: UInt32
  public let word2: UInt32
  public let word3: UInt32

  public init(word0: UInt32, word1: UInt32, word2: UInt32, word3: UInt32) {
    self.word0 = word0
    self.word1 = word1
    self.word2 = word2
    self.word3 = word3
  }

  public var isZero: Bool {
    word0 == 0 && word1 == 0 && word2 == 0 && word3 == 0
  }
}

/// ECRC policy the PCI family chooses for a function. This package owns the
/// exact conditional enable arithmetic and configuration transaction; the
/// composition owns when integrity policy is applied during enumeration or
/// restart.
public enum PciAdvancedErrorEcrcPolicy: Equatable, Sendable {
  /// Enable generation and checking exactly where the corresponding
  /// capability bit is present. Unsupported controls remain clear.
  case enableSupported
  /// Clear both enable controls exactly. Unsupported controls were already
  /// clear in the validated control, so they remain clear.
  case disable
}

/// One sampled AER state. Statuses and masks are raw dwords read under the
/// PCI family composition's serialized configuration access; severity is the
/// effective severity dword. Mask bit one means the corresponding error is
/// not signalled. Reserved bits in any input reject the whole sample: they are
/// composition or device corruption, not errors to infer meaning from.
/// Capabilities and a TLP log are absent only in a synthetic policy sample;
/// every reporter-produced sample carries capabilities, and carries the log
/// exactly when the architecture says the first uncorrectable error logged a
/// TLP.
public struct PciAdvancedErrorSample: Equatable, Sendable {
  public let correctableStatus: PciCorrectableErrors
  public let correctableMask: PciCorrectableErrors
  public let uncorrectableStatus: PciUncorrectableErrors
  public let uncorrectableMask: PciUncorrectableErrors
  public let uncorrectableSeverity: PciUncorrectableErrors
  public let capabilities: PciAdvancedErrorCapabilities?
  public let tlpLog: PciAdvancedErrorTlpLog?
  public let tlpPrefixLog: PciAdvancedErrorTlpPrefixLog?

  public init?(
    correctableStatus: UInt32, correctableMask: UInt32,
    uncorrectableStatus: UInt32, uncorrectableMask: UInt32,
    uncorrectableSeverity: UInt32,
    capabilities: PciAdvancedErrorCapabilities? = nil,
    tlpLog: PciAdvancedErrorTlpLog? = nil,
    tlpPrefixLog: PciAdvancedErrorTlpPrefixLog? = nil
  ) {
    guard let correctableStatus = PciCorrectableErrors.validated(correctableStatus),
      let correctableMask = PciCorrectableErrors.validated(correctableMask),
      let uncorrectableStatus = PciUncorrectableErrors.validated(uncorrectableStatus),
      let uncorrectableMask = PciUncorrectableErrors.validated(uncorrectableMask),
      let uncorrectableSeverity = PciUncorrectableErrors.validated(uncorrectableSeverity)
    else { return nil }
    guard capabilities != nil || tlpLog == nil else { return nil }
    if let capabilities, tlpLog != nil {
      guard PciAdvancedErrorArchitecture.tlpIsLogged(
        uncorrectableStatus: uncorrectableStatus.rawValue, capabilities: capabilities)
      else { return nil }
    }
    // A prefix record belongs to the same first-error TLP record the Header
    // Log carries: it cannot exist without that log, and it is valid only
    // while the captured capabilities dword's dynamic presence bit says the
    // logged TLP carried End-End prefix bytes.
    if tlpPrefixLog != nil {
      guard tlpLog != nil, let capabilities, capabilities.tlpPrefixLogPresent
      else { return nil }
    }
    self.correctableStatus = correctableStatus
    self.correctableMask = correctableMask
    self.uncorrectableStatus = uncorrectableStatus
    self.uncorrectableMask = uncorrectableMask
    self.uncorrectableSeverity = uncorrectableSeverity
    self.capabilities = capabilities
    self.tlpLog = tlpLog
    self.tlpPrefixLog = tlpPrefixLog
  }

  /// The error bit the First Error Pointer names while that bit remains in
  /// the captured uncorrectable status. A pointer at a clear or architecturally
  /// undefined bit is not promoted into error evidence.
  public var firstError: PciUncorrectableErrors? {
    guard let capabilities else { return nil }
    let bit = UInt32(1) << capabilities.firstErrorPointer
    guard uncorrectableStatus.rawValue & bit != 0 else { return nil }
    return PciUncorrectableErrors(rawValue: bit)
  }
}

/// Mediated configuration access for one function's AER capability. Accesses
/// are little-endian dword accesses, naturally aligned and synchronous. Nil or
/// false means the configuration transaction did not complete. The caller
/// serializes hotplug and configuration access; this machine treats a
/// non-completing transaction as a hardware fault rather than guessing
/// whether an acknowledgement reached the function.
public protocol PciAdvancedErrorConfigAccess: ~Copyable {
  mutating func read32(_ offset: UInt32) -> UInt32?
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool
}

public enum PciAdvancedErrorSamplingFailure: Error, Equatable, Sendable {
  /// A fixed status, mask or severity read did not complete. The offset is
  /// the exact register whose transaction failed.
  case readFailed(offset: UInt32)
  /// A register carried a reserved or undefined bit. The whole sample is
  /// malformed evidence; no subset of it is reported as an error event.
  case malformedRegister(offset: UInt32, rawValue: UInt32)
}

public enum PciAdvancedErrorAcknowledgement: Equatable, Sendable {
  /// Every captured status bit observed zero after its exact RW1C write.
  case complete
  /// A valid status register still carries one or more captured bits after
  /// its exact write. The bit may have recurred or the clear may not have
  /// completed; retrying the same acknowledgement is idempotent and exact.
  case uncertain(offset: UInt32)
  /// A configuration transaction did not complete.
  case transactionFault(offset: UInt32)
  /// The acknowledgement readback itself carried reserved or undefined bits.
  case malformedStatus(offset: UInt32, rawValue: UInt32)
}

public enum PciAdvancedErrorEcrcWrite: Equatable, Sendable {
  /// The validated control already held, or now observably holds, exactly
  /// the enable state the policy requires.
  case complete
  /// The write completed but the enable bits read back differently. The
  /// exact policy write is idempotent and may be retried.
  case uncertain(offset: UInt32)
  /// A configuration transaction did not complete.
  case transactionFault(offset: UInt32)
  /// The capabilities/control read or readback carried reserved or
  /// architecturally inconsistent bits.
  case malformedControl(offset: UInt32, rawValue: UInt32)
}

/// One serialized AER sampling and acknowledgement machine for one function.
/// Construction consumes enumeration's validated capability offset; no
/// interrupt-time capability-list scan exists. Sampling validates every mask,
/// severity and status dword before DeviceKit policy sees it. Acknowledgement
/// writes exactly the status bits present in that validated sample, never a
/// broad all-ones clear, and verifies the same captured bits afterwards.
public struct PciAdvancedErrorReporter<Access: PciAdvancedErrorConfigAccess & ~Copyable>: ~Copyable {
  private enum Step: Equatable {
    case advance
    case uncertain(offset: UInt32)
    case transactionFault(offset: UInt32)
    case malformedStatus(offset: UInt32, rawValue: UInt32)
  }

  public var access: Access
  public let capability: PciAdvancedErrorCapabilityFacts

  public init?(
    access: consuming Access, facts: PciAdvancedErrorConfigurationFacts
  ) {
    guard let capability = facts.capability else { return nil }
    self.access = access
    self.capability = capability
  }

  public init(access: consuming Access, capability: PciAdvancedErrorCapabilityFacts) {
    self.access = access
    self.capability = capability
  }

  private mutating func readRequired(_ offset: UInt32, valid: (UInt32) -> Bool)
    throws(PciAdvancedErrorSamplingFailure) -> UInt32
  {
    guard let value = access.read32(offset) else {
      throw .readFailed(offset: offset)
    }
    guard valid(value) else {
      throw .malformedRegister(offset: offset, rawValue: value)
    }
    return value
  }

  /// Read one exact AER state sample. The five status/mask/severity
  /// registers and Advanced Error Capabilities and Control are read in
  /// architectural order under the caller's serialization. The four Header
  /// Log dwords follow immediately when raw uncorrectable status and the
  /// capability dword say first-error TLP evidence exists; no status bit can
  /// be acknowledged before the evidence it owns has been copied. Hardware
  /// may report a newer error after the sample; acknowledgement below is
  /// therefore limited to the captured bits and newer bits remain owned by a
  /// later sample.
  public mutating func sample() -> Result<PciAdvancedErrorSample, PciAdvancedErrorSamplingFailure> {
    do {
      let uncorrectableStatus = try readRequired(
        capability.uncorrectableStatusOffset,
        valid: PciAdvancedErrorArchitecture.uncorrectableBitsAreValid)
      let uncorrectableMask = try readRequired(
        capability.uncorrectableMaskOffset,
        valid: PciAdvancedErrorArchitecture.uncorrectableBitsAreValid)
      let uncorrectableSeverity = try readRequired(
        capability.uncorrectableSeverityOffset,
        valid: PciAdvancedErrorArchitecture.uncorrectableBitsAreValid)
      let correctableStatus = try readRequired(
        capability.correctableStatusOffset,
        valid: PciAdvancedErrorArchitecture.correctableBitsAreValid)
      let correctableMask = try readRequired(
        capability.correctableMaskOffset,
        valid: PciAdvancedErrorArchitecture.correctableBitsAreValid)
      let capabilitiesValue = try readRequired(
        capability.advancedCapabilitiesOffset,
        valid: { PciAdvancedErrorCapabilities(rawValue: $0) != nil })
      guard let capabilities = PciAdvancedErrorCapabilities(rawValue: capabilitiesValue)
      else {
        return .failure(
          .malformedRegister(
            offset: capability.advancedCapabilitiesOffset, rawValue: capabilitiesValue))
      }

      var tlpLog: PciAdvancedErrorTlpLog?
      var tlpPrefixLog: PciAdvancedErrorTlpPrefixLog?
      if PciAdvancedErrorArchitecture.tlpIsLogged(
        uncorrectableStatus: uncorrectableStatus, capabilities: capabilities)
      {
        let word0 = try readRequired(capability.headerLogOffset, valid: { _ in true })
        let word1 = try readRequired(capability.headerLogOffset + 4, valid: { _ in true })
        let word2 = try readRequired(capability.headerLogOffset + 8, valid: { _ in true })
        let word3 = try readRequired(capability.headerLogOffset + 12, valid: { _ in true })
        tlpLog = PciAdvancedErrorTlpLog(word0: word0, word1: word1, word2: word2, word3: word3)
        // The prefix bytes belong to the same first-error record and are
        // invalidated by the same acknowledgement, so they are copied here,
        // before any status bit can be cleared. The presence bit is dynamic
        // per-record evidence in the validated capabilities dword; without
        // it no read happens at all, so a function whose logged TLPs carry
        // no End-End prefixes never pays or risks the extra transactions.
        if capabilities.tlpPrefixLogPresent {
          let prefix0 = try readRequired(capability.tlpPrefixLogOffset, valid: { _ in true })
          let prefix1 = try readRequired(capability.tlpPrefixLogOffset + 4, valid: { _ in true })
          let prefix2 = try readRequired(capability.tlpPrefixLogOffset + 8, valid: { _ in true })
          let prefix3 = try readRequired(capability.tlpPrefixLogOffset + 12, valid: { _ in true })
          tlpPrefixLog = PciAdvancedErrorTlpPrefixLog(
            word0: prefix0, word1: prefix1, word2: prefix2, word3: prefix3)
        }
      }
      guard let sample = PciAdvancedErrorSample(
        correctableStatus: correctableStatus,
        correctableMask: correctableMask,
        uncorrectableStatus: uncorrectableStatus,
        uncorrectableMask: uncorrectableMask,
        uncorrectableSeverity: uncorrectableSeverity,
        capabilities: capabilities,
        tlpLog: tlpLog,
        tlpPrefixLog: tlpPrefixLog)
      else {
        // The per-register validation above is the same predicate the sample
        // applies, so this is unreachable evidence corruption rather than a
        // normal firmware outcome.
        return .failure(
          .malformedRegister(
            offset: capability.uncorrectableStatusOffset, rawValue: 0))
      }
      return .success(sample)
    } catch {
      return .failure(error)
    }
  }

  /// Apply the PCI family's ECRC policy to the two writable enable bits of
  /// Advanced Error Capabilities and Control. All other bits are preserved
  /// exactly in the value written because First Error Pointer and the
  /// logging/capability bits are architecture-owned state in the same dword.
  /// Only the enable bits are compared after the transaction: first-error
  /// evidence may change while the serialized owner performs the write, and
  /// that change is newer error evidence rather than a failed ECRC control
  /// write.
  public mutating func applyEcrcPolicy(
    _ policy: PciAdvancedErrorEcrcPolicy
  ) -> PciAdvancedErrorEcrcWrite {
    let offset = capability.advancedCapabilitiesOffset
    guard let raw = access.read32(offset) else { return .transactionFault(offset: offset) }
    guard let capabilities = PciAdvancedErrorCapabilities(rawValue: raw) else {
      return .malformedControl(offset: offset, rawValue: raw)
    }
    let enableBits = PciAdvancedErrorCapabilities.ecrcEnableBits
    let required = capabilities.ecrcEnableBits(for: policy)
    guard raw & enableBits != required else { return .complete }
    let updated = (raw & ~enableBits) | required
    guard access.write32(offset, updated) else { return .transactionFault(offset: offset) }
    guard let readback = access.read32(offset) else { return .transactionFault(offset: offset) }
    guard PciAdvancedErrorCapabilities(rawValue: readback) != nil else {
      return .malformedControl(offset: offset, rawValue: readback)
    }
    return readback & enableBits == required ? .complete : .uncertain(offset: offset)
  }

  private mutating func acknowledgeHalf(
    offset: UInt32, bits: UInt32, valid: (UInt32) -> Bool
  ) -> Step {
    guard bits != 0 else { return .advance }
    guard access.write32(offset, bits) else { return .transactionFault(offset: offset) }
    guard let readback = access.read32(offset) else { return .transactionFault(offset: offset) }
    guard valid(readback) else {
      return .malformedStatus(offset: offset, rawValue: readback)
    }
    return readback & bits == 0 ? .advance : .uncertain(offset: offset)
  }

  /// Acknowledge exactly the status bits captured in `sample`. Masked bits
  /// are included because masking controls reporting, not hardware status
  /// ownership; bits that were clear in the sample are never written. Both
  /// halves are attempted even when one faults or remains uncertain: every
  /// write is idempotent, so retrying the same acknowledgement cannot clear
  /// work outside the original sample or reverse a completed half.
  public mutating func acknowledge(sample: PciAdvancedErrorSample) -> PciAdvancedErrorAcknowledgement {
    let uncorrectable = acknowledgeHalf(
      offset: capability.uncorrectableStatusOffset,
      bits: sample.uncorrectableStatus.rawValue,
      valid: PciAdvancedErrorArchitecture.uncorrectableBitsAreValid)
    let correctable = acknowledgeHalf(
      offset: capability.correctableStatusOffset,
      bits: sample.correctableStatus.rawValue,
      valid: PciAdvancedErrorArchitecture.correctableBitsAreValid)

    for step in [uncorrectable, correctable] {
      switch step {
      case .advance: continue
      case .uncertain(let offset): return .uncertain(offset: offset)
      case .transactionFault(let offset): return .transactionFault(offset: offset)
      case .malformedStatus(let offset, let rawValue):
        return .malformedStatus(offset: offset, rawValue: rawValue)
      }
    }
    return .complete
  }
}
