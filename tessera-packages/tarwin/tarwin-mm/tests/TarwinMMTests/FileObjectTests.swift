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
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pages.withUnsafeMutableBufferPointer { pageBuffer in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pageBuffer, bytes: bytes,
          index: &memoryIndex, pageCapacity: pageCapacity, pageSize: 4096)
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
          let missingCommit = space.commit(file, pageRange: 0..<1)
          #expect(!missingCommit && space.faultBacking(file, page: 0) == .file)
          let pagerCommit = swapImage.withUnsafeBufferPointer { image in
            space.commit(
              file, pageRange: 0..<1, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(pagerCommit && space.faultBacking(file, page: 0) == .resident)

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
          let residentCommit = space.commit(file, pageRange: 0..<1)
          let mixedCommit = space.commit(file, pageRange: 0..<2)
          #expect(residentCommit && !mixedCommit)
          #expect(space.faultBacking(file, page: 0) == .resident)
          #expect(space.faultBacking(file, page: 1) == .file)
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
          let fullyResidentCommit = space.commit(file, pageRange: 0..<2)
          #expect(fullyResidentCommit)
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
          guard let fileWindow = space.sliceShared(file, offset: 1, count: 1),
            let fileSnapshot = space.sliceCopyOnWrite(fileWindow, offset: 0, count: 1),
            let nestedSnapshot = space.clone(fileSnapshot)
          else {
            Issue.record("partial file snapshots")
            return
          }
          var snapshotBytes = [UInt8](repeating: 0xff, count: 2)
          let windowRead = snapshotBytes.withUnsafeMutableBytes { output in
            swapImage.withUnsafeBufferPointer { image in
              space.read(
                fileSnapshot, offset: 903, into: output, frameScratch: scratch,
                compressedPool: &pool, ledger: &ledger, key: swapKey,
                swapInput: { _ in UnsafeRawBufferPointer(image) },
                compressedScratch: secondScratch, nonceScratch: nonceScratch,
                pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
            }
          }
          #expect(windowRead && snapshotBytes == [90, 0])
          var nestedBytes = [UInt8](repeating: 0xff, count: 2)
          let nestedRead = nestedBytes.withUnsafeMutableBytes { output in
            swapImage.withUnsafeBufferPointer { image in
              space.read(
                nestedSnapshot, offset: 903, into: output, frameScratch: scratch,
                compressedPool: &pool, ledger: &ledger, key: swapKey,
                swapInput: { _ in UnsafeRawBufferPointer(image) },
                compressedScratch: secondScratch, nonceScratch: nonceScratch,
                pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
            }
          }
          #expect(nestedRead && nestedBytes == [90, 0])
          var changedTail: UInt8 = 0x24
          let nestedWrite = withUnsafeBytes(of: &changedTail) { input in
            swapImage.withUnsafeBufferPointer { image in
              space.write(
                nestedSnapshot, offset: 903, from: input, frameScratch: scratch,
                compressedPool: &pool, ledger: &ledger, key: swapKey,
                swapInput: { _ in UnsafeRawBufferPointer(image) },
                compressedScratch: secondScratch, nonceScratch: nonceScratch,
                pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
            }
          }
          let fileSnapshotRead = snapshotBytes.withUnsafeMutableBytes {
            space.read(fileSnapshot, offset: 903, into: $0)
          }
          let nestedAfterWrite = nestedBytes.withUnsafeMutableBytes {
            space.read(nestedSnapshot, offset: 903, into: $0)
          }
          let destroyedNested = space.destroy(nestedSnapshot, unpinFilePage: unpin)
          let destroyedFileSnapshot = space.destroy(fileSnapshot, unpinFilePage: unpin)
          let destroyedFileWindow = space.destroy(fileWindow)
          #expect(nestedWrite && fileSnapshotRead && snapshotBytes == [90, 0])
          #expect(nestedAfterWrite && nestedBytes == [0x24, 0])
          #expect(pager.fileBytes[4999] == 90)
          #expect(destroyedNested && destroyedFileSnapshot && destroyedFileWindow)
          for i in 1..<10 { #expect(tailMemory[i] == 0) }

          // Releasing a shared file lease is not decommit: it leaves file
          // contents intact and cannot satisfy the zero-after-decommit contract.
          let decommittedFile = space.decommit(file, pageRange: 0..<2, unpinFilePage: unpin)
          #expect(!decommittedFile)
          #expect(space.markPurgeable(file, volatile: true) == true)
          #expect(space.discardVolatile(file, unpinFilePage: unpin) == 2)
          #expect(space.markPurgeable(file, volatile: false) == true)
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
          let cloneLeaseCommitted = space.commit(clone, pageRange: 0..<1)
          #expect(cloneLeaseCommitted)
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
          let cloneCopyCommitted = space.commit(clone, pageRange: 0..<1)
          let cloneMixedCommit = space.commit(clone, pageRange: 0..<2)
          #expect(cloneCopyCommitted && !cloneMixedCommit)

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

          guard let window = space.sliceShared(clone, offset: 0, count: 1),
            let snapshot = space.clone(clone)
          else {
            Issue.record("private file aliases")
            return
          }
          let clonePageOneFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 1, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          let decommitted = space.decommit(window, pageRange: 0..<1)
          let pagerlessDecommit = space.decommit(clone, pageRange: 1..<2)
          let decommittedLease = space.decommit(clone, pageRange: 1..<2, unpinFilePage: unpin)
          #expect(clonePageOneFault == .mapReadOnly)
          #expect(decommitted && !pagerlessDecommit && decommittedLease)
          #expect(space.faultBacking(clone, page: 0) == .demandZero)
          #expect(space.faultBacking(clone, page: 1) == .demandZero)
          let zeroRead = space.read(clone, offset: 0, into: cloneBuffer)
          let snapshotRead = space.read(snapshot, offset: 0, into: parentBuffer)
          #expect(zeroRead && snapshotRead)
          #expect(cloneMemory[0] == 0 && cloneMemory[1] == 0)
          #expect(parentMemory[0] == 65 && parentMemory[1] == 68)
          guard let zeroSnapshot = space.clone(clone) else {
            Issue.record("decommitted snapshot")
            return
          }
          let zeroFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 1, writable: true, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          var changed: UInt8 = 91
          let zeroWrite = withUnsafeBytes(of: &changed) {
            space.write(clone, offset: 4096, from: $0)
          }
          let snapshotZeroRead = space.read(zeroSnapshot, offset: 4096, into: cloneBuffer)
          #expect(zeroFault == .mapWritable && zeroWrite && snapshotZeroRead)
          #expect(cloneMemory[0] == 0 && cloneMemory[1] == 0)
          let reDecommitted = space.decommit(clone, pageRange: 1..<2)
          #expect(reDecommitted)
          let recommitted = space.commit(clone, pageRange: 0..<2)
          let recommittedRead = space.read(clone, offset: 4096, into: cloneBuffer)
          #expect(recommitted && recommittedRead)
          #expect(cloneMemory[0] == 0 && cloneMemory[1] == 0)
          #expect(pager.fileBytes[1] == 67)
          let destroyedWindow = space.destroy(window)
          let destroyedSnapshot = space.destroy(snapshot)
          let destroyedZeroSnapshot = space.destroy(zeroSnapshot)
          #expect(destroyedWindow && destroyedSnapshot && destroyedZeroSnapshot)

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

@Test func sharedFileDecommitUsesExclusivePagerLeasesAndZerosTheFile() {
  withFileMemorySpace { space in
    var pager = MockFilePager(fileBytes: [UInt8](repeating: 0x37, count: 8192))
    defer { pager.deallocateFrames() }
    var denySecondPage = true
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      if denySecondPage && offset == 4096 {
        return FilePageLease(token: 0, physical: 0)
      }
      return pager.pin(
        object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }
    guard let file = space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 8192),
      let window = space.sliceShared(file, offset: 1, count: 1)
    else {
      Issue.record("file object and shared window")
      return
    }
    let sealed = space.seal(window)
    let sealBlocked = space.decommit(
      file, pageRange: 0..<2, pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
    let windowDestroyed = space.destroy(window)
    #expect(sealed && !sealBlocked && windowDestroyed && pager.leases.isEmpty)

    let failed = space.decommit(
      file, pageRange: 0..<2, pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
    #expect(!failed && pager.leases.count == 1)
    #expect(pager.fileBytes[0] == 0x37 && pager.fileBytes[4096] == 0x37)
    denySecondPage = false
    let first = space.decommit(
      file, pageRange: 0..<1, pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
    #expect(first && pager.fileBytes[0] == 0 && pager.fileBytes[4096] == 0x37)
    let second = space.decommit(
      file, pageRange: 1..<2, pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
    #expect(second && pager.fileBytes.allSatisfy { $0 == 0 })
    #expect(pager.leases.isEmpty)
    let destroyed = space.destroy(file)
    #expect(destroyed)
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
          guard let window = space.sliceShared(file, offset: 0, count: 1),
            let secondWindow = space.sliceShared(file, offset: 0, count: 1)
          else {
            Issue.record("shared window")
            return
          }
          let windowPinned = swapImage.withUnsafeBufferPointer { image in
            space.pin(
              window, pageRange: 0..<1, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          let secondWindowPinned = swapImage.withUnsafeBufferPointer { image in
            space.pin(
              secondWindow, pageRange: 0..<1, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          let pinnedDiscard = space.discardVolatile(file, unpinFilePage: unpin)
          let retainedLeaseCount = pager.leases.count
          let firstWindowUnpinned = space.unpin(window, pageRange: 0..<1)
          // The backing lease remains DMA-visible through the second slice:
          // reverse pin ownership is a count of independent view pins, not a
          // boolean cleared by the first unpin.
          let stillPinnedDiscard = space.discardVolatile(file, unpinFilePage: unpin)
          let leaseCountAfterFirstUnpin = pager.leases.count
          let windowUnpinned = space.unpin(secondWindow, pageRange: 0..<1)
          let windowDestroyed = space.destroy(window)
          let secondWindowDestroyed = space.destroy(secondWindow)
          #expect(windowPinned && secondWindowPinned && pinnedDiscard == 0 && retainedLeaseCount == 1)
          #expect(firstWindowUnpinned && stillPinnedDiscard == 0 && leaseCountAfterFirstUnpin == 1)
          #expect(windowUnpinned && windowDestroyed && secondWindowDestroyed)
          #expect(space.volatileReclaimCandidate() == file)
          #expect(space.discardVolatile(file) == 0)
          var table = TestTable()
          let swapOutput = UnsafeMutableBufferPointer(start: swapOutputMemory, count: 4224)
          let blockedReclaim = space.reclaimStep(
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            device: .laptop, coldThreshold: 255,
            frameScratch: scratch, compressedScratch: secondScratch,
            swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          guard let anonymous = space.create(kind: .anonymous, pages: 1) else {
            Issue.record("anonymous reclaim candidate")
            return
          }
          let byte = [UInt8](repeating: 0x42, count: 1)
          let anonymousWritten = byte.withUnsafeBytes { space.write(anonymous, offset: 0, from: $0) }
          let anonymousVolatile = space.markPurgeable(anonymous, volatile: true)
          let laterReclaim = space.reclaimStep(
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            device: .laptop, coldThreshold: 255,
            frameScratch: scratch, compressedScratch: secondScratch,
            swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table)
          let anonymousSurvived = space.markPurgeable(anonymous, volatile: false)
          let anonymousDestroyed = space.destroy(anonymous)
          let pagerReclaim = space.reclaimStep(
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            device: .laptop, coldThreshold: 255,
            frameScratch: scratch, compressedScratch: secondScratch,
            swapOutput: { _ in swapOutput }, nonceScratch: nonceScratch, table: &table,
            unpinFilePage: unpin)
          #expect(blockedReclaim == .exhausted)
          #expect(anonymousWritten && anonymousVolatile == true && laterReclaim == .purgeVolatile)
          #expect(anonymousSurvived == false && anonymousDestroyed)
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

          // Once the write fault copy-on-writes a file-clone page, that page
          // is private anonymous data. Compression and swap preserve the
          // private bytes without consulting the pager or treating the file
          // as backing for the modified page.
          var privateByte: UInt8 = 90
          let privateWrite = withUnsafeBytes(of: &privateByte) { input in
            space.write(
              clone, offset: 0, from: input, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(swapOutput) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          let compressedPrivate = space.compressPage(
            clone, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
          let swappedPrivate = space.swapOutCompressedPage(
            clone, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
            compressedScratch: secondScratch, swapOutput: { _ in swapOutput },
            nonceScratch: nonceScratch)
          let swappedBacking = space.faultBacking(clone, page: 0)
          let restoredPrivateFault = space.resolveFault(
            clone, page: 0, writable: false, frameScratch: scratch,
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            swapInput: { _ in UnsafeRawBufferPointer(swapOutput) },
            compressedScratch: secondScratch, nonceScratch: nonceScratch)
          var restoredByte: UInt8 = 0
          let restoredPrivateRead = withUnsafeMutableBytes(of: &restoredByte) { output in
            space.read(clone, offset: 0, into: output)
          }
          #expect(privateWrite && compressedPrivate && swappedPrivate)
          #expect(swappedBacking == .swapped)
          #expect(restoredPrivateFault == .mapReadOnly)
          #expect(restoredPrivateRead && restoredByte == 90)
          #expect(space.faultBacking(clone, page: 0) == .resident)

          let compressedAgain = space.compressPage(
            clone, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
          let compressedDecommit = space.decommit(clone, pageRange: 0..<1, compressedPool: &pool)
          let compressedZero = space.faultBacking(clone, page: 0)
          let afterCompressedWrite = withUnsafeBytes(of: &privateByte) {
            space.write(clone, offset: 0, from: $0)
          }
          let swapCompressed = space.compressPage(
            clone, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
          let swappedAgain = space.swapOutCompressedPage(
            clone, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
            compressedScratch: secondScratch, swapOutput: { _ in swapOutput },
            nonceScratch: nonceScratch)
          let swappedDecommit = space.decommit(
            clone, pageRange: 0..<1, compressedPool: &pool, swapLedger: &ledger)
          let swappedZero = space.faultBacking(clone, page: 0)
          let afterSwapWrite = withUnsafeBytes(of: &privateByte) {
            space.write(clone, offset: 0, from: $0)
          }
          #expect(compressedAgain && compressedDecommit && compressedZero == .demandZero)
          #expect(afterCompressedWrite && swapCompressed && swappedAgain)
          #expect(swappedDecommit && swappedZero == .demandZero && afterSwapWrite)

          guard let sealedWindow = space.sliceShared(clone, offset: 1, count: 1) else {
            Issue.record("sealed file window")
            return
          }
          let sealed = space.seal(sealedWindow)
          #expect(space.markPurgeable(clone, volatile: true) == true)
          let blockedDiscard = space.discardVolatile(clone, unpinFilePage: unpin)
          var retainedByte: UInt8 = 0
          let retainedRead = withUnsafeMutableBytes(of: &retainedByte) {
            space.read(clone, offset: 0, into: $0)
          }
          let destroyedWindow = space.destroy(sealedWindow)
          #expect(sealed && blockedDiscard == 0 && retainedRead && retainedByte == 90)
          #expect(destroyedWindow)
          #expect(space.volatileReclaimCandidate() == clone)
          #expect(space.discardVolatile(clone, unpinFilePage: unpin) == 2)
          #expect(space.markPurgeable(clone, volatile: false) == false)
          #expect(space.faultBacking(clone, page: 0) == .demandZero)
          #expect(space.faultBacking(clone, page: 1) == .demandZero)
          var firstZero: UInt8 = 0xff
          var secondZero: UInt8 = 0xff
          let readFirstZero = withUnsafeMutableBytes(of: &firstZero) {
            space.read(clone, offset: 0, into: $0)
          }
          let readSecondZero = withUnsafeMutableBytes(of: &secondZero) {
            space.read(clone, offset: 4096, into: $0)
          }
          #expect(readFirstZero && readSecondZero && firstZero == 0 && secondZero == 0)

          guard let untouchedFileClone = space.clone(file) else {
            Issue.record("clone with file hole")
            return
          }
          let privateFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              untouchedFileClone, page: 0, writable: true, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          let untouchedBacking = space.faultBacking(untouchedFileClone, page: 1)
          let marked = space.markPurgeable(untouchedFileClone, volatile: true)
          let wholeLoss = space.discardVolatile(untouchedFileClone, unpinFilePage: unpin)
          let lostHole = space.faultBacking(untouchedFileClone, page: 1)
          let lossReported = space.markPurgeable(untouchedFileClone, volatile: false)
          let destroyedUntouchedClone = space.destroy(untouchedFileClone)
          #expect(privateFault == .mapWritable && untouchedBacking == .file)
          #expect(marked == true && wholeLoss == 1 && lostHole == .demandZero)
          #expect(lossReported == false && destroyedUntouchedClone)

          let destroyedClone = space.destroy(clone, unpinFilePage: unpin)
          let destroyedFile = space.destroy(file, unpinFilePage: unpin)
          #expect(destroyedClone)
          #expect(destroyedFile)
        }
      }
    }
  }
}

@Test func fileFaultReadAheadWarmsCacheWithoutLeasingPages() {
  withFileMemorySpace(objectCount: 6, pageCapacity: 28, pageSlots: 12) { space in
    let fileByteCount = 28 * 4096
    var pager = MockFilePager(fileBytes: [UInt8](repeating: 0, count: fileByteCount))
    defer { pager.deallocateFrames() }
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(
        object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }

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
          guard var pool = CompressedSegment(identity: 79, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4224)
          let swapImage = [UInt8](repeating: 0, count: 4096)

          // A forward adjacent pair becomes sequential. The second fault
          // prefetches eight cache pages at user-interactive QoS, but those
          // pages stay cache-owned: no object lease or demand-resident entry
          // is created for them.
          guard let sequential = space.create(
            kind: .file, pages: 28, fileObject: 7, fileSize: UInt64(fileByteCount))
          else {
            Issue.record("sequential file")
            return
          }
          let interactive = FileReadAheadContext(qos: .userInteractive, reservePages: 0)
          let firstSequentialFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              sequential, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade,
              fileReadAhead: interactive)
          }
          let cacheAfterFirst = pager.pages.count
          let secondSequentialFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              sequential, page: 1, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade,
              fileReadAhead: interactive)
          }
          let sequentialReferences = pager.pages.values.reduce(0) { $0 + $1.references }
          #expect(firstSequentialFault == .mapReadOnly)
          #expect(secondSequentialFault == .mapReadOnly)
          #expect(cacheAfterFirst == 1)
          #expect(pager.pages.count == 10)
          #expect(sequentialReferences == 2)
          #expect(space.faultBacking(sequential, page: 2) == .file)
          let destroyedSequential = space.destroy(sequential, unpinFilePage: unpin)
          #expect(destroyedSequential)
          pager.deallocateFrames()

          guard let original = space.create(
            kind: .file, pages: 28, fileObject: 7, fileSize: UInt64(fileByteCount)),
            let window = space.sliceCopyOnWrite(original, offset: 5, count: 12)
          else {
            Issue.record("file readahead window")
            return
          }
          let zeroed = space.decommit(window, pageRange: 2..<3)
          let firstWindowFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              window, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade,
              fileReadAhead: interactive)
          }
          let secondWindowFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              window, page: 1, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade,
              fileReadAhead: interactive)
          }
          let fifthPageKey = UInt64(7) ^ (UInt64(5) << 32)
          let seventhPageKey = UInt64(7) ^ (UInt64(7) << 32)
          let eighthPageKey = UInt64(7) ^ (UInt64(8) << 32)
          #expect(zeroed && firstWindowFault == .mapReadOnly && secondWindowFault == .mapReadOnly)
          #expect(pager.pages[fifthPageKey] != nil && pager.pages[eighthPageKey] != nil)
          #expect(pager.pages[seventhPageKey] == nil)
          let destroyedWindow = space.destroy(window, unpinFilePage: unpin)
          let destroyedOriginal = space.destroy(original, unpinFilePage: unpin)
          #expect(destroyedWindow && destroyedOriginal)
          pager.deallocateFrames()

          // A repeated nonzero forward stride becomes strided only after the
          // stride repeats; its prefetch positions are stride multiples, not
          // consecutive pages the access pattern did not predict.
          guard let strided = space.create(
            kind: .file, pages: 28, fileObject: 7, fileSize: UInt64(fileByteCount))
          else {
            Issue.record("strided file")
            return
          }
          let firstStridedFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              strided, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade,
              fileReadAhead: interactive)
          }
          let secondStridedFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              strided, page: 4, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade,
              fileReadAhead: interactive)
          }
          let cacheBeforeStrideRepeats = pager.pages.count
          let thirdStridedFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              strided, page: 8, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade,
              fileReadAhead: interactive)
          }
          let stridedReferences = pager.pages.values.reduce(0) { $0 + $1.references }
          #expect(firstStridedFault == .mapReadOnly)
          #expect(secondStridedFault == .mapReadOnly)
          #expect(thirdStridedFault == .mapReadOnly)
          #expect(cacheBeforeStrideRepeats == 2)
          #expect(pager.pages.count == 7)
          #expect(stridedReferences == 3)
          #expect(space.faultBacking(strided, page: 12) == .file)
          let destroyedStrided = space.destroy(strided, unpinFilePage: unpin)
          #expect(destroyedStrided)
          pager.deallocateFrames()

          // The reserve floor bounds aggregate prefetch. With twelve free
          // model frames and an eleven-frame reserve, only one predicted page
          // may be warmed even though user-interactive sequential access asks
          // for eight.
          guard let reserved = space.create(
            kind: .file, pages: 28, fileObject: 7, fileSize: UInt64(fileByteCount))
          else {
            Issue.record("reserved file")
            return
          }
          let reservedContext = FileReadAheadContext(qos: .userInteractive, reservePages: 11)
          let firstReservedFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              reserved, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade,
              fileReadAhead: reservedContext)
          }
          let secondReservedFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              reserved, page: 1, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade,
              fileReadAhead: reservedContext)
          }
          #expect(firstReservedFault == .mapReadOnly)
          #expect(secondReservedFault == .mapReadOnly)
          #expect(pager.pages.count == 3)
          let destroyedReserved = space.destroy(reserved, unpinFilePage: unpin)
          #expect(destroyedReserved)
        }
      }
    }
  }
}

