import Foundation
import KCore
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinMM
import TarwinMMCalls
import TarwinMMVirt
import TarwinMemoryKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

/// The scheduler's sleep boundary on a host: a thread is named by a number
/// it is given the first time it asks, and sleeps on a condition.
final class Sleepers: @unchecked Sendable {
  private let condition = NSCondition()
  private var wakeCount = 0
  /// One sequence for every host: a thread keeps its number for life, so
  /// a number handed out by one host must not be handed out by another.
  private static let next = Atomic<UInt32>(1)
  private(set) var waits = 0

  func token() -> UInt32 {
    let key = "tarwin.memory.token"
    if let held = Thread.current.threadDictionary[key] as? UInt32 { return held }
    let made = Sleepers.next.wrappingAdd(1, ordering: .relaxed).oldValue
    Thread.current.threadDictionary[key] = made
    return made
  }
  func wait<T: Equatable>(_ address: UInt, _ type: T.Type, expected: T) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    let word = UnsafeRawPointer(bitPattern: address)!
    guard word.load(as: T.self) == expected else { return false }
    waits += 1
    while word.load(as: T.self) == expected { condition.wait() }
    return true
  }
  func wake() {
    condition.lock()
    wakeCount += 1
    condition.broadcast()
    condition.unlock()
  }

  /// Count of scheduler wake operations, for tests that need to distinguish
  /// a real pressure-threshold kick from a memory mutation that only changed
  /// state below the same side of every boundary.
  var wakes: Int {
    condition.lock()
    defer { condition.unlock() }
    return wakeCount
  }
}

struct HostLock: KernelSleepLockBackend {
  let sleepers: Sleepers
  func currentOwnerToken() -> UInt32? { sleepers.token() }
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { false }
  func spinPause() {}
  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool {
    sleepers.wait(wordAddress, UInt32.self, expected: expected)
  }
  func wait64(wordAddress: UInt, expected: UInt64) -> Bool {
    sleepers.wait(wordAddress, UInt64.self, expected: expected)
  }
  func wake(wordAddress: UInt, count: UInt32) -> UInt32 {
    sleepers.wake()
    return count
  }
}

/// What the pressure thread asked of the machine, and what a test has the
/// machine answer.
final class PressureLog: @unchecked Sendable {
  private let lock = NSLock()
  private var deliveredEvents: [(koid: UInt64, state: MemoryPressureState)] = []
  private var terminatedProcesses: [(koid: UInt64, reason: JetsamReason)] = []
  /// Processes whose event queue takes no event.
  var refusing: Set<UInt64> = []
  /// Ends the process: returns false when it had already ended.
  var terminate: (UInt64) -> Bool = { _ in true }
  /// Whether a thread waiting for reclamation is being terminated.
  var interrupted = false
  /// The machine's footprint ledger.
  var footprintChanged: ((_ addressSpace: UInt64, _ bytes: UInt64) -> Void)? = nil

  var delivered: [(koid: UInt64, state: MemoryPressureState)] {
    lock.withLock { deliveredEvents }
  }
  var terminated: [(koid: UInt64, reason: JetsamReason)] { lock.withLock { terminatedProcesses } }
  fileprivate func deliver(_ state: MemoryPressureState, _ koid: UInt64) -> Bool {
    lock.withLock {
      guard !refusing.contains(koid) else { return false }
      deliveredEvents.append((koid, state))
      return true
    }
  }
  fileprivate func noteTerminated(_ koid: UInt64, _ reason: JetsamReason) {
    lock.withLock { terminatedProcesses.append((koid, reason)) }
  }
}

extension Host.Machine: MemoryPressureHost {
  func deliverMemoryPressure(_ state: MemoryPressureState, toProcess koid: UInt64) -> Bool {
    host.pressureLog.deliver(state, koid)
  }
  func terminateForMemory(_ koid: UInt64, reason: JetsamReason) -> Bool {
    guard host.pressureLog.terminate(koid) else { return false }
    host.pressureLog.noteTerminated(koid, reason)
    return true
  }
  func reclamationWaitInterrupted() -> Bool { host.pressureLog.interrupted }
  func collectMemoryAccesses() -> Bool {
    host.memoryAccessCollections += 1
    guard host.memoryAccessCollectionSucceeds else { return false }
    return host.memory.pointee.collectMemoryAccesses(translations: host.translations)
  }
  func panicOnlySystemCriticalProcessesRemain() -> Never {
    fatalError("only system-critical processes remain")
  }
}

/// A four-level, 4 KiB table format with the bits a test reads back:
/// present, table, writable, executable, and bit 4 marking a 2 MiB leaf at
/// depth 1, as x64's large-page bit does.
struct PlainFormat: TranslationFormat {
  let dirtyTracking: Bool

  init(dirtyTracking: Bool = false) { self.dirtyTracking = dirtyTracking }

