// GPIO lines in the registry-composed platform inventory. Firmware
// describes a line by the controller's firmware path; DeviceKit connects by
// registry node. This index joins those two names once, then answers the
// exact lines a consumer's `connect` may be scoped to without scanning the
// machine.

import GPIOBus
import PlatformDevices
import PlatformServices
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

/// Exact evidence that one GPIO controller line reaches a pin controlled by
/// one pin controller. Values are formed only by `PlatformGPIORegistry` from
/// firmware's `gpio-ranges`; callers cannot invent the relation. `pin` is
/// in the pin controller's local numbering, while `line` is in the GPIO
/// controller's local numbering.
public struct PlatformGPIOPinMux: Equatable, Sendable {
  public let gpioControllerNode: UInt64
  public let gpioControllerPath: String
  public let pinControllerNode: UInt64
  public let pinControllerPath: String
  public let line: UInt32
  public let pin: UInt32
  /// The range row that proved the relation, retained for diagnostics and
  /// exact ownership auditing.
  public let rangeGPIOOffset: UInt32
  public let rangePinOffset: UInt32
  public let rangeCount: UInt32
}

/// A GPIO line endpoint whose package pin is held in GPIO mux for exactly
/// the lifetime of the endpoint lease. Copies of this value share one lease:
/// the first successful `releasePinMux` releases ownership, later calls are
/// refused, and dropping the last copy without an explicit release performs
/// a best-effort release so a manager failure cannot leave the pin muxed to
/// GPIO forever. Explicit release is the only path that reports release
/// failure and therefore the only path a correct manager uses.
public struct PlatformGPIOMuxedLine: GPIOLineEndpoint {
  fileprivate final class Lease: @unchecked Sendable {
    let pinController: any PinGPIOController
    let pin: Int
    let released = Mutex(false)

    init(pinController: any PinGPIOController, pin: Int) {
      self.pinController = pinController
      self.pin = pin
    }

    deinit {
      let shouldRelease = released.withLock { state -> Bool in
        if state { return false }
        state = true
        return true
      }
      if shouldRelease { _ = pinController.releaseGPIO(pin: pin) }
    }
  }

  private let endpoint: any GPIOLineEndpoint
  private let lease: Lease
  public let mux: PlatformGPIOPinMux
  public let line: Int

  fileprivate init(
    endpoint: any GPIOLineEndpoint, lease: Lease, mux: PlatformGPIOPinMux, line: Int
  ) {
    self.endpoint = endpoint
    self.lease = lease
    self.mux = mux
    self.line = line
  }

  private func withLine<T>(
    _ operation: (any GPIOLineEndpoint) -> Result<T, DriverError>
  ) -> Result<T, DriverError> {
    lease.released.withLock { released in
      guard !released else {
        return .failure(.invalidRequest("the GPIO pin mux lease has been released"))
      }
      return operation(endpoint)
    }
  }

  public func configure(_ direction: GPIODirection) -> Result<Void, DriverError> {
    withLine { $0.configure(direction) }
  }

  public func read() -> Result<Bool, DriverError> {
    withLine { $0.read() }
  }

  public func write(high: Bool) -> Result<Void, DriverError> {
    withLine { $0.write(high: high) }
  }

  public func interrupt(trigger: GPIOTrigger) -> Result<any InterruptSourceBackend, DriverError> {
    withLine { $0.interrupt(trigger: trigger) }
  }

  public func releaseInterrupt() -> Result<Void, DriverError> {
    withLine { $0.releaseInterrupt() }
  }

  /// Ends the assignment's pin ownership after the caller has finished with
  /// the line. The pin-controller write is serialized with endpoint use; if
  /// it fails the lease remains owned so the failure can be retried or
  /// escalated rather than ownership being lost while hardware still muxes
  /// the pin to GPIO.
  public func releasePinMux() -> Result<Void, DriverError> {
    lease.released.withLock { released in
      guard !released else {
        return .failure(.invalidRequest("the GPIO pin mux lease is already released"))
      }
      switch lease.pinController.releaseGPIO(pin: lease.pin) {
      case .success:
        released = true
        return .success(())
      case .failure(let error):
        return .failure(error)
      }
    }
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
  /// The GPIO controller has no `gpio-ranges` evidence at all, so the line
  /// is direct wiring and needs no pin-control ownership.
  case directlyWiredGPIO(line: UInt32)
  /// The GPIO controller has numerical `gpio-ranges` evidence, but no row
  /// covers this line. That mismatch is not direct wiring.
  case noPinMux(line: UInt32)
  /// More than one numerical `gpio-ranges` row covers the line, so firmware
  /// does not decide one package pin.
  case ambiguousPinMux(line: UInt32)
  /// The controller carries named-pin-group ranges. Those pins are defined
  /// by the pin-controller implementation and cannot be resolved by the
  /// registry alone, so no overlap or ownership relation may be guessed.
  case unsupportedPinMuxGroups
  /// The GPIO controller's `gpio-ranges` bytes were malformed. The mapping
  /// is unknown, never direct wiring.
  case malformedPinMuxRanges
  /// A range names a pin-controller firmware path that is not a bound
  /// platform node.
  case unknownPinController(String)
}

/// The indexed GPIO view of a platform binding. Construction costs one entry
/// per bound node; each lookup is by consumer node, controller node or exact
/// firmware path and never walks unrelated devices.
public struct PlatformGPIORegistry: Sendable {
  private struct PinMuxRanges: Sendable {
    var ranges: [PlatformGpioRange]
    var malformed: Bool
    var hasNamedGroups: Bool
  }

