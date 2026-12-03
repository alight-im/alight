import KCore

// Device assignment (section 23.5): "its DMA is translated by the IOMMU
// through nested stage-1 and stage-2 tables". A device assigned to a
// virtual machine addresses memory as the guest does. Its second stage is
// the machine's own `HostedGuestSpace`, the tables the kernel edits for
// the guest's CPUs; its first stage, once the kernel binds one, is tables
// the guest wrote in its own memory, which the unit reads through the
// second stage as it walks them. As with the rest of the unit, what it
// has translated stays cached until the kernel invalidates it.

/// The entries of a guest's own DMA tables: 64-bit little-endian words in
/// guest memory, a page of them a table. Every level but the last holds
/// table entries, the last holds page entries.
public enum HostedGuestDMAEntry {
  static let valid: UInt64 = 1
  static let isTable: UInt64 = 2
  static let read: UInt64 = 4
  static let write: UInt64 = 8

  /// An entry naming the next table, at a page-aligned guest physical
  /// address.
  public static func table(at guestAddress: UInt64) -> UInt64 { guestAddress | valid | isTable }

  /// An entry naming a page, at a page-aligned guest physical address,
  /// with what the device may do with it.
  public static func page(at guestAddress: UInt64, access: HostedDMAAccess) -> UInt64 {
    guestAddress | valid | (access.contains(.deviceRead) ? read : 0)
      | (access.contains(.deviceWrite) ? write : 0)
  }
}

/// Where an assigned device's guest keeps its tables.
struct DMAGuestStage {
  var root: UInt64
  var levels: Int
  /// Pages below this are inside the tables' address width.
  var pageLimit: UInt64
}

enum DMANestedWalk {
  case host(UInt)
  case refused(HostedDMAFaultReason, guestAddress: UInt64?, duringTableWalk: Bool)
}

/// The domain state of one virtual machine's assigned devices: its second
/// stage and the unit's cache of nested translations, tagged by device.
/// Guarded by the domain's lock.
final class DMANestedState {
  struct Translation: Equatable {
    var host: UInt
    var access: HostedDMAAccess
    /// The second stage's page, which a stage-two invalidation names.
    var guestPage: UInt64
    /// Whether the walk marked the page dirty at stage two: a store
    /// through a translation that did not is walked again.
    var dirty: Bool
  }

  struct Entry {
    var device: DMADevice?
    var page: UInt64 = 0
    var translation = Translation(host: 0, access: [], guestPage: 0, dirty: false)
  }

  let space: HostedGuestSpace
  let pageBytes: Int
  let pageShift: UInt64
  /// Address bits one table level resolves.
  let indexBits: UInt64
  private var entries: [Entry]

  init(space: HostedGuestSpace, cacheEntries: Int) {
    self.space = space
    pageBytes = space.pageBytes
    pageShift = UInt64(pageBytes.trailingZeroBitCount)
    indexBits = pageShift - 3
    entries = [Entry](repeating: Entry(), count: cacheEntries)
  }

  private func slot(_ device: DMADevice, _ page: UInt64) -> Int {
    let mixed = (page ^ (device.identity << 36)) &* 0x9E37_79B9_7F4A_7C15
    return Int(truncatingIfNeeded: (mixed >> 40) & UInt64(entries.count - 1))
  }

