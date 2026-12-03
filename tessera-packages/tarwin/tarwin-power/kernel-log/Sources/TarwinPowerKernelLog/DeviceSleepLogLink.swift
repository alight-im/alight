// Device-power timeout reporting at the composition boundary (Tarwin
// sections 26.3 and 28.1). `DeviceSleepDriver` already knows when a manager
// answer passes its deadline; the composition supplies the `DeviceManagerLink`
// whose `unanswered` method reports that driver to DeviceKit's supervisor.
// This link wraps that composition link so the same invocation also writes
// the kernel-log event PW-069 assigns to it. Nothing allocates or sleeps, so
// the wrapper may run inside the serialized device transition.

import TarwinPower
import TarwinPowerDevices
import TarwinPowerLog
import TarwinTrace

/// The Monotonic clock a composition's device-manager link exposes for log
/// entries. It is deliberately separate from `bootNow`: device deadlines are
/// Boot-time while kernel-log records are stamped in Monotonic time.
public protocol DeviceSleepLogClock: ~Copyable {
  /// The Monotonic clock, in nanoseconds.
  mutating func monotonicNow() -> UInt64
}

/// A `DeviceManagerLink` that reports every unanswered device-power request
/// to the kernel log before forwarding it to the composition's supervisor
/// link. Pin the kernel log beside the composition and keep it there for the
/// wrapper's life. The wrapper is serialized by the device transition that
/// uses it; it adds one fixed hot-path check and, when the entry is enabled,
/// one bounded log write to the timeout path.
@safe public struct DeviceSleepLogLink<
  Link: DeviceManagerLink & DeviceSleepLogClock & ~Copyable
>: DeviceManagerLink, ~Copyable {
  /// The composition's link, unchanged except for `unanswered`.
  public var link: Link
  private let log: UnsafePointer<KernelLog>
  private let cpu: UInt64
  /// The result of the most recent timeout report. This is audit evidence;
  /// a full or busy log never weakens or delays the supervisor notification.
  public private(set) var lastUnansweredLogResult: KernelLogWriteResult?

  // Invariant: the caller of this `@unsafe` initializer keeps the `KernelLog`
  // at `log` pinned and initialized for as long as the wrapper or a value
  // containing it exists. The log is only read through that pointer; device
  // transition serialization excludes every other use of this wrapper.
  @unsafe public init(link: consuming Link, log: UnsafePointer<KernelLog>, cpu: UInt64) {
    self.link = link
    unsafe self.log = log
    self.cpu = cpu
  }

  public mutating func bootNow() -> UInt64 { link.bootNow() }

  public mutating func post(_ request: DeviceSleepRequest) -> Bool {
    link.post(request)
  }

  public mutating func nextReply(until deadline: UInt64) -> DeviceSleepReply? {
    link.nextReply(until: deadline)
  }

  /// Log the deadline expiry before telling the supervisor link. The clock
  /// is read only when the installed log list records the event, preserving
  /// the disabled-entry fast path; the forwarded notification happens whether
  /// the entry is stored, filtered or lost.
  public mutating func unanswered(_ request: DeviceSleepRequest) {
    let event = PowerLogEvent.deviceUnanswered(
      device: request.device, suspending: request.kind == .suspend)
    // Invariant: the initializer's caller keeps the pinned log alive here.
    let records = unsafe log.pointee.records(event.category, event.level)
    let now = records ? link.monotonicNow() : 0
    // Invariant: as above. `report` evaluates its clock closure only for an
    // entry it records, so the zero placeholder is never published.
    lastUnansweredLogResult = unsafe log.pointee.report(event, cpu: cpu, at: { now })
    link.unanswered(request)
  }
}
