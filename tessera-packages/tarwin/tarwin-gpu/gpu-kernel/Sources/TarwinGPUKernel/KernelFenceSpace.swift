import Synchronization
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinGPU
import TarwinObject
import TarwinSync

/// What the Memory object owner answers when asked to pin a fence's word.
@safe
public enum FenceWordPin {
  /// The eight bytes are committed, resident and unmovable, mapped in the
  /// kernel at this address, until `unpinFenceWord` is given `pin`.
  case pinned(UnsafeMutablePointer<Atomic<UInt64>>, pin: UInt64)
  /// The word cannot back a fence; the status code creation fails with.
  case refused(UInt32)
}

/// What the fence calls need from the kernel besides the call machine: the
/// scheduler's view of the calling thread and of a driver's completion
/// threads (Tarwin §22.4), and the owner of Memory objects, which holds the
/// timeline word (Tarwin §22.2).
public protocol FenceCallMachine: CallMachine {
  /// The calling thread's effective QoS, from the scheduler.
  var waitPriority: UInt32 { get }
  /// The highest QoS among the remaining waiters of the fence with this
  /// koid, zero when none remain: the scheduler applies it to the threads
  /// the fence's driver registered for completion handling. `group` is the
  /// IOMMU group of the device the fence was made for, which is what those
  /// threads registered under (`completionThread`). Runs under the fence's
  /// lock; it must not sleep or reenter the fence space.
  /// `FenceDonation.donate` of `tarwin-gpu/gpu-donation` is this over the
  /// kernel's wait-donation graph.
  @_semantics("tarwin.context.any")
  func donate(fence koid: UInt64, group: UInt64, priority: UInt32)
  /// The calling thread starts (`register`) or stops handling completions
  /// for the device of IOMMU group `group`, whose slot its process holds:
  /// while it is registered the scheduler runs it at least at the class
  /// `donate` last reported for any fence of the group. Zero, or the status
  /// code the call fails with (30 when the group has no room for one more
  /// thread, 22 when the thread handles another group's). Stopping a thread
  /// that never started answers zero, and stopping ends the thread's
  /// registration whatever `group` says (it is zero when the slot's lease
  /// is gone). No lock of the call layer is held; it
  /// does not sleep. `FenceDonation.addWorker` and `removeWorker` are this.
  @_semantics("tarwin.context.any")
  func completionThread(group: UInt64, register: Bool) -> UInt32
  /// The device of IOMMU group `group` is being torn down after
  /// `KernelFenceSpace.revoke(group:)` has ended every wait of its fences.
  /// The machine removes the group's completion-thread registrations and
  /// their donated floors through the same scheduler composition used by
  /// `donate` and `completionThread`. No fence lock is held; it does not
  /// sleep or reenter the fence space. Tearing down a group with no
  /// registered worker is a no-op, and teardown retries after this step do
  /// not remove anything twice.
  @_semantics("tarwin.context.any")
  func fenceGroupTerminated(group: UInt64)
  /// A `Fence.signal` of the calling thread advanced the fence with this
  /// koid to `value` (Tarwin §28.2, "fence signals"): the kernel passes it
  /// to its observer, `KernelObserver.fenceSignal(cpu:fence:status:)` of
  /// `tarwin-trace/observe`, for the calling CPU's trace ring. Runs with
  /// interrupts off on the signalling CPU and no fence lock held, once per
  /// signal that succeeded; it must not sleep or reenter the fence space.
  @_semantics("tarwin.context.any") func fenceSignaled(fence koid: UInt64, value: UInt64)
  /// Pin the 64-bit word at `offset` of a Memory object for a fence's
  /// timeline value: commit its page, keep it resident and unmovable, and
  /// map it in the kernel. The caller resolved `memory` from a handle with
  /// Read and Write and holds a reference for this call only, so the pin is
  /// what keeps the page alive afterwards. `offset` is a multiple of eight.
  /// No lock of the call layer is held; this may sleep.
  func pinFenceWord(memory: UnsafePointer<ObjectHeader>, offset: UInt64) -> FenceWordPin
  /// Release a pin `pinFenceWord` returned. The fence that used it is gone
  /// or was never published, so the kernel does not write the word again.
  /// No lock of the call layer is held; it does not sleep.
  @_semantics("tarwin.context.any") func unpinFenceWord(_ pin: UInt64)
}

