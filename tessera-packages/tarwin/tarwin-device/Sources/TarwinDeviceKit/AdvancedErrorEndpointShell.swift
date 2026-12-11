// PCI Express Advanced Error Reporting endpoint shell execution
// (DeviceKit.md section 10.1). The endpoint service remains a pure
// serialized sampling, acknowledgement and policy machine; this adapter is
// the exact point at which its ordered effects reach driver transport,
// recovery, transparent restart and service-failure diagnostics.

import TarwinDevice

/// The shell capabilities invoked for one endpoint AER service batch. Every
/// method is an invocation boundary under the PCI family's serialization,
/// never completion evidence for the driver's asynchronous recovery or
/// restart. Implementations must already know which live service generation
/// `location` names; the topology router and this executor deliberately do
/// not translate a reused requester number across hardware generations.
public protocol PciAdvancedErrorEndpointShellCapabilities: Sendable {
  /// Transport the exact driver-visible error event to the driver of the
  /// endpoint at `location`. The event has already been derived from one
  /// validated sample and must not be sampled again, folded into a summary
  /// or reordered after its management action.
  func deliverAdvancedErrorEvent(
    at location: DeviceLocation, event: PciAdvancedErrorEvent)

  /// Invoke the driver's family-specific nonfatal-error recovery callback.
  /// Completion of that callback belongs to the ordinary driver transport;
  /// this invocation only starts the exact recovery request.
  func requestAdvancedErrorDriverRecovery(at location: DeviceLocation)

  /// Declare the endpoint driver failed through DeviceKit's ordinary
  /// transparent-restart path. Fatal-error restart subsumes any recovery
  /// callback even when nonfatal bits were present in the same sample.
  func restartAdvancedErrorDriver(at location: DeviceLocation)

  /// Record one failure of the mediated AER service machinery itself. These
  /// are service failures, not device error bits, and are exact evidence for
  /// PCI-family diagnostics and reset/removal policy.
  func advancedErrorEndpointServiceFailed(
    at location: DeviceLocation, failure: PciAdvancedErrorServiceFailure)
}

/// One invocation performed for an endpoint service effect. The values are
/// bookkeeping evidence only: the capability invocation they name has
/// already happened in the same serialized execution call.
public enum PciAdvancedErrorEndpointExecution: Equatable, Sendable {
  case eventDelivered(DeviceLocation, PciAdvancedErrorEvent)
  case driverRecoveryRequested(DeviceLocation)
  case driverRestartDeclared(DeviceLocation)
  case serviceFailed(DeviceLocation, PciAdvancedErrorServiceFailure)
}

/// One complete endpoint-service turn. `serviceBatch` is returned only as
/// acknowledgement and diagnostic evidence; its effects have already been
/// executed and must not be passed to another executor.
public struct PciAdvancedErrorEndpointTurn: Equatable, Sendable {
  public let serviceBatch: PciAdvancedErrorServiceBatch
  public let executions: [PciAdvancedErrorEndpointExecution]

  public init(
    serviceBatch: PciAdvancedErrorServiceBatch,
    executions: [PciAdvancedErrorEndpointExecution]
  ) {
    self.serviceBatch = serviceBatch
    self.executions = executions
  }
}

/// Canonical invocation adapter for endpoint AER effects.
///
/// `PciAdvancedErrorService` owns the exact sample, event ordering and RW1C
/// retry rule. This executor supplies the shell half without making that
/// machine transport-aware: every effect is invoked exactly once, in the
/// service's order, before execution evidence returns. The caller keeps the
/// executor under the same serialization as the endpoint service, driver
/// endpoint transport, recovery callback and restart machinery.
///
/// The executor is stateless because generation ownership is not ambient
/// state. The routing layer chooses the exact hardware-generation location;
/// the shell chooses the live service instance for that generation and passes
/// it mutably to `interrupt` or `poll`.
public struct PciAdvancedErrorEndpointShellExecutor<
  C: PciAdvancedErrorEndpointShellCapabilities
>: Sendable {
  public let capabilities: C

  public init(capabilities: C) {
    self.capabilities = capabilities
  }

  /// Execute one already produced service batch in exact effect order. This
  /// entry point exists for shells whose endpoint invocation boundary is
  /// externally imposed; prefer `interrupt(service:at:)` or
  /// `poll(service:at:)` where this adapter can own the complete turn.
  @discardableResult
  public func execute(
    _ batch: PciAdvancedErrorServiceBatch,
    at location: DeviceLocation
  ) -> [PciAdvancedErrorEndpointExecution] {
    var executions: [PciAdvancedErrorEndpointExecution] = []
    for effect in batch.effects {
      switch effect {
      case .deliverEvent(let event):
        capabilities.deliverAdvancedErrorEvent(at: location, event: event)
        executions.append(.eventDelivered(location, event))
      case .requestDriverRecovery:
        capabilities.requestAdvancedErrorDriverRecovery(at: location)
        executions.append(.driverRecoveryRequested(location))
      case .restartDriver:
        capabilities.restartAdvancedErrorDriver(at: location)
        executions.append(.driverRestartDeclared(location))
      case .serviceFailed(let failure):
        capabilities.advancedErrorEndpointServiceFailed(at: location, failure: failure)
        executions.append(.serviceFailed(location, failure))
      }
    }
    return executions
  }

  /// Service one endpoint interrupt and transport the resulting effects in
  /// the same serialized turn. The returned service batch is evidence only;
  /// its effects have already been invoked. `acknowledgementPending` remains
  /// the shell's exact reason to schedule a later `poll` and never means the
  /// event may be emitted again.
  @discardableResult
  public func interrupt<Access: PciAdvancedErrorConfigAccess & ~Copyable>(
    service: inout PciAdvancedErrorService<Access>,
    at location: DeviceLocation
  ) -> PciAdvancedErrorEndpointTurn {
    let batch = service.interrupt()
    return PciAdvancedErrorEndpointTurn(
      serviceBatch: batch, executions: execute(batch, at: location))
  }

  /// Retry one uncertain acknowledgement and transport any service-failure
  /// effect the retry produces. No driver error event is duplicated here:
  /// the service emits none while retrying the capture's acknowledgement.
  @discardableResult
  public func poll<Access: PciAdvancedErrorConfigAccess & ~Copyable>(
    service: inout PciAdvancedErrorService<Access>,
    at location: DeviceLocation
  ) -> PciAdvancedErrorEndpointTurn {
    let batch = service.poll()
    return PciAdvancedErrorEndpointTurn(
      serviceBatch: batch, executions: execute(batch, at: location))
  }
}
