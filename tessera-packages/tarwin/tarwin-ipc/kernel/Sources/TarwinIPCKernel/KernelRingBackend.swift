import TarwinIPC
import TarwinIPCObservers
import TarwinObject

/// The native kernel's production ring backend composition for the objects
/// IPC itself owns (Tarwin §10.5 rule 2): signal waits are observers of
/// `KernelObserverSpace` and timers are armings of `KernelTimerSpace`, with
/// the lock-order and busy-turn rules of `KernelRingSignals` and
/// `KernelRingTimers`. Channel operations, namespace-one asynchronous calls
/// and port notifications remain the composition's injected owners: IPC must
/// not depend on file, network, stream, GPU or scheduler policy packages.
/// Unlike `SignalTimerRingBackend`, whose owner is an already-resolved
/// portable registry and timer table, this backend performs the native
/// handle-to-object resolution and nonblocking observer/shard acquisition of
/// the kernel spaces under the turn's locked handle table.
///
/// A machine makes one value for a ring turn. The observer and timer spaces
/// are pinned kernel storage that outlive the turn; like the machine's other
/// ring backends, this value is a copyable arrangement of pointers and owner
/// values rather than owner of object state. The timer machine is the one the
/// port notifications already carry, so one backend cannot schedule timer
/// work and port wakeups through two different machine contexts. Registration
/// and object resolution still happen against the submitting process's handle
/// table exactly as the two object backends specify.
@safe
public struct KernelObjectRingBackend<
  Machine: TimerCallMachine,
  Channels: PortRingChannelBackend,
  Calls: PortRingAsyncCallBackend
>: PortRingBackend, PortNotifications {
  private let observers: UnsafePointer<KernelObserverSpace>
  private let timers: UnsafePointer<KernelTimerSpace>
  public var channels: Channels
  public var calls: Calls
  private var notifications: KernelPortNotifications<Machine>

  /// `observers` and `timers` are the kernel's pinned spaces, alive for
  /// every turn that can use this backend.
  // Invariant: the caller's pinning promise above is taken once; each object
  // backend uses the object space of the pinned space it is given.
  public init(
    observers: UnsafePointer<KernelObserverSpace>, timers: UnsafePointer<KernelTimerSpace>,
    channels: Channels, calls: Calls,
    notifications: KernelPortNotifications<Machine>
  ) {
    unsafe self.observers = observers
    unsafe self.timers = timers
    self.channels = channels
    self.calls = calls
    self.notifications = notifications
  }

  // Invariant: `table` is locked and keeps the object alive for the whole
  // lookup, exactly as in `KernelRingSignals.waitSignal`.
  @_semantics("tarwin.context.any")
  public mutating func waitSignal(
    process: UInt64, object: UInt64, mask: UInt32, mode: SignalWaitMode,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> SignalRingArmResult {
    unsafe KernelRingSignals(observers: observers).waitSignal(
      process: process, object: object, mask: mask, mode: mode, key: key,
      table: table, at: now, port: port, queue: &queue)
  }

  // Invariant: as for `KernelRingTimers.setTimer`; shard and observer-list
  // locks are only tried, so a contended turn remains retryable rather than
  // sleeping under the port lock.
  @_semantics("tarwin.context.any")
  public mutating func setTimer(
    process: UInt64, object: UInt64, first: UInt64, period: UInt64, slack: UInt64,
    wake: Bool, key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> TimerArmResult {
    unsafe KernelRingTimers(timers: timers, machine: notifications.machine).setTimer(
      process: process, object: object, first: first, period: period, slack: slack,
      wake: wake, key: key, table: table, at: now, port: port, queue: &queue)
  }

  public mutating func writeChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    channels.writeChannel(
      process: process, object: object, message: message, key: key, table: &table, at: now)
  }

  public mutating func readChannel(
    process: UInt64, object: UInt64, message: ChannelMessageSubmission,
    key: UInt64, table: inout HandleTable, at now: UInt64
  ) -> RingOperationOutcome {
    channels.readChannel(
      process: process, object: object, message: message, key: key, table: &table, at: now)
  }

  public mutating func callChannel(
    process: UInt64, object: UInt64, parameterBlock: UInt64, deadline: UInt64,
    key: UInt64, table: inout HandleTable, at now: UInt64,
    port: UInt64, queue: inout CompletionPort
  ) -> RingOperationOutcome {
    channels.callChannel(
      process: process, object: object, parameterBlock: parameterBlock,
      deadline: deadline, key: key, table: &table, at: now, port: port, queue: &queue)
  }

  public mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome {
    calls.submitCall(
      process: process, call: call, table: &table, at: now, port: port, queue: &queue)
  }

  public mutating func portEvent(_ event: PortQueueEvent) {
    notifications.portEvent(event)
  }

  public mutating func wakeOne(port: UInt64) {
    notifications.wakeOne(port: port)
  }

  public mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {
    notifications.scheduleCancel(port: port, source: source, operation: operation)
  }
}
