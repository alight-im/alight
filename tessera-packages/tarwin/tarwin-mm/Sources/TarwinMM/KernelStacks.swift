import KCore

/// §8.3 kernel data-stack capacity. The 24 KiB x64/rv64 stacks are six
/// 4 KiB pages; the 32 KiB aarch64 stack is two 16 KiB pages.
public func kernelStackBytes(for architecture: MemoryArchitecture) -> UInt64 {
  architecture == .aarch64 ? 32768 : 24576
}

public func kernelStackPageBytes(for architecture: MemoryArchitecture) -> UInt64 {
  architecture == .aarch64 ? 16384 : 4096
}

/// Largest static depth the build may admit. Exactly 80% does not "exceed"
/// the §8.3 limit; integer truncation is exact for the capacities above.
public func kernelStackDepthBudgetBytes(for architecture: MemoryArchitecture) -> UInt64 {
  kernelStackBytes(for: architecture) * 4 / 5
}

public func kernelStackDepthWithinBudget(
  _ architecture: MemoryArchitecture, measuredBytes: UInt64
) -> Bool {
  measuredBytes <= kernelStackDepthBudgetBytes(for: architecture)
}

public enum KernelStackAccess: UInt8, Equatable, Sendable {
  case outside = 0
  case inaccessible = 1
  case data = 2
  case shadow = 3
  case crossesRegions = 4
}

/// One kernel stack extent in the canonical memory-side layout:
///
///   guard page | data stack | supervisor shadow stack
///
/// The guard is immediately below the data stack, as required for the
/// downward-growing kernel stack. The shadow stack is beside it above the
/// data top; it is page-aligned storage whose architecture-specific paging
/// mode (GCS, CET supervisor shadow stack or Zicfiss) makes ordinary data
/// accesses invalid. Architecture packages own those encodings and the shadow
/// instructions; this layout owns the memory extent, bounds and lifetime.
public struct KernelStackExtent: Equatable, Sendable {
  public let architecture: MemoryArchitecture
  public let base: UInt64
  public let guardBytes: UInt64
  public let dataBase: UInt64
  public let dataBytes: UInt64
  public let shadowBase: UInt64
  public let shadowBytes: UInt64
  public let totalBytes: UInt64

  public init?(architecture: MemoryArchitecture, base: UInt64, shadowBytes: UInt64) {
    let page = kernelStackPageBytes(for: architecture)
    let dataBytes = kernelStackBytes(for: architecture)
    guard base != 0, alignedTo(base, alignment: page), shadowBytes != 0,
      alignedTo(shadowBytes, alignment: page)
    else { return nil }
    let (afterGuard, guardOverflow) = base.addingReportingOverflow(page)
    let (afterData, dataOverflow) = afterGuard.addingReportingOverflow(dataBytes)
    let (end, shadowOverflow) = afterData.addingReportingOverflow(shadowBytes)
    guard !guardOverflow, !dataOverflow, !shadowOverflow,
      validExtent(base, length: end - base)
    else { return nil }
    self.architecture = architecture
    self.base = base
    guardBytes = page
    dataBase = afterGuard
    self.dataBytes = dataBytes
    shadowBase = afterData
    self.shadowBytes = shadowBytes
    totalBytes = end - base
  }

  public var end: UInt64 { base + totalBytes }

  /// Classify an ordinary load/store extent. A range touching two different
  /// regions is invalid rather than partially permitted. Shadow-stack
  /// instructions are not ordinary accesses and are validated by the
  /// architecture package against `shadowBase...shadowBase+shadowBytes`.
  public func ordinaryAccess(at address: UInt64, length: UInt64) -> KernelStackAccess {
    guard length != 0, validExtent(address, length: length) else { return .crossesRegions }
    if withinRange(address, length: length, lower: base, upper: dataBase) {
      return .inaccessible
    }
    if withinRange(address, length: length, lower: dataBase, upper: shadowBase) {
      return .data
    }
    if withinRange(address, length: length, lower: shadowBase, upper: end) {
      return .shadow
    }
    if address < end && base < address + length { return .crossesRegions }
    return .outside
  }

  /// Whether architecture-specific shadow storage may use this exact byte
  /// extent. It must lie wholly inside the shadow stack; crossing into either
  /// the data stack or outside memory is never shadow storage.
  public func shadowStorageContains(at address: UInt64, length: UInt64) -> Bool {
    length != 0 && validExtent(address, length: length)
      && withinRange(address, length: length, lower: shadowBase, upper: end)
  }
}

public enum KernelStackOwner: Equatable, Sendable {
  case thread(UInt64)
  case interrupt(cpu: Int)
  case exception(cpu: Int)
}

private enum KernelStackSlotState: UInt8 {
  case empty = 0
  case active = 1
  case retiring = 2
}

