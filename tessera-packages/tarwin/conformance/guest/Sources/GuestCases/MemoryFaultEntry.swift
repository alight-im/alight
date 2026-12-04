import GuestSuite
import TarwinMM

// The fault-entry half of the on-target Memory suite cases (§34.1, §13).
// `Memory.swift` drives the memory-object space operation by operation; the
// checks here go through what a running kernel goes through: an address
// space with mappings, `UserAddressSpace.handlePageFault` deciding what to
// publish for each fault, the reclamation step choosing what to reclaim, and
// the device page-request path. Page size is the instruction set's (16 KiB
// on aarch64, 4 KiB on x64 and rv64) and frames come from the machine's RAM.
// The image runs without translation, so a check observes the publication
// the fault entry returns and the bytes and tags of the frames behind it,
// not a hardware page-table walk.

#if arch(arm64)
  private let machine = MemoryArchitecture.aarch64
  private let pageSize = 16384
  private let largeKind = LargePageKind.aarch64Contiguous2MiB
#elseif arch(x86_64)
  private let machine = MemoryArchitecture.x64
  private let pageSize = 4096
  private let largeKind = LargePageKind.x64Page2MiB
#else
  private let machine = MemoryArchitecture.rv64
  private let pageSize = 4096
  private let largeKind = LargePageKind.rv64Page2MiB
#endif

/// Bytes of one frame together with its memory tags, the unit the compressed
/// pool and the swap file hold.
private let taggedFrameBytes = pageSize + pageSize / 32
private let userBase = UInt64(1) << 40
private let swapSlotCount = 4

/// One file page the test pager holds: a frame, how much of it is file
/// content, and who holds leases on it.
private struct PagerPage {
  var frame: UnsafeMutableRawPointer? = nil
  var validBytes = 0
  var readers = 0
  var writer = false
}

/// The file behind a file object and its page cache: one frame per file page,
/// shared read leases, one exclusive write lease, write-back of a dirty page
/// when its lease ends. It stands where the TRFS pager (§20.3) stands in a
/// kernel.
private final class TestPager {
  let file: UnsafeMutableBufferPointer<UInt8>
  let cache: UnsafeMutableBufferPointer<PagerPage>
  /// Lease token minus one indexes this: the page and whether it may write.
  let leases: UnsafeMutableBufferPointer<Int>
  var issued = 0
  var live = 0
  let identity: UInt64

  init(identity: UInt64, bytes: Int) {
    self.identity = identity
    file = .allocate(capacity: bytes)
    file.initialize(repeating: 0)
    let pages = (bytes + pageSize - 1) / pageSize
    cache = .allocate(capacity: pages)
    cache.initialize(repeating: PagerPage())
    leases = .allocate(capacity: 64)
    leases.initialize(repeating: -1)
  }

  deinit {
    var page = 0
    while page < cache.count {
      cache[page].frame?.deallocate()
      page &+= 1
    }
    file.deallocate()
    cache.deallocate()
    leases.deallocate()
  }

  private static let refused = FilePageLease(token: 0, physical: 0)

  func pin(object: UInt64, offset: UInt64, validBytes: UInt64, size: UInt64, write: Bool)
    -> FilePageLease
  {
    guard object == identity, size == UInt64(pageSize), offset % size == 0, validBytes <= size,
      offset &+ validBytes <= UInt64(file.count), issued < leases.count
    else { return Self.refused }
    let page = Int(offset / size)
    if cache[page].frame == nil {
      let frame = UnsafeMutableRawPointer.allocate(byteCount: pageSize, alignment: pageSize)
      var index = 0
      while index < pageSize {
        let value: UInt8 = index < Int(validBytes) ? file[Int(offset) &+ index] : 0
        frame.storeBytes(of: value, toByteOffset: index, as: UInt8.self)
        index &+= 1
      }
      cache[page].frame = frame
      cache[page].validBytes = Int(validBytes)
    }
    guard !cache[page].writer, !write || cache[page].readers == 0, let frame = cache[page].frame
    else { return Self.refused }
    cache[page].readers &+= 1
    cache[page].writer = write
    leases[issued] = page
    issued &+= 1
    live &+= 1
    return FilePageLease(token: UInt64(issued), physical: UInt64(UInt(bitPattern: frame)))
  }

  func upgrade(_ token: UInt64) -> FilePageLease {
    guard token >= 1, token <= UInt64(issued), leases[Int(token) &- 1] >= 0 else {
      return Self.refused
    }
    let page = leases[Int(token) &- 1]
    guard cache[page].readers == 1, !cache[page].writer, let frame = cache[page].frame else {
      return Self.refused
    }
    cache[page].writer = true
    return FilePageLease(token: token, physical: UInt64(UInt(bitPattern: frame)))
  }

  func unpin(_ token: UInt64, dirty: Bool) {
    guard token >= 1, token <= UInt64(issued), leases[Int(token) &- 1] >= 0 else { return }
    let page = leases[Int(token) &- 1]
    leases[Int(token) &- 1] = -1
    live &-= 1
    if dirty, let frame = cache[page].frame {
      var index = 0
      while index < cache[page].validBytes {
        file[page &* pageSize &+ index] = frame.load(fromByteOffset: index, as: UInt8.self)
        index &+= 1
      }
    }
    cache[page].writer = false
    cache[page].readers &-= 1
  }
}

/// Everything one case needs to run memory objects on the machine: the
/// object, page and frame tables, an address space, the compressed pool, the
/// swap ledger with its backing store, the boot swap key and the scratch
/// frames of the fault path.
private final class MemoryWorld {
  let frames: Int
  let pageCapacity: Int
  let objects: UnsafeMutableBufferPointer<MemoryObjectRecord>
  let entries: UnsafeMutableBufferPointer<MemoryObjectPage>
  let pages: UnsafeMutableBufferPointer<MemoryPageSlot>
  let bytes: UnsafeMutableRawBufferPointer
  let memoryIndex: UnsafeMutablePointer<MemoryObjectSpaceIndex>
  let mappings: UnsafeMutableBufferPointer<MappingRecord>
  let reservations: UnsafeMutableBufferPointer<ReservationRecord>
  let addressIndex: UnsafeMutablePointer<UserAddressSpaceIndex>
  let poolBytes: UnsafeMutableBufferPointer<UInt8>
  let poolSlots: UnsafeMutableBufferPointer<CompressedSlot>
  let swapSlots: UnsafeMutableBufferPointer<SwapSlot>
  let swapStore: UnsafeMutableBufferPointer<UInt8>
  let keyBytes: UnsafeMutableBufferPointer<UInt8>
  let scratch: UnsafeMutableBufferPointer<UInt8>
  let secondScratch: UnsafeMutableBufferPointer<UInt8>
  let nonce: UnsafeMutableBufferPointer<UInt8>
  let matchSlots: UnsafeMutableBufferPointer<UInt16>
  let transfer: UnsafeMutableBufferPointer<UInt8>

