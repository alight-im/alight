import KCore

public enum DevicePageRequestKind: UInt8, Equatable, Sendable {
  case pageRequestInterface = 1
  case addressTranslationServices = 2
}

public struct DevicePageRequest: Equatable, Sendable {
  public let kind: DevicePageRequestKind
  public let device: UInt64
  public let pasid: UInt32
  public let process: UInt64
  public let address: UInt64
  public let write: Bool
  public let execute: Bool
  /// Exact epoch of the page-table binding whose translation context raised
  /// this request. The device layer copies it from the binding when it takes
  /// the PRI or ATS request; zero is unauthenticated legacy input and is
  /// never serviced. The epoch makes a request queued across unbind and a
  /// later rebind of the same tuple stale instead of valid again.
  public let pageTableEpoch: UInt64

  public init(
    kind: DevicePageRequestKind, device: UInt64, pasid: UInt32, process: UInt64,
    address: UInt64, write: Bool, execute: Bool, pageTableEpoch: UInt64 = 0
  ) {
    self.kind = kind
    self.device = device
    self.pasid = pasid
    self.process = process
    self.address = address
    self.write = write
    self.execute = execute
    self.pageTableEpoch = pageTableEpoch
  }
}

public struct SharedVirtualBinding {
  fileprivate var active = false
  fileprivate var device: UInt64 = 0
  fileprivate var pasid: UInt32 = 0
  fileprivate var process: UInt64 = 0
  fileprivate var generation: UInt64 = 0
  /// Epoch of the page-table binding device requests carry. It is distinct
  /// from the unbind handle generation: the epoch is necessarily visible to
  /// the device layer, while the handle remains the owner's teardown
  /// capability. Zero is never published.
  fileprivate var pageTableEpoch: UInt64 = 0
  /// Doubly linked exact-match chains for the device/PASID and
  /// device/process indexes. Chain links belong to the binding node.
  fileprivate var tupleNext = -1
  fileprivate var tuplePrevious = -1
  fileprivate var processNext = -1
  fileprivate var processPrevious = -1
  /// Doubly linked exact-match chain for the process-wide index, which
  /// lists every active binding of one process across all devices. Memory
  /// revocation walks it to invalidate every device translation of the
  /// process beside the processor's own (section 13.12).
  fileprivate var processWideNext = -1
  fileprivate var processWidePrevious = -1
  /// Bucket-head storage for the two fixed hash indexes. Every slot carries
  /// one bucket of each table whether or not its binding payload is active;
  /// these fields therefore survive payload teardown and reuse.
  fileprivate var tupleBucketHead = -1
  fileprivate var processBucketHead = -1
  fileprivate var processWideBucketHead = -1
  /// Intrusive free-list link while inactive.
  fileprivate var freeNext = -1
  public init() {}
}

public struct SharedVirtualBindingHandle: Equatable, Sendable {
  public let slot: Int
  fileprivate let generation: UInt64
}

/// Caller-owned state for the fixed shared-virtual-addressing indexes. The
/// buckets themselves live in the fixed binding records, so neither binding
/// nor unbinding allocates or scans unrelated slots.
public struct SharedVirtualAddressingIndex {
  public fileprivate(set) var freeHead = -1
  public fileprivate(set) var activeCount = 0
  /// Whether the epoch counter has been initialized. This separate bit
  /// lets zeroed caller storage mean "not started" while a started counter
  /// that reached zero means exhaustion.
  public fileprivate(set) var pageTableEpochsStarted = false
  /// Next never-reused page-table binding epoch. Once started, zero means
  /// the table's epoch space is exhausted; no further binding can be
  /// published then. Keeping the counter table-wide rather than per slot is
  /// what makes a retired epoch stale even when the replacement binding
  /// occupies another record.
  public fileprivate(set) var nextPageTableEpoch: UInt64 = 0
  public init() {}
}

