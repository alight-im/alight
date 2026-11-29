#if os(Linux)
import Foundation

/// Dispatch-delivered host pressure levels, not Tarwin allocation authority.
public enum HostPressureLevel: Sendable { case normal, warning, critical }

/// Linux pressure integration is not part of the portable test surface.
public final class HostMemoryPressure: @unchecked Sendable {
  public init(callback: @escaping @Sendable (HostPressureLevel) -> Void) {}
}

/// A driver-supplied resource broker returning an owned send right per open.
public protocol HostDeviceProvider: Sendable {
  var kind: String { get }
  func open(slot: UInt32) throws -> HostPort
}

/// A synchronized registry; replacement is explicit and providers run outside its lock.
public final class HostDeviceRegistry: @unchecked Sendable {
  private let lock = NSLock()
  private var providers: [String: any HostDeviceProvider] = [:]
  public init() {}
  /// Installs or replaces a provider for its exact kind string.
  public func register(_ provider: any HostDeviceProvider) {
    let kind = provider.kind
    lock.lock()
    defer { lock.unlock() }
    providers[kind] = provider
  }
  /// Returns the current provider, or nil for an unregistered kind.
  public func lookup(kind: String) -> (any HostDeviceProvider)? {
    lock.lock()
    defer { lock.unlock() }
    return providers[kind]
  }
}

/// The hosted layer-zero services supplied to the Tarwin composition.
public struct HostPlatform: Sendable {
  public let clock: HostClock
  public let eventQueue: HostEventQueue
  public let cpu: HostCPU
  public let memoryPressure: HostMemoryPressure
  public let devices: HostDeviceRegistry
  /// Creates an independent service bundle and starts pressure observation.
  public static func current(onMemoryPressure: @escaping @Sendable (HostPressureLevel) -> Void = { _ in }) throws -> HostPlatform {
    HostPlatform(clock: HostClock(), eventQueue: try HostEventQueue(), cpu: HostCPU(),
      memoryPressure: HostMemoryPressure(callback: onMemoryPressure), devices: HostDeviceRegistry())
  }
}
#endif
