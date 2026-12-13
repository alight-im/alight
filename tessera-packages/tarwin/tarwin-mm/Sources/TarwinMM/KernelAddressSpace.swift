import KCore

public enum KernelRegionKind: UInt8, Equatable, Sendable {
  case directMap = 0
  case kernelStack = 1
  case perCPU = 2
  case allocator = 3
  case code = 4
  case pageTables = 5
}

public struct KernelRegion {
  fileprivate var active = false
  fileprivate var kind = KernelRegionKind.directMap
  fileprivate var base: UInt64 = 0
  fileprivate var size: UInt64 = 0
  fileprivate var writable = false
  fileprivate var executable = false
  fileprivate var randomSlide: UInt64 = 0
  /// Intrusive base-address AVL links while active and the fixed free-list
  /// link while inactive. Kernel layout operations must not scan capacity
  /// merely because a larger boot table was provisioned.
  fileprivate var treeLeft = -1
  fileprivate var treeRight = -1
  fileprivate var treeHeight: UInt8 = 0
  fileprivate var freeNext = -1
  public init() {}
}

/// Caller-owned index state for the fixed kernel-region table. Keeping the
/// state outside the payload records lets every operation be exact even
/// though `install` itself is borrowing for the architecture boot code.
/// No AVL helper recurses (§8.1 rule 5): each keeps its way down the tree in a
/// `TreePath` in its own frame, so the stack an operation takes is fixed
/// whatever the tree holds (§8.3).
public struct KernelAddressLayoutIndex {
  public fileprivate(set) var freeHead = -1
  public fileprivate(set) var treeRoot = -1
  public fileprivate(set) var activeCount = 0
  public fileprivate(set) var lastLookupProbes = 0
  public fileprivate(set) var lastMutationProbes = 0
  /// Live writable page-table regions. Boot sealing changes this summary in
  /// constant time rather than walking the tree for every permission query.
  public fileprivate(set) var writablePageTableRegions = 0
  public init() {}
}

/// Kernel-address-space layout policy. Architecture code programs the MMU;
/// this fixed table is the authority that rejects executable writable memory
/// and executable direct-map aliases before any page-table write exists.
/// Active regions are a base-address AVL tree: permission checks and overlap
/// proofs follow tree depth, never the table's provisioned capacity.
public struct KernelAddressLayout: ~Copyable {
  private let regions: RecordTable<KernelRegion>
  private let index: RecordCell<KernelAddressLayoutIndex>
  public let architecture: MemoryArchitecture
  public let userBits: UInt8
  public let aarch64LPA2: Bool
  private var bootFinished = false

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(
    regions: UnsafeMutableBufferPointer<KernelRegion>,
    index: UnsafeMutablePointer<KernelAddressLayoutIndex>,
    architecture: MemoryArchitecture,
    userBits: UInt8, aarch64LPA2: Bool = false
  ) {
    guard kernelAddressWidth(architecture, userBits: userBits, aarch64LPA2: aarch64LPA2) != nil
    else { return nil }
    for i in regions.indices {
      unsafe regions[i] = KernelRegion()
      unsafe regions[i].freeNext = i + 1 == regions.count ? -1 : i + 1
    }
    unsafe index.pointee = KernelAddressLayoutIndex()
    unsafe index.pointee.freeHead = regions.isEmpty ? -1 : 0
    self.regions = unsafe RecordTable(regions)
    self.index = unsafe RecordCell(index)
    self.architecture = architecture
    self.userBits = userBits
    self.aarch64LPA2 = aarch64LPA2
  }

  private func end(_ slot: Int) -> UInt64 { regions[slot].base + regions[slot].size }

  private func height(_ slot: Int) -> Int {
    slot >= 0 ? Int(regions[slot].treeHeight) : 0
  }

  private func updateHeight(_ slot: Int) {
    regions[slot].treeHeight = UInt8(
      1 + max(height(regions[slot].treeLeft), height(regions[slot].treeRight)))
  }

  private func rotateLeft(_ root: Int) -> Int {
    let right = regions[root].treeRight
    let moved = regions[right].treeLeft
    regions[root].treeRight = moved
    regions[right].treeLeft = root
    updateHeight(root)
    updateHeight(right)
    return right
  }

  private func rotateRight(_ root: Int) -> Int {
    let left = regions[root].treeLeft
    let moved = regions[left].treeRight
    regions[root].treeLeft = moved
    regions[left].treeRight = root
    updateHeight(root)
    updateHeight(left)
    return left
  }