  init(frames: Int, objectCount: Int, pageCapacity: Int, mappingCapacity: Int = 4) {
    self.frames = frames
    self.pageCapacity = pageCapacity
    objects = .allocate(capacity: objectCount)
    objects.initialize(repeating: MemoryObjectRecord())
    entries = .allocate(capacity: objectCount * pageCapacity)
    entries.initialize(repeating: MemoryObjectPage())
    pages = .allocate(capacity: frames)
    pages.initialize(repeating: MemoryPageSlot())
    bytes = .allocate(byteCount: frames * pageSize, alignment: pageSize)
    // Frames start dirty so that zero fill on first touch is observable.
    var index = 0
    while index < bytes.count {
      bytes[index] = 0xd7
      index &+= 1
    }
    memoryIndex = .allocate(capacity: 1)
    memoryIndex.initialize(to: MemoryObjectSpaceIndex())
    mappings = .allocate(capacity: mappingCapacity)
    mappings.initialize(repeating: MappingRecord())
    reservations = .allocate(capacity: 2)
    reservations.initialize(repeating: ReservationRecord())
    addressIndex = .allocate(capacity: 1)
    addressIndex.initialize(to: UserAddressSpaceIndex())
    poolBytes = .allocate(capacity: pageSize)
    poolBytes.initialize(repeating: 0)
    poolSlots = .allocate(capacity: 8)
    poolSlots.initialize(repeating: CompressedSlot())
    swapSlots = .allocate(capacity: swapSlotCount)
    swapSlots.initialize(repeating: SwapSlot())
    swapStore = .allocate(capacity: swapSlotCount * taggedFrameBytes)
    swapStore.initialize(repeating: 0)
    keyBytes = .allocate(capacity: 32)
    index = 0
    while index < 32 {
      keyBytes[index] = UInt8(truncatingIfNeeded: index &* 7 &+ 3)
      index &+= 1
    }
    scratch = .allocate(capacity: taggedFrameBytes)
    scratch.initialize(repeating: 0)
    secondScratch = .allocate(capacity: taggedFrameBytes)
    secondScratch.initialize(repeating: 0)
    nonce = .allocate(capacity: 24)
    nonce.initialize(repeating: 0)
    matchSlots = .allocate(capacity: 4096)
    matchSlots.initialize(repeating: 0)
    transfer = .allocate(capacity: pageSize)
    transfer.initialize(repeating: 0)
  }

  deinit {
    objects.deallocate()
    entries.deallocate()
    pages.deallocate()
    bytes.deallocate()
    memoryIndex.deallocate()
    mappings.deallocate()
    reservations.deallocate()
    addressIndex.deallocate()
    poolBytes.deallocate()
    poolSlots.deallocate()
    swapSlots.deallocate()
    swapStore.deallocate()
    keyBytes.deallocate()
    scratch.deallocate()
    secondScratch.deallocate()
    nonce.deallocate()
    matchSlots.deallocate()
    transfer.deallocate()
  }

  func swapFrame(_ slot: Int) -> UnsafeMutableBufferPointer<UInt8>? {
    guard slot >= 0, slot < swapSlotCount else { return nil }
    return UnsafeMutableBufferPointer(
      rebasing: swapStore[
        (slot &* taggedFrameBytes)..<((slot &+ 1) &* taggedFrameBytes)])
  }

  /// Runs `body` with the object space, the address space and the backing
  /// providers. False when the kernel refused to build any of them.
  func run(_ body: (borrowing MemoryObjectSpace, borrowing UserAddressSpace, inout Backing) -> Void)
    -> Bool
  {
    guard
      let memory = MemoryObjectSpace(
        objects: objects, entries: entries, pages: pages, bytes: bytes, index: memoryIndex,
        pageCapacity: pageCapacity, pageSize: pageSize),
      let user = UserAddressSpace(
        mappings: mappings, reservations: reservations, index: addressIndex,
        architecture: machine, userBits: 47),
      let pool = CompressedSegment(identity: 0x7a31, storage: poolBytes, slots: poolSlots),
      let key = BootSwapKey(key: keyBytes),
      let table = PageMatchTable(matchSlots)
    else { return false }
    var backing = Backing(
      world: self, pool: pool, ledger: SwapLedger(slots: swapSlots), key: key, table: table)
    body(memory, user, &backing)
    return true
  }
}

/// The backing providers of the fault path, and the object operations a case
/// drives through them.
private struct Backing: ~Copyable {
  let world: MemoryWorld
  var pool: CompressedSegment
  var ledger: SwapLedger
  let key: BootSwapKey
  var table: PageMatchTable
  var pager: TestPager? = nil

  init(
    world: MemoryWorld, pool: consuming CompressedSegment, ledger: consuming SwapLedger,
    key: consuming BootSwapKey, table: PageMatchTable
  ) {
    self.world = world
    self.pool = pool
    self.ledger = ledger
    self.key = key
    self.table = table
  }

  /// A fault of the address space, as the trap handler would report it.
  mutating func fault(
    _ user: borrowing UserAddressSpace, _ memory: borrowing MemoryObjectSpace, _ address: UInt64,
    _ access: PageFaultAccess, cause: PageFaultCause = .translation
  ) -> PageFaultOutcome {
    let world = world
    let pager = pager
    return user.handlePageFault(
      PageFault(address: address, access: access, origin: .user, cause: cause),
      space: memory, frameScratch: world.scratch, compressedPool: &pool, ledger: &ledger,
      key: key, swapInput: { slot in world.swapFrame(slot).map { UnsafeRawBufferPointer($0) } },
      compressedScratch: world.secondScratch, nonceScratch: world.nonce,
      pinFilePage: pager.map { pager in
        { object, offset, valid, size, write in
          pager.pin(object: object, offset: offset, validBytes: valid, size: size, write: write)
        }
      },
      unpinFilePage: pager.map { pager in { token, dirty in pager.unpin(token, dirty: dirty) } },
      upgradeFilePage: pager.map { pager in { token in pager.upgrade(token) } })
  }

  /// A fault on one page of an object, without an address space.
  mutating func resolve(
    _ memory: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, page: Int, writable: Bool,
    withPager: Bool = true
  ) -> ObjectFaultResolution {
    let world = world
    let pager = withPager ? pager : nil
    return memory.resolveFault(
      object, page: page, writable: writable, frameScratch: world.scratch,
      compressedPool: &pool, ledger: &ledger, key: key,
      swapInput: { slot in world.swapFrame(slot).map { UnsafeRawBufferPointer($0) } },
      compressedScratch: world.secondScratch, nonceScratch: world.nonce,
      pinFilePage: pager.map { pager in
        { object, offset, valid, size, write in
          pager.pin(object: object, offset: offset, validBytes: valid, size: size, write: write)
        }
      },
      unpinFilePage: pager.map { pager in { token, dirty in pager.unpin(token, dirty: dirty) } },
      upgradeFilePage: pager.map { pager in { token in pager.upgrade(token) } })
  }

  /// Reads through whatever backs the range: resident, compressed, swapped
  /// or file pages.
  mutating func read(
    _ memory: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, offset: Int,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    let world = world
    let pager = pager
    return memory.read(
      object, offset: offset, into: output, frameScratch: world.scratch, compressedPool: &pool,
      ledger: &ledger, key: key,
      swapInput: { slot in world.swapFrame(slot).map { UnsafeRawBufferPointer($0) } },
      compressedScratch: world.secondScratch, nonceScratch: world.nonce,
      pinFilePage: pager.map { pager in
        { object, offset, valid, size, write in
          pager.pin(object: object, offset: offset, validBytes: valid, size: size, write: write)
        }
      },
      unpinFilePage: pager.map { pager in { token, dirty in pager.unpin(token, dirty: dirty) } },
      upgradeFilePage: pager.map { pager in { token in pager.upgrade(token) } })
  }

  mutating func write(
    _ memory: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, offset: Int,
    from input: UnsafeRawBufferPointer
  ) -> Bool {
    let world = world
    let pager = pager
    return memory.write(
      object, offset: offset, from: input, frameScratch: world.scratch, compressedPool: &pool,
      ledger: &ledger, key: key,
      swapInput: { slot in world.swapFrame(slot).map { UnsafeRawBufferPointer($0) } },
      compressedScratch: world.secondScratch, nonceScratch: world.nonce,
      pinFilePage: pager.map { pager in
        { object, offset, valid, size, write in
          pager.pin(object: object, offset: offset, validBytes: valid, size: size, write: write)
        }
      },
      unpinFilePage: pager.map { pager in { token, dirty in pager.unpin(token, dirty: dirty) } },
      upgradeFilePage: pager.map { pager in { token in pager.upgrade(token) } })
  }

  mutating func compress(
    _ memory: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, page: Int, tagged: Bool
  ) -> Bool {
    // The scratch frame is exactly the page, with its tags when they travel.
    let frame = UnsafeMutableBufferPointer(
      rebasing: world.scratch[0..<(tagged ? taggedFrameBytes : pageSize)])
    return memory.compressPage(
      object, page: page, tagged: tagged, scratch: frame, pool: &pool, table: &table)
  }

