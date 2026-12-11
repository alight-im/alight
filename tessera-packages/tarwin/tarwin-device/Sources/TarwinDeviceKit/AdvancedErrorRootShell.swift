// PCI Express Advanced Error Reporting root shell execution (DeviceKit.md
// section 10.1). The root service owns capture and acknowledgement; the
// routing executor owns trusted requester resolution. This adapter joins
// those two exact halves in one serialized interrupt or retry turn.

import TarwinDevice

/// One complete root-error service turn. `serviceBatch` is returned only as
/// acknowledgement and diagnostic evidence; every routing effect it carried
/// has already been executed and must not be routed again.
public struct PciAdvancedErrorRootTurn: Equatable, Sendable {
  public let serviceBatch: PciAdvancedErrorRootServiceBatch
  public let routingExecutions: [PciAdvancedErrorRoutingExecution]

  public init(
    serviceBatch: PciAdvancedErrorRootServiceBatch,
    routingExecutions: [PciAdvancedErrorRoutingExecution]
  ) {
    self.serviceBatch = serviceBatch
    self.routingExecutions = routingExecutions
  }
}

/// Canonical invocation adapter around one root-error receiver.
///
/// Construct this value in the same serialized hardware-generation
/// transition as its immutable topology and dependent endpoint services.
/// `interrupt(service:)` samples and acknowledges through the root service,
/// then resolves every resulting requester effect exactly once through the
/// routing executor. `poll(service:)` retries only hardware ownership: the
/// service emits no routing effect for the retry, so no endpoint interrupt
/// can be duplicated. As with the underlying executors, invocation records
/// are evidence for bookkeeping and diagnostics, not work the caller may
/// perform a second time.
///
/// The adapter is not a serialization boundary of its own. Keep it under
/// the PCI-family serialization that owns the root function's configuration
/// access, interrupt-controller input, topology generation and endpoint
/// service registry.
public struct PciAdvancedErrorRootShellExecutor<
  C: PciAdvancedErrorRoutingShellCapabilities
>: Sendable {
  public let routing: PciAdvancedErrorRootRoutingExecutor<C>

  /// Nil when `root` is not validated root-error evidence of `topology`.
  public init?(root: DeviceLocation, topology: PciAdvancedErrorTopology, capabilities: C) {
    guard let routing = PciAdvancedErrorRootRoutingExecutor(
      root: root, topology: topology, capabilities: capabilities)
    else { return nil }
    self.routing = routing
  }

  public init(routing: PciAdvancedErrorRootRoutingExecutor<C>) {
    self.routing = routing
  }

  /// Read the architected root reporting command through the same serialized
  /// root-service ownership used by interrupt capture. Interrupt-controller
  /// masking remains the shell's separate obligation; this method never
  /// treats controller state as hardware command evidence.
  public func readCommand<Access: PciAdvancedErrorConfigAccess & ~Copyable>(
    service: inout PciAdvancedErrorRootService<Access>
  ) -> Result<PciAdvancedErrorRootCommand, PciAdvancedErrorSamplingFailure> {
    service.readCommand()
  }

  /// Replace the architected root reporting command through the same
  /// serialized root-service ownership. The exact write result is returned;
  /// no routing effect exists because command state is interrupt policy, not
  /// downstream error evidence.
  @discardableResult
  public func writeCommand<Access: PciAdvancedErrorConfigAccess & ~Copyable>(
    service: inout PciAdvancedErrorRootService<Access>,
    command: PciAdvancedErrorRootCommand
  ) -> PciAdvancedErrorRootCommandWrite {
    service.writeCommand(command)
  }

  /// Service one root-error interrupt and execute every resulting routing
  /// effect in the same serialized turn. `acknowledgementPending` in the
  /// returned batch is exact evidence for a later poll; it never means
  /// requester routing may be repeated.
  @discardableResult
  public func interrupt<Access: PciAdvancedErrorConfigAccess & ~Copyable>(
    service: inout PciAdvancedErrorRootService<Access>
  ) -> PciAdvancedErrorRootTurn {
    let batch = service.interrupt()
    return PciAdvancedErrorRootTurn(
      serviceBatch: batch, routingExecutions: routing.execute(batch))
  }

  /// Retry an uncertain root acknowledgement. A retry ordinarily routes
  /// nothing; if acknowledgement completion itself fails, the exact root
  /// service-failure effect is still delivered to the routing shell hook.
  @discardableResult
  public func poll<Access: PciAdvancedErrorConfigAccess & ~Copyable>(
    service: inout PciAdvancedErrorRootService<Access>
  ) -> PciAdvancedErrorRootTurn {
    let batch = service.poll()
    return PciAdvancedErrorRootTurn(
      serviceBatch: batch, routingExecutions: routing.execute(batch))
  }
}
