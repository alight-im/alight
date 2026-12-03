/// The kernel's side of the three power system calls of LibTessera §18.2:
/// `Power.read`, `WakeLock.acquire` and `Power.scheduleWake`. The system-call
/// layer validates the wire shape and hands the words here; this file decides
/// authority, applies the timeout policy, and drives the wake-lock table and
/// the wake-alarm registry. Everything it needs from the rest of the kernel
/// (entitlements, handle tables, ports, user memory) is the `PowerCallHost`
/// boundary, so the composition is a matter of implementing that protocol.

/// The entitlements LibTessera §18.2 names for the power calls.
public enum PowerEntitlement: Equatable, Sendable {
  /// `tessera.power.wakelock`
  case wakeLock
  /// `tessera.power.wake`
  case wake
}

/// What a port handle named by a power call resolved to.
public enum PowerPort: Equatable, Sendable {
  /// A live port the caller may post completions to; the value is the
  /// kernel's nonzero reference to it.
  case port(UInt64)
  case invalidHandle
  case wrongType
  case accessDenied
}

public enum PowerCallOutcome: Equatable, Sendable {
  case ok
  case invalidArgument
  case notEntitled
  case invalidHandle
  case wrongType
  case accessDenied
  /// The wake-lock table, the wake-alarm registry, the caller's handle table
  /// or the port's completion capacity is exhausted.
  case limit
}

/// The services the power calls need from the rest of the kernel. Every
/// operation is called with the power state serialized.
public protocol PowerCallHost: ~Copyable {
  /// The Boot clock, which keeps counting through suspend.
  mutating func bootNow() -> UInt64
  /// Whether the process's entitlements include `entitlement`. The security
  /// layer reports a refusal (`TARWIN-S0004`) itself.
  mutating func holds(_ entitlement: PowerEntitlement, process: UInt64) -> Bool
  /// Whether the process is the front-most GUI application.
  mutating func isFrontMost(process: UInt64) -> Bool
  /// Whether the process has an active audio output stream.
  mutating func hasAudioOutput(process: UInt64) -> Bool
  /// Resolve a port handle in the process's handle table, with the right to
  /// post completions.
  mutating func resolvePort(process: UInt64, handle: UInt64) -> PowerPort
  /// Reserve room for one completion on the port, so that the completion owed
  /// later can never be lost. False when the port is at capacity.
  mutating func reserveCompletion(port: UInt64) -> Bool
  /// Give back a reservation that will not be used.
  mutating func cancelCompletion(port: UInt64)
  /// Copy `into.count` bytes of the caller's memory at `address` through the
  /// fault-recoverable user accessor. False when the range faults.
  mutating func copyReason(
    process: UInt64, address: UInt64, into: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool
  /// Create the WakeLock object for `lock` and a handle to it in the
  /// process's handle table. Nil when the table is full; nothing remains.
  mutating func installWakeLock(process: UInt64, lock: UInt64) -> UInt64?
  /// Post the reserved completion with `result` as its first result word.
  mutating func complete(port: UInt64, key: UInt64, result: UInt64)
  /// Record one acquisition for the power service's audit log.
  mutating func audit(_ holder: WakeHolder)
  /// A lock stopped holding power (`state` is `.expired` or `.revoked`): the
  /// object asserts PEER_CLOSED and its information reports the state.
  mutating func wakeLockEnded(_ holder: WakeHolder, state: WakeLockState)
  /// A scheduled wake is due: resume the process, or launch it with the
  /// resume reason when it no longer runs, and post the reserved completion.
  mutating func wake(_ alarm: WakeAlarm)
}

/// How long one kind of wake lock may hold, and what it keeps awake.
public struct WakeLockKindPolicy: Equatable, Sendable {
  public let scope: WakeScope
  /// Applied when the caller passes a zero timeout. Zero means no limit.
  public let defaultTimeout: UInt64
  /// The longest a lock of this kind holds whatever the caller asks. Zero
  /// means no limit.
  public let maximumTimeout: UInt64

