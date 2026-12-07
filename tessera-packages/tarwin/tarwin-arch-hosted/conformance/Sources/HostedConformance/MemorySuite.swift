import KCore
import TarwinMM

// The Memory suite (Tarwin.md section 34.1) executed on the hosted machine.
// The cases drive TarwinMM's production object, mapping, compression, swap,
// purge and large-page machinery; none of the behavior is reimplemented here.
// Caller-owned arrays and byte memory stand in for the fixed kernel memory
// backing exactly as they do in the kernel composition.

/// The default indexed object-space fixture. The reserve and physical-memory
/// bitmaps are the same shape the kernel composition supplies: contiguous
/// reserve frames are excluded from the ordinary pool and the named physical
/// frame is not anonymous memory. Every byte remains caller-owned.
private func withMemorySpace<R>(
  objectCount: Int = 6, pageCapacity: Int = 4, pageSlots: Int = 9, reserveCount: Int = 2,
  _ body: (borrowing MemoryObjectSpace) -> R
) -> R? {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pages = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  var memoryIndex = MemoryObjectSpaceIndex()
  var reserveWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  for page in max(0, pageSlots - reserveCount)..<pageSlots {
    reserveWords[page / 64] |= UInt64(1) << UInt64(page % 64)
  }
  var physicalWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  let physicalPage = max(0, pageSlots - reserveCount - 1)
  physicalWords[physicalPage / 64] |= UInt64(1) << UInt64(physicalPage % 64)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  defer { backing.deallocate() }
  var result: R?
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pages.withUnsafeMutableBufferPointer { pageBuffer in
        reserveWords.withUnsafeBufferPointer { reserve in
          physicalWords.withUnsafeBufferPointer { physicalMemory in
            let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
            if let space = MemoryObjectSpace(
              objects: objects, entries: entries, pages: pageBuffer, bytes: bytes,
              index: &memoryIndex,
              pageCapacity: pageCapacity, pageSize: 4096, contiguousReserve: reserve,
              physicalMemory: physicalMemory)
            {
              result = body(space)
            }
          }
        }
      }
    }
  }
  return result
}

/// An object-space fixture without a contiguous reserve or physical-memory
/// carve-out: every frame is ordinary, which is what the file-mapping and
/// transparent-large-page behaviors need.
private func withPlainMemorySpace<R>(
  objectCount: Int, pageCapacity: Int, pageSlots: Int,
  _ body: (borrowing MemoryObjectSpace) -> R
) -> R? {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pages = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  defer { backing.deallocate() }
  var result: R?
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pages.withUnsafeMutableBufferPointer { pageBuffer in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
        if let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pageBuffer, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: pageCapacity, pageSize: 4096)
        {
          result = body(space)
        }
      }
    }
  }
  return result
}

/// Caller-owned LZ4 match-table scratch. The production codec gets the exact
/// fixed 4,096-entry table it requires; the fixture owns no state afterwards.
private func withPageMatchTable<R>(_ body: (inout PageMatchTable) -> R) -> R? {
  var entries = [UInt16](repeating: 0, count: 4096)
  var result: R?
  entries.withUnsafeMutableBufferPointer { buffer in
    if var table = PageMatchTable(buffer) {
      result = body(&table)
    }
  }
  return result
}

private func memoryBehaviorOutcome(
  _ behavior: String, _ holds: Bool, pass: String, fail: String
) -> HostedCaseOutcome {
  let row = "memory-behavior\t\(behavior)\t\(holds ? "completed-passed" : "completed-failed")"
  return holds ? .passed(pass, rows: [row]) : .failed(fail, rows: [row])
}

// MARK: - Copy-on-write and tag preservation

