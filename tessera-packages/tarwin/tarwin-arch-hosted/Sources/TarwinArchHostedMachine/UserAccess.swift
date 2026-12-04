import KCore

/// What a user mapping allows.
public struct HostedUserAccess: OptionSet, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let read = HostedUserAccess(rawValue: 1)
  public static let write = HostedUserAccess(rawValue: 2)
  /// Shadow-stack memory (section 11.3): written only by calls, restore
  /// tokens and the kernel's shadow store, never by an ordinary store, so
  /// it cannot be combined with `write`.
  public static let shadowStack = HostedUserAccess(rawValue: 4)
  /// The page's allocation tags are checked (section 13.11). The host
  /// memory must be a `HostedTaggedMemory`'s; not for shadow-stack pages.
  public static let tagged = HostedUserAccess(rawValue: 8)
  /// Instructions may be fetched from the page (section 7.4). The hardware
  /// maps a page writable and executable if it is told to; whether any is,
  /// is what `writableExecutablePageCount` reports. Not for shadow-stack
  /// pages.
  public static let execute = HostedUserAccess(rawValue: 16)

  var isValid: Bool {
    !(contains(.shadowStack) && (contains(.write) || contains(.tagged) || contains(.execute)))
  }

  var isWritableExecutable: Bool { contains(.write) && contains(.execute) }

  /// Whether an access that needs this changes the page: an ordinary
  /// store or a shadow-stack one.
  var isStore: Bool { contains(.write) || contains(.shadowStack) }
}

/// What the hardware records about a mapped page in the tables that map
/// it (sections 13.6 to 13.8 and 13.10 choose pages by it): that the page
/// was reached, and that it was stored to.
public struct HostedPageMarks: OptionSet, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  public static let accessed = HostedPageMarks(rawValue: 1)
  public static let dirty = HostedPageMarks(rawValue: 2)
}

struct HostedTranslation {
  var host: UInt
  var access: HostedUserAccess
  /// The page's allocation tags, one byte a granule, when it is mapped
  /// `.tagged`. Invariant: valid as long as the host page is, which the
  /// mapping's owner guarantees for `host` too.
  var tags: UnsafeMutablePointer<UInt8>? = nil
  /// The entry's marks, in a `HostedTranslationTable`; what the entry had
  /// when it was read, in a cache.
  var marks: HostedPageMarks = []
}

/// One slot of a CPU's translation cache, tagged by address space so
/// switching spaces flushes nothing (section 18.3).
struct HostedTLBEntry {
  var space: UInt64 = 0
  var page: UInt = 0
  var translation = HostedTranslation(host: 0, access: [])
}

/// A CPU's translation cache. Touched only by the thread executing for the CPU.
struct HostedTLB {
  static let slots = 256
  var entries = [HostedTLBEntry](repeating: HostedTLBEntry(), count: slots)
  var hits: UInt64 = 0
  var misses: UInt64 = 0
  /// The machine's poison epoch the entries were filled under.
  var epoch: UInt64 = 0

  mutating func flushAll() {
    for index in 0..<Self.slots { entries[index].space = 0 }
  }
}

/// A user address space on a hosted machine: user pages backed by host
/// memory the caller owns. Kernel code reaches it only through the checked
/// accessors below, which fail instead of faulting, so a bad user address
/// is an error value exactly as section 9.6's user copies make it.
///
/// Removing or narrowing a mapping returns only after every online CPU has
/// dropped its cached translations for the range, so the caller may then
/// reuse the backing memory.
public final class HostedAddressSpace: @unchecked Sendable {
  /// User addresses end here; everything above belongs to the kernel half.
  public static var userLimit: UInt { 1 << 47 }