  mutating func swapOut(
    _ memory: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, page: Int
  ) -> Bool {
    let world = world
    return memory.swapOutCompressedPage(
      object, page: page, ledger: &ledger, key: key, pool: &pool,
      compressedScratch: world.secondScratch, swapOutput: { slot in world.swapFrame(slot) },
      nonceScratch: world.nonce)
  }

  mutating func destroy(_ memory: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle)
    -> Bool
  {
    let pager = pager
    return memory.destroy(
      object, compressedPool: &pool, swapLedger: &ledger,
      unpinFilePage: pager.map { pager in { token, dirty in pager.unpin(token, dirty: dirty) } })
  }

  /// Fills the transfer page with `value(index)` and writes it to a page.
  mutating func fill(
    _ memory: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, page: Int,
    _ value: (Int) -> UInt8
  ) -> Bool {
    var index = 0
    while index < pageSize {
      world.transfer[index] = value(index)
      index &+= 1
    }
    return write(
      memory, object, offset: page &* pageSize, from: UnsafeRawBufferPointer(world.transfer))
  }

  /// True when every byte of a page reads back as `value(index)`.
  mutating func holds(
    _ memory: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, page: Int,
    _ value: (Int) -> UInt8
  ) -> Bool {
    var index = 0
    while index < pageSize {
      world.transfer[index] = ~value(index)
      index &+= 1
    }
    guard
      read(
        memory, object, offset: page &* pageSize,
        into: UnsafeMutableRawBufferPointer(world.transfer))
    else { return false }
    index = 0
    while index < pageSize {
      if world.transfer[index] != value(index) { return false }
      index &+= 1
    }
    return true
  }
}

private func published(_ outcome: PageFaultOutcome) -> PageFaultPublication? {
  if case .publish(let publication) = outcome { return publication }
  return nil
}

private func pattern(_ seed: UInt8) -> (Int) -> UInt8 {
  { index in UInt8(truncatingIfNeeded: index % 61) &+ seed }
}

// MARK: memory.cow

private func copyOnWrite(_ checks: inout Observations) {
  let world = MemoryWorld(frames: 12, objectCount: 4, pageCapacity: 3)
  let ran = world.run { memory, user, backing in
    let total = memory.freeOrdinaryPages()
    guard let parent = memory.create(kind: .anonymous, pages: 3) else {
      checks.fail("an anonymous object is created")
      return
    }
    checks.expect(
      backing.holds(memory, parent, page: 2) { _ in 0 },
      "an untouched anonymous page reads as zeros over dirty frames")
    checks.expect(
      backing.fill(memory, parent, page: 0, pattern(1))
        && backing.fill(memory, parent, page: 1, pattern(2)),
      "the parent's pages are written")
    let beforeClone = memory.freeOrdinaryPages()
    guard
      let child = memory.clone(parent, compressedPool: &backing.pool, swapLedger: &backing.ledger)
    else {
      checks.fail("the object is cloned")
      return
    }
    checks.expect(
      memory.freeOrdinaryPages() == beforeClone, "a clone takes no frame until it is written")
    checks.expect(
      backing.holds(memory, child, page: 0, pattern(1))
        && backing.holds(memory, child, page: 1, pattern(2)),
      "the clone reads the parent's pages")
    checks.expect(
      memory.pageDebugState(child, page: 0)?.shared == true
        && memory.faultBacking(child, page: 0) == .copyOnWrite,
      "the clone's pages are shared copy-on-write")

    // The clone is mapped and written through the fault entry.
    guard
      let base = user.map(
        space: memory, object: child, objectOffset: 0, size: UInt64(3 * pageSize), fixedBase: nil,
        dynamicBase: userBase, protection: .readWrite, writeRight: true, executeRight: false)
    else {
      checks.fail("the clone is mapped read-write")
      return
    }
    let read = published(backing.fault(user, memory, base &+ 9, .read))
    checks.expect(
      read?.writable == false && read?.object == child && read?.objectPage == 0
        && memory.freeOrdinaryPages() == beforeClone,
      "a read fault on a shared page publishes it read-only and copies nothing")
    let write = published(backing.fault(user, memory, base &+ 9, .write, cause: .permission))
    checks.expect(
      write?.writable == true && write?.pageBase == base
        && memory.freeOrdinaryPages() == beforeClone - 1,
      "a write fault on a shared page publishes a private writable copy of one frame")
    checks.expect(
      memory.pageDebugState(child, page: 0)?.shared == false
        && memory.pageDebugState(child, page: 1)?.shared == true,
      "only the written page stopped being shared")
    checks.expect(
      backing.holds(memory, child, page: 0, pattern(1)),
      "the private copy starts with the shared page's bytes")
    checks.expect(
      backing.fill(memory, child, page: 0, pattern(9))
        && backing.holds(memory, parent, page: 0, pattern(1))
        && backing.holds(memory, child, page: 0, pattern(9)),
      "a write to the clone does not reach the parent")
    checks.expect(
      backing.fill(memory, parent, page: 1, pattern(7))
        && backing.holds(memory, child, page: 1, pattern(2))
        && backing.holds(memory, parent, page: 1, pattern(7)),
      "a write to the parent does not reach the clone's snapshot")

    // A clone of the clone outlives the object it was made from.
    guard
      let grandchild = memory.clone(
        child, compressedPool: &backing.pool, swapLedger: &backing.ledger)
    else {
      checks.fail("the clone is cloned")
      return
    }
    checks.expect(user.unmap(base: base), "the clone is unmapped")
    checks.expect(backing.destroy(memory, child), "the middle object is destroyed")
    checks.expect(
      backing.holds(memory, grandchild, page: 0, pattern(9))
        && backing.holds(memory, grandchild, page: 1, pattern(2))
        && backing.holds(memory, parent, page: 0, pattern(1)),
      "the second clone and the parent keep their pages after the middle object is gone")
    checks.expect(
      backing.destroy(memory, grandchild) && backing.destroy(memory, parent)
        && memory.freeOrdinaryPages() == total,
      "destroying every object returns every frame")
    checks.completeSegment(1)
  }
  checks.expect(ran, "the memory objects and the address space are set up")
}

// MARK: memory.file

