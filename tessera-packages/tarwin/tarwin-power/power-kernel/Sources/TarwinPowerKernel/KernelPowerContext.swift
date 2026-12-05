import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinPower
import TarwinSync
import TarwinSyscall

// LibTessera §9.2: the completion kind of the power calls.
private let completionKindPower: UInt32 = 9

/// The `PowerCallHost` of one entry into the power state, over the native
/// kernel. It lives for one hold of the power lock. For a thread's call it
/// carries the call context and what the call named; for the paths that are
/// not a call (expiry, wake delivery, revocation, cancellation) it has only
/// the machine.
@safe
struct KernelPowerHost<M: PowerCallMachine>: PowerCallHost {
  let space: UnsafePointer<KernelPowerSpace>
  let machine: M
  var calls: KernelCallContext<M>?
  /// The completion key and the port handle of the call.
  var key: UInt64 = 0
  /// The identifier the alarm being scheduled will get: the attachment of
  /// its reservation, so `Port.cancel` finds the alarm directly.
  var attachment: UInt64 = 0
  /// The port `resolvePort` retained, zero when none is held.
  var retained: UInt64 = 0
  /// The operation `reserveCompletion` reserved for an alarm.
  var reserved: PortOperation? = nil
  /// The caller's reason, read before the power lock was taken.
  var reason = InlineArray<64, UInt8>(repeating: 0)
  var reasonCount = 0
  var reasonRead = false

  // Invariant: The power space is never copied or moved (it is noncopyable,
  // holds atomics, and its initializer's contract pins it), so a borrow of
  // it is passed as the address of its storage. The value made here does
  // not outlive the call that borrowed the space.
  init(space: borrowing KernelPowerSpace, machine: M) {
    unsafe self.space = withUnsafePointer(to: space) { unsafe $0 }
    self.machine = machine
    self.calls = nil
  }
  // Invariant: `space` is the kernel's pinned power space.
  init(space: UnsafePointer<KernelPowerSpace>, calls: KernelCallContext<M>) {
    unsafe self.space = space
    self.machine = calls.machine
    self.calls = calls
  }
  // Invariant: `space` is the kernel's pinned power space.
  init(pinnedSpace space: UnsafePointer<KernelPowerSpace>, machine: M) {
    unsafe self.space = space
    self.machine = machine
    self.calls = nil
  }

  mutating func bootNow() -> UInt64 { machine.bootTime() }

  // Invariant: The process state is the pinned one of the call context.
  mutating func holds(_ entitlement: PowerEntitlement, process: UInt64) -> Bool {
    guard let calls else { return false }
    let bit: UInt64
    switch entitlement {
    case .wakeLock: bit = TarwinEntitlement.powerWakeLock
    case .wake: bit = TarwinEntitlement.powerWake
    }
    return unsafe machine.holdsPowerEntitlement(bit, process: calls.process)
  }
  mutating func isFrontMost(process: UInt64) -> Bool { machine.isFrontMost(process: process) }
  mutating func hasAudioOutput(process: UInt64) -> Bool {
    machine.hasAudioOutput(process: process)
  }

  /// The port's type is decided before its rights (Tarwin §9.3.2); a port
  /// the caller may write completions to is retained by koid for the call.
  // Invariant: The header is read only inside the lookup that pins it.
  mutating func resolvePort(process: UInt64, handle: UInt64) -> PowerPort {
    guard var calls else { return .invalidHandle }
    let machine = self.machine
    let found = unsafe calls.withObject(named: handle, need: 0) { header -> UInt64 in
      guard unsafe header.pointee.kind == TarwinKind.port else { return 0 }
      let koid = unsafe header.pointee.koid
      return machine.withPowerPorts { $0.retainPort(koid) } ? koid : .max
    }
    switch found {
    case .invalidHandle, .value(.max): return .invalidHandle
    case .wrongType, .value(0): return .wrongType
    case .accessDenied: return .accessDenied
    case .value(let koid):
      retained = koid
      switch calls.checkObject(named: handle, need: TarwinRights.write) {
      case .value: return .port(koid)
      case .accessDenied: return .accessDenied
      case .wrongType: return .wrongType
      case .invalidHandle: return .invalidHandle
      }
    }
  }