/// Fixed-capacity shared-virtual-addressing bindings. `process` is the kernel
/// identity of the process page tables in the host model. A device has at most
/// one binding for those tables, and a PASID never names two active processes
/// on the same device. Device requests carry the hardware tuple, not this
/// handle; the handle is only the owner's unbind capability.
public struct SharedVirtualAddressingTable: ~Copyable {
  private let bindings: RecordTable<SharedVirtualBinding>
  private let index: RecordCell<SharedVirtualAddressingIndex>

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(
    bindings: UnsafeMutableBufferPointer<SharedVirtualBinding>,
    index: UnsafeMutablePointer<SharedVirtualAddressingIndex>
  ) {
    for i in bindings.indices {
      let generation = unsafe bindings[i].generation  // Invariant: the bindings storage is the caller's, initialized for its whole count and pinned for the table's life; every index written is inside its count.
      let pageTableEpoch = unsafe bindings[i].pageTableEpoch  // Invariant: same bindings storage contract; the read is inside the caller-owned count.
      unsafe bindings[i] = SharedVirtualBinding()  // Invariant: same bindings storage contract; the write is inside the caller-owned count.
      unsafe bindings[i].generation = generation  // Invariant: same bindings storage contract; the write is inside the caller-owned count.
      unsafe bindings[i].pageTableEpoch = pageTableEpoch  // Invariant: same bindings storage contract; the write is inside the caller-owned count.
      unsafe bindings[i].tupleBucketHead = -1  // Invariant: same bindings storage contract; the write is inside the caller-owned count.
      unsafe bindings[i].processBucketHead = -1  // Invariant: same bindings storage contract; the write is inside the caller-owned count.
      unsafe bindings[i].processWideBucketHead = -1  // Invariant: same bindings storage contract; the write is inside the caller-owned count.
      unsafe bindings[i].freeNext = i + 1 == bindings.count ? -1 : i + 1  // Invariant: same bindings storage contract; the write is inside the caller-owned count.
    }
    // The epoch counter deliberately survives initialization once started:
    // the table veneer is valueless state over caller-pinned storage, and
    // resetting the counter could make a request of a retired binding valid
    // again. Zeroed storage has not started and begins at one here.
    if unsafe index.pointee.pageTableEpochsStarted == false {  // Invariant: the index cell is the caller's pinned storage, initialized before use; the read is of its own word.
      unsafe index.pointee.nextPageTableEpoch = 1  // Invariant: same index-cell contract; the write is of the caller-pinned cell.
      unsafe index.pointee.pageTableEpochsStarted = true  // Invariant: same index-cell contract; the write is of the caller-pinned cell.
    }
    unsafe index.pointee.freeHead = bindings.isEmpty ? -1 : 0  // Invariant: same index-cell contract; the write is of the caller-pinned cell.
    unsafe index.pointee.activeCount = 0  // Invariant: same index-cell contract; the write is of the caller-pinned cell.
    self.bindings = unsafe RecordTable(bindings)  // Invariant: the bindings buffer is now exclusively the table's, kept allocated for its life, and nothing outside its count is reached.
    self.index = unsafe RecordCell(index)  // Invariant: the index cell is now exclusively the table's, kept allocated for its life.
  }

  /// The table over storage a plain initializer already initialized, as it
  /// is now. The structure is a stateless veneer — every byte of its state
  /// is the caller's storage — so a kernel that cannot hold a noncopyable
  /// value constructs the veneer where it uses one. Constructing the plain
  /// initializer once and adopting from then on is the same table.
  // Invariant: as for `init(bindings:index:)`, except that the storage must
  // already carry the initialization or a live table's state.
  public init(
    continuing bindings: UnsafeMutableBufferPointer<SharedVirtualBinding>,
    index: UnsafeMutablePointer<SharedVirtualAddressingIndex>
  ) {
    self.bindings = unsafe RecordTable(bindings)
    self.index = unsafe RecordCell(index)
  }

  /// SplitMix-style finalizer. Kernel-controlled device, process and PASID
  /// identities are avalanche-mixed before choosing a fixed bucket so ordinary
  /// sequential identities do not form one chain.
  private static func avalanche(_ input: UInt64) -> UInt64 {
    var value = input
    value ^= value >> 30
    value = value &* 0xbf58_476d_1ce4_e5b9
    value ^= value >> 27
    value = value &* 0x94d0_49bb_1331_11eb
    value ^= value >> 31
    return value
  }

  private func bucket(_ mixed: UInt64) -> Int {
    Int(mixed % UInt64(bindings.count))
  }

  private func tupleBucket(device: UInt64, pasid: UInt32) -> Int {
    bucket(Self.avalanche(device ^ (UInt64(pasid) << 32)))
  }

  private func processBucket(device: UInt64, process: UInt64) -> Int {
    bucket(Self.avalanche(device ^ (process &* 0x9e37_79b9_7f4a_7c15)))
  }

