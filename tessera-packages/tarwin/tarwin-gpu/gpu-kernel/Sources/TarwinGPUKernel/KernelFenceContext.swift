import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinGPU
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall

@_semantics("tarwin.context.any")
private func failure(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 5)) }

/// The fence pool's machine over the native kernel (Tarwin §22.2, §22.4): a
/// fence wait is a sleep in the object space's address wait table that only
/// its ticket ends, so the scheduler sees it as it sees `Thread.sleep`, and
/// a thread told to stop while it waits leaves the wait with `Cancelled`.
@safe
struct KernelFenceMachine<M: FenceCallMachine>: FenceMachine {
  let space: UnsafePointer<KernelFenceSpace>
  let machine: M
  /// The calling thread's call context; nil on the paths that are not a
  /// thread's fence call (destruction, revocation, reclamation), which never
  /// block.
  let calls: KernelCallContext<M>?

  // Invariant: `space` is the kernel's pinned fence space, alive for as long
  // as any call runs.
  @_semantics("tarwin.context.any")
  init(space: UnsafePointer<KernelFenceSpace>, machine: M, calls: KernelCallContext<M>? = nil) {
    unsafe self.space = space
    self.machine = machine
    self.calls = calls
  }
  // Invariant: The fence space is never copied or moved (it is noncopyable,
  // holds atomics, and its initializer's contract pins it), so a borrow of
  // it is passed as the address of its storage. The value made here does
  // not outlive the call that borrowed the space.
  @_semantics("tarwin.context.any")
  init(space: borrowing KernelFenceSpace, machine: M) {
    unsafe self.space = withUnsafePointer(to: space) { unsafe $0 }
    self.machine = machine
    self.calls = nil
  }

  var threadSlot: Int { machine.threadSlot }
  var waitPriority: UInt32 { machine.waitPriority }
  func critical<R>(_ body: () -> R) -> R { machine.critical(body) }

  // Invariant: The object space is the pinned one the fence space was made
  // over.
  func withHandleEpoch<R: ~Copyable>(_ body: () -> R) -> R {
    unsafe space.pointee.objects.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot, body)
  }

  /// Under the fence's lock: queue the calling thread's sleep. A thread that
  /// cannot be queued has no ticket, and `park` then ends its wait.
  // Invariant: The wait table is the object space's pinned storage.
  func blocked(thread slot: Int) {
    var ticket: SleepTicket? = nil
    if let calls {
      let armed = unsafe calls.space.pointee.addressWaits.pointee.armSleep(
        slot: slot, deadline: .max, now: { machine.monotonic() },
        change: { calls.change($0, deadline: .max) })
      if case .blocked(let made) = armed { ticket = made }
    }
    unsafe space.pointee.setTicket(ticket, thread: slot)
  }

  /// Under the fence's lock: end the sleep of the thread in `slot`. A sleep
  /// that already ended (its thread was interrupted) is left alone.
  // Invariant: As for `blocked`.
  func ready(thread slot: Int) {
    guard let ticket = unsafe space.pointee.ticket(thread: slot) else { return }
    _ = unsafe space.pointee.objects.pointee.addressWaits.pointee.finish(
      ticket, reason: .woken, change: { machine.schedule($0, deadline: .max) })
  }

  // Invariant: `space` is the pinned fence space; `index` is the pool's.
  func donate(fence koid: UInt64, index: Int, priority: UInt32) {
    machine.donate(fence: koid, group: unsafe space.pointee.group(of: index), priority: priority)
  }

  func signaled(fence koid: UInt64, value: UInt64) {
    machine.fenceSignaled(fence: koid, value: value)
  }

  /// Sleep until the ticket ends. An end that is not the fence's (the thread
  /// must stop, or it was never queued) cancels the wait in the pool, so the
  /// call answers `Cancelled` unless a signal won the race.
  // Invariant: `space` is the pinned fence space.
  func park(thread slot: Int) {
    if let calls, let ticket = unsafe space.pointee.ticket(thread: slot) {
      if case .woken = calls.park(ticket) { return }
    }
    _ = unsafe space.pointee.fences.cancel(thread: slot, machine: self)
  }

  // Invariant: The header's last reference was just released by the pool.
  func retire(_ header: UnsafePointer<ObjectHeader>) {
    if unsafe space.pointee.destroy(header, machine: machine) { return }
    unsafe machine.destroy(header)
  }
}

