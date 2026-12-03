// What the kernel asks of the DeviceKit manager on a system power
// transition (Tarwin §26.3, DeviceKit.md section 16.3), and the record of
// what the manager answered.

/// Which way one device is asked to go.
public enum DeviceSleepKind: UInt8, Equatable, Sendable {
  case suspend = 1
  case resume = 2
}

/// The transition the request belongs to, so the manager can choose the
/// device state (a device may keep its context for a sleep and need none
/// for power-off).
public enum DeviceSleepReason: UInt8, Equatable, Sendable {
  case suspendToIdle = 1
  case connectedStandby = 2
  case powerOff = 3
  case restart = 4
}

/// One request to the manager, read through its `DeviceRoot` resource.
public struct DeviceSleepRequest: Equatable, Sendable {
  /// Never zero and never issued twice in one boot.
  public let id: UInt64
  /// The device's identifier in the kernel's device registry.
  public let device: UInt64
  public let kind: DeviceSleepKind
  public let reason: DeviceSleepReason
  /// The Boot time after which the kernel stops waiting for the answer.
  public let deadline: UInt64

  public init(
    id: UInt64, device: UInt64, kind: DeviceSleepKind, reason: DeviceSleepReason,
    deadline: UInt64
  ) {
    self.id = id
    self.device = device
    self.kind = kind
    self.reason = reason
    self.deadline = deadline
  }
}

public enum DeviceSleepStatus: UInt8, Equatable, Sendable {
  /// The device is in the state that was asked for.
  case done = 1
  /// The device stays in the state it was in.
  case refused = 2
}

/// The manager's answer to one request.
public struct DeviceSleepReply: Equatable, Sendable {
  public let id: UInt64
  public let status: DeviceSleepStatus
  public init(id: UInt64, status: DeviceSleepStatus) {
    self.id = id
    self.status = status
  }
}

/// What the kernel knows about one device of the power plane.
public enum DeviceSleepState: UInt8, Equatable, Sendable {
  case running = 0
  /// Asked to suspend, not answered.
  case suspending = 1
  case suspended = 2
  /// Asked to resume, not answered.
  case resuming = 3
  /// Answered neither a suspend request nor its withdrawal: its state is
  /// not known, and it is not asked again until it is reinstated.
  case lost = 4
}

public struct DeviceSleepSlot {
  var device: UInt64 = 0
  var request: UInt64 = 0
  var state: DeviceSleepState = .running
  var previous: DeviceSleepState = .running
  public init() {}
}

/// The requests in flight, one slot per node of the power plane in
/// caller-pinned storage. Every operation touches one slot. The owner
/// serializes it with the transition it belongs to.
public struct DeviceSleepRequests: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<DeviceSleepSlot>
  private var nextID: UInt64 = 1
  /// Devices that are not known to be running.
  public private(set) var down = 0
  public private(set) var lost = 0

  /// `slots` holds one slot per node; the plane names each node's device.
  public init?(plane: borrowing DevicePowerPlane, slots: UnsafeMutableBufferPointer<DeviceSleepSlot>) {
    guard slots.count >= plane.nodes else { return nil }
    self.slots = UnsafeMutableBufferPointer(start: slots.baseAddress, count: plane.nodes)
    for node in 0..<plane.nodes {
      self.slots[node] = DeviceSleepSlot()
      self.slots[node].device = plane.device(at: node) ?? 0
    }
  }

  public var nodes: Int { slots.count }

  public func state(of node: Int) -> DeviceSleepState? {
    node >= 0 && node < slots.count ? slots[node].state : nil
  }

  /// The identifier of the request `node` has not answered, or zero.
  public func pending(of node: Int) -> UInt64 {
    node >= 0 && node < slots.count ? slots[node].request : 0
  }

  /// Start a request. A suspend starts only from running. A resume starts
  /// from suspended, or from suspending, where it withdraws the suspend
  /// request: the earlier request's answer is then no longer accepted.
  public mutating func ask(
    node: Int, kind: DeviceSleepKind, reason: DeviceSleepReason, deadline: UInt64
  ) -> DeviceSleepRequest? {
    guard node >= 0, node < slots.count, nextID != 0 else { return nil }
    let previous = slots[node].state
    switch (kind, previous) {
    case (.suspend, .running):
      slots[node].state = .suspending
      down += 1
    case (.resume, .suspended), (.resume, .suspending):
      slots[node].state = .resuming
    default:
      return nil
    }
    let id = nextID
    nextID = id == .max ? 0 : id + 1
    slots[node].request = id
    slots[node].previous = previous
    return DeviceSleepRequest(
      id: id, device: slots[node].device, kind: kind, reason: reason, deadline: deadline)
  }

  /// Take back a request that never left the kernel: the device is in the
  /// state it had before `ask`. Only the pending request can be taken back.
  public mutating func unsend(node: Int, _ request: DeviceSleepRequest) -> Bool {
    guard node >= 0, node < slots.count, request.id != 0, slots[node].request == request.id
    else { return false }
    if slots[node].previous == .running { down -= 1 }
    slots[node].state = slots[node].previous
    slots[node].request = 0
    return true
  }

  /// Record the manager's answer. Returns the status when the reply answers
  /// the node's pending request, and nil for any other reply (an earlier
  /// request, a withdrawn one, another device's), which changes nothing.
  public mutating func settle(node: Int, _ reply: DeviceSleepReply) -> DeviceSleepStatus? {
    guard node >= 0, node < slots.count, reply.id != 0, slots[node].request == reply.id
    else { return nil }
    switch (slots[node].state, reply.status) {
    case (.suspending, .done):
      slots[node].state = .suspended
    case (.suspending, .refused):
      slots[node].state = .running
      down -= 1
    case (.resuming, .done):
      slots[node].state = .running
      down -= 1
    case (.resuming, .refused):
      slots[node].state = .suspended
    default:
      return nil
    }
    slots[node].request = 0
    return reply.status
  }

  /// Give up on a device that is not known to be running: its state is no
  /// longer tracked and any answer still on its way is not accepted.
  public mutating func abandon(node: Int) -> Bool {
    guard node >= 0, node < slots.count, slots[node].state != .running,
      slots[node].state != .lost
    else { return false }
    slots[node].state = .lost
    slots[node].request = 0
    lost += 1
    return true
  }

  /// The manager reports the device running again (its driver restarted).
  public mutating func reinstate(node: Int) -> Bool {
    guard node >= 0, node < slots.count, slots[node].state == .lost else { return false }
    slots[node].state = .running
    lost -= 1
    down -= 1
    return true
  }
}