  var newEntryNeedsInvalidation: Bool { false }
  var architecture: MemoryArchitecture { .x64 }
  var pageShift: Int { 12 }
  var indexBits: Int { 9 }
  var levels: Int { 4 }
  var userBits: Int { 47 }
  func groupEntries(depth: Int) -> Int { 0 }
  func largePage(_ kind: LargePageKind) -> (depth: Int, grouped: Bool)? {
    kind == .x64Page2MiB ? (1, false) : nil
  }
  func kind(_ entry: UInt64, depth: Int) -> TranslationEntryKind? {
    if entry & 1 == 0 { return entry == 0 ? .invalid : nil }
    if entry & 2 != 0 { return depth > 0 ? .table : nil }
    if entry & 0x10 != 0 { return depth == 1 ? .leaf : nil }
    return depth == 0 ? .leaf : nil
  }
  func table(physical: UInt64) -> UInt64 { physical | 3 }
  func tablePhysical(_ entry: UInt64) -> UInt64 { entry & ~0xFFF }
  func leaf(_ leaf: TranslationLeaf, depth: Int, grouped: Bool) -> UInt64 {
    guard !grouped, !leaf.tagged else { return 0 }
    let policy = UInt64(leaf.cachePolicy.rawValue) << 6
    let tracked = dirtyTracking && leaf.writable && !leaf.executable && leaf.cachePolicy != .device
    guard leaf.dirtyState == .untracked || tracked else { return 0 }
    var entry: UInt64
    switch depth {
    case 0:
      entry = leaf.physical | 1 | policy | (leaf.writable ? 4 : 0) | (leaf.executable ? 8 : 0) | 0x200
    case 1:
      guard leaf.physical & (2 * 1024 * 1024 - 1) == 0 else { return 0 }
      entry = leaf.physical | 1 | 0x10 | policy | (leaf.writable ? 4 : 0) | (leaf.executable ? 8 : 0)
        | 0x200
    default: return 0
    }
    if tracked {
      entry |= 0x800
      if leaf.dirtyState == .dirty { entry |= 0x400 }
    }
    return entry
  }
  func decode(_ entry: UInt64, depth: Int, index: Int) -> (leaf: TranslationLeaf, grouped: Bool)? {
    guard kind(entry, depth: depth) == .leaf else { return nil }
    var dirtyState = TranslationDirtyState.untracked
    if dirtyTracking && entry & 0x804 == 0x804 {
      dirtyState = entry & 0x400 != 0 ? .dirty : .clean
    }
    return (
      TranslationLeaf(
        physical: entry & ~0xFFF, writable: entry & 4 != 0, executable: entry & 8 != 0,
        cachePolicy: MemoryCachePolicy(rawValue: UInt8((entry >> 6) & 3)) ?? .writeBack,
        tagged: false, dirtyState: dirtyState), false
    )
  }
  func leafAccessed(_ entry: UInt64, depth: Int) -> Bool { entry & 0x200 != 0 }
  func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64 { entry & ~UInt64(0x200) }
  func clearingLeafDirty(_ entry: UInt64, depth: Int) -> UInt64 {
    guard entry & 0xC00 == 0xC00 else { return 0 }
    return entry & ~UInt64(0x400)
  }

  func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool {
    (old ^ new) & ~UInt64(4 | 8 | 0x200 | 0x400 | 0x800) != 0
  }
}

/// The table frames of every address space, from one block of host memory
/// that stands for the direct map of a physical range.
final class TableFrames: @unchecked Sendable {
  static let physicalBase: UInt64 = 0x8000_0000
  let ram: UnsafeMutableRawBufferPointer
  private var next: UInt64 = TableFrames.physicalBase
  private var released: [UInt64] = []
  private(set) var outstanding = 0
  /// Refuse every store, as a gated writer whose validation fails does.
  var refuseStores = false
  /// What every address space's invalidator was asked, in order.
  private(set) var invalidations: [(context: Int, base: UInt64, size: UInt64, tables: Bool)] = []
  var end: UInt64 { TableFrames.physicalBase + UInt64(ram.count) }
  init(frames: Int) {
    ram = .allocate(byteCount: frames * 4096, alignment: 4096)
    ram.initializeMemory(as: UInt8.self, repeating: 0xD7)
  }
  deinit { ram.deallocate() }
  func allocate() -> UInt64? {
    if let frame = released.popLast() {
      outstanding += 1
      return frame
    }
    guard next < end else { return nil }
    defer { next += 4096 }
    outstanding += 1
    return next
  }
  func release(_ physical: UInt64) {
    outstanding -= 1
    released.append(physical)
  }
  func invalidated(_ context: Int, base: UInt64, size: UInt64, tables: Bool) {
    invalidations.append((context, base, size, tables))
  }
  func forgetInvalidations() { invalidations.removeAll() }

  struct Source: TableFrameSource {
    let frames: TableFrames
    mutating func allocateTableFrame() -> UInt64? { frames.allocate() }
    mutating func releaseTableFrame(_ physical: UInt64) { frames.release(physical) }
  }
  struct Writer: TableEntryWriter {
    let frames: TableFrames
    var inner = DirectMapEntryWriter()
    @unsafe mutating func clearTable(
      physical: UInt64, table: UnsafeMutablePointer<UInt64>, entries: Int
    ) -> Bool {
      frames.refuseStores
        ? false : unsafe inner.clearTable(physical: physical, table: table, entries: entries)
    }
    @unsafe mutating func storeEntry(
      physical: UInt64, index: Int, depth: Int, entry: UInt64, slot: UnsafeMutablePointer<UInt64>
    ) -> Bool {
      frames.refuseStores
        ? false
        : unsafe inner.storeEntry(
          physical: physical, index: index, depth: depth, entry: entry, slot: slot)
    }
  }
  /// One address space's invalidation: `context` stands for its ASID.
  struct Invalidator: TranslationInvalidator {
    let frames: TableFrames
    let context: Int
    mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) {
      frames.invalidated(context, base: base, size: size, tables: tables)
    }
  }
}

typealias HostTables = DirectMapTableMemory<
  TableFrames.Source, TableFrames.Writer, TableFrames.Invalidator
>
typealias HostTranslations = KernelTranslationSpace<PlainFormat, HostTables>


/// A bounded in-memory file pager for kernel-memory integration tests. The
/// memory manager sees real page-aligned lease storage because the lease's
/// physical value is the page allocation's own host address; the pager owns
/// versioned source bytes, lease cardinality and writeback, while TarwinMM
/// owns when a lease may be installed, upgraded, retained or released.
final class TestFilePager: @unchecked Sendable {
  struct Backing {
    var bytes: [UInt8]
  }

  private struct PageKey: Hashable {
    let object: UInt64
    let page: UInt64
  }

  private struct Page {
    let object: UInt64
    let offset: UInt64
    var storage: UnsafeMutableRawBufferPointer
    var validBytes: Int
    var readLeases = 0
    var writeLease = false
  }

  private struct Lease {
    let page: Int
    var writable: Bool
  }

  private var files: [UInt64: Backing] = [:]
  private var pages: [PageKey: Int] = [:]
  private var storage: [Page] = []
  private var leases: [UInt64: Lease] = [:]
  private var nextToken: UInt64 = 1
  private(set) var pins = 0
  private(set) var upgrades = 0
  private(set) var unpins: [(token: UInt64, dirty: Bool)] = []
  private(set) var writebacks: [(object: UInt64, offset: UInt64, bytes: Int)] = []