public struct KernelStackSlot {
  fileprivate var state: KernelStackSlotState = .empty
  fileprivate var owner: KernelStackOwner? = nil
  fileprivate var extent: KernelStackExtent? = nil
  fileprivate var shootdownTicket: UInt64 = 0
  public init() {}
}

/// Fixed table of live kernel stack extents. Interrupt and exception stacks
/// are separate owners for each CPU even though their capacities are the
/// same, so an interrupt entry cannot reuse or overlap the exception stack.
/// Retirement is two-phase: detaching the owner is not backing-reuse
/// evidence. The slot is released only after translation-shootdown completion
/// evidence is supplied; until then it continues to overlap-reserve its memory.
public struct KernelStackTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<KernelStackSlot>
  public let architecture: MemoryArchitecture
  public let cpuCount: Int

  public init?(
    slots: UnsafeMutableBufferPointer<KernelStackSlot>, architecture: MemoryArchitecture,
    cpuCount: Int
  ) {
    guard (1...4096).contains(cpuCount), !slots.isEmpty else { return nil }
    for i in slots.indices { slots[i] = KernelStackSlot() }
    self.slots = slots
    self.architecture = architecture
    self.cpuCount = cpuCount
  }

  private func valid(_ owner: KernelStackOwner) -> Bool {
    switch owner {
    case .thread(let thread): return thread != 0
    case .interrupt(let cpu), .exception(let cpu): return cpu >= 0 && cpu < cpuCount
    }
  }

  private func index(of owner: KernelStackOwner) -> Int? {
    slots.indices.first(where: { slots[$0].state != .empty && slots[$0].owner == owner })
  }

  /// Install one stack extent. Every active or retiring extent remains
  /// overlap-reserved, so physical/virtual backing can never pass to a new
  /// thread, interrupt stack or exception stack while stale translations or
  /// destruction evidence are still in flight.
  public mutating func install(
    owner: KernelStackOwner, base: UInt64, shadowBytes: UInt64
  ) -> KernelStackExtent? {
    guard valid(owner), index(of: owner) == nil,
      let free = slots.indices.first(where: { slots[$0].state == .empty }),
      let extent = KernelStackExtent(
        architecture: architecture, base: base, shadowBytes: shadowBytes)
    else { return nil }
    for i in slots.indices where slots[i].state != .empty {
      if let other = slots[i].extent,
        base < other.base + other.totalBytes && other.base < extent.end
      {
        return nil
      }
    }
    slots[free].state = .active
    slots[free].owner = owner
    slots[free].extent = extent
    return extent
  }

  /// The table architecture is fixed by kernel composition. Every owner in
  /// one table uses it; direct `KernelStackExtent` tests exercise the other
  /// ISA geometries.
  public borrowing func extent(of owner: KernelStackOwner) -> KernelStackExtent? {
    guard let index = index(of: owner) else { return nil }
    return slots[index].extent
  }

  /// Move an active owner into retiring and return the exact extent that must
  /// be unmapped. Retiring memory remains overlap-reserved and cannot be
  /// completed until cross-core translation evidence exists.
  public mutating func beginRetire(_ owner: KernelStackOwner) -> KernelStackExtent? {
    guard let index = index(of: owner), slots[index].state == .active,
      let extent = slots[index].extent
    else { return nil }
    slots[index].state = .retiring
    return extent
  }

  /// Bind the shootdown generation started for this retirement. A retry may
  /// replace the ticket only with a later odd generation: shootdowns are
  /// serialized, so completion of a later generation necessarily means every
  /// earlier invalidation finished. Without this binding an old completion
  /// token from an unrelated generation is not backing-reuse evidence.
  @discardableResult
  public mutating func attachRetireShootdown(_ owner: KernelStackOwner, ticket: UInt64) -> Bool {
    guard ticket & 1 == 1, let index = index(of: owner),
      slots[index].state == .retiring, ticket > slots[index].shootdownTicket
    else { return false }
    slots[index].shootdownTicket = ticket
    return true
  }

  /// Release the table slot only after the unmap's bound shootdown has
  /// completed. `.pending`, `.idle`, `.invalid`, `.busy` and `.failed`
  /// evidence leaves the slot retiring; the backing is still reserved and
  /// owner reuse is not possible. A later complete ticket is valid because
  /// the serialized coordinator cannot start it before finishing this one.
  @discardableResult
  public mutating func completeRetire(
    _ owner: KernelStackOwner, evidence: TranslationShootdownCompletion
  ) -> Bool {
    guard let index = index(of: owner), slots[index].state == .retiring,
      slots[index].shootdownTicket != 0,
      case .complete(let ticket) = evidence,
      ticket >= slots[index].shootdownTicket
    else { return false }
    slots[index].state = .empty
    slots[index].owner = nil
    slots[index].extent = nil
    slots[index].shootdownTicket = 0
    return true
  }

  public borrowing func liveCount() -> Int {
    var count = 0
    for i in slots.indices where slots[i].state != .empty { count += 1 }
    return count
  }
}