  public let machine: HostedMachine
  /// Never reused within a machine, so a stale cached translation can
  /// never match a later space.
  public let identity: UInt64
  let pageShift: Int
  let monitor = HostMonitor()
  /// Serialises the consumption of user shadow-stack restore tokens.
  let shadowTokens = HostMonitor()
  private var pages: [UInt: HostedTranslation] = [:]
  /// The pages that reach a device's registers (`UserDeviceMemory.swift`),
  /// under `monitor`. A page is in `pages` or here, never both, so every
  /// path that reads user memory finds a device page unmapped.
  var devicePages: [UInt: HostedUserDevicePage] = [:]
  private var writableExecutable = 0

  /// How many pages are mapped both writable and executable, which
  /// section 7.4 says a process never has.
  public var writableExecutablePageCount: Int {
    monitor.lock()
    defer { monitor.unlock() }
    return writableExecutable
  }

  public init(machine: HostedMachine) {
    self.machine = machine
    identity = machine.nextSpaceIdentity()
    pageShift = hostPageBytes().trailingZeroBitCount
    machine.memoryErrors.register(self)
  }

  deinit {
    let shift = UInt(pageShift)
    machine.memoryErrors.unregister(
      space: identity, pages.map { (user: $0.key << shift, host: $0.value.host) })
    if !devicePages.isEmpty {
      _ = machine.userDevices.mappedPages.wrappingSubAcqRel(UInt64(devicePages.count))
      for page in devicePages.values { page.range.window.close() }
    }
  }

  public var pageBytes: Int { 1 << pageShift }

  func range(_ address: UInt, _ count: Int) -> Range<UInt>? {
    let mask = UInt(pageBytes - 1)
    guard address & mask == 0, count > 0, address < Self.userLimit,
      UInt(count) <= (Self.userLimit - address) >> UInt(pageShift)
    else { return nil }
    let first = address >> UInt(pageShift)
    return first..<(first + UInt(count))
  }

  /// Whether no page of the range is mapped, to memory or to a device.
  /// Called with `monitor` held.
  func isUnmapped(_ range: Range<UInt>) -> Bool {
    for page in range where pages[page] != nil { return false }
    if !devicePages.isEmpty {
      for page in range where devicePages[page] != nil { return false }
    }
    return true
  }

  /// Maps `pageCount` user pages at `address` onto host memory. False for
  /// an unaligned or out-of-range request, an access that is both
  /// writable and shadow stack, when any page is already mapped, when
  /// any of the host pages is retired (section 18.5), or when the access
  /// is `.tagged` and the host pages are not all in one
  /// `HostedTaggedMemory` of the machine; nothing is changed then.
  public func map(
    _ address: UInt, host: UnsafeMutableRawPointer, pageCount: Int, access: HostedUserAccess
  ) -> Bool {
    guard let range = range(address, pageCount), access.isValid,
      UInt(bitPattern: host) & UInt(pageBytes - 1) == 0
    else { return false }
    var tags: UnsafeMutablePointer<UInt8>?
    if access.contains(.tagged) {
      tags = machine.tagging.tags(
        host: UInt(bitPattern: host), bytes: UInt(pageCount) << UInt(pageShift))
      if tags == nil { return false }
    }
    monitor.lock()
    defer { monitor.unlock() }
    guard isUnmapped(range) else { return false }
    guard
      machine.memoryErrors.addMappings(
        space: identity, user: address, host: UInt(bitPattern: host), count: pageCount,
        pageBytes: UInt(pageBytes))
    else { return false }
    var cursor = UInt(bitPattern: host)
    for page in range {
      pages[page] = HostedTranslation(host: cursor, access: access, tags: tags)
      cursor += UInt(pageBytes)
      tags = tags.map { $0 + (pageBytes >> 4) }
    }
    if access.isWritableExecutable { writableExecutable += pageCount }
    return true
  }

