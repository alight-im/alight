import TarwinMM
import Testing

private struct MockPagerPage {
  var frame: UnsafeMutableRawPointer
  var validBytes: Int
  var references = 0
  var writer = false
}

private struct MockPagerLease {
  var key: UInt64
  var writable: Bool
}

/// A small behavioral oracle for TrfsFilePager: one cached frame per file
/// page, distinct lease tokens, exclusive writable leases, dirty writeback,
/// and tail scrubbing when a writable lease is released.
private struct MockFilePager {
  var fileBytes: [UInt8]
  var pages: [UInt64: MockPagerPage] = [:]
  var leases: [UInt64: MockPagerLease] = [:]
  var nextToken: UInt64 = 1

  private func key(object: UInt64, offset: UInt64, pageSize: UInt64) -> UInt64 {
    object ^ ((offset / pageSize) << 32)
  }

  mutating func pin(
    object: UInt64, offset: UInt64, validBytes: UInt64, pageSize: UInt64, write: Bool
  ) -> FilePageLease {
    guard object == 7, pageSize == 4096, offset % pageSize == 0,
      validBytes <= pageSize, offset + validBytes <= UInt64(fileBytes.count)
    else { return FilePageLease(token: 0, physical: 0) }
    let key = key(object: object, offset: offset, pageSize: pageSize)
    if pages[key] == nil {
      let frame = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
      frame.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
      let first = Int(offset)
      fileBytes.withUnsafeBufferPointer { bytes in
        frame.copyMemory(from: bytes.baseAddress!.advanced(by: first), byteCount: Int(validBytes))
      }
      pages[key] = MockPagerPage(frame: frame, validBytes: Int(validBytes))
    }
    guard var page = pages[key], !page.writer, (!write || page.references == 0)
    else { return FilePageLease(token: 0, physical: 0) }
    page.references += 1
    page.writer = write
    pages[key] = page
    let token = nextToken
    nextToken += 1
    leases[token] = MockPagerLease(key: key, writable: write)
    return FilePageLease(token: token, physical: UInt64(UInt(bitPattern: page.frame)))
  }

  mutating func upgrade(_ token: UInt64) -> FilePageLease {
    guard let lease = leases[token], var page = pages[lease.key], !lease.writable,
      page.references == 1, !page.writer
    else { return FilePageLease(token: 0, physical: 0) }
    leases[token] = MockPagerLease(key: lease.key, writable: true)
    page.writer = true
    pages[lease.key] = page
    return FilePageLease(token: token, physical: UInt64(UInt(bitPattern: page.frame)))
  }

  mutating func unpin(_ token: UInt64, _ dirty: Bool) {
    guard let lease = leases.removeValue(forKey: token), var page = pages[lease.key] else {
      return
    }
    if dirty {
      let first = Int((lease.key >> 32)) * 4096
      for index in 0..<page.validBytes {
        fileBytes[first + index] = page.frame.load(fromByteOffset: index, as: UInt8.self)
      }
    }
    if lease.writable {
      for index in page.validBytes..<4096 {
        page.frame.storeBytes(of: UInt8(0), toByteOffset: index, as: UInt8.self)
      }
      page.writer = false
    }
    page.references -= 1
    pages[lease.key] = page
  }

  mutating func deallocateFrames() {
    for page in pages.values { page.frame.deallocate() }
    pages.removeAll()
  }
}

private func withFileMemorySpace(
  objectCount: Int = 5, pageCapacity: Int = 2, pageSlots: Int = 5,
  _ body: (borrowing MemoryObjectSpace) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pages = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pages.withUnsafeMutableBufferPointer { pageBuffer in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pageBuffer, bytes: bytes,
          pageCapacity: pageCapacity, pageSize: 4096)
        else {
          Issue.record("memory object space setup")
          return
        }
        body(space)
      }
    }
  }
}

