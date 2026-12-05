// GPIO lines in the registry-composed platform inventory. Firmware
// describes a line by the controller's firmware path; DeviceKit connects by
// registry node. This index joins those two names once, then answers the
// exact lines a consumer's `connect` may be scoped to without scanning the
// machine.

import GPIOBus
import PlatformDevices
import Synchronization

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

/// One general-purpose GPIO line as firmware assigns it to a consumer,
/// joined to the registry node of the controller the line belongs to.
/// `position` is the consumer resource's index, so several lines on one
/// controller keep firmware order without being collapsed or guessed.
public struct PlatformGPIOAssignedLine: Equatable, Sendable {
  public let consumerNode: UInt64
  public let controllerNode: UInt64
  public let controllerPath: String
  public let pin: UInt16
  public let input: Bool
  public let output: Bool
  public let position: Int

  public init(
    consumerNode: UInt64, controllerNode: UInt64, controllerPath: String, pin: UInt16,
    input: Bool, output: Bool, position: Int
  ) {
    self.consumerNode = consumerNode
    self.controllerNode = controllerNode
    self.controllerPath = controllerPath
    self.pin = pin
    self.input = input
    self.output = output
    self.position = position
  }
}

/// A line endpoint narrowed both to the pin firmware assigned and to the
/// directions that firmware permits. The restriction is enforced at the
/// endpoint rather than trusted to every consumer driver.
public struct PlatformGPIOAssignedEndpoint: GPIOLineEndpoint {
  private enum Configured: Equatable, Sendable {
    case input, output
  }

  /// Copies of one endpoint are the same grant, so they share the direction
  /// the grant was committed to.
  private final class ConfigurationBox: Sendable {
    let configured = Mutex<Configured?>(nil)
  }

  private let endpoint: GPIOScopedLine
  private let configuration = ConfigurationBox()
  public let input: Bool
  public let output: Bool

  public var line: Int { endpoint.line }

  public init(endpoint: GPIOScopedLine, input: Bool, output: Bool) {
    self.endpoint = endpoint
    self.input = input
    self.output = output
  }

  public func configure(_ direction: GPIODirection) -> Result<Void, DriverError> {
    switch direction {
    case .input:
      guard input else { return .failure(.invalidRequest("firmware does not permit GPIO input")) }
    case .output(_):
      guard output else { return .failure(.invalidRequest("firmware does not permit GPIO output")) }
    }
    // Commit the grant's direction in the same critical section as the
    // controller operation, so a concurrent read never observes configured
    // hardware while the endpoint still believes the line is unconfigured.
    return configuration.configured.withLock { configured in
      let result = endpoint.configure(direction)
      if case .success = result {
        switch direction {
        case .input: configured = .input
        case .output(_): configured = .output
        }
      }
      return result
    }
  }

  public func read() -> Result<Bool, DriverError> {
    // Reading an output the endpoint itself configured is the controller's
    // driven-level readback, not input use. Before such a configuration an
    // output-only line cannot be sampled at all.
    let outputReadback = configuration.configured.withLock { $0 == .output }
    guard input || output && outputReadback else {
      return .failure(.invalidRequest("firmware does not permit GPIO input"))
    }
    return endpoint.read()
  }

  public func write(high: Bool) -> Result<Void, DriverError> {
    guard output else { return .failure(.invalidRequest("firmware does not permit GPIO output")) }
    return endpoint.write(high: high)
  }

  public func interrupt(trigger: GPIOTrigger) -> Result<any InterruptSourceBackend, DriverError> {
    guard input else { return .failure(.invalidRequest("firmware does not permit GPIO input")) }
    return endpoint.interrupt(trigger: trigger)
  }

