// PCI Express Advanced Error Reporting endpoint-service registry
// (DeviceKit.md section 10.1). The topology proves which function locations
// may own endpoint AER services; this registry is the immutable live-service
// population of one such topology generation. It never patches a reused
// requester generation in place: hardware reconciliation replaces the whole
// registry in the same serialized transition that replaces topology.

import TarwinDevice

/// Why a live endpoint-service registry cannot be composed. These are shell
/// composition errors, not device error evidence.
public enum PciAdvancedErrorEndpointRegistryRejection: Error, Equatable, Sendable {
  /// Two service nodes claimed the same hardware location.
  case duplicateLocation(DeviceLocation)
  /// A service node names firmware absent from the topology generation.
  case endpointOutsideTopology(DeviceLocation)
  /// Enumeration proved the function has no AER capability, so no endpoint
  /// service can exist for it in this generation.
  case endpointWithoutAdvancedErrorCapability(DeviceLocation)
  /// Enumeration rejected the function's AER evidence. A live service must
  /// never be manufactured beside fail-closed evidence.
  case endpointHasMalformedEvidence(DeviceLocation, PciAdvancedErrorDiscoveryRejection)
}

/// One live endpoint AER service node. The reference is shared only inside
/// the PCI family's serialized configuration/interrupt ownership; the
/// move-only service inside it remains exclusively owned while the endpoint
/// shell executor runs interrupt or acknowledgement-retry turns.
public final class PciAdvancedErrorEndpointServiceNode<
  Access: PciAdvancedErrorConfigAccess & ~Copyable,
  C: PciAdvancedErrorEndpointShellCapabilities
>: @unchecked Sendable {
  public let location: DeviceLocation
  private let shellExecutor: PciAdvancedErrorEndpointShellExecutor<C>
  private var service: PciAdvancedErrorService<Access>

  public init(
    location: DeviceLocation,
    service: consuming PciAdvancedErrorService<Access>,
    shellExecutor: PciAdvancedErrorEndpointShellExecutor<C>
  ) {
    self.location = location
    self.shellExecutor = shellExecutor
    self.service = consume service
  }

  /// Whether this node's captured endpoint sample still owns an uncertain
  /// acknowledgement. The value is exact only under the shell serialization
  /// that also invokes interrupt and poll.
  public var acknowledgementPending: Bool {
    service.acknowledgementPending
  }

  /// Replace the service machine after the exact shell reset or recovery
  /// transition that created the replacement. This is not a hardware-generation
  /// patch: `location` and the topology identity remain the same, and the old
  /// machine is consumed rather than run beside its replacement.
  public func replaceService(_ replacement: consuming PciAdvancedErrorService<Access>) {
    service = consume replacement
  }

  /// Apply ECRC policy through the same serialized service ownership. The
  /// composition still chooses enumeration, reset or recovery timing; this
  /// node only prevents the configuration transaction from bypassing the live
  /// service machine.
  @discardableResult
  public func applyEcrcPolicy(
    _ policy: PciAdvancedErrorEcrcPolicy
  ) -> PciAdvancedErrorEcrcWrite {
    service.applyEcrcPolicy(policy)
  }

  /// Invoke one complete serialized endpoint interrupt turn. The sample may
  /// be quiescent or the machinery may report failure through the endpoint
  /// shell capabilities; both are still complete invocations of the live node.
  public func invokeInterrupt() {
    _ = shellExecutor.interrupt(service: &service, at: location)
  }

  /// Invoke one complete acknowledgement-retry turn. A quiescent machine
  /// performs no driver or hardware effect, exactly as the service's
  /// `.quiescent` batch.
  public func pollAcknowledgement() {
    _ = shellExecutor.poll(service: &service, at: location)
  }
}

/// The immutable live endpoint-service population of one AER topology
/// generation. Mutating a service machine is serialized inside its node, but
/// the location-to-node map never changes: a device removal, insertion or
/// requester reuse is a new hardware generation and therefore a new registry.
public final class PciAdvancedErrorEndpointServiceRegistry<
  Access: PciAdvancedErrorConfigAccess & ~Copyable,
  C: PciAdvancedErrorEndpointShellCapabilities