  private func rebalanced(_ root: Int) -> Int {
    updateHeight(root)
    let balance = height(regions[root].treeLeft) - height(regions[root].treeRight)
    if balance > 1 {
      let left = regions[root].treeLeft
      if height(regions[left].treeLeft) < height(regions[left].treeRight) {
        regions[root].treeLeft = rotateLeft(left)
      }
      return rotateRight(root)
    }
    if balance < -1 {
      let right = regions[root].treeRight
      if height(regions[right].treeRight) < height(regions[right].treeLeft) {
        regions[root].treeRight = rotateRight(right)
      }
      return rotateLeft(root)
    }
    return root
  }

  private func insertNode(_ root: Int, slot: Int, probes: inout Int) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      probes += 1
      path.push(node)
      node = regions[slot].base < regions[node].base ? regions[node].treeLeft : regions[node].treeRight
    }
    var subtree = slot
    while let parent = path.pop() {
      if regions[slot].base < regions[parent].base {
        regions[parent].treeLeft = subtree
      } else {
        regions[parent].treeRight = subtree
      }
      subtree = rebalanced(parent)
    }
    return subtree
  }

  /// Greatest active region base at or below `base`. Since active regions are
  /// disjoint and sorted, this single predecessor is also the only region
  /// that can contain an address or overlap a new extent.
  private func floorNode(_ base: UInt64, probes: inout Int) -> Int? {
    var cursor = index.pointee.treeRoot
    var result = -1
    while cursor >= 0 {
      probes += 1
      if regions[cursor].base == base { return cursor }
      if regions[cursor].base < base {
        result = cursor
        cursor = regions[cursor].treeRight
      } else {
        cursor = regions[cursor].treeLeft
      }
    }
    return result >= 0 ? result : nil
  }

  private func overlap(base: UInt64, size: UInt64, probes: inout Int) -> Int? {
    let end = base + size
    guard let slot = floorNode(end - 1, probes: &probes) else { return nil }
    return regions[slot].base < end && base < self.end(slot) ? slot : nil
  }

  public borrowing func install(
    kind: KernelRegionKind, base: UInt64, size: UInt64, randomSlide: UInt64?
  ) -> Bool {
    index.pointee.lastMutationProbes = 0
    guard size != 0, validExtent(base, length: size),
      kernelAddressRangeContains(
        architecture, userBits: userBits, address: base, length: size,
        aarch64LPA2: aarch64LPA2)
    else { return false }

    var writable = true
    var executable = false
    switch kind {
    case .directMap:
      writable = true
      executable = false
    case .kernelStack, .perCPU, .allocator:
      guard randomSlide != nil else { return false }
    case .code:
      writable = false
      executable = true
    case .pageTables:
      writable = !bootFinished
      executable = false
    }

    var probes = 0
    guard overlap(base: base, size: size, probes: &probes) == nil
    else {
      index.pointee.lastMutationProbes = probes
      return false
    }
    let slot = index.pointee.freeHead
    guard slot >= 0, regions.indices.contains(slot), !regions[slot].active
    else {
      index.pointee.lastMutationProbes = probes
      return false
    }
    index.pointee.freeHead = regions[slot].freeNext
    regions[slot].freeNext = -1
    regions[slot].active = true
    regions[slot].kind = kind
    regions[slot].base = base
    regions[slot].size = size
    regions[slot].writable = writable
    regions[slot].executable = executable
    regions[slot].randomSlide = randomSlide ?? 0
    regions[slot].treeLeft = -1
    regions[slot].treeRight = -1
    regions[slot].treeHeight = 1
    var insertProbes = 0
    index.pointee.treeRoot = insertNode(index.pointee.treeRoot, slot: slot, probes: &insertProbes)
    index.pointee.activeCount += 1
    if kind == .pageTables && writable { index.pointee.writablePageTableRegions += 1 }
    index.pointee.lastMutationProbes = probes + insertProbes
    return true
  }

  /// A kernel access may never execute through a writable or direct-map
  /// region. Reads and writes remain subject to the region's own permission.
  /// The lookup examines only the AVL path to the containing predecessor.
  public borrowing func permits(
    _ address: UInt64, length: UInt64, write: Bool, execute: Bool
  ) -> Bool {
    guard validExtent(address, length: length) else {
      index.pointee.lastLookupProbes = 0
      return false
    }
    var probes = 0
    defer { index.pointee.lastLookupProbes = probes }
    guard let slot = floorNode(address, probes: &probes),
      withinRange(
        address, length: length, lower: regions[slot].base, upper: regions[slot].base + regions[slot].size)
    else { return false }
    if execute {
      return regions[slot].executable && !regions[slot].writable && regions[slot].kind == .code
    }
    return !write || regions[slot].writable
  }

  /// Whether the whole extent is inside one active page-table region. Boot
  /// table writers use this kind evidence in addition to the write permission
  /// query: before sealing a writable kernel-stack or allocator extent must
  /// not be mistaken for the memory that holds translation state. The lookup
  /// is the same AVL predecessor proof as `permits`, so it costs the tree path
  /// rather than the layout population.
  public borrowing func containsPageTableMemory(_ address: UInt64, length: UInt64) -> Bool {
    guard validExtent(address, length: length) else {
      index.pointee.lastLookupProbes = 0
      return false
    }
    var probes = 0
    defer { index.pointee.lastLookupProbes = probes }
    guard let slot = floorNode(address, probes: &probes),
      withinRange(
        address, length: length, lower: regions[slot].base,
        upper: regions[slot].base + regions[slot].size)
    else { return false }
    return regions[slot].kind == .pageTables
  }

  /// Visit every active page-table region in ascending base order, stopping
  /// with false if the caller's machine operation fails. The layout owns the
  /// security policy but never programs an MMU itself; boot composition can
  /// use this exact enumeration to make the machine mappings of the table
  /// memory read-only before calling `finishBoot`, which then seals the
  /// layout authority. The one-time walk visits active regions only through
  /// the region tree and allocates nothing.
  public borrowing func forEachPageTableRegion(_ visit: (UInt64, UInt64) -> Bool) -> Bool {
    var path = TreePath()
    var node = index.pointee.treeRoot
    while true {
      while node >= 0 {
        path.push(node)
        node = regions[node].treeLeft
      }
      guard let current = path.pop() else { return true }
      if regions[current].active && regions[current].kind == .pageTables {
        guard visit(regions[current].base, regions[current].size) else { return false }
      }
      node = regions[current].treeRight
    }
  }

  private func sealPageTables(in subtree: Int) {
    var path = TreePath()
    var node = subtree
    while true {
      while node >= 0 {
        path.push(node)
        node = regions[node].treeLeft
      }
      guard let current = path.pop() else { return }
      if regions[current].active && regions[current].kind == .pageTables {
        regions[current].writable = false
      }
      node = regions[current].treeRight
    }
  }

  /// After boot the code page tables become read-only. The one-time sealing
  /// walk visits active regions only; the later permission query is constant
  /// time through the maintained writable-region count. No later install can
  /// reopen them because `bootFinished` is part of the permission input.
  public mutating func finishBoot() {
    bootFinished = true
    if index.pointee.writablePageTableRegions != 0 {
      sealPageTables(in: index.pointee.treeRoot)
    }
    index.pointee.writablePageTableRegions = 0
  }

  public borrowing func pageTablesWritable() -> Bool {
    index.pointee.writablePageTableRegions != 0
  }

  public borrowing func activeRegionCount() -> Int { index.pointee.activeCount }
  public borrowing func lastLookupProbeCount() -> Int { index.pointee.lastLookupProbes }
  public borrowing func lastMutationProbeCount() -> Int { index.pointee.lastMutationProbes }
}


