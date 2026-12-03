import TarwinABI
import TarwinObject
import TarwinSyscall

/// The only rights a driver needs on an Interrupt: Manage to control the
/// source, Signal for Interrupt.complete and Wait to bind it to a port with
/// Object.waitAsync (DV-099). Interrupt handles are not duplicable or
/// transferable; the slot owner is the only process that may use the device
/// interrupt (DV-015).
public let interruptDriverRights: UInt64 =
  TarwinRights.manage | TarwinRights.signal | TarwinRights.wait

/// Architectural bound of an MSI-X table. It is also the publication bound
/// for wired interrupt inventories; the copy and object-installation paths are
/// therefore bounded by hardware, not by driver input.
public let maximumDeviceInterrupts = 2048

private func validInterruptObject(_ header: UnsafePointer<ObjectHeader>) -> Bool {
  header.pointee.kind == TarwinKind.interrupt
    && header.pointee.maximumRights & interruptDriverRights == interruptDriverRights
}

/// True when no value occurs twice. `scratch` is reordered; the work is a
/// sort, so a platform answer cannot make validation quadratic.
private func allDistinct(_ scratch: UnsafeMutableBufferPointer<UInt64>) -> Bool {
  sortInPlace(scratch) { $0 < $1 }
  if scratch.count > 1 {
    for index in 1..<scratch.count where scratch[index - 1] == scratch[index] { return false }
  }
  return true
}

/// The immutable wired-interrupt objects published for one live slot epoch.
/// The device registry owns a reference to every object in this inventory for
/// at least as long as the lease can be active, including across handle close
/// and driver restart teardown. The count must be the trusted enumeration's
/// wired-interrupt count on every use; a driver never supplies geometry.
public struct SlotInterruptInventory {
  public let slot: UnsafePointer<ObjectHeader>
  public let lease: GroupLease
  // Invariant: addresses the registry's initialized, immutable object list
  // for at least as long as the lease can be active.
  public let interrupts: UnsafeBufferPointer<UnsafePointer<ObjectHeader>>
  // Invariant: when set, the first of `count` initialized objects that lie
  // one after another in storage that outlives the lease.
  private let first: UnsafePointer<ObjectHeader>?
  /// How many wired interrupts the inventory holds.
  public let count: Int

  /// The retained object of wired interrupt `index`.
  public subscript(index: Int) -> UnsafePointer<ObjectHeader> {
    precondition(index >= 0 && index < count, "interrupt index outside the inventory")
    if let first { return first + index }
    return interrupts[index]
  }

  /// An inventory whose objects lie one after another in the registry
  /// owner's storage, `first` being the first of `count` (ignored when
  /// `count` is zero). Nothing is copied or allocated, and the objects are
  /// distinct by construction.
  public init?(
    slot: UnsafePointer<ObjectHeader>, lease: GroupLease,
    first: UnsafePointer<ObjectHeader>, count: Int
  ) {
    guard slot.pointee.kind == TarwinKind.deviceSlot, lease.epoch != 0,
      count >= 0, count <= maximumDeviceInterrupts
    else { return nil }
    for index in 0..<count where !validInterruptObject(first + index) { return nil }
    self.slot = slot
    self.lease = lease
    self.interrupts = UnsafeBufferPointer(start: nil, count: 0)
    self.first = count == 0 ? nil : first
    self.count = count
  }

  /// `scratch` holds at least one word per interrupt and is overwritten.
  public init?(
    slot: UnsafePointer<ObjectHeader>, lease: GroupLease,
    interrupts: UnsafeBufferPointer<UnsafePointer<ObjectHeader>>,
    scratch: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard slot.pointee.kind == TarwinKind.deviceSlot, lease.epoch != 0,
      interrupts.count <= maximumDeviceInterrupts, scratch.count >= interrupts.count
    else { return nil }
    for index in 0..<interrupts.count {
      guard validInterruptObject(interrupts[index]) else { return nil }
      scratch[index] = UInt64(UInt(bitPattern: interrupts[index]))
    }
    guard allDistinct(UnsafeMutableBufferPointer(rebasing: scratch[0..<interrupts.count])) else {
      return nil
    }
    self.slot = slot
    self.lease = lease
    self.interrupts = interrupts
    self.first = nil
    self.count = interrupts.count
  }
}

/// Binding of one retained DeviceSlot object to the lease it was granted for.
/// Vector allocation uses the same registry-owned lookup discipline as the
/// IOMMU-domain call; a bare object pointer or handle value is never evidence
/// of ownership.
public struct SlotObjectLeaseBinding {
  public let slot: UnsafePointer<ObjectHeader>
  public let lease: GroupLease

  public init?(slot: UnsafePointer<ObjectHeader>, lease: GroupLease) {
    guard slot.pointee.kind == TarwinKind.deviceSlot, lease.epoch != 0 else { return nil }
    self.slot = slot
    self.lease = lease
  }
}

