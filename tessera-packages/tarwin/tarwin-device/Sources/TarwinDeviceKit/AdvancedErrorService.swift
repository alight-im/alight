// PCI Express Advanced Error Reporting service composition (DeviceKit.md
// section 10.1). This adapter joins the architecture-exact reporter in
// TarwinDevice to DeviceKit's event/recovery/restart policy without giving
// the driver transport or the interrupt controller to the decision machine.

import TarwinDevice

/// A failure of the AER service machinery itself. These are not device error
/// bits: they mean the mediated configuration evidence needed to own AER was
/// absent, malformed or uncertain. The service reports one of them exactly
/// once and then stays failed until the owning PCI-family composition resets
/// or removes the function.
public enum PciAdvancedErrorServiceFailure: Equatable, Sendable {
  /// A fixed status, mask or severity read did not complete.
  case sampleReadFailed(offset: UInt32)
  /// A fixed register carried reserved or undefined bits.
  case malformedSampleRegister(offset: UInt32, rawValue: UInt32)
  /// An acknowledgement transaction did not complete.
  case acknowledgementTransactionFault(offset: UInt32)
  /// The acknowledgement readback itself carried reserved or undefined bits.
  case malformedAcknowledgementStatus(offset: UInt32, rawValue: UInt32)
}

/// One ordered effect the owning PCI family must perform. Driver-visible
/// error events always precede their management action in one batch, and a
/// service failure follows the error effects already derived from the valid
/// sample that preceded acknowledgement. Effects are deliberately values:
/// the shell owns endpoint transport, driver recovery invocation and the
/// transparent-restart declaration.
public enum PciAdvancedErrorServiceEffect: Equatable, Sendable {
  case deliverEvent(PciAdvancedErrorEvent)
  case requestDriverRecovery
  case restartDriver
  case serviceFailed(PciAdvancedErrorServiceFailure)
}

/// The result of servicing an interrupt or polling an uncertain
/// acknowledgement. `acknowledgementPending` means the hardware may still
/// hold the exact sampled status bits; call `poll` again. It never means a
/// new sample has been lost: no further sample is taken while the captured
/// one still owns acknowledgement.
public struct PciAdvancedErrorServiceBatch: Equatable, Sendable {
  public let effects: [PciAdvancedErrorServiceEffect]
  public let acknowledgementPending: Bool

  public init(effects: [PciAdvancedErrorServiceEffect], acknowledgementPending: Bool) {
    self.effects = effects
    self.acknowledgementPending = acknowledgementPending
  }

  public static let quiescent = Self(effects: [], acknowledgementPending: false)
}

/// Serialized AER service for one function. The machine samples the five
/// architecturally fixed registers once per interrupt, validates them before
/// policy use, derives the exact DeviceKit event and management action, then
/// acknowledges only the captured status bits. An uncertain acknowledgement
/// is retried idempotently rather than resampling, because resampling could
/// fold newly latched bits into an event the driver never saw.
///
/// The service owns ordering and retry, not asynchronous driver transport.
/// The shell feeds `interrupt` from the root-error or function interrupt and
/// `poll` from the timer or interrupt edge that retries configuration work.
/// A fatal-error `restartDriver` effect is the exact failure declaration the
/// shell hands to DeviceKit's ordinary transparent-restart path; this type
/// does not restart the driver itself.
public struct PciAdvancedErrorService<Access: PciAdvancedErrorConfigAccess & ~Copyable>: ~Copyable {
  private var reporter: PciAdvancedErrorReporter<Access>
  private var pendingSample: PciAdvancedErrorSample?
  private var failureReported = false

  public init(reporter: consuming PciAdvancedErrorReporter<Access>) {
    self.reporter = reporter
  }

  public init?(access: consuming Access, facts: PciAdvancedErrorConfigurationFacts) {
    guard let capability = facts.capability else { return nil }
    self.reporter = PciAdvancedErrorReporter(access: access, capability: capability)
  }

  /// Whether a captured sample still needs acknowledgement completion.
  public var acknowledgementPending: Bool { pendingSample != nil }

  /// Apply ECRC policy through the same serialized reporter ownership. The
  /// caller chooses enumeration, reset or recovery timing; this machine only
  /// guarantees the exact control transaction and validated readback.
  public mutating func applyEcrcPolicy(
    _ policy: PciAdvancedErrorEcrcPolicy
  ) -> PciAdvancedErrorEcrcWrite {
    reporter.applyEcrcPolicy(policy)
  }

  /// Service one root-error or function error interrupt. The interrupt owner
  /// must already have masked or otherwise serialized the hardware source;
  /// this machine does not re-enable it.
  public mutating func interrupt() -> PciAdvancedErrorServiceBatch {
    serviceInterrupt()
  }

  /// Retry an uncertain acknowledgement. No new device error event is
  /// emitted here: the event belonged to the interrupt that captured the
  /// sample, and emitting it again would duplicate driver-visible evidence.
  public mutating func poll() -> PciAdvancedErrorServiceBatch {
    guard let sample = pendingSample else { return .quiescent }
    return acknowledge(sample, effects: [])
  }

  private mutating func serviceInterrupt() -> PciAdvancedErrorServiceBatch {
    guard !failureReported else { return .quiescent }
    if let sample = pendingSample { return acknowledge(sample, effects: []) }

    let sample: PciAdvancedErrorSample
    switch reporter.sample() {
    case .success(let value): sample = value
    case .failure(let failure):
      let serviceFailure: PciAdvancedErrorServiceFailure
      switch failure {
      case .readFailed(let offset): serviceFailure = .sampleReadFailed(offset: offset)
      case .malformedRegister(let offset, let rawValue):
        serviceFailure = .malformedSampleRegister(offset: offset, rawValue: rawValue)
      }
      failureReported = true
      return PciAdvancedErrorServiceBatch(
        effects: [.serviceFailed(serviceFailure)], acknowledgementPending: false)
    }

    guard sample.correctableStatus.rawValue != 0 || sample.uncorrectableStatus.rawValue != 0
    else { return .quiescent }

    let effects = pciAdvancedErrorActions(sample: sample).map { action in
      switch action {
      case .deliverEvent(let event): PciAdvancedErrorServiceEffect.deliverEvent(event)
      case .requestDriverRecovery: PciAdvancedErrorServiceEffect.requestDriverRecovery
      case .restartDriver: PciAdvancedErrorServiceEffect.restartDriver
      }
    }
    return acknowledge(sample, effects: effects)
  }

  private mutating func acknowledge(
    _ sample: PciAdvancedErrorSample, effects: [PciAdvancedErrorServiceEffect]
  ) -> PciAdvancedErrorServiceBatch {
    switch reporter.acknowledge(sample: sample) {
    case .complete:
      pendingSample = nil
      return PciAdvancedErrorServiceBatch(effects: effects, acknowledgementPending: false)
    case .uncertain:
      pendingSample = sample
      return PciAdvancedErrorServiceBatch(effects: effects, acknowledgementPending: true)
    case .transactionFault(let offset):
      failureReported = true
      pendingSample = nil
      return PciAdvancedErrorServiceBatch(
        effects: effects + [.serviceFailed(.acknowledgementTransactionFault(offset: offset))],
        acknowledgementPending: false)
    case .malformedStatus(let offset, let rawValue):
      failureReported = true
      pendingSample = nil
      return PciAdvancedErrorServiceBatch(
        effects: effects + [
          .serviceFailed(.malformedAcknowledgementStatus(offset: offset, rawValue: rawValue))
        ], acknowledgementPending: false)
    }
  }
}