  private func processWideBucket(process: UInt64) -> Int {
    bucket(Self.avalanche(process &* 0x2545_f491_4f6c_dd1d))
  }

  private func linkTuple(_ slot: Int) {
    let head = tupleBucket(device: bindings[slot].device, pasid: bindings[slot].pasid)
    let old = bindings[head].tupleBucketHead
    bindings[slot].tuplePrevious = -1
    bindings[slot].tupleNext = old
    if old >= 0 { bindings[old].tuplePrevious = slot }
    bindings[head].tupleBucketHead = slot
  }

  private func unlinkTuple(_ slot: Int) {
    let head = tupleBucket(device: bindings[slot].device, pasid: bindings[slot].pasid)
    let previous = bindings[slot].tuplePrevious
    let next = bindings[slot].tupleNext
    if previous == -1 {
      bindings[head].tupleBucketHead = next
    } else {
      bindings[previous].tupleNext = next
    }
    if next >= 0 { bindings[next].tuplePrevious = previous }
    bindings[slot].tuplePrevious = -1
    bindings[slot].tupleNext = -1
  }

  private func linkProcess(_ slot: Int) {
    let head = processBucket(device: bindings[slot].device, process: bindings[slot].process)
    let old = bindings[head].processBucketHead
    bindings[slot].processPrevious = -1
    bindings[slot].processNext = old
    if old >= 0 { bindings[old].processPrevious = slot }
    bindings[head].processBucketHead = slot
  }

  private func unlinkProcess(_ slot: Int) {
    let head = processBucket(device: bindings[slot].device, process: bindings[slot].process)
    let previous = bindings[slot].processPrevious
    let next = bindings[slot].processNext
    if previous == -1 {
      bindings[head].processBucketHead = next
    } else {
      bindings[previous].processNext = next
    }
    if next >= 0 { bindings[next].processPrevious = previous }
    bindings[slot].processPrevious = -1
    bindings[slot].processNext = -1
  }

  private func linkProcessWide(_ slot: Int) {
    let head = processWideBucket(process: bindings[slot].process)
    let old = bindings[head].processWideBucketHead
    bindings[slot].processWidePrevious = -1
    bindings[slot].processWideNext = old
    if old >= 0 { bindings[old].processWidePrevious = slot }
    bindings[head].processWideBucketHead = slot
  }

  private func unlinkProcessWide(_ slot: Int) {
    let head = processWideBucket(process: bindings[slot].process)
    let previous = bindings[slot].processWidePrevious
    let next = bindings[slot].processWideNext
    if previous == -1 {
      bindings[head].processWideBucketHead = next
    } else {
      bindings[previous].processWideNext = next
    }
    if next >= 0 { bindings[next].processWidePrevious = previous }
    bindings[slot].processWidePrevious = -1
    bindings[slot].processWideNext = -1
  }

  private func linkIndexes(_ slot: Int) {
    linkTuple(slot)
    linkProcess(slot)
    linkProcessWide(slot)
  }

  private func unlinkIndexes(_ slot: Int) {
    unlinkTuple(slot)
    unlinkProcess(slot)
    unlinkProcessWide(slot)
  }

  private func index(
    device: UInt64, pasid: UInt32
  ) -> Int? {
    var probes = 0
    return index(device: device, pasid: pasid, probes: &probes)
  }

  private func index(
    device: UInt64, pasid: UInt32, probes: inout Int
  ) -> Int? {
    guard !bindings.isEmpty else { return nil }
    var slot = bindings[tupleBucket(device: device, pasid: pasid)].tupleBucketHead
    while slot >= 0 {
      probes += 1
      if bindings[slot].active && bindings[slot].device == device && bindings[slot].pasid == pasid {
        return slot
      }
      slot = bindings[slot].tupleNext
    }
    return nil
  }

  private func processIndex(
    device: UInt64, process: UInt64
  ) -> Int? {
    var probes = 0
    return processIndex(device: device, process: process, probes: &probes)
  }

  private func processIndex(
    device: UInt64, process: UInt64, probes: inout Int
  ) -> Int? {
    guard !bindings.isEmpty else { return nil }
    var slot = bindings[processBucket(device: device, process: process)].processBucketHead
    while slot >= 0 {
      probes += 1
      if bindings[slot].active && bindings[slot].device == device && bindings[slot].process == process {
        return slot
      }
      slot = bindings[slot].processNext
    }
    return nil
  }

