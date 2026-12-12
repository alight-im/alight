import TRFS
import TRFSKernel
import TarwinABI
import TarwinMM
import TarwinObject
import TarwinSyscall
import XCTest

/// Frames in host memory, counted.
final class HostFrames: FileFrames {
  var frames: [UInt64: UnsafeMutableRawBufferPointer] = [:]
  var next: UInt64 = 0x40_0000
  func acquire(_ bytes: UInt64) -> UInt64? {
    next += 0x1_0000
    let frame = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 4096)
    frame.initializeMemory(as: UInt8.self, repeating: 0xee)
    frames[next] = frame
    return next
  }
  func mapping(_ physical: UInt64) -> UnsafeMutableRawBufferPointer? { frames[physical] }
  func release(_ physical: UInt64, bytes: UInt64) {
    frames.removeValue(forKey: physical)?.deallocate()
  }
  deinit { for frame in frames.values { frame.deallocate() } }
}

/// The memory manager's side of file memory around a `CallHost`: the TRFS
/// pager over the kernel's page store, and mappings as faults make them.
final class Mapper {
  typealias Store = KernelFilePageStore<CallHost.Machine, HostFrames>
  let host: CallHost
  let frames = HostFrames()
  let state: UnsafeMutablePointer<TrfsPagerState<Store>>
  private let pages: UnsafeMutableBufferPointer<CachedFilePage>
  private let leases: UnsafeMutableBufferPointer<FileLeaseRecord>
  var pager: TrfsFilePager<Store>
  var flushes = 0
  var writebackWorks = true

  init(_ host: CallHost, pages count: Int = 16) {
    self.host = host
    pages = .allocate(capacity: count)
    pages.initialize(repeating: CachedFilePage())
    leases = .allocate(capacity: count * 2)
    leases.initialize(repeating: FileLeaseRecord())
    state = .allocate(capacity: 1)
    state.initialize(
      to: TrfsPagerState(
        store: Store(
          machine: CallHost.Machine(host: host), files: UnsafePointer(host.files),
          memory: UnsafePointer(host.memory), frames: frames),
        pages: pages, leases: leases))
    pager = TrfsFilePager(state: state)
    host.flushMemory = { [unowned self] id in
      self.flushes += 1
      guard self.writebackWorks else { return false }
      // The harness owns no translations, so a held writable lease is
      // already quiescent here exactly as a machine's lease is after it has
      // revoked write access and completed TLB invalidation.
      return self.pager.flushWriteProtected(object: id)
    }
  }
  deinit {
    host.flushMemory = nil
    _ = pager.shutdown()
    state.deinitialize(count: 1)
    state.deallocate()
    pages.deallocate()
    leases.deallocate()
  }

  func map(_ header: UnsafePointer<ObjectHeader>) -> FileMemory? {
    host.context().acquireFileMemory(header)
  }
  func unmap(_ memory: FileMemory) {
    host.context().releaseFileMemory(memory, pager: &pager)
  }
  /// The bytes of one page of a mapping, as a read fault shows them.
  func read(_ memory: FileMemory, page: UInt64) -> [UInt8]? {
    let lease = faultFilePage(
      &pager, object: memory.id, size: memory.size, offset: page * 4096, pageSize: 4096,
      write: false)
    guard lease.token != 0, let frame = frames.mapping(lease.physical) else { return nil }
    let bytes = [UInt8](frame)
    pager.unpinFilePage(lease.token, dirty: false)
    return bytes
  }
  /// Store `bytes` at `at` of one page through a write fault; the mapping is
  /// write-protected again when this returns.
  func write(_ memory: FileMemory, page: UInt64, at: Int, _ bytes: [UInt8]) -> Bool {
    let lease = faultFilePage(
      &pager, object: memory.id, size: memory.size, offset: page * 4096, pageSize: 4096,
      write: true)
    guard lease.token != 0, let frame = frames.mapping(lease.physical) else { return false }
    frame.baseAddress!.advanced(by: at).copyMemory(from: bytes, byteCount: bytes.count)
    pager.unpinFilePage(lease.token, dirty: true)
    return true
  }
  /// The same write-fault shape over a memory-call backing, whose object
  /// number is what a `MemoryCallMachine` is given rather than the TRFSKernel
  /// `FileMemory` value tests otherwise carry.
  func writeBacking(_ backing: MemoryFileBacking, page: UInt64, at: Int, _ bytes: [UInt8])
    -> Bool
  {
    let lease = faultFilePage(
      &pager, object: backing.object, size: backing.size, offset: page * 4096, pageSize: 4096,
      write: true)
    guard lease.token != 0, let frame = frames.mapping(lease.physical) else { return false }
    frame.baseAddress!.advanced(by: at).copyMemory(from: bytes, byteCount: bytes.count)
    pager.unpinFilePage(lease.token, dirty: true)
    return true
  }
}