@Test func filePinsRequireWritableDmaBackingAndBlockLeaseRelease() {
  withFileMemorySpace { space in
    var pager = MockFilePager(fileBytes: [UInt8](repeating: 65, count: 4096))
    defer { pager.deallocateFrames() }
    let pinFile: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(
        object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpinFile: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgradeFile: FilePageUpgrade = { token in pager.upgrade(token) }

    guard let file = space.create(kind: .file, pages: 1, fileObject: 7, fileSize: 4096) else {
      Issue.record("file object")
      return
    }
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
          guard var pool = CompressedSegment(identity: 80, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4224)
          let swapImage = [UInt8](repeating: 0, count: 4096)

          // A read lease is not DMA backing: the device may write, so the
          // ordinary pin refuses it. Backing-transparent pin atomically
          // upgrades through the pager, then pins the writable lease.
          let readFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pinFile, unpinFilePage: unpinFile, upgradeFilePage: upgradeFile)
          }
          #expect(readFault == .mapReadOnly)
          let readLeasePin = space.pin(file, pageRange: 0..<1)
          #expect(!readLeasePin)
          let pinnedFile = swapImage.withUnsafeBufferPointer { image in
            space.pin(
              file, pageRange: 0..<1, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pinFile, unpinFilePage: unpinFile, upgradeFilePage: upgradeFile)
          }
          #expect(pinnedFile)
          let markedVolatile = space.markPurgeable(file, volatile: true)
          let pinnedFileDiscard = space.discardVolatile(file, unpinFilePage: unpinFile)
          let survivedVolatile = space.markPurgeable(file, volatile: false)
          let pinnedFileDecommit = space.decommit(file, pageRange: 0..<1, unpinFilePage: unpinFile)
          let pinnedFileClone = space.clone(file)
          let unpinnedFile = space.unpin(file, pageRange: 0..<1)
          let decommittedFile = space.decommit(file, pageRange: 0..<1, unpinFilePage: unpinFile)
          #expect(markedVolatile == true)
          #expect(pinnedFileDiscard == 0)
          #expect(survivedVolatile == true)
          #expect(!pinnedFileDecommit)
          #expect(pinnedFileClone == nil)
          #expect(unpinnedFile)
          #expect(!decommittedFile)
          #expect(space.markPurgeable(file, volatile: true) == true)
          #expect(space.discardVolatile(file, unpinFilePage: unpinFile) == 1)
          #expect(space.markPurgeable(file, volatile: false) == true)

          // A private file mapping cannot pin a cache frame for DMA. Its
          // backing-transparent pin first copy-on-writes the file page into
          // anonymous memory, releases the cache lease, then pins the private
          // frame with ordinary pin ownership.
          guard let clone = space.clone(file) else {
            Issue.record("clone")
            return
          }
          let pagerlessClonePin = swapImage.withUnsafeBufferPointer { image in
            space.pin(
              clone, pageRange: 0..<1, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          let pinnedClone = swapImage.withUnsafeBufferPointer { image in
            space.pin(
              clone, pageRange: 0..<1, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pinFile, unpinFilePage: unpinFile, upgradeFilePage: upgradeFile)
          }
          let cacheReferences = pager.pages.values.reduce(0) { $0 + $1.references }
          #expect(!pagerlessClonePin)
          #expect(pinnedClone)
          #expect(space.faultBacking(clone, page: 0) == .resident)
          #expect(cacheReferences == 0)
          let pinnedCloneDecommit = space.decommit(clone, pageRange: 0..<1, unpinFilePage: unpinFile)
          let unpinnedClone = space.unpin(clone, pageRange: 0..<1)
          let decommittedClone = space.decommit(clone, pageRange: 0..<1, unpinFilePage: unpinFile)
          #expect(!pinnedCloneDecommit)
          #expect(unpinnedClone)
          #expect(decommittedClone)

          let destroyedClone = space.destroy(clone, unpinFilePage: unpinFile)
          let destroyedFile = space.destroy(file, unpinFilePage: unpinFile)
          #expect(destroyedClone)
          #expect(destroyedFile)
        }
      }
    }
  }
}

