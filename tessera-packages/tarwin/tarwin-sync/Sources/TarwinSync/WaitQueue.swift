import Synchronization

/// One scheduler-owned waiter slot. Generation prevents a stale timeout or
/// cancellation from removing a later use of the same slot.
public struct WaitQueueSleeper {
  fileprivate var thread: UInt64 = 0
  fileprivate var context: UInt64 = 0
  fileprivate var serial: UInt64 = 0
  fileprivate var queued = false
  fileprivate var next = -1
  public init() {}
}

public struct WaitTicket: Equatable, Sendable {
  public let slot: Int
  fileprivate let serial: UInt64
}

public enum WaitPrepareResult: Equatable {
  case queued(WaitTicket)
  case excluded
  case full
  case invalid
}

public struct WaitWake: Equatable, Sendable {
  public let ticket: WaitTicket
  public let thread: UInt64
  public let context: UInt64
}

/// FIFO blocking for a condition. The queue only changes a waiter from queued
/// to ready; the scheduler performs the actual state transition after return.
public struct KernelWaitQueue: ~Copyable {
  private let gate = KernelSpinLock()
  private let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  private let head: UnsafeMutablePointer<Int>
  private let tail: UnsafeMutablePointer<Int>

  public init?(
    sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>,
    head: UnsafeMutablePointer<Int>,
    tail: UnsafeMutablePointer<Int>
  ) {
    guard !sleepers.isEmpty else { return nil }
    head.pointee = -1
    tail.pointee = -1
    for i in sleepers.indices {
      sleepers[i].thread = 0
      sleepers[i].context = 0
      sleepers[i].serial = 0
      sleepers[i].queued = false
      sleepers[i].next = -1
    }
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
  }

  private func prepareLocked(thread: UInt64, context: UInt64) -> WaitTicket? {
    for i in sleepers.indices where !sleepers[i].queued {
      guard sleepers[i].serial != .max else { return nil }
      sleepers[i].serial += 1
      sleepers[i].thread = thread
      sleepers[i].context = context
      sleepers[i].queued = true
      sleepers[i].next = -1
      if tail.pointee == -1 {
        head.pointee = i
      } else {
        sleepers[tail.pointee].next = i
      }
      tail.pointee = i
      return WaitTicket(slot: i, serial: sleepers[i].serial)
    }
    return nil
  }

  public borrowing func prepare(thread: UInt64, context: UInt64) -> WaitTicket? {
    guard thread != 0 else { return nil }
    gate.lock()
    defer { gate.unlock() }
    return prepareLocked(thread: thread, context: context)
  }

  /// Queue exactly as `prepare`, but evaluate `exclude` while holding the
  /// queue lock. A completion-style producer that stores its predicate before
  /// waking the queue therefore cannot both wake this waiter and make the
  /// caller believe no waiter was queued.
  public borrowing func prepareUnless(
    thread: UInt64, context: UInt64, exclude: () -> Bool
  ) -> WaitPrepareResult {
    guard thread != 0 else { return .invalid }
    gate.lock()
    defer { gate.unlock() }
    if exclude() { return .excluded }
    guard let ticket = prepareLocked(thread: thread, context: context) else { return .full }
    return .queued(ticket)
  }

  private func unlink(_ slot: Int) -> (thread: UInt64, context: UInt64, serial: UInt64)? {
    var previous = -1
    var current = head.pointee
    while current != -1 {
      if current == slot {
        let next = sleepers[current].next
        if previous == -1 { head.pointee = next } else { sleepers[previous].next = next }
        if tail.pointee == current { tail.pointee = previous }
        let found = (sleepers[current].thread, sleepers[current].context, sleepers[current].serial)
        sleepers[current].thread = 0
        sleepers[current].context = 0
        sleepers[current].queued = false
        sleepers[current].next = -1
        return found
      }
      previous = current
      current = sleepers[current].next
    }
    return nil
  }

  public borrowing func cancel(_ ticket: WaitTicket) -> Bool {
    guard sleepers.indices.contains(ticket.slot) else { return false }
    gate.lock()
    defer { gate.unlock() }
    guard sleepers[ticket.slot].queued, sleepers[ticket.slot].serial == ticket.serial else {
      return false
    }
    return unlink(ticket.slot) != nil
  }

  /// Wake at most `count` waiters in FIFO order. `count` zero wakes nobody;
  /// use `UInt32.max` for wake-all.
  public borrowing func wake(count: UInt32, ready: (WaitWake) -> Void) -> UInt32 {
    gate.lock()
    defer { gate.unlock() }
    var woken: UInt32 = 0
    while woken < count, head.pointee != -1 {
      let slot = head.pointee
      let serial = sleepers[slot].serial
      guard let item = unlink(slot) else { break }
      woken += 1
      ready(WaitWake(
        ticket: WaitTicket(slot: slot, serial: serial), thread: item.thread, context: item.context))
    }
    return woken
  }

  public borrowing func queuedCount() -> Int {
    gate.lock()
    defer { gate.unlock() }
    var count = 0
    var current = head.pointee
    while current != -1 {
      count += 1
      current = sleepers[current].next
    }
    return count
  }
}

public struct CompletionTicket: Equatable, Sendable {
  public let ticket: WaitTicket
}

public enum CompletionWaitResult: Equatable {
  case alreadyComplete
  case queued(CompletionTicket)
  case full
  case invalid
}

/// Single-completion blocking. Completion is permanent and wakes every waiter;
/// later waiters complete immediately.
public struct KernelCompletion: ~Copyable {
  private let done = Atomic<Bool>(false)
  private let queue: KernelWaitQueue

  public init(queue: consuming KernelWaitQueue) {
    self.queue = consume queue
  }

  public borrowing func wait(thread: UInt64, context: UInt64) -> CompletionWaitResult {
    switch queue.prepareUnless(thread: thread, context: context, exclude: {
      done.load(ordering: .acquiring)
    }) {
    case .queued(let ticket): return .queued(CompletionTicket(ticket: ticket))
    case .excluded: return .alreadyComplete
    case .full: return .full
    case .invalid: return .invalid
    }
  }

  public borrowing func complete(ready: (WaitWake) -> Void) -> UInt32 {
    done.store(true, ordering: .releasing)
    return queue.wake(count: .max, ready: ready)
  }

  public borrowing func isComplete() -> Bool {
    done.load(ordering: .acquiring)
  }

  public borrowing func cancel(_ ticket: CompletionTicket) -> Bool {
    queue.cancel(ticket.ticket)
  }
}
