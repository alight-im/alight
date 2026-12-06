import Synchronization
import TarwinIPC
import TarwinObject

/// What `Port.enter` established about the calling thread's position:
/// `ready` means submissions were consumed or completions were already due
/// and the call returns without sleeping, `wouldSleep` means the thread is
/// enrolled to block, and `error` carries the refusal's status code.
public enum PortEnterDecision: Equatable {
  case ready, wouldSleep
  case error(UInt32)
}

/// One deferred queue event a ring turn or port operation raises while its
/// locks are held. Events are latched and acted on after the locks are
/// dropped — readiness signals, observer rearming, peer doorbells, owed ring
/// turns and terminal ring failure — so no callback re-enters a source or a
/// port from inside the port lock.
public enum PortQueueEvent: Equatable {
  case readiness(UInt64, UInt32)
  case rearm(UInt64, PortOperation)
  case notifyPeer(UInt64, completion: Bool)
  case scheduleTurn(UInt64)
  case ringFailed(UInt64, UInt32)
}

/// Callbacks run under the port lock. Latch notifications or enqueue work;
/// do not re-enter a source or port. The submitting process below is fixed
/// at ring creation; resolve all operation handles in that process. On
/// capacity refusal, schedule another turn when backend capacity returns.
public protocol PortRingWork: PortNotifications, ~Copyable {
  mutating func capture(
    process: UInt64, port: UInt64, record: borrowing RingRecord,
    table: inout HandleTable, at now: UInt64, queue: inout CompletionPort
  ) -> Bool
}

struct OwnedPortRings: ~Copyable {
  let owner: UInt64
  private var submissions: PortSubmissions
  private var completion: RingEndpoint
  init?(process: UInt64, words: UnsafeBufferPointer<Atomic<UInt32>>) {
    guard process != 0, let reader = unsafe PortSubmissions(fresh: words),
      let writer = unsafe RingEndpoint(fresh: words, completion: true, producer: true),
      reader.isPaired(with: writer)
    else { return nil }
    owner = process
    submissions = reader
    completion = writer
  }

  /// Whether the kernel side polls these rings (section 10.5 rule 2).
  var polled: Bool { submissions.isBusy }

  /// A polled ring pair never asks the process for a notification: the
  /// dedicated CPU comes back by itself. Leaving the mode restores the
  /// idle declarations on the next turn that finds nothing to do.
  mutating func setPolled(_ value: Bool) {
    guard value != polled else { return }
    submissions.setBusy(value)
    completion.setBusy(value)
  }

  mutating func flush(
    port: UInt64, queue: inout CompletionPort, notify: (PortQueueEvent) -> Void
  ) -> UInt32 {
    var wake = false
    defer { if wake { notify(.notifyPeer(port, completion: true)) } }
    for _ in 0..<64 {
      switch queue.publishNext(to: &completion, rearm: { notify(.rearm(port, $0)) }) {
      case .transferred(let notify): wake = wake || notify
      case .wait, nil: return 0
      case .wrongSide, .invalidPeer, .exhausted: return 23
      }
    }
    if queue.available > 0 { notify(.scheduleTurn(port)) }
    switch queue.acknowledgeConsumed(
      from: &completion, armNotification: true,
      rearm: { notify(.rearm(port, $0)) })
    {
    case nil: return 0
    default: return 23
    }
  }

  mutating func turn<W: PortRingWork & ~Copyable>(
    process: UInt64, port: UInt64, queue: inout CompletionPort, table: inout HandleTable,
    deadline: UInt64, now: UInt64, work: inout W
  ) -> PortEnterDecision {
    var consumed: UInt32 = 0
    return turn(
      process: process, port: port, queue: &queue, table: &table, deadline: deadline, now: now,
      work: &work, consumed: &consumed)
  }

  mutating func turn<W: PortRingWork & ~Copyable>(
    process: UInt64, port: UInt64, queue: inout CompletionPort, table: inout HandleTable,
    deadline: UInt64, now: UInt64, work: inout W, consumed: inout UInt32
  ) -> PortEnterDecision {
    let before = flush(port: port, queue: &queue) { work.portEvent($0) }
    guard before == 0 else { return .error(before) }
    let submit = submissions.drain(budget: 64) { record in
      work.capture(
        process: process, port: port, record: record, table: &table, at: now, queue: &queue)
    }
    consumed = submit.count
    if submit.notifyPeer { work.portEvent(.notifyPeer(port, completion: false)) }
    switch submit.stop {
    case .invalidPeer, .exhausted: return .error(23)
    case .budget: work.portEvent(.scheduleTurn(port))
    case .capacity, .idle: break
    }
    let after = flush(port: port, queue: &queue) { work.portEvent($0) }
    guard after == 0 else { return .error(after) }
    if queue.readable { return .ready }
    if deadline != .max && now >= deadline { return .error(25) }
    return .wouldSleep
  }
}
