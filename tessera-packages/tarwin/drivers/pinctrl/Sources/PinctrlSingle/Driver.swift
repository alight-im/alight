// The controller as DeviceKit runs it (DeviceKit.md sections 8.2 and 14.3):
// the `Driver` of a `pinctrl-single` node and the `PinControl` family it
// registers there.

import PlatformServices
import Synchronization
import TarwinDeviceKit

/// What the driver's process gives the driver. The driver runtime
/// implements it.
public protocol PinctrlSingleEnvironment: Sendable {
  /// The slot's register range, mapped as device memory.
  func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError>
  /// What firmware says about the controller and its states
  /// (`pinctrlSingleDescription` reads it from a flattened device tree).
  func description(_ slot: DeviceSlotHandle) -> Result<PinctrlSingleDescription, DriverError>
}

/// The `PinControl` family's implementation.
public final class PinctrlSingleController: PinController, PinGPIOController {
  enum Phase: Sendable { case running, suspended, leaving, stopped, removed }

  struct State: Sendable {
    var pins: PinctrlSinglePins
    var phase = Phase.running
  }
  private let state: Mutex<State>
  public let pinCount: Int
  public let stateCount: Int

  init(pins: PinctrlSinglePins) {
    pinCount = pins.pinCount
    stateCount = pins.states.count
    state = Mutex(State(pins: pins))
  }

  public var counters: PinctrlSingleCounters { state.withLock { $0.pins.counters } }
  /// The states firmware describes that are not offered, with why.
  public var diagnostics: [String] { state.withLock { $0.pins.diagnostics } }

  private func running<Value: Sendable>(
    _ body: (inout PinctrlSinglePins) throws(DriverError) -> Value
  ) -> Result<Value, DriverError> {
    state.withLock { state in
      switch state.phase {
      case .running: break
      case .suspended: return .failure(.invalidRequest("controller is suspended"))
      case .leaving, .stopped, .removed: return .failure(.deviceRemoved)
      }
      do throws(DriverError) {
        return .success(try body(&state.pins))
      } catch {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
    }
  }

  public func describe(pin: Int) -> Result<PinDescription, DriverError> {
    running { pins throws(DriverError) in try pins.describe(pin: pin) }
  }
  public func describe(state: Int) -> Result<PinStateDescription, DriverError> {
    running { pins throws(DriverError) in try pins.describe(state: state) }
  }
  public func state(firmwareHandle: UInt32) -> Result<Int, DriverError> {
    running { pins throws(DriverError) in try pins.state(handle: firmwareHandle) }
  }
  public func holder(pin: Int) -> Result<Int?, DriverError> {
    running { pins throws(DriverError) in try pins.holder(pin: pin) }
  }
  public func select(state: Int, replacing: Int?) -> Result<Void, DriverError> {
    running { pins throws(DriverError) in try pins.select(state: state, replacing: replacing) }
  }
  public func select(states: [Int], replacing: [Int]) -> Result<Void, DriverError> {
    running { pins throws(DriverError) in try pins.select(states: states, replacing: replacing) }
  }
  public func release(state: Int) -> Result<Void, DriverError> {
    running { pins throws(DriverError) in try pins.release(state: state) }
  }
  public func multiplexer(pin: Int) -> Result<UInt32, DriverError> {
    running { pins throws(DriverError) in try pins.multiplexer(pin: pin) }
  }
  public func configuration(pin: Int) -> Result<PinConfiguration, DriverError> {
    running { pins throws(DriverError) in try pins.configuration(pin: pin) }
  }
  public func configure(pin: Int, _ change: PinConfiguration) -> Result<Void, DriverError> {
    running { pins throws(DriverError) in try pins.configure(pin: pin, change) }
  }

  public func requestGPIO(pin: Int) -> Result<Void, DriverError> {
    running { pins throws(DriverError) in try pins.requestGPIO(pin: pin) }
  }
  public func releaseGPIO(pin: Int) -> Result<Void, DriverError> {
    running { pins throws(DriverError) in try pins.releaseGPIO(pin: pin) }
  }

  var phase: Phase { state.withLock { $0.phase } }

  /// Moves to `phase`; with `save`, keeps the registers first.
  func move(to phase: Phase, from allowed: [Phase], save: Bool) -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase != .removed else { return .failure(.deviceRemoved) }
      guard allowed.contains(state.phase) else {
        return .failure(.invalidRequest("controller is not in a state to do that"))
      }
      if save {
        do throws(DriverError) { try state.pins.save() } catch {
          if error == .deviceRemoved { state.phase = .removed }
          return .failure(error)
        }
      }
      state.phase = phase
      return .success(())
    }
  }

  func resume() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase == .suspended else {
        return .failure(
          state.phase == .removed
            ? .deviceRemoved : .invalidRequest("controller is not suspended"))
      }
      do throws(DriverError) { try state.pins.restore() } catch {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
      state.phase = .running
      return .success(())
    }
  }

  func summary() -> String { state.withLock { "\($0.phase), " + $0.pins.summary } }
}