private func fileMappings(_ checks: inout Observations) {
  let fileBytes = pageSize + 904
  let world = MemoryWorld(frames: 8, objectCount: 4, pageCapacity: 2)
  let pager = TestPager(identity: 7, bytes: fileBytes)
  var index = 0
  while index < fileBytes {
    pager.file[index] = pattern(3)(index)
    index &+= 1
  }
  let ran = world.run { memory, user, backing in
    let total = memory.freeOrdinaryPages()
    guard
      let file = memory.create(
        kind: .file, pages: 2, fileObject: 7, fileSize: UInt64(fileBytes))
    else {
      checks.fail("a file object is created")
      return
    }
    checks.expect(
      memory.create(kind: .file, pages: 2, fileObject: 7, fileSize: UInt64(pageSize)) == nil,
      "a file object whose page count does not match its file size is refused")
    checks.expect(memory.faultBacking(file, page: 0) == .file, "its pages come from the pager")
    checks.expect(
      backing.resolve(memory, file, page: 0, writable: false, withPager: false) == .exception
        && memory.faultBacking(file, page: 0) == .file,
      "without a pager a file fault is an exception, never a zero page")
    backing.pager = pager

    // A shared mapping of the file reads the pager's page in place.
    guard
      let base = user.map(
        space: memory, object: file, objectOffset: 0, size: UInt64(2 * pageSize), fixedBase: nil,
        dynamicBase: userBase, protection: .readWrite, writeRight: true, executeRight: false)
    else {
      checks.fail("the file is mapped")
      return
    }
    let read = published(backing.fault(user, memory, base &+ 5, .read))
    checks.expect(
      read?.writable == false && read?.objectPage == 0 && pager.live == 1
        && memory.freeOrdinaryPages() == total,
      "a read fault publishes the pager's page read-only under one lease and takes no frame")
    checks.expect(
      backing.holds(memory, file, page: 0, pattern(3)), "the mapped page holds the file's bytes")
    // The last page: file bytes up to the end of the file, zeros after it.
    let tail = published(backing.fault(user, memory, base &+ UInt64(pageSize), .read))
    checks.expect(tail?.objectPage == 1 && tail?.writable == false, "the last page is published")
    checks.expect(
      backing.holds(memory, file, page: 1) { index in
        index < 904 ? pattern(3)(pageSize &+ index) : 0
      },
      "the last page holds the file's tail followed by zeros")

    // A private mapping is a copy-on-write clone: its writes stay out of
    // the file.
    guard
      let snapshot = memory.clone(file, compressedPool: &backing.pool, swapLedger: &backing.ledger)
    else {
      checks.fail("the file object is cloned for a private mapping")
      return
    }
    var privateEdit: UInt8 = 0x11
    checks.expect(
      withUnsafeBytes(of: &privateEdit) { backing.write(memory, snapshot, offset: 2, from: $0) },
      "the private copy is written")
    // The shared mapping is written after the private copy was taken.
    let write = published(backing.fault(user, memory, base &+ 5, .write, cause: .permission))
    checks.expect(
      write?.writable == true && pager.cache[0].writer,
      "a write fault upgrades to the pager's exclusive write lease")
    var edit: UInt8 = 0xa5
    checks.expect(
      withUnsafeBytes(of: &edit) { backing.write(memory, file, offset: 1, from: $0) },
      "the shared page is written")
    var sample = [UInt8](repeating: 0, count: 3)
    let sampled = sample.withUnsafeMutableBytes {
      backing.read(memory, snapshot, offset: 0, into: $0)
    }
    checks.expect(
      sampled && sample[0] == pattern(3)(0) && sample[1] == pattern(3)(1) && sample[2] == 0x11,
      "the private copy shows its own write and not the later shared write")
    let shared = sample.withUnsafeMutableBytes { backing.read(memory, file, offset: 0, into: $0) }
    checks.expect(
      shared && sample[1] == 0xa5 && sample[2] == pattern(3)(2),
      "the private write did not reach the shared file page")

    checks.expect(backing.destroy(memory, snapshot), "the private copy is destroyed")
    checks.expect(user.unmap(base: base), "the file is unmapped")
    checks.expect(backing.destroy(memory, file), "the file object is destroyed")
    checks.expect(pager.live == 0, "every pager lease was returned")
    checks.expect(
      pager.file[1] == 0xa5 && pager.file[0] == pattern(3)(0) && pager.file[2] == pattern(3)(2),
      "the shared write reached the file and the private write did not")
    checks.expect(memory.freeOrdinaryPages() == total, "every frame was returned")
    checks.completeSegment(1)
  }
  checks.expect(ran, "the memory objects and the address space are set up")
}

// MARK: memory.compression-swap

private func compressionAndSwap(_ checks: inout Observations) {
  let world = MemoryWorld(frames: 8, objectCount: 4, pageCapacity: 2)
  let ran = world.run { memory, user, backing in
    let total = memory.freeOrdinaryPages()
    guard let object = memory.create(kind: .anonymous, pages: 2),
      let base = user.map(
        space: memory, object: object, objectOffset: 0, size: UInt64(2 * pageSize),
        fixedBase: nil, dynamicBase: userBase, protection: .readWrite, writeRight: true,
        executeRight: false)
    else {
      checks.fail("an anonymous object is created and mapped")
      return
    }
    checks.expect(
      backing.fill(memory, object, page: 0, pattern(4))
        && backing.fill(memory, object, page: 1, pattern(5)),
      "two pages are written")
    let resident = memory.freeOrdinaryPages()

    // Compression frees the frame; a fault brings the page back intact.
    checks.expect(
      backing.compress(memory, object, page: 0, tagged: false)
        && memory.pageCompressed(object, page: 0) == true
        && memory.faultBacking(object, page: 0) == .compressed
        && memory.freeOrdinaryPages() == resident + 1,
      "compressing a page moves it to the compressed pool and frees its frame")
    let restored = published(backing.fault(user, memory, base &+ 100, .read))
    checks.expect(
      restored?.objectPage == 0 && memory.pageCompressed(object, page: 0) == false
        && memory.freeOrdinaryPages() == resident,
      "a fault on a compressed page decompresses it into a frame")
    checks.expect(
      backing.holds(memory, object, page: 0, pattern(4)), "the decompressed page is intact")

    // Swap takes the compressed page out of memory, encrypted.
    checks.expect(
      backing.compress(memory, object, page: 1, tagged: false)
        && backing.swapOut(memory, object, page: 1)
        && memory.pageSwapped(object, page: 1) == true
        && memory.pageCompressed(object, page: 1) == false
        && memory.faultBacking(object, page: 1) == .swapped,
      "a compressed page is written to swap and leaves the compressed pool")
    // The page's plaintext is `index % 61 + 5`: consecutive bytes that
    // differ by one. Ciphertext does not keep such runs.
    var run = 0
    var longest = 0
    var index = 1
    while index < world.swapStore.count {
      if world.swapStore[index] == world.swapStore[index &- 1] &+ 1 {
        run &+= 1
        if run > longest { longest = run }
      } else {
        run = 0
      }
      index &+= 1
    }
    var written = false
    index = 0
    while index < world.swapStore.count {
      if world.swapStore[index] != 0 { written = true }
      index &+= 1
    }
    checks.expect(written && longest < 8, "the swap store holds the page encrypted")
    let swappedIn = published(backing.fault(user, memory, base &+ UInt64(pageSize), .write))
    checks.expect(
      swappedIn?.objectPage == 1 && swappedIn?.writable == true
        && memory.pageSwapped(object, page: 1) == false,
      "a fault on a swapped page reads it back")
    checks.expect(
      backing.holds(memory, object, page: 1, pattern(5)), "the swapped-in page is intact")

    // A swap frame changed on the device fails its fault. The page is never
    // replaced by other bytes.
    checks.expect(
      backing.compress(memory, object, page: 1, tagged: false)
        && backing.swapOut(memory, object, page: 1),
      "the page is swapped out again")
    index = 0
    while index < world.swapStore.count {
      world.swapStore[index] ^= 0x40
      index &+= 97
    }
    let tampered = backing.fault(user, memory, base &+ UInt64(pageSize), .read)
    var refused = false
    if case .exception(let exception) = tampered { refused = exception.kind == .backingFailure }
    checks.expect(
      refused && memory.pageSwapped(object, page: 1) == true,
      "a fault on a swap frame that fails authentication is an exception and publishes nothing")

    checks.expect(user.unmap(base: base), "the object is unmapped")
    checks.expect(
      backing.destroy(memory, object) && memory.freeOrdinaryPages() == total,
      "destroying the object releases its frames, compressed blocks and swap slots")

    // Reclamation never swaps on a device class without swap.
    checks.expect(
      swapAllowed(.laptop) && swapAllowed(.desktop) && swapAllowed(.server)
        && !swapAllowed(.phone) && !swapAllowed(.tablet) && !swapAllowed(.console)
        && !swapAllowed(.homeDevice),
      "swap exists on laptops, desktops and servers only")
    guard let cold = memory.create(kind: .anonymous, pages: 1) else {
      checks.fail("a second object is created")
      return
    }
    checks.expect(backing.fill(memory, cold, page: 0, pattern(6)), "its page is written")
    checks.expect(
      reclaim(memory, &backing, device: .laptop) == .exhausted
        && memory.pageCompressed(cold, page: 0) == false,
      "a page used since the last aging epoch is not reclaimed")
    memory.ageResidentPages()
    let phoneCompress = reclaim(memory, &backing, device: .phone)
    checks.expect(
      phoneCompress == .compress && memory.pageCompressed(cold, page: 0) == true,
      "reclamation compresses a resident page that went cold")
    backing.pool.ageCompressedBlocks()
    let phoneNext = reclaim(memory, &backing, device: .phone)
    checks.expect(
      phoneNext == .exhausted && memory.pageCompressed(cold, page: 0) == true,
      "on a phone reclamation is exhausted once everything is compressed")
    let laptopNext = reclaim(memory, &backing, device: .laptop)
    checks.expect(
      laptopNext == .swap && memory.pageSwapped(cold, page: 0) == true,
      "on a laptop reclamation goes on to swap the compressed page")
    checks.expect(
      backing.holds(memory, cold, page: 0, pattern(6)), "the reclaimed page reads back intact")
    checks.expect(
      backing.destroy(memory, cold) && memory.freeOrdinaryPages() == total,
      "every frame was returned")
    checks.completeSegment(1)
  }
  checks.expect(ran, "the memory objects and the address space are set up")
}