>: @unchecked Sendable {
  public typealias Node = PciAdvancedErrorEndpointServiceNode<Access, C>

  private let services: [DeviceLocation: Node]

  private init(services: [DeviceLocation: Node]) {
    self.services = services
  }

  /// Compose the exact live-service population for `topology`. Nodes may be
  /// absent for endpoint-capable functions whose service is not live yet; root
  /// routing then receives explicit unavailable-service evidence. When that
  /// service later starts, the serialized shell composes and publishes a
  /// replacement registry carrying the still-live nodes beside the new one
  /// rather than mutating the registry behind an in-flight routing executor.
  /// A node may never be present for unknown, capability-less or malformed
  /// hardware evidence.
  public static func compose(
    nodes: [Node], topology: PciAdvancedErrorTopology
  ) -> Result<PciAdvancedErrorEndpointServiceRegistry<Access, C>,
    PciAdvancedErrorEndpointRegistryRejection>
  {
    var services: [DeviceLocation: Node] = [:]
    for node in nodes {
      let location = node.location
      guard topology.containsDevice(location) else {
        return .failure(.endpointOutsideTopology(location))
      }
      if let rejection = topology.advancedErrorDiscoveryRejection(at: location) {
        return .failure(.endpointHasMalformedEvidence(location, rejection))
      }
      guard topology.hasAdvancedErrorServiceCapability(location) else {
        return .failure(.endpointWithoutAdvancedErrorCapability(location))
      }
      guard services.updateValue(node, forKey: location) == nil else {
        return .failure(.duplicateLocation(location))
      }
    }
    return .success(PciAdvancedErrorEndpointServiceRegistry(services: services))
  }

  /// Invoke the live endpoint interrupt at `location`. False is exact
  /// unavailable-service evidence for the routing shell, distinct from an
  /// invoked service that merely found no device error bits.
  public func invokeAdvancedErrorEndpoint(at location: DeviceLocation) -> Bool {
    guard let node = services[location] else { return false }
    node.invokeInterrupt()
    return true
  }

  /// Poll one live endpoint acknowledgement retry. False means no live
  /// machine exists at the exact location.
  public func pollAdvancedErrorEndpoint(at location: DeviceLocation) -> Bool {
    guard let node = services[location] else { return false }
    node.pollAcknowledgement()
    return true
  }

  /// Whether the exact live node still owns an uncertain acknowledgement.
  /// Absence and a completed acknowledgement both produce false; callers that
  /// need the distinction invoke the serialized retry and use its result.
  public func acknowledgementPending(at location: DeviceLocation) -> Bool {
    services[location]?.acknowledgementPending ?? false
  }

  /// Apply ECRC policy through the exact live service at `location`. Nil is
  /// unavailable-service evidence; a non-nil result is the service machine's
  /// exact configuration-transaction outcome.
  @discardableResult
  public func applyEcrcPolicy(
    at location: DeviceLocation, policy: PciAdvancedErrorEcrcPolicy
  ) -> PciAdvancedErrorEcrcWrite? {
    services[location]?.applyEcrcPolicy(policy)
  }

  /// Replace the service machine at `location` after the exact shell reset or
  /// recovery transition that created the replacement. False means no live
  /// service node exists at that location in this registry generation.
  @discardableResult
  public func replaceService(
    at location: DeviceLocation,
    replacement: consuming PciAdvancedErrorService<Access>
  ) -> Bool {
    guard let node = services[location] else { return false }
    node.replaceService(consume replacement)
    return true
  }
}

/// Diagnostic hooks of AER root routing. Separating them from endpoint
/// invocation lets the immutable registry supply the invocation half while
/// the PCI-family composition keeps ownership of diagnostics.
public protocol PciAdvancedErrorRoutingDiagnostics: Sendable {
  /// Record root evidence whose requester cannot be resolved through trusted
  /// topology. The root capture is still acknowledged by the root service;
  /// this hook exists so the unroutable message itself is never silent.
  func unroutableAdvancedError(
    root: DeviceLocation, message: PciAdvancedErrorRoutedMessage,
    failure: PciAdvancedErrorRouteFailure)

  /// Record root evidence whose endpoint-capable function has no live service
  /// in the shell's current topology generation.
  func unavailableAdvancedErrorEndpoint(
    root: DeviceLocation, location: DeviceLocation,
    message: PciAdvancedErrorRoutedMessage)

  /// Record a failure of the root capture/acknowledgement machine itself.
  func rootAdvancedErrorServiceFailed(
    root: DeviceLocation, failure: PciAdvancedErrorRootServiceFailure)
}

/// A complete routing-shell implementation backed by the immutable endpoint
/// registry. Endpoint invocation is exact registry lookup and a complete
/// serialized endpoint interrupt turn; unroutable, unavailable and root
/// service failure evidence remain owned by the composition's diagnostics.
public struct PciAdvancedErrorEndpointRegistryRoutingShell<
  Access: PciAdvancedErrorConfigAccess & ~Copyable,
  C: PciAdvancedErrorEndpointShellCapabilities,
  D: PciAdvancedErrorRoutingDiagnostics
>: PciAdvancedErrorRoutingShellCapabilities {
  public let registry: PciAdvancedErrorEndpointServiceRegistry<Access, C>
  public let diagnostics: D

  public init(
    registry: PciAdvancedErrorEndpointServiceRegistry<Access, C>, diagnostics: D
  ) {
    self.registry = registry
    self.diagnostics = diagnostics
  }

  public func invokeAdvancedErrorEndpoint(at location: DeviceLocation) -> Bool {
    registry.invokeAdvancedErrorEndpoint(at: location)
  }

  public func unroutableAdvancedError(
    root: DeviceLocation, message: PciAdvancedErrorRoutedMessage,
    failure: PciAdvancedErrorRouteFailure
  ) {
    diagnostics.unroutableAdvancedError(root: root, message: message, failure: failure)
  }

  public func unavailableAdvancedErrorEndpoint(
    root: DeviceLocation, location: DeviceLocation,
    message: PciAdvancedErrorRoutedMessage
  ) {
    diagnostics.unavailableAdvancedErrorEndpoint(
      root: root, location: location, message: message)
  }

  public func rootAdvancedErrorServiceFailed(
    root: DeviceLocation, failure: PciAdvancedErrorRootServiceFailure
  ) {
    diagnostics.rootAdvancedErrorServiceFailed(root: root, failure: failure)
  }
}
