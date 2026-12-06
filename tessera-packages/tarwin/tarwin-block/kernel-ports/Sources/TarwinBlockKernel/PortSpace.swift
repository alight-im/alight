import TarwinIoCompletion
import TarwinIPC
import TarwinIPCObservers
import TarwinIPCKernel
import TarwinObject

/// The fixed lookup a kernel completion-port space supplies to the block
/// layer. `withOpenPort` resolves a live, still-open PORT KOID under its
/// port lock; `withRetainedPort` revisits a header the block layer already
/// references, even after the last closeable handle has closed the port.
/// `destroyPort` is the object owner's destruction hook for the final
/// reference. None of these operations allocates or scans the object table.
public protocol BlockKernelPortSpace: ~Copyable {
  func withOpenPort<R>(
    koid: UInt64, cpu: Int, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> R?
  func withRetainedPort<R>(
    _ header: UnsafePointer<ObjectHeader>, event: (PortQueueEvent) -> Void,
    _ body: (inout CompletionPort) -> R
  ) -> R?
  func destroyPort(_ header: UnsafePointer<ObjectHeader>) -> Bool
}

/// The scheduler and event provider a block port adapter needs. Event
/// callbacks run beneath the port lock, so implementations only queue or
/// publish there and never reenter the port or the block queue; wakeups are
/// requested after the lock has been released.
public protocol BlockKernelPortMachine: ~Copyable {
  func blockPortCPU() -> Int
  func blockPortEvent(_ header: UnsafePointer<ObjectHeader>, _ event: PortQueueEvent)
  func wakeBlockPort(_ port: UInt64, count: Int)
}

/// One caller-pinned retention slot. The header pointer is only a key until
/// `references` becomes nonzero; from then on the reference it represents
/// keeps the object header alive.
@safe
public struct BlockKernelPortSlot {
  var koid: UInt64 = 0
  var header: UnsafePointer<ObjectHeader>?
  var references: UInt64 = 0
  var previous: Int32 = -1
  var next: Int32 = -1
  public init() {}
}

/// Production `IoPorts` over the kernel's port object space. A block
/// reservation retains the exact port object, so outstanding work can finish
/// or cancel against that object through close while a new reservation is
/// still refused once the port is closed. The adapter keeps one fixed hash directory of
/// retained ports; it allocates nothing and stores no ring or packet data of
/// its own.
///
/// Serialization is the device owner's existing serialization of one
/// `PortBlockQueue` and its `IoPorts`. Port locks provide the object-side
/// ordering; this directory never lets a retained reference escape before
/// the object reference is acquired.
@safe
public struct BlockKernelPorts<
  Space: BlockKernelPortSpace & ~Copyable,
  Machine: BlockKernelPortMachine & ~Copyable
>: IoPorts, ~Copyable {
  private let space: UnsafePointer<Space>
  public var machine: Machine
  private let slots: UnsafeMutableBufferPointer<BlockKernelPortSlot>
  private let buckets: UnsafeMutableBufferPointer<Int32>
  private var vacantHead: Int32 = -1
  public private(set) var count = 0
  /// Sticky evidence that fixed retention storage or one slot's reference
  /// count once refused a reservation. The refusal already fails closed; this
  /// bit is the operational evidence that the composition was undersized and
  /// must not be silently hidden by later reuse.
  public private(set) var didOverflow = false

  /// Takes the kernel-pinned port space and caller-pinned slot and bucket
  /// storage. The storage is initialized here, must stay pinned for the
  /// adapter, and is never reallocated. One slot is needed for each
  /// simultaneous unresolved block operation port; bucket count is the fixed
  /// hash width and must at least equal slot count so a full directory cannot
  /// collapse into one long chain. The port space is borrowed, not moved: the
  /// IPC, timer and observer owners keep using the same kernel object.
  // Invariant: `space` is pinned kernel storage that outlives this adapter.
  public init?(
    space: UnsafePointer<Space>, machine: consuming Machine,
    slots: UnsafeMutableBufferPointer<BlockKernelPortSlot>,
    buckets: UnsafeMutableBufferPointer<Int32>
  ) {
    guard !slots.isEmpty, slots.count <= Int(Int32.max), buckets.count >= slots.count
    else { return nil }
    unsafe self.space = space
    self.machine = machine
    unsafe self.slots = slots
    unsafe self.buckets = buckets
    for index in buckets.indices { unsafe buckets.initializeElement(at: index, to: -1) }
    for index in slots.indices {
      unsafe slots.initializeElement(at: index, to: BlockKernelPortSlot())
      unsafe slots[index].next = index + 1 < slots.count ? Int32(index + 1) : -1
    }
    vacantHead = 0
  }

  private func bucket(_ koid: UInt64) -> Int {
    let mixed = (koid &* 0x9e37_79b9_7f4a_7c15) ^ (koid >> 32)
    return Int(mixed % UInt64(unsafe buckets.count))
  }

  private func find(_ koid: UInt64) -> Int {
    var at = unsafe buckets[bucket(koid)]
    while at != -1 {
      let index = Int(at)
      if unsafe slots[index].koid == koid { return index }
      at = unsafe slots[index].next
    }
    return -1
  }

  private mutating func unlink(_ index: Int) {
    let bucketIndex = bucket(unsafe slots[index].koid)
    if unsafe slots[index].previous == -1 {
      unsafe buckets[bucketIndex] = slots[index].next
    } else {
      unsafe slots[Int(slots[index].previous)].next = slots[index].next
    }
    if unsafe slots[index].next != -1 {
      unsafe slots[Int(slots[index].next)].previous = slots[index].previous
    }
  }

  private mutating func insert(_ koid: UInt64, header: UnsafePointer<ObjectHeader>) -> Int {
    guard vacantHead != -1 else { return -1 }
    let index = Int(vacantHead)
    vacantHead = unsafe slots[index].next
    let bucketIndex = bucket(koid)
    unsafe slots[index].koid = koid
    unsafe slots[index].header = header
    unsafe slots[index].references = 0
    unsafe slots[index].previous = -1
    unsafe slots[index].next = buckets[bucketIndex]
    if unsafe buckets[bucketIndex] != -1 {
      unsafe slots[Int(buckets[bucketIndex])].previous = Int32(index)
    }
    unsafe buckets[bucketIndex] = Int32(index)
    count += 1
    return index
  }

  private mutating func remove(_ index: Int) {
    unlink(index)
    unsafe slots[index].koid = 0
    unsafe slots[index].header = nil
    unsafe slots[index].references = 0
    unsafe slots[index].previous = -1
    unsafe slots[index].next = vacantHead
    vacantHead = Int32(index)
    count -= 1
  }

  /// Resolve an open PORT KOID and retain the exact object. An already
  /// retained port still takes this open-port lookup for a new reservation:
  /// close must stop new work even though it cannot take away the completion
  /// path of work already outstanding.
  public mutating func retainPort(_ port: UInt64) -> Bool {
    guard port != 0 else { return false }
    let cpu = machine.blockPortCPU()
    var retained: UnsafePointer<ObjectHeader>?
    _ = unsafe space.pointee.withOpenPort(koid: port, cpu: cpu) { header in
      if unsafe header.pointee.retainIfLive() { unsafe retained = header }
    }
    guard let header = unsafe retained else { return false }
    var index = find(port)
    if index == -1 { index = unsafe insert(port, header: header) }
    guard index != -1, unsafe slots[index].references != .max else {
      didOverflow = true
      if index != -1, unsafe slots[index].references == 0 { remove(index) }
      if unsafe header.pointee.release() == .destroy { _ = unsafe space.pointee.destroyPort(header) }
      return false
    }
    unsafe slots[index].references += 1
    return true
  }

  /// Visit the retained exact object under its port lock. Ports whose
  /// reservation was never made, or whose last reference has already gone,
  /// are absent rather than silently resolving by KOID again: close must not
  /// resurrect them for an old operation.
  public mutating func withLockedPort(_ port: UInt64, _ visit: (inout CompletionPort) -> Void) {
    let index = find(port)
    guard index != -1, let header = unsafe slots[index].header else { return }
    _ = unsafe space.pointee.withRetainedPort(
      header,
      event: { unsafe machine.blockPortEvent(header, $0) },
      visit)
  }

  public mutating func wakePort(_ port: UInt64, count: Int) {
    machine.wakeBlockPort(port, count: count)
  }

  /// Drop one retention. The final drop first removes the directory entry —
  /// so no later lookup can race into a dying object — then releases the
  /// object reference and tells the port space when that was the object's
  /// last reference.
  public mutating func releasePort(_ port: UInt64) {
    let index = find(port)
    guard index != -1, unsafe slots[index].references != 0,
      let header = unsafe slots[index].header
    else { return }
    unsafe slots[index].references -= 1
    guard unsafe slots[index].references == 0 else { return }
    remove(index)
    if unsafe header.pointee.release() == .destroy { _ = unsafe space.pointee.destroyPort(header) }
  }
}

extension KernelPortSpace: BlockKernelPortSpace {
  /// The production lookup: resolve only an open port, under the port lock,
  /// while the object-space reference held by that lookup covers the header.
  public func withOpenPort<R>(
    koid: UInt64, cpu: Int, _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> R? {
    unsafe withPort(koid: koid, cpu: cpu) { _, header in unsafe body(header) }
  }

  /// Revisit a retained port object and run the completion queue beneath
  /// `PortObject`'s ring and readiness machinery. Events are passed to the
  /// adapter's machine while the port lock is held, exactly as the port call
  /// context passes them to its own machine.
  public func withRetainedPort<R>(
    _ header: UnsafePointer<ObjectHeader>, event: (PortQueueEvent) -> Void,
    _ body: (inout CompletionPort) -> R
  ) -> R? {
    unsafe withPort(header) { object in
      object.withQueue(notify: event, body)
    }
  }

  public func destroyPort(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe destroy(header)
  }
}