  /// Unmaps the pages and invalidates them on every online CPU before
  /// returning. Device pages in the range go too: what a write-combining
  /// mapping still held back reaches its device first, and no access made
  /// after this returns reaches the device. Returns how many pages had
  /// been mapped; nil for a bad range.
  public func unmap(_ address: UInt, pageCount: Int) -> Int? {
    guard let range = range(address, pageCount) else { return nil }
    monitor.lock()
    var removed: [(user: UInt, host: UInt)] = []
    var devices: [(window: HostedDeviceWindow, last: Bool)] = []
    for page in range {
      if let found = pages.removeValue(forKey: page) {
        removed.append((user: page << UInt(pageShift), host: found.host))
        if found.access.isWritableExecutable { writableExecutable -= 1 }
      } else if !devicePages.isEmpty, let device = devicePages.removeValue(forKey: page) {
        device.range.live -= 1
        devices.append((device.range.window, device.range.live == 0))
      }
    }
    machine.memoryErrors.removeMappings(space: identity, removed)
    monitor.unlock()
    if !removed.isEmpty { invalidate(range) }
    if !devices.isEmpty { closeDevicePages(devices) }
    return removed.count + devices.count
  }

  /// Removes the mapping of a retired host page at `userAddress`, if the
  /// address still maps that page, and invalidates it everywhere.
  func dropRetired(userAddress: UInt, host: UInt) -> Bool {
    let page = userAddress >> UInt(pageShift)
    monitor.lock()
    guard let found = pages[page], found.host == host else {
      monitor.unlock()
      return false
    }
    if found.access.isWritableExecutable { writableExecutable -= 1 }
    pages[page] = nil
    machine.memoryErrors.removeMappings(space: identity, [(user: userAddress, host: host)])
    monitor.unlock()
    invalidate(page..<(page + 1))
    return true
  }

  /// Replaces the access of mapped pages and invalidates them everywhere.
  /// False when the range or the access is bad, any page is unmapped or a
  /// device page (a device mapping keeps the access it was made with), or
  /// the access is `.tagged` and a page's host memory has no tags;
  /// nothing changes then.
  public func protect(_ address: UInt, pageCount: Int, access: HostedUserAccess) -> Bool {
    guard let range = range(address, pageCount), access.isValid else { return false }
    let tagged = access.contains(.tagged)
    monitor.lock()
    var tags: [UnsafeMutablePointer<UInt8>?] = []
    if tagged { tags.reserveCapacity(range.count) }
    for page in range {
      guard let found = pages[page] else {
        monitor.unlock()
        return false
      }
      guard tagged else { continue }
      guard let pageTags = found.tags ?? machine.tagging.tags(host: found.host, bytes: UInt(pageBytes))
      else {
        monitor.unlock()
        return false
      }
      tags.append(pageTags)
    }
    for (index, page) in range.enumerated() {
      if pages[page]?.access.isWritableExecutable == true { writableExecutable -= 1 }
      if access.isWritableExecutable { writableExecutable += 1 }
      pages[page]?.access = access
      pages[page]?.tags = tagged ? tags[index] : nil
    }
    monitor.unlock()
    invalidate(range)
    return true
  }

  /// Translation invalidation by inter-processor interrupt (section 18.3).
  private func invalidate(_ range: Range<UInt>) {
    let identity = identity
    machine.remoteCallAll(wait: true) { [machine] index in
      machine.cpus[index].invalidate(space: identity, pages: range)
    }
  }

  /// The page's translation, or nil when it is unmapped or its host page
  /// is poisoned: consuming poison is a failed access, never bad data.
  func walk(_ page: UInt) -> HostedTranslation? {
    monitor.lock()
    let found = pages[page]
    monitor.unlock()
    guard let found, machine.memoryErrors.poisonedCount.loadAcquire() != 0 else { return found }
    return machine.memoryErrors.isPoisoned(found.host) ? nil : found
  }
}

extension HostedCPU {
  func invalidate(space: UInt64, pages: Range<UInt>) {
    if pages.count >= HostedTLB.slots {
      for index in 0..<HostedTLB.slots where tlb.entries[index].space == space {
        tlb.entries[index].space = 0
      }
      return
    }
    for page in pages {
      let slot = Int(page) & (HostedTLB.slots - 1)
      if tlb.entries[slot].space == space, tlb.entries[slot].page == page { tlb.entries[slot].space = 0 }
    }
  }

