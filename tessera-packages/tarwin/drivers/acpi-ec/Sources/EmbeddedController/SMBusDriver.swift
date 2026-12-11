// The EC-based SMBus host controller as DeviceKit runs it: the driver of a
// firmware node named `ACPI0001` or `ACPI0005`, connected to the
// `EmbeddedController` family of its provider. The host is not a separately
// enumerable bus master: firmware's `_EC` value says where its register
// block lives in the provider controller's address space.

import Synchronization
import TarwinDeviceKit

/// What the SMBus host driver needs from its process. The runtime answers
/// `attributes` from the node's `_EC` object (through firmware, where the
/// namespace lives) and supplies monotonic time and waiting for bounded
/// transaction completion.
public protocol ECSMBusDriverEnvironment: Sendable {
  func attributes(_ slot: DeviceSlotHandle) -> Result<ECSMBusAttributes, DriverError>
  func clock() -> any ECSMBusClock
}

/// The optional firmware-region attachment of the host driver's runtime.
/// ACPI composition implements this beside `ECSMBusDriverEnvironment`; a
/// runtime with no AML operation regions to serve need not. Attachment is
/// part of the driver's lifecycle because the region host must never keep
/// using an endpoint whose driver has been stopped or removed.
public protocol ECSMBusRegionAttachment: Sendable {
  func attachSMBus(
    _ slot: DeviceSlotHandle, endpoint: any EmbeddedControllerSMBusEndpoint
  ) -> Result<Void, DriverError>
  func detachSMBus(_ slot: DeviceSlotHandle)
}

/// The registered family endpoint with the driver's lifecycle around the
/// otherwise stateless host register protocol.
final class ECSMBusCore: EmbeddedControllerSMBusEndpoint {
  enum Phase: Sendable { case running, suspended, leaving, stopped, removed }

  struct State: Sendable {
    let host: EmbeddedControllerSMBus
    var phase = Phase.running
  }

  private let state: Mutex<State>
  let slot: DeviceSlotHandle

  init(host: EmbeddedControllerSMBus, slot: DeviceSlotHandle) {
    state = Mutex(State(host: host))
    self.slot = slot
  }

  var query: UInt8 { state.withLock { $0.host.query } }

  private func refusal(_ phase: Phase) -> DriverError? {
    switch phase {
    case .running: nil
    case .suspended: .invalidRequest("SMBus host is suspended")
    case .leaving, .stopped, .removed: .deviceRemoved
    }
  }

  func execute(
    protocol protocolValue: UInt8, address: UInt8, command: UInt8, data: [UInt8]
  ) -> Result<ECSMBusReply, DriverError> {
    state.withLock { state in
      if let error = refusal(state.phase) { return .failure(error) }
      return state.host.execute(protocol: protocolValue, address: address, command: command, data: data)
    }
  }

  func takeAlarm() -> Result<(address: UInt8, data: ECSMBusAlarmData)?, DriverError> {
    state.withLock { state in
      if let error = refusal(state.phase) { return .failure(error) }
      return state.host.takeAlarm()
    }
  }

  func suspend() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase == .running else {
        return .failure(.invalidRequest("SMBus host is not running"))
      }
      state.phase = .suspended
      return .success(())
    }
  }

  func resume() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase == .suspended else {
        return .failure(.invalidRequest("SMBus host is not suspended"))
      }
      state.phase = .running
      return .success(())
    }
  }

  func close(to phase: Phase) {
    state.withLock { $0.phase = phase }
  }

  func summary() -> String {
    state.withLock {
      "phase \($0.phase) offset \($0.host.offset) query \($0.host.query)"
    }
  }
}

/// The driver of the host-controller node. There is no interrupt of its
/// own: completion and alarm events are query events of the embedded
/// controller provider, and the firmware-serving process that takes them
/// also uses this node's endpoint. The driver owns only the host register
/// block's serialized transactions and lifecycle.
public final class EmbeddedControllerSMBusDriver: Driver {
  private let environment: any ECSMBusDriverEnvironment
  private let running = Mutex<ECSMBusCore?>(nil)

  public static let hardwareIDs: [String] = ["ACPI0001", "ACPI0005"]

  public init(environment: any ECSMBusDriverEnvironment) { self.environment = environment }