/// The block the kernel's non-executable direct map is built from. §13.2:
/// on aarch64 with the 16 KiB granule the direct map uses 32 MiB blocks, and
/// 64 GiB blocks where FEAT_LPA2 is in use (the granule has no 64 GiB block
/// without it); x64 and rv64 use 1 GiB blocks. This is the largest block of
/// the translation mode. The direct map does not use base pages:
/// fragmentation of physical memory is represented by skipping empty aligned
/// blocks. Passing the LPA2 flag for another ISA is invalid evidence and
/// yields 0, which no block matches.
public func kernelDirectMapBlockLength(
  _ architecture: MemoryArchitecture, aarch64LPA2: Bool = false
) -> UInt64 {
  switch architecture {
  case .aarch64: return aarch64LPA2 ? UInt64(1) << 36 : UInt64(1) << 25
  case .x64, .rv64: return aarch64LPA2 ? 0 : UInt64(1) << 30
  }
}

/// Whether a direct-map block of `length` exists in the translation mode.
/// With FEAT_LPA2 an aarch64 direct map holds 64 GiB blocks and, for memory
/// that fills no 64 GiB block, the 32 MiB blocks it has without the feature.
public func kernelDirectMapBlockLengthPermitted(
  _ architecture: MemoryArchitecture, length: UInt64, aarch64LPA2: Bool = false
) -> Bool {
  let largest = kernelDirectMapBlockLength(architecture, aarch64LPA2: aarch64LPA2)
  guard largest != 0, length != 0 else { return false }
  if length == largest { return true }
  return architecture == .aarch64 && aarch64LPA2 && length == UInt64(1) << 25
}

