import GuestSuite
import KCore
import TarwinMM

// On-target cases of the §34.1 Memory suite (§13): the kernel's memory-object
// space, compressor, swap ledger, pressure policy, address space and
// shared-virtual-addressing table run on the machine over storage the case
// dirties first. Each case observes behavior (what a read returns after a
// write elsewhere, what a refused operation left behind) rather than
// restating a tunable value.
//
// The cases call the package directly: no process, page table or pager
// service is part of the image, so a fault here is the kernel's fault
// resolution over frames the case owns, not a CPU exception, and the file
// pager is the case's own page cache standing in for TRFS.

#if arch(arm64)
  private let architecture = MemoryArchitecture.aarch64
  private let nativePageSize = 16384
#elseif arch(riscv64)
  private let architecture = MemoryArchitecture.rv64
  private let nativePageSize = 4096
#elseif arch(x86_64)
  private let architecture = MemoryArchitecture.x64
  private let nativePageSize = 4096
#endif

private func buffer<T>(_ count: Int, _ value: T) -> UnsafeMutableBufferPointer<T> {
  let memory = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
  memory.initialize(repeating: value)
  return memory
}

private func release<T>(_ memory: UnsafeMutableBufferPointer<T>) {
  memory.deinitialize()
  memory.deallocate()
}

/// Storage of one memory-object space, dirtied so demand-zero is visible.
struct SpaceMemory {
  let objects: UnsafeMutableBufferPointer<MemoryObjectRecord>
  let entries: UnsafeMutableBufferPointer<MemoryObjectPage>
  let pages: UnsafeMutableBufferPointer<MemoryPageSlot>
  let bytes: UnsafeMutableRawBufferPointer
  let index: UnsafeMutablePointer<MemoryObjectSpaceIndex>
  let pageCapacity: Int
  let pageSize: Int

  init(objects count: Int = 6, pageCapacity: Int = 4, pageSlots: Int = 9, pageSize: Int = 4096) {
    objects = buffer(count, MemoryObjectRecord())
    entries = buffer(count * pageCapacity, MemoryObjectPage())
    pages = buffer(pageSlots, MemoryPageSlot())
    bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: pageSlots * pageSize, alignment: pageSize)
    var offset = 0
    while offset < bytes.count {
      bytes[offset] = 0xd7
      offset &+= 1
    }
    index = UnsafeMutablePointer<MemoryObjectSpaceIndex>.allocate(capacity: 1)
    index.initialize(to: MemoryObjectSpaceIndex())
    self.pageCapacity = pageCapacity
    self.pageSize = pageSize
  }

  func space() -> MemoryObjectSpace? {
    MemoryObjectSpace(
      objects: objects, entries: entries, pages: pages, bytes: bytes, index: index,
      pageCapacity: pageCapacity, pageSize: pageSize)
  }

  func release() {
    index.deinitialize(count: 1)
    index.deallocate()
    bytes.deallocate()
    GuestCases.release(pages)
    GuestCases.release(entries)
    GuestCases.release(objects)
  }
}

/// Everything the reclaim and fault paths borrow: the boot swap key, nonce
/// and frame scratch, one compressed segment, the swap ledger's slots, the
/// swap device's image and the compressor's match table.
private struct ReclaimMemory {
  let key = buffer(32, UInt8(0))
  let nonce = buffer(24, UInt8(0))
  let scratch: UnsafeMutableBufferPointer<UInt8>
  let second: UnsafeMutableBufferPointer<UInt8>
  let poolBytes = buffer(4096, UInt8(0))
  let poolSlots = buffer(2, CompressedSlot())
  let swapSlots = buffer(2, SwapSlot())
  let image = buffer(4096, UInt8(0))
  let matches = buffer(4096, UInt16(0))

  init(frameLength: Int) {
    scratch = buffer(frameLength, UInt8(0))
    second = buffer(frameLength, UInt8(0))
    var index = 0
    while index < 32 {
      key[index] = UInt8(truncatingIfNeeded: index &* 5 &+ 3)
      index &+= 1
    }
  }

  func release() {
    GuestCases.release(key)
    GuestCases.release(nonce)
    GuestCases.release(scratch)
    GuestCases.release(second)
    GuestCases.release(poolBytes)
    GuestCases.release(poolSlots)
    GuestCases.release(swapSlots)
    GuestCases.release(image)
    GuestCases.release(matches)
  }
}

private func writeByte(
  _ space: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, _ offset: Int, _ value: UInt8
) -> Bool {
  var byte = value
  return withUnsafeBytes(of: &byte) { space.write(object, offset: offset, from: $0) }
}

private func readByte(
  _ space: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle, _ offset: Int
) -> UInt8? {
  var byte: UInt8 = 0xee
  let read = withUnsafeMutableBytes(of: &byte) { space.read(object, offset: offset, into: $0) }
  return read ? byte : nil
}

/// A byte of the page pattern every round-trip case writes and reads back.
private func patternByte(_ offset: Int) -> UInt8 { UInt8(truncatingIfNeeded: offset % 7 &+ 1) }

private func writePattern(_ space: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle) -> Bool {
  let page = buffer(4096, UInt8(0))
  defer { release(page) }
  var offset = 0
  while offset < 4096 {
    page[offset] = patternByte(offset)
    offset &+= 1
  }
  return space.write(object, offset: 0, from: UnsafeRawBufferPointer(page))
}

private func readsPattern(_ space: borrowing MemoryObjectSpace, _ object: MemoryObjectHandle) -> Bool {
  let page = buffer(4096, UInt8(0))
  defer { release(page) }
  guard space.read(object, offset: 0, into: UnsafeMutableRawBufferPointer(page)) else { return false }
  var offset = 0
  while offset < 4096 {
    if page[offset] != patternByte(offset) { return false }
    offset &+= 1
  }
  return true
}

// MARK: memory.cow