  /// The driver's entry for its package manifest (DeviceKit.md A.1).
  public static let manifestEntry = DriverManifestEntry(
    name: "EmbeddedControllerSMBus", executable: "EmbeddedControllerSMBus.Main",
    matchDictionaries: hardwareIDs.flatMap { hid in
      [
        MatchDictionary(forms: [("acpi.hid", .scalar(.string(hid)))], score: 500)!,
        MatchDictionary(forms: [("acpi.cid", .scalar(.string(hid)))], score: 400)!,
      ]
    },
    familiesOffered: [EmbeddedControllerSMBusFamily.familyName],
    familiesUsed: [EmbeddedControllerFamily.familyName],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 0, wakeEvents: ["platform"]))

  private static func names(_ properties: [String: PropertyValue]) -> Bool {
    for key in ["acpi.hid", "acpi.cid"] {
      switch properties[key] {
      case .string(let name)? where hardwareIDs.contains(name): return true
      case .array(let values)?:
        for case .string(let name) in values where hardwareIDs.contains(name) { return true }
      default: break
      }
    }
    return false
  }

  public func probe(node: NodeInfo) async -> ProbeResult {
    Self.names(node.properties) ? .accept(0) : .decline("node is not an EC SMBus host controller")
  }

  public func start(
    context: DriverContext, restart: RestartInfo?
  ) async -> Result<Void, DriverError> {
    guard running.withLock({ $0 == nil }) else {
      return .failure(.invalidRequest("driver is already started"))
    }
    let node = context.node()
    guard Self.names(node.properties) else {
      return .failure(.unsupported("node is not an EC SMBus host controller"))
    }
    guard let slot = context.slot(), let own = NodeHandle(rawValue: node.id),
      let provider = NodeHandle(rawValue: node.provider)
    else { return .failure(.invalidRequest("SMBus node has no slot or no embedded controller")) }
    let attributes: ECSMBusAttributes
    switch environment.attributes(slot) {
    case .failure(let error): return .failure(error)
    case .success(let value): attributes = value
    }
    let controller: any EmbeddedControllerEndpoint
    switch await context.connect(node: provider, as: EmbeddedControllerFamily.self) {
    case .failure(let error): return .failure(error)
    case .success(let endpoint): controller = endpoint
    }
    let host = EmbeddedControllerSMBus(
      endpoint: controller, clock: environment.clock(), offset: attributes.offset,
      query: attributes.query)
    let core = ECSMBusCore(host: host, slot: slot)
    let attachment = environment as? any ECSMBusRegionAttachment
    if let attachment, case .failure(let error) = attachment.attachSMBus(slot, endpoint: core) {
      return .failure(error)
    }
    if case .failure(let error) = context.register(
      node: own, implementation: core, as: EmbeddedControllerSMBusFamily.self)
    {
      attachment?.detachSMBus(slot)
      return .failure(error)
    }
    running.withLock { $0 = core }
    context.log().write(
      level: .info, category: "lifecycle",
      message: "started: " + core.summary() + (restart.map { ", restart \($0.count)" } ?? ""))
    return .success(())
  }

  /// The family endpoint registered on the host controller's node.
  public var endpoint: (any EmbeddedControllerSMBusEndpoint)? { running.withLock { $0 } }

  public func stop(reason: StopReason) async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else { return .success(()) }
    running.withLock { $0 = nil }
    core.close(to: reason == .removed ? .removed : .stopped)
    (environment as? any ECSMBusRegionAttachment)?.detachSMBus(core.slot)
    return .success(())
  }

  /// The host has no power state of its own. Transactions are refused
  /// while the machine is suspended so a firmware method cannot use a bus
  /// segment whose power the platform may have taken away.
  public func suspend(target: NodePowerState) async -> Result<Void, DriverError> {
    guard target != .on else { return .failure(.invalidRequest("on is not a suspended state")) }
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return core.suspend()
  }

  public func resume() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    return core.resume()
  }

  public func prepareForRemoval() async -> Result<Void, DriverError> {
    guard let core = running.withLock({ $0 }) else {
      return .failure(.invalidRequest("driver is not started"))
    }
    core.close(to: .leaving)
    (environment as? any ECSMBusRegionAttachment)?.detachSMBus(core.slot)
    return .success(())
  }

  public func diagnostics(topic: String) -> String {
    guard topic == "state", let core = running.withLock({ $0 }) else { return "" }
    return core.summary()
  }
}
