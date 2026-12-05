// GPIO interrupts in the registry-composed platform inventory. Firmware
// describes a line by the controller's firmware path; DeviceKit connects by
// registry node. This index joins those two names once, then answers the
// exact line a consumer's `connect` may be scoped to without scanning the
// machine.

import GPIOBus
import PlatformDevices

/// One GPIO interrupt line as firmware assigns it to a consumer, with the
/// registry node of the controller the line belongs to.
public struct PlatformGPIOInterrupt: Equatable, Sendable {
  public let consumerNode: UInt64
  public let controllerNode: UInt64
  public let controllerPath: String
  public let pin: UInt16
  public let trigger: PlatformInterruptTrigger
  public let activeLow: Bool
  public let shared: Bool

  public init(
    consumerNode: UInt64, controllerNode: UInt64, controllerPath: String, pin: UInt16,
    trigger: PlatformInterruptTrigger, activeLow: Bool, shared: Bool
  ) {
    self.consumerNode = consumerNode
    self.controllerNode = controllerNode
    self.controllerPath = controllerPath
    self.pin = pin
    self.trigger = trigger
    self.activeLow = activeLow
    self.shared = shared
  }
}

public enum PlatformGPIORefusal: Error, Equatable, Sendable {
  /// The consumer registry node has no bound platform description.
  case unknownConsumer
  /// Firmware names a GPIO controller path that is not a bound platform node.
  case unknownController(String)
  /// The registry node presented as the controller is not a bound platform
  /// node, so there is no firmware evidence that it is the controller.
  case controllerNotInRegistry(UInt64)
  /// The consumer has no GPIO interrupt on the controller it connected to.
  case noInterrupt
  /// More than one of the consumer's GPIO interrupts is a line of the same
  /// controller; an undiscriminated family connection cannot choose one.
  case ambiguousInterrupt
  /// The controller implementation does not have the pin firmware assigned.
  case lineOutsideController(pin: UInt16, lineCount: Int)
}

/// The indexed GPIO view of a platform binding. Construction costs one entry
/// per bound node; each lookup is by consumer node, controller node or exact
/// firmware path and never walks unrelated devices.
public struct PlatformGPIORegistry: Sendable {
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

  private func line(
    _ resource: PlatformResource, consumer consumerNode: UInt64
  ) -> Result<PlatformGPIOInterrupt?, PlatformGPIORefusal> {
    guard case .gpioInterrupt(
      let controllerPath, let pin, let trigger, let activeLow, let shared) = resource
    else { return .success(nil) }
    guard let controllerNode = controllersByPath[controllerPath] else {
      return .failure(.unknownController(controllerPath))
    }
    return .success(
      PlatformGPIOInterrupt(
        consumerNode: consumerNode, controllerNode: controllerNode,
        controllerPath: controllerPath, pin: pin, trigger: trigger, activeLow: activeLow,
        shared: shared))
  }

  /// Every GPIO interrupt firmware assigns to `consumerNode`, in resource
  /// order. A controller path that does not join to the registry refuses the
  /// list rather than silently dropping firmware evidence.
  public func interrupts(
    of consumerNode: UInt64
  ) -> Result<[PlatformGPIOInterrupt], PlatformGPIORefusal> {
    guard let consumer = nodes[consumerNode] else { return .failure(.unknownConsumer) }
    var lines: [PlatformGPIOInterrupt] = []
    for resource in consumer.resources {
      switch line(resource, consumer: consumerNode) {
      case .success(let line?): lines.append(line)
      case .success(nil): break
      case .failure(let refusal): return .failure(refusal)
      }
    }
    return .success(lines)
  }

  /// The one GPIO interrupt through which `consumerNode` may connect to
  /// `controllerNode`. A connection has no further discriminator, so zero
  /// and multiple matching lines are both refused instead of guessed.
  public func interrupt(
    of consumerNode: UInt64, on controllerNode: UInt64
  ) -> Result<PlatformGPIOInterrupt, PlatformGPIORefusal> {
    guard let consumer = nodes[consumerNode] else { return .failure(.unknownConsumer) }
    guard controllerNodes.contains(controllerNode) else {
      return .failure(.controllerNotInRegistry(controllerNode))
    }
    var matches: [PlatformGPIOInterrupt] = []
    for resource in consumer.resources {
      guard case .gpioInterrupt(
        let controllerPath, let pin, let trigger, let activeLow, let shared) = resource,
        controllersByPath[controllerPath] == controllerNode
      else { continue }
      matches.append(
        PlatformGPIOInterrupt(
          consumerNode: consumerNode, controllerNode: controllerNode,
          controllerPath: controllerPath, pin: pin, trigger: trigger, activeLow: activeLow,
          shared: shared))
    }
    guard let only = matches.first, matches.count == 1 else {
      return .failure(matches.isEmpty ? .noInterrupt : .ambiguousInterrupt)
    }
    return .success(only)
  }

  /// Scopes the controller implementation the manager returned for
  /// `interrupt.controllerNode` to exactly the line firmware assigned. The
  /// caller remains responsible for passing the implementation of that node;
  /// this check refuses the composition when firmware's pin cannot exist on
  /// the controller it was handed.
  public func scopedLine(
    for interrupt: PlatformGPIOInterrupt, controller implementation: any GPIOController
  ) -> Result<GPIOScopedLine, PlatformGPIORefusal> {
    let count = implementation.lineCount
    guard count >= 0, Int(interrupt.pin) < count else {
      return .failure(.lineOutsideController(pin: interrupt.pin, lineCount: count))
    }
    return .success(GPIOScopedLine(controller: implementation, line: Int(interrupt.pin)))
  }
}