/// A clone writes through copy-on-write while untouched pages stay shared;
/// granule tags travel with the copied page and afterwards evolve
/// independently. Pinning is ownership, so a pinned page can neither be
/// decommitted nor destroyed beneath its owner.
private func memoryCopyOnWriteHolds() -> Bool {
  guard let outcome = withMemorySpace({ space -> Bool in
    guard let parent = space.create(kind: .anonymous, pages: 3) else { return false }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4100)
    defer { inputMemory.deallocate() }
    for i in 0..<4100 { inputMemory[i] = 0 }
    inputMemory[1] = 44
    inputMemory[4099] = 77
    let input = UnsafeRawBufferPointer(start: inputMemory, count: 4100)
    guard space.write(parent, offset: 0, from: input),
      space.setMemoryTag(parent, page: 0, granule: 0, tag: 5),
      space.setMemoryTag(parent, page: 0, granule: 1, tag: 9),
      space.setMemoryTag(parent, page: 0, granule: 255, tag: 14)
    else { return false }

    inputMemory[0] = 88
    let taggedWrite = space.writeTagged(
      parent, offset: 0, tag: 5, from: UnsafeRawBufferPointer(start: inputMemory, count: 2))
    inputMemory[0] = 99
    let wrongTaggedWrite = space.writeTagged(
      parent, offset: 0, tag: 6, from: UnsafeRawBufferPointer(start: inputMemory, count: 2))
    guard taggedWrite, !wrongTaggedWrite else { return false }
    guard let clone = space.clone(parent) else { return false }

    inputMemory[1] = 91
    guard space.write(clone, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 2))
    else { return false }
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 2)
    defer { outputMemory.deallocate() }
    outputMemory[0] = 0
    outputMemory[1] = 0
    let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 2)
    guard space.read(parent, offset: 0, into: output), outputMemory[1] == 44 else { return false }
    outputMemory[1] = 0
    guard space.read(clone, offset: 0, into: output), outputMemory[1] == 91 else { return false }
    outputMemory[0] = 0
    guard space.read(
      clone, offset: 4099, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)),
      outputMemory[0] == 77
    else { return false }

    let copiedTag = space.memoryTag(clone, page: 0, granule: 0)
    guard copiedTag == 5,
      space.setMemoryTag(parent, page: 0, granule: 0, tag: 7),
      space.memoryTag(parent, page: 0, granule: 0) == 7,
      space.memoryTag(clone, page: 0, granule: 0) == 5,
      !space.setMemoryTag(clone, page: 2, granule: 0, tag: 3),
      space.memoryTag(clone, page: 0, granule: 256) == nil,
      space.pageDebugState(clone, page: 0)?.shared == false,
      space.pageDebugState(clone, page: 1)?.shared == true
    else { return false }

    guard space.commit(clone, pageRange: 2..<3),
      space.pin(clone, pageRange: 2..<3),
      !space.decommit(clone, pageRange: 2..<3),
      !space.destroy(clone),
      space.unpin(clone, pageRange: 2..<3),
      space.decommit(clone, pageRange: 2..<3),
      space.destroy(clone)
    else { return false }
    return true
  }) else { return false }
  return outcome
}

/// Shared slices retag the same backing; copy-on-write snapshots keep the tag
/// state they copied. Sealing one shared window closes retagging through every
/// alias of that backing without freezing an independent snapshot's tags.
private func memoryTagPreservationHolds() -> Bool {
  guard let outcome = withMemorySpace({ space -> Bool in
    guard let parent = space.create(kind: .anonymous, pages: 2) else { return false }
    var byte: UInt8 = 0x5a
    guard withUnsafeBytes(of: &byte, { space.write(parent, offset: 0, from: $0) }),
      withUnsafeBytes(of: &byte, { space.write(parent, offset: 4096, from: $0) }),
      space.setMemoryTag(parent, page: 0, granule: 0, tag: 5)
    else { return false }
    guard let shared = space.sliceShared(parent, offset: 0, count: 1),
      let copy = space.sliceCopyOnWrite(parent, offset: 0, count: 2)
    else { return false }
    guard space.setMemoryTag(shared, page: 0, granule: 0, tag: 7),
      space.memoryTag(parent, page: 0, granule: 0) == 7,
      space.memoryTag(shared, page: 0, granule: 0) == 7,
      space.memoryTag(copy, page: 0, granule: 0) == 5,
      space.seal(shared),
      !space.setMemoryTag(parent, page: 0, granule: 0, tag: 8),
      !space.setMemoryTag(shared, page: 0, granule: 0, tag: 8),
      space.setMemoryTag(parent, page: 1, granule: 0, tag: 9),
      space.setMemoryTag(copy, page: 0, granule: 0, tag: 10),
      space.memoryTag(parent, page: 0, granule: 0) == 7,
      space.memoryTag(copy, page: 0, granule: 0) == 10
    else { return false }
    return space.destroy(copy) && space.destroy(shared) && space.destroy(parent)
  }) else { return false }
  return outcome
}

// MARK: - File mappings

private struct HostedPagerPage {
  var frame: UnsafeMutableRawPointer
  var validBytes: Int
  var references = 0
  var writer = false
}

private struct HostedPagerLease {
  var key: UInt64
  var writable: Bool
}