  public func releaseInterrupt() -> Result<Void, DriverError> {
    endpoint.releaseInterrupt()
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
  /// The consumer has no general-purpose GPIO line on the controller it
  /// connected to.
  case noLine
  /// More than one general-purpose GPIO line of the consumer is on the same
  /// controller; an undiscriminated family connection cannot choose one.
  case ambiguousLine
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

  private func assigned(
    _ resource: PlatformResource, position: Int, consumer consumerNode: UInt64
  ) -> Result<PlatformGPIOAssignedLine?, PlatformGPIORefusal> {
    guard case .gpioLine(let controllerPath, let pin, let input, let output) = resource else {
      return .success(nil)
    }
    guard let controllerNode = controllersByPath[controllerPath] else {
      return .failure(.unknownController(controllerPath))
    }
    return .success(
      PlatformGPIOAssignedLine(
        consumerNode: consumerNode, controllerNode: controllerNode,
        controllerPath: controllerPath, pin: pin, input: input, output: output,
        position: position))
  }

  /// Every general-purpose GPIO line firmware assigns to `consumerNode`, in
  /// resource order. A controller path that does not join to the registry
  /// refuses the list rather than silently dropping firmware evidence.
  public func lines(
    of consumerNode: UInt64
  ) -> Result<[PlatformGPIOAssignedLine], PlatformGPIORefusal> {
    guard let consumer = nodes[consumerNode] else { return .failure(.unknownConsumer) }
    var lines: [PlatformGPIOAssignedLine] = []
    for (position, resource) in consumer.resources.enumerated() {
      switch assigned(resource, position: position, consumer: consumerNode) {
      case .success(let line?): lines.append(line)
      case .success(nil): break
      case .failure(let refusal): return .failure(refusal)
      }
    }
    return .success(lines)
  }

  /// The general-purpose GPIO lines of `consumerNode` that belong to
  /// `controllerNode`, in firmware order. Lines on other controllers are not
  /// evidence against the connection; a line whose controller joins to no
  /// bound node still refuses the answer because firmware evidence is never
  /// silently dropped.
  public func lines(
    of consumerNode: UInt64, on controllerNode: UInt64
  ) -> Result<[PlatformGPIOAssignedLine], PlatformGPIORefusal> {
    guard nodes[consumerNode] != nil else { return .failure(.unknownConsumer) }
    guard controllerNodes.contains(controllerNode) else {
      return .failure(.controllerNotInRegistry(controllerNode))
    }
    switch lines(of: consumerNode) {
    case .failure(let refusal): return .failure(refusal)
    case .success(let all): return .success(all.filter { $0.controllerNode == controllerNode })
    }
  }

  /// The one general-purpose GPIO line through which `consumerNode` may
  /// connect to `controllerNode`. As with an interrupt, an undiscriminated
  /// family connection may choose only exactly one; consumers with several
  /// lines use `lines(of:on:)` and their own firmware-order contract.
  public func line(
    of consumerNode: UInt64, on controllerNode: UInt64
  ) -> Result<PlatformGPIOAssignedLine, PlatformGPIORefusal> {
    switch lines(of: consumerNode, on: controllerNode) {
    case .failure(let refusal): return .failure(refusal)
    case .success(let lines):
      guard let only = lines.first, lines.count == 1 else {
        return .failure(lines.isEmpty ? .noLine : .ambiguousLine)
      }
      return .success(only)
    }
  }

  /// Scopes the controller implementation to exactly the assigned pin and
  /// wraps it in the endpoint that enforces firmware's input/output
  /// restriction.
  public func scopedLine(
    for assigned: PlatformGPIOAssignedLine, controller implementation: any GPIOController
  ) -> Result<PlatformGPIOAssignedEndpoint, PlatformGPIORefusal> {
    let count = implementation.lineCount
    guard count >= 0, Int(assigned.pin) < count else {
      return .failure(.lineOutsideController(pin: assigned.pin, lineCount: count))
    }
    return .success(
      PlatformGPIOAssignedEndpoint(
        endpoint: GPIOScopedLine(controller: implementation, line: Int(assigned.pin)),
        input: assigned.input, output: assigned.output))
  }
}
