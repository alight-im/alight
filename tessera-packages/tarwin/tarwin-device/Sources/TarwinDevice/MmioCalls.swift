import TarwinABI
import TarwinObject
import TarwinSyscall

/// The only rights a driver needs on an MmioRange: Map for MmioRange.map and
/// Manage with Map for a doorbell grant. The handle is not duplicable or
/// transferable; the slot owner is the only process that may use the device.
public let mmioRangeDriverRights: UInt64 = TarwinRights.manage | TarwinRights.map

/// The immutable range objects published for one live slot epoch. The device
/// registry owns a reference to every object in this inventory for at least as
/// long as the lease can be active, including across handle close and driver
/// restart teardown. Lookup returns the retained record; it never creates an
/// object or re-reads driver-supplied geometry.
public struct SlotMmioInventory {
  public let slot: UnsafePointer<ObjectHeader>
  public let lease: GroupLease
  /// How many ranges the inventory holds, at most sixteen.
  public let count: Int
  private var storage = InlineArray<16, UnsafePointer<ObjectHeader>?>(repeating: nil)

  /// `range` names the retained object of each aperture index below `count`.
  /// Nothing is allocated: the kernel builds one per call from its pool.
  public init?(
    slot: UnsafePointer<ObjectHeader>, lease: GroupLease, count: Int,
    range: (Int) -> UnsafePointer<ObjectHeader>
  ) {
    guard slot.pointee.kind == TarwinKind.deviceSlot, lease.epoch != 0, count >= 0, count <= 16
    else { return nil }
    for i in 0..<count {
      let object = range(i)
      guard object.pointee.kind == TarwinKind.mmioRange,
        object.pointee.maximumRights & mmioRangeDriverRights == mmioRangeDriverRights
      else { return nil }
      for j in 0..<i where storage[j] == object { return nil }
      storage[i] = object
    }
    self.slot = slot
    self.lease = lease
    self.count = count
  }

  /// The retained object of aperture `index`.
  public subscript(index: Int) -> UnsafePointer<ObjectHeader> {
    precondition(index >= 0 && index < count, "range index outside the inventory")
    return storage[index].unsafelyUnwrapped
  }
}

#if !hasFeature(Embedded)
  extension SlotMmioInventory {
    /// Hosted convenience for tests, which name the objects with an array.
    public init?(
      slot: UnsafePointer<ObjectHeader>, lease: GroupLease,
      ranges: [UnsafePointer<ObjectHeader>]
    ) {
      self.init(slot: slot, lease: lease, count: ranges.count) {
        ranges[Swift.min($0, ranges.count - 1)]
      }
      guard count == ranges.count else { return nil }
    }
  }
#endif

/// Binding of one retained MmioRange object to one enumerated aperture index.
/// The aperture itself is read from the live hardware registry on every use;
/// a stale or replacement binding cannot carry old BAR geometry forward.
public struct SlotMmioRangeBinding {
  public let range: UnsafePointer<ObjectHeader>
  public let lease: GroupLease
  public let node: UInt64
  public let apertureIndex: Int

  public init?(
    range: UnsafePointer<ObjectHeader>, lease: GroupLease, node: UInt64, apertureIndex: Int
  ) {
    guard range.pointee.kind == TarwinKind.mmioRange,
      range.pointee.maximumRights & mmioRangeDriverRights == mmioRangeDriverRights,
      lease.epoch != 0, node != 0, apertureIndex >= 0
    else { return nil }
    self.range = range
    self.lease = lease
    self.node = node
    self.apertureIndex = apertureIndex
  }
}

private func mmioError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 5))
}

/// DeviceSlot.mmioRanges(slot, output, capacity). Output is a user UInt64
/// array. capacity is in entries, not bytes. capacity zero with output zero
/// is the count query. On success first is the total number of ranges and
/// second is the number of handles written; a short output is explicit, never
/// silently treated as the whole inventory.
public struct SlotMmioRangesQuery {
  fileprivate let slot: UInt64, output: UInt64, capacity: UInt64