@Test func fileBackedObjectsUsePagerLeasesAndPrivateCopyOnWrite() {
  withFileMemorySpace { space in
    var pager = MockFilePager(fileBytes: [UInt8](repeating: 0, count: 5000))
    pager.fileBytes[0] = 65
    pager.fileBytes[1] = 66
    pager.fileBytes[4999] = 90
    defer { pager.deallocateFrames() }
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(
        object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }

    guard let file = space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 5000) else {
      Issue.record("file object creation")
      return
    }
    #expect(space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 4096) == nil)
    let resizedFile = space.resize(file, pages: 1)
    #expect(!resizedFile)
    #expect(space.faultBacking(file, page: 0) == .file)

    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    defer {
      keyMemory.deallocate()
      nonceMemory.deallocate()
      scratchMemory.deallocate()
      secondScratchMemory.deallocate()
    }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("swap key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 77, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4224)
          let swapImage = [UInt8](repeating: 0, count: 4096)

          // File holes never become demand-zero pages when the pager binding
          // is absent.
          let noPagerFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          #expect(noPagerFault == .exception)
          #expect(space.faultBacking(file, page: 0) == .file)

          // A read fault publishes only a read lease. Kernel writes are
          // refused until a write fault or backing-transparent write upgrades
          // through the pager's exclusive writable lease.
          let readFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(readFault == .mapReadOnly)
          var directByte: UInt8 = 67
          let readLeaseWrite = space.write(
            file, offset: 1, from: withUnsafeBytes(of: &directByte) { $0 })
          #expect(!readLeaseWrite)

          var writeByte: UInt8 = 67
          let upgradedWrite = withUnsafeBytes(of: &writeByte) { input in
            swapImage.withUnsafeBufferPointer { image in
              space.write(
                file, offset: 1, from: input, frameScratch: scratch,
                compressedPool: &pool, ledger: &ledger, key: swapKey,
                swapInput: { _ in UnsafeRawBufferPointer(image) },
                compressedScratch: secondScratch, nonceScratch: nonceScratch,
                pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
            }
          }
          #expect(upgradedWrite)
          let readbackMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 2)
          defer { readbackMemory.deallocate() }
          readbackMemory[0] = 0
          readbackMemory[1] = 0
          let readbackBuffer = UnsafeMutableRawBufferPointer(start: readbackMemory, count: 2)
          let readAfterWrite = swapImage.withUnsafeBufferPointer { image in
            space.read(
              file, offset: 0, into: readbackBuffer, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(readAfterWrite && readbackMemory[0] == 65 && readbackMemory[1] == 67)

          // The final partial page tail is cache-frame zero fill, not file
          // content invented by the memory manager.
          let tailFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 1, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(tailFault == .mapReadOnly)
          let tailMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 10)
          defer { tailMemory.deallocate() }
          for i in 0..<10 { tailMemory[i] = 0xff }
          let tailBuffer = UnsafeMutableRawBufferPointer(start: tailMemory, count: 10)
          let tailRead = swapImage.withUnsafeBufferPointer { image in
            space.read(
              file, offset: 4999, into: tailBuffer, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(tailRead && tailMemory[0] == 90)
          for i in 1..<10 { #expect(tailMemory[i] == 0) }

          // Release the leases back through the pager. Dirty bytes write
          // back once, making them visible to later private mappings.
          let decommittedFile = space.decommit(file, pageRange: 0..<2, unpinFilePage: unpin)
          #expect(decommittedFile)
          #expect(pager.fileBytes[1] == 67)

          // A clone of a file object is a private file mapping. Reads come
          // through the pager; writes copy the cache page into an anonymous
          // frame rather than dirtying the shared cache frame.
          guard let clone = space.clone(file) else {
            Issue.record("file clone")
            return
          }
          #expect(space.faultBacking(clone, page: 0) == .file)
          let cloneReadFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(cloneReadFault == .mapReadOnly)
          let cloneLeaseWrite = space.write(
            clone, offset: 1, from: withUnsafeBytes(of: &directByte) { $0 })
          #expect(!cloneLeaseWrite)
          let cloneWriteFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 0, writable: true, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(cloneWriteFault == .mapWritable)
          #expect(space.faultBacking(clone, page: 0) == .resident)

          var cloneByte: UInt8 = 68
          let privateWrite = withUnsafeBytes(of: &cloneByte) { input in
            swapImage.withUnsafeBufferPointer { image in
              space.write(
                clone, offset: 1, from: input, frameScratch: scratch,
                compressedPool: &pool, ledger: &ledger, key: swapKey,
                swapInput: { _ in UnsafeRawBufferPointer(image) },
                compressedScratch: secondScratch, nonceScratch: nonceScratch,
                pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
            }
          }
          #expect(privateWrite)

          let cloneMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 2)
          let parentMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 2)
          defer {
            cloneMemory.deallocate()
            parentMemory.deallocate()
          }
          let cloneBuffer = UnsafeMutableRawBufferPointer(start: cloneMemory, count: 2)
          let parentBuffer = UnsafeMutableRawBufferPointer(start: parentMemory, count: 2)
          let cloneRead = swapImage.withUnsafeBufferPointer { image in
            space.read(
              clone, offset: 0, into: cloneBuffer, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          let parentRead = swapImage.withUnsafeBufferPointer { image in
            space.read(
              file, offset: 0, into: parentBuffer, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(cloneRead && parentRead)
          #expect(cloneMemory[0] == 65 && cloneMemory[1] == 68)
          #expect(parentMemory[0] == 65 && parentMemory[1] == 67)
          #expect(pager.fileBytes[1] == 67)

          // Destroying the clone releases its private frame. Destroying the
          // file object releases any lease it still holds exactly once.
          let destroyedClone = space.destroy(clone)
          let destroyedFile = space.destroy(file, unpinFilePage: unpin)
          #expect(destroyedClone && destroyedFile)
        }
      }
    }
  }
}

@Test func volatileFileLeasesReclaimWithoutReportingFileDataLoss() {
  withFileMemorySpace { space in
    var pager = MockFilePager(fileBytes: [UInt8](repeating: 0, count: 8192))
    pager.fileBytes[0] = 65
    pager.fileBytes[4096] = 66
    defer { pager.deallocateFrames() }
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(
        object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }

    guard let file = space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 8192),
      let clone = space.clone(file)
    else {
      Issue.record("file object setup")
      return
    }

    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    let swapOutputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
    defer {
      keyMemory.deallocate()
      nonceMemory.deallocate()
      scratchMemory.deallocate()
      secondScratchMemory.deallocate()
      swapOutputMemory.deallocate()
    }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("swap key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 78, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4224)
          let swapImage = [UInt8](repeating: 0, count: 4096)
          // A shared file lease is reclaimable volatile memory, but releasing
          // it is not data loss: the file cache still owns the contents.
          let sharedReadFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(sharedReadFault == .mapReadOnly)
          #expect(space.markPurgeable(file, volatile: true) == true)
          #expect(space.volatileReclaimCandidate() == file)
          #expect(space.discardVolatile(file) == 0)
          var table = TestTable()
          let swapOutput = UnsafeMutableBufferPointer(start: swapOutputMemory, count: 4224)
          let blockedReclaim = space.reclaimStep(
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            device: .laptop, coldThreshold: 255,
            frameScratch: scratch, compressedScratch: secondScratch,
            swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          let pagerReclaim = space.reclaimStep(
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            device: .laptop, coldThreshold: 255,
            frameScratch: scratch, compressedScratch: secondScratch,
            swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table,
            unpinFilePage: unpin)
          #expect(blockedReclaim == .exhausted)
          #expect(pagerReclaim == .purgeVolatile)
          #expect(space.markPurgeable(file, volatile: false) == true)
          #expect(space.faultBacking(file, page: 0) == .file)

          // In a private file mapping, cache leases are reclaimable without
          // loss, but a private copy-on-write frame is volatile data. One
          // discard releases both states and the nonvolatile transition
          // reports only the private data loss.
          let cloneWriteFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 0, writable: true, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          let cloneReadFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 1, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(cloneWriteFault == .mapWritable)
          #expect(cloneReadFault == .mapReadOnly)
          #expect(space.markPurgeable(clone, volatile: true) == true)
          #expect(space.volatileReclaimCandidate() == clone)
          #expect(space.discardVolatile(clone, unpinFilePage: unpin) == 2)
          #expect(space.markPurgeable(clone, volatile: false) == false)
          #expect(space.faultBacking(clone, page: 0) == .file)
          #expect(space.faultBacking(clone, page: 1) == .file)

          let destroyedClone = space.destroy(clone, unpinFilePage: unpin)
          let destroyedFile = space.destroy(file, unpinFilePage: unpin)
          #expect(destroyedClone)
          #expect(destroyedFile)
        }
      }
    }
  }
}
