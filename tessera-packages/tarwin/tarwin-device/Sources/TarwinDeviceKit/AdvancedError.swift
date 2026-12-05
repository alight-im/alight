// PCI Express Advanced Error Reporting policy (DeviceKit.md section 10.1).
// The decision logic decides which exact hardware error bits may be reported
// and which management action follows. The architectural bit sets, sampling
// and RW1C acknowledgement machine live in TarwinDevice's
// PciAdvancedErrorReporting.swift; hardware interrupt delivery and the
// driver's recovery or restart callback remain composition obligations.

import TarwinDevice

public typealias PciCorrectableErrors = TarwinDevice.PciCorrectableErrors
public typealias PciUncorrectableErrors = TarwinDevice.PciUncorrectableErrors
public typealias PciAdvancedErrorSample = TarwinDevice.PciAdvancedErrorSample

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


