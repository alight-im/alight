#if os(macOS)
import CHostDarwin
import Darwin

/// A failed host operation, preserving its POSIX or Mach status.
public struct HostError: Error, Sendable {
  public let operation: String
  public let code: Int32
  public init(_ operation: String, code: Int32) {
    self.operation = operation
    self.code = code
  }
}

/// Exclusive ownership of one receive, send, or send-once right reference.
public struct HostPort: ~Copyable, Sendable {
  /// The right reference released when this owner is destroyed.
  public enum Kind: Sendable { case receive, send, sendOnce }
  /// A borrowed name, valid only while its owner remains alive.
  public let rawName: UInt32
  /// The owned right's disposition.
  public let kind: Kind
  /// The guard context needed to destroy or move a guarded receive right.
  /// Unguarded rights have no context.
  public let guardContext: UInt64?

  /// Adopts an existing right reference; the caller must relinquish ownership.
  /// A receive right made or received with a guard must carry its context so
  /// destruction uses the guarded destruction call rather than raising a
  /// guard exception.
  public init(adopting rawName: UInt32, kind: Kind, guardContext: UInt64? = nil) {
    self.rawName = rawName
    self.kind = kind
    self.guardContext = guardContext
  }

  /// Allocates an empty receive right in this task.
  public static func receive() throws -> HostPort {
    var name: mach_port_t = 0
    let result = mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &name)
    guard result == KERN_SUCCESS else { throw HostError("mach_port_allocate", code: result) }
    return HostPort(adopting: name, kind: .receive)
  }

  /// Allocates an empty receive right whose message-queue limit is installed
  /// atomically with the right. Mach validates the limit as part of the same
  /// construction, so no sender can observe the default limit first.
  public static func receive(queueLimit: UInt32) throws -> HostPort {
    var name: mach_port_t = 0
    let result = th_mach_port_construct_receive(&name, 0, UInt32(MPO_QLIMIT), queueLimit)
    guard result == KERN_SUCCESS else { throw HostError("mach_port_construct", code: result) }
    return HostPort(adopting: name, kind: .receive)
  }

  /// Allocates an empty receive right guarded by `context`. The same context
  /// is required to destroy the right or move it through a guarded port
  /// descriptor. Strict guarding hides the context from context-querying
  /// callers; immovable construction prevents the receive right from moving
  /// out of this task at all.
  public static func guardedReceive(
    context: UInt64, strict: Bool = false, immovable: Bool = false,
    queueLimit: UInt32? = nil
  ) throws -> HostPort {
    var flags = UInt32(MPO_CONTEXT_AS_GUARD)
    if strict { flags |= UInt32(MPO_STRICT) }
    if immovable { flags |= UInt32(MPO_IMMOVABLE_RECEIVE) }
    if queueLimit != nil { flags |= UInt32(MPO_QLIMIT) }
    var name: mach_port_t = 0
    let result = th_mach_port_construct_receive(&name,
      mach_port_context_t(context), flags, queueLimit ?? 0)
    guard result == KERN_SUCCESS else { throw HostError("mach_port_construct", code: result) }
    return HostPort(adopting: name, kind: .receive, guardContext: context)
  }

  /// Reads the message-queue limit of this receive right.
  public borrowing func queueLimit() throws -> UInt32 {
    guard kind == .receive else { throw HostError("mach port queue limit", code: KERN_INVALID_RIGHT) }
    var limit: UInt32 = 0
    let result = th_mach_port_queue_limit(rawName, &limit)
    guard result == KERN_SUCCESS else { throw HostError("mach_port_get_attributes", code: result) }
    return limit
  }

  /// Changes the message-queue limit of this receive right. The kernel keeps
  /// messages already queued even when the new limit is lower; their count
  /// still determines whether later sends may queue.
  public borrowing func setQueueLimit(_ queueLimit: UInt32) throws {
    guard kind == .receive else { throw HostError("mach port queue limit", code: KERN_INVALID_RIGHT) }
    let result = th_mach_port_set_queue_limit(rawName, queueLimit)
    guard result == KERN_SUCCESS else { throw HostError("mach_port_set_attributes", code: result) }
  }

  /// Moves the owned right name out of this owner without releasing it. Only
  /// the Mach move operation taking over the right may call this.
  consuming func moveOwnership() -> UInt32 {
    let name = rawName
    discard self
    return name
  }

  /// Creates one independently owned send reference to this receive right.
  public borrowing func makeSend() throws -> HostPort {
    guard kind == .receive else { throw HostError("makeSend", code: KERN_INVALID_RIGHT) }
    let result = mach_port_insert_right(mach_task_self_, rawName, rawName, mach_msg_type_name_t(MACH_MSG_TYPE_MAKE_SEND))
    guard result == KERN_SUCCESS else { throw HostError("mach_port_insert_right", code: result) }
    return HostPort(adopting: rawName, kind: .send)
  }

  deinit {
    if kind == .receive {
      releaseHostReceiveRight(rawName, guardContext: guardContext)
    } else {
      _ = mach_port_deallocate(mach_task_self_, rawName)
    }
  }
}

/// Releases one receive-right reference with its guard context when the port
/// is guarded. A guarded receive right cannot be removed through the ordinary
/// reference-count operation without raising a guard exception.
func releaseHostReceiveRight(_ name: UInt32, guardContext: UInt64?) {
  if let guardContext {
    _ = mach_port_destruct(mach_task_self_, name, 0, mach_port_context_t(guardContext))
  } else {
    _ = mach_port_mod_refs(mach_task_self_, name, MACH_PORT_RIGHT_RECEIVE, -1)
  }
}

/// Host counter conversion with continuous and awake-only nanosecond epochs.
public struct HostClock: Sendable {
  private let numerator: UInt64
  private let denominator: UInt64
  /// Captures the immutable host Mach timebase.
  public init() {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    numerator = UInt64(info.numer)
    denominator = UInt64(info.denom)
  }
  /// Counter ticks per second, before conversion to nanoseconds.
  public var counterFrequency: UInt64 { 1_000_000_000 * denominator / numerator }
  /// Nanoseconds including time spent asleep.
  public func monotonicNanos() -> UInt64 { nanos(mach_continuous_time()) }
  /// Nanoseconds in the mach_absolute_time epoch, excluding sleep.
  public func absoluteNanos() -> UInt64 { nanos(mach_absolute_time()) }
  private func nanos(_ ticks: UInt64) -> UInt64 {
    denominator.dividingFullWidth(ticks.multipliedFullWidth(by: numerator)).quotient
  }
  /// Ticks of the host counter for a nanosecond deadline, rounded up: a
  /// truncating conversion names a tick up to one tick before the requested
  /// instant (about 42 nanoseconds at the 125/3 timebase), which would let a
  /// timer fire ahead of its deadline. The ceiling never does, and every
  /// rearm converts an exact nanosecond deadline again, so rounding up costs
  /// no drift. Saturates at the largest tick rather than overflowing.
  func ticks(_ ns: UInt64) -> UInt64 {
    let division = numerator.dividingFullWidth(ns.multipliedFullWidth(by: denominator))
    guard division.remainder != 0, division.quotient < .max else { return division.quotient }
    return division.quotient + 1
  }
}
#endif
