import KCore

/// How bad a reported memory error is (section 18.5). An error the hardware
/// deferred or poisoned instead of correcting is `uncorrected`.
public enum HostedMemoryErrorSeverity: UInt8, Equatable, Sendable {
  case corrected = 0
  case uncorrected = 1
}

/// Who holds the page an error was reported for.
public enum HostedMemoryErrorOwnership: UInt8, Equatable, Sendable {
  /// Every holder is a user mapping in a `HostedAddressSpace`.
  case userOnly = 0
  /// The kernel declared the page its own (`declareKernelMemory`).
  case kernel = 1
  /// Nothing the machine knows of holds the page.
  case unknown = 2
}

/// One error the hosted hardware recorded, as the kernel reads it from the
/// machine's error-record bank.
public struct HostedMemoryErrorRecord: Equatable, Sendable {
  public let severity: HostedMemoryErrorSeverity
  /// The page-aligned host address of the page in error; nil when the
  /// hardware could not locate the error.
  public let hostPage: UInt?
  /// The order errors were reported in on this machine, from one.
  public let sequence: UInt64
}

/// What section 18.5 requires for one error. The hosted port states it; the
/// kernel above carries it out.
public struct HostedMemoryErrorAction: Equatable, Sendable {
  public let hostPage: UInt?
  /// The page's corrected-error count was advanced.
  public let countCorrected: Bool
  public let retirePage: Bool
  /// The processes mapping the page are to be terminated.
  public let terminateUserMappings: Bool
  public let panic: Bool
  /// A corrected error that names no page: nothing to count or retire.
  public let diagnosticOnly: Bool

  public init(
    hostPage: UInt?, countCorrected: Bool = false, retirePage: Bool = false,
    terminateUserMappings: Bool = false, panic: Bool = false, diagnosticOnly: Bool = false
  ) {
    self.hostPage = hostPage
    self.countCorrected = countCorrected
    self.retirePage = retirePage
    self.terminateUserMappings = terminateUserMappings
    self.panic = panic
    self.diagnosticOnly = diagnosticOnly
  }
}

/// Section 18.5 as a function of the evidence. `correctedErrorCount` is the
/// page's count before this error. Nil for a zero threshold, which would
/// retire every page on its first corrected error by mistake rather than
/// by policy.
public func hostedMemoryErrorAction(
  severity: HostedMemoryErrorSeverity, hostPage: UInt?,
  ownership: HostedMemoryErrorOwnership, correctedErrorCount: UInt64,
  retirementThreshold: UInt64
) -> HostedMemoryErrorAction? {
  guard retirementThreshold != 0 else { return nil }
  if severity == .uncorrected {
    // Only a page proven to be held by user mappings alone can be contained.
    guard let hostPage, ownership == .userOnly else {
      return HostedMemoryErrorAction(hostPage: hostPage, panic: true)
    }
    return HostedMemoryErrorAction(hostPage: hostPage, retirePage: true, terminateUserMappings: true)
  }
  guard let hostPage else { return HostedMemoryErrorAction(hostPage: nil, diagnosticOnly: true) }
  let count = correctedErrorCount == .max ? UInt64.max : correctedErrorCount + 1
  return HostedMemoryErrorAction(
    hostPage: hostPage, countCorrected: true, retirePage: count >= retirementThreshold)
}

/// One user mapping of a host page.
public struct HostedPageMapper: Equatable, Hashable, Sendable {
  /// `HostedAddressSpace.identity` of the mapping space.
  public let spaceIdentity: UInt64
  /// The page-aligned user address the page is mapped at.
  public let userAddress: UInt
}

/// The user mappings of one host page. Almost every page has one; a page
/// shared widely keeps a set, so adding and removing a mapping cost the
/// same however many there are.
enum HostedMappers {
  case one(HostedPageMapper)
  case many(Set<HostedPageMapper>)

  var all: [HostedPageMapper] {
    switch self {
    case .one(let mapper): return [mapper]
    case .many(let mappers): return Array(mappers)
    }
  }

  mutating func add(_ mapper: HostedPageMapper) {
    switch self {
    case .one(let first):
      if first != mapper { self = .many([first, mapper]) }
    case .many(var mappers):
      // Drop the enum's reference first, so the set is mutated in place.
      self = .one(mapper)
      mappers.insert(mapper)
      self = .many(mappers)
    }
  }

  /// False when the last mapper was removed and the entry should go.
  mutating func remove(_ mapper: HostedPageMapper) -> Bool {
    switch self {
    case .one(let only):
      return only != mapper
    case .many(var mappers):
      self = .one(mapper)
      mappers.remove(mapper)
      if mappers.count == 1, let last = mappers.first {
        self = .one(last)
      } else {
        self = .many(mappers)
      }
      return !mappers.isEmpty
    }
  }
}