  /// The process table writer lock, device-registry lock and user-memory
  /// copy are all supplied by composition. The copy must use §10.3's
  /// fault-recoverable unprivileged accesses. Object installation is
  /// preflighted and rolled back if that copy or an impossible late install
  /// failure occurs, so an error never publishes a subset of the inventory.
  public func issue(
    to process: inout ProcessExecution, tree: borrowing JobTree,
    registry: borrowing HardwareRegistry,
    lookup: (UnsafePointer<ObjectHeader>) -> SlotMmioInventory?,
    copyOut: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> CallResult {
    let owner = process.member.id
    return process.withHandles(tree: tree) { table in
      issue(owner: owner, table: &table, registry: registry, lookup: lookup, copyOut: copyOut)
    } ?? mmioError(23)
  }

  /// The same call for a composition that holds the caller's table itself:
  /// `owner` is the identity the slot's lease names its driver process by,
  /// and `table` is that process's table under its writer lock. `copyOut`
  /// may defer the user copy until the locks are released by keeping the
  /// bytes and answering true; when the later copy faults, the caller closes
  /// the names it was given with `revert(names:in:)` and reports the fault.
  public func issue(
    owner: UInt64, table: inout HandleTable, registry: borrowing HardwareRegistry,
    lookup: (UnsafePointer<ObjectHeader>) -> SlotMmioInventory?,
    copyOut: (UInt64, UnsafeRawBufferPointer) -> Bool
  ) -> CallResult {
    switch table.reader.pinWithinEpoch(slot, kind: TarwinKind.deviceSlot, need: 512) {
    case .invalidHandle: return mmioError(2)
    case .wrongType: return mmioError(3)
    case .accessDenied: return mmioError(4)
    case .found(let pin):
      let header = pin.header
      let inventory = lookup(header)
      pin.drop { _ in preconditionFailure("live slot lost its table reference") }
      guard let inventory, inventory.slot == header else { return mmioError(70) }
      guard inventory.lease.process == owner else { return mmioError(4) }
      guard registry.permits(inventory.lease, process: owner, node: inventory.lease.node)
      else { return mmioError(70) }
      guard capacity <= 16,
        (capacity == 0 && output == 0) || (capacity != 0 && output != 0 && output & 7 == 0)
      else { return mmioError(1) }
      let total = inventory.count
      let writeCount = min(Int(capacity), total)
      guard writeCount <= table.freeCount else { return mmioError(33) }
      var names = InlineArray<16, UInt64>(repeating: 0)
      var installed = 0
      func closeInstalled() {
        for i in 0..<installed {
          _ = table.close(names[i]) { _ in
            preconditionFailure("registry-backed mmio range lost its reference")
          }
        }
      }
      for i in 0..<writeCount {
        switch table.install(inventory[i], rights: mmioRangeDriverRights) {
        case .installed(let name):
          names[i] = name
          installed += 1
        case .limit:
          closeInstalled()
          return mmioError(33)
        case .accessDenied:
          closeInstalled()
          return mmioError(4)
        case .invalidHandle:
          closeInstalled()
          return mmioError(70)
        }
      }
      if writeCount != 0 {
        let copied = withUnsafeBytes(of: &names) { raw in
          copyOut(output, UnsafeRawBufferPointer(start: raw.baseAddress, count: writeCount * 8))
        }
        guard copied else {
          closeInstalled()
          return mmioError(1)
        }
      }
      return CallResult(first: UInt64(total), second: UInt64(writeCount))
    }
  }

  /// Undo an `issue` whose deferred user copy faulted: close the names it
  /// installed, under the same table's writer lock, and answer the fault.
  /// `retire` receives a range object whose lease was revoked meanwhile, so
  /// that the closed handle held its last reference.
  public func revert(
    names: UnsafeRawBufferPointer, in table: inout HandleTable,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> CallResult {
    var at = 0
    while at + 8 <= names.count {
      _ = table.close(names.loadUnaligned(fromByteOffset: at, as: UInt64.self), retire: retire)
      at += 8
    }
    return mmioError(1)
  }
}

public enum MmioMapOutcome: Equatable {
  case mapped(UInt64)
  case outOfMemory
  case unsupported
}

/// MmioRange.map(range, offset, bytes, cache). offset and bytes are relative
/// to the enumerated aperture and both are page multiples; cache is 0 for
/// device-register attributes or 1 for write-combining framebuffer memory.
/// Success returns the kernel-selected user address in first. The platform
/// mapping callback is transactional and produces a non-executable mapping in
/// the caller only; it must record the mapping for group teardown and never
/// share it with another process. Doorbell pages remain the only sharing
/// exception (Tarwin §22.3).
public struct SlotMmioMapQuery {
  fileprivate let range: UInt64, offset: UInt64, bytes: UInt64, cache: UInt64

  public func issue(
    to process: inout ProcessExecution, tree: borrowing JobTree,
    registry: borrowing HardwareRegistry, pageSize: UInt64,
    lookup: (UnsafePointer<ObjectHeader>) -> SlotMmioRangeBinding?,
    mapNx: (UnsafePointer<ObjectHeader>, UInt64, UInt64, DeviceCache) -> MmioMapOutcome
  ) -> CallResult {
    let owner = process.member.id
    let processHeader = process.header
    return process.withHandles(tree: tree) { table in
      switch pin(table.reader) {
      case .invalidHandle: return mmioError(2)
      case .wrongType: return mmioError(3)
      case .accessDenied: return mmioError(4)
      case .found(let pin):
        let header = pin.header
        pin.drop { _ in preconditionFailure("live mmio range lost its table reference") }
        return map(
          header, owner: owner, process: processHeader, registry: registry, pageSize: pageSize,
          lookup: lookup, mapNx: mapNx)
      }
    } ?? mmioError(23)
  }

  /// Resolve the range name with the Map right in the caller's table. Call
  /// it inside the table's read epoch; a `found` pin holds a reference the
  /// caller drops after `map`.
  public func pin(_ reader: HandleReadView) -> PinResult {
    reader.pinWithinEpoch(range, kind: TarwinKind.mmioRange, need: 16)
  }

  /// Map the range object `header`, which the caller holds a reference to,
  /// into `process`, the caller's own process object, known to the slot's
  /// lease as `owner`. Run it under the device registry's lock, so a
  /// revocation of the group cannot fall between the checks and the mapping.
  public func map(
    _ header: UnsafePointer<ObjectHeader>, owner: UInt64, process: UnsafePointer<ObjectHeader>,
    registry: borrowing HardwareRegistry, pageSize: UInt64,
    lookup: (UnsafePointer<ObjectHeader>) -> SlotMmioRangeBinding?,
    mapNx: (UnsafePointer<ObjectHeader>, UInt64, UInt64, DeviceCache) -> MmioMapOutcome
  ) -> CallResult {
    guard let binding = lookup(header), binding.range == header else { return mmioError(70) }
    guard binding.lease.process == owner else { return mmioError(4) }
    guard let slot = registry.activeSlot(binding.lease, process: owner, node: binding.node),
      let node = registry.node(binding.node),
      binding.apertureIndex >= 0 && binding.apertureIndex < node.device.mmio.count
    else { return mmioError(70) }
    let aperture = node.device.mmio[binding.apertureIndex]
    guard pageSize != 0, bytes != 0, cache <= 1,
      deviceAligned(offset, pageSize), deviceAligned(bytes, pageSize),
      offset < aperture.range.length, bytes <= aperture.range.length - offset
    else { return mmioError(1) }
    let selected: DeviceCache = cache == 0 ? .register : .frameBuffer
    guard selected == .register || aperture.frameBuffer else { return mmioError(4) }
    let span = DeviceRange(base: aperture.range.base + offset, length: bytes)
    var outcome: MmioMapOutcome?
    let accepted = mapSlotRegisters(
      slot, owner, binding.lease.epoch, aperture, span, pageSize, selected
    ) { target, base, length, cacheType in
      guard target == owner else { return false }
      let result = mapNx(process, base, length, cacheType)
      outcome = result
      if case .mapped = result { return true }
      return false
    }
    guard accepted, let outcome else {
      if let outcome {
        switch outcome {
        case .outOfMemory: return mmioError(30)
        case .unsupported: return mmioError(10)
        case .mapped: return mmioError(90)
        }
      }
      return mmioError(1)
    }
    guard case .mapped(let address) = outcome else { return mmioError(90) }
    return CallResult(first: address)
  }
}

public protocol MmioCallContext {
  mutating func withLockedMmioRanges(_ query: SlotMmioRangesQuery) -> CallResult
  mutating func withLockedMmioMap(_ query: SlotMmioMapQuery) -> CallResult
}

/// Provider for the two MmioRange call selectors implemented here. Neither
/// has tail arguments on any supported ISA, so the user-word copy entry point
/// is deliberately not a memory access mechanism.
public struct MmioCalls<C: MmioCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    if number == TarwinCall.deviceSlotMmioRanges { return 3 }
    if number == TarwinCall.mmioRangeMap { return 4 }
    return nil
  }

  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch number {
    case TarwinCall.deviceSlotMmioRanges:
      guard words.count == 3 else { return mmioError(1) }
      return context.withLockedMmioRanges(
        SlotMmioRangesQuery(slot: words[0], output: words[1], capacity: words[2]))
    case TarwinCall.mmioRangeMap:
      guard words.count == 4 else { return mmioError(1) }
      return context.withLockedMmioMap(
        SlotMmioMapQuery(range: words[0], offset: words[1], bytes: words[2], cache: words[3]))
    default:
      return mmioError(10)
    }
  }
}