  /// Diagnostic chain lengths used by scale tests. Production fault servicing
  /// does not expose or depend on them.
  borrowing func tupleLookupProbeCount(device: UInt64, pasid: UInt32) -> Int {
    var probes = 0
    _ = index(device: device, pasid: pasid, probes: &probes)
    return probes
  }

  borrowing func processLookupProbeCount(device: UInt64, process: UInt64) -> Int {
    var probes = 0
    _ = processIndex(device: device, process: process, probes: &probes)
    return probes
  }

  public borrowing func bind(device: UInt64, pasid: UInt32, process: UInt64)
    -> SharedVirtualBindingHandle? {
    // PASID zero is the no-PASID traffic name on supported interconnects and
    // is never a process binding. Lookup and duplicate checks use exact-match
    // chains rather than scanning the fixed binding table.
    guard device != 0, pasid != 0, process != 0,
      index(device: device, pasid: pasid) == nil,
      processIndex(device: device, process: process) == nil
    else { return nil }
    let slot = index.pointee.freeHead
    guard slot >= 0, bindings.indices.contains(slot), !bindings[slot].active,
      index.pointee.activeCount < bindings.count, bindings[slot].generation != .max,
      index.pointee.nextPageTableEpoch != 0
    else { return nil }
    let pageTableEpoch = index.pointee.nextPageTableEpoch
    index.pointee.nextPageTableEpoch = pageTableEpoch == .max ? 0 : pageTableEpoch + 1
    index.pointee.freeHead = bindings[slot].freeNext
    bindings[slot].freeNext = -1
    bindings[slot].generation += 1
    bindings[slot].pageTableEpoch = pageTableEpoch
    bindings[slot].active = true
    bindings[slot].device = device
    bindings[slot].pasid = pasid
    bindings[slot].process = process
    linkIndexes(slot)
    index.pointee.activeCount += 1
    return SharedVirtualBindingHandle(slot: slot, generation: bindings[slot].generation)
  }

  /// The invalidation closure must remove or acknowledge every device ATC/PRI
  /// translation for this binding before returning true. The binding remains
  /// usable on false; a stale or partial teardown is never published.
  public borrowing func unbind(
    _ handle: SharedVirtualBindingHandle,
    invalidateDevice: (UInt64, UInt32, UInt64) -> Bool
  ) -> Bool {
    guard bindings.indices.contains(handle.slot), bindings[handle.slot].active,
      bindings[handle.slot].generation == handle.generation
    else { return false }
    let slot = handle.slot
    let device = bindings[slot].device
    let pasid = bindings[slot].pasid
    let process = bindings[slot].process
    guard invalidateDevice(device, pasid, process) else { return false }
    unlinkIndexes(slot)
    let generation = bindings[slot].generation
    bindings[slot].active = false
    bindings[slot].device = 0
    bindings[slot].pasid = 0
    bindings[slot].process = 0
    bindings[slot].generation = generation
    bindings[slot].freeNext = index.pointee.freeHead
    index.pointee.freeHead = slot
    index.pointee.activeCount -= 1
    return true
  }

  /// The nonzero epoch a device layer stamps on requests of this exact
  /// binding, or nil when no active binding joins the tuple to the process.
  /// Lookup uses the same exact-match chain as fault servicing, so obtaining
  /// evidence never scans unrelated bindings.
  public borrowing func pageTableEpoch(device: UInt64, pasid: UInt32, process: UInt64) -> UInt64? {
    guard let slot = index(device: device, pasid: pasid), bindings[slot].process == process
    else { return nil }
    let epoch = bindings[slot].pageTableEpoch
    return epoch == 0 ? nil : epoch
  }

  /// Whether the request carries this binding's exact page-table epoch.
  private func authenticated(_ request: DevicePageRequest, binding slot: Int) -> Bool {
    request.pageTableEpoch != 0 && request.pageTableEpoch == bindings[slot].pageTableEpoch
  }

