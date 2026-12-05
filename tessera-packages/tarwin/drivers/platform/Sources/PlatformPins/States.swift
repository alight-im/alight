// Pin-control states in the registry-composed platform inventory. A
// consumer's `pinctrl-N` property lists state nodes by phandle; DeviceKit
// connects by registry node. This index joins each state to the registry
// node of the controller whose node is its nearest described ancestor once,
// then answers the exact states one controller implementation may be asked
// to select without scanning the machine.

import PlatformDevices
import PlatformServices
import TarwinDeviceKit

/// One pin-control state as firmware assigns it to a consumer, joined to
/// the registry node of the controller below which the state is described.
public struct PlatformResolvedPinState: Equatable, Sendable {
  public let consumerNode: UInt64
  /// The registry node of the pin controller.
  public let controllerNode: UInt64
  /// The controller's firmware path.
  public let controllerPath: String
  /// The position of the `pinctrl-N` property that names the state.
  public let position: UInt32
  /// The entry of `pinctrl-names` at that position, where firmware gave one.
  public let name: String?
  /// The phandle the `PinControl` implementation resolves to a state number.
  public let firmwareHandle: UInt32
  /// The state node's firmware path.
  public let statePath: String

  public init(
    consumerNode: UInt64, controllerNode: UInt64, controllerPath: String, position: UInt32,
    name: String?, firmwareHandle: UInt32, statePath: String
  ) {
    self.consumerNode = consumerNode
    self.controllerNode = controllerNode
    self.controllerPath = controllerPath
    self.position = position
    self.name = name
    self.firmwareHandle = firmwareHandle
    self.statePath = statePath
  }
}

public enum PlatformPinControlRefusal: Error, Equatable, Sendable {
  /// The consumer registry node has no bound platform description.
  case unknownConsumer
  /// A state node has no bound controller ancestor, so its phandle cannot be
  /// joined to a registry node without guessing. The string is the state's
  /// firmware path.
  case unknownController(String)
  /// The registry node presented as the controller is not a bound platform
  /// node, so there is no firmware evidence that it is the controller.
  case controllerNotInRegistry(UInt64)
}

/// The indexed pin-control view of a platform binding. Construction costs
/// one entry per bound node; each lookup is by consumer node, controller
/// node or exact firmware path and never walks unrelated devices.
public struct PlatformPinControlRegistry: Sendable {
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

  private static func parentPath(of path: String) -> String? {
    guard path != "/", let slash = path.lastIndex(of: "/") else { return nil }
    if slash == path.startIndex { return "/" }
    return String(path[..<slash])
  }

  /// The nearest described proper ancestor of the state node. State nodes
  /// are data, not devices, so in a well-formed tree that ancestor is the
  /// pin controller; an intervening device would make the firmware shape one
  /// no pin-control binding defines.
  private func controller(ofStateAt statePath: String) -> (path: String, node: UInt64)? {
    var ancestor = Self.parentPath(of: statePath)
    while let path = ancestor, path != "/" {
      if let node = controllersByPath[path] { return (path, node) }
      ancestor = Self.parentPath(of: path)
    }
    return nil
  }

  private func resolved(
    _ state: PlatformPinControlState, position: UInt32, name: String?, consumer consumerNode: UInt64
  ) -> Result<PlatformResolvedPinState, PlatformPinControlRefusal> {
    guard let controller = controller(ofStateAt: state.path) else {
      return .failure(.unknownController(state.path))
    }
    return .success(
      PlatformResolvedPinState(
        consumerNode: consumerNode, controllerNode: controller.node,
        controllerPath: controller.path, position: position, name: name,
        firmwareHandle: state.handle, statePath: state.path))
  }

  /// Every pin-control state firmware assigns to `consumerNode`, in
  /// dependency order and in the order the states are listed inside each
  /// `pinctrl-N` property. A state whose controller cannot be joined to the
  /// registry refuses the list rather than silently dropping firmware
  /// evidence.
  public func states(
    of consumerNode: UInt64
  ) -> Result<[PlatformResolvedPinState], PlatformPinControlRefusal> {
    guard let consumer = nodes[consumerNode] else { return .failure(.unknownConsumer) }
    var states: [PlatformResolvedPinState] = []
    for dependency in consumer.dependencies {
      guard case .pinControl(let position, let name, let firmwareStates) = dependency else {
        continue
      }
      for state in firmwareStates {
        switch resolved(state, position: position, name: name, consumer: consumerNode) {
        case .success(let state): states.append(state)
        case .failure(let refusal): return .failure(refusal)
        }
      }
    }
    return .success(states)
  }

  /// The pin-control states of `consumerNode` that belong to
  /// `controllerNode`, in firmware order. A family connection carries no
  /// further discriminator, so this is how the manager learns which states
  /// the implementation it was handed answers for. States on other
  /// controllers are not evidence against the connection; a state whose
  /// controller joins to no bound node at all still refuses the answer,
  /// because firmware evidence is never silently dropped.
  public func states(
    of consumerNode: UInt64, on controllerNode: UInt64
  ) -> Result<[PlatformResolvedPinState], PlatformPinControlRefusal> {
    guard nodes[consumerNode] != nil else { return .failure(.unknownConsumer) }
    guard controllerNodes.contains(controllerNode) else {
      return .failure(.controllerNotInRegistry(controllerNode))
    }
    switch states(of: consumerNode) {
    case .failure(let refusal): return .failure(refusal)
    case .success(let all): return .success(all.filter { $0.controllerNode == controllerNode })
    }
  }

  /// Resolves the firmware handle of one joined state through the controller
  /// implementation the manager returned for `state.controllerNode`. The
  /// caller remains responsible for passing the implementation of that node.
  public func stateNumber(
    for state: PlatformResolvedPinState, controller implementation: any PinController
  ) -> Result<Int, DriverError> {
    implementation.state(firmwareHandle: state.firmwareHandle)
  }
}
