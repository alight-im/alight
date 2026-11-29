import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSync
import TarwinSyscall

/// SignalPorts over the kernel's shared port registry. The kernel lock
/// serializes timer fire/cancel with port mutation, so pinning is a plain
/// dictionary lookup; waiter wakeups reuse the object-wait queue at the port
/// key (frame = port koid, offset 4), exactly like port completion posts.
struct KernelSignalPorts: SignalPorts {
  let state: KernelState

  mutating func withPort<R>(_ id: UInt64, _ body: (inout CompletionPort) -> R) -> R? {
    guard let object = state.portObjects[id] else { return nil }
    var notifications = KernelPortNotifications(state: state)
    return object.pointee.withQueue(notify: { notifications.portEvent($0) }) { queue in
      body(&queue)
    }
  }

  mutating func wake(port: UInt64, count: Int) {
    _ = state.objectWaits.pointee.wake(WaitAddress(frame: port, offset: 4), count: UInt32(count)) {
      state.changed($0)
    }
  }
}

extension CallContext: TimerCaller {
  typealias Ports = KernelSignalPorts
  /// Mint the timer object and register it in the shared table while the
  /// registry and handle-table locks are held, mirroring port creation. The
  /// clock is a decision record keyed by koid; in the hosted harness
  /// Monotonic and Boottime never diverge (there is no suspend), so one fire
  /// clock serves both honestly.
  func withNewTimer(
    clock: UInt64,
    _ body: (UnsafePointer<ObjectHeader>, inout TimerTable, inout HandleTable) -> CallResult
  ) -> CallResult {
    guard let header = newHeader(kind: TarwinKind.timer, rights: TarwinRights.defaultCreated) else {
      return failure(33)
    }
    state.timerClocks[header.pointee.koid] = clock
    let result = process.withHandlesWriter { table in
      body(UnsafePointer(header), &state.timerTable.pointee, &table)
    }
    if result.status != 0 {
      state.timerClocks.removeValue(forKey: header.pointee.koid)
      state.timerTable.pointee.free(header.pointee.koid)
    }
    dropCreator(header)
    return result
  }

  func withTimers<R>(
    _ body: (UInt64, borrowing HandleTable, inout TimerTable, inout Ports, UInt64) -> R
  ) -> R {
    process.withHandlesWriter { table in
      var ports = KernelSignalPorts(state: state)
      return body(
        process.processHeader.pointee.koid, table, &state.timerTable.pointee, &ports,
        state.now().monotonic)
    }
  }

  /// tessera.power.wake intersected with the job ceiling. The hosted harness
  /// has no job ceiling narrowing yet, so the process grant record is the
  /// whole truth here.
  var wakeEntitled: Bool { process.hasPowerWakeGrant }
}