/// The space's record for one device slot object whose driver makes fences.
public struct FenceSlotBinding {
  // Under the gate: the lease the fences were made under, and the chain of
  // the group index.
  fileprivate var group: UInt64 = 0
  fileprivate var epoch: UInt64 = 0
  fileprivate var bound = false
  fileprivate var chain = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The space's record for one fence of the pool.
public struct FenceRecord {
  // The pin of the timeline word, zero when the fence has none. Written by
  // the creator before the fence's handle exists and read after its
  // destruction.
  fileprivate var pin: UInt64 = 0
  // The IOMMU group of the device the fence was made for. Written with the
  // pin, and read under the fence's lock once the fence has waiters.
  fileprivate var group: UInt64 = 0
  // Under the gate: the chain of destroyed fences.
  fileprivate var next = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The kernel's fences (Tarwin §22.2): the tarwin-gpu pool, joined to the
/// kernel's object space, to the device slots their drivers hold and to the
/// wait table its threads sleep in.
///
/// Nothing is allocated. A fence belongs to the device slot object its
/// driver presented at creation, and through that to the slot's lease (its
/// IOMMU group and epoch). `revoke(group:)` is what the composition's group
/// teardown calls first: it wakes every waiter of the group's fences with
/// `DeviceLost` and stops new fences. A destroyed fence keeps its pool slot
/// and its pinned word until every handle lookup that could still see its
/// header has left the object space's read epoch (`reclaim`).
///
/// The kernel's `CallMachine.destroy` routes a `Fence` to `destroy`.
///
/// Locks, outermost first: a process's handle-table lock, the gate here,
/// then the pool's own locks. The gate is never held while a fence's lock
/// is taken.
@safe
public struct KernelFenceSpace: ~Copyable, @unchecked Sendable {
  /// The rights of a new fence handle: the driver signals, waits, and
  /// exports reduced copies to its clients.
  public static var fenceRights: UInt64 {
    @_semantics("tarwin.context.any") get {
      TarwinRights.duplicate | TarwinRights.transfer | TarwinRights.signal | TarwinRights.wait
        | TarwinRights.inspect
    }
  }

  public let objects: UnsafePointer<KernelObjectSpace>
  public let devices: UnsafePointer<KernelDeviceSpace>
  public let fences: KernelFences

  private let bindings: UnsafeMutablePointer<FenceSlotBinding>
  private let groupIndex: UnsafeMutablePointer<Int>
  private let groupMask: Int
  private let records: UnsafeMutablePointer<FenceRecord>
  private let tickets: UnsafeMutablePointer<SleepTicket?>

  private let gate = KernelSpinLock()
  // Under the gate; -1 ends a chain.
  private let retiredHead = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  // Read without the gate.
  private let retired = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it. `fences` is a pool with one owner per device
  /// slot object of `devices` (`slotCount` of them); `slotBindings` has one
  /// element per device slot object, `groupIndex` a power-of-two count,
  /// `fenceRecords` one element per fence of the pool and `threadTickets`
  /// one per thread slot of the pool.
  // Invariant: The caller's promise above, taken once. Every index used
  // below is inside the counts checked here.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, devices: UnsafePointer<KernelDeviceSpace>,
    fences: KernelFences, slotBindings: UnsafeMutableBufferPointer<FenceSlotBinding>,
    groupIndex: UnsafeMutableBufferPointer<Int>,
    fenceRecords: UnsafeMutableBufferPointer<FenceRecord>,
    threadTickets: UnsafeMutableBufferPointer<SleepTicket?>
  ) {
    guard let bindings = slotBindings.baseAddress, let index = groupIndex.baseAddress,
      let records = fenceRecords.baseAddress, let tickets = threadTickets.baseAddress,
      slotBindings.count == fences.ownerCount, fenceRecords.count == fences.capacity,
      threadTickets.count == fences.threadCount,
      groupIndex.count & (groupIndex.count - 1) == 0
    else { return nil }
    unsafe self.objects = objects
    unsafe self.devices = devices
    self.fences = fences
    unsafe self.bindings = bindings
    unsafe self.groupIndex = index
    groupMask = groupIndex.count - 1
    unsafe self.records = records
    unsafe self.tickets = tickets
    unsafe slotBindings.initialize(repeating: FenceSlotBinding())
    unsafe groupIndex.initialize(repeating: -1)
    unsafe fenceRecords.initialize(repeating: FenceRecord())
    unsafe threadTickets.initialize(repeating: nil)
  }