  public init?(scope: WakeScope, defaultTimeout: UInt64, maximumTimeout: UInt64) {
    guard maximumTimeout == 0 || (defaultTimeout != 0 && defaultTimeout <= maximumTimeout)
    else { return nil }
    self.scope = scope
    self.defaultTimeout = defaultTimeout
    self.maximumTimeout = maximumTimeout
  }

  /// The absolute Boot-time deadline of a lock acquired at `now` with the
  /// caller's `timeout`; nil when the lock has none.
  public func deadline(now: UInt64, timeout: UInt64) -> UInt64? {
    var granted = timeout == 0 ? defaultTimeout : timeout
    if maximumTimeout != 0, granted > maximumTimeout { granted = maximumTimeout }
    guard granted != 0 else { return nil }
    return now > UInt64.max - granted ? UInt64.max : now + granted
  }
}

/// The power service's wake-lock policy, fixed at composition.
public struct WakeLockPolicy: Equatable, Sendable {
  public let cpu: WakeLockKindPolicy
  public let display: WakeLockKindPolicy
  public let audio: WakeLockKindPolicy
  public let network: WakeLockKindPolicy

  /// A Cpu lock is never unlimited: its policy must carry a default.
  public init?(
    cpu: WakeLockKindPolicy, display: WakeLockKindPolicy, audio: WakeLockKindPolicy,
    network: WakeLockKindPolicy
  ) {
    guard cpu.defaultTimeout != 0 else { return nil }
    self.cpu = cpu
    self.display = display
    self.audio = audio
    self.network = network
  }

  public func policy(for kind: WakeLockKind) -> WakeLockKindPolicy {
    switch kind {
    case .cpu: return cpu
    case .display: return display
    case .audio: return audio
    case .network: return network
    }
  }
}

public struct PowerCallBackend: Sendable {
  public let policy: WakeLockPolicy
  public init(policy: WakeLockPolicy) { self.policy = policy }

  /// `WakeLock.acquire`. Authority and the port are decided before the
  /// caller's memory is read, so a faulting reason tells an unentitled
  /// caller nothing. On `.ok` the completion carrying the new handle has been
  /// posted; on any other outcome nothing was created or reserved.
  public func acquireWakeLock<Host: PowerCallHost & ~Copyable>(
    process: UInt64, kind: UInt64, reasonAddress: UInt64, reasonLength: UInt64, timeout: UInt64,
    port: UInt64, key: UInt64, locks: inout WakeLocks, host: inout Host
  ) -> PowerCallOutcome {
    guard process != 0, let raw = UInt32(exactly: kind), let kind = WakeLockKind(rawValue: raw),
      reasonLength <= UInt64(WakeLockReason.maximumBytes)
    else { return .invalidArgument }
    let authorized: Bool
    switch kind {
    case .cpu, .network: authorized = host.holds(.wakeLock, process: process)
    case .display: authorized = host.isFrontMost(process: process)
    case .audio: authorized = host.hasAudioOutput(process: process)
    }
    guard authorized else { return .notEntitled }
    let target: UInt64
    switch host.resolvePort(process: process, handle: port) {
    case .port(let reference):
      guard reference != 0 else { return .invalidHandle }
      target = reference
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    }
    var bytes = InlineArray<64, UInt8>(repeating: 0)
    let count = Int(reasonLength)
    let reason: WakeLockReason? = withUnsafeMutableBytes(of: &bytes) { raw in
      let buffer = UnsafeMutableBufferPointer(
        start: raw.baseAddress?.assumingMemoryBound(to: UInt8.self), count: count)
      guard count == 0 || host.copyReason(process: process, address: reasonAddress, into: buffer)
      else { return nil }
      return WakeLockReason(UnsafeBufferPointer(buffer))
    }
    guard let reason else { return .invalidArgument }
    let kindPolicy = policy.policy(for: kind)
    let deadline = kindPolicy.deadline(now: host.bootNow(), timeout: timeout)
    guard host.reserveCompletion(port: target) else { return .limit }
    let lock = locks.acquire(
      process, kindPolicy.scope, true, kind: kind, reason: reason, deadline: deadline)
    guard lock != 0, let holder = locks.holder(id: lock) else {
      host.cancelCompletion(port: target)
      return .limit
    }
    guard let handle = host.installWakeLock(process: process, lock: lock) else {
      _ = locks.release(lock)
      host.cancelCompletion(port: target)
      return .limit
    }
    host.audit(holder)
    host.complete(port: target, key: key, result: handle)
    return .ok
  }