private func reclaim(
  _ memory: borrowing MemoryObjectSpace, _ backing: inout Backing, device: SwapDeviceClass
) -> ReclaimMechanism {
  let world = backing.world
  return memory.reclaimStep(
    compressedPool: &backing.pool, ledger: &backing.ledger, key: backing.key, device: device,
    coldThreshold: 127, frameScratch: world.scratch, compressedScratch: world.secondScratch,
    swapOutput: { slot in world.swapFrame(slot) }, nonceScratch: world.nonce,
    table: &backing.table)
}

// MARK: memory.purge-jetsam

/// The kernel as the memory-pressure thread sees it, kept by the guest.
private struct PressureGuestMachine: MemoryPressureMachine {
  var free: UInt64 = 0
  var freeAfterTermination: UInt64 = 0
  var reclaimable = 0
  var deliveries = 0
  var first: UInt64 = 0
  var last: UInt64 = 0
  var lastState = MemoryPressureState.normal
  var terminated: UInt64 = 0
  var tickets = ReclamationTickets()

  mutating func freeMemory() -> UInt64 { free }
  mutating func reclaim() -> ReclaimMechanism? {
    guard reclaimable > 0 else { return .exhausted }
    reclaimable &-= 1
    return .compress
  }
  mutating func deliver(_ state: MemoryPressureState, to koid: UInt64) -> Bool {
    if state != lastState || deliveries == 0 { first = koid }
    lastState = state
    last = koid
    deliveries &+= 1
    return true
  }
  mutating func terminate(_ victim: PressureCandidate) -> Bool {
    terminated = victim.koid
    free = freeAfterTermination
    return true
  }
  mutating func reclamationRequests() -> UInt64 { tickets.requested }
  mutating func answerReclamation(through: UInt64, freed: Bool) {
    _ = tickets.answer(through: through, freed: freed)
  }
  mutating func park() {}
  mutating func panicMisconfigured() -> Never { fatalError() }
}

private func purgeAndJetsam(_ checks: inout Observations) {
  let world = MemoryWorld(frames: 8, objectCount: 4, pageCapacity: 2)
  var objectSequenceCompleted = false
  let ran = world.run { memory, _, backing in
    let total = memory.freeOrdinaryPages()
    guard let cache = memory.create(kind: .anonymous, pages: 2),
      let kept = memory.create(kind: .anonymous, pages: 1)
    else {
      checks.fail("two anonymous objects are created")
      return
    }
    checks.expect(
      backing.fill(memory, cache, page: 0, pattern(1))
        && backing.fill(memory, cache, page: 1, pattern(2))
        && backing.fill(memory, kept, page: 0, pattern(3)),
      "their pages are written")
    checks.expect(
      memory.markPurgeable(cache, volatile: true) == true
        && memory.markPurgeable(cache, volatile: false) == true
        && backing.holds(memory, cache, page: 0, pattern(1)),
      "a volatile object nobody purged comes back with its contents")
    checks.expect(memory.markPurgeable(cache, volatile: true) == true, "it is made volatile again")

    // Purging comes before compression: the volatile object goes first and
    // the nonvolatile one is compressed, not discarded.
    let first = reclaim(memory, &backing, device: .phone)
    checks.expect(
      first == .purgeVolatile && memory.freeOrdinaryPages() == total - 1,
      "reclamation purges the volatile object first and frees its frames")
    checks.expect(
      memory.pageCompressed(kept, page: 0) == false, "the nonvolatile object was left alone")
    memory.ageResidentPages()
    let second = reclaim(memory, &backing, device: .phone)
    checks.expect(
      second == .compress && backing.holds(memory, kept, page: 0, pattern(3)),
      "the next step compresses the nonvolatile page and its contents survive")
    checks.expect(
      memory.markPurgeable(cache, volatile: false) == false,
      "making the purged object nonvolatile reports that its contents were lost")
    checks.expect(
      backing.holds(memory, cache, page: 0) { _ in 0 }
        && backing.holds(memory, cache, page: 1) { _ in 0 },
      "a purged object reads as zeros")
    checks.expect(
      backing.destroy(memory, cache) && backing.destroy(memory, kept)
        && memory.freeOrdinaryPages() == total,
      "every frame was returned")
    objectSequenceCompleted = true
  }
  checks.expect(ran, "the memory objects are set up")

  // Jetsam: bands 0 (cached) to 5 (foreground); band 6 is system-critical.
  let slots = UnsafeMutableBufferPointer<PressureVictimSlot>.allocate(capacity: 8)
  slots.initialize(repeating: PressureVictimSlot())
  let eventStorage = UnsafeMutableBufferPointer<JetsamEvent>.allocate(capacity: 4)
  eventStorage.initialize(repeating: JetsamEvent())
  defer {
    slots.deallocate()
    eventStorage.deallocate()
  }
  var victims = PressureVictimIndex(slots: slots)
  var events = JetsamEventLedger(entries: eventStorage)
  checks.expect(
    victims.insert(koid: 99, band: 6, bytes: 1 << 30) == nil,
    "a system-critical process is never a jetsam candidate")
  let foreground = victims.insert(koid: 11, band: 5, bytes: 900 << 20)
  let smallCached = victims.insert(koid: 12, band: 0, bytes: 10 << 20)
  let largeCached = victims.insert(koid: 13, band: 0, bytes: 80 << 20)
  let background = victims.insert(koid: 14, band: 2, bytes: 500 << 20)
  checks.expect(
    foreground != nil && smallCached != nil && largeCached != nil && background != nil,
    "four processes are registered")

  // Pressure signals go out lowest band first.
  var order = InlineArray<4, UInt64>(repeating: 0)
  var delivered = 0
  let report = signalMemoryPressure(level: .warning, victims: victims) { koid, _ in
    if delivered < 4 { order[delivered] = koid }
    delivered &+= 1
    return true
  }
  checks.expect(
    report.completed && delivered == 4 && order[3] == 11 && order[2] == 14
      && (order[0] == 12 || order[0] == 13) && (order[1] == 12 || order[1] == 13),
    "a pressure signal reaches every process, lowest band first")

  var terminated: UInt64 = 0
  let above = criticalPressureAction(
    freeMemory: 200, criticalThreshold: 100, victims: &victims, events: &events
  ) { candidate in
    terminated = candidate.koid
    return true
  }
  checks.expect(
    above == .aboveCritical && terminated == 0 && events.count() == 0,
    "above the critical threshold nothing is terminated")

  // Reclamation that still has a mechanism left does not jetsam.
  let reclaimed = memoryPressureServiceStep(
    freeMemory: 50, criticalThreshold: 100, victims: &victims, events: &events,
    reclaim: { .compress }, terminate: { _ in true })
  checks.expect(
    reclaimed == .reclaimed(.compress) && victims.liveCount() == 4 && events.count() == 0,
    "while purge, compression or swap can reclaim, no process is terminated")

  let jetsam = memoryPressureServiceStep(
    freeMemory: 50, criticalThreshold: 100, victims: &victims, events: &events,
    reclaim: { .exhausted },
    terminate: { candidate in
      terminated = candidate.koid
      return true
    })
  var serial: UInt64 = 0
  if case .jetsam(.terminated(let koid, let recorded)) = jetsam, koid == 13 { serial = recorded }
  checks.expect(
    terminated == 13 && serial != 0,
    "with reclamation exhausted the largest process of the lowest band is terminated")
  let event = events.event(serial)
  checks.expect(
    event?.koid == 13 && event?.reason == .memoryPressure && event?.band == 0
      && event?.bytes == 80 << 20,
    "the termination is recorded as a jetsam event with its reason, band and footprint")
  checks.expect(
    victims.liveCount() == 3 && victims.victim()?.koid == 12,
    "the next victim is the remaining process of the lowest band")

  // A footprint limit terminates the process that exceeds it.
  let within = enforceFootprintLimit(
    PressureCandidate(koid: 14, band: 2, bytes: 500 << 20), limit: 600 << 20, events: &events
  ) { _ in true }
  let over = enforceFootprintLimit(
    PressureCandidate(koid: 14, band: 2, bytes: 700 << 20), limit: 600 << 20, events: &events
  ) { _ in true }
  var limitSerial: UInt64 = 0
  if case .terminated(let koid, let recorded) = over, koid == 14 { limitSerial = recorded }
  checks.expect(
    within == .withinLimit && limitSerial != 0
      && events.event(limitSerial)?.reason == .footprintLimit,
    "a process over its footprint limit is terminated with reason footprint limit")

  // The memory-pressure thread (§13.10 rule 2, §14.5): one step at a time
  // against this guest's own account of free memory.
  var machine = PressureGuestMachine()
  var service = MemoryPressureService(
    thresholds: MemoryPressureThresholds(warning: 1000, critical: 200, relief: 100)!)
  machine.free = 5000
  let calm = service.step(machine: &machine, victims: &victims, events: &events)
  checks.expect(
    calm.state == .normal && calm.work == .none && machine.deliveries == 0 && calm.rests,
    "with memory free the pressure thread signals nothing, reclaims nothing and rests")

  machine.free = 900
  machine.reclaimable = 1
  let warned = service.step(machine: &machine, victims: &victims, events: &events)
  checks.expect(
    warned.state == .warning && machine.deliveries == 3 && machine.first == 12
      && machine.last == 11 && machine.lastState == .warning,
    "a warning level is signalled to every process, lowest band first")
  checks.expect(
    warned.work == .reclaimed(.compress) && victims.liveCount() == 3,
    "under pressure the thread reclaims before it terminates anything")

  // An allocation that failed waits; the step that frees memory wakes it.
  let ticket = machine.tickets.request(since: machine.tickets.mark())
  machine.reclaimable = 1
  let served = service.step(machine: &machine, victims: &victims, events: &events)
  checks.expect(
    served.freed && machine.tickets.outcome(ticket) == .freed && machine.deliveries == 3,
    "a waiting allocation is answered once the thread freed memory, with no new signal")

  machine.free = 150
  machine.reclaimable = 0
  machine.freeAfterTermination = 5000
  let before = events.count()
  let killed = service.step(machine: &machine, victims: &victims, events: &events)
  var threadSerial: UInt64 = 0
  if case .terminated(let koid, let recorded) = killed.work, koid == 12 { threadSerial = recorded }
  checks.expect(
    killed.state == .critical && machine.lastState == .critical && machine.deliveries == 6,
    "the critical level is signalled in turn")
  checks.expect(
    threadSerial != 0 && machine.terminated == 12 && events.count() == before &+ 1
      && events.event(threadSerial)?.reason == .memoryPressure,
    "with reclamation exhausted at the critical level the thread terminates one process")
  let relieved = service.step(machine: &machine, victims: &victims, events: &events)
  checks.expect(
    relieved.state == .normal && machine.lastState == .normal && relieved.work == .none
      && victims.liveCount() == 2,
    "once memory is free again the thread signals normal and terminates no one else")
  let released = events.acknowledge(through: threadSerial)
  checks.expect(
    released == before &+ 1 && events.count() == 0 && events.event(threadSerial) == nil,
    "acknowledged jetsam events give their slots back")

  // With only system-critical memory left, critical pressure is a panic.
  var removed = 0
  while victims.removeVictim() != nil { removed &+= 1 }
  let empty = criticalPressureAction(
    freeMemory: 50, criticalThreshold: 100, victims: &victims, events: &events
  ) { _ in true }
  checks.expect(
    removed == 2 && empty == .panicMisconfigured,
    "critical pressure with no terminable process is the misconfiguration panic")
  if objectSequenceCompleted { checks.completeSegment(1) }
}

