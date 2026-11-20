public enum JobThreadLocation: UInt8, Equatable, Sendable {
  case outsideKernel
  case insideKernel
  case stoppedAtUserReturn
}

public struct JobFreezeSlot {
  fileprivate var thread: UInt64 = 0
  fileprivate var job: UInt64 = 0
  fileprivate var location: JobThreadLocation = .outsideKernel

  public init() {}
}

public enum UserReturnResult: Equatable, Sendable {
  case invalid
  case resumed
  case stoppedByFreeze
}

/// Per-thread realization of Job.freeze's stop-at-user-return rule. The
/// scheduler must never select stoppedAtUserReturn; thaw releases exactly
/// those threads whose whole job ancestry is no longer frozen.
public struct JobFreezeController: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<JobFreezeSlot>

  @unsafe public init(storage: UnsafeMutableBufferPointer<JobFreezeSlot>) {
    slots = storage
    for i in slots.indices { slots[i] = JobFreezeSlot() }
  }

  private func index(of thread: UInt64) -> Int? {
    guard thread != 0 else { return nil }
    for i in slots.indices where slots[i].thread == thread { return i }
    return nil
  }

  public func location(of thread: UInt64) -> JobThreadLocation? {
    guard let i = index(of: thread) else { return nil }
    return slots[i].location
  }

  /// New threads start outside the kernel. Their first entry is also gated
  /// by returnToUser, so freezing a job before Thread.start confers no way
  /// for the thread to reach user space.
  public mutating func addThread(_ thread: UInt64, to job: UInt64, in table: borrowing JobTable) -> Bool {
    guard thread != 0, table.contains(job), index(of: thread) == nil else { return false }
    for i in slots.indices where slots[i].thread == 0 {
      slots[i].thread = thread
      slots[i].job = job
      slots[i].location = .outsideKernel
      return true
    }
    return false
  }

  public mutating func removeThread(_ thread: UInt64) -> Bool {
    guard let i = index(of: thread) else { return false }
    slots[i] = JobFreezeSlot()
    return true
  }

  @discardableResult
  public mutating func freeze(_ job: UInt64, in table: inout JobTable) -> Bool {
    table.freeze(job)
  }

  /// Release only threads that were stopped by the freeze. Threads in jobs
  /// still frozen through another ancestor remain stopped.
  public mutating func thaw(_ job: UInt64, in table: inout JobTable) -> UInt32? {
    guard table.thaw(job) else { return nil }
    var released: UInt32 = 0
    for i in slots.indices {
      guard slots[i].thread != 0, slots[i].location == .stoppedAtUserReturn,
        !table.isFrozen(slots[i].job)
      else { continue }
      slots[i].location = .outsideKernel
      released = released == .max ? .max : released + 1
    }
    return released
  }

  public mutating func enterKernel(_ thread: UInt64, in table: borrowing JobTable) -> Bool {
    guard let i = index(of: thread), table.contains(slots[i].job),
      slots[i].location == .outsideKernel
    else { return false }
    slots[i].location = .insideKernel
    return true
  }

  /// The architecture performs this immediately before restoring user state.
  /// A frozen thread is left in the kernel-controlled stopped state; it does
  /// not execute one more user instruction and cannot be selected for CPU.
  @discardableResult
  public mutating func returnToUser(_ thread: UInt64, in table: borrowing JobTable) -> UserReturnResult {
    guard let i = index(of: thread), table.contains(slots[i].job),
      slots[i].location != .stoppedAtUserReturn
    else { return .invalid }
    if table.isFrozen(slots[i].job) {
      slots[i].location = .stoppedAtUserReturn
      return .stoppedByFreeze
    }
    slots[i].location = .outsideKernel
    return .resumed
  }
}