/// A behavioral pager oracle: one cached frame per file page, exclusive
/// writable leases, dirty writeback on release and zero scrubbing of a final
/// partial-page tail. The memory manager under test decides when each pager
/// operation is legal; this oracle only refuses impossible lease states.
private struct HostedFilePager {
  var fileBytes: [UInt8]
  var pages: [UInt64: HostedPagerPage] = [:]
  var leases: [UInt64: HostedPagerLease] = [:]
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
      pages[key] = HostedPagerPage(frame: frame, validBytes: Int(validBytes))
    }
    guard var page = pages[key], !page.writer, (!write || page.references == 0)
    else { return FilePageLease(token: 0, physical: 0) }
    page.references += 1
    page.writer = write
    pages[key] = page
    let token = nextToken
    nextToken += 1
    leases[token] = HostedPagerLease(key: key, writable: write)
    return FilePageLease(token: token, physical: UInt64(UInt(bitPattern: page.frame)))
  }

  mutating func upgrade(_ token: UInt64) -> FilePageLease {
    guard let lease = leases[token], var page = pages[lease.key], !lease.writable,
      page.references == 1, !page.writer
    else { return FilePageLease(token: 0, physical: 0) }
    leases[token] = HostedPagerLease(key: lease.key, writable: true)
    page.writer = true
    pages[lease.key] = page
    return FilePageLease(token: token, physical: UInt64(UInt(bitPattern: page.frame)))
  }

  mutating func unpin(_ token: UInt64, _ dirty: Bool) {
    guard let lease = leases.removeValue(forKey: token), var page = pages[lease.key] else { return }
    if dirty {
      let first = Int(lease.key >> 32) * 4096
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

/// File mappings fault through pager leases — never fabricated demand-zero
/// memory — upgrade read leases atomically for writes, copy private clones on
/// write and zero only the pager-owned tail of a partial final page.
private func memoryFileMappingsHold() -> Bool {
  guard let outcome = withPlainMemorySpace(objectCount: 5, pageCapacity: 2, pageSlots: 5, { space in
    var pager = HostedFilePager(fileBytes: [UInt8](repeating: 0, count: 5000))
    pager.fileBytes[0] = 65
    pager.fileBytes[1] = 66
    pager.fileBytes[4999] = 90
    defer { pager.deallocateFrames() }
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }

    guard let file = space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 5000),
      space.create(kind: .file, pages: 2, fileObject: 7, fileSize: 4096) == nil,
      !space.resize(file, pages: 1),
      space.faultBacking(file, page: 0) == .file
    else { return false }

    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 2)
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
    for i in 0..<32 { keyMemory[i] = UInt8(i &+ 3) }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
    guard let swapKey = BootSwapKey(key: keyBuffer) else { return false }

    return compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 77, storage: poolStorage, slots: slotBuffer)
          else { return false }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
          let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4224)
          let swapImage = [UInt8](repeating: 0, count: 4096)

          let noPagerFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          guard noPagerFault == .exception, space.faultBacking(file, page: 0) == .file,
            !space.commit(file, pageRange: 0..<1)
          else { return false }
          let pagerCommit = swapImage.withUnsafeBufferPointer { image in
            space.commit(
              file, pageRange: 0..<1, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          guard pagerCommit, space.faultBacking(file, page: 0) == .resident
          else { return false }

          let readFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          guard readFault == .mapReadOnly else { return false }

          var directByte: UInt8 = 67
          let readLeaseWrite = withUnsafeBytes(of: &directByte) { input in
            space.write(file, offset: 1, from: input)
          }
          guard !readLeaseWrite else { return false }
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
          guard upgradedWrite else { return false }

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
          guard readAfterWrite, readbackMemory[0] == 65, readbackMemory[1] == 67
          else { return false }

          let tailFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 1, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          guard tailFault == .mapReadOnly else { return false }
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
          guard tailRead, tailMemory[0] == 90 else { return false }
          for i in 1..<10 where tailMemory[i] != 0 { return false }

          // Volatile discard releases the file leases exactly once and the
          // writable lease's dirty data reaches the pager. File objects are
          // never decommitted into fabricated zero pages.
          guard !space.decommit(file, pageRange: 0..<2, unpinFilePage: unpin),
            space.markPurgeable(file, volatile: true) == true,
            space.discardVolatile(file, unpinFilePage: unpin) == 2,
            space.markPurgeable(file, volatile: false) == true,
            pager.fileBytes[1] == 67
          else { return false }

          // A clone of a file object is a private file mapping: a write fault
          // copies the cache page instead of dirtying the shared pager frame.
          guard let clone = space.clone(file),
            space.faultBacking(clone, page: 0) == .file
          else { return false }
          let cloneReadFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          guard cloneReadFault == .mapReadOnly else { return false }
          let cloneWriteFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 0, writable: true, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          guard cloneWriteFault == .mapWritable,
            space.faultBacking(clone, page: 0) == .resident
          else { return false }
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
          guard privateWrite else { return false }

          let cloneMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 2)
          let parentMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 2)
          defer {
            cloneMemory.deallocate()
            parentMemory.deallocate()
          }
          cloneMemory[0] = 0
          cloneMemory[1] = 0
          parentMemory[0] = 0
          parentMemory[1] = 0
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
          guard cloneRead, parentRead,
            cloneMemory[0] == 65, cloneMemory[1] == 68,
            parentMemory[0] == 65, parentMemory[1] == 67,
            pager.fileBytes[1] == 67
          else { return false }

          // Releasing every view releases every file lease exactly once; the
          // private clone's dirty byte never reached the shared file cache.
          return space.destroy(clone) && space.destroy(file, unpinFilePage: unpin)
        }
      }
    }
  }) else { return false }
  return outcome
}

// MARK: - Compression and swap