  func translate(_ space: HostedAddressSpace, page: UInt) -> HostedTranslation? {
    let slot = Int(page) & (HostedTLB.slots - 1)
    let epoch = space.machine.memoryErrors.epoch.loadAcquire()
    if tlb.epoch != epoch {
      // A page was poisoned since the cache was filled (section 18.5).
      tlb.flushAll()
      tlb.epoch = epoch
    }
    if tlb.entries[slot].space == space.identity, tlb.entries[slot].page == page {
      tlb.hits &+= 1
      return tlb.entries[slot].translation
    }
    tlb.misses &+= 1
    guard let found = space.walk(page) else { return nil }
    tlb.entries[slot] = HostedTLBEntry(space: space.identity, page: page, translation: found)
    return found
  }
}

extension HostedMachine {
  /// Makes `space` the calling CPU's user address space; nil leaves the
  /// CPU with none. Cached translations are tagged by space, so nothing is
  /// flushed. False when the caller executes for no CPU or the space
  /// belongs to another machine.
  @discardableResult
  public func activate(_ space: HostedAddressSpace?) -> Bool {
    guard let cpu = current() else { return false }
    if let space, space.machine !== self { return false }
    cpu.space = space
    return true
  }

  /// The calling CPU's active user address space.
  public var activeAddressSpace: HostedAddressSpace? { current()?.space }

  /// Translation-cache hits and misses of the calling CPU.
  public var translationCacheCounts: (hits: UInt64, misses: UInt64) {
    guard let cpu = current() else { return (0, 0) }
    return (cpu.tlb.hits, cpu.tlb.misses)
  }
}

/// Checked access to the calling CPU's active user address space, in the
/// shape the system-call layer's user-copy boundary takes
/// (`UserCopyPrimitive` in tarwin-syscall). Every accessor fails, without
/// touching memory, for an address that is unmapped, lacks the access, or
/// lies outside the user half, and when the caller executes for no CPU or
/// its CPU has no active space. While the CPU checks user tags (section
/// 13.11) a pointer's top byte is its tag, not address, and an access to a
/// `.tagged` page whose tag differs fails like any other bad address, with
/// the mismatch recorded for `takeTagFault`.
public struct HostedUserCopy: Sendable {
  public let machine: HostedMachine
  public init(machine: HostedMachine) { self.machine = machine }

  /// The host address of `count` bytes at `address`, which lie in one page.
  func pointer(
    _ address: UInt64, _ need: HostedUserAccess, count: Int = 1
  ) -> UnsafeMutableRawPointer? {
    guard let cpu = machine.current(), let space = cpu.space else { return nil }
    let mode = cpu.tagging.userMode
    var untagged = address
    if address >> HostedMemoryTag.shift != 0 {
      guard mode != .disabled else { return nil }
      untagged = HostedMemoryTag.address(of: address)
    }
    guard untagged < UInt64(HostedAddressSpace.userLimit) else { return nil }
    let user = UInt(untagged)
    guard let found = cpu.translate(space, page: user >> UInt(space.pageShift)),
      found.access.contains(need)
    else { return nil }
    let offset = user & UInt(space.pageBytes - 1)
    if mode != .disabled, let tags = found.tags {
      let tag = HostedMemoryTag.tag(of: address)
      if let memoryTag = cpu.mismatch(tags, offset: Int(offset), count: count, tag: tag) {
        cpu.recordTagFault(
          HostedTagFault(
            address: address, access: need == .read ? .read : .write, pointerTag: tag,
            memoryTag: memoryTag, origin: .kernel, synchronous: true))
        return nil
      }
    }
    return UnsafeMutableRawPointer(bitPattern: found.host + offset)
  }