public struct KernelDirectMapBlock: Equatable, Sendable {
  public let physicalBase: UInt64
  public let length: UInt64

  public init(physicalBase: UInt64, length: UInt64) {
    self.physicalBase = physicalBase
    self.length = length
  }
}

/// Memory-map kinds whose bytes are physical memory the kernel may own now,
/// consume during boot, or later reclaim. `reserved` is deliberately outside
/// the direct-map requirement because firmware memory maps use it for both
/// kernel-inaccessible RAM and MMIO holes; device memory receives explicit
/// physical-object mappings instead. `unusable` is never memory.
private func directMapRequiredKind(_ kind: PhysicalMemoryMapKind) -> Bool {
  switch kind {
  case .usable, .firmwareRuntimeCode, .firmwareRuntimeData, .acpiReclaimable, .acpiNVS,
    .persistent, .bootSet, .bootInformation, .panicRecord:
    return true
  case .reserved, .unusable:
    return false
  }
}

/// Validate the physical half of the §13.14 direct map before architecture
/// code publishes it. Every memory-map byte the kernel may own or consume is
/// covered by an aligned whole direct-map block. Blocks are sorted, disjoint,
/// of a block size the translation mode has and inside the §32 physical
/// limit. Empty aligned blocks may be absent, but a block that contributes no
/// required byte is rejected: the direct map is complete for physical memory,
/// not an executable or speculative alias of unrelated address space.
///
/// Validation is linear in the input descriptors because checking every input
/// byte is the operation itself. It allocates nothing and runs once at boot.
// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call, or this structure's own storage, fixed for its life.
// Every position and byte count used comes from those counts or from the
// structure's page geometry, so no access leaves them.
public func validKernelDirectMapBlocks(
  entries: UnsafeBufferPointer<PhysicalMemoryMapEntry>,
  blocks: UnsafeBufferPointer<KernelDirectMapBlock>,
  architecture: MemoryArchitecture, aarch64LPA2: Bool = false
) -> Bool {
  guard unsafe validPhysicalMemoryMap(entries) else { return false }
  var previousEnd: UInt64 = 0
  for index in blocks.indices {
    let block = unsafe blocks[index]
    guard
      kernelDirectMapBlockLengthPermitted(
        architecture, length: block.length, aarch64LPA2: aarch64LPA2),
      alignedTo(block.physicalBase, alignment: block.length),
      validExtent(block.physicalBase, length: block.length),
      block.physicalBase + block.length <= physicalMemoryAddressLimit
    else { return false }
    if index != 0 && block.physicalBase < previousEnd { return false }
    previousEnd = block.physicalBase + block.length
  }

  var blockIndex = 0
  var blockUsed = false
  var requiredAny = false
  for unsafe entry in unsafe entries {
    guard let kind = entry.kind(), directMapRequiredKind(kind) else { continue }
    requiredAny = true
    let entryEnd = entry.base + entry.length
    var position = entry.base
    while position < entryEnd {
      // Retire every block wholly before the required position. Because the
      // end test is strict equality too, a block that ends exactly here can
      // never hold the byte. Retiring rather than treating equality as
      // coverage both rejects an empty interior block and makes the advance
      // below strictly positive.
      while blockIndex < blocks.count {
        let retired = unsafe blocks[blockIndex]
        guard position < retired.physicalBase + retired.length else {
          guard blockUsed else { return false }
          blockIndex += 1
          blockUsed = false
          continue
        }
        break
      }
      guard blockIndex < blocks.count else { return false }
      let block = unsafe blocks[blockIndex]
      let blockEnd = block.physicalBase + block.length
      // Sorted disjoint blocks make this a complete coverage proof: if this
      // block does not contain the required position, it was either an
      // unrelated extra block or coverage has a gap no later block can fill.
      guard block.physicalBase <= position, position < blockEnd else { return false }
      blockUsed = true
      position = min(entryEnd, blockEnd)
    }
  }
  // Every supplied block must have contributed. A trailing block that covers
  // no memory-map byte is not part of the physical-memory direct map, and an
  // interior empty block was rejected while being retired above.
  return requiredAny && blockUsed && blockIndex == blocks.count - 1
}