/// Compression removes resident backing without losing bytes or tags. Until
/// a backing-aware operation restores the page, ordinary reads, writes, pins
/// and decommits fail closed; clone ownership is retained through the exact
/// compressed block and restoring one owner does not fabricate the other's
/// state.
private func memoryCompressionHolds() -> Bool {
  guard let outcome = withMemorySpace({ space -> Bool in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
    return compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        guard var pool = CompressedSegment(identity: 23, storage: poolStorage, slots: slotBuffer),
          let object = space.create(kind: .anonymous, pages: 2)
        else { return false }
        let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        defer { inputMemory.deallocate() }
        for i in 0..<4096 { inputMemory[i] = 0x61 }
        let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
        guard space.write(object, offset: 0, from: input),
          space.setMemoryTag(object, page: 0, granule: 0, tag: 5)
        else { return false }

        let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4224)
        defer { scratchMemory.deallocate() }
        let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
        guard let tableOutcome = withPageMatchTable({ table -> Bool in
          guard space.compressPage(
            object, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table),
            space.pageCompressed(object, page: 0) == true,
            space.pageDebugState(object, page: 0)?.resident == false
          else { return false }

          let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 16)
          defer { outputMemory.deallocate() }
          for i in 0..<16 { outputMemory[i] = 0 }
          let output = UnsafeMutableRawBufferPointer(start: outputMemory, count: 16)
          guard !space.read(object, offset: 0, into: output),
            !space.write(object, offset: 0, from: input),
            !space.pin(object, pageRange: 0..<1),
            !space.decommit(object, pageRange: 0..<1),
            !space.commit(object, pageRange: 0..<2),
            space.faultBacking(object, page: 1) == .demandZero,
            space.clone(object) == nil,
            let clone = space.clone(object, compressedPool: &pool),
            space.pageCompressed(clone, page: 0) == true,
            space.destroy(object, compressedPool: &pool),
            space.decompressPage(clone, page: 0, scratch: scratch, pool: &pool),
            space.pageCompressed(clone, page: 0) == false
          else { return false }

          outputMemory[0] = 0
          guard space.read(clone, offset: 0, into: output), outputMemory[0] == 0x61,
            space.memoryTag(clone, page: 0, granule: 0) == 5,
            space.compressPage(
              clone, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
          else { return false }
          outputMemory[0] = 0
          guard space.read(
            clone, offset: 0, into: output, scratch: scratch, compressedPool: &pool),
            outputMemory[0] == 0x61
          else { return false }
          inputMemory[0] = 0x62
          guard space.write(
            clone, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1),
            scratch: scratch, compressedPool: &pool)
          else { return false }
          outputMemory[0] = 0
          guard space.read(clone, offset: 0, into: output), outputMemory[0] == 0x62,
            space.pin(clone, pageRange: 0..<1, scratch: scratch, compressedPool: &pool),
            space.unpin(clone, pageRange: 0..<1)
          else { return false }
          return space.destroy(clone, compressedPool: &pool)
        }) else { return false }
        return tableOutcome
      }
    }
  }) else { return false }
  return outcome
}

/// A compressed block shared by a clone swaps out once as one encrypted
/// publication. Restoring one owner retires only that owner's reference; the
/// other owner can still decrypt, decompress and read the same logical bytes.
private func memorySwapHolds() -> Bool {
  guard let outcome = withMemorySpace({ space -> Bool in
    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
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
    for i in 0..<32 { keyMemory[i] = UInt8(i &+ 11) }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
    let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
    let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4096)
    guard let swapKey = BootSwapKey(key: keyBuffer) else { return false }

    return compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(
            identity: 43, storage: poolStorage, slots: compressedSlotBuffer)
          else { return false }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          guard let object = space.create(kind: .anonymous, pages: 1) else { return false }
          let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
          defer { inputMemory.deallocate() }
          for i in 0..<4096 { inputMemory[i] = 0x73 }
          guard space.write(
            object, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 4096))
          else { return false }
          guard let tableOutcome = withPageMatchTable({ table -> Bool in
            guard space.compressPage(
              object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table),
              let clone = space.clone(object, compressedPool: &pool, swapLedger: &ledger)
            else { return false }

            var swapImage = [UInt8](repeating: 0, count: 4096)
            let migrated = swapImage.withUnsafeMutableBufferPointer { image in
              space.swapOutCompressedPage(
                object, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
                compressedScratch: scratch, swapOutput: { _ in image }, nonceScratch: nonceScratch)
            }
            guard migrated, pool.usedBytes == 0,
              space.pageSwapped(object, page: 0) == true,
              space.pageSwapped(clone, page: 0) == true,
              space.pageCompressed(object, page: 0) == false,
              space.pageCompressed(clone, page: 0) == false
            else { return false }
            // The publication is encrypted: it is not simply the uniform
            // plaintext page copied into the swap image.
            let plaintextCount = swapImage.reduce(0) { $0 + ($1 == 0x73 ? 1 : 0) }
            guard plaintextCount != 4096 else { return false }

            let originalRestored = swapImage.withUnsafeBufferPointer { image in
              space.swapInPage(
                object, page: 0, ledger: &ledger, key: swapKey,
                swapInput: UnsafeRawBufferPointer(image),
                frameScratch: scratch, compressedScratch: secondScratch,
                nonceScratch: nonceScratch)
            }
            guard originalRestored,
              space.pageSwapped(object, page: 0) == false,
              space.pageSwapped(clone, page: 0) == true,
              space.destroy(object, compressedPool: &pool, swapLedger: &ledger),
              space.pageSwapped(clone, page: 0) == true
            else { return false }

            let cloneRestored = swapImage.withUnsafeBufferPointer { image in
              space.swapInPage(
                clone, page: 0, ledger: &ledger, key: swapKey,
                swapInput: UnsafeRawBufferPointer(image),
                frameScratch: scratch, compressedScratch: secondScratch,
                nonceScratch: nonceScratch)
            }
            var byte: UInt8 = 0
            let readBack = withUnsafeMutableBytes(of: &byte) {
              space.read(clone, offset: 0, into: $0)
            }
            guard cloneRestored, readBack, byte == 0x73 else { return false }
            return space.destroy(clone, compressedPool: &pool, swapLedger: &ledger)
          }) else { return false }
          return tableOutcome
        }
      }
    }
  }) else { return false }
  return outcome
}

