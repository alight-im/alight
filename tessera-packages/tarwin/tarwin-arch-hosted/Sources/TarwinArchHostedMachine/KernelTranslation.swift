import KCore

// Translation the kernel maintains itself (section 18.3): tables the
// kernel edits, a per-CPU translation cache tagged by address-space
// identifier, and invalidation that happens only when the kernel asks for
// it. `HostedAddressSpace` invalidates for its caller; this is the
// hardware under a kernel that does its own, so a missing invalidation, a
// missing shootdown or a reused identifier shows as it would on hardware.

/// The page tables of one address space, edited by the kernel. No edit
/// touches any CPU's translation cache.
public final class HostedTranslationTable: @unchecked Sendable {
  public let pageBytes: Int
  fileprivate let pageShift: UInt64
  private let lock = HostMonitor()
  private var pages: [UInt64: HostedTranslation] = [:]

  fileprivate init(pageBytes: Int) {
    self.pageBytes = pageBytes
    pageShift = UInt64(pageBytes.trailingZeroBitCount)
  }

  private func range(_ address: UInt64, _ pageCount: Int) -> (first: UInt64, count: UInt64)? {
    let limit = UInt64(HostedAddressSpace.userLimit)
    guard
      pageCount > 0, address & UInt64(pageBytes - 1) == 0, address < limit,
      UInt64(pageCount) <= (limit - address) >> pageShift
    else { return nil }
    return (address >> pageShift, UInt64(pageCount))
  }

  /// Maps whole host pages at a user address. Refused, with nothing
  /// mapped, over a page that is already mapped: a live translation is
  /// never replaced by another, it is unmapped and invalidated first.
  @discardableResult
  public func map(
    _ address: UInt64, host: UnsafeMutableRawPointer, pageCount: Int, access: HostedUserAccess
  ) -> Bool {
    let hostBase = UInt(bitPattern: host)
    guard
      let range = range(address, pageCount), access.isValid, !access.isEmpty,
      hostBase & UInt(pageBytes - 1) == 0,
      UInt(pageCount) <= (UInt.max - hostBase) / UInt(pageBytes)
    else { return false }
    return lock.withLock {
      for offset in 0..<range.count where pages[range.first + offset] != nil { return false }
      for offset in 0..<range.count {
        pages[range.first + offset] = HostedTranslation(
          host: hostBase + UInt(offset) * UInt(pageBytes), access: access)
      }
      return true
    }
  }

  /// Unmaps a range, skipping pages that are not mapped; returns how many
  /// were, nil for a bad range.
  @discardableResult
  public func unmap(_ address: UInt64, pageCount: Int) -> Int? {
    guard let range = range(address, pageCount) else { return nil }
    return lock.withLock {
      var removed = 0
      for offset in 0..<range.count where pages.removeValue(forKey: range.first + offset) != nil {
        removed += 1
      }
      return removed
    }
  }

  /// Changes the access of every mapped page in a range; false, changing
  /// nothing, when a page of it is not mapped.
  @discardableResult
  public func protect(_ address: UInt64, pageCount: Int, access: HostedUserAccess) -> Bool {
    guard let range = range(address, pageCount), access.isValid, !access.isEmpty else {
      return false
    }
    return lock.withLock {
      for offset in 0..<range.count where pages[range.first + offset] == nil { return false }
      for offset in 0..<range.count { pages[range.first + offset]?.access = access }
      return true
    }
  }

  /// Unmaps everything, as when the address space is destroyed.
  public func removeAll() { lock.withLock { pages = [:] } }

  public var mappedPageCount: Int { lock.withLock { pages.count } }

  fileprivate func walk(_ page: UInt64) -> HostedTranslation? { lock.withLock { pages[page] } }
}

/// The translation hardware of a machine's CPUs.
///
/// A CPU translates through the table and identifier it last installed.
/// What it has cached is found by identifier and page alone, whichever
/// table it came from, and stays until an invalidation names it: locally,
/// by broadcast where the unit has it, or by the kernel running the local
/// one on each CPU with an inter-processor interrupt.
public final class HostedTranslationUnit: @unchecked Sendable {
  public let machine: HostedMachine
  public let pageBytes: Int
  /// Identifiers are `0 ..< identifierCount`.
  public let identifierCount: Int
  /// Whether the unit has broadcast invalidation.
  public let hasBroadcast: Bool
  private let pageShift: UInt64

  private struct Entry {
    var valid = false
    var identifier: UInt16 = 0
    var page: UInt64 = 0
    var translation = HostedTranslation(host: 0, access: [])
    var table: HostedTranslationTable?
  }