/// Runs one Memory case between two readings of the heap and prefixes its raw
/// observations with the strict memory health capture. Each key has two
/// independent finite segments: the object-level exercise in this file and
/// its fault-entry exercise in MemoryFaultEntry.swift. A segment marks its own
/// completion at its end, so an early return cannot be mistaken for the rest
/// of the sequence having run.
private func measuredMemoryBehavior(
  _ context: inout CaseContext, behavior: StaticString,
  _ body: (inout Observations) -> Void
) {
  let heap = HeapMark()
  var checks = Observations()
  body(&checks)
  let restored = heap.restored
  context.capture.text("tarwin-memory-health\tv1\t26.11.1\n")
  context.capture.row("collection", context.collection)
  context.capture.row("key", context.key)
  context.capture.row("arch", context.architecture)
  context.capture.row("build", context.build)
  let completed = checks.completedSegments == 0b11
  let outcome: StaticString
  if completed {
    outcome = checks.failureCount == 0 ? "completed-passed" : "completed-failed"
  } else {
    outcome = checks.failureCount == 0 ? "incomplete" : "failed-incomplete"
  }
  context.capture.text("memory-behavior")
  context.capture.byte(9)
  context.capture.text(behavior)
  context.capture.byte(9)
  context.capture.text(outcome)
  context.capture.byte(10)
  context.capture.text("end\ttarwin-memory-health\n")
  checks.report(&context)
  context.expect(restored, "the heap returned to its starting state")
}

private func copyOnWrite(_ checks: inout Observations) {
  let memory = SpaceMemory()
  defer { memory.release() }
  guard let space = memory.space(), let parent = space.create(kind: .anonymous, pages: 4) else {
    checks.fail("an anonymous object is created")
    return
  }
  checks.expect(
    readByte(space, parent, 2 * 4096 + 9) == 0,
    "a page never written reads as zero over dirty frames")
  checks.expect(
    writeByte(space, parent, 1, 44) && writeByte(space, parent, 4097, 77),
    "two pages of the parent are written")
  guard let clone = space.clone(parent) else {
    checks.fail("the object is cloned")
    return
  }
  checks.expect(
    readByte(space, clone, 1) == 44 && readByte(space, clone, 4097) == 77,
    "the clone reads what the parent held when it was cloned")
  checks.expect(
    space.pageDebugState(clone, page: 0)?.shared == true
      && space.pageDebugState(clone, page: 1)?.shared == true,
    "cloning copies no page")
  checks.expect(writeByte(space, clone, 1, 91), "the clone is written")
  checks.expect(readByte(space, parent, 1) == 44, "a write through the clone is invisible to the parent")
  checks.expect(readByte(space, clone, 1) == 91, "the clone reads its own write")
  checks.expect(
    space.pageDebugState(clone, page: 0)?.shared == false,
    "the written page became the clone's own")
  checks.expect(
    space.pageDebugState(clone, page: 1)?.shared == true,
    "a page the clone did not write still aliases the parent")
  checks.expect(writeByte(space, parent, 4097, 12), "the parent writes a page the clone aliases")
  checks.expect(
    readByte(space, clone, 4097) == 77, "a write through the parent is invisible to the clone")
  checks.expect(readByte(space, parent, 4097) == 12, "the parent reads its own write")
  // A clone of the clone is a third independent view.
  if let grandchild = space.clone(clone) {
    checks.expect(writeByte(space, grandchild, 1, 5), "a clone of the clone is written")
    checks.expect(
      readByte(space, clone, 1) == 91 && readByte(space, parent, 1) == 44,
      "a second-generation write reaches neither ancestor")
    checks.expect(space.destroy(grandchild), "the second-generation clone is destroyed")
  } else {
    checks.fail("the clone is cloned")
  }
  checks.expect(space.destroy(clone), "the clone is destroyed")
  checks.expect(
    readByte(space, parent, 1) == 44 && readByte(space, parent, 4097) == 12,
    "destroying the clone leaves the parent's pages intact")
  checks.expect(readByte(space, clone, 1) == nil, "a destroyed object's handle reads nothing")
  checks.expect(space.destroy(parent), "the parent is destroyed")
  checks.completeSegment(0)
}

// MARK: memory.file

/// The case's page cache for one two-byte file: one frame, at most one
/// writer or any number of readers, each lease named by a token.
private struct PageCache {
  var frame: UnsafeMutableRawPointer
  var references = 0
  var writer = false
  var nextToken: UInt64 = 1
  /// Lease state by token: 0 none, 1 read, 2 write.
  var leases = InlineArray<16, UInt8>(repeating: 0)
  var refused = 0
  var dirtyReleases = 0
}

private let fileIdentity: UInt64 = 7