/// The kernel's context for the fence calls of one thread: the native call
/// context of its process and the kernel's fence space. A kernel registers
/// the provider over it:
///
///     FenceCalls(fences)
///
/// and routes a `Fence` from its `CallMachine.destroy` to
/// `KernelFenceSpace.destroy`, and a group's teardown to
/// `KernelFenceSpace.revoke(group:)`.
@safe
public struct KernelGpuFenceContext<M: FenceCallMachine> {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelFenceSpace>

  /// `space` is pinned kernel storage that outlives the call, built over
  /// the object space `calls` uses.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(calls: KernelCallContext<M>, space: UnsafePointer<KernelFenceSpace>) {
    self.calls = calls
    unsafe self.space = space
  }

  // Invariant: `space` is the pinned storage the initializer was promised,
  // and the adapter does not outlive this call.
  @_semantics("tarwin.context.any")
  private func adapter() -> KernelFenceMachine<M> {
    unsafe KernelFenceMachine(space: space, machine: calls.machine, calls: calls)
  }

  /// Make a fence for the driver that holds a device slot (Tarwin §22.2;
  /// DeviceKit's `Fence.create(initial)`) and install its handle in the
  /// caller's table. `slot` names the caller's `DeviceSlot` with `MANAGE`;
  /// `memory` names, with `READ` and `WRITE`, the Memory object whose word
  /// at `offset` is the timeline value CPUs and the device read. The word is
  /// pinned for the life of the fence and holds `initial` before the handle
  /// exists. Returns the new name, or: 1 the offset is not a multiple of
  /// eight or the Memory owner refuses it, 2 a name is invalid, 3 a name is
  /// of the wrong type, 4 a right is missing or the slot is another
  /// process's, 22 the slot cannot take fences now, 30 no fence or handle is
  /// free, 70 the slot's lease is revoked or its device gone.
  // Invariant: `space` and the process state are the pinned storage the
  // initializers were promised. Each pinned header is referenced for its
  // body; a fresh fence is the caller's alone until its handle is installed.
  public mutating func createFence(slot: UInt64, memory: UInt64, offset: UInt64, initial: UInt64)
    -> CallResult {
    guard offset & 7 == 0 else { return failure(1) }
    let space = unsafe self.space
    let machine = calls.machine
    let process = unsafe calls.process.pointee.koid
    let job = unsafe calls.process.pointee.job
    let fenceMachine = adapter()
    unsafe space.pointee.reclaim(machine: machine)

    var owner = -1
    var group: UInt64 = 0
    let admitted = unsafe calls.resolve(slot, kind: TarwinKind.deviceSlot, need: TarwinRights.manage) {
      header in
      guard let index = unsafe space.pointee.owner(of: header),
        let lease = unsafe space.pointee.devices.pointee.withSlot(
          header, { lease, _, _, _, _ in lease })
      else { return failure(70) }
      guard lease.process == process else { return failure(4) }
      guard unsafe space.pointee.admit(owner: index, lease: lease, machine: fenceMachine) else {
        return failure(22)
      }
      owner = index
      group = lease.group
      return CallResult()
    }
    guard admitted.status == 0 else { return admitted }

    var header: UnsafePointer<ObjectHeader>? = nil
    let made = unsafe calls.resolve(
      memory, kind: TarwinKind.memory, need: TarwinRights.read | TarwinRights.write
    ) { object in
      let word: UnsafeMutablePointer<Atomic<UInt64>>
      let pin: UInt64
      switch unsafe machine.pinFenceWord(memory: object, offset: offset) {
      case .refused(let code): return failure(code)
      case .pinned(let mapped, let token):
        unsafe word = mapped
        pin = token
      }
      func create() -> UnsafePointer<ObjectHeader>? {
        unsafe space.pointee.fences.create(
          owner: owner, job: job, rights: KernelFenceSpace.fenceRights, word: word,
          initialValue: initial, machine: fenceMachine)
      }
      var fence = unsafe create()
      if unsafe fence == nil {
        // The pool may only be waiting for readers to leave: one call
        // starts a grace period, the next ends it.
        unsafe space.pointee.reclaim(machine: machine)
        unsafe space.pointee.reclaim(machine: machine)
        unsafe fence = create()
      }
      guard let fence = unsafe fence, let index = unsafe space.pointee.fences.index(of: fence)
      else {
        machine.unpinFenceWord(pin)
        // A revocation that ran since the slot was admitted closed it.
        return unsafe space.pointee.admits(owner: owner) ? failure(30) : failure(70)
      }
      unsafe space.pointee.record(pin: pin, group: group, fence: index)
      unsafe header = fence
      return CallResult()
    }
    guard made.status == 0, let header = unsafe header else { return made }
    return calls.withWriter { table, lifecycle -> CallResult in
      let result: CallResult
      switch unsafe table.install(header, rights: KernelFenceSpace.fenceRights) {
      case .installed(let name): result = CallResult(first: name)
      case .limit: result = failure(30)
      case .invalidHandle: result = failure(2)
      case .accessDenied: result = failure(4)
      }
      // The creator's reference ends here: the handle keeps the fence, and
      // a fence that got no handle is destroyed.
      if unsafe header.pointee.release() == .destroy { unsafe lifecycle.retire(header) }
      return result
    }
  }

  /// The calling thread starts (`register`) or stops handling completions
  /// for the device behind a slot its process holds (Tarwin §22.4): while it
  /// is registered, a wait on any fence made for that device lends it the
  /// waiter's QoS. `slot` names the caller's `DeviceSlot` with `MANAGE`.
  /// Returns: 2 the name is invalid, 3 it is of the wrong type, 4 the right
  /// is missing or the slot is another process's, 22 the thread handles
  /// another device's completions, 30 the device has no room for one more
  /// thread, 70 the slot's lease is revoked or its device gone. Stopping
  /// needs no live lease, so a driver leaves a removed device cleanly; it
  /// ends the thread's registration whichever device it was for.
  // Invariant: `space` is the pinned storage the initializer was promised;
  // the slot's header is referenced for the body.
  public mutating func setCompletionThread(slot: UInt64, register: Bool) -> CallResult {
    let space = unsafe self.space
    let machine = calls.machine
    let process = unsafe calls.process.pointee.koid
    var group: UInt64 = 0
    let found = unsafe calls.resolve(slot, kind: TarwinKind.deviceSlot, need: TarwinRights.manage) {
      header in
      guard
        let lease = unsafe space.pointee.devices.pointee.withSlot(
          header, { lease, _, _, _, _ in lease })
      else { return register ? failure(70) : CallResult() }
      guard lease.process == process else { return failure(4) }
      group = lease.group
      return CallResult()
    }
    guard found.status == 0 else { return found }
    // Stopping names the thread and not the group, so it works on a slot
    // whose lease is gone.
    let code = machine.completionThread(group: group, register: register)
    return code == 0 ? CallResult() : failure(code)
  }
}

extension KernelGpuFenceContext: FenceCallContext {
  /// `Fence.wait` and `Fence.signal` of the calling thread (Tarwin §22.2).
  // Invariant: The read view is the calling process's own, whose table
  // outlives every call of its threads.
  public mutating func fenceCall(wait: Bool, name: UInt64, value: UInt64) -> CallResult {
    unsafe space.pointee.reclaim(machine: calls.machine)
    var view: HandleReadView? = nil
    calls.withRead { reader, _ in view = reader }
    guard let view else { return failure(2) }
    var inner = unsafe KernelFenceContext(
      fences: space.pointee.fences, table: view, machine: adapter())
    return inner.fenceCall(wait: wait, name: name, value: value)
  }
}

/// `Fence.create` and `DeviceSlot.setCompletionThread` of the calling thread
/// (decision GP-060). A kernel registers `FenceDriverCalls(fences)` beside
/// `FenceCalls(fences)`.
extension KernelGpuFenceContext: FenceDriverCallContext {}
