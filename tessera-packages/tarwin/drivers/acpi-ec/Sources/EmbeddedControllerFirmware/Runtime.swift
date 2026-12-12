// Process composition for EC-based SMBus host controllers: the binding of
// DeviceKit slots to the firmware nodes they were published from, `_EC`
// evaluation for the child driver, lifecycle-exact attachment of the
// child's endpoint to the operation-region host, and delivery of alarms
// taken while embedded-controller events are served.

import EmbeddedController
import PlatformDevices
import Synchronization
import TarwinDeviceKit

/// One exact lifecycle change of an EC SMBus host endpoint. Attachment
/// carries the endpoint itself because the observation is made only after
/// the runtime has accepted it for its firmware node; detachment carries
/// the path alone because the endpoint is already leaving composition use.
public enum ECSMBusAttachmentEvent: Sendable {
  case attached(path: String, endpoint: any EmbeddedControllerSMBusEndpoint)
  case detached(path: String)
}

/// The ACPI runtime half of an EC-based SMBus host driver. The platform
/// process knows both halves of the identity the driver itself cannot
/// recover: which device slot belongs to which namespace node. It binds
/// that pair once when the node is published; afterwards the driver reads
/// the node's `_EC` through this environment, and the endpoint it registers
/// is attached to the region host for exactly the driver's lifetime.
///
/// `platform` and `regionHost` remain owned by the platform process. As
/// with every other namespace use, calls made here must be serialized with
/// the process's other AML evaluation; the class is unchecked-sendable
/// because Swift cannot express that process ownership in the type system.
public final class EmbeddedControllerACPIRuntime: ECSMBusDriverEnvironment,
  ECSMBusRegionAttachment, @unchecked Sendable
{
  public typealias SMBusAlarmHandler = @Sendable (ECSMBusAlarm) -> Void
  public typealias SMBusAttachmentObserver = @Sendable (ECSMBusAttachmentEvent) -> Void

  private struct State: Sendable {
    var smbusPaths: [DeviceSlotHandle: String] = [:]
    var attachedSMBuses: [DeviceSlotHandle: String] = [:]
    var attachedEndpoints: [DeviceSlotHandle: any EmbeddedControllerSMBusEndpoint] = [:]
    var alarmHandlers: [String: [UInt8: SMBusAlarmHandler]] = [:]
    var attachmentObservers: [UInt64: SMBusAttachmentObserver] = [:]
    var nextAttachmentObserver: UInt64 = 1
  }

  public let platform: ACPIPlatform
  public let regionHost: ECRegionHost
  private let smbusClock: any ECSMBusClock
  private let state = Mutex(State())

  public init(platform: ACPIPlatform, regionHost: ECRegionHost, clock: any ECSMBusClock) {
    self.platform = platform
    self.regionHost = regionHost
    smbusClock = clock
  }

  /// Observes endpoint attachment and detachment of every SMBus host this
  /// runtime owns. Registration first replays the endpoints already attached,
  /// in namespace-path order, so composition that starts after a host driver
  /// sees the same lifecycle as composition present from the beginning.
  /// Later events are made in registration order. As with the rest of this
  /// runtime, registration and lifecycle calls are serialized by the platform
  /// process; the replay and later events run synchronously in that domain.
  ///
  /// The returned token removes exactly this registration. Each lifecycle
  /// event is delivered from a snapshot in registration order, so removal
  /// during a callback takes effect with the next event.
  @discardableResult
  public func observeSMBusAttachments(_ observer: @escaping SMBusAttachmentObserver) -> UInt64 {
    let registration = state.withLock { state -> (
      token: UInt64, attached: [(path: String, endpoint: any EmbeddedControllerSMBusEndpoint)]
    ) in
      var token = state.nextAttachmentObserver
      while token == 0 || state.attachmentObservers[token] != nil { token &+= 1 }
      state.attachmentObservers[token] = observer
      state.nextAttachmentObserver = token &+ 1
      var attached: [(path: String, endpoint: any EmbeddedControllerSMBusEndpoint)] = []
      attached.reserveCapacity(state.attachedSMBuses.count)
      for (slot, path) in state.attachedSMBuses {
        guard let endpoint = state.attachedEndpoints[slot] else { continue }
        attached.append((path: path, endpoint: endpoint))
      }
      attached.sort { $0.path < $1.path }
      return (token, attached)
    }
    for attachment in registration.attached {
      let stillRegistered = state.withLock { $0.attachmentObservers[registration.token] != nil }
      guard stillRegistered else { break }
      observer(.attached(path: attachment.path, endpoint: attachment.endpoint))
    }
    return registration.token
  }

  /// Removes one attachment observation. Removing a token twice is a no-op.
  /// Tokens are runtime-local and must be presented only to the runtime that
  /// issued them.
  public func removeSMBusAttachmentObserver(_ token: UInt64) {
    state.withLock { $0.attachmentObservers[token] = nil }
  }

  private func emitSMBusAttachment(_ event: ECSMBusAttachmentEvent) {
    let observers = state.withLock {
      $0.attachmentObservers.sorted { $0.key < $1.key }.map(\.value)
    }
    for observer in observers { observer(event) }
  }

  /// Binds the slot a host-controller node was published with to its
  /// namespace path. Binding validates that the path is one of the
  /// host-controller devices firmware describes and that its `_EC` is
  /// well-formed; a slot can be rebound, but one firmware node can never
  /// have two live slots because its serialized register block would then
  /// have two owners.
  public func bindSMBus(_ path: String, slot: DeviceSlotHandle) -> Result<Void, DriverError> {
    guard let node = platform.inventory.node(at: path),
      node.identities.contains(where: { EmbeddedControllerSMBusDriver.hardwareIDs.contains($0) })
    else {
      return .failure(.invalidRequest("\(path) is not an EC SMBus host-controller node"))
    }
    guard platform.smbusAttributes(of: path) != nil else {
      return .failure(.firmwareRejected("\(path) has no well-formed _EC"))
    }
    let outcome: Result<
      (bound: String?, attached: String?)?, DriverError
    > = state.withLock { state in
      if state.smbusPaths.contains(where: { $0.key != slot && $0.value == path }) {
        return .failure(.invalidRequest("\(path) is already bound to a device slot"))
      }
      let old = state.smbusPaths[slot]
      state.smbusPaths[slot] = path
      guard old != path else { return .success(nil) }
      state.attachedEndpoints.removeValue(forKey: slot)
      return .success((bound: old, attached: state.attachedSMBuses.removeValue(forKey: slot)))
    }
    switch outcome {
    case .failure(let error): return .failure(error)
    case .success(let paths):
      guard let paths else { return .success(()) }
      if let regionPath = paths.attached ?? paths.bound { regionHost.detachSMBus(regionPath) }
      if let attached = paths.attached { emitSMBusAttachment(.detached(path: attached)) }
      return .success(())
    }
  }

  /// Removes a binding, detaching its endpoint if the driver is still
  /// attached. Removal of the firmware node or loss of its slot must never
  /// leave the region host transacting through a stale endpoint.
  @discardableResult
  public func unbindSMBus(_ slot: DeviceSlotHandle) -> String? {
    let paths = state.withLock { state -> (bound: String?, attached: String?) in
      state.attachedEndpoints.removeValue(forKey: slot)
      return (
        state.smbusPaths.removeValue(forKey: slot),
        state.attachedSMBuses.removeValue(forKey: slot))
    }
    let path = paths.attached ?? paths.bound
    if let path { regionHost.detachSMBus(path) }
    if let attached = paths.attached { emitSMBusAttachment(.detached(path: attached)) }
    return path
  }

  /// The node's `_EC`, evaluated through the platform namespace each time
  /// the driver starts. The value is not cached in the binding: removal or
  /// corruption of the firmware object fails closed rather than continuing
  /// with stale register-block evidence.
  public func attributes(_ slot: DeviceSlotHandle) -> Result<ECSMBusAttributes, DriverError> {
    guard let path = state.withLock({ $0.smbusPaths[slot] }) else {
      return .failure(.invalidRequest("SMBus slot is not bound to a firmware node"))
    }
    guard let attributes = platform.smbusAttributes(of: path) else {
      return .failure(.firmwareRejected("\(path) has no well-formed _EC"))
    }
    return .success(attributes)
  }

  public func clock() -> any ECSMBusClock { smbusClock }

  /// Attaches the driver's endpoint for the operation regions below its
  /// firmware node. The endpoint's query value must still match `_EC`;
  /// otherwise firmware and the driver disagree about which events belong
  /// to the host and attachment is refused before any transaction can use
  /// the wrong evidence.
  public func attachSMBus(
    _ slot: DeviceSlotHandle, endpoint: any EmbeddedControllerSMBusEndpoint
  ) -> Result<Void, DriverError> {
    guard let path = state.withLock({ $0.smbusPaths[slot] }) else {
      return .failure(.invalidRequest("SMBus slot is not bound to a firmware node"))
    }
    guard let attributes = platform.smbusAttributes(of: path) else {
      return .failure(.firmwareRejected("\(path) has no well-formed _EC"))
    }
    guard endpoint.query == attributes.query else {
      return .failure(.invalidRequest("SMBus endpoint query does not match _EC"))
    }
    regionHost.attachSMBus(path, endpoint)
    let replaced = state.withLock { state -> String? in
      let replaced = state.attachedSMBuses[slot]
      state.attachedSMBuses[slot] = path
      state.attachedEndpoints[slot] = endpoint
      return replaced
    }
    if let replaced { emitSMBusAttachment(.detached(path: replaced)) }
    emitSMBusAttachment(.attached(path: path, endpoint: endpoint))
    return .success(())
  }

  public func detachSMBus(_ slot: DeviceSlotHandle) {
    guard let path = state.withLock({ state -> String? in
      state.attachedEndpoints.removeValue(forKey: slot)
      return state.attachedSMBuses.removeValue(forKey: slot)
    }) else { return }
    regionHost.detachSMBus(path)
    emitSMBusAttachment(.detached(path: path))
  }

  /// The endpoint currently attached for the host-controller firmware node
  /// at `path`, nil before its driver attaches or after detachment begins.
  /// The endpoint itself remains the serialized owner of its register block;
  /// this lookup is composition evidence, not a second copy of the block.
  /// Machine compositions use it to inventory devices behind the same host
  /// firmware operation regions already use, rather than opening a parallel
  /// host interface.
  public func smbusEndpoint(hostPath path: String) -> (any EmbeddedControllerSMBusEndpoint)? {
    state.withLock { state in
      for (slot, attachedPath) in state.attachedSMBuses where attachedPath == path {
        return state.attachedEndpoints[slot]
      }
      return nil
    }
  }

  /// Registers the consumer of alarms from one device address on one host
  /// controller. The key is exact because SMBus addresses are segment-local:
  /// the same seven-bit address on another host is another device. The
  /// handler receives the alarm after it has been taken and cleared; the
  /// runtime does not interpret the device-specific data bytes.
  public func routeSMBusAlarm(
    hostPath: String, address: UInt8, handler: @escaping SMBusAlarmHandler
  ) {
    state.withLock { $0.alarmHandlers[hostPath, default: [:]][address] = handler }
  }

  public func removeSMBusAlarmRoute(hostPath: String, address: UInt8) {
    state.withLock { state in
      state.alarmHandlers[hostPath]?[address] = nil
      if state.alarmHandlers[hostPath]?.isEmpty == true {
        state.alarmHandlers[hostPath] = nil
      }
    }
  }

  /// Serves one batch of embedded-controller events through the platform's
  /// firmware interpreter, then delivers each SMBus alarm to the consumer
  /// registered for its exact host and address. Events are returned as
  /// served whether or not they have a consumer: completion-only events
  /// remain consumed by the platform service, while an unrouted alarm is
  /// still visible to the caller rather than silently dropped.
  public func serveEmbeddedController(
    _ path: String, endpoint: any EmbeddedControllerEndpoint
  ) -> Result<[EmbeddedControllerServedEvent], DriverError> {
    let served: [EmbeddedControllerServedEvent]
    switch platform.serveEmbeddedControllerEvents(
      path, endpoint: endpoint, regionHost: regionHost)
    {
    case .failure(let error): return .failure(error)
    case .success(let events): served = events
    }
    for event in served {
      guard let alarm = event.smbusAlarm else { continue }
      let handler = state.withLock { $0.alarmHandlers[alarm.path]?[alarm.address] }
      handler?(alarm)
    }
    return .success(served)
  }
}
