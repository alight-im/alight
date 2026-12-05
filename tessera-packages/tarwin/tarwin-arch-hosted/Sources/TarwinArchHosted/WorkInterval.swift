#if os(macOS)
import CHostDarwin
import Darwin

/// Exclusive ownership of one XNU interval workgroup.
///
/// Membership belongs to a thread, not to this owner: use `withMembership` on
/// every thread participating in the interval. XNU requires a member thread
/// for `start`, `update` and `finish`, preserves the exact repeatable-start
/// ordering, and refuses work after cancellation. The owner tracks its scoped
/// memberships per thread so progress calls by a non-member fail before they
/// enter XNU's invalid-call state. Times are nanoseconds in
/// `HostClock.absoluteNanos()`'s `mach_absolute_time` epoch and are converted
/// with the host clock's no-early deadline rounding.
public final class HostWorkInterval: @unchecked Sendable {
  private let group: UnsafeMutableRawPointer
  private let clock = HostClock()

  /// Creates an interval workgroup in the Mach absolute-time clock. The
  /// creating thread does not become a member implicitly.
  public init(name: String) throws {
    var error: Int32 = 0
    let created = name.withCString { th_workgroup_interval_create($0, &error) }
    guard let created else {
      throw HostError("work interval create", code: error == 0 ? EINVAL : error)
    }
    group = created
  }

  /// Whether this interval has been cancelled. Cancellation is permanent:
  /// XNU refuses new memberships and interval state changes after it.
  public var isCancelled: Bool {
    th_workgroup_interval_testcancel(group) != 0
  }

  /// Cancels the interval without waiting for work in progress. Idempotent.
  public func cancel() {
    th_workgroup_interval_cancel(group)
  }

  /// Joins the calling thread for exactly the duration of `body`, then leaves
  /// before returning or rethrowing. Where XNU permits nested workgroups,
  /// scoped bodies leave in the order it requires, and a thread cannot
  /// exit while still owning this interval's join token.
  public func withMembership<T>(_ body: () throws -> T) throws -> T {
    var token: th_workgroup_join_token_t?
    let result = th_workgroup_interval_join(group, &token)
    guard result == 0, let token else {
      throw HostError("work interval join", code: result == 0 ? EINVAL : result)
    }
    defer { th_workgroup_interval_leave(group, token) }
    return try body()
  }

  /// Marks one instance of the repeatable workload as started. XNU refuses a
  /// second start before the matching finish. `startNanos` is the time the
  /// instance began, normally the current or a past timestamp; XNU rejects a
  /// future start in the Mach absolute-time clock. `deadlineNanos` must not
  /// precede `startNanos`; both are converted in the same epoch.
  public func start(startNanos: UInt64, deadlineNanos: UInt64) throws {
    guard th_workgroup_interval_is_member(group) != 0 else {
      throw HostError("work interval start", code: EPERM)
    }
    guard deadlineNanos >= startNanos else {
      throw HostError("work interval start", code: EINVAL)
    }
    let result = th_workgroup_interval_start(
      group, clock.ticks(startNanos), clock.ticks(deadlineNanos))
    guard result == 0 else { throw HostError("work interval start", code: result) }
  }

  /// Moves the current instance's deadline. XNU refuses an update before a
  /// start or after its finish, and refuses malformed timestamps itself.
  public func update(deadlineNanos: UInt64) throws {
    guard th_workgroup_interval_is_member(group) != 0 else {
      throw HostError("work interval update", code: EPERM)
    }
    let result = th_workgroup_interval_update(group, clock.ticks(deadlineNanos))
    guard result == 0 else { throw HostError("work interval update", code: result) }
  }

  /// Completes the current instance. The interval is repeatable: a later
  /// start begins the next instance without creating another workgroup.
  public func finish() throws {
    guard th_workgroup_interval_is_member(group) != 0 else {
      throw HostError("work interval finish", code: EPERM)
    }
    let result = th_workgroup_interval_finish(group)
    guard result == 0 else { throw HostError("work interval finish", code: result) }
  }

  deinit { th_workgroup_interval_destroy(group) }
}
#elseif os(Linux)
import Glibc

/// Exclusive ownership of one host interval workgroup. Linux has no
/// equivalent kernel work interval object, so this interface fails closed
/// rather than pretending a thread attribute is one.
public final class HostWorkInterval: @unchecked Sendable {
  /// Linux has no interval workgroups.
  public init(name: String) throws {
    throw HostError("work interval unsupported", code: ENOSYS)
  }

  /// Whether this interval has been cancelled.
  public var isCancelled: Bool { true }

  /// Cancels the interval. Idempotent.
  public func cancel() {}

  /// Joins the calling thread for exactly the duration of `body`.
  public func withMembership<T>(_ body: () throws -> T) throws -> T {
    throw HostError("work interval unsupported", code: ENOSYS)
  }

  /// Marks one instance of the repeatable workload as started.
  public func start(startNanos: UInt64, deadlineNanos: UInt64) throws {
    throw HostError("work interval unsupported", code: ENOSYS)
  }

  /// Moves the current instance's deadline.
  public func update(deadlineNanos: UInt64) throws {
    throw HostError("work interval unsupported", code: ENOSYS)
  }

  /// Completes the current instance.
  public func finish() throws {
    throw HostError("work interval unsupported", code: ENOSYS)
  }
}
#endif
