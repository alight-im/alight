// Tarwin §29.2, "system services restart on the new snapshot": the restart
// half of a live activation over the service manager's process control.
// Services stop in the reverse of their start order and start again in that
// order; every stopped service releases the snapshot binding it ran with and
// every one that comes back binds the snapshot that is current then.
// Embedded-Swift compatible: nothing allocates, and the table is in memory
// the caller pins.

import TarwinUpdate

/// The service manager's process control as a live activation uses it. The
/// index order is the services' start order. The caller serializes these
/// operations with process launches and exits and keeps the set of services
/// unchanged for the duration of a restart.
public protocol UpdateSystemServiceControl: ~Copyable {
  var systemServiceCount: Int { get }
  /// Stop service `service` for the update and wait until it has stopped;
  /// false when it still runs. A service that stops releases no resources
  /// the restart needs except through its snapshot binding.
  mutating func stopForUpdate(_ service: Int) -> Bool
  /// Start service `service`, which `stopForUpdate` stopped, from the
  /// system snapshot new processes receive; false when it did not come back.
  mutating func startFromSystemSnapshot(_ service: Int) -> Bool
}

/// How a service is known to a restart.
public enum UpdateServiceState: UInt8, Equatable, Sendable {
  /// No running service occupies this entry.
  case absent = 0
  case running = 1
  /// Stopped for the update under way and not started again yet.
  case stopped = 2
}

/// The fixed table of one restart's services, carved from caller memory.
public struct SystemServiceRestartStorage {
  /// The most services the table holds.
  public let capacity: Int
  let bindings: UnsafeMutableBufferPointer<SnapshotBinding>
  let states: UnsafeMutableBufferPointer<UInt8>

  private static func bytes(for services: Int) -> Int? {
    guard services >= 0 else { return nil }
    let (bindings, overflow) = services.multipliedReportingOverflow(
      by: MemoryLayout<SnapshotBinding>.stride)
    guard !overflow, bindings <= Int.max - services else { return nil }
    return bindings + services
  }

  /// Bytes of memory a table of `services` services needs; nil when the
  /// count is not representable.
  public static func bytes(services: Int) -> Int? { bytes(for: services) }

  /// Nil when `memory` is too small or not aligned for a 64-bit word.
  public init?(services: Int, memory: UnsafeMutableRawBufferPointer) {
    guard let needed = Self.bytes(for: services), memory.count >= needed,
      let base = memory.baseAddress, UInt(bitPattern: base) & 7 == 0
    else { return nil }
    capacity = services
    let typed = base.bindMemory(to: SnapshotBinding.self, capacity: services)
    typed.initialize(repeating: .unbound, count: services)
    bindings = UnsafeMutableBufferPointer(start: typed, count: services)
    let stateBase = base + services * MemoryLayout<SnapshotBinding>.stride
    let stateBytes = stateBase.bindMemory(to: UInt8.self, capacity: services)
    stateBytes.initialize(repeating: UpdateServiceState.absent.rawValue, count: services)
    states = UnsafeMutableBufferPointer(start: stateBytes, count: services)
  }
}

/// A system service manager's restart operation. It owns only the snapshot
/// bindings and their ordering; how a service is stopped or started belongs
/// to the service manager that conforms to `UpdateSystemServiceControl`.
///
/// A restart does not stop at the first refusal: every service is asked to
/// stop, and every service that stopped is asked to start. This keeps as
/// much of the system running as can run; the activation reports reboot
/// required when anything did not stop or come back. A service that would
/// not stop keeps its old binding and process. One that stopped but does not
/// come back is left stopped: it cannot be put back on the old snapshot,
/// because that binding was released when it stopped.
@available(macOS 26, *)
public struct SystemServiceRestart<Control: UpdateSystemServiceControl & ~Copyable>:
  ~Copyable, SystemServiceManager
{
  public var control: Control
  public let storage: SystemServiceRestartStorage

  public init(control: consuming Control, storage: SystemServiceRestartStorage) {
    self.control = control
    self.storage = storage
  }

  private func state(of service: Int) -> UpdateServiceState? {
    guard service >= 0, service < storage.capacity,
      let state = UpdateServiceState(rawValue: storage.states[service])
    else { return nil }
    return state
  }

  /// Adopt a service that is already running, with the binding its process
  /// was given when it launched. False for a service outside the control's
  /// count or table, or an entry that is already occupied.
  public mutating func adoptRunningService(_ service: Int, binding: SnapshotBinding) -> Bool {
    guard service >= 0, service < control.systemServiceCount, service < storage.capacity,
      state(of: service) == .absent
    else { return false }
    storage.bindings[service] = binding
    storage.states[service] = UpdateServiceState.running.rawValue
    return true
  }

  /// The binding of a running service, for process exit or inspection.
  public func binding(of service: Int) -> SnapshotBinding? {
    guard state(of: service) == .running else { return nil }
    return storage.bindings[service]
  }

  /// Whether the service is running, stopped for the update under way, or
  /// absent from the restart table.
  public func serviceState(of service: Int) -> UpdateServiceState? { state(of: service) }

  /// Restart every running service on the snapshot that is current when it
  /// starts. Services stop in reverse start order and start in start order.
  /// False when one would not stop, its binding accounting was not live, or
  /// one did not come back; the services that could restart did.
  public mutating func restartServices(
    _ snapshots: inout LiveSnapshots, retired: inout RetiredSnapshots
  ) -> Bool {
    let count = control.systemServiceCount
    guard count >= 0, count <= storage.capacity else { return false }
    var complete = true

    var service = count
    while service > 0 {
      service -= 1
      guard state(of: service) == .running else { continue }
      guard control.stopForUpdate(service) else {
        complete = false
        continue
      }
      storage.states[service] = UpdateServiceState.stopped.rawValue
      let release = snapshots.releaseProcess(storage.bindings[service])
      retired.note(release)
      storage.bindings[service] = .unbound
      if release == .invalid { complete = false }
    }

    for service in 0..<count {
      guard state(of: service) == .stopped else { continue }
      guard control.startFromSystemSnapshot(service) else {
        complete = false
        continue
      }
      storage.bindings[service] = snapshots.bindNewProcess()
      storage.states[service] = UpdateServiceState.running.rawValue
    }
    return complete
  }
}