  /// A wake lock's completion is reserved and posted in one visit of the
  /// port, in `installWakeLock`: nothing is reserved here for it. A wake
  /// alarm's is reserved now, tied to the identifier the alarm will get.
  // Invariant: `space` is the pinned power space.
  mutating func reserveCompletion(port: UInt64) -> Bool {
    guard attachment != 0 else { return calls != nil }
    let attachment = self.attachment
    let source = unsafe space.pointee.source(alarm: attachment)
    let key = self.key
    var token: PortOperation? = nil
    machine.withPowerPorts { ports in
      ports.withLockedPort(port) {
        token = $0.reserve(
          object: source, key: key, kind: completionKindPower, attachment: attachment)
      }
    }
    reserved = token
    return token != nil
  }

  /// An alarm's reservation is given back: the port is told the operation
  /// ended without a result. For a wake being cancelled this is the
  /// acknowledgement `Port.cancel` waits for.
  // Invariant: `space` is the pinned power space.
  mutating func cancelCompletion(port: UInt64) {
    var operation = reserved
    reserved = nil
    var held = false
    if operation == nil, let bound = unsafe space.pointee.takePort(alarm: attachment),
      bound.port == port
    {
      operation = bound.operation
      held = true
    }
    guard let operation else { return }
    let now = machine.monotonic()
    machine.withPowerPorts { ports in
      var wake = 0
      ports.withLockedPort(port) {
        wake = $0.finishCancellation(operation, at: now, destroying: true) ?? 0
      }
      if wake != 0 { ports.wakePort(port, count: wake) }
      if held { ports.releasePort(port) }
    }
  }

  mutating func copyReason(
    process: UInt64, address: UInt64, into: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    guard reasonRead, into.count == reasonCount else { return false }
    for index in 0..<reasonCount { unsafe into[index] = reason[index] }
    return true
  }

  /// Create the object, install its handle and post the completion that
  /// carries it, all under the caller's handle-table lock: when the port
  /// has no room the handle is closed again before any other thread could
  /// have named it, and nothing remains.
  // Invariant: `space` is the pinned power space; the header is the new
  // object's, alive through the creator's reference until it is released
  // at the end.
  mutating func installWakeLock(process: UInt64, lock: UInt64) -> UInt64? {
    guard var calls, retained != 0 else { return nil }
    let job = unsafe calls.process.pointee.job
    guard let header = unsafe space.pointee.create(lock: lock, ownerJob: job) else { return nil }
    // The completion's source is the new object: a port orders the
    // completions of one source, and nothing else names this one.
    let source = unsafe header.pointee.koid
    let port = retained
    let key = self.key
    let machine = self.machine
    let now = machine.monotonic()
    let name: UInt64? = calls.withWriter { table, lifecycle in
      var installed: UInt64? = nil
      if case .installed(let name) = unsafe table.install(
        header, rights: KernelPowerSpace.wakeLockRights)
      {
        var posted = false
        machine.withPowerPorts { ports in
          var wake = 0
          ports.withLockedPort(port) { queue in
            guard
              let operation = queue.reserve(
                object: source, key: key, kind: completionKindPower)
            else { return }
            posted = true
            wake = queue.finish(operation, at: now) {
              var packet = PortPacket()
              packet.result0 = name
              return packet
            }
          }
          if wake != 0 { ports.wakePort(port, count: wake) }
        }
        if posted {
          installed = name
        } else {
          _ = unsafe table.close(name) { unsafe lifecycle.retire($0) }
        }
      }
      if installed == nil { unsafe space.pointee.disown(header) }
      // The creator's reference ends here: the handle keeps the object, and
      // an object that got no handle is destroyed.
      if unsafe header.pointee.release() == .destroy { unsafe lifecycle.retire(header) }
      return installed
    }
    return name
  }

