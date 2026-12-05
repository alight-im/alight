#if os(Linux)
import CHostLinux
import Foundation
import Glibc

/// A failed host operation, preserving its POSIX status.
public struct HostError: Error, Sendable {
  public let operation: String
  public let code: Int32
  public init(_ operation: String, code: Int32) {
    self.operation = operation
    self.code = code
  }
}

/// Tarwin scheduling intent. Linux has no XNU QoS or time-constraint
/// equivalent for hosted worker threads; portable workers validate the
/// contract and use the host default scheduler for non-realtime classes.
public enum HostSchedulingPolicy: Sendable {
  case interactive, userInitiated, `default`, utility, background,
    realtime(periodNanos: UInt64, computationNanos: UInt64, constraintNanos: UInt64)

  func validate() throws {
    if case .realtime(let period, let computation, let constraint) = self {
      guard computation > 0, constraint >= computation, period >= constraint else {
        throw HostError("realtime budget", code: EINVAL)
      }
      throw HostError("realtime scheduling unsupported", code: ENOSYS)
    }
  }
}

/// The realtime policy shape used on hosts with XNU time constraints.
public struct HostTimeConstraint: Equatable, Sendable {
  public let periodNanos: UInt64
  public let computationNanos: UInt64
  public let constraintNanos: UInt64

  public init(periodNanos: UInt64, computationNanos: UInt64, constraintNanos: UInt64) {
    self.periodNanos = periodNanos
    self.computationNanos = computationNanos
    self.constraintNanos = constraintNanos
  }
}

private final class WorkerState: @unchecked Sendable {
  let condition = NSCondition()
  let name: String
  let policy: HostSchedulingPolicy
  let body: @Sendable () -> Void
  var ready = false
  var finished = false
  var error: (any Error)?

  init(name: String, policy: HostSchedulingPolicy, body: @escaping @Sendable () -> Void) {
    self.name = name
    self.policy = policy
    self.body = body
  }

  func run() {
    String(name.prefix(15)).withCString { thl_set_thread_name($0) }
    condition.lock()
    do { try policy.validate() } catch { self.error = error }
    ready = true
    condition.broadcast()
    let allowed = error == nil
    condition.unlock()
    if allowed { body() }
    condition.lock()
    finished = true
    condition.broadcast()
    condition.unlock()
  }
}

/// A running pthread whose body owns its lifetime independently of this handle.
public final class HostThread: @unchecked Sendable {
  private let state: WorkerState

  fileprivate init(name: String, policy: HostSchedulingPolicy, body: @escaping @Sendable () -> Void) throws {
    let state = WorkerState(name: name, policy: policy, body: body)
    let context = Unmanaged.passRetained(state).toOpaque()
    var thread = pthread_t()
    let result = pthread_create(&thread, nil, { context in
      guard let context else { return nil }
      Unmanaged<WorkerState>.fromOpaque(context).takeRetainedValue().run()
      return nil
    }, context)
    guard result == 0 else {
      Unmanaged<WorkerState>.fromOpaque(context).release()
      throw HostError("pthread_create", code: result)
    }
    self.state = state
    pthread_detach(thread)
    state.condition.lock()
    while !state.ready { state.condition.wait() }
    let error = state.error
    state.condition.unlock()
    if let error { throw error }
  }

  /// Validates and applies a worker policy. Non-realtime hosted classes are
  /// accepted as host-default scheduling on Linux; realtime is unsupported.
  public func apply(_ policy: HostSchedulingPolicy) throws {
    state.condition.lock()
    defer { state.condition.unlock() }
    guard !state.finished else { throw HostError("worker exited", code: ESRCH) }
    try policy.validate()
  }

  /// XNU time-constraint policies do not exist on Linux; lookup fails closed.
  public func currentTimeConstraint() throws -> HostTimeConstraint? {
    throw HostError("thread time constraint unsupported", code: ENOSYS)
  }

  /// Waits for body completion without retaining a joinable pthread resource.
  public func waitUntilFinished() {
    state.condition.lock()
    defer { state.condition.unlock() }
    while !state.finished { state.condition.wait() }
  }
}

/// Host CPU topology and explicitly managed worker creation.
public struct HostCPU: Sendable {
  public init() {}
  /// Logical processors the calling thread may execute on. The affinity mask, not
  /// the machine's online count, is the worker-pool fact: a hosted kernel in
  /// a constrained container must not size itself for processors it can never use.
  public var logicalCount: Int {
    let affinity = thl_affinity_cpu_count()
    if affinity > 0 { return Int(affinity) }
    return max(1, sysconf(Int32(_SC_NPROCESSORS_ONLN)))
  }
  /// Linux does not expose XNU performance-level numbering through this edge.
  public var performanceCount: Int { logicalCount }
  /// Starts a named worker after successfully validating its initial policy.
  public func startWorker(name: String, qos: HostSchedulingPolicy = .default,
    body: @escaping @Sendable () -> Void) throws -> HostThread {
    try HostThread(name: name, policy: qos, body: body)
  }
}

/// Host counter conversion with continuous and monotonic nanosecond epochs.
public struct HostClock: Sendable {
  public init() {}
  /// clock_gettime reports nanoseconds directly.
  public var counterFrequency: UInt64 { 1_000_000_000 }
  /// Nanoseconds including time spent asleep.
  public func monotonicNanos() -> UInt64 { nanos(CLOCK_BOOTTIME) }
  /// Nanoseconds in the monotonic epoch used by Linux timerfds.
  public func absoluteNanos() -> UInt64 { nanos(CLOCK_MONOTONIC) }
  private func nanos(_ clock: clockid_t) -> UInt64 {
    var time = timespec()
    clock_gettime(clock, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }
  func ticks(_ ns: UInt64) -> UInt64 { ns }
}

/// Exclusive ownership of a Mach right reference. Mach does not exist on
/// Linux; construction fails closed rather than emulating kernel authority.
public struct HostPort: ~Copyable, Sendable {
  public enum Kind: Sendable { case receive, send, sendOnce }
  public let rawName: UInt32
  public let kind: Kind
  public let guardContext: UInt64?

  public init(adopting rawName: UInt32, kind: Kind, guardContext: UInt64? = nil) {
    self.rawName = rawName
    self.kind = kind
    self.guardContext = guardContext
  }
  public static func receive() throws -> HostPort {
    throw HostError("mach_port_allocate unsupported", code: ENOSYS)
  }
  public static func receive(queueLimit: UInt32) throws -> HostPort {
    throw HostError("mach_port_construct unsupported", code: ENOSYS)
  }
  public static func guardedReceive(
    context: UInt64, strict: Bool = false, immovable: Bool = false,
    queueLimit: UInt32? = nil
  ) throws -> HostPort {
    throw HostError("mach_port_construct unsupported", code: ENOSYS)
  }
  public borrowing func queueLimit() throws -> UInt32 {
    throw HostError("mach_port_get_attributes unsupported", code: ENOSYS)
  }
  public borrowing func setQueueLimit(_ queueLimit: UInt32) throws {
    throw HostError("mach_port_set_attributes unsupported", code: ENOSYS)
  }
  public borrowing func makeSend() throws -> HostPort {
    throw HostError("mach_port_insert_right unsupported", code: ENOSYS)
  }
}
#endif