  private let nodes: [UInt64: PlatformNode]
  private let controllersByPath: [String: UInt64]
  private let controllerNodes: Set<UInt64>
  private let pinMuxRanges: [UInt64: PinMuxRanges]

  public init(binding: PlatformBinding) {
    nodes = binding.nodes
    var controllers: [String: UInt64] = [:]
    var muxes: [UInt64: PinMuxRanges] = [:]
    controllers.reserveCapacity(binding.nodes.count)
    for (node, description) in binding.nodes {
      controllers[description.path] = node
      if description.hasMalformedGPIORanges || !description.gpioRanges.isEmpty {
        muxes[node] = PinMuxRanges(
          ranges: description.gpioRanges, malformed: description.hasMalformedGPIORanges,
          hasNamedGroups: description.gpioRanges.contains { $0.groupName != nil })
      }
    }
    controllersByPath = controllers
    controllerNodes = Set(binding.nodes.keys)
    pinMuxRanges = muxes
  }

  /// The registry node of the controller firmware names at `path`, when the
  /// kernel registry and the firmware inventory both have it.
  public func controllerNode(forFirmwarePath path: String) -> UInt64? {
    controllersByPath[path]
  }

  /// The exact pin-control ownership relation of GPIO controller line
  /// `line`, when firmware proves one. Absence of `gpio-ranges` means the
  /// controller's lines are directly wired and yields `directlyWiredGPIO`;
  /// malformed, missing, overlapping or implementation-defined group evidence
  /// is never treated as direct wiring.
  ///
  /// Lookup touches only the bounded range rows of this one GPIO controller,
  /// never unrelated devices or consumer history.
  public func pinMux(
    forLine line: UInt32, on gpioControllerNode: UInt64
  ) -> Result<PlatformGPIOPinMux, PlatformGPIORefusal> {
    guard let controller = nodes[gpioControllerNode], controllerNodes.contains(gpioControllerNode)
    else { return .failure(.controllerNotInRegistry(gpioControllerNode)) }
    guard let rangeIndex = pinMuxRanges[gpioControllerNode] else {
      return .failure(.directlyWiredGPIO(line: line))
    }
    guard !rangeIndex.malformed else { return .failure(.malformedPinMuxRanges) }
    // The number of pins in a named group is implementation-defined. Until
    // the pin-controller transport resolves that group, even a numerical row
    // cannot be proved not to overlap it, so no relation on the controller is
    // safe to invent.
    guard !rangeIndex.hasNamedGroups else { return .failure(.unsupportedPinMuxGroups) }
    var matches: [(range: PlatformGpioRange, offset: UInt32)] = []
    for range in rangeIndex.ranges where range.groupName == nil && line >= range.gpioOffset {
      let offset = line - range.gpioOffset
      if offset < range.count { matches.append((range, offset)) }
    }
    guard let only = matches.first, matches.count == 1 else {
      return .failure(matches.isEmpty ? .noPinMux(line: line) : .ambiguousPinMux(line: line))
    }
    guard let pinControllerNode = controllersByPath[only.range.pinControllerPath] else {
      return .failure(.unknownPinController(only.range.pinControllerPath))
    }
    let pin = only.range.pinOffset + only.offset
    return .success(
      PlatformGPIOPinMux(
        gpioControllerNode: gpioControllerNode, gpioControllerPath: controller.path,
        pinControllerNode: pinControllerNode, pinControllerPath: only.range.pinControllerPath,
        line: line, pin: pin, rangeGPIOOffset: only.range.gpioOffset,
        rangePinOffset: only.range.pinOffset, rangeCount: only.range.count))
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

  /// Acquires the pin-control ownership of `mux` and scopes the GPIO
  /// controller implementation to exactly its line. The caller remains
  /// responsible for passing the implementations of the two registry nodes
  /// named in `mux`; the mux relation itself is firmware evidence formed by
  /// `pinMux(forLine:on:)`.
  ///
  /// Validation of the line against the GPIO implementation happens before
  /// the pin ownership request, so a firmware/implementation contradiction
  /// writes neither GPIO nor pin-control hardware. If pin acquisition fails,
  /// its `DriverError` is returned unchanged and no GPIO endpoint exists.
  public func scopedLine(
    for mux: PlatformGPIOPinMux, controller implementation: any GPIOController,
    pinController: any PinGPIOController
  ) -> Result<PlatformGPIOMuxedLine, DriverError> {
    guard nodes[mux.gpioControllerNode]?.path == mux.gpioControllerPath,
      nodes[mux.pinControllerNode]?.path == mux.pinControllerPath
    else {
      return .failure(.invalidRequest("GPIO pin mux evidence does not match this registry"))
    }
    let count = implementation.lineCount
    guard count >= 0, let line = Int(exactly: mux.line), line < count,
      let pin = Int(exactly: mux.pin)
    else {
      return .failure(.firmwareRejected("GPIO pin mux line is outside the GPIO controller"))
    }
    switch pinController.requestGPIO(pin: pin) {
    case .failure(let error): return .failure(error)
    case .success:
      let scoped = GPIOScopedLine(controller: implementation, line: line)
      return .success(
        PlatformGPIOMuxedLine(
          endpoint: scoped,
          lease: PlatformGPIOMuxedLine.Lease(pinController: pinController, pin: pin),
          mux: mux, line: line))
    }
  }
}