private struct WeakSpace {
  weak var space: HostedAddressSpace?
}

/// The machine's memory-error hardware and the page bookkeeping section
/// 18.5 needs: the error-record bank, per-page corrected counts, poisoned
/// and retired pages, which host pages the kernel holds, and which user
/// mappings hold each host page. Everything is guarded by `monitor`, which
/// is taken after a space's own lock, never before it.
final class HostedMemoryErrorState: @unchecked Sendable {
  /// Records the bank holds before it overflows.
  static let bankCapacity = 64

  let monitor = HostMonitor()
  /// Bumped whenever cached translations may name a poisoned page; each
  /// CPU drops its cache when it sees a new value.
  let epoch = KernelAtomicUInt64(0)
  /// Nonzero once any page is poisoned, so a page walk on a healthy
  /// machine pays one load.
  let poisonedCount = KernelAtomicUInt64(0)

  private var bank: [HostedMemoryErrorRecord] = []
  private var bankHead = 0
  private var sequence: UInt64 = 0
  private var lostCorrected: UInt64 = 0
  private var lostUncorrected: UInt64 = 0
  private var corrected: [UInt: UInt64] = [:]
  private var poisoned: Set<UInt> = []
  private var retired: Set<UInt> = []
  /// Kernel-held host ranges, sorted and disjoint, as page-aligned bounds.
  private var kernel: [Range<UInt>] = []
  private var mappers: [UInt: HostedMappers] = [:]
  private var spaces: [UInt64: WeakSpace] = [:]

  init() { bank.reserveCapacity(Self.bankCapacity) }

  // MARK: The record bank

  /// Records one error. A full bank drops an arriving corrected error and
  /// gives an arriving uncorrected error the place of the oldest corrected
  /// record; only a bank full of uncorrected records loses one. Returns
  /// whether the error was recorded.
  func record(_ severity: HostedMemoryErrorSeverity, hostPage: UInt?) -> Bool {
    monitor.lock()
    defer { monitor.unlock() }
    sequence &+= 1
    let record = HostedMemoryErrorRecord(severity: severity, hostPage: hostPage, sequence: sequence)
    if severity == .uncorrected, let hostPage, poisoned.insert(hostPage).inserted {
      _ = poisonedCount.wrappingAddRelease(1)
      _ = epoch.wrappingAddRelease(1)
    }
    if bank.count - bankHead < Self.bankCapacity {
      if bankHead != 0, bank.count == bank.capacity {
        bank.removeFirst(bankHead)
        bankHead = 0
      }
      bank.append(record)
      return true
    }
    guard severity == .uncorrected else {
      lostCorrected &+= 1
      return false
    }
    guard let victim = bank[bankHead...].firstIndex(where: { $0.severity == .corrected }) else {
      lostUncorrected &+= 1
      return false
    }
    lostCorrected &+= 1
    bank.remove(at: victim)
    bank.append(record)
    return true
  }

  func take() -> HostedMemoryErrorRecord? {
    monitor.lock()
    defer { monitor.unlock() }
    guard bankHead < bank.count else { return nil }
    let record = bank[bankHead]
    bankHead += 1
    if bankHead == bank.count {
      bank.removeAll(keepingCapacity: true)
      bankHead = 0
    }
    return record
  }

  var pendingCount: Int { monitor.withLock { bank.count - bankHead } }
  var lost: (corrected: UInt64, uncorrected: UInt64) {
    monitor.withLock { (lostCorrected, lostUncorrected) }
  }

  // MARK: Pages

  func isPoisoned(_ hostPage: UInt) -> Bool { monitor.withLock { poisoned.contains(hostPage) } }
  func isRetired(_ hostPage: UInt) -> Bool { monitor.withLock { retired.contains(hostPage) } }
  var retiredCount: Int { monitor.withLock { retired.count } }
  func correctedCount(_ hostPage: UInt) -> UInt64 { monitor.withLock { corrected[hostPage] ?? 0 } }

  private func kernelIndex(_ hostPage: UInt) -> Int {
    // The first range whose end lies above the page.
    var low = 0
    var high = kernel.count
    while low < high {
      let middle = (low + high) / 2
      if kernel[middle].upperBound <= hostPage { low = middle + 1 } else { high = middle }
    }
    return low
  }