/// One allocated MSI/MSI-X interrupt vector and its object. `vector` is the
/// platform-remapped interrupt identity used by the controller owner; it is
/// never exposed as authority to the driver.
public struct DeviceVectorObject {
  public let vector: UInt32
  public let object: UnsafePointer<ObjectHeader>

  public init?(vector: UInt32, object: UnsafePointer<ObjectHeader>) {
    guard validInterruptObject(object) else { return nil }
    self.vector = vector
    self.object = object
  }
}

/// The platform allocator's complete answer for one allocateVectors call.
/// The allocator owns the hardware routing/remapping lifetime. The kernel
/// validates the exact lease, count, object kinds and uniqueness before any
/// handle is installed; a malformed answer is released without publication.
public struct SlotVectorAllocation {
  public let lease: GroupLease
  // Invariant: addresses the platform allocator's initialized batch until
  // the allocation is published or released.
  public let vectors: UnsafeBufferPointer<DeviceVectorObject>
  // Invariant: when set, the first of `count` initialized objects that lie
  // one after another in storage that outlives the allocation.
  private let first: UnsafePointer<ObjectHeader>?
  /// How many vectors were allocated.
  public let count: Int

  /// The object of the allocation's vector `index`.
  public func object(at index: Int) -> UnsafePointer<ObjectHeader> {
    precondition(index >= 0 && index < count, "vector index outside the allocation")
    if let first { return first + index }
    return vectors[index].object
  }

  /// An allocation whose objects lie one after another in the allocator's
  /// storage, `first` being the first of `count`. The allocator keeps the
  /// platform identity of each vector itself; objects and vectors are
  /// distinct by construction.
  public init?(lease: GroupLease, first: UnsafePointer<ObjectHeader>, count: Int) {
    guard lease.epoch != 0, count > 0, count <= maximumDeviceInterrupts else { return nil }
    for index in 0..<count where !validInterruptObject(first + index) { return nil }
    self.lease = lease
    self.vectors = UnsafeBufferPointer(start: nil, count: 0)
    self.first = first
    self.count = count
  }

  /// `scratch` holds at least `count` words and is overwritten.
  public init?(
    lease: GroupLease, vectors: UnsafeBufferPointer<DeviceVectorObject>, count: UInt32,
    scratch: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard lease.epoch != 0, count != 0, count <= maximumDeviceInterrupts,
      vectors.count == Int(count), scratch.count >= vectors.count
    else { return nil }
    let work = UnsafeMutableBufferPointer(rebasing: scratch[0..<vectors.count])
    for index in 0..<vectors.count { work[index] = UInt64(vectors[index].vector) }
    guard allDistinct(work) else { return nil }
    for index in 0..<vectors.count {
      work[index] = UInt64(UInt(bitPattern: vectors[index].object))
    }
    guard allDistinct(work) else { return nil }
    self.lease = lease
    self.vectors = vectors
    self.first = nil
    self.count = vectors.count
  }
}

private func interruptError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 5))
}

private func closeInstalled(
  _ names: UnsafeMutableBufferPointer<UInt64>, count: Int, table: inout HandleTable,
  retire: (UnsafePointer<ObjectHeader>) -> Void
) {
  for i in 0..<count {
    _ = table.close(names[i], retire: retire)
  }
}

/// DeviceSlot.interrupts(slot, output, capacity). Output is a user UInt64
/// array. capacity is in entries, not bytes. capacity zero with output zero
/// is the count query. On success first is the total number of wired
/// interrupts and second is the number of handles written; a short output is
/// explicit, never silently treated as the whole inventory (DV-015).
public struct SlotInterruptsQuery {
  fileprivate let slot: UInt64, output: UInt64, capacity: UInt64

