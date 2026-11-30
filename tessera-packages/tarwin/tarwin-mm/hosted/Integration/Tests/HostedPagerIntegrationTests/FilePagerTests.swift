import TRFS
import Testing

private final class PagerStoreBox {
  var fileBytes: [UInt8]
  var frames: [UInt64: UnsafeMutableRawPointer] = [:]
  var faultAllowed = true

  init(fileBytes: [UInt8]) { self.fileBytes = fileBytes }

  func releaseAll() {
    for (address, frame) in frames {
      frame.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
      frame.deallocate()
      frames.removeValue(forKey: address)
    }
  }
}

private struct PagerTestStore: TrfsPageStore {
  let box: PagerStoreBox

  mutating func mayFault(object: UInt64, write: Bool) -> Bool {
    object != 0 && box.faultAllowed
  }

  mutating func acquireFrame(bytes: UInt64) -> UInt64? {
    guard bytes == 4096 else { return nil }
    let frame = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    frame.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
    let address = UInt64(UInt(bitPattern: frame))
    box.frames[address] = frame
    return address
  }

  mutating func load(object: UInt64, offset: UInt64, valid: UInt64, into frame: UInt64) -> Bool {
    guard let pointer = box.frames[frame], offset <= UInt64(box.fileBytes.count),
      valid <= UInt64(box.fileBytes.count) - offset, valid <= 4096
    else { return false }
    box.fileBytes.withUnsafeBufferPointer { bytes in
      pointer.copyMemory(from: bytes.baseAddress!.advanced(by: Int(offset)), byteCount: Int(valid))
    }
    return true
  }

  mutating func clear(frame: UInt64, from: UInt64, to: UInt64) {
    guard let pointer = box.frames[frame], from <= to, to <= 4096 else { return }
    pointer.advanced(by: Int(from)).initializeMemory(
      as: UInt8.self, repeating: 0, count: Int(to - from))
  }

  mutating func store(object: UInt64, offset: UInt64, valid: UInt64, from frame: UInt64) -> Bool {
    guard let pointer = box.frames[frame], offset <= UInt64(box.fileBytes.count),
      valid <= UInt64(box.fileBytes.count) - offset, valid <= 4096
    else { return false }
    for index in 0..<Int(valid) {
      box.fileBytes[Int(offset) + index] = pointer.load(fromByteOffset: index, as: UInt8.self)
    }
    return true
  }

  mutating func releaseFrame(_ frame: UInt64, bytes: UInt64) {
    guard bytes == 4096, let pointer = box.frames.removeValue(forKey: frame) else { return }
    pointer.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
    pointer.deallocate()
  }
}

private func withPager<R>(
  fileBytes: [UInt8], pages: Int = 2, leases: Int = 4,
  _ body: (inout TrfsFilePager<PagerTestStore>, PagerStoreBox) throws -> R
) rethrows -> R {
  let box = PagerStoreBox(fileBytes: fileBytes)
  let pageStorage = UnsafeMutableBufferPointer<CachedFilePage>.allocate(capacity: pages)
  let leaseStorage = UnsafeMutableBufferPointer<FileLeaseRecord>.allocate(capacity: leases)
  pageStorage.initialize(repeating: CachedFilePage())
  leaseStorage.initialize(repeating: FileLeaseRecord())
  let state = UnsafeMutablePointer<TrfsPagerState<PagerTestStore>>.allocate(capacity: 1)
  state.initialize(to: TrfsPagerState(
    store: PagerTestStore(box: box), pages: pageStorage, leases: leaseStorage))
  var pager = TrfsFilePager(state: state)
  defer {
    box.releaseAll()
    state.deinitialize(count: 1)
    state.deallocate()
    leaseStorage.deinitialize()
    leaseStorage.deallocate()
    pageStorage.deinitialize()
    pageStorage.deallocate()
  }
  return try body(&pager, box)
}

@Test func filePagerLeaseUpgradeDirtyWritebackAndShutdown() throws {
  var fileBytes = [UInt8](repeating: 0, count: 8192)
  fileBytes[0] = 0x41
  fileBytes[4096] = 0x42
  try withPager(fileBytes: fileBytes) { pager, box in
    let first = pager.pinFilePage(7, offset: 0, validBytes: 4096, pageSize: 4096, write: false)
    try #require(first.token != 0)
    try #require(first.physical % 4096 == 0)
    let frame = try #require(box.frames[first.physical])
    #expect(frame.load(as: UInt8.self) == 0x41)

    // Shared read leases may coexist, but upgrade is atomic and exclusive:
    // the same token/frame becomes the writer only after the other read lease
    // is gone.
    let second = pager.pinFilePage(7, offset: 0, validBytes: 4096, pageSize: 4096, write: false)
    #expect(second.token != 0 && second.token != first.token && second.physical == first.physical)
    #expect(pager.upgradeFilePage(first.token).token == 0)
    pager.unpinFilePage(second.token, dirty: false)
    let upgraded = pager.upgradeFilePage(first.token)
    #expect(upgraded.token == first.token && upgraded.physical == first.physical)

    frame.storeBytes(of: UInt8(0x63), toByteOffset: 2, as: UInt8.self)
    pager.unpinFilePage(first.token, dirty: true)
    let reread = pager.pinFilePage(7, offset: 0, validBytes: 4096, pageSize: 4096, write: false)
    #expect(reread.physical == first.physical)
    #expect(frame.load(fromByteOffset: 2, as: UInt8.self) == 0x63)
    pager.unpinFilePage(reread.token, dirty: false)

    #expect(box.fileBytes[2] == 0)
    let flushed = pager.flush(object: 7)
    #expect(flushed)
    #expect(box.fileBytes[2] == 0x63)
    #expect(box.fileBytes[0] == 0x41)
    let shutdown = pager.shutdown()
    #expect(shutdown)
    #expect(box.frames.isEmpty)
  }
}

@Test func filePagerEvictsOnlyCleanUnreferencedPages() throws {
  var fileBytes = [UInt8](repeating: 0, count: 8192)
  fileBytes[0] = 0x51
  fileBytes[4096] = 0x52
  try withPager(fileBytes: fileBytes, pages: 1, leases: 4) { pager, box in
    let first = pager.pinFilePage(7, offset: 0, validBytes: 4096, pageSize: 4096, write: true)
    try #require(first.token != 0)
    let frame = try #require(box.frames[first.physical])
    frame.storeBytes(of: UInt8(0x77), toByteOffset: 1, as: UInt8.self)
    pager.unpinFilePage(first.token, dirty: true)

    // The sole cache slot is dirty, so it cannot be discarded underneath a
    // different object. Flushing makes it clean and evictable.
    let dirtyEviction = pager.pinFilePage(8, offset: 0, validBytes: 4096, pageSize: 4096, write: false)
    #expect(dirtyEviction.token == 0)
    let flushedDirty = pager.flush(object: 7)
    #expect(flushedDirty)
    let evicting = pager.pinFilePage(8, offset: 4096, validBytes: 4096, pageSize: 4096, write: false)
    try #require(evicting.token != 0)
    #expect(box.fileBytes[1] == 0x77)
    let evictedFrame = try #require(box.frames[evicting.physical])
    #expect(evictedFrame.load(as: UInt8.self) == 0x52)
    pager.unpinFilePage(evicting.token, dirty: false)
    let finalShutdown = pager.shutdown()
    #expect(finalShutdown)
    #expect(box.frames.isEmpty)
  }
}