  init(object: UInt64, bytes: [UInt8]) {
    files[object] = Backing(bytes: bytes)
  }

  deinit {
    for page in storage { page.storage.deallocate() }
  }

  func backing(object: UInt64) -> MemoryFileBacking? {
    guard let file = files[object] else { return nil }
    return MemoryFileBacking(object: object, size: UInt64(file.bytes.count))
  }

  func byte(object: UInt64, at offset: Int) -> UInt8? {
    guard let file = files[object], offset >= 0, offset < file.bytes.count else { return nil }
    return file.bytes[offset]
  }

  private func pageIndex(object: UInt64, offset: UInt64, validBytes: UInt64, pageBytes: Int) -> Int? {
    let key = PageKey(object: object, page: offset / UInt64(pageBytes))
    if let index = pages[key] { return index }
    guard let file = files[object], offset < UInt64(file.bytes.count),
      validBytes != 0, validBytes <= UInt64(pageBytes), offset + validBytes <= UInt64(file.bytes.count)
    else { return nil }
    let allocation = UnsafeMutableRawBufferPointer.allocate(byteCount: pageBytes, alignment: pageBytes)
    allocation.initializeMemory(as: UInt8.self, repeating: 0)
    file.bytes.withUnsafeBytes { source in
      allocation.copyMemory(from: UnsafeRawBufferPointer(
        start: source.baseAddress!.advanced(by: Int(offset)), count: Int(validBytes)))
    }
    storage.append(Page(
      object: object, offset: offset, storage: allocation, validBytes: Int(validBytes)))
    let index = storage.count - 1
    pages[key] = index
    return index
  }

  private func lease(
    object: UInt64, offset: UInt64, validBytes: UInt64, pageSize: UInt64, write: Bool
  ) -> FilePageLease {
    pins += 1
    guard pageSize <= UInt64(Int.max),
      let index = pageIndex(
        object: object, offset: offset, validBytes: validBytes, pageBytes: Int(pageSize))
    else { return FilePageLease(token: 0, physical: 0) }
    if write {
      // A writable pin is the pager's exclusive lease: it cannot coexist
      // with another lease of the same cache page.
      guard storage[index].readLeases == 0, !storage[index].writeLease else {
        return FilePageLease(token: 0, physical: 0)
      }
    }
    let token = nextToken
    nextToken += 1
    leases[token] = Lease(page: index, writable: write)
    if write { storage[index].writeLease = true } else { storage[index].readLeases += 1 }
    return FilePageLease(
      token: token, physical: UInt64(UInt(bitPattern: storage[index].storage.baseAddress!)))
  }

  private func upgrade(_ token: UInt64) -> FilePageLease {
    upgrades += 1
    guard var lease = leases[token] else { return FilePageLease(token: 0, physical: 0) }
    let index = lease.page
    // The token and frame identity are preserved. Exclusivity is possible
    // exactly when this read lease is the page's only lease.
    guard !lease.writable, storage[index].readLeases == 1, !storage[index].writeLease else {
      return FilePageLease(token: 0, physical: 0)
    }
    storage[index].readLeases = 0
    storage[index].writeLease = true
    lease.writable = true
    leases[token] = lease
    return FilePageLease(
      token: token, physical: UInt64(UInt(bitPattern: storage[index].storage.baseAddress!)))
  }

  private func unpin(_ token: UInt64, dirty: Bool) {
    unpins.append((token, dirty))
    guard let lease = leases.removeValue(forKey: token) else { return }
    let index = lease.page
    if lease.writable { storage[index].writeLease = false } else { storage[index].readLeases -= 1 }
    guard dirty, lease.writable else { return }
    let page = storage[index]
    let object = page.object
    let offset = Int(page.offset)
    guard var backing = files[object] else { return }
    let amount = min(page.validBytes, backing.bytes.count - offset)
    guard amount > 0 else { return }
    page.storage.baseAddress!.withMemoryRebound(to: UInt8.self, capacity: amount) { source in
      for byte in 0..<amount { backing.bytes[offset + byte] = source[byte] }
    }
    files[object] = backing
    writebacks.append((object: object, offset: UInt64(offset), bytes: amount))
  }