@Test func sharedFileSliceUsesParentPagerWindow() {
  withFileMemorySpace { space in
    var pager = MockFilePager(fileBytes: [UInt8](repeating: 0, count: 8192))
    pager.fileBytes[4096] = 66
    defer { pager.deallocateFrames() }
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(
        object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }

    guard let file = space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 8192),
      let slice = space.sliceShared(file, offset: 1, count: 1)
    else {
      Issue.record("shared file slice setup")
      return
    }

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
          guard var pool = CompressedSegment(identity: 79, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4224)
          let swapImage = [UInt8](repeating: 0, count: 4096)

          // Slice page zero is parent page one: the file pager receives the
          // parent object identity and parent-relative file offset.
          let readFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              slice, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(readFault == .mapReadOnly)
          var byte: UInt8 = 0
          let initialRead = withUnsafeMutableBytes(of: &byte) { output in
            space.read(slice, offset: 0, into: output)
          }
          #expect(initialRead)
          #expect(byte == 66)

          // A write fault through the slice also upgrades the parent's lease
          // in place; it never release-plus-repins or misses the backing object.
          let writeFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              slice, page: 0, writable: true, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(writeFault == .mapWritable)

          // A write through the slice dirties the shared file-cache frame.
          // The parent observes the same byte.
          var written: UInt8 = 81
          let writeThroughSlice = withUnsafeBytes(of: &written) { input in
            swapImage.withUnsafeBufferPointer { image in
              space.write(
                slice, offset: 0, from: input, frameScratch: scratch,
                compressedPool: &pool, ledger: &ledger, key: swapKey,
                swapInput: { _ in UnsafeRawBufferPointer(image) },
                compressedScratch: secondScratch, nonceScratch: nonceScratch,
                pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
            }
          }
          byte = 0
          let parentRead = withUnsafeMutableBytes(of: &byte) { output in
            space.read(file, offset: 4096, into: output)
          }
          #expect(writeThroughSlice)
          #expect(parentRead)
          #expect(byte == 81)

          // File pins also belong to the view that took them. The parent
          // cannot release the slice's wiring, and neither object can be
          // destroyed until that exact owner unpins it.
          let slicePin = space.pin(slice, pageRange: 0..<1)
          let pinnedSliceDestroy = space.destroy(slice)
          let parentStealsPin = space.unpin(file, pageRange: 1..<2)
          let pinnedFileDestroy = space.destroy(file, unpinFilePage: unpin)
          let sliceUnpin = space.unpin(slice, pageRange: 0..<1)
          #expect(slicePin)
          #expect(!pinnedSliceDestroy)
          #expect(!parentStealsPin)
          #expect(!pinnedFileDestroy)
          #expect(sliceUnpin)

          // The slice owns no lease. Destroying it releases only its object
          // lifetime reference; the parent later unpins the dirty lease once.
          let sliceDestroy = space.destroy(slice)
          let fileDestroy = space.destroy(file, unpinFilePage: unpin)
          #expect(sliceDestroy)
          #expect(fileDestroy)
          #expect(pager.fileBytes[4096] == 81)
        }
      }
    }
  }
}