// MARK: memory.large-pages

private func largePages(_ checks: inout Observations) {
  let extent = Int(largePageSize(machine, kind: largeKind)) / pageSize
  let world = MemoryWorld(frames: 8 * extent, objectCount: 2, pageCapacity: 3 * extent)
  let ran = world.run { memory, user, backing in
    let total = memory.freeOrdinaryPages()
    guard let other = memory.create(kind: .anonymous, pages: 3 * extent),
      let data = memory.create(kind: .anonymous, pages: 2 * extent),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: UInt64(2 * extent * pageSize),
        fixedBase: nil, dynamicBase: userBase, protection: .readWrite, writeRight: true,
        executeRight: false)
    else {
      checks.fail("two anonymous objects are created and one is mapped")
      return
    }
    checks.expect(
      base % UInt64(extent * pageSize) == 0,
      "a mapping that can hold a large page is placed on a large-page boundary")

    // Another object used the pool first and left every other frame of
    // what it used free; it keeps allocating between the faults below.
    var prepared = memory.commit(other, pageRange: 0..<(3 * extent))
    var page = 0
    while page < 3 * extent {
      prepared = memory.decommit(other, pageRange: page..<(page &+ 1)) && prepared
      page &+= 2
    }
    checks.expect(prepared, "the frame pool is fragmented by another object")
    var competitor = 0
    var competed = true

    // The first extent is filled from its last page down.
    var early = 0
    var completed: LargePagePromotionProof? = nil
    var step = 0
    while step < extent {
      let target = extent &- 1 &- step
      let outcome = published(
        backing.fault(user, memory, base &+ UInt64(target &* pageSize), .write))
      competed = memory.commit(other, pageRange: competitor..<(competitor &+ 1)) && competed
      competitor &+= 2
      if step == extent &- 1 {
        completed = outcome?.largePage
      } else if outcome == nil || outcome?.largePage?.kind == largeKind {
        early &+= 1
      }
      step &+= 1
    }
    checks.expect(
      early == 0, "no large page is published while a page of the extent is missing")
    checks.expect(
      completed?.kind == largeKind && completed?.base == base
        && completed?.size == UInt64(extent * pageSize),
      "the fault that fills the extent publishes it as one large page")
    checks.expect(
      memory.residentPhysicallyContiguous(data, pageRange: 0..<extent),
      "the extent's frames are physically contiguous in a fragmented pool")

    // The second extent is filled from its first page up.
    let second = base &+ UInt64(extent * pageSize)
    completed = nil
    page = 0
    while page < extent {
      completed =
        published(backing.fault(user, memory, second &+ UInt64(page &* pageSize), .write))?
        .largePage
      if page % 3 == 0 {
        competed = memory.commit(other, pageRange: competitor..<(competitor &+ 1)) && competed
        competitor &+= 2
      }
      page &+= 1
    }
    checks.expect(
      completed?.kind == largeKind && completed?.base == second,
      "a second extent filled in the other direction also becomes a large page")
    checks.expect(competed, "the other object kept allocating throughout")

    // Bytes written through the object land in the right page of the extent.
    checks.expect(
      backing.fill(memory, data, page: extent &- 1, pattern(8))
        && backing.holds(memory, data, page: extent &- 1, pattern(8))
        && backing.holds(memory, data, page: extent &- 2) { _ in 0 },
      "the pages of a large page keep their own contents")

    // A hole punched in a finished extent and refilled makes it whole again.
    checks.expect(memory.decommit(data, pageRange: 7..<8), "one page of the extent is decommitted")
    let refilled = published(backing.fault(user, memory, base &+ UInt64(7 * pageSize), .write))
    checks.expect(
      refilled?.largePage?.kind == largeKind && refilled?.largePage?.base == base,
      "refilling the hole publishes the large page again")

    checks.expect(user.unmap(base: base), "the object is unmapped")
    checks.expect(
      backing.destroy(memory, data) && backing.destroy(memory, other)
        && memory.freeOrdinaryPages() == total && memory.largePageReservations().count == 0,
      "destroying the objects returns every frame and every large-page reservation")
    checks.completeSegment(1)
  }
  checks.expect(ran, "the memory objects and the address space are set up")
}