// MARK: - Purgeable memory and jetsam

/// Volatile discard is whole-object and exact: pinned pages refuse discard,
/// a discarded object rematerializes zero-filled contiguous memory while its
/// copy-on-write clone keeps the old bytes, and a nonvolatile transition
/// reports the loss exactly once. The same case then drives the production
/// pressure policy: lower bands are victims before higher ones, critical
/// processes are invisible, footprint limits exempt band six, and jetsam at
/// the critical threshold terminates the selected victim or panics when the
/// configuration offers none.
private func memoryPurgeableAndJetsamHold() -> Bool {
  guard let purgeOutcome = withMemorySpace(pageSlots: 12, reserveCount: 4, { space -> Bool in
    guard let parent = space.create(kind: .contiguous, pages: 2) else { return false }
    let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    let outputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer {
      inputMemory.deallocate()
      outputMemory.deallocate()
    }
    inputMemory[0] = 77
    guard space.write(parent, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1)),
      let clone = space.clone(parent),
      space.markPurgeable(parent, volatile: true) == true,
      space.discardVolatile(parent) == 2,
      space.info(parent)?.physicalBase == 0
    else { return false }
    outputMemory[0] = 0xff
    guard space.read(
      parent, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)),
      outputMemory[0] == 0
    else { return false }
    outputMemory[0] = 0
    guard space.read(
      clone, offset: 0, into: UnsafeMutableRawBufferPointer(start: outputMemory, count: 1)),
      outputMemory[0] == 77
    else { return false }

    guard let shared = space.sliceShared(parent, offset: 1, count: 1),
      space.commit(shared, pageRange: 0..<1),
      space.committedBytes(parent, pageRange: 0..<2) == 8192,
      space.info(parent)?.physicalBase == UInt64(10 * 4096)
    else { return false }
    inputMemory[0] = 88
    guard space.write(parent, offset: 0, from: UnsafeRawBufferPointer(start: inputMemory, count: 1)),
      space.markPurgeable(parent, volatile: false) == false,
      space.markPurgeable(parent, volatile: true) == true,
      space.pin(parent, pageRange: 0..<1),
      space.discardVolatile(parent) == 0,
      space.unpin(parent, pageRange: 0..<1),
      space.discardVolatile(parent) == 2,
      space.pin(parent, pageRange: 0..<1),
      space.info(parent)?.physicalBase == UInt64(10 * 4096),
      space.unpin(parent, pageRange: 0..<1)
    else { return false }
    return space.destroy(shared) && space.destroy(clone) && space.destroy(parent)
  }) else { return false }
  guard purgeOutcome else { return false }

  var best = noCandidate()
  best = selectVictim(best, next: PressureCandidate(koid: 3, band: 6, bytes: 1000))
  guard best.koid == 0 else { return false }
  best = selectVictim(best, next: PressureCandidate(koid: 3, band: 2, bytes: 999))
  best = selectVictim(best, next: PressureCandidate(koid: 4, band: 0, bytes: 2))
  best = selectVictim(best, next: PressureCandidate(koid: 7, band: 0, bytes: 3))
  best = selectVictim(best, next: PressureCandidate(koid: 5, band: 0, bytes: 3))
  guard best.koid == 5,
    exceedsFootprint(6, bytes: 2, limit: 1) == false,
    exceedsFootprint(0, bytes: 2, limit: 1),
    pressureSignalRank(0) == 0,
    pressureSignalRank(5) == 5,
    pressureSignalRank(6) == nil,
    jetsamAction(
      freeMemory: 20, criticalThreshold: 10,
      victim: PressureCandidate(koid: 9, band: 0, bytes: 100)) == .none,
    jetsamAction(
      freeMemory: 10, criticalThreshold: 10,
      victim: PressureCandidate(koid: 8, band: 0, bytes: 100)) == .terminate(8),
    jetsamAction(freeMemory: 9, criticalThreshold: 10, victim: noCandidate()) == .panicMisconfigured
  else { return false }

  var events = [JetsamEvent](repeating: JetsamEvent(), count: 2)
  return events.withUnsafeMutableBufferPointer { table in
    var ledger = JetsamEventLedger(entries: table)
    guard ledger.canRecord(koid: 9, band: 0),
      let first = ledger.record(koid: 9, band: 0, bytes: 100, reason: .memoryPressure),
      let second = ledger.record(koid: 4, band: 2, bytes: 200, reason: .footprintLimit),
      ledger.record(koid: 5, band: 5, bytes: 50, reason: .memoryPressure) == nil,
      ledger.record(koid: 5, band: 6, bytes: 50, reason: .memoryPressure) == nil,
      ledger.count() == 2,
      ledger.event(first)?.koid == 9,
      ledger.event(second)?.reason == .footprintLimit,
      ledger.acknowledge(through: first) == 1,
      ledger.event(first) == nil,
      ledger.event(second)?.koid == 4,
      ledger.oldestSerial() == second
    else { return false }
    return true
  }
}