@Test func combinedBackingDecommitHandlesFileAndCompressedPages() {
  withFileMemorySpace { space in
    var pager = MockFilePager(fileBytes: [UInt8](repeating: 0x5a, count: 8192))
    defer { pager.deallocateFrames() }
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }
    guard let file = space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 8192) else {
      Issue.record("file object")
      return
    }

    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 2)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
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
          guard var pool = CompressedSegment(identity: 78, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
          let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4096)

          // A shared file object is decommitted through an exclusive pager
          // lease: zeroes are written back before the file hole is restored.
          let fileDecommit = space.decommit(
            file, pageRange: 0..<2, compressedPool: &pool, swapLedger: &ledger,
            pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          #expect(fileDecommit)
          #expect(space.faultBacking(file, page: 0) == .file)
          #expect(pager.fileBytes[0] == 0 && pager.fileBytes[4096] == 0)
          #expect(pager.leases.isEmpty)

          // A private file clone can contain compressed anonymous copy-on-write
          // data next to file holes. The same composition path drops that
          // compressed reference exactly once instead of choosing a pager-only
          // decommit operation that cannot understand compression.
          guard let clone = space.clone(file) else {
            Issue.record("clone")
            return
          }
          let writableFault = space.resolveFault(
            clone, page: 0, writable: true, frameScratch: scratch,
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            swapInput: { _ in nil }, compressedScratch: secondScratch,
            nonceScratch: nonceScratch, pinFilePage: pin, unpinFilePage: unpin,
            upgradeFilePage: upgrade)
          var byte: UInt8 = 0x63
          let written = withUnsafeBytes(of: &byte) {
            space.write(clone, offset: 0, from: $0)
          }
          var table = TestTable()
          let compressed = space.compressPage(
            clone, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
          let usedBefore = pool.usedBytes
          let cloneDecommit = space.decommit(
            clone, pageRange: 0..<1, compressedPool: &pool, swapLedger: &ledger,
            pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          #expect(writableFault == .mapWritable && written && compressed)
          #expect(usedBefore > 0 && cloneDecommit && pool.usedBytes == 0)
          #expect(space.faultBacking(clone, page: 0) == .demandZero)
          #expect(space.destroy(clone, compressedPool: &pool, swapLedger: &ledger, unpinFilePage: unpin))
          #expect(space.destroy(file, compressedPool: &pool, swapLedger: &ledger, unpinFilePage: unpin))
        }
      }
    }
  }
}

