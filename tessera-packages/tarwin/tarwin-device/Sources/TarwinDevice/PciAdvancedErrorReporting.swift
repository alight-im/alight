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

/// One sampled AER state. Statuses and masks are raw dwords read under the
/// PCI family composition's serialized configuration access; severity is the
/// effective severity dword. Mask bit one means the corresponding error is
/// not signalled. Reserved bits in any input reject the whole sample: they are
/// composition or device corruption, not errors to infer meaning from.
public struct PciAdvancedErrorSample: Equatable, Sendable {
  public let correctableStatus: PciCorrectableErrors
  public let correctableMask: PciCorrectableErrors
  public let uncorrectableStatus: PciUncorrectableErrors
  public let uncorrectableMask: PciUncorrectableErrors
  public let uncorrectableSeverity: PciUncorrectableErrors

  public init?(
    correctableStatus: UInt32, correctableMask: UInt32,
    uncorrectableStatus: UInt32, uncorrectableMask: UInt32,
    uncorrectableSeverity: UInt32
  ) {
    guard let correctableStatus = PciCorrectableErrors.validated(correctableStatus),
      let correctableMask = PciCorrectableErrors.validated(correctableMask),
      let uncorrectableStatus = PciUncorrectableErrors.validated(uncorrectableStatus),
      let uncorrectableMask = PciUncorrectableErrors.validated(uncorrectableMask),
      let uncorrectableSeverity = PciUncorrectableErrors.validated(uncorrectableSeverity)
    else { return nil }
    self.correctableStatus = correctableStatus
    self.correctableMask = correctableMask
    self.uncorrectableStatus = uncorrectableStatus
    self.uncorrectableMask = uncorrectableMask
    self.uncorrectableSeverity = uncorrectableSeverity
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

  /// Read one exact AER state sample. The five fixed registers are read in
  /// architectural order under the caller's serialization. Hardware may of
  /// course report a newer error after the sample; acknowledgement below is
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
      guard let sample = PciAdvancedErrorSample(
        correctableStatus: correctableStatus,
        correctableMask: correctableMask,
        uncorrectableStatus: uncorrectableStatus,
        uncorrectableMask: uncorrectableMask,
        uncorrectableSeverity: uncorrectableSeverity)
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