  /// Both stages, from the tables as they are now. With `mark`, a store's
  /// walk leaves the hardware's dirty mark at stage two.
  private func walk(_ device: DMADevice, page: UInt64, write: Bool, mark: Bool) -> Result<
    Translation, Refusal
  > {
    let guestLimit = space.addressLimit >> pageShift
    var guestPage = page
    var rights: HostedDMAAccess = [.deviceRead, .deviceWrite]
    if let stage = device.guestStage {
      guard page < stage.pageLimit else { return .failure(Refusal(.addressSize)) }
      var table = stage.root
      for level in 0..<stage.levels {
        let shift = indexBits * UInt64(stage.levels - 1 - level)
        let index = (page >> shift) & (UInt64(1) << indexBits - 1)
        let at = table + index * 8
        // The unit reads the guest's table through the second stage.
        guard table >> pageShift < guestLimit, let mapped = space.walk(table >> pageShift) else {
          return .failure(Refusal(.notMapped, guestAddress: at, duringTableWalk: true))
        }
        guard mapped.access.contains(.read) else {
          return .failure(Refusal(.permission, guestAddress: at, duringTableWalk: true))
        }
        // Invariant: `index * 8` is inside the one host page the entry maps.
        let raw = UInt64(
          littleEndian: UnsafeRawPointer(bitPattern: mapped.host)!.loadUnaligned(
            fromByteOffset: Int(index * 8), as: UInt64.self))
        guard raw & HostedGuestDMAEntry.valid != 0 else { return .failure(Refusal(.guestNotMapped)) }
        let low = raw & UInt64(pageBytes - 1)
        let target = raw - low
        if level == stage.levels - 1 {
          let known = HostedGuestDMAEntry.valid | HostedGuestDMAEntry.read | HostedGuestDMAEntry.write
          guard low & ~known == 0, target >> pageShift < guestLimit else {
            return .failure(Refusal(.guestTable))
          }
          guestPage = target >> pageShift
          rights = []
          if low & HostedGuestDMAEntry.read != 0 { rights.insert(.deviceRead) }
          if low & HostedGuestDMAEntry.write != 0 { rights.insert(.deviceWrite) }
        } else {
          guard low == HostedGuestDMAEntry.valid | HostedGuestDMAEntry.isTable,
            target >> pageShift < guestLimit
          else { return .failure(Refusal(.guestTable)) }
          table = target
        }
      }
      guard rights.contains(write ? .deviceWrite : .deviceRead) else {
        return .failure(Refusal(.guestPermission))
      }
    }
    let guestAddress = guestPage << pageShift
    guard guestPage < guestLimit,
      let mapped = write && mark ? space.walkForStore(guestPage) : space.walk(guestPage)
    else { return .failure(Refusal(.notMapped, guestAddress: guestAddress)) }
    guard mapped.access.contains(write ? .write : .read) else {
      return .failure(Refusal(.permission, guestAddress: guestAddress))
    }
    var access: HostedDMAAccess = []
    if rights.contains(.deviceRead), mapped.access.contains(.read) { access.insert(.deviceRead) }
    if rights.contains(.deviceWrite), mapped.access.contains(.write) { access.insert(.deviceWrite) }
    return .success(
      Translation(host: mapped.host, access: access, guestPage: guestPage, dirty: mapped.dirty))
  }

  private struct Refusal: Error {
    let reason: HostedDMAFaultReason
    var guestAddress: UInt64? = nil
    var duringTableWalk = false
    init(_ reason: HostedDMAFaultReason, guestAddress: UInt64? = nil, duringTableWalk: Bool = false) {
      self.reason = reason
      self.guestAddress = guestAddress
      self.duringTableWalk = duringTableWalk
    }
  }

  /// The cache, then the tables. A cached translation without the access
  /// asked for, or not yet marked dirty for a store, is walked again.
  func translate(_ device: DMADevice, page: UInt64, write: Bool) -> DMANestedWalk {
    let slot = slot(device, page)
    let cached = entries[slot]
    if cached.device === device, cached.page == page,
      cached.translation.access.contains(write ? .deviceWrite : .deviceRead),
      !write || cached.translation.dirty
    {
      return .host(cached.translation.host)
    }
    switch walk(device, page: page, write: write, mark: true) {
    case .success(let translation):
      entries[slot] = Entry(device: device, page: page, translation: translation)
      return .host(translation.host)
    case .failure(let refusal):
      return .refused(
        refusal.reason, guestAddress: refusal.guestAddress,
        duringTableWalk: refusal.duringTableWalk)
    }
  }

  /// A detached device's translations go with its attachment.
  func forget(_ device: DMADevice) {
    for index in entries.indices where entries[index].device === device { entries[index] = Entry() }
  }

  /// Costs the smaller of the range and the cache.
  func invalidate(_ device: DMADevice, firstPage: UInt64, pageCount: UInt64) {
    if pageCount >= UInt64(entries.count) {
      for index in entries.indices
      where entries[index].device === device && entries[index].page &- firstPage < pageCount {
        entries[index] = Entry()
      }
    } else {
      for offset in 0..<pageCount {
        let index = slot(device, firstPage &+ offset)
        if entries[index].device === device, entries[index].page == firstPage &+ offset {
          entries[index] = Entry()
        }
      }
    }
  }