final class FileMemoryTests: XCTestCase {
  private func words(_ values: [UInt64]) -> [UInt8] {
    values.flatMap { value in (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
  }
  private func file(_ c: inout Caller, _ name: String, mode: UInt64 = 3) -> UInt64 {
    let root = c.root()
    let at = c.put(name, at: 0)
    var node = c.submit(
      TarwinCall.nodeLookup, [root, at, UInt64(name.utf8.count), TarwinRights.same])
    if node.error != 0 {
      node = c.submit(
        TarwinCall.nodeCreate, [root, at, UInt64(name.utf8.count), 0, 0, KernelFileSpace.nodeMaximumRights])
    }
    XCTAssertEqual(node.error, 0)
    let opened = c.submit(TarwinCall.fileOpen, [node.result0, mode])
    XCTAssertEqual(opened.error, 0)
    return opened.result0
  }
  private func write(_ c: inout Caller, _ file: UInt64, _ bytes: [UInt8], at offset: UInt64)
    -> Completion
  {
    let data = c.put(bytes, at: 4096)
    let list = c.put(words([data, UInt64(bytes.count)]), at: 2048)
    return c.submit(TarwinCall.fileWrite, [file, offset, list, 1])
  }
  private func read(_ c: inout Caller, _ file: UInt64, _ count: Int, at offset: UInt64) -> [UInt8]
  {
    let list = c.put(words([c.address(4096), UInt64(count)]), at: 2048)
    let done = c.submit(TarwinCall.fileRead, [file, offset, list, 1])
    XCTAssertEqual(done.error, 0)
    return c.bytes(at: 4096, Int(done.result0))
  }
  private func pattern(_ seed: UInt8, _ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }
  }
  /// Read one byte straight from the volume, bypassing File reads and their
  /// mapped-state settling so writeback tests measure only the pager path.
  private func volumeByte(_ host: CallHost, _ c: inout Caller, _ handle: UInt64, at offset: Int)
    -> UInt8?
  {
    let header = c.header(of: handle)
    guard let view = host.files.pointee.view(header),
      let root = host.mounted!.volume.snapshot
    else { return nil }
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    guard let count = host.mounted!.volume.readPage(
      view.object, index: UInt64(offset / 4096), in: root, into: page),
      offset % 4096 < count
    else { return nil }
    return page[offset % 4096]
  }

  func testAMappingShowsTheFileAndItsTailIsZero() {
    let host = CallHost(userBytes: 1 << 17)
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = file(&c, "image")
    let contents = pattern(3, 9000)
    XCTAssertEqual(write(&c, handle, contents, at: 0).result0, 9000)
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertEqual(mapping.size, 9000)
    XCTAssertEqual(mapper.read(mapping, page: 0), Array(contents[0..<4096]))
    XCTAssertEqual(mapper.read(mapping, page: 1), Array(contents[4096..<8192]))
    XCTAssertEqual(
      mapper.read(mapping, page: 2), Array(contents[8192...]) + [UInt8](repeating: 0, count: 3288))
    XCTAssertNil(mapper.read(mapping, page: 3))
    mapper.unmap(mapping)
  }

  func testMemoryCallBackingSharesVersionIdentityAndReleaseWritesBack() {
    let host = CallHost()
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = file(&c, "backing")
    XCTAssertEqual(write(&c, handle, pattern(7, 8192), at: 0).error, 0)
    let header = c.header(of: handle)
    let first = host.context().acquireFileBacking(header)!
    let second = host.context().acquireFileBacking(header)!
    XCTAssertEqual(first, second)
    XCTAssertEqual(first.size, 8192)
    // The backing identity is exactly the version the TRFS mapping interface
    // acquires; sharing and retention are the same object-table discipline.
    let direct = mapper.map(header)!
    XCTAssertEqual(first.object, direct.id)
    XCTAssertEqual(first.size, direct.size)
    XCTAssertFalse(host.context().flushFileBacking(.max, pager: &mapper.pager))
    XCTAssertTrue(mapper.writeBacking(first, page: 1, at: 32, [0x5c]))
    XCTAssertTrue(host.context().flushFileBacking(first.object, pager: &mapper.pager))
    XCTAssertEqual(volumeByte(host, &c, handle, at: 4096 + 32), 0x5c)
    // A memory machine write-protects the translations but does not drop
    // their writable leases before flushing. The backing flush must store
    // those leases conservatively where the ordinary pager flush refuses.
    let active = faultFilePage(
      &mapper.pager, object: first.object, size: first.size, offset: 0, pageSize: 4096,
      write: true)
    XCTAssertNotEqual(active.token, 0)
    mapper.frames.mapping(active.physical)![100] = 0x93
    XCTAssertFalse(mapper.pager.flush(object: first.object))
    XCTAssertTrue(host.context().flushFileBacking(first.object, pager: &mapper.pager))
    XCTAssertEqual(volumeByte(host, &c, handle, at: 100), 0x93)
    mapper.pager.unpinFilePage(active.token, dirty: true)
    XCTAssertTrue(mapper.writeBacking(first, page: 0, at: 7, [0x71]))
    let wrongSize = MemoryFileBacking(object: first.object, size: first.size + 1)!
    XCTAssertFalse(host.context().releaseFileBacking(wrongSize, pager: &mapper.pager))
    XCTAssertTrue(host.context().releaseFileBacking(first, pager: &mapper.pager))
    XCTAssertEqual(volumeByte(host, &c, handle, at: 7), 0x71)
    XCTAssertTrue(host.context().releaseFileBacking(second, pager: &mapper.pager))
    mapper.unmap(direct)
  }

  func testAFileCallWhoseMappedWritebackFailsDoesNotRunStale() {
    let host = CallHost()
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = file(&c, "settled")
    XCTAssertEqual(write(&c, handle, pattern(5, 8192), at: 0).error, 0)
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertTrue(mapper.write(mapping, page: 0, at: 12, [0x77]))

    mapper.writebackWorks = false
    let readList = c.put(words([c.address(4096), 1]), at: 2048)
    let staleRead = c.submit(TarwinCall.fileRead, [handle, 12, readList, 1])
    XCTAssertEqual(staleRead.error, 70)
    XCTAssertEqual(staleRead.result0, 0)
    XCTAssertEqual(write(&c, handle, [0x31], at: 4096).error, 70)
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [handle, 4096]).error, 70)