  /// The completion was posted with the handle, in `installWakeLock`.
  mutating func complete(port: UInt64, key: UInt64, result: UInt64) {}

  mutating func audit(_ holder: WakeHolder) { machine.auditWakeLock(holder) }

  /// The lock stopped holding power: its object asserts PEER_CLOSED, the
  /// `Object.wait` sleepers that asked for it wake and its observers are
  /// delivered.
  // Invariant: `space` is the pinned power space. The header is in its
  // slab, whose slot cannot be reused while the power lock is held; a
  // reference is taken for the publication and given back after it.
  mutating func wakeLockEnded(_ holder: WakeHolder, state: WakeLockState) {
    machine.powerWakeLockEnded(holder, state: state)
    guard let header = unsafe space.pointee.object(of: holder.id),
      unsafe header.pointee.retainIfLive()
    else { return }
    let before = unsafe header.pointee.signals
    if unsafe header.pointee.updateSignals(clear: 0, set: TarwinSignal.peerClosed) != before {
      let machine = self.machine
      _ = unsafe wakeObjectWaiters(
        space.pointee.objects.pointee.objectWaits, object: header,
        change: { machine.schedule($0, deadline: .max) })
      unsafe machine.signalsChanged(header)
    }
    if unsafe header.pointee.release() == .destroy { _ = unsafe space.pointee.destroy(header) }
  }

  /// The wake is due: post its completion (the first result word is one and
  /// the second the Boot-clock instant of the delivery, as a timer's is),
  /// give the port back and resume the process.
  // Invariant: `space` is the pinned power space.
  mutating func wake(_ alarm: WakeAlarm) {
    if let bound = unsafe space.pointee.takePort(alarm: alarm.id) {
      let now = machine.monotonic()
      let instant = machine.bootTime()
      machine.withPowerPorts { ports in
        var wake = 0
        ports.withLockedPort(bound.port) {
          wake = $0.finish(bound.operation, at: now) {
            var packet = PortPacket()
            packet.result0 = 1
            packet.result1 = instant
            return packet
          }
        }
        if wake != 0 { ports.wakePort(bound.port, count: wake) }
        ports.releasePort(bound.port)
      }
    }
    machine.resumeForWake(process: alarm.process, deadline: alarm.deadline)
  }

  /// The call is over: give back the port it retained unless an alarm took
  /// it over.
  mutating func finish(keepingPort: Bool) {
    let port = retained
    retained = 0
    guard port != 0, !keepingPort else { return }
    machine.withPowerPorts { $0.releasePort(port) }
  }
}

/// The kernel's context for the power calls of one thread: the native call
/// context of its process and the kernel's power space. A kernel registers
/// the provider over it:
///
///     PowerCalls(context: KernelPowerContext(calls: calls, space: power))
///
/// and routes a `WakeLock` from its `CallMachine.destroy`,
/// `lastHandleClosed` and `objectInfo` to the space's `destroy`,
/// `lastHandleClosed` and `info`, a cancelled port operation the space's
/// `ownsWake` recognizes to `cancelWake`, and the timer it programs for
/// `powerDeadlineChanged` to `service`.
@safe
public struct KernelPowerContext<M: PowerCallMachine>: PowerCallContext {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelPowerSpace>
  /// Set when the record handed to the caller could not be read; the copy
  /// out is then refused so that no made-up record reaches user memory.
  private var recordUnavailable = false

  /// `space` is pinned kernel storage that outlives the call, built over
  /// the object space `calls` uses.
  // Invariant: The caller's promise above, taken once.
  public init(calls: KernelCallContext<M>, space: UnsafePointer<KernelPowerSpace>) {
    self.calls = calls
    unsafe self.space = space
  }

