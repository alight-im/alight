import TarwinBlockWire
import TarwinIPC

/// Whether an authenticated block control connection belongs to the first
/// driver instance of its device or to the replacement instance after a
/// driver restart. The composition decides this while authenticating the
/// kernel-only Block family connection; the session then applies exactly
/// that operation to the first registration record.
public enum BlockControlSessionRole: Equatable {
  /// The first registration record creates the device's control entry.
  case initial
  /// The first registration record replaces the current driver instance and
  /// is admitted only if its limits, hardware-queue count and queue depth
  /// are exactly the shape already published for the device.
  case replacement
}

/// A record-order violation of the driver-facing control protocol. These
/// violations are evidence about the driver instance; they do not corrupt or
/// remove the last admitted control state.
public enum BlockControlProtocolViolation: Equatable {
  /// A health report arrived before this instance's first registration.
  case healthBeforeRegistration
  /// The instance sent another registration after one was admitted.
  case duplicateRegistration
}

/// What one copied control record did when admitted to a session. Accepted
/// registrations and health reports carry the exact typed value now present
/// in the control directory; rejected records carry the directory's precise
/// rejection, and ordering faults carry the protocol violation.
public enum BlockControlSessionEvent: Equatable {
  /// An initial registration created the device entry.
  case registered(BlockDeviceRegistration)
  /// A replacement registration transferred the unchanged device shape to
  /// this session's driver instance.
  case replaced(BlockDeviceRegistration)
  /// A current-driver health report advanced the instance generation.
  case health(BlockDeviceHealth)
  /// The record was malformed, or it was well-formed but the control
  /// directory refused it for the device/driver/generation it claimed.
  case rejected(BlockDeviceControlRejection)
  /// The record was well-formed but arrived outside the one-registration
  /// then health ordering of a control connection.
  case protocolViolation(BlockControlProtocolViolation)
}

/// Why a bounded control-ring drain stopped. `idle` means the peer had not
/// published another record when the consumer re-checked under the ring's
/// idle protocol; `budget` means the caller's bounded turn is over and the
/// ring must be revisited. `invalidPeer` is terminal for the endpoint: the
/// peer's cursor failed Appendix A.4 monotonicity or bounds and the endpoint
/// has latched that failure. `wrongSide` means the composition passed a
/// producer endpoint rather than the kernel's consumer endpoint.
public enum BlockControlDrainStop: Equatable {
  case idle, budget, invalidPeer, wrongSide
}

/// The tally of one bounded drain: records consumed from the control ring,
/// whether any consumption crossed the producer's idle flag (and therefore
/// may be notified), and why the drain stopped. The composition performs any
/// notification after leaving the control-plane serialization, exactly as it
/// does for other ring notifications.
public struct BlockControlDrain: Equatable {
  public let count: UInt32
  public let notifyPeer: Bool
  public let stop: BlockControlDrainStop

  public init(count: UInt32, notifyPeer: Bool, stop: BlockControlDrainStop) {
    self.count = count
    self.notifyPeer = notifyPeer
    self.stop = stop
  }
}

/// The kernel consumer of one driver instance's block control ring.
///
/// A session is bound once, at family-connection authentication, to one
/// nonzero device identity, one nonzero driver-instance identity and either
/// the initial or replacement role. Its first admitted record must be a
/// registration. That record is applied with `BlockDeviceControl.register`
/// for an initial session or `BlockDeviceControl.replace` for a replacement
/// session, so a replacement cannot change device shape even by transcribing
/// the old record imperfectly. After registration, health records are
/// admitted only from the session's bound driver and under the directory's
/// per-instance monotonic generation rule.
///
/// A malformed record, a directory rejection or a record-order violation is
/// reported as an event and consumes only that record. It does not rewrite
/// previously admitted state and does not make later valid records valid by
/// implication. Ring-cursor corruption is different: `drain` then reports
/// `invalidPeer`, the endpoint itself has latched the failure, and the
/// composition must treat the driver instance as faulty rather than continue
/// interpreting its shared memory.
///
/// The value is serialized by the control-plane owner together with the
/// `BlockDeviceControl` directory and the ring endpoint. It is noncopyable
/// because admission order is endpoint state: copying the bit that says a
/// registration was admitted would create two divergent interpretations of
/// the same driver connection. It allocates nothing
/// and stores no unbounded history: its only state is whether the instance's
/// registration has been admitted. A drain is bounded by the caller's budget
/// and its cost is proportional to records actually consumed, not to the
/// number of devices or earlier health reports.
public struct BlockControlSession: ~Copyable {
  /// Stable device identity chosen by the composition.
  public let device: UInt64
  /// Authenticated driver-instance identity for this connection.
  public let driver: UInt64
  /// Whether the first registration creates or replaces the control entry.
  public let role: BlockControlSessionRole
  private var registrationAdmitted = false