  /// `Power.scheduleWake`. The alarm survives the calling process; its
  /// completion is the wake itself, delivered by `deliverWakes`.
  public func scheduleWake<Host: PowerCallHost & ~Copyable>(
    process: UInt64, deadline: UInt64, tolerance: UInt64, port: UInt64, key: UInt64,
    alarms: inout WakeAlarms, host: inout Host
  ) -> PowerCallOutcome {
    guard process != 0 else { return .invalidArgument }
    guard host.holds(.wake, process: process) else { return .notEntitled }
    let target: UInt64
    switch host.resolvePort(process: process, handle: port) {
    case .port(let reference):
      guard reference != 0 else { return .invalidHandle }
      target = reference
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    }
    guard host.reserveCompletion(port: target) else { return .limit }
    guard
      alarms.schedule(
        process: process, port: target, key: key, deadline: deadline, tolerance: tolerance) != 0
    else {
      host.cancelCompletion(port: target)
      return .limit
    }
    return .ok
  }

  /// Deliver at most `limit` scheduled wakes that are due, earliest first.
  /// Returns how many were delivered; a full count means more may be due.
  public func deliverWakes<Host: PowerCallHost & ~Copyable>(
    limit: Int, alarms: inout WakeAlarms, host: inout Host
  ) -> Int {
    let now = host.bootNow()
    var delivered = 0
    while delivered < limit, let alarm = alarms.takeDue(now: now) {
      host.wake(alarm)
      delivered += 1
    }
    return delivered
  }

  /// The port cancelled a wake that is not yet due: drop the alarm and its
  /// reservation. False when the alarm already fired or never existed.
  public func cancelWake<Host: PowerCallHost & ~Copyable>(
    _ id: UInt64, alarms: inout WakeAlarms, host: inout Host
  ) -> Bool {
    guard let alarm = alarms.alarm(id: id), alarms.cancel(id) else { return false }
    host.cancelCompletion(port: alarm.port)
    return true
  }

  /// End every lock whose deadline has passed and tell its object. Run before
  /// suspend admission and from the timer programmed for `nextExpiry`.
  public func expireWakeLocks<Host: PowerCallHost & ~Copyable>(
    locks: inout WakeLocks, host: inout Host
  ) {
    let now = host.bootNow()
    withUnsafeMutablePointer(to: &host) { host in
      locks.expire(now: now) { host.pointee.wakeLockEnded($0, state: .expired) }
    }
  }

  /// Revoke one lock under thermal or battery policy. False when it no longer
  /// holds power.
  public func revokeWakeLock<Host: PowerCallHost & ~Copyable>(
    _ id: UInt64, locks: inout WakeLocks, host: inout Host
  ) -> Bool {
    guard let holder = locks.revoke(id) else { return false }
    host.wakeLockEnded(holder, state: .revoked)
    return true
  }
}

/// `Power.read` for a caller that traps: copy the 64-byte `PowerInfo` record
/// out of the kernel's own mapping of the power page, consistent under the
/// page's sequence word. False when `output` is not 64 bytes, the page has
/// never been published, or no consistent read was obtained.
public func copyPowerInfo(
  from page: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == 64 else { return false }
  return readPowerPageWords(page) { words in
    for index in 0..<8 {
      output.storeBytes(
        of: words[index].littleEndian, toByteOffset: index * 8, as: UInt64.self)
    }
  }
}
