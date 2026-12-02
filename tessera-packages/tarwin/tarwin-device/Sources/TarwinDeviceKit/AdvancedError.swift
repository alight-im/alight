// PCI Express Advanced Error Reporting policy (DeviceKit.md section 10.1).
// Pure decision logic: the PCI family composition owns configuration reads,
// hardware interrupt delivery, RW1C acknowledgement and the driver's recovery
// or restart call. This file decides which exact hardware error bits may be
// reported and which management action must follow them.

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

  public static let validBits: UInt32 = 0x0000_f1c1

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

  public static let validBits: UInt32 = 0xffff_f030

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

/// The exact unmasked errors in one delivered event. Correctable and
/// uncorrectable errors can be signalled together; neither half is folded
/// into a summary bit or dropped because the other is present.
public struct PciAdvancedErrorEvent: Equatable, Sendable {
  public let correctable: PciCorrectableErrors
  public let nonfatalUncorrectable: PciUncorrectableErrors
  public let fatalUncorrectable: PciUncorrectableErrors

  public init(
    correctable: PciCorrectableErrors,
    nonfatalUncorrectable: PciUncorrectableErrors,
    fatalUncorrectable: PciUncorrectableErrors
  ) {
    self.correctable = correctable
    self.nonfatalUncorrectable = nonfatalUncorrectable
    self.fatalUncorrectable = fatalUncorrectable
  }
}

public enum PciAdvancedErrorAction: Equatable, Sendable {
  /// Deliver the exact event to the driver before any management action.
  case deliverEvent(PciAdvancedErrorEvent)
  /// A nonfatal uncorrectable error is recoverable: the driver gets its
  /// family-specific recovery callback while the device and slot remain live.
  case requestDriverRecovery
  /// A fatal uncorrectable error is a driver failure and enters the normal
  /// transparent-restart path. Restart subsumes recovery even when nonfatal
  /// bits are present in the same sample.
  case restartDriver
}

/// Apply DeviceKit.md section 10.1 to one exact AER sample.
///
/// Correctable errors other than Advisory Non-Fatal are delivered but do not
/// request recovery: hardware has already corrected them. A nonfatal
/// uncorrectable error is the recoverable error the specification refers to.
/// Advisory Non-Fatal is not itself a second recovery request: its underlying
/// nonfatal uncorrectable bits are already in the exact uncorrectable set. Fatal severity wins when fatal and
/// nonfatal bits are set together. Masked bits do not produce events; the
/// composition still acknowledges the exact hardware status bits according to
/// its normal AER ownership rules.
public func pciAdvancedErrorActions(
  sample: PciAdvancedErrorSample
) -> [PciAdvancedErrorAction] {
  let correctable = PciCorrectableErrors(
    rawValue: sample.correctableStatus.rawValue & ~sample.correctableMask.rawValue)
  let signalled = PciUncorrectableErrors(
    rawValue: sample.uncorrectableStatus.rawValue & ~sample.uncorrectableMask.rawValue)
  let fatal = PciUncorrectableErrors(
    rawValue: signalled.rawValue & sample.uncorrectableSeverity.rawValue)
  let nonfatal = PciUncorrectableErrors(rawValue: signalled.rawValue & ~fatal.rawValue)

  guard !correctable.isEmpty || !signalled.isEmpty else { return [] }
  let event = PciAdvancedErrorEvent(
    correctable: correctable, nonfatalUncorrectable: nonfatal,
    fatalUncorrectable: fatal)
  if !fatal.isEmpty { return [.deliverEvent(event), .restartDriver] }
  if !nonfatal.isEmpty { return [.deliverEvent(event), .requestDriverRecovery] }
  return [.deliverEvent(event)]
}