  private func ownershipLocked(_ hostPage: UInt) -> HostedMemoryErrorOwnership {
    let index = kernelIndex(hostPage)
    if index < kernel.count, kernel[index].contains(hostPage) { return .kernel }
    return mappers[hostPage] == nil ? .unknown : .userOnly
  }

  func ownership(_ hostPage: UInt) -> HostedMemoryErrorOwnership {
    monitor.withLock { ownershipLocked(hostPage) }
  }

  func declareKernel(_ range: Range<UInt>) -> Bool {
    monitor.lock()
    defer { monitor.unlock() }
    let index = kernelIndex(range.lowerBound)
    if index < kernel.count, kernel[index].lowerBound < range.upperBound { return false }
    kernel.insert(range, at: index)
    return true
  }

  func releaseKernel(_ range: Range<UInt>) -> Bool {
    monitor.lock()
    defer { monitor.unlock() }
    let index = kernelIndex(range.lowerBound)
    guard index < kernel.count, kernel[index] == range else { return false }
    kernel.remove(at: index)
    return true
  }

  /// Applies section 18.5 to a record and advances the page's corrected
  /// count when the action counts it.
  func resolve(_ record: HostedMemoryErrorRecord, threshold: UInt64) -> HostedMemoryErrorAction? {
    monitor.lock()
    defer { monitor.unlock() }
    let prior = record.hostPage.map { corrected[$0] ?? 0 } ?? 0
    let owner = record.hostPage.map { ownershipLocked($0) } ?? .unknown
    guard
      let action = hostedMemoryErrorAction(
        severity: record.severity, hostPage: record.hostPage, ownership: owner,
        correctedErrorCount: prior, retirementThreshold: threshold)
    else { return nil }
    if action.countCorrected, let page = action.hostPage, prior != .max { corrected[page] = prior + 1 }
    return action
  }

  /// Marks the page retired and returns the spaces that still map it.
  /// Nil when it was retired before.
  func beginRetirement(_ hostPage: UInt) -> [(HostedAddressSpace?, HostedPageMapper)]? {
    monitor.lock()
    defer { monitor.unlock() }
    guard retired.insert(hostPage).inserted else { return nil }
    corrected[hostPage] = nil
    return (mappers[hostPage]?.all ?? []).map { (spaces[$0.spaceIdentity]?.space, $0) }
  }

  // MARK: User mappings

  func register(_ space: HostedAddressSpace) {
    monitor.withLock { spaces[space.identity] = WeakSpace(space: space) }
  }

  /// Records that `space` maps `count` host pages from `host` at user page
  /// addresses from `user`. False, changing nothing, when any of the host
  /// pages is retired.
  func addMappings(space: UInt64, user: UInt, host: UInt, count: Int, pageBytes: UInt) -> Bool {
    monitor.lock()
    defer { monitor.unlock() }
    if !retired.isEmpty {
      for index in 0..<UInt(count) where retired.contains(host + index * pageBytes) { return false }
    }
    for index in 0..<UInt(count) {
      let mapper = HostedPageMapper(spaceIdentity: space, userAddress: user + index * pageBytes)
      let page = host + index * pageBytes
      if mappers[page]?.add(mapper) == nil { mappers[page] = .one(mapper) }
    }
    return true
  }

  func removeMappings(space: UInt64, _ removed: [(user: UInt, host: UInt)]) {
    guard !removed.isEmpty else { return }
    monitor.lock()
    for (user, host) in removed {
      if mappers[host]?.remove(HostedPageMapper(spaceIdentity: space, userAddress: user)) == false {
        mappers[host] = nil
      }
    }
    monitor.unlock()
  }

  func unregister(space: UInt64, _ remaining: [(user: UInt, host: UInt)]) {
    removeMappings(space: space, remaining)
    monitor.withLock { spaces[space] = nil }
  }

  func mappersOf(_ hostPage: UInt) -> [HostedPageMapper] {
    monitor.withLock { mappers[hostPage]?.all ?? [] }
  }
}

extension HostedMachine {
  private func hostPage(_ address: UInt) -> UInt { address & ~UInt(hostPageBytes() - 1) }

  private func kernelRange(_ host: UnsafeRawPointer, _ pageCount: Int) -> Range<UInt>? {
    let page = UInt(hostPageBytes())
    let start = UInt(bitPattern: host)
    guard start & (page - 1) == 0, pageCount > 0, UInt(pageCount) <= (UInt.max - start) / page
    else { return nil }
    return start..<(start + UInt(pageCount) * page)
  }

  // MARK: The hardware side

