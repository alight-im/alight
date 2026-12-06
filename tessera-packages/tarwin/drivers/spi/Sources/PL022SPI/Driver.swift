// The PL022 as a DeviceKit driver: the controller node is matched from
// firmware evidence, its register range and input clock come from the
// driver runtime, and the `SPI` family is registered on that same node.

import SPIBus
import Synchronization
import TarwinDeviceKit

/// What the driver process supplies. The input clock is board/platform
/// evidence, not guessed from the peripheral: the PL022 has no register
/// that says what feeds it.
public protocol PL022Environment: Sendable {
  /// The slot's first register range, mapped as device memory.
  func registers(_ slot: DeviceSlotHandle) -> Result<any MmioRegisterBackend, DriverError>
  /// The controller's input clock in hertz.
  func inputClockHertz(_ slot: DeviceSlotHandle) -> Result<UInt32, DriverError>
}

/// The driver of one PL022 controller node. Transactions are synchronous
/// and interrupt-free, so the driver has no completion-port loop of its own.
public final class PL022Driver: Driver {
  private struct Running: Sendable {
    let bus: PL022Bus
    let endpoint: FamilyEndpoint
    let log: any DriverLog
  }

  private let environment: any PL022Environment
  private let running = Mutex<Running?>(nil)

  public init(environment: any PL022Environment) {
    self.environment = environment
  }

  public static let deviceTreeCompatible = "arm,pl022"
  public static let acpiIdentity = "ARMH0220"

  /// The driver's entry for its package manifest (DeviceKit.md A.1).
  public static let manifestEntry = DriverManifestEntry(
    name: "PL022SPI", executable: "PL022SPI.Main",
    matchDictionaries: [
      MatchDictionary(
        forms: [("dt.compatible", .scalar(.string(deviceTreeCompatible)))], score: 500)!,
      MatchDictionary(forms: [("acpi.hid", .scalar(.string(acpiIdentity)))], score: 500)!,
      MatchDictionary(forms: [("acpi.cid", .scalar(.string(acpiIdentity)))], score: 400)!,
    ],
    familiesOffered: [SPIFamily.familyName], familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: []))

  public static func matches(_ properties: [String: PropertyValue]) -> Bool {
    func holds(_ key: String, _ wanted: String) -> Bool {
      switch properties[key] {
      case .string(let name)?: return name == wanted
      case .array(let values)?: return values.contains(.string(wanted))
      default: return false
      }
    }
    return holds("dt.compatible", deviceTreeCompatible) || holds("acpi.hid", acpiIdentity)
      || holds("acpi.cid", acpiIdentity)
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.matches(node.properties) ? .accept(0) : .decline("node is not a PL022")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard Self.matches(node.properties) else {
      return .failure(.unsupported("node is not a PL022"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id) else {
      return .failure(.invalidRequest("controller node has no device slot"))
    }
    let backend: any MmioRegisterBackend
    switch environment.registers(slot) {
    case .failure(let error): return .failure(error)
    case .success(let mapped): backend = mapped
    }
    let hertz: UInt32
    switch environment.inputClockHertz(slot) {
    case .failure(let error): return .failure(error)
    case .success(let clock): hertz = clock
    }
    guard let bus = PL022Bus(registers: backend, inputHertz: hertz) else {
      return .failure(.invalidRequest("PL022 register range or input clock is unusable"))
    }
    switch context.register(node: own, implementation: bus, as: SPIFamily.self) {
    case .failure(let error): return .failure(error)
    case .success(let endpoint):
      let log = context.log()
      running.withLock { $0 = Running(bus: bus, endpoint: endpoint, log: log) }
      log.write(
        level: .info, category: "lifecycle",
        message: "started: " + bus.summary()
          + (restart.map { ", restart \($0.count)" } ?? ""))
      return .success(())
    }
  }

  private func close(to phase: PL022Bus.Phase, reason: StopReason) -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    if reason == .removed {
      return current.bus.move(to: .removed, from: [.running, .suspended], quiesce: false)
    }
    return current.bus.move(to: phase, from: [.running, .suspended], quiesce: true)
  }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    close(to: reason == .removed ? .removed : .stopped, reason: reason)
  }

  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.bus.move(to: .suspended, from: [.running], quiesce: true)
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return current.bus.resume()
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let current = running.withLock({ $0 }) else { return .success(()) }
    return current.bus.move(to: .leaving, from: [.running, .suspended], quiesce: true)
  }

  public func diagnostics(topic: String) -> String {
    guard let current = running.withLock({ $0 }) else { return "PL022 not started" }
    return topic.isEmpty || topic == "state" ? current.bus.summary() : "unknown topic \(topic)"
  }
}