private func fileMappings(_ checks: inout Observations) {
  let memory = SpaceMemory()
  defer { memory.release() }
  let reclaim = ReclaimMemory(frameLength: 4096)
  defer { reclaim.release() }
  let frame = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { frame.deallocate() }
  var offset = 0
  while offset < 4096 {
    frame.storeBytes(of: 0, toByteOffset: offset, as: UInt8.self)
    offset &+= 1
  }
  frame.storeBytes(of: 65, toByteOffset: 0, as: UInt8.self)
  frame.storeBytes(of: 66, toByteOffset: 1, as: UInt8.self)
  let cache = UnsafeMutablePointer<PageCache>.allocate(capacity: 1)
  cache.initialize(to: PageCache(frame: frame))
  defer {
    cache.deinitialize(count: 1)
    cache.deallocate()
  }
  let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
    guard object == fileIdentity, offset == 0, validBytes == 2, pageSize == 4096,
      !cache.pointee.writer || write, !write || cache.pointee.references == 0,
      cache.pointee.nextToken < 16
    else {
      cache.pointee.refused &+= 1
      return FilePageLease(token: 0, physical: 0)
    }
    cache.pointee.references &+= 1
    cache.pointee.writer = write
    let token = cache.pointee.nextToken
    cache.pointee.nextToken &+= 1
    cache.pointee.leases[Int(token)] = write ? 2 : 1
    return FilePageLease(token: token, physical: UInt64(UInt(bitPattern: cache.pointee.frame)))
  }
  let unpin: FilePageUnpin = { token, dirty in
    guard token < 16, cache.pointee.leases[Int(token)] != 0 else { return }
    cache.pointee.leases[Int(token)] = 0
    cache.pointee.references &-= 1
    if dirty { cache.pointee.dirtyReleases &+= 1 }
    if cache.pointee.references == 0 { cache.pointee.writer = false }
  }
  let upgrade: FilePageUpgrade = { token in
    guard token < 16, cache.pointee.leases[Int(token)] == 1, cache.pointee.references == 1,
      !cache.pointee.writer
    else {
      cache.pointee.refused &+= 1
      return FilePageLease(token: 0, physical: 0)
    }
    cache.pointee.leases[Int(token)] = 2
    cache.pointee.writer = true
    return FilePageLease(token: token, physical: UInt64(UInt(bitPattern: cache.pointee.frame)))
  }
  guard let space = memory.space(),
    var pool = CompressedSegment(identity: 88, storage: reclaim.poolBytes, slots: reclaim.poolSlots),
    let key = BootSwapKey(key: reclaim.key)
  else {
    checks.fail("the object space and its reclaim state are created")
    return
  }
  var ledger = SwapLedger(slots: reclaim.swapSlots)
  let image = UnsafeRawBufferPointer(reclaim.image)
  checks.expect(
    space.create(kind: .file, pages: 1) == nil,
    "a file object without its pager binding is refused")
  guard let file = space.create(kind: .file, pages: 1, fileObject: fileIdentity, fileSize: 2) else {
    checks.fail("a file object is created")
    return
  }
  checks.expect(space.faultBacking(file, page: 0) == .file, "the page's backing is the file")
  let readFault = space.resolveFault(
    file, page: 0, writable: false, frameScratch: reclaim.scratch, compressedPool: &pool,
    ledger: &ledger, key: key, swapInput: { _ in image }, compressedScratch: reclaim.second,
    nonceScratch: reclaim.nonce, pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
  checks.expect(readFault == .mapReadOnly, "a read fault publishes a read-only translation")
  checks.expect(
    cache.pointee.references == 1 && !cache.pointee.writer,
    "the read fault holds one read lease on the cache page")
  guard let clone = space.clone(file) else {
    checks.fail("a private mapping of the file is created")
    return
  }
  let cloneFault = space.resolveFault(
    clone, page: 0, writable: true, frameScratch: reclaim.scratch, compressedPool: &pool,
    ledger: &ledger, key: key, swapInput: { _ in image }, compressedScratch: reclaim.second,
    nonceScratch: reclaim.nonce, pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
  checks.expect(cloneFault == .mapWritable, "a write fault on the private mapping is writable")
  checks.expect(readByte(space, clone, 0) == 65, "the private copy starts with the file's bytes")
  checks.expect(writeByte(space, clone, 1, 68), "the private mapping is written")
  checks.expect(
    frame.load(fromByteOffset: 1, as: UInt8.self) == 66,
    "a private write never reaches the cache page")
  var shared: UInt8 = 67
  let sharedWrite = withUnsafeBytes(of: &shared) { input in
    space.write(
      file, offset: 1, from: input, frameScratch: reclaim.scratch, compressedPool: &pool,
      ledger: &ledger, key: key, swapInput: { _ in image }, compressedScratch: reclaim.second,
      nonceScratch: reclaim.nonce, pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
  }
  checks.expect(sharedWrite, "the shared mapping is written")
  checks.expect(
    frame.load(fromByteOffset: 1, as: UInt8.self) == 67,
    "a shared write lands in the cache page itself")
  checks.expect(
    cache.pointee.writer && cache.pointee.references == 1,
    "the shared write upgraded its lease instead of taking a second one")
  var seen: UInt8 = 0
  let sharedRead = withUnsafeMutableBytes(of: &seen) { output in
    space.read(
      file, offset: 1, into: output, frameScratch: reclaim.scratch, compressedPool: &pool,
      ledger: &ledger, key: key, swapInput: { _ in image }, compressedScratch: reclaim.second,
      nonceScratch: reclaim.nonce, pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
  }
  checks.expect(sharedRead && seen == 67, "the shared mapping reads the written cache page")
  checks.expect(readByte(space, clone, 1) == 68, "the private mapping keeps its own copy")
  checks.expect(
    space.destroy(clone, unpinFilePage: unpin) && space.destroy(file, unpinFilePage: unpin),
    "both mappings are destroyed")
  checks.expect(
    cache.pointee.references == 0 && !cache.pointee.writer,
    "destruction returned every lease to the pager")
  checks.expect(cache.pointee.dirtyReleases >= 1, "the written cache page was released as dirty")
  checks.completeSegment(0)
}

// MARK: memory.compression-swap

/// Bytes the page codecs read and write.
private struct Bytes: ByteBuffer {
  let memory: UnsafeMutableBufferPointer<UInt8>
  func byteCount() -> UInt64 { UInt64(memory.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { memory[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { memory[Int(offset)] = value }
}

private func codecsRoundTrip(_ checks: inout Observations) -> Bool {
  let unit = Int(frameBytes(4096, tagged: true))
  let input = Bytes(memory: buffer(unit, UInt8(0)))
  var packed = Bytes(memory: buffer(unit + 512, UInt8(0)))
  var restored = Bytes(memory: buffer(unit, UInt8(0xff)))
  let matches = buffer(4096, UInt16(0))
  let workspace = UnsafeMutablePointer<ZstdWorkspace>.allocate(capacity: 1)
  workspace.initialize(to: ZstdWorkspace())
  defer {
    workspace.deinitialize(count: 1)
    workspace.deallocate()
    release(matches)
    release(restored.memory)
    release(packed.memory)
    release(input.memory)
  }
  var offset = 0
  while offset < unit {
    // The page, then the tag bytes that travel with it.
    input.memory[offset] =
      offset < 4096 ? patternByte(offset) : UInt8(truncatingIfNeeded: 0xa0 &+ offset % 16)
    offset &+= 1
  }
  guard var table = PageMatchTable(matches) else {
    checks.fail("a match table is created")
    return false
  }
  let fast = compressPage(input, output: &packed, table: &table)
  checks.expect(fast.ok && fast.count < UInt64(unit), "the reclaim codec shrinks a repetitive page")
  checks.expect(
    decompressPage(packed, stored: fast.count, output: &restored, logical: UInt64(unit)),
    "the reclaim codec's block decompresses")
  var same = true
  offset = 0
  while offset < unit {
    if restored.memory[offset] != input.memory[offset] { same = false }
    offset &+= 1
  }
  checks.expect(same, "page and tag bytes survive the reclaim codec exactly")
  checks.expect(
    !decompressPage(packed, stored: fast.count &- 1, output: &restored, logical: UInt64(unit)),
    "a truncated block is refused")
  offset = 0
  while offset < unit {
    restored.memory[offset] = 0xff
    offset &+= 1
  }
  let dense = zstdLevel1Compress(
    input, output: &packed, table: &table, workspace: &workspace.pointee)
  checks.expect(dense.ok && dense.count < UInt64(unit), "the compactor codec shrinks the page")
  checks.expect(
    zstdDecompress(packed, stored: dense.count, output: &restored, logical: UInt64(unit)),
    "the compactor codec's frame decompresses")
  same = true
  offset = 0
  while offset < unit {
    if restored.memory[offset] != input.memory[offset] { same = false }
    offset &+= 1
  }
  checks.expect(same, "page and tag bytes survive the compactor codec exactly")
  checks.expect(
    !decompressPage(packed, stored: dense.count, output: &restored, logical: UInt64(unit)),
    "the reclaim decoder refuses the compactor's frame")
  return true
}

private func swapCipher(_ checks: inout Observations) -> Bool {
  let key = buffer(32, UInt8(0))
  let other = buffer(32, UInt8(0))
  let nonce = buffer(24, UInt8(0))
  let bytes = buffer(130, UInt8(0))
  defer {
    release(bytes)
    release(nonce)
    release(other)
    release(key)
  }
  var index = 0
  while index < 32 {
    key[index] = UInt8(truncatingIfNeeded: index &+ 1)
    other[index] = UInt8(truncatingIfNeeded: index &+ 2)
    index &+= 1
  }
  func plain(_ index: Int) -> UInt8 { UInt8(truncatingIfNeeded: index &* 7) }
  func fill() {
    var index = 0
    while index < 130 {
      bytes[index] = plain(index)
      index &+= 1
    }
  }
  func isPlain() -> Bool {
    var index = 0
    while index < 130 {
      if bytes[index] != plain(index) { return false }
      index &+= 1
    }
    return true
  }
  checks.expect(!swapNonceBytes(0, output: nonce), "the zero nonce is refused")
  guard swapNonceBytes(1, output: nonce), let swapKey = BootSwapKey(key: key),
    let otherKey = BootSwapKey(key: other)
  else {
    checks.fail("a boot swap key and nonce are created")
    return false
  }
  fill()
  checks.expect(
    swapKey.apply(bytes: bytes, nonce: nonce, counter: 1) && !isPlain(),
    "encryption changes the bytes")
  checks.expect(
    swapKey.apply(bytes: bytes, nonce: nonce, counter: 1) && isPlain(),
    "the same key, nonce and counter restore the bytes")
  checks.expect(
    swapKey.apply(bytes: bytes, nonce: nonce, counter: 1)
      && otherKey.apply(bytes: bytes, nonce: nonce, counter: 1) && !isPlain(),
    "another boot's key does not restore them")
  fill()
  // Encrypted under one nonce, the bytes do not decrypt under another.
  checks.expect(
    swapNonceBytes(2, output: nonce) && swapKey.apply(bytes: bytes, nonce: nonce, counter: 1)
      && swapNonceBytes(1, output: nonce) && swapKey.apply(bytes: bytes, nonce: nonce, counter: 1)
      && !isPlain(),
    "a different nonce gives a different keystream")
  return true
}

private func compressionAndSwap(_ checks: inout Observations) {
  let codecsCompleted = codecsRoundTrip(&checks)
  let cipherCompleted = swapCipher(&checks)
  // §13.7: only device classes with a swap device ever swap, and swap never
  // stands in for compression where it is not allowed.
  checks.expect(
    !swapAllowed(.phone) && !swapAllowed(.tablet) && !swapAllowed(.console)
      && !swapAllowed(.homeDevice),
    "phones, tablets, consoles and home devices never swap")
  checks.expect(
    swapAllowed(.laptop) && swapAllowed(.desktop) && swapAllowed(.server),
    "laptops, desktops and servers may swap")

  let memory = SpaceMemory(objects: 4, pageCapacity: 2, pageSlots: 6)
  defer { memory.release() }
  let frameLength = Int(frameBytes(4096, tagged: false))
  let reclaim = ReclaimMemory(frameLength: frameLength)
  defer { reclaim.release() }
  guard let space = memory.space(), let object = space.create(kind: .anonymous, pages: 1),
    var pool = CompressedSegment(identity: 3, storage: reclaim.poolBytes, slots: reclaim.poolSlots),
    var table = PageMatchTable(reclaim.matches), let key = BootSwapKey(key: reclaim.key)
  else {
    checks.fail("the object space and its reclaim state are created")
    return
  }
  var ledger = SwapLedger(slots: reclaim.swapSlots)
  checks.expect(writePattern(space, object), "a page is written")
  let freeBefore = space.freeOrdinaryPages()
  checks.expect(
    space.compressPage(
      object, page: 0, tagged: false, scratch: reclaim.scratch, pool: &pool, table: &table),
    "the page is compressed")
  checks.expect(
    space.pageCompressed(object, page: 0) == true
      && space.faultBacking(object, page: 0) == .compressed,
    "the page's backing is the compressed pool")
  checks.expect(space.freeOrdinaryPages() == freeBefore + 1, "compression freed the page's frame")
  checks.expect(
    !space.compressPage(
      object, page: 0, tagged: false, scratch: reclaim.scratch, pool: &pool, table: &table),
    "a page already compressed is not compressed again")
  checks.expect(
    space.decompressPage(object, page: 0, scratch: reclaim.scratch, pool: &pool),
    "the page is decompressed")
  checks.expect(
    space.faultBacking(object, page: 0) == .resident && readsPattern(space, object),
    "the restored page holds exactly what was written")

  // Out to the encrypted swap image and back, with a clone sharing the block.
  checks.expect(
    space.compressPage(
      object, page: 0, tagged: false, scratch: reclaim.scratch, pool: &pool, table: &table),
    "the page is compressed again")
  guard let clone = space.clone(object, compressedPool: &pool, swapLedger: &ledger) else {
    checks.fail("an object with a compressed page is cloned")
    return
  }
  let image = reclaim.image
  checks.expect(
    space.swapOutCompressedPage(
      object, page: 0, ledger: &ledger, key: key, pool: &pool, compressedScratch: reclaim.scratch,
      swapOutput: { _ in image }, nonceScratch: reclaim.nonce),
    "the compressed page is written to swap")
  checks.expect(
    space.faultBacking(object, page: 0) == .swapped && space.pageSwapped(object, page: 0) == true,
    "the page's backing is the swap device")
  checks.expect(
    space.faultBacking(clone, page: 0) == .swapped,
    "the clone sharing the block follows it to swap")
  checks.expect(
    !imageHoldsPlainBlock(image, scratch: reclaim.second, matches: reclaim.matches),
    "the swap image nowhere holds the page's compressed block in the clear")
  checks.expect(
    space.swapInPage(
      object, page: 0, ledger: &ledger, key: key, swapInput: UnsafeRawBufferPointer(image),
      frameScratch: reclaim.scratch, compressedScratch: reclaim.second,
      nonceScratch: reclaim.nonce),
    "the page is read back from swap")
  checks.expect(
    space.faultBacking(object, page: 0) == .resident && readsPattern(space, object),
    "the swapped-in page holds exactly what was written")
  checks.expect(
    space.faultBacking(clone, page: 0) == .swapped,
    "swapping one owner in leaves the other owner's page in swap")
  // Under another boot's key the image is not the page.
  let foreignBytes = buffer(32, UInt8(0))
  defer { release(foreignBytes) }
  var index = 0
  while index < 32 {
    foreignBytes[index] = UInt8(truncatingIfNeeded: index &* 11 &+ 1)
    index &+= 1
  }
  guard let foreign = BootSwapKey(key: foreignBytes) else {
    checks.fail("a second boot's swap key is created")
    return
  }
  let foreignRead = space.swapInPage(
    clone, page: 0, ledger: &ledger, key: foreign, swapInput: UnsafeRawBufferPointer(image),
    frameScratch: reclaim.scratch, compressedScratch: reclaim.second, nonceScratch: reclaim.nonce)
  if foreignRead {
    checks.expect(
      !readsPattern(space, clone), "another boot's key does not recover the page from swap")
  } else {
    checks.expect(
      space.faultBacking(clone, page: 0) == .swapped,
      "a swap-in refused under another boot's key leaves the page in swap")
    checks.expect(
      space.swapInPage(
        clone, page: 0, ledger: &ledger, key: key, swapInput: UnsafeRawBufferPointer(image),
        frameScratch: reclaim.scratch, compressedScratch: reclaim.second,
        nonceScratch: reclaim.nonce) && readsPattern(space, clone),
      "this boot's key then restores the other owner's page")
  }
  if codecsCompleted && cipherCompleted { checks.completeSegment(0) }
}

/// Whether the swap image contains, at any offset, the block the reclaim
/// codec produces for the pattern page.
private func imageHoldsPlainBlock(
  _ image: UnsafeMutableBufferPointer<UInt8>, scratch: UnsafeMutableBufferPointer<UInt8>,
  matches: UnsafeMutableBufferPointer<UInt16>
) -> Bool {
  let page = Bytes(memory: buffer(4096, UInt8(0)))
  defer { release(page.memory) }
  var offset = 0
  while offset < 4096 {
    page.memory[offset] = patternByte(offset)
    offset &+= 1
  }
  var packed = Bytes(memory: scratch)
  guard var table = PageMatchTable(matches) else { return true }
  let block = compressPage(page, output: &packed, table: &table)
  guard block.ok, block.count > 0, block.count <= 4096 else { return true }
  let length = Int(block.count)
  var start = 0
  while start &+ length <= image.count {
    var index = 0
    while index < length && image[start &+ index] == scratch[index] { index &+= 1 }
    if index == length { return true }
    start &+= 1
  }
  return false
}

// MARK: memory.purge-jetsam

private func purgeAndJetsam(_ checks: inout Observations) {
  // §13.8 purgeable memory.
  var state = PurgeState(isVolatile: false, lost: false)
  checks.expect(!mayDiscard(state, pinCount: 0), "a non-volatile object is never discarded")
  makeVolatile(&state)
  checks.expect(mayDiscard(state, pinCount: 0), "a volatile object may be discarded")
  checks.expect(!mayDiscard(state, pinCount: 1), "a pinned volatile object is never discarded")
  noteDiscard(&state)
  checks.expect(!makeNonvolatile(&state), "leaving the volatile state reports the loss")
  makeVolatile(&state)
  checks.expect(makeNonvolatile(&state), "a volatile period without a discard reports no loss")

  let memory = SpaceMemory()
  defer { memory.release() }
  guard let space = memory.space(), let object = space.create(kind: .anonymous, pages: 2),
    let keeper = space.create(kind: .anonymous, pages: 1)
  else {
    checks.fail("anonymous objects are created")
    return
  }
  checks.expect(
    writeByte(space, object, 0, 7) && writeByte(space, keeper, 0, 9), "both objects are written")
  checks.expect(space.discardVolatile(object) == 0, "a non-volatile object loses nothing to a purge")
  checks.expect(space.markPurgeable(object, volatile: true) == true, "the object is marked volatile")
  checks.expect(
    space.volatileReclaimCandidate() == object, "the volatile object is the purge candidate")
  let freeBefore = space.freeOrdinaryPages()
  let discarded = space.discardVolatile(object)
  checks.expect(discarded >= 1, "a purge discards the volatile object's pages")
  checks.expect(
    space.freeOrdinaryPages() == freeBefore + discarded, "every discarded page's frame is free")
  checks.expect(readByte(space, keeper, 0) == 9, "a purge leaves other objects' pages alone")
  checks.expect(
    space.markPurgeable(object, volatile: false) == false,
    "marking the object non-volatile reports that its contents were lost")
  checks.expect(readByte(space, object, 0) == 0, "the purged page reads as zero, not as stale bytes")
  checks.expect(
    space.markPurgeable(object, volatile: true) == true
      && space.markPurgeable(object, volatile: false) == true,
    "a later volatile period with no purge reports the contents intact")

  // §13.10.3 reclamation order and victim selection.
  checks.expect(
    reclaimMechanism(
      volatileAvailable: true, compressibleAvailable: true, swappableAvailable: true,
      device: .server) == .purgeVolatile,
    "purging comes first")
  checks.expect(
    reclaimMechanism(
      volatileAvailable: false, compressibleAvailable: true, swappableAvailable: true,
      device: .server) == .compress,
    "compression comes after purging")
  checks.expect(
    reclaimMechanism(
      volatileAvailable: false, compressibleAvailable: false, swappableAvailable: true,
      device: .server) == .swap,
    "swap comes last where the device swaps")
  checks.expect(
    reclaimMechanism(
      volatileAvailable: false, compressibleAvailable: false, swappableAvailable: true,
      device: .phone) == .exhausted,
    "a device that never swaps is exhausted instead")
  let low = PressureCandidate(koid: 10, band: 0, bytes: 100)
  let lowLarger = PressureCandidate(koid: 11, band: 0, bytes: 200)
  let high = PressureCandidate(koid: 20, band: 2, bytes: 9000)
  let critical = PressureCandidate(koid: 30, band: 6, bytes: .max)
  checks.expect(
    selectVictim(low, next: high).koid == 10 && selectVictim(high, next: low).koid == 10,
    "the lowest band is chosen whatever the order candidates arrive in")
  checks.expect(
    selectVictim(low, next: lowLarger).koid == 11 && selectVictim(lowLarger, next: low).koid == 11,
    "within a band the largest footprint is chosen")
  checks.expect(
    selectVictim(noCandidate(), next: critical).koid == 0
      && selectVictim(low, next: critical).koid == 10,
    "a system-critical process is never a victim")
  var signalsAscend = pressureSignalRank(6) == nil
  var band: UInt8 = 0
  while band < 5 {
    if let lower = pressureSignalRank(band), let upper = pressureSignalRank(band &+ 1) {
      if lower >= upper { signalsAscend = false }
    } else {
      signalsAscend = false
    }
    band &+= 1
  }
  checks.expect(
    signalsAscend, "pressure is signalled lowest band first and never to a system-critical band")
  checks.expect(
    jetsamAction(freeMemory: 2000, criticalThreshold: 1000, victim: low) == .none,
    "nothing is terminated above the critical threshold")
  checks.expect(
    jetsamAction(freeMemory: 1000, criticalThreshold: 1000, victim: low) == .terminate(10),
    "at the critical threshold the victim is terminated")
  checks.expect(
    jetsamAction(freeMemory: 500, criticalThreshold: 1000, victim: noCandidate())
      == .panicMisconfigured,
    "with no eligible victim the kernel panics rather than kill a critical process")

  // §13.10.4 footprint limits and the jetsam event record.
  let events = buffer(2, JetsamEvent())
  defer { release(events) }
  var eventLedger = JetsamEventLedger(entries: events)
  var terminated: UInt64 = 0
  var calls = 0
  let within = enforceFootprintLimit(
    PressureCandidate(koid: 5, band: 1, bytes: 100), limit: 100, events: &eventLedger
  ) { candidate in
    calls &+= 1
    terminated = candidate.koid
    return true
  }
  checks.expect(
    within == .withinLimit && calls == 0 && eventLedger.count() == 0,
    "a footprint at its limit is left alone")
  let exempt = enforceFootprintLimit(
    PressureCandidate(koid: 6, band: 6, bytes: .max), limit: 100, events: &eventLedger
  ) { _ in
    calls &+= 1
    return true
  }
  checks.expect(
    exempt == .withinLimit && calls == 0, "a system-critical process has no footprint limit")
  let over = enforceFootprintLimit(
    PressureCandidate(koid: 7, band: 1, bytes: 101), limit: 100, events: &eventLedger
  ) { candidate in
    calls &+= 1
    terminated = candidate.koid
    return true
  }
  var firstSerial: UInt64 = 0
  if case .terminated(let koid, let serial) = over {
    firstSerial = serial
    checks.expect(
      koid == 7 && terminated == 7 && calls == 1,
      "a footprint one byte past its limit terminates exactly that process")
    checks.expect(
      eventLedger.event(serial)?.koid == 7 && eventLedger.event(serial)?.reason == .footprintLimit,
      "the termination left a jetsam event naming the process and the reason")
  } else {
    checks.fail("a footprint past its limit is terminated")
  }
  if let second = eventLedger.record(koid: 8, band: 0, bytes: 300, reason: .memoryPressure) {
    checks.expect(second > firstSerial, "jetsam events are numbered in order")
  } else {
    checks.fail("a second jetsam event is recorded")
  }
  calls = 0
  let unrecordable = enforceFootprintLimit(
    PressureCandidate(koid: 9, band: 1, bytes: 200), limit: 100, events: &eventLedger
  ) { _ in
    calls &+= 1
    return true
  }
  checks.expect(
    unrecordable == .eventRecordingFailed(9) && calls == 0,
    "with no room for its event a termination does not happen")
  checks.expect(
    eventLedger.count() == 2 && eventLedger.event(firstSerial)?.koid == 7,
    "a full event record keeps its earlier events")
  checks.completeSegment(0)
}

// MARK: memory.large-pages

private func largePages(_ checks: inout Observations) {
  // Every large-page form, and the architecture it belongs to.
  let kinds: InlineArray<8, LargePageKind> = [
    .aarch64Contiguous2MiB, .aarch64Block32MiB, .aarch64Direct64GiB, .x64Page2MiB, .x64Page1GiB,
    .rv64Napot64KiB, .rv64Page2MiB, .rv64Page1GiB,
  ]
  let owners: InlineArray<8, MemoryArchitecture> = [
    .aarch64, .aarch64, .aarch64, .x64, .x64, .rv64, .rv64, .rv64,
  ]
  var foreignRefused = true
  var ownAccepted = true
  var promotable = 0
  var rulesHold = true
  var index = 0
  while index < 8 {
    let kind = kinds[index]
    let size = largePageSize(architecture, kind: kind)
    if owners[index] != architecture {
      if size != 0 { foreignRefused = false }
      if canPromoteLargePage(
        architecture: architecture, kind: kind, mappingBase: 0, mappingSize: 1 << 40,
        largeBase: 0, populatedBytes: largePageSize(owners[index], kind: kind),
        uniformPermissions: true)
      {
        foreignRefused = false
      }
      index &+= 1
      continue
    }
    if size == 0 || size & (size &- 1) != 0 || size <= UInt64(nativePageSize) {
      ownAccepted = false
      index &+= 1
      continue
    }
    func promotes(
      base: UInt64, length: UInt64, large: UInt64, populated: UInt64, uniform: Bool
    ) -> Bool {
      canPromoteLargePage(
        architecture: architecture, kind: kind, mappingBase: base, mappingSize: length,
        largeBase: large, populatedBytes: populated, uniformPermissions: uniform)
    }
    let page = UInt64(nativePageSize)
    if promotes(base: 0, length: 4 * size, large: size, populated: size, uniform: true) {
      promotable &+= 1
      // Each of the three conditions is necessary, and the extent must lie
      // inside the mapping.
      if promotes(base: 0, length: 4 * size, large: size, populated: size - page, uniform: true)
        || promotes(base: 0, length: 4 * size, large: size + page, populated: size, uniform: true)
        || promotes(base: 0, length: 4 * size, large: size, populated: size, uniform: false)
        || promotes(base: 8 * size, length: size, large: size, populated: size, uniform: true)
        || promotes(base: 0, length: size - page, large: 0, populated: size - page, uniform: true)
      {
        rulesHold = false
      }
    }
    index &+= 1
  }
  checks.expect(ownAccepted, "every large-page form of this architecture is a power-of-two multiple of its page")
  checks.expect(foreignRefused, "another architecture's large-page forms do not exist here")
  checks.expect(promotable >= 2, "an aligned, fully populated, uniform extent is promoted")
  checks.expect(
    rulesHold,
    "a partially populated, misaligned, mixed-permission or out-of-mapping extent is not promoted")
  #if arch(arm64)
    let direct = largePageSize(.aarch64, kind: .aarch64Direct64GiB)
    checks.expect(
      direct != 0
        && !canPromoteLargePage(
          architecture: .aarch64, kind: .aarch64Direct64GiB, mappingBase: 0, mappingSize: direct,
          largeBase: 0, populatedBytes: direct, uniformPermissions: true),
      "the direct-map block form is never a transparent promotion")
  #endif
  checks.completeSegment(0)
}

// MARK: memory.tags

private func tags(_ checks: inout Observations) {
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
    "applications check tags asymmetrically")
  checks.expect(
    userTagCheckMode(mte: false, systemProcess: true, driver: true, developmentBuild: true) == nil,
    "without memory tagging there is no tag mode")

  let memory = SpaceMemory(objects: 4, pageCapacity: 2, pageSlots: 6)
  defer { memory.release() }
  let frameLength = Int(frameBytes(4096, tagged: true))
  let reclaim = ReclaimMemory(frameLength: frameLength)
  defer { reclaim.release() }
  guard let space = memory.space(), let object = space.create(kind: .anonymous, pages: 1),
    var pool = CompressedSegment(identity: 5, storage: reclaim.poolBytes, slots: reclaim.poolSlots),
    var table = PageMatchTable(reclaim.matches), let key = BootSwapKey(key: reclaim.key)
  else {
    checks.fail("the object space and its reclaim state are created")
    return
  }
  var ledger = SwapLedger(slots: reclaim.swapSlots)
  checks.expect(writePattern(space, object), "a page is written")
  let granules = 4096 / 16
  // A different tag on the first, an inner and the last granule.
  checks.expect(
    space.setMemoryTag(object, page: 0, granule: 0, tag: 5)
      && space.setMemoryTag(object, page: 0, granule: 100, tag: 11)
      && space.setMemoryTag(object, page: 0, granule: granules - 1, tag: 14),
    "three granules of the page are tagged")
  checks.expect(
    !space.setMemoryTag(object, page: 0, granule: granules, tag: 1)
      && !space.setMemoryTag(object, page: 1, granule: 0, tag: 1),
    "a granule outside the page or object is refused")
  func tagsIntact(_ handle: MemoryObjectHandle) -> Bool {
    space.memoryTag(handle, page: 0, granule: 0) == 5
      && space.memoryTag(handle, page: 0, granule: 100) == 11
      && space.memoryTag(handle, page: 0, granule: granules - 1) == 14
      && space.memoryTag(handle, page: 0, granule: 1) == 0
  }
  checks.expect(tagsIntact(object), "each granule reads back its own tag")
  checks.expect(
    space.compressPage(
      object, page: 0, tagged: true, scratch: reclaim.scratch, pool: &pool, table: &table),
    "the tagged page is compressed")
  checks.expect(
    space.decompressPage(object, page: 0, scratch: reclaim.scratch, pool: &pool),
    "the tagged page is decompressed")
  checks.expect(
    tagsIntact(object) && readsPattern(space, object),
    "tags and bytes survive compression together")
  checks.expect(
    space.compressPage(
      object, page: 0, tagged: true, scratch: reclaim.scratch, pool: &pool, table: &table),
    "the tagged page is compressed again")
  guard let clone = space.clone(object, compressedPool: &pool, swapLedger: &ledger) else {
    checks.fail("the object is cloned while compressed")
    return
  }
  let image = reclaim.image
  checks.expect(
    space.swapOutCompressedPage(
      object, page: 0, ledger: &ledger, key: key, pool: &pool, compressedScratch: reclaim.scratch,
      swapOutput: { _ in image }, nonceScratch: reclaim.nonce),
    "the tagged page is written to swap")
  checks.expect(
    space.swapInPage(
      object, page: 0, ledger: &ledger, key: key, swapInput: UnsafeRawBufferPointer(image),
      frameScratch: reclaim.scratch, compressedScratch: reclaim.second,
      nonceScratch: reclaim.nonce),
    "the tagged page is read back from swap")
  checks.expect(
    tagsIntact(object) && readsPattern(space, object), "tags and bytes survive swap together")
  checks.expect(
    space.swapInPage(
      clone, page: 0, ledger: &ledger, key: key, swapInput: UnsafeRawBufferPointer(image),
      frameScratch: reclaim.scratch, compressedScratch: reclaim.second,
      nonceScratch: reclaim.nonce),
    "the clone's page is read back from swap")
  checks.expect(
    tagsIntact(clone) && readsPattern(space, clone), "the clone's copy carries the same tags")
  checks.expect(
    space.setMemoryTag(clone, page: 0, granule: 0, tag: 9)
      && space.memoryTag(clone, page: 0, granule: 0) == 9
      && space.memoryTag(object, page: 0, granule: 0) == 5,
    "retagging the clone's page leaves the original's tag alone")
  checks.completeSegment(0)
}

// MARK: memory.sva

private func sharedVirtualAddressing(_ checks: inout Observations) {
  let memory = SpaceMemory(pageSize: nativePageSize)
  defer { memory.release() }
  let mappings = buffer(8, MappingRecord())
  let reservations = buffer(4, ReservationRecord())
  let bindings = buffer(2, SharedVirtualBinding())
  let userIndex = UnsafeMutablePointer<UserAddressSpaceIndex>.allocate(capacity: 1)
  userIndex.initialize(to: UserAddressSpaceIndex())
  let svaIndex = UnsafeMutablePointer<SharedVirtualAddressingIndex>.allocate(capacity: 1)
  svaIndex.initialize(to: SharedVirtualAddressingIndex())
  defer {
    svaIndex.deinitialize(count: 1)
    svaIndex.deallocate()
    userIndex.deinitialize(count: 1)
    userIndex.deallocate()
    release(bindings)
    release(reservations)
    release(mappings)
  }
  let page = UInt64(nativePageSize)
  let writable: UInt64 = 0x1_0000_0000
  let readOnly: UInt64 = 0x2_0000_0000
  guard let space = memory.space(),
    let user = UserAddressSpace(
      mappings: mappings, reservations: reservations, index: userIndex,
      architecture: architecture, userBits: 47),
    let object = space.create(kind: .anonymous, pages: 2),
    user.map(
      space: space, object: object, objectOffset: 0, size: page, fixedBase: nil,
      dynamicBase: writable, protection: .readWrite, writeRight: true, executeRight: false) != nil,
    user.map(
      space: space, object: object, objectOffset: page, size: page, fixedBase: nil,
      dynamicBase: readOnly, protection: .read, writeRight: false, executeRight: false) != nil
  else {
    checks.fail("a process address space with a writable and a read-only mapping is created")
    return
  }
  let table = SharedVirtualAddressingTable(bindings: bindings, index: svaIndex)
  func request(
    device: UInt64 = 1, pasid: UInt32 = 9, process: UInt64 = 77, address: UInt64,
    write: Bool = false, execute: Bool = false
  ) -> DevicePageRequest {
    DevicePageRequest(
      kind: .pageRequestInterface, device: device, pasid: pasid, process: process,
      address: address, write: write, execute: execute)
  }
  checks.expect(
    table.service(request(address: writable), space: user) == nil,
    "a device with no binding is served nothing")
  checks.expect(
    table.bind(device: 1, pasid: 0, process: 77) == nil,
    "the no-PASID name is never a process binding")
  guard let binding = table.bind(device: 1, pasid: 9, process: 77) else {
    checks.fail("a device is bound to the process's page tables")
    return
  }
  checks.expect(
    table.bind(device: 1, pasid: 9, process: 78) == nil,
    "a bound PASID cannot name a second process")
  let served = table.service(request(address: writable), space: user)
  checks.expect(
    served?.base == writable && served?.protection == .readWrite,
    "a device read is served with exactly the CPU mapping's permissions")
  checks.expect(
    table.service(request(address: writable, write: true), space: user) != nil,
    "a device write to a writable mapping is served")
  checks.expect(
    table.service(request(address: readOnly), space: user)?.protection == .read
      && table.service(request(address: readOnly, write: true), space: user) == nil,
    "a device write to a read-only mapping is refused as a CPU write would be")
  checks.expect(
    table.service(request(address: writable, execute: true), space: user) == nil,
    "a device execute request on data is refused")
  checks.expect(
    table.service(request(address: 0x3_0000_0000), space: user) == nil,
    "a device request for an unmapped address is refused")
  checks.expect(
    table.service(request(process: 78, address: writable), space: user) == nil,
    "a request naming another process is refused")
  checks.expect(
    table.service(request(pasid: 10, address: writable), space: user) == nil
      && table.service(request(device: 2, address: writable), space: user) == nil,
    "an unbound PASID or another device is refused")
  // Unbinding invalidates the device before the binding is gone, and a
  // failed invalidation keeps the binding.
  var invalidations = 0
  checks.expect(
    !table.unbind(binding, invalidateDevice: { _, _, _ in
      invalidations &+= 1
      return false
    }),
    "an unbind whose device invalidation fails is refused")
  checks.expect(
    table.service(request(address: writable), space: user) != nil,
    "the binding survives a refused unbind")
  var invalidated: UInt64 = 0
  checks.expect(
    table.unbind(binding, invalidateDevice: { device, pasid, _ in
      invalidations &+= 1
      invalidated = device &* 1000 &+ UInt64(pasid)
      return true
    }),
    "the binding is removed")
  checks.expect(
    invalidations == 2 && invalidated == 1009,
    "unbinding invalidated exactly the bound device and PASID")
  checks.expect(
    table.service(request(address: writable), space: user) == nil,
    "after unbinding the device is served nothing")
  checks.expect(
    !table.unbind(binding, invalidateDevice: { _, _, _ in true }),
    "a stale binding handle unbinds nothing")
  checks.completeSegment(0)
}

func memoryCases() -> [GuestCase] {
  [
    GuestCase("memory.cow") { context in
      measuredMemoryBehavior(&context, behavior: "copy-on-write") { checks in
        copyOnWrite(&checks)
        faultEntryCopyOnWrite(&checks)
      }
    },
    GuestCase("memory.file") { context in
      measuredMemoryBehavior(&context, behavior: "file-mappings") { checks in
        fileMappings(&checks)
        faultEntryFileMappings(&checks)
      }
    },
    GuestCase("memory.compression-swap") { context in
      measuredMemoryBehavior(&context, behavior: "compression-swap") { checks in
        compressionAndSwap(&checks)
        faultEntryCompressionAndSwap(&checks)
      }
    },
    GuestCase("memory.purge-jetsam") { context in
      measuredMemoryBehavior(&context, behavior: "purge-jetsam") { checks in
        purgeAndJetsam(&checks)
        faultEntryPurgeAndJetsam(&checks)
      }
    },
    GuestCase("memory.large-pages") { context in
      measuredMemoryBehavior(&context, behavior: "large-pages") { checks in
        largePages(&checks)
        faultEntryLargePages(&checks)
      }
    },
    GuestCase("memory.tags") { context in
      measuredMemoryBehavior(&context, behavior: "tags") { checks in
        tags(&checks)
        faultEntryTags(&checks)
      }
    },
    GuestCase("memory.sva") { context in
      measuredMemoryBehavior(&context, behavior: "shared-virtual-addressing") { checks in
        sharedVirtualAddressing(&checks)
        faultEntrySharedVirtualAddressing(&checks)
      }
    },
  ]
}
