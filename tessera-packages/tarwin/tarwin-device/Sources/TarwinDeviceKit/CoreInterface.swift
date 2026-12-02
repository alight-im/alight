// The core driver interface of DeviceKit.md sections 8.2, 9.1 and 9.4.
// This file is the typed boundary a driver links against. The manager proxy
// supplies the backend; capability transport, RIDL encoding and process launch
// remain outside this portable value layer.

/// The errors every driver operation may report (section 9.4). Swift cannot
/// express the specification's open `@Open` enum directly; new Driver API
/// versions extend the manager's wire representation, while these are the cases of the current
/// version. Drivers must therefore match unknown-wire-error compatibility
/// through the manager, never by inventing local cases.
public enum DriverError: Error, Equatable, Sendable {
  case deviceNotResponding
  case deviceRemoved
  case firmwareMissing(String)
  case firmwareRejected(String)
  case unsupported(String)
  case invalidRequest(String)
  case outOfMemory
  case hardware(UInt32, String)
}

/// Probe result of the Driver protocol (section 8.2). The score is the
/// driver's probe refinement within the candidate ranking already performed
/// by the manager; it is not a second copy of the manifest score.
public enum ProbeResult: Equatable, Sendable {
  case accept(UInt32)
  case decline(String)
}

/// A kernel object handle as the driver receives it. Handles are opaque and
/// nonzero; equality is exact identity, never a path or index interpretation.
public struct DeviceSlotHandle: Equatable, Hashable, Sendable {
  public let rawValue: UInt64
  public init?(rawValue: UInt64) {
    guard rawValue != 0 else { return nil }
    self.rawValue = rawValue
  }
}

public struct MemoryObjectHandle: Equatable, Hashable, Sendable {
  public let rawValue: UInt64
  public init?(rawValue: UInt64) {
    guard rawValue != 0 else { return nil }
    self.rawValue = rawValue
  }
}

public struct NodeHandle: Equatable, Hashable, Sendable {
  public let rawValue: UInt64
  public init?(rawValue: UInt64) {
    guard rawValue != 0 else { return nil }
    self.rawValue = rawValue
  }
}

public struct FamilyEndpoint: Equatable, Hashable, Sendable {
  public let rawValue: UInt64
  public init?(rawValue: UInt64) {
    guard rawValue != 0 else { return nil }
    self.rawValue = rawValue
  }
}

/// Restart information passed to the replacement instance (section 8.2).
/// `state` is the same restart-state Memory object the manager preserves
/// across instances; it is absent when no prior state survived. The manager
/// zeroes that region when the driver version changes (section 8.5.2).
public struct RestartInfo: Equatable, Sendable {
  public let count: UInt32
  public let lastFailure: String
  public let state: MemoryObjectHandle?

  public init(count: UInt32, lastFailure: String, state: MemoryObjectHandle?) {
    self.count = count
    self.lastFailure = lastFailure
    self.state = state
  }
}

/// A compile-time family descriptor. `Implementation` is the driver-side
/// protocol type registered with the manager; `Client` is the typed client
/// endpoint returned by `connect`. Family protocols themselves are versioned
/// RIDL interfaces; this descriptor is only their Swift type identity.
public protocol DeviceKitFamilyType {
  static var familyName: String { get }
  associatedtype Implementation: Sendable
  associatedtype Client: Sendable
}

/// Device power control exposed through DriverContext (section 9.2). Resource
/// names are the exact clock, regulator and reset names firmware/publishing
/// drivers put in the power plane; no driver ever reaches these resources by
/// register access. Implementations are supplied by the manager's platform
/// services boundary.
public protocol PowerControl: Sendable {
  func setPowerState(_ state: NodePowerState) -> Result<Void, DriverError>
  func setClockEnabled(_ clock: String, _ enabled: Bool) -> Result<Void, DriverError>
  func setClockRate(_ clock: String, hertz: UInt64) -> Result<Void, DriverError>
  func setRegulatorEnabled(_ regulator: String, _ enabled: Bool) -> Result<Void, DriverError>
  func setRegulatorVoltage(_ regulator: String, microvolts: UInt64) -> Result<Void, DriverError>
  func setResetAsserted(_ reset: String, _ asserted: Bool) -> Result<Void, DriverError>
}