  var pinPage: FilePagePin {
    { object, offset, validBytes, pageSize, write in
      self.lease(object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
  }

  var upgradePage: FilePageUpgrade {
    { token in self.upgrade(token) }
  }

  var unpinPage: FilePageUnpin {
    { token, dirty in self.unpin(token, dirty: dirty) }
  }
}

/// A kernel's object, task and memory spaces over host allocations, and a
/// flat buffer standing for every process's user memory.
final class Host: @unchecked Sendable {
  static let userBase: UInt64 = 0x1_0000
  /// The lowest address of tarwin-mm's ordinary user mapping region. The
  /// flat host bytes below are also indexed from here so tests can exercise
  /// architecturally valid user mappings rather than the null/image aperture.
  static let mappingBase: UInt64 = 0x800_0000_0000
  static let pageSize: UInt64 = 4096
  let words: UnsafeMutablePointer<UInt64>
  let wordCount: Int
  let space: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let tasks: UnsafeMutablePointer<KernelTaskSpace>
  let composition: UnsafeMutablePointer<MemoryComposition>
  let memory: UnsafeMutablePointer<KernelMemorySpace<HostLock>>
  let sleepers = Sleepers()
  /// Physical address the first frame of Memory object pages stands at.
  static let frameBase: UInt64 = 0x1_0000_0000
  let tableFrames: TableFrames
  private(set) var translations: HostTranslations! = nil
  /// The bytes of every Memory object frame, by position.
  private(set) var frameBytes: UnsafeMutableRawBufferPointer! = nil
  /// Whether processes are given translation tables.
  let publishes: Bool
  let mappingsPerSpace: Int

  private let condition = NSCondition()
  private var ends: [WaitEnd?]
  private var deadlines: [UInt64]
  private var storage: [UnsafeMutableRawPointer] = []
  private var generator = SystemRandomNumberGenerator()
  private(set) var destroyedElsewhere = 0
  private(set) var detachedTables = 0
  private(set) var releasedStorage: [AddressSpaceStorage] = []
  /// Every device translation invalidation the machine was asked for.
  private(set) var deviceInvalidations: [(device: UInt64, pasid: UInt32, base: UInt64, size: UInt64)] = []
  /// Whether the machine refuses device translation invalidations.
  var deviceInvalidationFails = false
  /// The pinned virt fault director while a directed-composition test has
  /// one live. Production kernels wire the equivalent machine property once;
  /// the fixture leaves it nil in legacy undirected tests.
  var faultDirector: UnsafePointer<VirtFaultDirector>? = nil
  /// The pinned pressure object a test has composed with this machine. The
  /// fixture wires it exactly as a production machine wires its kernel-wide
  /// pressure thread, so Memory calls and waiting faults exercise the
  /// automatic free-memory threshold observation edge rather than sampling
  /// through test-only side entrances.
  var pressureForFreeMemoryObservation: UnsafeMutablePointer<KernelMemoryPressure<HostLock>>? = nil
  var deviceBindingCapacity = 8
  func deviceInvalidationCount() -> Int {
    condition.lock()
    defer { condition.unlock() }
    return deviceInvalidations.count
  }
  /// What the machine was last told each address space's footprint is.
  fileprivate(set) var reportedFootprints: [UInt64: UInt64] = [:]
  func reportedFootprint(_ process: UnsafeMutablePointer<ProcessCallState>) -> UInt64? {
    condition.lock()
    defer { condition.unlock() }
    return process.pointee.initialMap.flatMap { reportedFootprints[$0] }
  }
  /// What the pressure thread asked of the machine.
  let pressureLog = PressureLog()
  var entitlements: UInt64 = 0
  var entropySeeded = true
  /// Whether the machine's translation scan reports access evidence to the
  /// memory owner. Tests flip it to prove that a transient scan refusal
  /// blocks only aging epochs, never unrelated reclamation between epochs.
  var memoryAccessCollectionSucceeds = true
  /// Processor access-evidence scans attempted by pressure maintenance.
  var memoryAccessCollections = 0
  /// Optional pager wired into the composition's backing providers.
  let filePager: TestFilePager?
  /// Every stable file backing acquisition the machine was asked to release.
  private(set) var releasedFileBackings: [MemoryFileBacking] = []
  /// The fixture's process-wide answer to active user memory tagging. The
  /// copy primitive below ignores the logical tag bits just as tagged-memory
  /// hardware does for address translation, while the memory owner validates
  /// those bits against object backing before a kernel copy moves bytes.
  var memoryTaggingActive = false

  private func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    condition.lock()
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    condition.unlock()
    return buffer
  }

  static let wide = JobLimits(
    processes: 1 << 20, threadsPerProcess: 4096, handlesPerProcess: 1 << 20, footprint: .max,
    cpuShare: 100, maxQos: 5, jetsamBand: 6, ioRank: 0, entitlements: .max, denials: 0,
    killOnClose: false)

  init(
    objects objectCount: Int = 8, pages: Int = 32, pagesPerObject: Int = 8, processes: Int = 4,
    shares: Int = 64, mappingsPerSpace: Int = 16, threads: Int = 8, userWords: Int = 2048,
    tableFrames tableFrameCount: Int = 64, publishes: Bool = true,
    compressedSlots compressedSlotCount: Int = 4, compressedShards compressedShardCount: Int = 1,
    compressedPoolSegments: Int = 1,
    compressedPoolAccounting: CompressedPoolAccounting? = nil, filePager: TestFilePager? = nil,
    dirtyTracking: Bool = false, twoMemoryNodes: Bool = false, deviceFrames: Int = 0,
    publishedSwapSlots: Int? = nil
  ) {
    self.filePager = filePager
    tableFrames = TableFrames(frames: tableFrameCount)
    self.publishes = publishes
    ends = Array(repeating: nil, count: threads)
    deadlines = Array(repeating: .max, count: threads)
    self.mappingsPerSpace = mappingsPerSpace
    wordCount = userWords
    words = .allocate(capacity: userWords)
    words.initialize(repeating: 0, count: userWords)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    space = .allocate(capacity: 1)
    tasks = .allocate(capacity: 1)
    composition = .allocate(capacity: 1)
    memory = .allocate(capacity: 1)
    let jobs = 4
    let events = 8
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 64)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, threads)
      for index in sleepers.indices { sleepers.initializeElement(at: index, to: AddressSleeper()) }
      let queue = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      queue.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(queue)
    }
    let readers = slab(EpochReaderSlot.self, threads)
    for index in readers.indices { readers.initializeElement(at: index, to: EpochReaderSlot()) }
    space.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, events), eventHeaders: slab(ObjectHeader.self, events * 2),
        eventRecords: slab(EventEndpoints.self, events), eventIndex: slab(Int.self, 16),
        waitPins: slab(WaitPin.self, threads), pinIndex: slab(Int.self, 16))!)
    let nodes = slab(JobNode.self, jobs)
    nodes.initialize(repeating: JobNode())
    let members = slab(JobMember.self, processes)
    members.initialize(repeating: JobMember())
    tasks.initialize(
      to: KernelTaskSpace(
        space: UnsafePointer(space), rootLimits: Host.wide, jobNodes: nodes, jobMembers: members,
        jobSlots: slab(JobSlot.self, jobs * 2), jobHeaders: slab(ObjectHeader.self, jobs * 2),
        jobOfNode: slab(Int.self, jobs), processSlots: slab(ProcessSlot.self, processes * 2),
        processHeaders: slab(ObjectHeader.self, processes * 2),
        processStates: slab(ProcessCallState.self, processes * 2),
        processOfMember: slab(Int.self, processes))!)
    space.pointee.bind(tasks: tasks)

    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: pages * Int(Host.pageSize), alignment: Int(Host.pageSize))
    storage.append(bytes.baseAddress!)
    frameBytes = bytes
    let memoryIndex = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    storage.append(UnsafeMutableRawPointer(memoryIndex))
    var nodeTopology: MemoryNodeTopology? = nil
    if twoMemoryNodes {
      precondition(pages >= 2, "two-node memory tests need frames in both nodes")
      let cpuCount = 8
      let cpuNode = slab(UInt8.self, cpuCount)
      cpuNode.initialize(repeating: 0)
      for cpu in 0..<cpuCount { cpuNode[cpu] = UInt8(cpu < cpuCount / 2 ? 0 : 1) }
      let distances = slab(UInt8.self, 4)
      distances.initialize(repeating: 20)
      distances[0] = MemoryNodeTopology.localDistance
      distances[3] = MemoryNodeTopology.localDistance
      let framesInZero = pages / 2
      let ranges = slab(MemoryNodeRange.self, 2)
      ranges.initialize(
        repeating: MemoryNodeRange(base: Host.frameBase, length: 0, node: 0))
      ranges[0] = MemoryNodeRange(
        base: Host.frameBase, length: UInt64(framesInZero) * Host.pageSize, node: 0)
      ranges[1] = MemoryNodeRange(
        base: Host.frameBase + UInt64(framesInZero) * Host.pageSize,
        length: UInt64(pages - framesInZero) * Host.pageSize, node: 1)
      let rankings = slab(UInt8.self, 4)
      rankings.initialize(repeating: 0)
      let nodeCPUs = slab(UInt16.self, cpuCount)
      nodeCPUs.initialize(repeating: 0)
      let nodeCPUStart = slab(UInt16.self, 3)
      nodeCPUStart.initialize(repeating: 0)
      nodeTopology = MemoryNodeTopology(
        nodeCount: 2, cpuCount: cpuCount, cpuNode: cpuNode, distances: distances,
        ranges: ranges, rankings: rankings, nodeCPUs: nodeCPUs, nodeCPUStart: nodeCPUStart)
      precondition(nodeTopology != nil, "fixture topology must satisfy topology validation")
    }
    // Device-memory tests mark the fixture's highest frames as physical —
    // MMIO rather than ordinary RAM — so composition-owned device objects
    // can be created over them. The bitmap is empty by default, leaving the
    // ordinary frame inventory every other test sees unchanged.
    var physicalMemory: UnsafeBufferPointer<UInt64>? = nil
    if deviceFrames > 0 {
      precondition(deviceFrames <= pages, "device frames exceed the fixture's memory")
      let words = slab(UInt64.self, (pages + 63) / 64)
      words.initialize(repeating: 0)
      for frame in (pages - deviceFrames)..<pages {
        words[frame / 64] |= UInt64(1) << UInt64(frame % 64)
      }
      physicalMemory = UnsafeBufferPointer(words)
    }
    let objects = MemoryObjectSpace(
      objects: slab(MemoryObjectRecord.self, objectCount),
      entries: slab(MemoryObjectPage.self, objectCount * pagesPerObject),
      pages: slab(MemoryPageSlot.self, pages), bytes: bytes, index: memoryIndex,
      pageCapacity: pagesPerObject, pageSize: Int(Host.pageSize),
      physicalMemory: physicalMemory,
      nodeTopology: nodeTopology, frameBase: Host.frameBase)!
    composition.initialize(
      to: MemoryComposition(
        objects: objects, bindings: slab(MemoryComposition.Binding.self, objectCount * 2),
        internalObjects: slab(MemoryComposition.InternalObject.self, objectCount),
        backingProviders: backingProviders(
          compressedSlots: compressedSlotCount, compressedShards: compressedShardCount,
          compressedPoolSegments: compressedPoolSegments,
          compressedPoolAccounting: compressedPoolAccounting, filePager: filePager,
          dirtyTracking: dirtyTracking, publishedSwapSlots: publishedSwapSlots)))
    let translationRecords = slab(AddressTranslationRecord.self, processes)
    translations = HostTranslations(
      format: PlainFormat(dirtyTracking: dirtyTracking), frameBase: Host.frameBase,
      records: translationRecords,
      translations: slab(UserTranslations<PlainFormat>.self, processes),
      tables: slab(HostTables.self, processes))!
    memory.initialize(
      to: KernelMemorySpace(
        objects: UnsafePointer(space), koids: UnsafePointer(koids), composition: composition,
        architecture: .x64, userBits: 47, backend: HostLock(sleepers: sleepers),
        records: slab(MemoryHeaderRecord.self, objectCount),
        headers: slab(ObjectHeader.self, objectCount),
        spaceRecords: slab(AddressSpaceRecord.self, processes),
        spaces: slab(UserAddressSpace.self, processes),
        shares: slab(ObjectMappingRecord.self, shares), pairHeads: slab(Int.self, shares),
        objectHeads: slab(Int.self, shares),
        deviceBindings: slab(SharedVirtualBinding.self, deviceBindingCapacity),
        deviceBindingIndex: {
          let index = UnsafeMutablePointer<SharedVirtualAddressingIndex>.allocate(capacity: 1)
          index.initialize(to: SharedVirtualAddressingIndex())
          storage.append(UnsafeMutableRawPointer(index))
          return index
        }())!)
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
    words.deallocate()
    composition.deallocate()
    memory.deallocate()
  }

  /// The compressed pool, swap ledger and scratch a fault resolves through:
  /// the production components over host memory.
  private func backingProviders(
    compressedSlots compressedSlotCount: Int, compressedShards compressedShardCount: Int,
    compressedPoolSegments: Int, compressedPoolAccounting: CompressedPoolAccounting?,
    filePager: TestFilePager?, dirtyTracking: Bool, publishedSwapSlots: Int?
  ) -> MemoryBackingProviders {
    let page = Int(Host.pageSize)
    let swapPages = 4
    precondition(compressedPoolSegments > 0, "compressed pool population must not be empty")
    let bytesPerPoolSegment = page * compressedShardCount
    let poolBytes = slab(UInt8.self, bytesPerPoolSegment * compressedPoolSegments)
    poolBytes.initialize(repeating: 0)
    let compressedSlots = slab(CompressedSlot.self, compressedSlotCount * compressedPoolSegments)
    compressedSlots.initialize(repeating: CompressedSlot())
    let swapSlots = slab(SwapSlot.self, swapPages)
    swapSlots.initialize(repeating: SwapSlot())
    let image = slab(UInt8.self, swapPages * page)
    image.initialize(repeating: 0)
    let keyBytes = slab(UInt8.self, 32)
    keyBytes.initialize(repeating: 0x53)
    let frameScratch = slab(UInt8.self, page + 512)
    frameScratch.initialize(repeating: 0)
    let compressedScratch = slab(UInt8.self, page)
    compressedScratch.initialize(repeating: 0)
    let nonceScratch = slab(UInt8.self, 24)
    nonceScratch.initialize(repeating: 0)
    let tableEntries = slab(UInt16.self, 4096)
    tableEntries.initialize(repeating: 0)
    let pool = slab(CompressedSegment.self, compressedPoolSegments)
    let shardCount = compressedShardCount * compressedPoolSegments
    let shards = slab(CompressedSegmentShard.self, shardCount)
    shards.initialize(repeating: CompressedSegmentShard())
    let positions = slab(Int.self, shardCount)
    positions.initialize(repeating: 0)
    let victimPositions = slab(Int.self, shardCount)
    victimPositions.initialize(repeating: 0)
    let targetBucketCount = page + 1
    let targetHeads = slab(Int.self, targetBucketCount * compressedPoolSegments)
    targetHeads.initialize(repeating: -1)
    if compressedShardCount != 1 {
      precondition(compressedSlotCount == compressedShardCount * 64)
    }
    for segmentIndex in 0..<compressedPoolSegments {
      let storage = UnsafeMutableBufferPointer(
        start: poolBytes.baseAddress! + segmentIndex * bytesPerPoolSegment,
        count: bytesPerPoolSegment)
      let slots = UnsafeMutableBufferPointer(
        start: compressedSlots.baseAddress! + segmentIndex * compressedSlotCount,
        count: compressedSlotCount)
      if compressedShardCount == 1 {
        pool.initializeElement(
          at: segmentIndex,
          to: CompressedSegment(
            identity: 41 + UInt64(segmentIndex), storage: storage, slots: slots)!)
      } else {
        let shardSlice = UnsafeMutableBufferPointer(
          start: shards.baseAddress! + segmentIndex * compressedShardCount,
          count: compressedShardCount)
        let positionSlice = UnsafeMutableBufferPointer(
          start: positions.baseAddress! + segmentIndex * compressedShardCount,
          count: compressedShardCount)
        let victimPositionSlice = UnsafeMutableBufferPointer(
          start: victimPositions.baseAddress! + segmentIndex * compressedShardCount,
          count: compressedShardCount)
        let targetSlice = UnsafeMutableBufferPointer(
          start: targetHeads.baseAddress! + segmentIndex * targetBucketCount,
          count: targetBucketCount)
        pool.initializeElement(
          at: segmentIndex,
          to: CompressedSegment(
            identity: 41 + UInt64(segmentIndex), storage: storage, slots: slots,
            shards: shardSlice, shardPositions: positionSlice,
            victimPositions: victimPositionSlice, targetHeads: targetSlice)!)
      }
    }
    var compressedPopulation: CompressedPoolReferences? = nil
    if compressedPoolSegments != 1 {
      let references = slab(CompressedPoolReference.self, compressedPoolSegments)
      for segmentIndex in 0..<compressedPoolSegments {
        references.initializeElement(
          at: segmentIndex,
          to: CompressedPoolReference(
            directoryIndex: segmentIndex, segment: pool.baseAddress! + segmentIndex))
      }
      compressedPopulation = CompressedPoolReferences(references: references)
      precondition(compressedPopulation != nil, "host compressed pool population must validate")
    }
    let ledger = slab(SwapLedger.self, 1)
    ledger.baseAddress!.initialize(to: SwapLedger(slots: swapSlots, publishedSlots: publishedSwapSlots))
    let key = slab(BootSwapKey.self, 1)
    key.baseAddress!.initialize(to: BootSwapKey(key: keyBytes)!)
    let table = slab(PageMatchTable.self, 1)
    table.baseAddress!.initialize(to: PageMatchTable(tableEntries)!)
    let workspace = slab(ZstdWorkspace.self, 1)
    workspace.baseAddress!.initialize(to: ZstdWorkspace())
    let ledgerPointer = ledger.baseAddress!
    return MemoryBackingProviders(
      compressedPool: pool.baseAddress!, swapLedger: ledgerPointer,
      swapKey: UnsafePointer(key.baseAddress!),
      frameScratch: frameScratch, compressedScratch: compressedScratch,
      nonceScratch: nonceScratch,
      swapInput: { slot in
        guard slot >= 0, slot < swapPages, let metadata = ledgerPointer.pointee.metadata(slot)
        else { return nil }
        return UnsafeRawBufferPointer(
          start: image.baseAddress! + slot * page, count: metadata.compressedBytes)
      },
      swapOutput: { slot in
        guard slot >= 0, slot < swapPages else { return nil }
        return UnsafeMutableBufferPointer(start: image.baseAddress! + slot * page, count: page)
      },
      matchTable: table.baseAddress!, zstdWorkspace: workspace.baseAddress!,
      pinFilePage: filePager?.pinPage, unpinFilePage: filePager?.unpinPage,
      upgradeFilePage: filePager?.upgradePage, writableTranslationsTrackDirty: dirtyTracking,
      compressedPoolAccounting: compressedPoolAccounting, compressedPools: compressedPopulation)
  }

  /// A page fault of a thread of `process`, as its trap handler takes it.
  func fault(
    _ process: UnsafeMutablePointer<ProcessCallState>, _ address: UInt64,
    _ access: PageFaultAccess = .read, origin: PageFaultOrigin = .user,
    cause: PageFaultCause = .translation, fileReadAhead: FileReadAheadContext? = nil,
    preferredNode: Int? = nil
  ) -> PageFaultDisposition {
    memory.pointee.pageFault(
      PageFault(address: address, access: access, origin: origin, cause: cause),
      in: process.pointee.initialMap ?? 0, translations: translations,
      fileReadAhead: fileReadAhead, preferredNode: preferredNode
    ) { device, pasid, base, size in
      machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
    }
  }

  /// What the tables of `process` translate `address` to.
  func translation(_ process: UnsafeMutablePointer<ProcessCallState>, _ address: UInt64)
    -> TranslationLeaf?
  {
    guard let map = process.pointee.initialMap,
      let slot = memory.pointee.slot(ofAddressSpace: map)
    else { return nil }
    return translations.lookup(slot: slot, address)?.leaf
  }

  /// The whole lookup: the translation's size is what tells a large page
  /// from a base page.
  func translationLookup(_ process: UnsafeMutablePointer<ProcessCallState>, _ address: UInt64)
    -> TranslationLookup?
  {
    guard let map = process.pointee.initialMap,
      let slot = memory.pointee.slot(ofAddressSpace: map)
    else { return nil }
    return translations.lookup(slot: slot, address)
  }

  /// The first word of the frame a translation names: what a processor
  /// that used the translation would load.
  func load(_ leaf: TranslationLeaf) -> UInt64 {
    frameBytes.load(fromByteOffset: Int(leaf.physical - Host.frameBase), as: UInt64.self)
  }

  func machine(cpu: Int = 0) -> Machine { Machine(host: self, threadSlot: cpu, cpuSlot: cpu) }

  /// Storage for one address space: what an earlier one handed back, or new.
  func addressSpaceStorage() -> AddressSpaceStorage {
    condition.lock()
    let reused = releasedStorage.popLast()
    condition.unlock()
    if let reused { return reused }
    let index = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: UserAddressSpaceIndex())
    condition.lock()
    storage.append(UnsafeMutableRawPointer(index))
    condition.unlock()
    return AddressSpaceStorage(
      mappings: slab(MappingRecord.self, mappingsPerSpace),
      reservations: slab(ReservationRecord.self, 4), index: index)
  }

  /// A process over a new address space, or over none.
  func process(handles: Int, addressSpace: Bool = true) -> UnsafeMutablePointer<ProcessCallState> {
    let slots = slab(ThreadSlot.self, 4)
    slots.initialize(repeating: ThreadSlot())
    let map = addressSpace ? memory.pointee.adoptAddressSpace(addressSpaceStorage()) : nil
    precondition(!addressSpace || map != nil)
    if publishes, let map, let slot = memory.pointee.slot(ofAddressSpace: map) {
      let largePages = slab(LargePageTranslationSlot.self, 4)
      largePages.initialize(repeating: LargePageTranslationSlot())
      var tables: HostTables? = HostTables(
        frames: TableFrames.Source(frames: tableFrames),
        writer: TableFrames.Writer(frames: tableFrames),
        invalidator: TableFrames.Invalidator(frames: tableFrames, context: slot),
        directMapBase: UInt(bitPattern: tableFrames.ram.baseAddress!),
        physicalBase: TableFrames.physicalBase, physicalEnd: tableFrames.end, pageShift: 12,
        indexBits: 9)
      let root = memory.pointee.serialized {
        translations.attach(slot: slot, tables: tables.take()!, largePages: largePages, memoryTagging: false)
      }
      precondition(root != nil)
      precondition(memory.pointee.noteTranslationTableMemory(slot: slot, translations: translations))
    }
    return tasks.pointee.createProcess(
      in: tasks.pointee.rootJob, threads: slots, cells: slab(HandleCell.self, handles), salt: 5,
      initialMap: map, machine: machine())!
  }

  /// What the kernel's reclaim thread does between calls.
  func tick() {
    KernelMemorySpace.settle(UnsafePointer(memory), machine: machine())
    memory.pointee.reclaim()
    memory.pointee.reclaim()
  }

  var releasedCount: Int {
    condition.lock()
    defer { condition.unlock() }
    return releasedStorage.count
  }
  fileprivate func record(_ body: (Host) -> Void) {
    condition.lock()
    body(self)
    condition.unlock()
  }
  func noteDeviceInvalidation(device: UInt64, pasid: UInt32, base: UInt64, size: UInt64) {
    condition.lock()
    deviceInvalidations.append((device: device, pasid: pasid, base: base, size: size))
    condition.unlock()
  }
  fileprivate func entropy() -> UInt64? {
    condition.lock()
    defer { condition.unlock() }
    return entropySeeded ? generator.next() : nil
  }

  fileprivate func schedule(_ event: AddressChange, deadline: UInt64) {
    condition.lock()
    switch event {
    case .block(let ticket, _, _):
      deadlines[ticket.slot] = deadline
      ends[ticket.slot] = nil
    case .ready(let ticket, _, _, let reason):
      ends[ticket.slot] = reason
      condition.broadcast()
    case .move: break
    }
    condition.unlock()
  }

  fileprivate func park(_ ticket: SleepTicket) -> WaitEnd {
    condition.lock()
    while ends[ticket.slot] == nil { condition.wait() }
    let end = ends[ticket.slot]!
    ends[ticket.slot] = nil
    condition.unlock()
    return end
  }

  struct Copy: UserCopyPrimitive {
    let host: Host
    private func index(_ address: UInt64, _ bytes: UInt64) -> Int? {
      let linear = UInt64(HeapTags.untag(UInt(address)))
      let base = linear >= Host.mappingBase ? Host.mappingBase : Host.userBase
      guard linear >= base, linear - base + bytes <= UInt64(host.wordCount * 8)
      else { return nil }
      return Int(linear - base)
    }
    func loadUserByte(from address: UInt64) -> UInt8? {
      index(address, 1).map { UnsafeRawPointer(host.words).load(fromByteOffset: $0, as: UInt8.self) }
    }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      guard let at = index(address, 1) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt8.self)
      return true
    }
    func loadUserWord(from address: UInt64) -> UInt64? {
      index(address, 8).map {
        UnsafeRawPointer(host.words).loadUnaligned(fromByteOffset: $0, as: UInt64.self)
      }
    }
    func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
      guard let at = index(address, 8) else { return false }
      UnsafeMutableRawPointer(host.words).storeBytes(of: value, toByteOffset: at, as: UInt64.self)
      return true
    }
  }

  struct Word: PinnedWaitWord {
    let copy: Copy
    let address: UInt64
    let width: UInt32
    var physical: WaitAddress {
      WaitAddress(frame: address >> 12, offset: UInt32(truncatingIfNeeded: address & 4095))
    }
    func load() -> UInt64? {
      var value: UInt64 = 0
      for index in 0..<UInt64(width) {
        guard let byte = copy.loadUserByte(from: address + index) else { return nil }
        value |= UInt64(byte) << (index * 8)
      }
      return value
    }
  }

  struct Machine: MemoryCallMachine {
    typealias MemoryLock = HostLock
    let host: Host
    let threadSlot: Int
    let cpuSlot: Int
    var copy: Copy { Copy(host: host) }
    var userRange: Range<UInt64> {
      0x1000..<(Host.mappingBase + UInt64(host.wordCount * 8))
    }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
      let word = Word(copy: copy, address: address, width: width)
      guard word.load() != nil else { return nil }
      return body(word)
    }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {
      host.schedule(event, deadline: deadline)
    }
    func park(_ ticket: SleepTicket) -> WaitEnd { host.park(ticket) }
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {
      if host.memory.pointee.destroy(header) { return }
      host.record { $0.destroyedElsewhere += 1 }
    }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) { XCTFail("a memory call exited its thread") }
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
      if let map = process.pointee.initialMap { _ = host.memory.pointee.releaseAddressSpace(map) }
    }
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation {
      XCTFail("a memory call created a thread")
      return .outOfMemory
    }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult { .unsupported }

    func entitlements(of process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 {
      host.entitlements
    }
    func userMemoryTaggingActive(for process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
      host.memoryTaggingActive
    }
    func placementEntropy() -> UInt64? { host.entropy() }
    func currentCPU() -> Int? { cpuSlot }
    func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? { nil }
    func releaseFileBacking(_ backing: MemoryFileBacking) {
      host.record { $0.releasedFileBackings.append(backing) }
    }
    var translations: HostTranslations { host.translations }
    var virtFaultDirector: UnsafePointer<VirtFaultDirector>? { host.faultDirector }
    var memoryPressureForFreeMemoryObservation: UnsafePointer<KernelMemoryPressure<HostLock>>? {
      host.pressureForFreeMemoryObservation.map { UnsafePointer($0) }
    }
    func memoryFootprintChanged(slot: Int, addressSpace: UInt64, bytes: UInt64) {
      host.record { $0.reportedFootprints[addressSpace] = bytes }
      host.pressureLog.footprintChanged?(addressSpace, bytes)
    }
    func invalidateDeviceTranslations(device: UInt64, pasid: UInt32, base: UInt64, size: UInt64)
      -> Bool {
      host.noteDeviceInvalidation(device: device, pasid: pasid, base: base, size: size)
      return !host.deviceInvalidationFails
    }
    func addressSpaceReleased(_ storage: AddressSpaceStorage, slot: Int) {
      host.record {
        $0.releasedStorage.append(storage)
        if $0.translations.detach(slot: slot) != nil { $0.detachedTables += 1 }
      }
    }
  }
}