// MARK: - Transparent large pages

/// One aligned, uniform, fully populated 2 MiB mapping promotes into the
/// fixed translation tracker. A hole anywhere blocks promotion; splitting
/// before a partial mutation removes exactly the overlapping large
/// translation; and fully resident but physically fragmented memory cannot
/// honestly promote. This is the production composition of §13.2, not a
/// page-size arithmetic check.
private func memoryLargePagesHold() -> Bool {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 3)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 3 * 513)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 514)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 514 * 4096, alignment: 4096)
  defer { backing.deallocate() }

  return objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 514 * 4096)
        guard let memory = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex,
          pageCapacity: 513, pageSize: 4096),
          let object = memory.create(kind: .anonymous, pages: 512),
          let blocker = memory.create(kind: .anonymous, pages: 1),
          let interloper = memory.create(kind: .anonymous, pages: 1)
        else { return false }

        var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 3)
        var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 2)
        return mappingSlots.withUnsafeMutableBufferPointer { mappings in
          reservationSlots.withUnsafeMutableBufferPointer { reservations in
            var addressIndex = UserAddressSpaceIndex()
            guard let user = UserAddressSpace(
              mappings: mappings, reservations: reservations, index: &addressIndex,
              architecture: .x64, userBits: 47)
            else { return false }
            let largeTranslationStorage = UnsafeMutablePointer<LargePageTranslationSlot>.allocate(
              capacity: 1)
            defer { largeTranslationStorage.deallocate() }
            var largeTranslations = LargePageTranslationTracker(
              slots: UnsafeMutableBufferPointer(start: largeTranslationStorage, count: 1))

            guard memory.commit(object, pageRange: 0..<512),
              memory.commit(blocker, pageRange: 0..<1)
            else { return false }
            let largeBase = UInt64(1) << 32
            guard user.reserve(base: largeBase, size: 2 * 1024 * 1024),
              user.map(
                space: memory, object: object, objectOffset: 0, size: 2 * 1024 * 1024,
                fixedBase: largeBase, dynamicBase: largeBase, protection: .readWrite,
                writeRight: true, executeRight: false) == largeBase,
              user.largePagePromotion(
                space: memory, address: largeBase + 4096, kind: .x64Page2MiB),
              let populatedProof = user.largePagePromotionProof(
                space: memory, address: largeBase + 4096, kind: .x64Page2MiB),
              largeTranslations.promote(populatedProof, architecture: .x64)
            else { return false }

            var splitBeforeDecommitVisits = 0
            let splitBeforeDecommit = largeTranslations.splitIntersecting(
              base: largeBase + 300 * 4096, length: 4096
            ) { _, _, _ in
              splitBeforeDecommitVisits += 1
            }
            guard splitBeforeDecommit == 1,
              splitBeforeDecommitVisits == 1,
              memory.decommit(object, pageRange: 300..<301),
              !user.largePagePromotion(
                space: memory, address: largeBase + 4096, kind: .x64Page2MiB),
              memory.commit(object, pageRange: 300..<301),
              user.largePagePromotion(
                space: memory, address: largeBase + 4096, kind: .x64Page2MiB),
              let recommitProof = user.largePagePromotionProof(
                space: memory, address: largeBase + 4096, kind: .x64Page2MiB),
              largeTranslations.promote(recommitProof, architecture: .x64)
            else { return false }

            let smallBase = (UInt64(1) << 32) + 4 * 1024 * 1024
            guard user.reserve(base: smallBase, size: 4096),
              user.map(
                space: memory, object: object, objectOffset: 0, size: 4096,
                fixedBase: smallBase, dynamicBase: smallBase, protection: .readWrite,
                writeRight: true, executeRight: false) == smallBase,
              !user.largePagePromotion(
                space: memory, address: smallBase, kind: .x64Page2MiB)
            else { return false }

            var splitBeforeFrontDecommitVisits = 0
            let splitBeforeFrontDecommit = largeTranslations.splitIntersecting(
              base: largeBase, length: 4096
            ) { _, _, _ in
              splitBeforeFrontDecommitVisits += 1
            }
            return splitBeforeFrontDecommit == 1
              && splitBeforeFrontDecommitVisits == 1
              && memory.decommit(object, pageRange: 0..<1)
              && memory.commit(interloper, pageRange: 0..<1)
              && memory.commit(object, pageRange: 0..<1)
              && !user.largePagePromotion(
                space: memory, address: largeBase + 4096, kind: .x64Page2MiB)
          }
        }
      }
    }
  }
}