  public func loadUserByte(from address: UInt64) -> UInt8? {
    pointer(address, .read)?.load(as: UInt8.self)
  }

  public func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    guard let target = pointer(address, .write) else { return false }
    target.storeBytes(of: value, as: UInt8.self)
    return true
  }

  /// Loads eight little-endian bytes. All eight must be readable.
  public func loadUserWord(from address: UInt64) -> UInt64? {
    guard address <= UInt64.max - 7 else { return nil }
    if address & 7 == 0, let source = pointer(address, .read, count: 8) {
      return UInt64(littleEndian: source.load(as: UInt64.self))
    }
    var value: UInt64 = 0
    for offset in 0..<8 as Range<UInt64> {
      guard let byte = loadUserByte(from: address + offset) else { return nil }
      value |= UInt64(byte) << (offset * 8)
    }
    return value
  }

  /// Stores eight little-endian bytes. Nothing is written unless all eight
  /// are writable.
  public func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
    guard address <= UInt64.max - 7 else { return false }
    if address & 7 == 0 {
      guard let target = pointer(address, .write, count: 8) else { return false }
      target.storeBytes(of: value.littleEndian, as: UInt64.self)
      return true
    }
    guard pointer(address, .write) != nil, pointer(address + 7, .write) != nil else { return false }
    for offset in 0..<8 as Range<UInt64> {
      _ = storeUserByte(UInt8(truncatingIfNeeded: value >> (offset * 8)), to: address + offset)
    }
    return true
  }

  /// Copies user memory into a kernel buffer, a page at a time. False when
  /// any byte is unreadable; the kernel buffer's contents are then unspecified.
  public func copyIn(from address: UInt64, to buffer: UnsafeMutableRawBufferPointer) -> Bool {
    transfer(address, buffer.count, .read) { user, offset, count in
      buffer.baseAddress?.advanced(by: offset).copyMemory(from: user, byteCount: count)
    }
  }

  /// Copies a kernel buffer into user memory, a page at a time. False when
  /// any byte is unwritable; nothing is written then.
  public func copyOut(_ buffer: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    guard transfer(address, buffer.count, .write, { _, _, _ in }) else { return false }
    return transfer(address, buffer.count, .write) { user, offset, count in
      if let source = buffer.baseAddress { user.copyMemory(from: source + offset, byteCount: count) }
    }
  }

  /// The boundary's bulk load (`UserCopyPrimitive.loadUserBytes`): fills
  /// kernel storage from user memory in one pass, a page at a time. False
  /// when any byte is unreadable; the destination is then unspecified.
  public func loadUserBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    copyIn(from: address, to: destination)
  }

  /// The boundary's bulk store (`UserCopyPrimitive.storeUserBytes`): writes
  /// kernel storage to user memory in one pass, a page at a time, as a
  /// hardware copy routine does. It stops at the first page it may not
  /// write, so the pages before that one have been written when it returns
  /// false; `copyOut` is the store that writes nothing when it is refused.
  public func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    transfer(address, source.count, .write) { user, offset, count in
      if let base = source.baseAddress { user.copyMemory(from: base + offset, byteCount: count) }
    }
  }

  private func transfer(
    _ address: UInt64, _ count: Int, _ need: HostedUserAccess,
    _ body: (UnsafeMutableRawPointer, Int, Int) -> Void
  ) -> Bool {
    guard count > 0 else { return true }
    guard let space = machine.current()?.space,
      UInt64(count) <= UInt64(HostedAddressSpace.userLimit), address <= UInt64.max - UInt64(count)
    else { return false }
    let page = UInt64(space.pageBytes)
    var done = 0
    while done < count {
      let at = address + UInt64(done)
      let chunk = min(count - done, Int(page - (at & (page - 1))))
      guard let user = pointer(at, need, count: chunk) else { return false }
      body(user, done, chunk)
      done += chunk
    }
    return true
  }
}