  /// The process table writer lock, device-registry lock and user-memory
  /// copy are all supplied by composition. The copy must use §10.3's
  /// fault-recoverable unprivileged accesses. Object installation is
  /// preflighted and rolled back if that copy or an impossible late install
  /// failure occurs, so an error never publishes a subset of the inventory.
  /// `names` is the composition's handle-name scratch for this call, at
  /// least `maximumDeviceInterrupts` words; it is overwritten.
  public func issue(
    to process: inout ProcessExecution, tree: borrowing JobTree,
    registry: borrowing HardwareRegistry,
    lookup: (UnsafePointer<ObjectHeader>) -> SlotInterruptInventory?,
    names: UnsafeMutableBufferPointer<UInt64>,
    copyOut: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> CallResult {
    let owner = process.member.id
    return process.withHandles(tree: tree) { table in
      issue(
        owner: owner, table: &table, registry: registry, lookup: lookup, names: names,
        copyOut: copyOut)
    } ?? interruptError(23)
  }

  /// The same call for a composition that holds the caller's table itself:
  /// `owner` is the identity the slot's lease names its driver process by,
  /// and `table` is that process's table under its writer lock. `copyOut`
  /// may defer the user copy until the locks are released by keeping the
  /// bytes and answering true; when the later copy faults, the caller closes
  /// the names it was given with `revertInterruptNames` and reports the
  /// fault.
  public func issue(
    owner: UInt64, table: inout HandleTable, registry: borrowing HardwareRegistry,
    lookup: (UnsafePointer<ObjectHeader>) -> SlotInterruptInventory?,
    names: UnsafeMutableBufferPointer<UInt64>,
    copyOut: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> CallResult {
    do {
      switch table.reader.pinWithinEpoch(slot, kind: TarwinKind.deviceSlot, need: 512) {
      case .invalidHandle: return interruptError(2)
      case .wrongType: return interruptError(3)
      case .accessDenied: return interruptError(4)
      case .found(let pin):
        let header = pin.header
        let inventory = lookup(header)
        pin.drop { _ in preconditionFailure("live slot lost its table reference") }
        guard let inventory, inventory.slot == header else { return interruptError(70) }
        guard inventory.lease.process == owner else { return interruptError(4) }
        guard registry.permits(inventory.lease, process: owner, node: inventory.lease.node),
          let node = registry.node(inventory.lease.node),
          Int(node.device.wiredInterrupts) == inventory.count
        else { return interruptError(70) }
        guard capacity <= maximumDeviceInterrupts,
          (capacity == 0 && output == 0) || (capacity != 0 && output != 0 && output & 7 == 0)
        else { return interruptError(1) }
        let total = inventory.count
        let writeCount = min(Int(capacity), total)
        guard writeCount <= table.freeCount else { return interruptError(33) }
        guard writeCount <= names.count else { return interruptError(30) }
        var installed = 0
        func closeInstalledObjects() {
          closeInstalled(names, count: installed, table: &table) { _ in
            preconditionFailure("registry-backed interrupt lost its reference")
          }
        }
        for i in 0..<writeCount {
          switch table.install(inventory[i], rights: interruptDriverRights) {
          case .installed(let name):
            names[i] = name
            installed += 1
          case .limit:
            closeInstalledObjects()
            return interruptError(33)
          case .accessDenied:
            closeInstalledObjects()
            return interruptError(4)
          case .invalidHandle:
            closeInstalledObjects()
            return interruptError(70)
          }
        }
        if writeCount != 0 {
          guard
            copyOut(
              output, UnsafeRawBufferPointer(UnsafeBufferPointer(rebasing: names[0..<writeCount])))
          else {
            closeInstalledObjects()
            return interruptError(1)
          }
        }
        return CallResult(first: UInt64(total), second: UInt64(writeCount))
      }
    }
  }
}

/// Undo a `DeviceSlot.interrupts` or `allocateVectors` whose deferred user
/// copy faulted: close the names it installed, under the same table's writer
/// lock, and answer the fault. `retire` receives an object whose lease was
/// revoked meanwhile, so that the closed handle held its last reference.
public func revertInterruptNames(
  _ names: UnsafeRawBufferPointer, in table: inout HandleTable,
  retire: (UnsafePointer<ObjectHeader>) -> Void
) -> CallResult {
  var at = 0
  while at + 8 <= names.count {
    _ = table.close(names.loadUnaligned(fromByteOffset: at, as: UInt64.self), retire: retire)
    at += 8
  }
  return interruptError(1)
}

/// DeviceSlot.allocateVectors(slot, count, output, capacity). The platform
/// allocator is atomic from the caller's perspective: either exactly `count`
/// routed and IOMMU-remapped vectors and object handles exist, or none do.
/// capacity is in UInt64 entries and must be at least count. Success returns
/// the number of allocated vectors in first and the number of handles written
/// in second (DV-015).
public struct SlotAllocateVectorsQuery {
  fileprivate let slot: UInt64, count: UInt64, output: UInt64, capacity: UInt64

  /// `allocate` must allocate MSI/MSI-X vectors only for this exact IOMMU
  /// group and slot epoch, route them toward the driver process's CPUs and
  /// install interrupt remapping before returning. It must be idempotently
  /// reversible through `release`; `release` is invoked only when the kernel
  /// cannot publish the otherwise successful allocation. `names` is the
  /// composition's handle-name scratch for this call, at least
  /// `maximumDeviceInterrupts` words; it is overwritten.
  public func issue(
    to process: inout ProcessExecution, tree: borrowing JobTree,
    registry: borrowing HardwareRegistry,
    lookup: (UnsafePointer<ObjectHeader>) -> SlotObjectLeaseBinding?,
    allocate: (UInt64, UInt64, UInt32) -> SlotVectorAllocation?,
    releaseAllocation: (SlotVectorAllocation) -> Void,
    names: UnsafeMutableBufferPointer<UInt64>,
    copyOut: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> CallResult {
    let owner = process.member.id
    return process.withHandles(tree: tree) { table in
      issue(
        owner: owner, table: &table, registry: registry, lookup: lookup, allocate: allocate,
        releaseAllocation: releaseAllocation, names: names, copyOut: copyOut)
    } ?? interruptError(23)
  }

  /// The same call for a composition that holds the caller's table itself,
  /// as `SlotInterruptsQuery.issue(owner:table:…)`.
  public func issue(
    owner: UInt64, table: inout HandleTable, registry: borrowing HardwareRegistry,
    lookup: (UnsafePointer<ObjectHeader>) -> SlotObjectLeaseBinding?,
    allocate: (UInt64, UInt64, UInt32) -> SlotVectorAllocation?,
    releaseAllocation: (SlotVectorAllocation) -> Void,
    names: UnsafeMutableBufferPointer<UInt64>,
    copyOut: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> CallResult {
    do {
      switch table.reader.pinWithinEpoch(slot, kind: TarwinKind.deviceSlot, need: 512) {
      case .invalidHandle: return interruptError(2)
      case .wrongType: return interruptError(3)
      case .accessDenied: return interruptError(4)
      case .found(let pin):
        let header = pin.header
        pin.drop { _ in preconditionFailure("live slot lost its table reference") }
        guard count != 0, count <= maximumDeviceInterrupts,
          capacity >= count, capacity <= maximumDeviceInterrupts,
          output != 0, output & 7 == 0
        else { return interruptError(1) }
        guard count <= table.freeCount else { return interruptError(33) }
        guard count <= UInt64(names.count) else { return interruptError(30) }
        // The slot object alone is not authority: lookup derives the lease
        // from the live registry below. Composition supplies it through the
        // same lookup discipline as the other slot object calls.
        let binding = lookup(header)
        guard let binding, binding.slot == header else { return interruptError(70) }
        guard binding.lease.process == owner else { return interruptError(4) }
        guard registry.permits(binding.lease, process: owner, node: binding.lease.node)
        else { return interruptError(70) }
        let allocation = allocate(binding.lease.group, binding.lease.epoch, UInt32(count))
        guard let allocation else { return interruptError(30) }
        guard allocation.lease == binding.lease,
          allocation.count == Int(count),
          registry.permits(allocation.lease, process: owner, node: allocation.lease.node)
        else {
          releaseAllocation(allocation)
          return interruptError(70)
        }
        var installed = 0
        func closeInstalledObjects() {
          closeInstalled(names, count: installed, table: &table) { _ in
            preconditionFailure("allocated interrupt lost its reference")
          }
        }
        for index in 0..<allocation.count {
          switch table.install(allocation.object(at: index), rights: interruptDriverRights) {
          case .installed(let name):
            names[installed] = name
            installed += 1
          case .limit:
            closeInstalledObjects()
            releaseAllocation(allocation)
            return interruptError(33)
          case .accessDenied:
            closeInstalledObjects()
            releaseAllocation(allocation)
            return interruptError(4)
          case .invalidHandle:
            closeInstalledObjects()
            releaseAllocation(allocation)
            return interruptError(70)
          }
        }
        guard
          copyOut(
            output, UnsafeRawBufferPointer(UnsafeBufferPointer(rebasing: names[0..<installed])))
        else {
          closeInstalledObjects()
          releaseAllocation(allocation)
          return interruptError(1)
        }
        return CallResult(first: count, second: UInt64(installed))
      }
    }
  }
}

public protocol InterruptsCallContext {
  mutating func withLockedInterrupts(_ query: SlotInterruptsQuery) -> CallResult
  mutating func withLockedVectorAllocation(_ query: SlotAllocateVectorsQuery) -> CallResult
}

/// Provider for DeviceSlot.interrupts and DeviceSlot.allocateVectors. Neither
/// selector has tail arguments on any supported ISA, so the user-word copy
/// entry point is deliberately not a memory access mechanism.
public struct InterruptsCalls<C: InterruptsCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    if number == TarwinCall.deviceSlotInterrupts { return 3 }
    if number == TarwinCall.deviceSlotAllocateVectors { return 4 }
    return nil
  }

  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch number {
    case TarwinCall.deviceSlotInterrupts:
      guard words.count == 3 else { return interruptError(1) }
      return context.withLockedInterrupts(
        SlotInterruptsQuery(slot: words[0], output: words[1], capacity: words[2]))
    case TarwinCall.deviceSlotAllocateVectors:
      guard words.count == 4 else { return interruptError(1) }
      return context.withLockedVectorAllocation(
        SlotAllocateVectorsQuery(
          slot: words[0], count: words[1], output: words[2], capacity: words[3]))
    default:
      return interruptError(10)
    }
  }
}