// MARK: memory.tags

private func memoryTags(_ checks: inout Observations) {
  checks.expect(
    userTagCheckMode(mte: true, systemProcess: true, driver: false, developmentBuild: false)
      == .synchronous
      && userTagCheckMode(mte: true, systemProcess: false, driver: true, developmentBuild: false)
        == .synchronous
      && userTagCheckMode(mte: true, systemProcess: false, driver: false, developmentBuild: true)
        == .synchronous,
    "system processes, drivers and development builds check tags synchronously")
  checks.expect(
    userTagCheckMode(mte: true, systemProcess: false, driver: false, developmentBuild: false)
      == .asymmetric,
    "an application checks tags in the asymmetric mode")
  checks.expect(
    userTagCheckMode(mte: false, systemProcess: true, driver: true, developmentBuild: true) == nil,
    "without memory tagging there is no tag-check mode")

  let world = MemoryWorld(frames: 8, objectCount: 4, pageCapacity: 2)
  let ran = world.run { memory, user, backing in
    let total = memory.freeOrdinaryPages()
    guard let object = memory.create(kind: .anonymous, pages: 2),
      let base = user.map(
        space: memory, object: object, objectOffset: 0, size: UInt64(2 * pageSize),
        fixedBase: nil, dynamicBase: userBase, protection: .readWrite, writeRight: true,
        executeRight: false)
    else {
      checks.fail("an anonymous object is created and mapped")
      return
    }
    checks.expect(backing.fill(memory, object, page: 0, pattern(2)), "its page is written")
    // Granules 0 to 3 (64 bytes) carry tag 11, granule 4 carries tag 5.
    var tagged = true
    var granule = 0
    while granule < 4 {
      tagged = memory.setMemoryTag(object, page: 0, granule: granule, tag: 11) && tagged
      granule &+= 1
    }
    tagged = memory.setMemoryTag(object, page: 0, granule: 4, tag: 5) && tagged
    checks.expect(
      tagged && memory.memoryTag(object, page: 0, granule: 3) == 11
        && memory.memoryTag(object, page: 0, granule: 4) == 5
        && memory.memoryTag(object, page: 0, granule: 5) == 0,
      "each 16-byte granule carries its own tag")
    checks.expect(
      !memory.setMemoryTag(object, page: 0, granule: pageSize / 16, tag: 1),
      "a granule past the end of the page is refused")

    // Kernel copies check every granule they touch before copying a byte.
    var bytes = [UInt8](repeating: 0xee, count: 64)
    let matching = bytes.withUnsafeMutableBytes {
      memory.readTagged(object, offset: 0, tag: 11, into: $0)
    }
    checks.expect(
      matching && bytes[0] == pattern(2)(0) && bytes[63] == pattern(2)(63),
      "a kernel copy with the matching tag copies the bytes")
    var wide = [UInt8](repeating: 0xee, count: 65)
    let crossing = wide.withUnsafeMutableBytes {
      memory.readTagged(object, offset: 0, tag: 11, into: $0)
    }
    checks.expect(
      !crossing && wide[0] == 0xee && wide[64] == 0xee,
      "a kernel copy that reaches a granule with another tag copies nothing")
    let wrongWrite = bytes.withUnsafeBytes {
      memory.writeTagged(object, offset: 0, tag: 12, from: $0)
    }
    checks.expect(
      !wrongWrite && backing.holds(memory, object, page: 0, pattern(2)),
      "a kernel write with the wrong tag writes nothing")

    // The user-copy check takes the logical tag from the pointer.
    let pointer = HeapTags.tag(UInt(base), tag: 11, mode: .synchronousMTE)
    checks.expect(
      HeapTags.tagOf(pointer) == 11 && HeapTags.untag(pointer) == UInt(base)
        && copyValid(memory, object, base, pointer, 64),
      "a user copy through a pointer whose tag matches every granule is valid")
    checks.expect(
      !copyValid(memory, object, base, pointer, 65)
        && !copyValid(memory, object, base, pointer &+ 64, 8)
        && !copyValid(
          memory, object, base, HeapTags.tag(UInt(base), tag: 3, mode: .synchronousMTE), 1),
      "a user copy that touches a granule with another tag is invalid")

    // A tag-check fault is an exception of its own kind.
    let mismatch = backing.fault(user, memory, base &+ 64, .write, cause: .tagCheck)
    var tagException = false
    if case .exception(let exception) = mismatch {
      tagException = exception.kind == .tagCheck && exception.address == base &+ 64
    }
    checks.expect(tagException, "a tag mismatch is delivered as a tag-check exception")

    // Tags travel with the page through compression, copy-on-write and swap.
    checks.expect(
      !backing.compress(memory, object, page: 0, tagged: false)
        && memory.pageCompressed(object, page: 0) == false,
      "a tagged page is not compressed without its tags")
    checks.expect(
      backing.compress(memory, object, page: 0, tagged: true), "it is compressed with its tags")
    guard
      let clone = memory.clone(object, compressedPool: &backing.pool, swapLedger: &backing.ledger)
    else {
      checks.fail("the object is cloned")
      return
    }
    checks.expect(
      backing.swapOut(memory, clone, page: 0) && memory.pageSwapped(clone, page: 0) == true,
      "the shared compressed page is swapped out")
    checks.expect(
      backing.holds(memory, clone, page: 0, pattern(2))
        && memory.memoryTag(clone, page: 0, granule: 0) == 11
        && memory.memoryTag(clone, page: 0, granule: 4) == 5
        && memory.memoryTag(clone, page: 0, granule: 5) == 0,
      "bytes and tags come back from swap together")
    checks.expect(
      memory.setMemoryTag(clone, page: 0, granule: 0, tag: 7)
        && memory.memoryTag(clone, page: 0, granule: 0) == 7
        && backing.holds(memory, object, page: 0, pattern(2))
        && memory.memoryTag(object, page: 0, granule: 0) == 11,
      "retagging the clone copies the page and leaves the original's tags")

    // A freed frame's tags do not reach its next owner.
    checks.expect(user.unmap(base: base), "the object is unmapped")
    checks.expect(
      backing.destroy(memory, clone) && backing.destroy(memory, object)
        && memory.freeOrdinaryPages() == total,
      "every frame was returned")
    var clean = true
    var round = 0
    while round < 4 {
      if let next = memory.create(kind: .anonymous, pages: 2) {
        clean = backing.fill(memory, next, page: 0, pattern(1)) && clean
        clean = backing.fill(memory, next, page: 1, pattern(1)) && clean
        granule = 0
        while granule < 6 {
          clean = memory.memoryTag(next, page: 0, granule: granule) == 0 && clean
          clean = memory.memoryTag(next, page: 1, granule: granule) == 0 && clean
          granule &+= 1
        }
        if round < 3 {
          clean = memory.commit(next, pageRange: 0..<2) && clean
        }
        clean = backing.destroy(memory, next) && clean
      } else {
        clean = false
      }
      round &+= 1
    }
    checks.expect(clean, "frames handed to a new object carry no tags from their last owner")
    checks.completeSegment(1)
  }
  checks.expect(ran, "the memory objects and the address space are set up")
}