/// Emit aligned small blocks over one byte range, or a large block for each
/// aligned large window the contiguous range fills completely. The caller has
/// already proved nonnegative power-of-two lengths and `start < end`; the
/// arithmetic cannot wrap because memory-map extents are below §32's limit.
private func emitDirectMapBlocksCovering(
  start: UInt64, end: UInt64, smallLength: UInt64, largeLength: UInt64?,
  emit: (UInt64, UInt64) -> Bool
) -> Bool {
  var position = start
  while position < end {
    guard let largeLength else {
      var block = position / smallLength
      let last = (end - 1) / smallLength
      while true {
        guard emit(block * smallLength, smallLength) else { return false }
        guard block < last else { break }
        block += 1
      }
      return true
    }

    let largeBase = position & ~(largeLength - 1)
    let largeEnd = largeBase + largeLength
    let chunkEnd = min(end, largeEnd)
    if position == largeBase, chunkEnd == largeEnd {
      // A large block is canonical only when the contiguous required run
      // fills every byte it would alias. Sparse or edge memory takes the
      // smaller form instead of widening ownership over unrelated holes.
      guard emit(largeBase, largeLength) else { return false }
    } else {
      var block = position / smallLength
      let last = (chunkEnd - 1) / smallLength
      while true {
        guard emit(block * smallLength, smallLength) else { return false }
        guard block < last else { break }
        block += 1
      }
    }
    position = chunkEnd
  }
  return true
}

/// Visit the canonical direct-map plan once in ascending physical order.
/// Uniform modes emit their one aligned block form wherever it contains a
/// required byte. With aarch64 FEAT_LPA2, contiguous required memory that
/// exactly fills aligned 64 GiB windows emits those windows as large blocks;
/// memory at their edges or in holes emits only the contributing aligned
/// 32 MiB blocks. Empty aligned blocks are absent and duplicates arising when
/// two required runs share one small block are emitted once, exactly as
/// `validKernelDirectMapBlocks` requires.
// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call. Every emitted base is derived from validated map
// extents below the section 32 physical-memory ceiling.
private func forEachPlannedKernelDirectMapBlock(
  entries: UnsafeBufferPointer<PhysicalMemoryMapEntry>, smallLength: UInt64,
  largeLength: UInt64?, emit: (UInt64, UInt64) -> Bool
) -> Bool {
  guard smallLength != 0, smallLength & (smallLength - 1) == 0,
    unsafe validPhysicalMemoryMap(entries)
  else { return false }
  if let largeLength {
    guard largeLength & (largeLength - 1) == 0, largeLength >= smallLength else { return false }
  }

  var havePrevious = false
  var previousBase = UInt64.max
  var previousLength = UInt64.max
  func emitOnce(_ base: UInt64, _ length: UInt64) -> Bool {
    if havePrevious, previousBase == base, previousLength == length { return true }
    guard emit(base, length) else { return false }
    previousBase = base
    previousLength = length
    havePrevious = true
    return true
  }

  var requiredAny = false
  var runOpen = false
  var runStart: UInt64 = 0
  var runEnd: UInt64 = 0
  func flushRun() -> Bool {
    guard runOpen else { return true }
    let emitted = emitDirectMapBlocksCovering(
      start: runStart, end: runEnd, smallLength: smallLength, largeLength: largeLength,
      emit: emitOnce)
    runOpen = false
    return emitted
  }

  for unsafe entry in unsafe entries {
    guard let kind = entry.kind() else { return false }
    guard directMapRequiredKind(kind) else {
      guard flushRun() else { return false }
      continue
    }
    requiredAny = true
    let entryEnd = entry.base + entry.length
    if runOpen, entry.base == runEnd {
      runEnd = entryEnd
    } else {
      guard flushRun() else { return false }
      runOpen = true
      runStart = entry.base
      runEnd = entryEnd
    }
  }
  guard flushRun() else { return false }
  return requiredAny
}