  public var userRange: Range<UInt64> { calls.userRange }

  public mutating func writeBytes(to: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    guard !recordUnavailable else {
      recordUnavailable = false
      return false
    }
    return unsafe calls.writeBytes(to: to, from: from)
  }

  // Invariant: `space` is the pinned power space, whose page mapping lasts
  // as long as it does.
  public mutating func copyPowerInfo(into: UnsafeMutableRawBufferPointer) {
    recordUnavailable = unsafe !TarwinPower.copyPowerInfo(from: space.pointee.page, into: into)
  }

  /// `WakeLock.acquire`. The reason is read before the power lock is taken,
  /// because reading user memory may fault and sleep; what was read is used
  /// only once authority and the port have been decided, so a faulting
  /// reason tells an unentitled caller nothing.
  // Invariant: `space` is the pinned power space; the scratch the reason is
  // read into is the host's own.
  public mutating func acquireWakeLock(
    kind: UInt32, reason: Range<UInt64>, timeout: UInt64, port: UInt64, key: UInt64
  ) -> PowerOutcome {
    var host = unsafe KernelPowerHost(space: space, calls: calls)
    host.key = key
    let length = reason.upperBound - reason.lowerBound
    if length <= UInt64(WakeLockReason.maximumBytes) {
      host.reasonCount = Int(length)
      var calls = self.calls
      host.reasonRead = withUnsafeMutableBytes(of: &host.reason) { bytes in
        let wanted = unsafe UnsafeMutableRawBufferPointer(rebasing: bytes[0..<Int(length)])
        if length == 0 { return true }
        return unsafe calls.readBytes(from: reason.lowerBound, into: wanted)
      }
    }
    let process = unsafe calls.process.pointee.koid
    let outcome = unsafe space.pointee.locked(calls.machine) { locks, _, backend in
      backend.acquireWakeLock(
        process: process, kind: UInt64(kind), reasonAddress: reason.lowerBound,
        reasonLength: length, timeout: timeout, port: port, key: key, locks: &locks, host: &host)
    }
    host.finish(keepingPort: false)
    return Self.outcome(outcome)
  }

  /// `Power.scheduleWake`. The alarm keeps the port retained until the wake
  /// is delivered or cancelled.
  // Invariant: `space` is the pinned power space.
  public mutating func scheduleWake(deadline: UInt64, tolerance: UInt64, port: UInt64, key: UInt64)
    -> PowerOutcome
  {
    var host = unsafe KernelPowerHost(space: space, calls: calls)
    host.key = key
    let process = unsafe calls.process.pointee.koid
    let space = unsafe self.space
    let outcome = unsafe space.pointee.locked(calls.machine) {
      _, alarms, backend -> PowerCallOutcome in
      // A full registry reserves nothing: `reserveCompletion` refuses a
      // zero attachment for an alarm by reporting no room.
      let id = alarms.upcomingID()
      guard id != 0 else {
        // Authority and the port are still decided first, so the caller
        // learns of the limit only when it could have scheduled the wake.
        guard var none = unsafe WakeAlarms(slots: UnsafeMutableBufferPointer(start: nil, count: 0))
        else { return .limit }
        return backend.scheduleWake(
          process: process, deadline: deadline, tolerance: tolerance, port: port, key: key,
          alarms: &none, host: &host)
      }
      host.attachment = id
      let outcome = backend.scheduleWake(
        process: process, deadline: deadline, tolerance: tolerance, port: port, key: key,
        alarms: &alarms, host: &host)
      if outcome == .ok, let operation = host.reserved {
        host.reserved = nil
        unsafe space.pointee.bind(alarm: id, port: host.retained, operation: operation)
      }
      return outcome
    }
    host.finish(keepingPort: outcome == .ok)
    return Self.outcome(outcome)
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