  /// Whether this driver instance has already completed its one admission
  /// of a registration record. Health is meaningful only in this state.
  public var isRegistered: Bool { registrationAdmitted }

  /// Bind the session. Nil for a zero device or driver identity: those are
  /// never valid object identities in the control directory, and accepting
  /// them here would only move the same refusal later.
  public init?(device: UInt64, driver: UInt64, role: BlockControlSessionRole) {
    guard device != 0, driver != 0 else { return nil }
    self.device = device
    self.driver = driver
    self.role = role
  }

  /// Admit one private copy of a control-ring record. The record is copied
  /// out of shared memory before this call, so every validation acts on a
  /// stable value even if the driver continues writing its ring.
  ///
  /// The composition normally uses `drain`, which performs that copy itself.
  /// This entry point exists for a control transport that already has a
  /// private `RingRecord`; it applies exactly the same ordering and directory
  /// rules and returns the same evidence.
  @discardableResult
  public mutating func admit(
    _ record: borrowing RingRecord, control: inout BlockDeviceControl
  ) -> BlockControlSessionEvent {
    guard let typed = BlockControlRecord(record: record) else {
      return .rejected(.malformedRecord)
    }
    switch typed {
    case .registration(let registration):
      guard !registrationAdmitted else { return .protocolViolation(.duplicateRegistration) }
      let rejection: BlockDeviceControlRejection?
      switch role {
      case .initial:
        rejection = control.register(device: device, driver: driver, registration: registration)
      case .replacement:
        rejection = control.replace(device: device, driver: driver, registration: registration)
      }
      if let rejection { return .rejected(rejection) }
      registrationAdmitted = true
      switch role {
      case .initial: return .registered(registration)
      case .replacement: return .replaced(registration)
      }
    case .health(let health):
      guard registrationAdmitted else { return .protocolViolation(.healthBeforeRegistration) }
      if let rejection = control.reportHealth(device: device, driver: driver, health: health) {
        return .rejected(rejection)
      }
      return .health(health)
    }
  }

  /// Consume at most `budget` records from the kernel's control-ring consumer
  /// endpoint, applying each private copy to `control` and reporting each
  /// outcome to `events` in ring order.
  ///
  /// The method stops when the producer has caught up, when the budget is
  /// spent, when the endpoint's cursor validation latently or newly fails,
  /// or when the composition supplied the wrong endpoint side. Every consumed
  /// record receives exactly one event before the next record is interpreted,
  /// so a caller can diagnose or restart the driver using evidence that is in
  /// the same order the driver published it. A budget of zero consumes no
  /// shared-memory state and reports `.budget`.
  @discardableResult
  public mutating func drain(
    ring: inout RingEndpoint, control: inout BlockDeviceControl, budget: UInt32,
    events: (BlockControlSessionEvent) -> Void = { _ in }
  ) -> BlockControlDrain {
    var count: UInt32 = 0
    var notifyPeer = false
    while count < budget {
      var record = RingRecord()
      switch ring.pop(into: &record) {
      case .transferred(let notify):
        count += 1
        notifyPeer = notifyPeer || notify
        events(admit(record, control: &control))
      case .wait:
        return BlockControlDrain(count: count, notifyPeer: notifyPeer, stop: .idle)
      case .invalidPeer, .exhausted:
        return BlockControlDrain(count: count, notifyPeer: notifyPeer, stop: .invalidPeer)
      case .wrongSide:
        return BlockControlDrain(count: count, notifyPeer: notifyPeer, stop: .wrongSide)
      }
    }
    return BlockControlDrain(count: count, notifyPeer: notifyPeer, stop: .budget)
  }
}