@Test func cleanFileLeaseReclaimsBeforeCompressionAndFaultRepins() {
  withFileMemorySpace(objectCount: 6, pageCapacity: 2, pageSlots: 6) { space in
    var pager = MockFilePager(fileBytes: [UInt8](repeating: 91, count: 8192))
    defer { pager.deallocateFrames() }
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }
    guard let file = space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 8192),
      let anonymous = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("file and anonymous objects")
      return
    }

    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: .init(), count: 3)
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
          guard var pool = CompressedSegment(identity: 92, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("compressed pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let frameScratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let compressedScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4224)
          let swapImage = [UInt8](repeating: 0, count: 4096)
          var table = TestTable()

          // The file lease and the anonymous resident page are both
          // reclaimable. RC-001's order must choose the clean cache lease
          // first even though compression is immediately available.
          var inputByte: UInt8 = 68
          let wroteAnonymous = withUnsafeBytes(of: &inputByte) { input in
            space.write(
              anonymous, offset: 0, from: input, frameScratch: frameScratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in nil },
              compressedScratch: compressedScratch, nonceScratch: nonceScratch)
          }
          #expect(wroteAnonymous)
          space.ageResidentPages()
          let readFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 0, writable: false, frameScratch: frameScratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: compressedScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(readFault == .mapReadOnly)
          #expect(space.cleanFileReclaimCandidateCount() == 1)

          var revokedPages: [Int] = []
          let mechanism = space.reclaimStep(
            compressedPool: &pool, ledger: &ledger, key: swapKey,
            device: .laptop, coldThreshold: 127,
            frameScratch: frameScratch, compressedScratch: compressedScratch,
            swapOutput: { _ in nil }, nonceScratch: nonceScratch, table: &table,
            unpinFilePage: unpin
          ) { handle, range in
            if handle == file { revokedPages.append(contentsOf: range) }
            return true
          }
          #expect(mechanism == .evictCleanFile)
          #expect(revokedPages == [0])
          #expect(space.cleanFileReclaimCandidateCount() == 0)
          // The live anonymous object beside the lease is unrelated memory:
          // indexed eviction still inspects only the one exact candidate.
          #expect(space.lastCleanFileEvictVisitCount() == 1)
          #expect(space.faultBacking(file, page: 0) == .file)
          #expect(space.faultBacking(anonymous, page: 0) == .resident)

          // The evicted cache page is still the file's backing: a later read
          // fault repins it from the pager and it becomes reclaimable again.
          let refault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 0, writable: false, frameScratch: frameScratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: compressedScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(refault == .mapReadOnly)
          #expect(space.faultBacking(file, page: 0) == .resident)
          #expect(space.cleanFileReclaimCandidateCount() == 1)

          // Publishing the page writable carries dirty state; a dirty lease
          // leaves the clean-file class and may not be dropped as cache.
          let writeFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 0, writable: true, frameScratch: frameScratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: compressedScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(writeFault == .mapWritable)
          #expect(space.cleanFileReclaimCandidateCount() == 0)
          let dirtyEvict = space.evictCleanFilePage(
            unpinFilePage: unpin, revokeTranslations: { _, _ in true })
          #expect(!dirtyEvict)

          let destroyedAnonymous = space.destroy(anonymous, compressedPool: &pool, swapLedger: &ledger)
          let destroyedFile = space.destroy(file, unpinFilePage: unpin)
          #expect(destroyedAnonymous && destroyedFile)
        }
      }
    }
  }
}
