import TarwinKernelCalls
import TarwinPower

/// What the system-call entry adds to `PowerCallHost` for a trapping caller:
/// the copy-out half of the fault-recoverable user accessor.
public protocol PowerCallUserMemory: ~Copyable {
  /// Copy `from` into the process's memory at `to`. False when the range
  /// faults or is not writable by the process.
  mutating func writeBytes(process: UInt64, to: UInt64, from: UnsafeRawBufferPointer) -> Bool
}

/// The kernel's serialized power-call state: the wake-lock table, the wake
/// alarms, the kernel's own mapping of the power page and the host services.
/// One exists per kernel; it is pinned for the kernel's lifetime and every
/// use of it is made with the power state serialized.
public struct PowerCallState<Host: PowerCallHost & PowerCallUserMemory & ~Copyable>: ~Copyable {
  public var locks: WakeLocks
  public var alarms: WakeAlarms
  public var host: Host
  public let backend: PowerCallBackend
  public let page: UnsafeRawBufferPointer

  /// Nil until the power page holds its first published sample: no process
  /// may reach `Power.read` before there is a record to read.
  public init?(
    locks: consuming WakeLocks, alarms: consuming WakeAlarms, host: consuming Host,
    policy: WakeLockPolicy, page: UnsafeRawBufferPointer
  ) {
    var probe = InlineArray<64, UInt8>(repeating: 0)
    let published = withUnsafeMutableBytes(of: &probe) { copyPowerInfo(from: page, into: $0) }
    guard published else { return nil }
    self.locks = locks
    self.alarms = alarms
    self.host = host
    self.backend = PowerCallBackend(policy: policy)
    self.page = page
  }

  /// Deliver at most `limit` scheduled wakes that are due, earliest first.
  public mutating func deliverWakes(limit: Int) -> Int {
    backend.deliverWakes(limit: limit, alarms: &alarms, host: &host)
  }

  /// A port cancelled a wake that is not yet due.
  public mutating func cancelWake(_ id: UInt64) -> Bool {
    backend.cancelWake(id, alarms: &alarms, host: &host)
  }

  /// End every wake lock whose deadline has passed.
  public mutating func expireWakeLocks() {
    backend.expireWakeLocks(locks: &locks, host: &host)
  }

  /// Revoke one wake lock under thermal or battery policy.
  public mutating func revokeWakeLock(_ id: UInt64) -> Bool {
    backend.revokeWakeLock(id, locks: &locks, host: &host)
  }
}

/// The `PowerCallContext` the system-call layer's `PowerCalls` provider
/// dispatches into, for one trapping process. The entry path builds one per
/// call (or per process) over the kernel's pinned `PowerCallState` while it
/// holds the power state serialized.
public struct PowerCallBridge<Host: PowerCallHost & PowerCallUserMemory & ~Copyable>:
  PowerCallContext
{
  public let state: UnsafeMutablePointer<PowerCallState<Host>>
  public let process: UInt64
  public let userRange: Range<UInt64>
  /// Set when the record handed to the caller could not be read; the copy
  /// out is then refused so that no made-up record reaches user memory.
  private var recordUnavailable = false

  /// Nil for the kernel's own process identifier (zero), which never traps.
  public init?(
    state: UnsafeMutablePointer<PowerCallState<Host>>, process: UInt64, userRange: Range<UInt64>
  ) {
    guard process != 0 else { return nil }
    self.state = state
    self.process = process
    self.userRange = userRange
  }

  public mutating func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    guard !recordUnavailable else {
      recordUnavailable = false
      return false
    }
    return state.pointee.host.writeBytes(process: process, to: to, from: from)
  }

  public mutating func copyPowerInfo(into: UnsafeMutableRawBufferPointer) {
    recordUnavailable = !TarwinPower.copyPowerInfo(from: state.pointee.page, into: into)
  }

  public mutating func acquireWakeLock(
    kind: UInt32, reason: Range<UInt64>, timeout: UInt64, port: UInt64, key: UInt64
  ) -> PowerOutcome {
    Self.outcome(
      state.pointee.backend.acquireWakeLock(
        process: process, kind: UInt64(kind), reasonAddress: reason.lowerBound,
        reasonLength: reason.upperBound - reason.lowerBound, timeout: timeout, port: port,
        key: key, locks: &state.pointee.locks, host: &state.pointee.host))
  }

  public mutating func scheduleWake(deadline: UInt64, tolerance: UInt64, port: UInt64, key: UInt64)
    -> PowerOutcome
  {
    Self.outcome(
      state.pointee.backend.scheduleWake(
        process: process, deadline: deadline, tolerance: tolerance, port: port, key: key,
        alarms: &state.pointee.alarms, host: &state.pointee.host))
  }

  /// Both calls return `Result<Void, Error>`: the handle and the wake travel
  /// in the completion, so the trap's first result word is zero.
  private static func outcome(_ outcome: PowerCallOutcome) -> PowerOutcome {
    switch outcome {
    case .ok: return .ok(0)
    case .notEntitled: return .notEntitled
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .limit: return .limit
    case .invalidArgument: return .invalidArgument
    }
  }
}