  private final class Processor {
    let lock = HostMonitor()
    var table: HostedTranslationTable?
    var identifier: UInt16 = 0
    var entries: [Entry]
    var hits: UInt64 = 0
    var misses: UInt64 = 0
    init(entryCount: Int) { entries = [Entry](repeating: Entry(), count: entryCount) }

    func slot(_ identifier: UInt16, _ page: UInt64) -> Int {
      Int(truncatingIfNeeded: (page ^ (UInt64(identifier) &* 0x9E37_79B9)) & UInt64(entries.count - 1))
    }

    func flushAll() {
      for index in entries.indices { entries[index] = Entry() }
    }

    func flush(identifier: UInt16) {
      for index in entries.indices where entries[index].valid && entries[index].identifier == identifier {
        entries[index] = Entry()
      }
    }

    /// Costs the smaller of the range and the cache.
    func flush(identifier: UInt16, firstPage: UInt64, pageCount: UInt64) {
      if pageCount >= UInt64(entries.count) {
        for index in entries.indices
        where entries[index].valid && entries[index].identifier == identifier
          && entries[index].page &- firstPage < pageCount
        {
          entries[index] = Entry()
        }
      } else {
        for offset in 0..<pageCount {
          let index = slot(identifier, firstPage + offset)
          if entries[index].valid, entries[index].identifier == identifier,
            entries[index].page == firstPage + offset
          {
            entries[index] = Entry()
          }
        }
      }
    }
  }
  private let processors: [Processor]

  /// `cacheEntries` is the size of each CPU's translation cache, a power
  /// of two. Nil for a size the unit cannot have.
  public init?(
    machine: HostedMachine, identifierBits: Int = 16, cacheEntries: Int = 256,
    broadcast: Bool = true
  ) {
    guard
      identifierBits >= 1, identifierBits <= 16, cacheEntries > 0, cacheEntries <= 1 << 16,
      cacheEntries & (cacheEntries - 1) == 0
    else { return nil }
    self.machine = machine
    pageBytes = hostPageBytes()
    pageShift = UInt64(pageBytes.trailingZeroBitCount)
    identifierCount = 1 << identifierBits
    hasBroadcast = broadcast
    processors = (0..<machine.cpuCount).map { _ in Processor(entryCount: cacheEntries) }
  }

  /// A new, empty set of page tables.
  public func makeTable() -> HostedTranslationTable { HostedTranslationTable(pageBytes: pageBytes) }

  private func current() -> Processor? {
    guard let cpu = machine.currentCPU else { return nil }
    return processors[cpu]
  }

  // MARK: Switching

  /// Makes `table`, under `identifier`, what the calling CPU translates
  /// through; nil leaves it with no user translation. With `flushLocal`
  /// the CPU first drops everything it has cached. Nothing else is
  /// dropped: translations cached under the identifier are used again,
  /// whichever table they were read from. False when the caller executes
  /// for no CPU or the identifier is not one the unit has.
  @discardableResult
  public func install(
    _ table: HostedTranslationTable?, identifier: UInt16, flushLocal: Bool = false
  ) -> Bool {
    guard let processor = current(), Int(identifier) < identifierCount else { return false }
    processor.lock.withLock {
      if flushLocal { processor.flushAll() }
      processor.table = table
      processor.identifier = identifier
    }
    return true
  }

  // MARK: Invalidation

  private func pages(_ address: UInt64, _ pageCount: Int) -> (first: UInt64, count: UInt64)? {
    let limit = UInt64(HostedAddressSpace.userLimit)
    guard
      pageCount > 0, address & UInt64(pageBytes - 1) == 0, address < limit,
      UInt64(pageCount) <= (limit - address) >> pageShift
    else { return nil }
    return (address >> pageShift, UInt64(pageCount))
  }

  /// Drops the calling CPU's cached translations of a range under an
  /// identifier.
  @discardableResult
  public func invalidateLocal(identifier: UInt16, address: UInt64, pageCount: Int) -> Bool {
    guard let processor = current(), let range = pages(address, pageCount) else { return false }
    processor.lock.withLock {
      processor.flush(identifier: identifier, firstPage: range.first, pageCount: range.count)
    }
    return true
  }

  /// Drops everything the calling CPU has cached under an identifier.
  @discardableResult
  public func invalidateLocal(identifier: UInt16) -> Bool {
    guard let processor = current() else { return false }
    processor.lock.withLock { processor.flush(identifier: identifier) }
    return true
  }

  /// Drops everything the calling CPU has cached.
  @discardableResult
  public func invalidateLocalAll() -> Bool {
    guard let processor = current() else { return false }
    processor.lock.withLock { processor.flushAll() }
    return true
  }

