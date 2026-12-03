import TarwinABI
import TarwinBlock
import TarwinBlockWire
import TarwinFsWire
import TarwinObserve
import TarwinPower
import TRFS
import TarwinProbe
import TarwinSched
import TarwinSyscall
import TarwinTrace

// The kernel packages raise their events through hook sites that depend on
// neither tracing nor probes (`SchedulerMachine.schedulerEvent`, the
// system-call dispatch's `observer:` argument, the block
// queue's and the file-system ring session's `events:` arguments, the power
// state log). These adapters are what a
// kernel composition puts behind those sites.

extension KernelObserver {
  /// Behind `SchedulerMachine.schedulerEvent`. A context switch and a
  /// wake-up reach the trace ring of the CPU the scheduler names and the
  /// scheduler probes; a migration reaches the probes, on its destination.
  /// The scheduler does not identify a waker, so wake-ups carry none.
  @inlinable @inline(__always)
  public borrowing func schedulerEvent(_ event: SchedulerEvent) {
    switch event {
    case .contextSwitch(let cpu, let from, _, let to, _, let at):
      contextSwitch(cpu: cpu, previous: from, next: to, at: at)
    case .wakeUp(let cpu, let thread, let at):
      wakeUp(cpu: cpu, thread: thread, waker: 0, at: at)
    case .migration(let thread, let from, let to, _):
      migration(thread: thread, from: from, to: to)
    }
  }

  /// Behind a block queue's `events:` argument. `device` is the stable
  /// identity of the device the queue belongs to and `cpu` the CPU the queue
  /// operation runs on.
  @inlinable @inline(__always)
  public borrowing func blockEvent(_ event: BlockEvent, device: UInt64, cpu: UInt64) {
    switch event {
    case .request(let ticket, _, _):
      blockRequest(
        cpu: cpu, device: device, request: ticket.id,
        operation: KernelBlockOperation(ticket.command.op),
        firstBlock: ticket.command.lba, blockCount: ticket.command.blocks,
        quality: UInt64(ticket.command.qos.rawValue))
    case .completion(let ticket, _, _, let status):
      blockCompletion(
        cpu: cpu, device: device, request: ticket.id,
        operation: KernelBlockOperation(ticket.command.op),
        firstBlock: ticket.command.lba, blockCount: ticket.command.blocks,
        quality: UInt64(ticket.command.qos.rawValue), status: UInt64(status.rawValue))
    }
  }

  /// Behind a file-system ring session's `events:` argument: a request that
  /// reached the volume's server and a completion that was accepted. `cpu`
  /// is the CPU the session operation runs on. The probe sees the volume,
  /// the node, the request identifier, the operation and, at completion, the
  /// server's status.
  @inlinable @inline(__always)
  public borrowing func fileEvent(_ event: FsEvent, cpu: UInt64) {
    switch event {
    case .request(let volume, _, let record):
      fileRequest(
        cpu: cpu, volume: volume, node: record.node, request: record.id,
        operation: UInt64(record.op.rawValue))
    case .completion(let volume, _, let record, let status, _):
      fileCompletion(
        cpu: cpu, volume: volume, node: record.node, request: record.id,
        operation: UInt64(record.op.rawValue), status: UInt64(status.rawValue))
    }
  }

  /// A system power state change, on the CPU that carried it out. The trace
  /// record's previous word is the state left; its next word is the state
  /// entered in bits 0 to 7, the standby phase in bits 8 to 15 and the cause
  /// in bits 16 to 23 (`PowerTraceWords`).
  @inlinable @inline(__always)
  public borrowing func powerEvent(_ event: PowerStateEvent, cpu: UInt64) {
    let words = PowerTraceWords(event)
    powerState(cpu: cpu, domain: 0, previous: words.previous, next: words.next)
  }
}

extension KernelBlockOperation {
  /// The trace name of a block operation.
  @inlinable
  public init(_ operation: BlockOp) {
    switch operation {
    case .read: self = .read
    case .write: self = .write
    case .flush: self = .flush
    case .fua: self = .forcedWrite
    case .discard: self = .discard
    case .zero: self = .writeZeroes
    case .zone: self = .zone
    case .atomic: self = .atomicWrite
    }
  }
}

/// The two words a system power state change occupies in a kernel power
/// trace record, and the reading of them back.
public struct PowerTraceWords: Equatable, Sendable {
  public let previous: UInt32
  public let next: UInt32

  @inlinable
  public init(_ event: PowerStateEvent) {
    previous = UInt32(event.from.rawValue)
    next =
      UInt32(event.to.rawValue) | UInt32(event.phase.rawValue) << 8
      | UInt32(event.cause.rawValue) << 16
  }

  /// The change a system power record describes; nil when the words are not
  /// one. `boot` is the Boot-clock instant the reader attributes to it.
  public static func event(previous: UInt32, next: UInt32, boot: UInt64) -> PowerStateEvent? {
    guard previous >> 8 == 0, next >> 24 == 0,
      let from = SystemPowerState(rawValue: UInt8(truncatingIfNeeded: previous)),
      let to = SystemPowerState(rawValue: UInt8(truncatingIfNeeded: next)),
      let phase = StandbyPhase(rawValue: UInt8(truncatingIfNeeded: next >> 8)),
      let cause = PowerStateCause(rawValue: UInt8(truncatingIfNeeded: next >> 16))
    else { return nil }
    return PowerStateEvent(boot: boot, from: from, to: to, phase: phase, cause: cause)
  }
}

/// Behind the system-call dispatch's `observer:` argument
/// (`dispatchArm64EL0`, `dispatchX64Syscall`, `dispatchRv64EL0`,
/// `dispatchCall`): entry and exit of the calling thread's call reach the
/// trace ring of its CPU and the probes attached to system-call entry and
/// exit. The trap path makes one per trap, naming the CPU it runs on and the
/// thread that trapped; a call that parks may exit on another CPU, so `cpu`
/// can be set again before the handler returns.
///
/// A probe reads six argument words whatever the call takes: the gathered
/// words in the call's logical order, then zero.
public struct KernelCallObserver<Platform: KernelObserverPlatform>: CallObserver {
  @usableFromInline let observer: UnsafePointer<KernelObserver<Platform>>
  public var cpu: UInt64
  public let thread: UInt64

  /// `observer` is the kernel's observer in its pinned storage, alive for as
  /// long as any trap can run.
  @inlinable
  public init(observer: UnsafePointer<KernelObserver<Platform>>, cpu: UInt64, thread: UInt64) {
    self.observer = observer
    self.cpu = cpu
    self.thread = thread
  }

  /// The number a call is reported under. A value in the number register
  /// that no train's index can hold is refused by the dispatcher and reported
  /// as zero, the number that is never assigned.
  @inlinable @inline(__always)
  static func traced(_ number: UInt64) -> UInt32 {
    number < UInt64(KernelEvent.callNumberLimit) ? UInt32(truncatingIfNeeded: number) : 0
  }

  @inlinable @inline(__always)
  public mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {
    observer.pointee.systemCallEntry(cpu: cpu, thread: thread, number: Self.traced(number)) {
      $0 < UInt64(words.count) ? words[Int($0)] : 0
    }
  }

  @inlinable @inline(__always)
  public mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
  ) {
    observer.pointee.systemCallExit(
      cpu: cpu, thread: thread, number: Self.traced(number),
      argument: { $0 < UInt64(words.count) ? words[Int($0)] : 0 },
      status: result.status, detail: result.detail,
      first: result.first, second: result.second)
  }
}