  /// Translations are found by the address the device used, so one named
  /// by its guest physical page is looked for in the whole cache.
  func invalidate(firstGuestPage: UInt64, pageCount: UInt64) {
    for index in entries.indices
    where entries[index].device != nil
      && entries[index].translation.guestPage &- firstGuestPage < pageCount
    {
      entries[index] = Entry()
    }
  }

  func invalidateAll() {
    for index in entries.indices { entries[index] = Entry() }
  }

  /// Cached translations the tables no longer give.
  var staleCount: Int {
    var count = 0
    for entry in entries {
      guard let device = entry.device else { continue }
      // A translation cached for stores is compared as a store's walk.
      let write = entry.translation.access.contains(.deviceWrite) && entry.translation.dirty
      if case .success(let now) = walk(device, page: entry.page, write: write, mark: false),
        now.host == entry.translation.host, now.access.isSuperset(of: entry.translation.access),
        now.guestPage == entry.translation.guestPage, !entry.translation.dirty || now.dirty
      {
        continue
      }
      count += 1
    }
    return count
  }
}

extension HostedIOMMU {
  /// Assigns a device to a virtual machine: from here on the addresses of
  /// its DMA are guest physical addresses, translated by the machine's
  /// stage-two tables with the access they give the guest, and a store
  /// marks the page dirty there as a guest CPU's does. Devices assigned
  /// to one machine share the unit's cache of its translations. False
  /// when the device is attached to a domain or already assigned, or the
  /// space's pages are not the unit's. `detach` ends the assignment.
  @discardableResult
  public func assign(device: UInt64, to space: HostedGuestSpace) -> Bool {
    guard space.pageBytes == pageBytes else { return false }
    return assignmentLock.withLock {
      let key = ObjectIdentifier(space)
      let existing = assignments[key]
      let state = existing ?? DMADomainState(cacheEntries: 1)
      if existing == nil {
        state.nested = DMANestedState(space: space, cacheEntries: cacheEntries)
      }
      guard attach(DMADevice(identity: device, domain: state), to: state) else { return false }
      if existing == nil { assignments[key] = state }
      return true
    }
  }

  /// Forgets the domain of a machine whose last assigned device went.
  func retireAssignment(_ state: DMADomainState) {
    assignmentLock.withLock {
      guard let nested = state.nested else { return }
      let idle = state.lock.withLock { () -> Bool in
        guard state.devices.isEmpty else { return false }
        state.alive = false
        return true
      }
      if idle { assignments[ObjectIdentifier(nested.space)] = nil }
    }
  }

  private func assigned(_ device: UInt64) -> (DMADevice, DMANestedState)? {
    guard let entry = attached(device), let nested = entry.domain.nested else { return nil }
    return (entry, nested)
  }

  private func nested(_ space: HostedGuestSpace) -> DMADomainState? {
    assignmentLock.withLock { assignments[ObjectIdentifier(space)] }
  }

  /// The virtual machine a device is assigned to.
  public func assignedSpace(of device: UInt64) -> HostedGuestSpace? { assigned(device)?.1.space }

  /// How many table levels a guest's DMA tables have for an address
  /// width; nil for a width the unit cannot translate.
  public func guestStageLevels(addressBits: Int) -> Int? {
    let pageBits = pageBytes.trailingZeroBitCount
    guard addressBits > pageBits, addressBits <= self.addressBits else { return nil }
    return (addressBits - pageBits + pageBits - 4) / (pageBits - 3)
  }

  /// Which entry of its table at `level` (zero the root) translates
  /// `address`, in tables of `levels` levels.
  public func guestStageIndex(address: UInt64, level: Int, levels: Int) -> Int {
    let indexBits = UInt64(pageBytes.trailingZeroBitCount - 3)
    let shift = pageShift + indexBits * UInt64(max(levels - 1 - level, 0))
    return Int(truncatingIfNeeded: (address >> shift) & (UInt64(1) << indexBits - 1))
  }