    mapper.writebackWorks = true
    XCTAssertEqual(read(&c, handle, 1, at: 12), [0x77])
    XCTAssertEqual(write(&c, handle, [0x31], at: 4096).error, 0)
    XCTAssertEqual(read(&c, handle, 1, at: 4096), [0x31])
    mapper.unmap(mapping)
  }

  func testMappingsOfAnUnchangedFileShareOneVersionAndItsCachedPages() {
    let host = CallHost()
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = file(&c, "shared")
    XCTAssertEqual(write(&c, handle, pattern(1, 8192), at: 0).error, 0)
    let first = mapper.map(c.header(of: handle))!
    let second = mapper.map(c.header(of: handle))!
    XCTAssertEqual(first, second)
    XCTAssertEqual(mapper.read(first, page: 1), pattern(1, 8192).suffix(4096))
    mapper.unmap(first)
    mapper.unmap(second)
    // The version outlives its mappings: a later mapping finds the page.
    let frames = mapper.frames.frames.count
    let reads = host.diskReads
    let third = mapper.map(c.header(of: handle))!
    XCTAssertEqual(third, first)
    let afterMap = host.diskReads
    XCTAssertEqual(mapper.read(third, page: 1), pattern(1, 8192).suffix(4096))
    XCTAssertEqual(host.diskReads, afterMap)
    XCTAssertGreaterThanOrEqual(afterMap, reads)
    XCTAssertEqual(mapper.frames.frames.count, frames)
    mapper.unmap(third)
  }

  func testAFileCallEndsTheVersionForNewMappingsAndOldOnesKeepTheirContents() {
    let host = CallHost()
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = file(&c, "versions")
    XCTAssertEqual(write(&c, handle, pattern(1, 4096), at: 0).error, 0)
    let old = mapper.map(c.header(of: handle))!
    XCTAssertEqual(mapper.read(old, page: 0), pattern(1, 4096))
    XCTAssertEqual(write(&c, handle, pattern(9, 6000), at: 0).error, 0)
    let new = mapper.map(c.header(of: handle))!
    XCTAssertNotEqual(new.id, old.id)
    XCTAssertEqual(new.size, 6000)
    XCTAssertEqual(mapper.read(new, page: 0), Array(pattern(9, 6000)[0..<4096]))
    // The old mapping is a mapping of what the file was, cached or not.
    XCTAssertEqual(mapper.read(old, page: 0), pattern(1, 4096))
    XCTAssertEqual(old.size, 4096)
    mapper.unmap(old)
    // Its identity names nothing once it is unmapped.
    XCTAssertNil(mapper.read(old, page: 0))
    XCTAssertEqual(mapper.read(new, page: 1)?.prefix(1904), pattern(9, 6000).suffix(1904))
    mapper.unmap(new)
    // An unmapped version of a file that then changes is dropped at once.
    let live = host.memory.pointee.liveCount
    XCTAssertEqual(write(&c, handle, [1], at: 0).error, 0)
    XCTAssertEqual(host.memory.pointee.liveCount, live - 1)
  }

  func testWhatAMappingWritesReachesTheFileAndFileCallsSeeIt() {
    let host = CallHost()
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = file(&c, "written")
    XCTAssertEqual(write(&c, handle, pattern(1, 10_000), at: 0).error, 0)
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertTrue(mapper.write(mapping, page: 1, at: 10, [0xaa, 0xbb, 0xcc]))
    XCTAssertTrue(mapper.write(mapping, page: 2, at: 0, [0x11]))
    // A read through the File sees what the mapping holds.
    var expected = pattern(1, 10_000)
    expected.replaceSubrange(4106..<4109, with: [0xaa, 0xbb, 0xcc])
    expected[8192] = 0x11
    XCTAssertEqual(read(&c, handle, 10_000, at: 0), expected)
    XCTAssertGreaterThan(mapper.flushes, 0)
    // Bytes stored past the end of the file in its last page never reach it.
    XCTAssertTrue(mapper.write(mapping, page: 2, at: 4000, [0x77]))
    XCTAssertEqual(read(&c, handle, 20_000, at: 0), expected)
    // The page is the same one after the cache gave it up and read it again.
    mapper.unmap(mapping)
    let again = mapper.map(c.header(of: handle))!
    XCTAssertEqual(mapper.read(again, page: 1), Array(expected[4096..<8192]))
    mapper.unmap(again)
  }

  func testAReadOnlyFileGivesMappingsThatCannotWrite() {
    let host = CallHost()
    var c = Caller(host)
    let mapper = Mapper(host)
    let writer = file(&c, "readonly")
    XCTAssertEqual(write(&c, writer, pattern(4, 4096), at: 0).error, 0)
    let reader = file(&c, "readonly", mode: 1)
    let mapping = mapper.map(c.header(of: reader))!
    XCTAssertFalse(mapper.write(mapping, page: 0, at: 0, [1]))
    XCTAssertEqual(mapper.read(mapping, page: 0), pattern(4, 4096))
    mapper.unmap(mapping)
  }

  func testAWriteMappingKeepsWritingBackAfterAFileCallChangedTheFile() {
    let host = CallHost()
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = file(&c, "both")
    XCTAssertEqual(write(&c, handle, pattern(1, 8192), at: 0).error, 0)
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertTrue(mapper.write(mapping, page: 0, at: 0, [0xa1]))
    // The file call lands on top of what the mapping had written.
    XCTAssertEqual(write(&c, handle, [0xb2, 0xb3], at: 1).error, 0)
    XCTAssertEqual(read(&c, handle, 3, at: 0), [0xa1, 0xb2, 0xb3])
    // The file grows; the mapping keeps its size and still writes back.
    XCTAssertEqual(write(&c, handle, pattern(5, 4096), at: 8192).error, 0)
    XCTAssertTrue(mapper.write(mapping, page: 1, at: 4095, [0xc4]))
    XCTAssertEqual(read(&c, handle, 1, at: 8191), [0xc4])
    XCTAssertEqual(read(&c, handle, 4096, at: 8192), pattern(5, 4096))
    mapper.unmap(mapping)
    XCTAssertEqual(read(&c, handle, 1, at: 8191), [0xc4])
  }

  func testSyncWritesMappedChangesIncludingWriteProtectedLeases() {
    let host = CallHost()
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = file(&c, "synced")
    XCTAssertEqual(write(&c, handle, pattern(1, 4096), at: 0).error, 0)
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertTrue(mapper.write(mapping, page: 0, at: 5, [0x5a]))
    let before = host.diskWrites
    XCTAssertEqual(c.submit(TarwinCall.fileSync, [handle, 0]).error, 0)
    XCTAssertGreaterThan(host.diskWrites, before)
    // A live writable lease is not a writeback failure once the machine has
    // write-protected its translations. The harness owns no translations, so
    // the held lease is already quiescent; the file call stores it
    // conservatively without breaking the lease.
    let lease = faultFilePage(
      &mapper.pager, object: mapping.id, size: mapping.size, offset: 0, pageSize: 4096,
      write: true)
    XCTAssertNotEqual(lease.token, 0)
    mapper.pager.unpinFilePage(lease.token, dirty: true)
    let held = faultFilePage(
      &mapper.pager, object: mapping.id, size: mapping.size, offset: 0, pageSize: 4096,
      write: true)
    XCTAssertNotEqual(held.token, 0)
    XCTAssertEqual(c.submit(TarwinCall.fileSync, [handle, 0]).error, 0)
    mapper.pager.unpinFilePage(held.token, dirty: true)
    XCTAssertEqual(c.submit(TarwinCall.fileSync, [handle, 0]).error, 0)
    mapper.unmap(mapping)
  }

  func testAFileIsNotCutBelowAMappingAndMayGrowUnderOne() {
    let host = CallHost()
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = file(&c, "cut")
    XCTAssertEqual(write(&c, handle, pattern(1, 10_000), at: 0).error, 0)
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [handle, 4096]).error, 22)
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [handle, 20_000]).error, 0)
    XCTAssertEqual(mapper.read(mapping, page: 2)?.prefix(1808), pattern(1, 10_000).suffix(1808))
    // A mapping of the grown file is another version; the first still pins
    // its own size only.
    let grown = mapper.map(c.header(of: handle))!
    XCTAssertEqual(grown.size, 20_000)
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [handle, 12_000]).error, 22)
    mapper.unmap(grown)
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [handle, 12_000]).error, 0)
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [handle, 9_999]).error, 22)
    mapper.unmap(mapping)
    XCTAssertEqual(c.submit(TarwinCall.fileResize, [handle, 100]).error, 0)
  }

  func testATableOfMappedVersionsRefusesMoreAndUnmappedOnesGiveWay() {
    let host = CallHost(objects: 64, handles: 64, versions: 4)
    var c = Caller(host)
    let mapper = Mapper(host)
    var mappings: [FileMemory] = []
    var handles: [UInt64] = []
    for index in 0..<5 {
      let handle = file(&c, "f\(index)")
      XCTAssertEqual(write(&c, handle, pattern(UInt8(index), 100), at: 0).error, 0)
      handles.append(handle)
    }
    for index in 0..<4 { mappings.append(mapper.map(c.header(of: handles[index]))!) }
    XCTAssertNil(mapper.map(c.header(of: handles[4])))
    mapper.unmap(mappings[1])
    mapper.unmap(mappings[2])
    // The version unmapped longest gives its record up, and no identity is
    // ever used twice.
    let fifth = mapper.map(c.header(of: handles[4]))!
    XCTAssertFalse(mappings.contains(fifth))
    XCTAssertEqual(mapper.map(c.header(of: handles[2])), mappings[2])
    XCTAssertNil(mapper.map(c.header(of: handles[1])))
    XCTAssertEqual(mapper.read(fifth, page: 0)?.prefix(100), pattern(4, 100)[...])
    XCTAssertNil(mapper.read(mappings[1], page: 0))
  }

  func testAMappingOfAnUnmountedVolumeFaultsAndNothingNewIsMapped() {
    let host = CallHost()
    var c = Caller(host)
    let mapper = Mapper(host)
    let handle = file(&c, "gone")
    XCTAssertEqual(write(&c, handle, pattern(1, 8192), at: 0).error, 0)
    let mapping = mapper.map(c.header(of: handle))!
    XCTAssertNotNil(mapper.read(mapping, page: 0))
    let mounted = host.mounted.take()
    XCTAssertNil(mapper.read(mapping, page: 1))
    XCTAssertNil(mapper.map(c.header(of: handle)))
    XCTAssertEqual(mapper.frames.frames.count, 1)
    host.mounted = consume mounted
    mapper.unmap(mapping)
  }
}
