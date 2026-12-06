import TarwinBlock
import TarwinDevice
import TarwinIPC

/// The authenticated kernel side of one driver instance's block control
/// ring.
///
/// `BlockControlSession` owns admission order and `RingEndpoint` owns shared
/// cursor state. They are one control connection, not two independent values
/// a call site may mix: passing a producer endpoint or an endpoint from
/// another driver would make otherwise exact registration and health
/// evidence meaningless. This value binds them once from the same validated
/// control mapping. The kernel consumes the mapping's forward ring
/// (`completion: false, producer: false`); the reverse half is not control
/// state and is not interpreted here.
///
/// The binding is noncopyable for the same reason as its parts: admission
/// order and cursor ownership must have one serialized owner. It allocates
/// nothing, stores no control-record history and adds no second device or
/// driver identity. Every drain remains the bounded record-cost operation of
/// `BlockControlSession.drain`; malformed or hostile records are consumed as
/// control evidence, while cursor corruption is terminal endpoint evidence
/// for this driver instance.
@safe
public struct BlockKernelControlRing: ~Copyable {
  /// Stable device identity authenticated for this control connection.
  public let device: UInt64
  /// Authenticated driver-instance identity for this control connection.
  public let driver: UInt64
  /// Whether the first registration creates or replaces the device entry.
  public let role: BlockControlSessionRole
  private var session: BlockControlSession
  private var ring: RingEndpoint

  /// Construct the consumer half of a fresh control mapping and bind it to
  /// an authenticated session. Nil when the device or driver identity is
  /// zero or the mapping is not a valid quiescent A.4 ring. The mapping
  /// remains the composition's pinned ring owner until driver and kernel
  /// sides are detached.
  public init?(
    device: UInt64, driver: UInt64, role: BlockControlSessionRole,
    mapping: borrowing IoRingMapping
  ) {
    guard let session = BlockControlSession(device: device, driver: driver, role: role),
      let ring = mapping.endpoint(completion: false, producer: false)
    else { return nil }
    self.device = device
    self.driver = driver
    self.role = role
    self.session = session
    self.ring = ring
  }

  /// Whether the bound driver instance has admitted its one registration.
  public var isRegistered: Bool { session.isRegistered }

  /// Whether this kernel consumer polls instead of waiting for producer
  /// notification. Busy mode is endpoint policy only; it never changes
  /// control-admission order or validation.
  public var isBusy: Bool { ring.isBusy }

  /// Enter or leave polling mode on the bound consumer endpoint.
  public mutating func setBusy(_ value: Bool) {
    ring.setBusy(value)
  }

  /// Admit one already copied control record through the bound session.
  /// This entry point is for a control transport that performed the shared
  /// memory copy itself; normal kernel ring operation uses `drain`.
  @discardableResult
  public mutating func admit(
    _ record: borrowing RingRecord, control: inout BlockDeviceControl
  ) -> BlockControlSessionEvent {
    session.admit(record, control: &control)
  }

  /// Consume at most `budget` records from the bound control-ring endpoint
  /// and apply them to the control directory in ring order. The exact stop,
  /// notification evidence and per-record events are those of the underlying
  /// session drain; the binding guarantees that they cannot be attributed to
  /// a different endpoint by an incorrect call-site argument.
  @discardableResult
  public mutating func drain(
    control: inout BlockDeviceControl, budget: UInt32,
    events: (BlockControlSessionEvent) -> Void = { _ in }
  ) -> BlockControlDrain {
    session.drain(ring: &ring, control: &control, budget: budget, events: events)
  }
}