extension CallProvider {
  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}

/// One process making calls.
struct Client {
  static let read = MemoryCallConstants.protectionRead
  static let readWrite = MemoryCallConstants.protectionRead | MemoryCallConstants.protectionWrite

  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var calls: KernelCallContext<Host.Machine>
  var memory: KernelMemoryCalls<Host.Machine>
  var handles: HandleCalls<KernelCallContext<Host.Machine>>

  init(_ host: Host, handles count: Int = 32, cpu: Int = 0, addressSpace: Bool = true) {
    self.host = host
    process = host.process(handles: count, addressSpace: addressSpace)
    calls = KernelCallContext(
      space: UnsafePointer(host.space), process: process, machine: host.machine(cpu: cpu))
    memory = KernelMemoryCalls(calls: calls, space: UnsafePointer(host.memory))
    self.handles = HandleCalls(context: calls)
  }

  mutating func create(pages: UInt64, options: UInt64 = 0) -> CallResult {
    memory.call(TarwinCall.memoryCreate, [pages * Host.pageSize, options])
  }
  /// Map `pages` of `object` from page `from`: at the first free address at
  /// or above `address` when one is given, where the kernel draws otherwise.
  mutating func map(
    _ object: UInt64, from: UInt64 = 0, pages: UInt64, protection: UInt64 = Client.readWrite,
    at address: UInt64? = nil, options: UInt64 = 0
  ) -> CallResult {
    memory.call(
      TarwinCall.memoryMap,
      [
        object, from * Host.pageSize, pages * Host.pageSize, protection,
        options, address ?? 0,
      ])
  }
  mutating func unmap(_ base: UInt64, pages: UInt64) -> UInt64 {
    memory.call(TarwinCall.memoryUnmap, [base, pages * Host.pageSize]).status
  }
  mutating func resize(_ object: UInt64, pages: UInt64) -> UInt64 {
    memory.call(TarwinCall.memoryResize, [object, pages * Host.pageSize]).status
  }
  /// Write `values` into `object` at byte `offset`, through user memory.
  mutating func write(_ object: UInt64, offset: UInt64 = 0, _ values: [UInt64]) -> UInt64 {
    for (index, value) in values.enumerated() { host.words[index] = value }
    return memory.call(
      TarwinCall.memoryWrite, [object, offset, Host.userBase, UInt64(values.count * 8)]
    ).status
  }
  /// Read `count` words of `object` at byte `offset`, through user memory.
  mutating func read(_ object: UInt64, offset: UInt64 = 0, count: Int) -> [UInt64]? {
    for index in 0..<count { host.words[index] = 0 }
    guard
      memory.call(TarwinCall.memoryRead, [object, offset, Host.userBase, UInt64(count * 8)]).status
        == 0
    else { return nil }
    return (0..<count).map { host.words[$0] }
  }
  mutating func close(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(handles.call(TarwinCall.handleClose, [name]).status, 0, file: file, line: line)
  }
  /// The handle another process was sent.
  mutating func receive(_ name: UInt64, from other: inout Client) -> UInt64 {
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = other.calls.withObject(named: name, need: 0) { header = $0 }
    return calls.withWriter { table, _ in
      guard
        case .installed(let name) = table.install(
          header!, rights: KernelMemorySpace<HostLock>.memoryRights)
      else { return 0 }
      return name
    }
  }
  /// The process ends: what the task layer does once its last thread is gone.
  func exit() { host.machine().terminated(process: process) }
}

func status(_ code: UInt64) -> UInt64 { code == 0 ? 0 : code | 1 << 32 }