  /// §13.12 full device fault servicing: like a CPU fault, the binding is
  /// validated, the mapping permission checked and the backing restored —
  /// compressed and swapped pages are as transparent to the device as they
  /// are to the CPU. The result is exactly the translation permission the
  /// device context may publish; an unbind-able or unresolvable request is an
  /// exception and never publishes a translation to unbacked memory.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func serviceFault(
    _ request: DevicePageRequest,
    userSpace: borrowing UserAddressSpace,
    space: borrowing MemoryObjectSpace,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    fileReadAhead: FileReadAheadContext? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> ObjectFaultResolution {
    guard let slot = index(device: request.device, pasid: request.pasid),
      bindings[slot].process == request.process, authenticated(request, binding: slot)
    else { return .exception }
    return unsafe userSpace.resolveFault(
      space: space, address: request.address, write: request.write, execute: request.execute,
      frameScratch: frameScratch, compressedPool: &pool,
      ledger: &ledger, key: key, swapInput: swapInput,
      compressedScratch: compressedScratch, nonceScratch: nonceScratch,
      pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
      upgradeFilePage: upgradeFilePage, fileReadAhead: fileReadAhead,
      compressedPools: population)
  }

  /// Service a device page request through the same mapping permission path
  /// used for a CPU fault. The caller supplies the process page tables that
  /// correspond to the process identity in the binding.
  public borrowing func service(
    _ request: DevicePageRequest, space: borrowing UserAddressSpace
  ) -> MappingInfo? {
    guard let slot = index(device: request.device, pasid: request.pasid),
      bindings[slot].process == request.process, authenticated(request, binding: slot)
    else { return nil }
    return space.lookup(request.address, write: request.write, execute: request.execute)
  }

  /// Every active binding of one process, across every device, as
  /// `(device, pasid)` pairs. Memory revocation of a process's translations
  /// — unmap, protect, copy-on-write, compression, swap and teardown — walks
  /// this index so the device translation caches bound to the process are
  /// invalidated beside the processors' own: without it a device would keep
  /// an access the processor no longer has, against "with the same
  /// permissions" of section 13.12, and a reclaimed frame could be written
  /// through a stale device translation while it serves another owner. The
  /// walk costs the process's own bindings and its bucket chain, never the
  /// table. The visitor runs under the caller's exclusion and must not bind
  /// or unbind.
  public borrowing func forEachActiveBinding(
    process: UInt64, _ visit: (UInt64, UInt32) -> Void
  ) -> Int {
    guard !bindings.isEmpty else { return 0 }
    var count = 0
    var slot = bindings[processWideBucket(process: process)].processWideBucketHead
    while slot >= 0 {
      if bindings[slot].active && bindings[slot].process == process {
        count += 1
        visit(bindings[slot].device, bindings[slot].pasid)
      }
      slot = bindings[slot].processWideNext
    }
    return count
  }

  /// Drop every active binding of one process in one chain walk, calling
  /// `invalidate` for each before its record leaves the indexes. This is
  /// memory teardown's wholesale form of `unbind`: the process's tables
  /// are going, so no device translation of them may survive, and the
  /// records are the memory manager's alone — the device layer keeps its
  /// own PASID state, which section 22.1 rule 7 orders. `invalidate`
  /// answers false where the device context is already gone; the record is
  /// dropped all the same, because the process's memory is being reused
  /// either way and keeping the record could never make that safe again.
  /// The count dropped. The work is the process's own bindings.
  public borrowing func dropAll(
    process: UInt64, invalidate: (UInt64, UInt32, UInt64) -> Bool
  ) -> Int {
    guard !bindings.isEmpty else { return 0 }
    var count = 0
    var slot = bindings[processWideBucket(process: process)].processWideBucketHead
    while slot >= 0 {
      let next = bindings[slot].processWideNext
      if bindings[slot].active && bindings[slot].process == process {
        count += 1
        _ = invalidate(bindings[slot].device, bindings[slot].pasid, process)
        unlinkIndexes(slot)
        let generation = bindings[slot].generation
        bindings[slot].active = false
        bindings[slot].device = 0
        bindings[slot].pasid = 0
        bindings[slot].process = 0
        bindings[slot].generation = generation
        bindings[slot].freeNext = index.pointee.freeHead
        index.pointee.freeHead = slot
        index.pointee.activeCount -= 1
      }
      slot = next
    }
    return count
  }

  /// Diagnostic chain length of one process-wide enumeration, for scale
  /// tests. Production revocation does not expose or depend on it.
  borrowing func processWideChainProbeCount(process: UInt64) -> Int {
    guard !bindings.isEmpty else { return 0 }
    var probes = 0
    var slot = bindings[processWideBucket(process: process)].processWideBucketHead
    while slot >= 0 {
      probes += 1
      slot = bindings[slot].processWideNext
    }
    return probes
  }
}