  /// Binds the guest's own tables as the first stage of an assigned
  /// device: `root` is the guest physical address of their root table and
  /// `addressBits` the width of the addresses they translate. The device's
  /// addresses are then translated by those tables into guest physical
  /// addresses, and those by stage two. What the unit cached for the
  /// device before stays cached: the kernel invalidates it. False when
  /// the device is not assigned, or the root or the width is not one the
  /// unit and the guest can have.
  @discardableResult
  public func bindGuestStage(device: UInt64, root: UInt64, addressBits: Int) -> Bool {
    guard let (entry, state) = assigned(device), let levels = guestStageLevels(addressBits: addressBits),
      root & UInt64(pageBytes - 1) == 0, root < state.space.addressLimit
    else { return false }
    return entry.domain.lock.withLock {
      guard entry.attached else { return false }
      entry.guestStage = DMAGuestStage(
        root: root, levels: levels, pageLimit: UInt64(1) << (UInt64(addressBits) - pageShift))
      return true
    }
  }

  /// Takes an assigned device's first stage away: its addresses are guest
  /// physical addresses again. Nothing cached is dropped.
  @discardableResult
  public func unbindGuestStage(device: UInt64) -> Bool {
    guard let (entry, _) = assigned(device) else { return false }
    return entry.domain.lock.withLock {
      guard entry.attached, entry.guestStage != nil else { return false }
      entry.guestStage = nil
      return true
    }
  }

  private func guestStagePages(_ address: UInt64, _ pageCount: Int) -> (UInt64, UInt64)? {
    guard pageCount > 0, address & UInt64(pageBytes - 1) == 0, address >> UInt64(addressBits) == 0
    else { return nil }
    let limit = UInt64(1) << (UInt64(addressBits) - pageShift)
    guard UInt64(pageCount) <= limit - (address >> pageShift) else { return nil }
    return (address >> pageShift, UInt64(pageCount))
  }

  /// Drops what the unit cached for an assigned device over a range of
  /// the addresses the device uses: what the kernel does when the guest
  /// invalidates through its virtual IOMMU. Accesses in flight have ended
  /// when this returns.
  @discardableResult
  public func invalidateGuestStage(device: UInt64, address: UInt64, pageCount: Int) -> Bool {
    guard let (entry, state) = assigned(device), let range = guestStagePages(address, pageCount)
    else { return false }
    return entry.domain.lock.withLock {
      guard entry.attached else { return false }
      state.invalidate(entry, firstPage: range.0, pageCount: range.1)
      return true
    }
  }

  /// Drops everything the unit cached for an assigned device.
  @discardableResult
  public func invalidateGuestStage(device: UInt64) -> Bool {
    guard let (entry, state) = assigned(device) else { return false }
    return entry.domain.lock.withLock {
      guard entry.attached else { return false }
      state.forget(entry)
      return true
    }
  }

  /// Drops what the unit cached, for every device assigned to the
  /// machine, that ends at a range of its guest physical pages: what the
  /// kernel does beside the CPUs' stage-two invalidation after it unmaps,
  /// protects or clears the dirty marks of the range. True, having done
  /// nothing, for a machine with no device assigned; false for a bad
  /// range.
  @discardableResult
  public func invalidateStageTwo(_ space: HostedGuestSpace, guestAddress: UInt64, pageCount: Int) -> Bool {
    guard pageCount > 0, guestAddress & UInt64(space.pageBytes - 1) == 0,
      guestAddress < space.addressLimit,
      UInt64(pageCount) <= (space.addressLimit - guestAddress) / UInt64(space.pageBytes)
    else { return false }
    guard let state = nested(space) else { return true }
    state.lock.withLock {
      state.nested?.invalidate(
        firstGuestPage: guestAddress / UInt64(space.pageBytes), pageCount: UInt64(pageCount))
    }
    return true
  }

  /// Drops every nested translation the unit cached for the machine.
  public func invalidateStageTwo(_ space: HostedGuestSpace) {
    guard let state = nested(space) else { return }
    state.lock.withLock { state.nested?.invalidateAll() }
  }

  /// How many nested translations the unit still holds for the machine's
  /// devices that the guest's tables and stage two no longer give. While
  /// this is not zero a device can reach a page that was taken from the
  /// guest, or store to one unseen by the dirty log. It reads the whole
  /// cache: for a test to assert on, not something a kernel calls.
  public func staleAssignedTranslationCount(in space: HostedGuestSpace) -> Int {
    guard let state = nested(space) else { return 0 }
    return state.lock.withLock { state.nested?.staleCount ?? 0 }
  }
}