  /// Fences that exist: created and not yet returned to the pool.
  public var fenceCount: Int {
    @_semantics("tarwin.context.any") get { fences.count }
  }
  /// Destroyed fences whose slots `reclaim` has still to return to the pool.
  public var retiredCount: Int {
    @_semantics("tarwin.context.any") get { retired.load(ordering: .acquiring) }
  }

  @_semantics("tarwin.context.any")
  private func bucket(_ group: UInt64) -> Int {
    Int(truncatingIfNeeded: (group &* 0x9e37_79b9_7f4a_7c15) >> 32) & groupMask
  }

  // Caller holds the gate. Removes `owner` from its group's chain.
  // Invariant: `owner` is below the binding count; chain links are owners.
  @_semantics("tarwin.context.any")
  private func unbind(_ owner: Int) {
    let b = unsafe bucket(bindings[owner].group)
    var at = unsafe groupIndex[b]
    if at == owner {
      unsafe groupIndex[b] = bindings[owner].chain
    } else {
      while at != -1 {
        let next = unsafe bindings[at].chain
        if next == owner {
          unsafe bindings[at].chain = bindings[owner].chain
          break
        }
        at = next
      }
    }
    unsafe bindings[owner].bound = false
    unsafe bindings[owner].chain = -1
  }

  /// The pool owner of a device slot object: its index in the device
  /// space's slot storage. Nil when the header is not such an object.
  // Invariant: The addresses are compared and subtracted, never followed.
  @_semantics("tarwin.context.any")
  func owner(of slot: UnsafePointer<ObjectHeader>) -> Int? {
    guard unsafe devices.pointee.owns(slot) else { return nil }
    let first = unsafe UInt(bitPattern: devices.pointee.header(of: 0))
    let index = Int((UInt(bitPattern: slot) - first) / UInt(MemoryLayout<ObjectHeader>.stride))
    return index < fences.ownerCount ? index : nil
  }

  /// The driver holding the device slot object `owner` under `lease` is
  /// about to make a fence. Fences a previous lease of the same slot object
  /// left behind are disconnected first. False when the slot cannot take
  /// fences now.
  // Invariant: `owner` came from `owner(of:)`.
  func admit<F: FenceMachine>(owner: Int, lease: GroupLease, machine: F) -> Bool {
    while true {
      gate.lock()
      let binding = unsafe bindings[owner]
      if binding.bound, binding.group == lease.group, binding.epoch == lease.epoch {
        gate.unlock()
        return true
      }
      if binding.bound {
        unbind(owner)
        gate.unlock()
        fences.disconnect(owner: owner, machine: machine)
        continue
      }
      // The pool refuses a slot that still has a previous holder's fences.
      guard fences.open(owner: owner, machine: machine) else {
        gate.unlock()
        return false
      }
      unsafe bindings[owner].group = lease.group
      unsafe bindings[owner].epoch = lease.epoch
      unsafe bindings[owner].bound = true
      let b = bucket(lease.group)
      unsafe bindings[owner].chain = groupIndex[b]
      unsafe groupIndex[b] = owner
      gate.unlock()
      return true
    }
  }

  /// Whether the slot object `owner` still makes fences under a lease.
  // Invariant: `owner` came from `owner(of:)`.
  @_semantics("tarwin.context.any")
  func admits(owner: Int) -> Bool {
    gate.lock()
    defer { gate.unlock() }
    return unsafe bindings[owner].bound
  }

  // Invariant: `index` is a fence the caller just created and alone knows.
  @_semantics("tarwin.context.any")
  func record(pin: UInt64, group: UInt64, fence index: Int) {
    unsafe records[index].pin = pin
    unsafe records[index].group = group
  }

  /// The IOMMU group of the device the fence at `index` was made for.
  // Invariant: `index` is the pool's own index of a fence it holds locked.
  @_semantics("tarwin.context.any")
  func group(of index: Int) -> UInt64 { unsafe records[index].group }

