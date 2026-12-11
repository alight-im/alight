// PCI Express Advanced Error Reporting root-port service composition
// (DeviceKit.md section 10.1). This adapter turns the architecture-exact
// root capture in TarwinDevice into ordered routing effects. It does not
// own interrupt-controller wiring, topology lookup or the endpoint service;
// the PCI-family shell performs those effects under its serialization.

import TarwinDevice

/// A failure of root-error service machinery. These are not downstream
/// device error bits: they mean the mediated root capture or acknowledgement
/// needed to route those bits was absent, malformed or uncertain. The service
/// reports one exactly once and then stays failed until the owning PCI-family
/// composition resets or removes the root function.
public enum PciAdvancedErrorRootServiceFailure: Equatable, Sendable {
  case sampleReadFailed(offset: UInt32)
  case malformedSampleRegister(offset: UInt32, rawValue: UInt32)
  case acknowledgementTransactionFault(offset: UInt32)
  case malformedAcknowledgementStatus(offset: UInt32, rawValue: UInt32)
}

/// One ordered effect the PCI-family shell must perform for a root-error
/// interrupt. Correctable routing precedes uncorrectable routing. The shell
/// resolves the requester ID through trusted topology evidence and invokes
/// that function's serialized endpoint AER service; an unresolvable or gone
/// requester is shell evidence, not a reason for this machine to rewrite or
/// drop the root capture.
public enum PciAdvancedErrorRootServiceEffect: Equatable, Sendable {
  case routeCorrectable(PciAdvancedErrorRootCorrectableEvent)
  case routeUncorrectable(PciAdvancedErrorRootUncorrectableEvent)
  case serviceFailed(PciAdvancedErrorRootServiceFailure)
}

/// The result of servicing a root-error interrupt or polling an uncertain
/// root acknowledgement. `acknowledgementPending` never means routing should
/// be repeated: the effects were returned by the interrupt that captured the
/// sample, and polling only completes hardware ownership.
public struct PciAdvancedErrorRootServiceBatch: Equatable, Sendable {
  public let effects: [PciAdvancedErrorRootServiceEffect]
  public let acknowledgementPending: Bool

  public init(effects: [PciAdvancedErrorRootServiceEffect], acknowledgementPending: Bool) {
    self.effects = effects
    self.acknowledgementPending = acknowledgementPending
  }

  public static let quiescent = Self(effects: [], acknowledgementPending: false)
}

/// Serialized root-error service for one Root Port or Root Complex Event
/// Collector. The machine samples the fixed root status and source registers
/// once per interrupt, validates reserved bits, emits exact requester-routing
/// effects in correctable-before-uncorrectable order, and acknowledges only
/// the captured RW1C bits. An uncertain acknowledgement is retried without
/// resampling or duplicating the route.
///
/// Command writes here control the root function's architected interrupt
/// enables only. Mapping the Advanced Error Interrupt Message Number to an
/// MSI/MSI-X or wired interrupt and masking that interrupt controller input
/// remain shell obligations.
public struct PciAdvancedErrorRootService<Access: PciAdvancedErrorConfigAccess & ~Copyable>: ~Copyable {
  private var reporter: PciAdvancedErrorRootReporter<Access>
  private var pendingSample: PciAdvancedErrorRootSample?
  private var failureReported = false

  public init(reporter: consuming PciAdvancedErrorRootReporter<Access>) {
    self.reporter = reporter
  }

  public init?(access: consuming Access, facts: PciAdvancedErrorConfigurationFacts) {
    guard let reporter = PciAdvancedErrorRootReporter(access: access, facts: facts)
    else { return nil }
    self.reporter = reporter
  }

  public var acknowledgementPending: Bool { pendingSample != nil }

  /// Read the architected root-error command. The shell uses this when it
  /// needs exact evidence before changing interrupt reporting; reserved bits
  /// are malformed hardware state rather than state to preserve.
  public mutating func readCommand()
    -> Result<PciAdvancedErrorRootCommand, PciAdvancedErrorSamplingFailure>
  {
    reporter.readCommand()
  }

  /// Replace the architected root-error command with exact validated bits.
  /// Normally the PCI family enables `.all` while the service is live and
  /// writes no bits when the root function is torn down.
  @discardableResult
  public mutating func writeCommand(
    _ command: PciAdvancedErrorRootCommand
  ) -> PciAdvancedErrorRootCommandWrite {
    reporter.writeCommand(command)
  }

  /// Service one root-error interrupt. The interrupt owner must already have
  /// masked or otherwise serialized the controller input; this machine does
  /// not re-enable it.
  public mutating func interrupt() -> PciAdvancedErrorRootServiceBatch {
    guard !failureReported else { return .quiescent }
    if let sample = pendingSample { return acknowledge(sample, effects: []) }

    let captured: PciAdvancedErrorRootSample?
    switch reporter.sample() {
    case .success(let sample): captured = sample
    case .failure(let failure):
      let serviceFailure: PciAdvancedErrorRootServiceFailure
      switch failure {
      case .readFailed(let offset): serviceFailure = .sampleReadFailed(offset: offset)
      case .malformedRegister(let offset, let rawValue):
        serviceFailure = .malformedSampleRegister(offset: offset, rawValue: rawValue)
      }
      failureReported = true
      return PciAdvancedErrorRootServiceBatch(
        effects: [.serviceFailed(serviceFailure)], acknowledgementPending: false)
    }

    guard let sample = captured else { return .quiescent }
    var effects: [PciAdvancedErrorRootServiceEffect] = []
    if let correctable = sample.correctable {
      effects.append(.routeCorrectable(correctable))
    }
    if let uncorrectable = sample.uncorrectable {
      effects.append(.routeUncorrectable(uncorrectable))
    }
    return acknowledge(sample, effects: effects)
  }

  /// Retry an uncertain root acknowledgement. Routing is not repeated here:
  /// the interrupt that captured the sample already returned its exact
  /// requester evidence.
  public mutating func poll() -> PciAdvancedErrorRootServiceBatch {
    guard let sample = pendingSample else { return .quiescent }
    return acknowledge(sample, effects: [])
  }

  private mutating func acknowledge(
    _ sample: PciAdvancedErrorRootSample,
    effects: [PciAdvancedErrorRootServiceEffect]
  ) -> PciAdvancedErrorRootServiceBatch {
    switch reporter.acknowledge(sample: sample) {
    case .complete:
      pendingSample = nil
      return PciAdvancedErrorRootServiceBatch(effects: effects, acknowledgementPending: false)
    case .uncertain:
      pendingSample = sample
      return PciAdvancedErrorRootServiceBatch(effects: effects, acknowledgementPending: true)
    case .transactionFault(let offset):
      failureReported = true
      pendingSample = nil
      return PciAdvancedErrorRootServiceBatch(
        effects: effects + [.serviceFailed(.acknowledgementTransactionFault(offset: offset))],
        acknowledgementPending: false)
    case .malformedStatus(let offset, let rawValue):
      failureReported = true
      pendingSample = nil
      return PciAdvancedErrorRootServiceBatch(
        effects: effects + [
          .serviceFailed(.malformedAcknowledgementStatus(offset: offset, rawValue: rawValue))
        ], acknowledgementPending: false)
    }
  }
}