  /// Drops every CPU's cached translations of a range under an
  /// identifier. Accesses in flight on other CPUs have ended when this
  /// returns. False, having done nothing, on a unit without broadcast
  /// invalidation: the kernel then reaches the other CPUs itself.
  @discardableResult
  public func invalidateBroadcast(identifier: UInt16, address: UInt64, pageCount: Int) -> Bool {
    guard hasBroadcast, let range = pages(address, pageCount) else { return false }
    for processor in processors {
      processor.lock.withLock {
        processor.flush(identifier: identifier, firstPage: range.first, pageCount: range.count)
      }
    }
    return true
  }

  /// Drops everything any CPU has cached under an identifier; false on a
  /// unit without broadcast invalidation.
  @discardableResult
  public func invalidateBroadcast(identifier: UInt16) -> Bool {
    guard hasBroadcast else { return false }
    for processor in processors {
      processor.lock.withLock { processor.flush(identifier: identifier) }
    }
    return true
  }

  // MARK: Access

  /// Under the processor's lock. A cached translation without the access
  /// asked for is walked again.
  private func translate(
    _ processor: Processor, page: UInt64, need: HostedUserAccess
  ) -> UInt? {
    let slot = processor.slot(processor.identifier, page)
    let entry = processor.entries[slot]
    if entry.valid, entry.identifier == processor.identifier, entry.page == page,
      entry.translation.access.contains(need)
    {
      processor.hits &+= 1
      return entry.translation.host
    }
    processor.misses &+= 1
    guard let table = processor.table, let walked = table.walk(page),
      walked.access.contains(need)
    else { return nil }
    processor.entries[slot] = Entry(
      valid: true, identifier: processor.identifier, page: page, translation: walked,
      table: table)
    return walked.host
  }

  private func transfer(
    _ processor: Processor, _ address: UInt64, _ count: Int, _ need: HostedUserAccess,
    _ body: (UnsafeMutableRawPointer, Int, Int) -> Void
  ) -> Bool {
    var done = 0
    while done < count {
      let at = address + UInt64(done)
      guard let host = translate(processor, page: at >> pageShift, need: need) else { return false }
      let within = Int(at & UInt64(pageBytes - 1))
      let chunk = min(count - done, pageBytes - within)
      body(UnsafeMutableRawPointer(bitPattern: host + UInt(within))!, done, chunk)
      done += chunk
    }
    return true
  }

  private func access(
    _ address: UInt64, _ count: Int, _ body: (Processor) -> Bool
  ) -> Bool {
    guard let processor = current() else { return false }
    guard count > 0 else { return true }
    let limit = UInt64(HostedAddressSpace.userLimit)
    guard address < limit, UInt64(count) <= limit - address else { return false }
    return processor.lock.withLock { body(processor) }
  }

  /// Copies user memory into a kernel buffer through the calling CPU's
  /// translation. False when any byte is unreadable; the buffer's
  /// contents are then unspecified.
  public func copyIn(from address: UInt64, to buffer: UnsafeMutableRawBufferPointer) -> Bool {
    access(address, buffer.count) { processor in
      transfer(processor, address, buffer.count, .read) { user, offset, count in
        buffer.baseAddress?.advanced(by: offset).copyMemory(from: user, byteCount: count)
      }
    }
  }

  /// Copies a kernel buffer into user memory through the calling CPU's
  /// translation. False when any byte is unwritable; nothing is written
  /// then.
  public func copyOut(_ buffer: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    access(address, buffer.count) { processor in
      guard transfer(processor, address, buffer.count, .write, { _, _, _ in }) else { return false }
      return transfer(processor, address, buffer.count, .write) { user, offset, count in
        if let source = buffer.baseAddress { user.copyMemory(from: source + offset, byteCount: count) }
      }
    }
  }

  // MARK: Inspection

  /// Translation-cache hits and misses of the calling CPU.
  public var translationCacheCounts: (hits: UInt64, misses: UInt64) {
    guard let processor = current() else { return (0, 0) }
    return processor.lock.withLock { (processor.hits, processor.misses) }
  }

  /// How many translations a CPU has cached that the table they were read
  /// from no longer holds. While any CPU has one, the page it names can
  /// still be reached and must not be reused. This reads the whole cache:
  /// it is for a test to assert on, not something a kernel calls.
  public func staleTranslationCount(cpu: Int) -> Int? {
    guard cpu >= 0, cpu < processors.count else { return nil }
    let processor = processors[cpu]
    return processor.lock.withLock {
      var count = 0
      for entry in processor.entries where entry.valid {
        let now = entry.table?.walk(entry.page)
        if now?.host != entry.translation.host || now?.access != entry.translation.access {
          count += 1
        }
      }
      return count
    }
  }

  /// The sum of `staleTranslationCount(cpu:)` over every CPU.
  public var staleTranslationCount: Int {
    var count = 0
    for cpu in processors.indices { count += staleTranslationCount(cpu: cpu) ?? 0 }
    return count
  }
}