  /// The device group `group` is being torn down (Tarwin §19.6 step 1: the
  /// composition's `GroupTeardown.maskInterrupts` calls this before it
  /// reports the step done): every fence made under its lease wakes its
  /// waiters with `DeviceLost` and refuses later calls, and the slot makes
  /// no more fences. Only after the last disconnect of the group has run its
  /// zero donation does this call `machine.fenceGroupTerminated`, so the
  /// machine cannot retire completion workers ahead of the waits and floor
  /// donations those workers depended on. Finding the slot is one index
  /// chain; the rest is one step per fence of that slot. It may run under
  /// the device space's lock (a hot-unplug commits there); it takes no
  /// handle-table lock.
  // Invariant: The gate makes every index chain stable; pool indices are
  // used only while their records belong to the pool.
  public func revoke<M: FenceCallMachine>(group: UInt64, machine: M) {
    while true {
      gate.lock()
      var owner = unsafe groupIndex[bucket(group)]
      while owner != -1, unsafe bindings[owner].group != group {
        owner = unsafe bindings[owner].chain
      }
      if owner != -1 { unbind(owner) }
      gate.unlock()
      guard owner != -1 else {
        machine.fenceGroupTerminated(group: group)
        return
      }
      fences.disconnect(owner: owner, machine: KernelFenceMachine(space: self, machine: machine))
    }
  }

  /// The last reference to `header` has gone (the kernel's
  /// `CallMachine.destroy`). True when it was one of the space's fences.
  /// Constant work; it takes the fence's lock and the gate, so it may run
  /// under a handle-table lock and never under a fence's.
  // Invariant: The address is located in the pool, never followed here.
  @_semantics("tarwin.context.any")
  public func destroy<M: FenceCallMachine>(_ header: UnsafePointer<ObjectHeader>, machine: M)
    -> Bool {
    guard let index = unsafe fences.index(of: header) else { return false }
    guard
      unsafe fences.destroyed(header, machine: KernelFenceMachine(space: self, machine: machine))
    else { return true }
    gate.lock()
    unsafe records[index].next = retiredHead.load(ordering: .relaxed)
    retiredHead.store(index, ordering: .relaxed)
    gate.unlock()
    retired.wrappingAdd(1, ordering: .relaxed)
    return true
  }

  /// Drive the read epoch: return the destroyed fences whose readers have
  /// all left to the pool and their words to the Memory owner, then start a
  /// grace period for the fences destroyed since. One step per fence
  /// returned; call it from a timer tick or an idle CPU while
  /// `retiredCount` is nonzero. Returns the number of fences returned.
  // Invariant: `objects` is the pinned object space the initializer was
  // promised; chain links are fence indices.
  @discardableResult
  public func reclaim<M: FenceCallMachine>(machine: M) -> Int {
    guard retired.load(ordering: .acquiring) != 0 else { return 0 }
    var batch = -1
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      batch = graceHead.load(ordering: .relaxed)
      graceHead.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
    }
    if graceTicket.load(ordering: .relaxed) == 0, retiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
    }
    gate.unlock()
    var freed = 0
    let adapter = KernelFenceMachine(space: self, machine: machine)
    while batch != -1 {
      let next = unsafe records[batch].next
      let pin = unsafe records[batch].pin
      unsafe records[batch].pin = 0
      unsafe records[batch].next = -1
      _ = unsafe fences.recycle(fences.header(at: batch), machine: adapter)
      if pin != 0 { machine.unpinFenceWord(pin) }
      freed += 1
      batch = next
    }
    if freed != 0 { retired.wrappingSubtract(freed, ordering: .relaxed) }
    return freed
  }

  // The sleep of the thread in `slot`. Written by that thread and read by
  // its waker, both under the lock of the fence the thread waits on.
  // Invariant: `slot` is a thread slot of the pool.
  @_semantics("tarwin.context.any")
  func setTicket(_ ticket: SleepTicket?, thread slot: Int) { unsafe tickets[slot] = ticket }
  // Invariant: `slot` is a thread slot of the pool.
  @_semantics("tarwin.context.any")
  func ticket(thread slot: Int) -> SleepTicket? { unsafe tickets[slot] }
}