/// The driver-private logging handle (DeviceKit.md section 21.1). The driver
/// defines its categories; the transport attributes them to subsystem
/// `tessera.driver.<package>` and applies the system's log lists.
public protocol DriverLog: Sendable {
  func write(level: DeviceKitLogLevel, category: String, message: String)
}

/// Effects of DriverContext are performed by the manager proxy that owns the
/// bootstrap channel. Keeping this boundary explicit makes the portable core
/// testable without giving a driver ambient authority: the only operations it
/// can reach are the ones the manager granted to its process.
public protocol DriverContextBackend: Sendable {
  func node() -> NodeInfo
  func slot() -> DeviceSlotHandle?
  func restartState() -> MemoryObjectHandle
  func firmware(name: String) -> Result<MemoryObjectHandle, DriverError>
  func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError>
  func unpublish(child: NodeHandle)
  func setProperty(key: String, value: PropertyValue)
  func register(
    family: String, node: NodeHandle, implementation: any Sendable
  ) -> Result<FamilyEndpoint, DriverError>
  func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError>
  func declareDependency(on: NodeHandle, kind: DependencyKind)
  func power() -> any PowerControl
  func log() -> any DriverLog
}

/// The context passed to `Driver.start` (section 9.1). It is a value handle
/// to the driver's bootstrap channel, not a capability factory: copying it
/// does not widen authority, and every operation is checked by the manager.
public struct DriverContext: Sendable {
  private let backend: any DriverContextBackend

  public init(backend: any DriverContextBackend) {
    self.backend = backend
  }

  public func node() -> NodeInfo { backend.node() }
  public func slot() -> DeviceSlotHandle? { backend.slot() }
  public func restartState() -> MemoryObjectHandle { backend.restartState() }

  public func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
    guard !name.isEmpty else {
      return .failure(.firmwareMissing("firmware resource name is empty"))
    }
    return backend.firmware(name: name)
  }

  public func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
    backend.publish(child: child)
  }

  public func unpublish(child: NodeHandle) {
    backend.unpublish(child: child)
  }

  public func setProperty(key: String, value: PropertyValue) {
    backend.setProperty(key: key, value: value)
  }

  /// Register a typed family implementation. The generic parameter carries
  /// the family protocol's Swift identity; the manager still performs the
  /// authoritative manifest, node ownership, duplicate and version checks.
  public func register<F: DeviceKitFamilyType>(
    node: NodeHandle, implementation: F.Implementation, as familyType: F.Type = F.self
  ) -> Result<FamilyEndpoint, DriverError> {
    guard !F.familyName.isEmpty else {
      return .failure(.invalidRequest("family name is empty"))
    }
    return backend.register(family: F.familyName, node: node, implementation: implementation)
  }

  /// Connect to a family and require the returned endpoint object to be of
  /// the family protocol's client type. A type mismatch is a manager/protocol
  /// violation and is surfaced as an invalid request rather than being used.
  public func connect<F: DeviceKitFamilyType>(
    node: NodeHandle, as familyType: F.Type = F.self
  ) async -> Result<F.Client, DriverError> {
    guard !F.familyName.isEmpty else {
      return .failure(.invalidRequest("family name is empty"))
    }
    switch await backend.connect(family: F.familyName, node: node) {
    case .failure(let error):
      return .failure(error)
    case .success(let endpoint):
      guard let client = endpoint as? F.Client else {
        return .failure(.invalidRequest("manager returned the wrong family client type"))
      }
      return .success(client)
    }
  }

  public func declareDependency(on: NodeHandle, kind: DependencyKind) {
    backend.declareDependency(on: on, kind: kind)
  }

  public func power() -> any PowerControl { backend.power() }
  public func log() -> any DriverLog { backend.log() }
}

/// The Driver protocol every driver implements (section 8.2). Result values
/// are explicit rather than thrown so a driver implementation cannot confuse
/// a protocol failure with a Swift runtime failure.
public protocol Driver: Sendable {
  func probe(node: NodeInfo) async -> ProbeResult
  func start(context: DriverContext, restart: RestartInfo?) async -> Result<Void, DriverError>
  func stop(reason: StopReason) async -> Result<Void, DriverError>
  func suspend(target: NodePowerState) async -> Result<Void, DriverError>
  func resume() async -> Result<Void, DriverError>
  func prepareForRemoval() async -> Result<Void, DriverError>
  func diagnostics(topic: String) -> String
}