  /// The hosted hardware reports a memory error in the page holding
  /// `address`; nil is an error the hardware could not locate. An
  /// uncorrected error poisons its page from this moment (checked user
  /// access to it fails) and raises a machine check, which no mask holds
  /// back; a corrected error raises the ordinary error interrupt. The
  /// interrupt goes to `cpu`, or to the lowest online CPU, or stays
  /// pending on CPU 0 until one comes online. False when the record bank
  /// had no room for the error (see `memoryErrorsLost`); the interrupt is
  /// raised all the same, as an overflowing bank still signals.
  @discardableResult
  public func injectMemoryError(
    at address: UInt?, severity: HostedMemoryErrorSeverity, cpu: Int? = nil
  ) -> Bool {
    if let cpu, cpu < 0 || cpu >= cpuCount { return false }
    let recorded = memoryErrors.record(severity, hostPage: address.map(hostPage))
    let target = cpu ?? (0..<cpuCount).first(where: isOnline) ?? 0
    if severity == .uncorrected {
      cpus[target].post(Self.machineCheckVector, nonMaskable: true)
    } else {
      cpus[target].post(Self.correctedErrorVector, nonMaskable: false)
    }
    return recorded
  }

  // MARK: The kernel side

  /// Takes the oldest unread error record, or nil when the bank is empty.
  /// A handler drains the bank: several errors may share one interrupt.
  public func takeMemoryErrorRecord() -> HostedMemoryErrorRecord? { memoryErrors.take() }

  /// Records waiting in the bank.
  public var pendingMemoryErrorCount: Int { memoryErrors.pendingCount }

  /// Errors the full bank could not record. A lost uncorrected error
  /// names no page, so the kernel cannot contain it.
  public var memoryErrorsLost: (corrected: UInt64, uncorrected: UInt64) { memoryErrors.lost }

  /// Declares host pages kernel memory, so an uncorrected error in them is
  /// a kernel error whoever else maps them. False for a misaligned or
  /// empty range, or one overlapping an earlier declaration.
  public func declareKernelMemory(host: UnsafeRawPointer, pageCount: Int) -> Bool {
    guard let range = kernelRange(host, pageCount) else { return false }
    return memoryErrors.declareKernel(range)
  }

  /// Withdraws exactly one earlier declaration.
  public func releaseKernelMemory(host: UnsafeRawPointer, pageCount: Int) -> Bool {
    guard let range = kernelRange(host, pageCount) else { return false }
    return memoryErrors.releaseKernel(range)
  }

  /// Who holds the page containing a host address.
  public func memoryErrorOwnership(ofHostAddress address: UInt) -> HostedMemoryErrorOwnership {
    memoryErrors.ownership(hostPage(address))
  }

  /// The user mappings of the page containing a host address: the
  /// processes section 18.5 terminates for an uncorrected error in it.
  public func userMappers(ofHostAddress address: UInt) -> [HostedPageMapper] {
    memoryErrors.mappersOf(hostPage(address))
  }

  /// Decides what section 18.5 requires for a record, from who holds the
  /// page now and its corrected count, and advances that count for a
  /// corrected error. A page is retired once its count reaches
  /// `retirementThreshold`. Nil for a zero threshold.
  public func resolveMemoryError(
    _ record: HostedMemoryErrorRecord, retirementThreshold: UInt64
  ) -> HostedMemoryErrorAction? {
    memoryErrors.resolve(record, threshold: retirementThreshold)
  }

  /// Corrected errors counted against the page containing a host address.
  public func correctedErrorCount(ofHostAddress address: UInt) -> UInt64 {
    memoryErrors.correctedCount(hostPage(address))
  }

  /// Retires the page containing a host address: every user mapping of it
  /// is removed and invalidated on every online CPU before this returns,
  /// and it can never be mapped again on this machine. Returns the
  /// mappings removed; nil when the page was retired before.
  public func retirePage(atHostAddress address: UInt) -> [HostedPageMapper]? {
    let page = hostPage(address)
    guard let holders = memoryErrors.beginRetirement(page) else { return nil }
    var removed: [HostedPageMapper] = []
    for (space, mapper) in holders {
      if let space, space.dropRetired(userAddress: mapper.userAddress, host: page) {
        removed.append(mapper)
      }
    }
    return removed
  }

  /// True once the page containing a host address is retired.
  public func isRetired(hostAddress address: UInt) -> Bool { memoryErrors.isRetired(hostPage(address)) }

  /// True once an uncorrected error poisoned the page containing a host address.
  public func isPoisoned(hostAddress address: UInt) -> Bool { memoryErrors.isPoisoned(hostPage(address)) }

  /// Pages retired on this machine.
  public var retiredPageCount: Int { memoryErrors.retiredCount }
}