// MARK: - Shared virtual addressing

/// A device binding sees exactly the process mapping's permissions: data is
/// readable and writable but not executable, sealed code executes but is not
/// writable, the wrong PASID sees nothing, and unbind waits for the device
/// invalidation acknowledgement before the binding stops answering.
private func memorySharedVirtualAddressingHolds() -> Bool {
  guard let outcome = withPlainMemorySpace(objectCount: 2, pageCapacity: 2, pageSlots: 2, { memory in
    guard let data = memory.create(kind: .anonymous, pages: 1),
      let code = memory.create(kind: .code, pages: 1)
    else { return false }
    var mappingSlots = [MappingRecord](repeating: MappingRecord(), count: 3)
    var reservationSlots = [ReservationRecord](repeating: ReservationRecord(), count: 1)
    var bindingSlots = [SharedVirtualBinding](repeating: SharedVirtualBinding(), count: 2)
    return mappingSlots.withUnsafeMutableBufferPointer { mappings in
      reservationSlots.withUnsafeMutableBufferPointer { reservations in
        bindingSlots.withUnsafeMutableBufferPointer { bindingBuffer in
          var addressIndex = UserAddressSpaceIndex()
          guard let user = UserAddressSpace(
            mappings: mappings, reservations: reservations, index: &addressIndex,
            architecture: .x64, userBits: 47)
          else { return false }
          var sharedIndex = SharedVirtualAddressingIndex()
          let table = SharedVirtualAddressingTable(bindings: bindingBuffer, index: &sharedIndex)
          let base = UInt64(1) << 42
          guard user.map(
            space: memory, object: data, objectOffset: 0, size: 4096,
            fixedBase: nil, dynamicBase: base, protection: .readWrite,
            writeRight: true, executeRight: false) == base,
            memory.seal(code),
            user.map(
              space: memory, object: code, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: base + 4096, protection: .readExecute,
              writeRight: true, executeRight: true) == base + 4096,
            table.bind(device: 0, pasid: 4, process: 77) == nil,
            table.bind(device: 9, pasid: 0, process: 77) == nil,
            table.bind(device: 9, pasid: 4, process: 0) == nil,
            let binding = table.bind(device: 9, pasid: 4, process: 77),
            table.bind(device: 9, pasid: 4, process: 78) == nil,
            table.bind(device: 9, pasid: 5, process: 77) == nil
          else { return false }

          let dataRead = table.service(
            DevicePageRequest(
              kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
              address: base + 17, write: false, execute: false),
            space: user)
          let dataWrite = table.service(
            DevicePageRequest(
              kind: .addressTranslationServices, device: 9, pasid: 4, process: 77,
              address: base + 17, write: true, execute: false),
            space: user)
          let dataExecute = table.service(
            DevicePageRequest(
              kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
              address: base + 17, write: false, execute: true),
            space: user)
          let codeExecute = table.service(
            DevicePageRequest(
              kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
              address: base + 4096, write: false, execute: true),
            space: user)
          let codeWrite = table.service(
            DevicePageRequest(
              kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
              address: base + 4096, write: true, execute: false),
            space: user)
          let wrongPasid = table.service(
            DevicePageRequest(
              kind: .pageRequestInterface, device: 9, pasid: 5, process: 77,
              address: base, write: false, execute: false),
            space: user)
          guard dataRead != nil, dataWrite != nil, dataExecute == nil,
            codeExecute != nil, codeWrite == nil, wrongPasid == nil
          else { return false }

          var invalidations = 0
          var invalidationIdentityHeld = true
          let failedUnbind = table.unbind(binding) { device, pasid, process in
            invalidations += 1
            invalidationIdentityHeld = invalidationIdentityHeld
              && device == 9 && pasid == 4 && process == 77
            return false
          }
          let stillBound = table.service(
            DevicePageRequest(
              kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
              address: base, write: false, execute: false),
            space: user)
          guard !failedUnbind, stillBound != nil else { return false }
          let unbound = table.unbind(binding) { device, pasid, process in
            invalidations += 1
            return device == 9 && pasid == 4 && process == 77
          }
          let afterUnbind = table.service(
            DevicePageRequest(
              kind: .pageRequestInterface, device: 9, pasid: 4, process: 77,
              address: base, write: false, execute: false),
            space: user)
          let staleUnbind = table.unbind(binding) { _, _, _ in true }
          return unbound && afterUnbind == nil && !staleUnbind && invalidations == 2
            && invalidationIdentityHeld
        }
      }
    }
  }) else { return false }
  return outcome
}

