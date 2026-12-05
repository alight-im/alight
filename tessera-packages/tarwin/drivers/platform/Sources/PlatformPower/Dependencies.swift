// Power-plane dependencies in the registry-composed platform inventory.
// Firmware describes a clock, reset, power domain, interconnect path or
// supply by the controller's firmware path plus the cells its binding
// defines; DeviceKit connects by registry node. This index joins those two
// names once, then answers the exact dependencies a consumer's driver may
// ask `PowerControl` for without scanning the machine.
//
// GPIO lines and pin-control states are dependencies of the same firmware
// shape, but they are not power-plane services: the GPIO and PinControl
// families resolve them, so they are not part of this index.

import PlatformDevices

/// One power-plane dependency as firmware assigns it to a consumer, joined
/// to the registry node of the controller the resource belongs to. The
/// dependency itself is carried unchanged: its cells are exactly those
/// firmware wrote, because each controller binding decides what they mean.
public struct PlatformResolvedDependency: Equatable, Sendable {
  public let consumerNode: UInt64
  /// The registry node of the controller firmware names. For a supply this
  /// is the regulator's node.
  public let controllerNode: UInt64
  /// The dependency as enumeration decoded it: never `.gpio` or
  /// `.pinControl`, which belong to their own families.
  public let dependency: PlatformDependency

  public init(consumerNode: UInt64, controllerNode: UInt64, dependency: PlatformDependency) {
    self.consumerNode = consumerNode
    self.controllerNode = controllerNode
    self.dependency = dependency
  }

  /// The exact opaque name the consumer's driver passes to `PowerControl`
  /// for this dependency, nil where the family has no operation for it.
  public var powerControlName: String? { dependency.powerControlName }
}

public enum PlatformPowerRefusal: Error, Equatable, Sendable {
  /// The consumer registry node has no bound platform description.
  case unknownConsumer
  /// Firmware names a controller path that is not a bound platform node.
  case unknownController(String)
  /// The registry node presented as the controller is not a bound platform
  /// node, so there is no firmware evidence that it is the controller.
  case controllerNotInRegistry(UInt64)
}

/// The indexed power-plane view of a platform binding. Construction costs
/// one entry per bound node; each lookup is by consumer node, controller
/// node or exact firmware path and never walks unrelated devices.
public struct PlatformPowerRegistry: Sendable {
  private let nodes: [UInt64: PlatformNode]
  private let controllersByPath: [String: UInt64]
  private let controllerNodes: Set<UInt64>

  public init(binding: PlatformBinding) {
    nodes = binding.nodes
    var controllers: [String: UInt64] = [:]
    controllers.reserveCapacity(binding.nodes.count)
    for (node, description) in binding.nodes {
      controllers[description.path] = node
    }
    controllersByPath = controllers
    controllerNodes = Set(binding.nodes.keys)
  }

  /// The registry node of the controller firmware names at `path`, when the
  /// kernel registry and the firmware inventory both have it.
  public func controllerNode(forFirmwarePath path: String) -> UInt64? {
    controllersByPath[path]
  }

  private func resolved(
    _ dependency: PlatformDependency, consumer consumerNode: UInt64
  ) -> Result<PlatformResolvedDependency?, PlatformPowerRefusal> {
    let controller: String
    switch dependency {
    case .clock(let path, _, _), .reset(let path, _, _), .powerDomain(let path, _),
      .interconnect(let path, _, _):
      controller = path
    case .regulator(_, let node, _):
      controller = node
    case .gpio, .pinControl:
      return .success(nil)
    }
    guard let controllerNode = controllersByPath[controller] else {
      return .failure(.unknownController(controller))
    }
    return .success(
      PlatformResolvedDependency(
        consumerNode: consumerNode, controllerNode: controllerNode, dependency: dependency))
  }

  /// Every power-plane dependency firmware assigns to `consumerNode`, in
  /// dependency order. A controller path that does not join to the registry
  /// refuses the list rather than silently dropping firmware evidence.
  public func dependencies(
    of consumerNode: UInt64
  ) -> Result<[PlatformResolvedDependency], PlatformPowerRefusal> {
    guard let consumer = nodes[consumerNode] else { return .failure(.unknownConsumer) }
    var resolved: [PlatformResolvedDependency] = []
    for dependency in consumer.dependencies {
      switch self.resolved(dependency, consumer: consumerNode) {
      case .success(let dependency?): resolved.append(dependency)
      case .success(nil): break
      case .failure(let refusal): return .failure(refusal)
      }
    }
    return .success(resolved)
  }

  /// The power-plane dependencies of `consumerNode` whose controller is
  /// `controllerNode`, in dependency order. A family connection carries no
  /// further discriminator, so this is how the manager learns which of the
  /// consumer's clocks, resets, domains and supplies the implementation it
  /// was handed answers for. Dependencies on other controllers are not
  /// evidence against the connection; a controller path that joins to no
  /// bound node at all still refuses the answer, because firmware evidence
  /// is never silently dropped.
  public func dependencies(
    of consumerNode: UInt64, on controllerNode: UInt64
  ) -> Result<[PlatformResolvedDependency], PlatformPowerRefusal> {
    guard nodes[consumerNode] != nil else { return .failure(.unknownConsumer) }
    guard controllerNodes.contains(controllerNode) else {
      return .failure(.controllerNotInRegistry(controllerNode))
    }
    switch dependencies(of: consumerNode) {
    case .failure(let refusal): return .failure(refusal)
    case .success(let all):
      return .success(all.filter { $0.controllerNode == controllerNode })
    }
  }
}