/// Plan the physical half of the section 13.14 direct map into caller-owned
/// fixed storage. The canonical kernel plan uses 32 MiB blocks on aarch64
/// without FEAT_LPA2 and 1 GiB blocks on x64 and rv64. With aarch64 LPA2 it
/// emits a 64 GiB block only for an aligned window contiguous required memory
/// fills completely, and 32 MiB blocks for edge or sparse memory beside it.
/// Every emitted block contributes at least one owned memory-map byte, blocks
/// appear once in ascending order, and empty blocks are not emitted.
///
/// The function first counts the exact plan and publishes nothing when the
/// output capacity is insufficient or the memory map is invalid. The second
/// pass then writes the complete plan. It allocates nothing and costs one
/// pass over memory-map descriptors plus emitted blocks in each phase.
/// Returns the number of blocks written, or nil for invalid input or
/// insufficient output capacity.
// Invariant: `blocks` is the caller's fixed output storage, initialized for
// its count during the call. No partial plan is published: the counting pass
// proves capacity before the first output write.
public func planKernelDirectMapBlocks(
  entries: UnsafeBufferPointer<PhysicalMemoryMapEntry>,
  into blocks: UnsafeMutableBufferPointer<KernelDirectMapBlock>,
  architecture: MemoryArchitecture, aarch64LPA2: Bool = false
) -> Int? {
  let length = kernelDirectMapBlockLength(architecture, aarch64LPA2: aarch64LPA2)
  guard length != 0 else { return nil }
  let smallLength = architecture == .aarch64 ? UInt64(1) << 25 : length
  let largeLength = architecture == .aarch64 && aarch64LPA2 ? length : nil
  var required = 0
  guard
    unsafe forEachPlannedKernelDirectMapBlock(
      entries: entries, smallLength: smallLength, largeLength: largeLength
    ) { _, _ in
      guard required < Int.max else { return false }
      required += 1
      return true
    }, required <= blocks.count
  else { return nil }

  var written = 0
  guard
    unsafe forEachPlannedKernelDirectMapBlock(
      entries: entries, smallLength: smallLength, largeLength: largeLength
    ) { base, emittedLength in
      guard written < blocks.count else { return false }
      unsafe blocks[written] = KernelDirectMapBlock(physicalBase: base, length: emittedLength)
      written += 1
      return true
    }, written == required
  else { return nil }
  return written
}

/// Boot-time validation of the landing-pad index. The ISA/build composition
/// emits this table once; sortedness and uniqueness are the exact contract
/// that makes every later branch-target query a binary-search membership
/// proof rather than a scan of unrelated kernel code.
// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call, or this structure's own storage, fixed for its life.
// Every position and byte count used comes from those counts or from the
// structure's page geometry, so no access leaves them.
public func kernelLandingPadIndexValid(_ landingPads: UnsafeBufferPointer<UInt64>) -> Bool {
  for index in landingPads.indices.dropFirst() {
    guard unsafe landingPads[index - 1] < landingPads[index] else { return false }
  }
  return true
}

/// Indirect-branch landing-pad placement for kernel code: every valid target
/// is either a function entry or a return-adjacent architected landing pad.
/// The exact instruction belongs to the ISA package; this predicate enforces
/// the Tarwin invariant that writable kernel memory never supplies one. The
/// caller must have proved the table with `kernelLandingPadIndexValid` before
/// publishing it as kernel code metadata.
// Invariant: the unsafe values are the caller's pointers and buffers, valid
// for this call by its contract, or this structure's own storage and
// addresses inside it. They are formed, compared or handed on here, with any
// count attached no larger than the storage it describes; the callees answer
// for their own accesses.
public func validKernelBranchTarget(
  target: UInt64, landingPads: UnsafeBufferPointer<UInt64>, writable: Bool
) -> Bool {
  var probes = 0
  return unsafe validKernelBranchTarget(target: target, landingPads: landingPads, writable: writable, probes: &probes)
}

// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call, or this structure's own storage, fixed for its life.
// Every position and byte count used comes from those counts or from the
// structure's page geometry, so no access leaves them.
public func validKernelBranchTarget(
  target: UInt64, landingPads: UnsafeBufferPointer<UInt64>, writable: Bool,
  probes: inout Int
) -> Bool {
  guard !writable else { return false }
  var lower = 0
  var upper = landingPads.count
  while lower < upper {
    probes += 1
    let middle = lower + (upper - lower) / 2
    let value = unsafe landingPads[middle]
    if value == target { return true }
    if value < target {
      lower = middle + 1
    } else {
      upper = middle
    }
  }
  return false
}