// MARK: - Cases

func makeMemoryCopyOnWriteCase() -> HostedCase {
  HostedCase(
    key: "memory.cow", suite: HostedSuiteName.memory,
    title: "copy-on-write object snapshots"
  ) { context in
    guard let holds = context.onCPU(0, { memoryCopyOnWriteHolds() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    return memoryBehaviorOutcome(
      "copy-on-write", holds,
      pass: "clone writes copied exactly and untouched backing stayed shared",
      fail: "copy-on-write isolation, sharing or pinned lifetime was wrong")
  }
}

func makeMemoryFileMappingsCase() -> HostedCase {
  HostedCase(
    key: "memory.file", suite: HostedSuiteName.memory,
    title: "file mappings and private copy-on-write"
  ) { context in
    guard let holds = context.onCPU(0, { memoryFileMappingsHold() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    return memoryBehaviorOutcome(
      "file-mappings", holds,
      pass: "pager leases, atomic write upgrade, tail zeroing and private copies held",
      fail: "file backing, lease discipline or private copy-on-write was wrong")
  }
}

func makeMemoryCompressionSwapCase() -> HostedCase {
  HostedCase(
    key: "memory.compression-swap", suite: HostedSuiteName.memory,
    title: "compression ownership and encrypted shared swap restoration"
  ) { context in
    guard let holds = context.onCPU(0, { memoryCompressionHolds() && memorySwapHolds() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    return memoryBehaviorOutcome(
      "compression-swap", holds,
      pass: "compressed pages and encrypted swap publications restored exact bytes and ownership",
      fail: "compression, swap publication, restoration or owner reference behavior was wrong")
  }
}

func makeMemoryPurgeableJetsamCase() -> HostedCase {
  HostedCase(
    key: "memory.purge-jetsam", suite: HostedSuiteName.memory,
    title: "purgeable memory, jetsam ordering and limits"
  ) { context in
    guard let holds = context.onCPU(0, { memoryPurgeableAndJetsamHold() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    return memoryBehaviorOutcome(
      "purge-jetsam", holds,
      pass: "volatile discard and pressure jetsam ordering and limits held",
      fail: "volatile discard, victim order, footprint limit or jetsam evidence was wrong")
  }
}

func makeMemoryLargePagesCase() -> HostedCase {
  HostedCase(
    key: "memory.large-pages", suite: HostedSuiteName.memory,
    title: "transparent large-page promotion and splitting", cpuCount: 1
  ) { context in
    guard let holds = context.onCPU(0, { memoryLargePagesHold() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    return memoryBehaviorOutcome(
      "large-pages", holds,
      pass: "promotion required population and contiguity; overlapping translations split first",
      fail: "large-page promotion or split discipline was wrong")
  }
}

func makeMemoryTaggingPreservationCase() -> HostedCase {
  HostedCase(
    key: "memory.tags", suite: HostedSuiteName.memory,
    title: "memory-tag preservation across sharing and snapshots"
  ) { context in
    guard let holds = context.onCPU(0, { memoryTagPreservationHolds() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    return memoryBehaviorOutcome(
      "tags", holds,
      pass: "tags stayed exact across shared aliases, seals and copy-on-write snapshots",
      fail: "memory tags crossed, disappeared or ignored a shared seal")
  }
}

func makeMemorySharedVirtualAddressingCase() -> HostedCase {
  HostedCase(
    key: "memory.sva", suite: HostedSuiteName.memory,
    title: "shared virtual addressing permissions and unbind"
  ) { context in
    guard let holds = context.onCPU(0, { memorySharedVirtualAddressingHolds() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    return memoryBehaviorOutcome(
      "shared-virtual-addressing", holds,
      pass: "device bindings enforced process permissions and acknowledged unbind exactly",
      fail: "shared virtual address permissions, binding identity or unbind was wrong")
  }
}

/// The memory cases in catalog order.
func memoryCases() -> [HostedCase] {
  [
    makeMemoryCopyOnWriteCase(),
    makeMemoryFileMappingsCase(),
    makeMemoryCompressionSwapCase(),
    makeMemoryPurgeableJetsamCase(),
    makeMemoryLargePagesCase(),
    makeMemoryTaggingPreservationCase(),
    makeMemorySharedVirtualAddressingCase(),
    makeHostedTranslationInvalidationCase(),
    makeHostedSharedVirtualAddressingCase(),
  ]
}