/// The driver of one controller's node.
public final class PinctrlSingleDriver: Driver {
  private struct Running: Sendable {
    let controller: PinctrlSingleController
    let log: any DriverLog
  }
  private let environment: any PinctrlSingleEnvironment
  private let running = Mutex<Running?>(nil)

  public init(environment: any PinctrlSingleEnvironment) {
    self.environment = environment
  }

  public static let deviceTreeCompatibles = ["pinctrl-single", "pinconf-single"]

  public static let manifestEntry = DriverManifestEntry(
    name: "PinctrlSingle", executable: "PinctrlSingle.Main",
    matchDictionaries: deviceTreeCompatibles.map {
      MatchDictionary(forms: [("dt.compatible", .scalar(.string($0)))], score: 500)!
    },
    familiesOffered: [PinControlFamily.familyName], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  static func matches(_ properties: [String: PropertyValue]) -> Bool {
    switch properties["dt.compatible"] {
    case .string(let name)?: return deviceTreeCompatibles.contains(name)
    case .array(let values)?:
      return deviceTreeCompatibles.contains { values.contains(.string($0)) }
    default: return false
    }
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.matches(node.properties) ? .accept(0) : .decline("node is not a pinctrl-single")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard Self.matches(node.properties) else {
      return .failure(.unsupported("node is not a pinctrl-single"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("controller node has no device slot"))
    }
    let backend: any MmioRegisterBackend
    switch environment.registers(slot) {
    case .failure(let error): return .failure(error)
    case .success(let mapped): backend = mapped
    }
    let description: PinctrlSingleDescription
    switch environment.description(slot) {
    case .failure(let error): return .failure(error)
    case .success(let read): description = read
    }
    // No register is touched here: the pins stay as firmware, or the
    // driver this one restarts after, left them. The manager selects
    // again what its devices need.
    let pins: PinctrlSinglePins
    do throws(DriverError) {
      pins = try PinctrlSinglePins(backend: backend, description: description)
    } catch { return .failure(error) }
    let controller = PinctrlSingleController(pins: pins)
    let log = context.log()
    for line in pins.diagnostics {
      log.write(level: .error, category: "firmware", message: line)
    }
    running.withLock { $0 = Running(controller: controller, log: log) }
    context.setProperty(key: "pinctrl.pins", value: .u64(UInt64(controller.pinCount)))
    context.setProperty(key: "pinctrl.states", value: .u64(UInt64(controller.stateCount)))
    if case .failure(let error) = context.register(
      node: own, implementation: controller, as: PinControlFamily.self)
    {
      running.withLock { $0 = nil }
      _ = controller.move(to: .stopped, from: [.running], save: false)
      return .failure(error)
    }
    log.write(
      level: .info, category: "lifecycle",
      message: "started: " + controller.summary()
        + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// Stopping leaves the pins as they are: the devices on them may still
  /// be running, and a pin that changes function under one glitches it.
  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    let all: [PinctrlSingleController.Phase] = [.running, .suspended, .leaving, .stopped]
    let result = current.controller.move(
      to: reason == .removed ? .removed : .stopped, from: all, save: false)
    if case .failure(.deviceRemoved) = result { return .success(()) }
    return result
  }

  /// A controller that keeps its context is left alone. One that is
  /// turned off has every register kept and written back on resume.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    return current.controller.move(to: .suspended, from: [.running], save: target == .off)
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.controller.resume()
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.controller.move(to: .leaving, from: [.running, .suspended], save: false)
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let current = running.withLock({ $0 }) else { return "" }
    return current.controller.summary()
  }
}