/// The user-copy tag check over page 0 of an object mapped at `base`.
private func copyValid(
  _ memory: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, _ base: UInt64,
  _ pointer: UInt, _ length: Int
) -> Bool {
  userCopyTagsValid(pointer: pointer, length: length) { address in
    address >= base && address < base &+ UInt64(pageSize)
      ? memory.memoryTag(object, page: 0, granule: Int((address &- base) / 16)) : nil
  }
}

// MARK: memory.sva

private func deviceRequest(
  _ address: UInt64, write: Bool, pasid: UInt32 = 9, process: UInt64 = 700,
  device: UInt64 = 0x51, kind: DevicePageRequestKind = .pageRequestInterface
) -> DevicePageRequest {
  DevicePageRequest(
    kind: kind, device: device, pasid: pasid, process: process, address: address,
    write: write, execute: false)
}

private func deviceFault(
  _ table: borrowing SharedVirtualAddressingTable, _ request: DevicePageRequest,
  _ user: borrowing UserAddressSpace, _ memory: borrowing MemoryObjectSpace,
  _ backing: inout Backing
) -> ObjectFaultResolution {
  let world = backing.world
  return table.serviceFault(
    request, userSpace: user, space: memory, frameScratch: world.scratch,
    compressedPool: &backing.pool, ledger: &backing.ledger, key: backing.key,
    swapInput: { slot in world.swapFrame(slot).map { UnsafeRawBufferPointer($0) } },
    compressedScratch: world.secondScratch, nonceScratch: world.nonce)
}

private func sharedVirtualAddressing(_ checks: inout Observations) {
  let bindings = UnsafeMutableBufferPointer<SharedVirtualBinding>.allocate(capacity: 4)
  bindings.initialize(repeating: SharedVirtualBinding())
  let bindingIndex = UnsafeMutablePointer<SharedVirtualAddressingIndex>.allocate(capacity: 1)
  bindingIndex.initialize(to: SharedVirtualAddressingIndex())
  defer {
    bindings.deallocate()
    bindingIndex.deallocate()
  }
  let world = MemoryWorld(frames: 8, objectCount: 4, pageCapacity: 2)
  let ran = world.run { memory, user, backing in
    let table = SharedVirtualAddressingTable(bindings: bindings, index: bindingIndex)
    let total = memory.freeOrdinaryPages()
    guard let data = memory.create(kind: .anonymous, pages: 2),
      let constants = memory.create(kind: .anonymous, pages: 1),
      let base = user.map(
        space: memory, object: data, objectOffset: 0, size: UInt64(2 * pageSize),
        fixedBase: nil, dynamicBase: userBase, protection: .readWrite, writeRight: true,
        executeRight: false),
      let readOnly = user.map(
        space: memory, object: constants, objectOffset: 0, size: UInt64(pageSize),
        fixedBase: nil, dynamicBase: userBase &+ (UInt64(1) << 30), protection: .read,
        writeRight: false, executeRight: false)
    else {
      checks.fail("two objects are created and mapped")
      return
    }
    checks.expect(backing.fill(memory, data, page: 1, pattern(4)), "a page is written")

    guard let binding = table.bind(device: 0x51, pasid: 9, process: 700) else {
      checks.fail("a device is bound to the process's address space")
      return
    }
    checks.expect(
      table.bind(device: 0x51, pasid: 9, process: 701) == nil
        && table.bind(device: 0x51, pasid: 10, process: 700) == nil
        && table.bind(device: 0x51, pasid: 0, process: 702) == nil,
      "a PASID names one process on a device, a process has one binding, and PASID 0 is refused")

    // The device sees the process's mappings with the process's rights.
    let info = table.service(deviceRequest(base &+ UInt64(pageSize) &+ 8, write: true), space: user)
    checks.expect(
      info?.base == base && info?.object == data && info?.writeRight == true,
      "a device request resolves through the process's own mappings")
    checks.expect(
      table.service(deviceRequest(readOnly, write: false), space: user)?.object == constants
        && table.service(deviceRequest(readOnly, write: true), space: user) == nil
        && table.service(deviceRequest(base &+ UInt64(4 * pageSize), write: false), space: user)
          == nil,
      "a device cannot write a read-only mapping or reach an unmapped address")
    checks.expect(
      table.service(deviceRequest(base, write: false, pasid: 10), space: user) == nil
        && table.service(deviceRequest(base, write: false, process: 701), space: user) == nil
        && table.service(deviceRequest(base, write: false, device: 0x52), space: user) == nil,
      "a request under another PASID, process or device is refused")

    // Device page requests take the same fault path as the process.
    let before = memory.freeOrdinaryPages()
    checks.expect(
      deviceFault(table, deviceRequest(base, write: true), user, memory, &backing) == .mapWritable
        && memory.freeOrdinaryPages() == before - 1
        && backing.holds(memory, data, page: 0) { _ in 0 },
      "a device write request to an untouched page gets a zero-filled writable page")
    checks.expect(
      backing.compress(memory, data, page: 1, tagged: false)
        && deviceFault(
          table,
          deviceRequest(base &+ UInt64(pageSize), write: false, kind: .addressTranslationServices),
          user, memory, &backing)
          != .exception
        && memory.pageCompressed(data, page: 1) == false
        && backing.holds(memory, data, page: 1, pattern(4)),
      "a device request for a compressed page decompresses it")
    checks.expect(
      deviceFault(table, deviceRequest(readOnly, write: true), user, memory, &backing) == .exception
        && deviceFault(table, deviceRequest(base, write: true, pasid: 10), user, memory, &backing)
          == .exception,
      "a device fault the mapping forbids, or under an unbound PASID, is refused")

    // Unbinding invalidates the device before the binding goes away.
    var invalidated = 0
    checks.expect(
      !table.unbind(binding) { _, _, _ in false }
        && table.service(deviceRequest(base, write: false), space: user) != nil,
      "a binding stays while the device has not confirmed invalidation")
    checks.expect(
      table.unbind(binding) { device, pasid, process in
        if device == 0x51, pasid == 9, process == 700 { invalidated &+= 1 }
        return true
      } && invalidated == 1,
      "unbinding invalidates the device's translations for that PASID")
    checks.expect(
      table.service(deviceRequest(base, write: false), space: user) == nil
        && deviceFault(table, deviceRequest(base, write: false), user, memory, &backing)
          == .exception
        && !table.unbind(binding) { _, _, _ in true },
      "after unbinding the device reaches nothing and the stale handle is refused")
    checks.expect(
      table.bind(device: 0x51, pasid: 9, process: 701) != nil,
      "the PASID can be bound to another process afterwards")

    checks.expect(user.unmap(base: base) && user.unmap(base: readOnly), "the objects are unmapped")
    checks.expect(
      backing.destroy(memory, data) && backing.destroy(memory, constants)
        && memory.freeOrdinaryPages() == total,
      "every frame was returned")
    checks.completeSegment(1)
  }
  checks.expect(ran, "the memory objects and the address space are set up")
}

// The fault-entry checks of each Memory suite key, appended to that key's
// case in `Memory.swift`.

func faultEntryCopyOnWrite(_ checks: inout Observations) { copyOnWrite(&checks) }

func faultEntryFileMappings(_ checks: inout Observations) { fileMappings(&checks) }

func faultEntryCompressionAndSwap(_ checks: inout Observations) { compressionAndSwap(&checks) }

func faultEntryPurgeAndJetsam(_ checks: inout Observations) { purgeAndJetsam(&checks) }

func faultEntryLargePages(_ checks: inout Observations) { largePages(&checks) }

func faultEntryTags(_ checks: inout Observations) { memoryTags(&checks) }

func faultEntrySharedVirtualAddressing(_ checks: inout Observations) {
  sharedVirtualAddressing(&checks)
}
