import TarwinKernelCalls
import TarwinSync

extension KernelTaskContext: ThreadControlContext where M: ThreadControlMachine {
  public mutating func yieldNow() { machine.yield() }

  /// Sleep until the monotonic clock reaches `deadline`. The thread is
  /// queued in the address wait table under a key of its own, so the
  /// kernel's timer and a stop end it the way they end `Sync.wait`
  /// (`KernelObjectSpace.expire`, `interrupt`). False when it was cancelled.
  /// A deadline that has passed returns at once.
  // Invariant: `tasks` is the pinned task space the initializer was
  // promised; its object space and that space's wait tables outlive it.
  public mutating func sleep(until deadline: UInt64) -> Bool {
    let machine = self.machine
    let space = unsafe tasks.pointee.space
    let armed = machine.critical {
      unsafe space.pointee.addressWaits.pointee.armSleep(
        slot: machine.threadSlot, deadline: deadline, now: { machine.monotonic() },
        change: {
          if case .block(let ticket, _, _) = $0 { unsafe space.pointee.blocked(ticket) }
          machine.schedule($0, deadline: deadline)
        })
    }
    switch armed {
    case .timeout: return true
    case .blocked(let ticket): return machine.park(ticket) != .cancelled
    // The slot is no thread's, or its thread is already queued: the
    // composition gave the call a slot that is not the caller's.
    case .invalidArgument, .badState, .fault: return false
    }
  }

  public func tlsBase() -> UInt64 { machine.threadPointer }

  /// A value the register cannot carry back to user mode (outside the user
  /// range and not zero) is refused and the register is left as it was.
  public mutating func replaceTlsBase(_ base: UInt64) -> Bool {
    guard base == 0 || machine.userRange.contains(base) else { return false }
    machine.setThreadPointer(base)
    return true
  }

  public mutating func setTlsBase(_ base: UInt64) { _ = replaceTlsBase(base) }
}
