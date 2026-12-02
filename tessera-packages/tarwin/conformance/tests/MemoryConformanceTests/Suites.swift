import TarwinMM
import KCore
import Testing

// Spec §34.1 Memory and Allocator suite pins, exercised through the TarwinMM
// public surface. Where Encodings.swift pins hardware values, this file pins
// the normative behaviors of spec sections 8.3, 13 and 14: copy-on-write,
// file mappings, compression, swap, purgeable memory, jetsam ordering and
// limits, large pages, physical-memory ownership, tagging preservation,
// shared virtual addressing, type isolation, zeroing, quarantine and
// allocation failure behavior.

private struct TestBytes: ByteBuffer {
  var data: [UInt8]
  init(_ count: Int) { data = [UInt8](repeating: 0, count: count) }
  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
}


private final class ConformanceFilePager {
  let frame: UnsafeMutableRawPointer
  var references = 0
  var writer = false
  var nextToken: UInt64 = 1
  var activeTokens: [UInt64: Bool] = [:]

  init(bytes: [UInt8]) {
    frame = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    frame.initializeMemory(as: UInt8.self, repeating: 0, count: 4096)
    for (index, byte) in bytes.enumerated() {
      frame.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
    }
  }

  deinit { frame.deallocate() }

  func pin(object: UInt64, offset: UInt64, validBytes: UInt64, pageSize: UInt64, write: Bool)
    -> FilePageLease
  {
    guard object == 7, offset == 0, validBytes == 2, pageSize == 4096,
      !writer || write, (!write || references == 0)
    else { return FilePageLease(token: 0, physical: 0) }
    references += 1
    writer = write
    let token = nextToken
    nextToken += 1
    activeTokens[token] = write
    return FilePageLease(token: token, physical: UInt64(UInt(bitPattern: frame)))
  }

  func upgrade(_ token: UInt64) -> FilePageLease {
    guard activeTokens[token] == false, references == 1, !writer else {
      return FilePageLease(token: 0, physical: 0)
    }
    activeTokens[token] = true
    writer = true
    return FilePageLease(token: token, physical: UInt64(UInt(bitPattern: frame)))
  }

  func unpin(_ token: UInt64, dirty: Bool) {
    guard activeTokens.removeValue(forKey: token) != nil else { return }
    references -= 1
    if references == 0 { writer = false }
  }

  func byte(_ offset: Int) -> UInt8 {
    frame.load(fromByteOffset: offset, as: UInt8.self)
  }
}

private func withMemorySpace(
  objectCount: Int = 6, pageCapacity: Int = 4, pageSlots: Int = 9,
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

// MARK: - §34.1 Memory: copy-on-write

@Test func memorySuiteCopyOnWriteIsolatesCloneAndParent() {
  // §13.3 clone: a clone aliases its parent copy-on-write; writes through
  // either object are invisible through the other.
  withMemorySpace { space in
    guard let parent = space.create(kind: .anonymous, pages: 4) else {
      Issue.record("create")
      return
    }
    var inputByte = UInt8(44)
    let written = withUnsafeBytes(of: &inputByte) { space.write(parent, offset: 1, from: $0) }
    #expect(written)
    // Materialize page 1 in the parent so the clone aliases a resident frame.
    var tailByte = UInt8(77)
    let tailWritten = withUnsafeBytes(of: &tailByte) { space.write(parent, offset: 4097, from: $0) }
    #expect(tailWritten)
    guard let clone = space.clone(parent) else {
      Issue.record("clone")
      return
    }
    var cloneByte = UInt8(91)
    let cowWrite = withUnsafeBytes(of: &cloneByte) { space.write(clone, offset: 1, from: $0) }
    #expect(cowWrite)
    let out = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
    defer { out.deallocate() }
    out[0] = 0
    let output = UnsafeMutableRawBufferPointer(start: out, count: 1)
    let parentRead = space.read(parent, offset: 1, into: output)
    #expect(parentRead)
    #expect(out[0] == 44)
    out[0] = 0
    let cloneRead = space.read(clone, offset: 1, into: output)
    #expect(cloneRead)
    #expect(out[0] == 91)
    // Untouched pages still alias the parent (copy-on-write, not copy-on-clone).
    let tailShared = space.pageDebugState(clone, page: 1)?.shared
    let cowShared = space.pageDebugState(clone, page: 0)?.shared
    #expect(tailShared == true)
    #expect(cowShared == false)
  }
}

// MARK: - §34.1 Memory: file mappings

@Test func memorySuiteFileMappingsUsePagerAndPrivateCopyOnWrite() {
  // §13.3/§34.1: file mappings are pager-backed unified-cache memory, while a
  // clone is a private file mapping whose writes copy before they can diverge.
  withMemorySpace { space in
    let pager = ConformanceFilePager(bytes: [65, 66])
    let pin: FilePagePin = { object, offset, validBytes, pageSize, write in
      pager.pin(object: object, offset: offset, validBytes: validBytes, pageSize: pageSize, write: write)
    }
    let unpin: FilePageUnpin = { token, dirty in pager.unpin(token, dirty: dirty) }
    let upgrade: FilePageUpgrade = { token in pager.upgrade(token) }
    guard let file = space.create(kind: .file, pages: 1, fileObject: 7, fileSize: 2) else {
      Issue.record("file object")
      return
    }

    var compressedBytes = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 1)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 1)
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
    for i in 0..<32 { keyMemory[i] = UInt8(i &+ 1) }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
    let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4224)
    let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: 4224)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("swap key")
      return
    }
    compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
      compressedSlots.withUnsafeMutableBufferPointer { slotBuffer in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 88, storage: poolStorage, slots: slotBuffer)
          else {
            Issue.record("compressed pool")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let swapImage = [UInt8](repeating: 0, count: 4096)

          // A read fault is satisfied by the pager cache page itself and may
          // publish only a read-only translation.
          let readFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              file, page: 0, writable: false, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(readFault == .mapReadOnly)

          guard let clone = space.clone(file) else {
            Issue.record("private file mapping clone")
            return
          }
          // The clone starts through the same file cache page, but a writable
          // fault copies it into private anonymous memory before publication.
          let cloneWriteFault = swapImage.withUnsafeBufferPointer { image in
            space.resolveFault(
              clone, page: 0, writable: true, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          #expect(cloneWriteFault == .mapWritable)
          var cloneByte = UInt8(68)
          let cloneWrite = withUnsafeBytes(of: &cloneByte) { space.write(clone, offset: 1, from: $0) }
          #expect(cloneWrite)

          // The shared mapping must upgrade its read lease atomically before
          // write access; it never fabricates anonymous memory for itself.
          var parentByte = UInt8(67)
          let parentWrite = withUnsafeBytes(of: &parentByte) { input in
            swapImage.withUnsafeBufferPointer { image in
              space.write(
                file, offset: 1, from: input, frameScratch: scratch,
                compressedPool: &pool, ledger: &ledger, key: swapKey,
                swapInput: { _ in UnsafeRawBufferPointer(image) },
                compressedScratch: secondScratch, nonceScratch: nonceScratch,
                pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
            }
          }
          #expect(parentWrite)
          #expect(pager.byte(1) == 67)

          let parentOut = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
          let cloneOut = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
          defer {
            parentOut.deallocate()
            cloneOut.deallocate()
          }
          parentOut[0] = 0
          cloneOut[0] = 0
          let parentBuffer = UnsafeMutableRawBufferPointer(start: parentOut, count: 1)
          let cloneBuffer = UnsafeMutableRawBufferPointer(start: cloneOut, count: 1)
          let parentRead = swapImage.withUnsafeBufferPointer { image in
            space.read(
              file, offset: 1, into: parentBuffer, frameScratch: scratch,
              compressedPool: &pool, ledger: &ledger, key: swapKey,
              swapInput: { _ in UnsafeRawBufferPointer(image) },
              compressedScratch: secondScratch, nonceScratch: nonceScratch,
              pinFilePage: pin, unpinFilePage: unpin, upgradeFilePage: upgrade)
          }
          let cloneRead = space.read(clone, offset: 1, into: cloneBuffer)
          #expect(parentRead && cloneRead)
          // Unified cache write-through and private-file COW are both visible:
          // the parent changed the cache page, while the clone kept its copy.
          #expect(parentOut[0] == 67)
          #expect(cloneOut[0] == 68)
        }
      }
    }
  }
}

// MARK: - §34.1 Memory: compression

@Test func memorySuiteCompressionRoundTripPreservesPageAndTags() {
  // §13.6: memory tags are compressed alongside their pages, so the compressed
  // unit is the page plus its tag bytes and both must survive the round trip.
  // One 4-bit MTE tag per 16-byte granule is packed two tags per byte.
  let tagBytes = 4096 / 32
  #expect(4096 + tagBytes == Int(frameBytes(4096, tagged: true)))
  var input = TestBytes(4096 + tagBytes)
  for i in 0..<4096 { input.putByte(UInt64(i), value: UInt8(i % 7)) }
  for i in 0..<tagBytes { input.putByte(UInt64(4096 + i), value: UInt8(0xa0 + (i % 16))) }
  var packed = TestBytes(4400)
  var restored = TestBytes(4096 + tagBytes)
  let scratch = UnsafeMutablePointer<UInt16>.allocate(capacity: 4096)
  defer { scratch.deallocate() }
  let scratchBuffer = UnsafeMutableBufferPointer(start: scratch, count: 4096)
  guard var table = PageMatchTable(scratchBuffer) else {
    Issue.record("match table")
    return
  }
  let result = compressPage(input, output: &packed, table: &table)
  #expect(result.ok)
  #expect(result.count < UInt64(4096 + tagBytes))
  #expect(decompressPage(packed, stored: result.count, output: &restored, logical: UInt64(4096 + tagBytes)))
  for i in 0..<4096 { #expect(restored.byteAt(UInt64(i)) == UInt8(i % 7)) }
  for i in 0..<tagBytes { #expect(restored.byteAt(UInt64(4096 + i)) == UInt8(0xa0 + (i % 16))) }
}

@Test func memorySuiteReclaimCodecIsLz4AndCompactorCodecIsZstdLevel1() {
  var workspace = ZstdWorkspace()
  // §13.6: LZ4 on the reclaim path, zstd level 1 for the background compactor.
  // Pin the zstd frame magic and the level-1 single-segment wire shape.
  var input = TestBytes(64)
  for i in 0..<64 { input.putByte(UInt64(i), value: UInt8(i % 3)) }
  var packed = TestBytes(128)
  var restored = TestBytes(64)
  let scratch = UnsafeMutablePointer<UInt16>.allocate(capacity: 4096)
  defer { scratch.deallocate() }
  let scratchBuffer = UnsafeMutableBufferPointer(start: scratch, count: 4096)
  guard var table = PageMatchTable(scratchBuffer) else {
    Issue.record("match table")
    return
  }
  let result = zstdLevel1Compress(input, output: &packed, table: &table, workspace: &workspace)
  #expect(result.ok)
  // zstd frame magic 0xfd2fb528 little-endian.
  #expect(packed.byteAt(0) == 0x28 && packed.byteAt(1) == 0xb5)
  #expect(packed.byteAt(2) == 0x2f && packed.byteAt(3) == 0xfd)
  #expect(zstdDecompress(packed, stored: result.count, output: &restored, logical: 64))
  for i in 0..<64 { #expect(restored.byteAt(UInt64(i)) == UInt8(i % 3)) }
}

@Test func memorySuiteTaggingPreservedThroughCompressionAndRestore() {
  // §13.6/§13.11: memory tags are compressed alongside their pages and
  // restored on fault — the object-level round trip, not just the codec.
  withMemorySpace { space in
    guard let object = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("create")
      return
    }
    var pattern = [UInt8](repeating: 0, count: 4096)
    for i in pattern.indices { pattern[i] = UInt8(i % 7) }
    let written = pattern.withUnsafeBytes { space.write(object, offset: 0, from: $0) }
    #expect(written)
    let tagSet = space.setMemoryTag(object, page: 0, granule: 0, tag: 5)
    #expect(tagSet)
    let frameLength = Int(frameBytes(4096, tagged: true))
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: frameLength)
    defer { scratchMemory.deallocate() }
    let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: frameLength)
    var backing = [UInt8](repeating: 0, count: 4096)
    var slots = [CompressedSlot](repeating: CompressedSlot(), count: 2)
    let tableMemory = UnsafeMutablePointer<UInt16>.allocate(capacity: 4096)
    defer { tableMemory.deallocate() }
    let tableBuffer = UnsafeMutableBufferPointer(start: tableMemory, count: 4096)
    backing.withUnsafeMutableBufferPointer { poolBytes in
      slots.withUnsafeMutableBufferPointer { poolSlots in
        guard var pool = CompressedSegment(identity: 1, storage: poolBytes, slots: poolSlots),
          var table = PageMatchTable(tableBuffer)
        else {
          Issue.record("pool setup")
          return
        }
        let compressed = space.compressPage(object, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
        #expect(compressed)
        let compressedState = space.pageCompressed(object, page: 0)
        #expect(compressedState == true)
        let restored = space.decompressPage(object, page: 0, scratch: scratch, pool: &pool)
        #expect(restored)
        // Page contents survive compression exactly.
        var readBack = [UInt8](repeating: 0, count: 4096)
        let readOK = readBack.withUnsafeMutableBytes { space.read(object, offset: 0, into: $0) }
        #expect(readOK)
        #expect(readBack == pattern)
        // §13.11: the tag survives compression with its page.
        let tagAfter = space.memoryTag(object, page: 0, granule: 0)
        #expect(tagAfter == 5)
      }
    }
  }
}

// MARK: - §34.1 Memory: swap

@Test func memorySuiteSwapDeviceClassPolicy() {
  // §13.7: phones, tablets, consoles and home devices never swap.
  #expect(!swapAllowed(.phone))
  #expect(!swapAllowed(.tablet))
  #expect(!swapAllowed(.console))
  #expect(!swapAllowed(.homeDevice))
  #expect(swapAllowed(.laptop))
  #expect(swapAllowed(.desktop))
  #expect(swapAllowed(.server))
}

@Test func memorySuiteSwapEncryptionIsEphemeralAndNonced() {
  // §13.7: encrypted with a per-boot ephemeral key; nonces are monotonic per
  // boot key so ciphertext is never published under a reused nonce.
  let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
  let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
  let byteMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 130)
  defer {
    keyMemory.deallocate()
    nonceMemory.deallocate()
    byteMemory.deallocate()
  }
  for i in 0..<32 { keyMemory[i] = UInt8(i &+ 1) }
  for i in 0..<130 { byteMemory[i] = UInt8((i * 7) & 255) }
  let key = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
  let nonce = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
  let bytes = UnsafeMutableBufferPointer(start: byteMemory, count: 130)
  guard swapNonceBytes(1, output: nonce), let swapKey = BootSwapKey(key: key) else {
    Issue.record("key setup")
    return
  }
  var original = [UInt8](repeating: 0, count: 130)
  for i in 0..<130 { original[i] = bytes[i] }
  let encrypted = swapKey.apply(bytes: bytes, nonce: nonce, counter: 1)
  #expect(encrypted)
  #expect(!(0..<130).allSatisfy { bytes[$0] == original[$0] })
  let decrypted = swapKey.apply(bytes: bytes, nonce: nonce, counter: 1)
  #expect(decrypted)
  #expect((0..<130).allSatisfy { bytes[$0] == original[$0] })
}

@Test func memorySuiteSwapRoundTripRestoresBytesAndTags() {
  // §13.7/§13.11: a compressed page written to the encrypted swap file is
  // ciphertext in the image, and swap-in restores bytes and memory tags.
  withMemorySpace(objectCount: 4, pageCapacity: 2, pageSlots: 6) { space in
    guard let object = space.create(kind: .anonymous, pages: 1) else {
      Issue.record("create")
      return
    }
    var pattern = [UInt8](repeating: 0x51, count: 4096)
    let written = pattern.withUnsafeBytes { space.write(object, offset: 0, from: $0) }
    #expect(written)
    let tagSet = space.setMemoryTag(object, page: 0, granule: 0, tag: 9)
    #expect(tagSet)
    let frameLength = Int(frameBytes(4096, tagged: true))
    let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: frameLength)
    let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: frameLength)
    let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
    let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
    defer {
      scratchMemory.deallocate()
      secondScratchMemory.deallocate()
      nonceMemory.deallocate()
      keyMemory.deallocate()
    }
    for i in 0..<32 { keyMemory[i] = UInt8(i &+ 3) }
    let keyBuffer = UnsafeMutableBufferPointer(start: keyMemory, count: 32)
    guard let swapKey = BootSwapKey(key: keyBuffer) else {
      Issue.record("key")
      return
    }
    let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: frameLength)
    let secondScratch = UnsafeMutableBufferPointer(start: secondScratchMemory, count: frameLength)
    let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
    var backing = [UInt8](repeating: 0, count: 4096)
    var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 2)
    var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
    var swapImage = [UInt8](repeating: 0, count: 4096)
    let tableMemory = UnsafeMutablePointer<UInt16>.allocate(capacity: 4096)
    defer { tableMemory.deallocate() }
    let tableBuffer = UnsafeMutableBufferPointer(start: tableMemory, count: 4096)
    backing.withUnsafeMutableBufferPointer { poolBytes in
      compressedSlots.withUnsafeMutableBufferPointer { poolSlots in
        swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
          guard var pool = CompressedSegment(identity: 3, storage: poolBytes, slots: poolSlots),
            var table = PageMatchTable(tableBuffer)
          else {
            Issue.record("pool setup")
            return
          }
          var ledger = SwapLedger(slots: swapSlotBuffer)
          let compressed = space.compressPage(
            object, page: 0, tagged: true, scratch: scratch, pool: &pool, table: &table)
          #expect(compressed)
          // §13.7 swaps the compressed pool's cold segments even when a
          // copy-on-write clone shares the immutable compressed block: every
          // owner is retargeted to the same encrypted publication.
          guard let clone = space.clone(object, compressedPool: &pool, swapLedger: &ledger) else {
            Issue.record("clone")
            return
          }
          let swappedOut = swapImage.withUnsafeMutableBufferPointer { image in
            space.swapOutCompressedPage(
              object, page: 0, ledger: &ledger, key: swapKey, pool: &pool,
              compressedScratch: scratch, swapOutput: { _ in image }, nonceScratch: nonceScratch)
          }
          #expect(swappedOut)
          let backingState = space.faultBacking(object, page: 0)
          let cloneBackingState = space.faultBacking(clone, page: 0)
          #expect(backingState == .swapped)
          #expect(cloneBackingState == .swapped)
          // §13.7: plaintext never reaches the swap image.
          var longestRun = 0
          var run = 0
          for byte in swapImage {
            run = byte == 0x51 ? run + 1 : 0
            longestRun = max(longestRun, run)
          }
          #expect(longestRun < 64)
          #expect(swapImage.contains { $0 != 0 })
          // Swap-in restores bytes and tags through the encrypted round trip.
          let swappedIn = swapImage.withUnsafeBufferPointer { image in
            space.swapInPage(
              object, page: 0, ledger: &ledger, key: swapKey,
              swapInput: UnsafeRawBufferPointer(image),
              frameScratch: scratch, compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          #expect(swappedIn)
          let residentBacking = space.faultBacking(object, page: 0)
          #expect(residentBacking == .resident)
          var readBack = [UInt8](repeating: 0, count: 4096)
          let readOK = readBack.withUnsafeMutableBytes { space.read(object, offset: 0, into: $0) }
          #expect(readOK)
          #expect(readBack == pattern)
          let tagAfter = space.memoryTag(object, page: 0, granule: 0)
          #expect(tagAfter == 9)
          // Restoring the first owner retired only one reference. The clone's
          // shared encrypted publication remains available and restores the
          // same bytes independently.
          let cloneStillSwapped = space.faultBacking(clone, page: 0)
          #expect(cloneStillSwapped == .swapped)
          let cloneSwappedIn = swapImage.withUnsafeBufferPointer { image in
            space.swapInPage(
              clone, page: 0, ledger: &ledger, key: swapKey,
              swapInput: UnsafeRawBufferPointer(image),
              frameScratch: scratch, compressedScratch: secondScratch, nonceScratch: nonceScratch)
          }
          #expect(cloneSwappedIn)
          var cloneByte: UInt8 = 0
          let cloneRead = withUnsafeMutableBytes(of: &cloneByte) {
            space.read(clone, offset: 0, into: $0)
          }
          let cloneTagAfter = space.memoryTag(clone, page: 0, granule: 0)
          #expect(cloneRead && cloneByte == 0x51 && cloneTagAfter == 9)
        }
      }
    }
  }
}

// MARK: - §34.1 Memory: purgeable memory

@Test func memorySuitePurgeableVolatilityReporting() {
  // §13.8: volatile pages may be discarded under pressure; marking
  // non-volatile reports whether they survived.
  var state = PurgeState(isVolatile: false, lost: false)
  #expect(!mayDiscard(state, pinCount: 0))
  makeVolatile(&state)
  #expect(mayDiscard(state, pinCount: 0))
  // Pinned volatile pages are never discarded.
  #expect(!mayDiscard(state, pinCount: 1))
  noteDiscard(&state)
  #expect(!makeNonvolatile(&state))
  // No discard in the epoch means the contents survived.
  var intact = PurgeState(isVolatile: true, lost: false)
  #expect(makeNonvolatile(&intact))
  // Discard notes outside a volatile epoch are not losses.
  var quiet = PurgeState(isVolatile: false, lost: false)
  noteDiscard(&quiet)
  #expect(!quiet.lost)
}

@Test func memorySuiteVolatileDiscardInObjectSpace() {
  withMemorySpace { space in
    guard let object = space.create(kind: .anonymous, pages: 2) else {
      Issue.record("create")
      return
    }
    var byte = UInt8(7)
    let seeded = withUnsafeBytes(of: &byte) { space.write(object, offset: 0, from: $0) }
    #expect(seeded)
    let volatileMarked = space.markPurgeable(object, volatile: true)
    #expect(volatileMarked == true)
    let discarded = space.discardVolatile(object)
    #expect(discarded >= 1)
    // §13.8: the non-volatile transition reports the loss.
    let survived = space.markPurgeable(object, volatile: false)
    #expect(survived == false)
  }
}

// MARK: - §34.1 Memory: jetsam ordering and limits

@Test func memorySuiteJetsamVictimOrdering() {
  // §13.10.3: lowest band first, largest footprint first within a band.
  let cached = PressureCandidate(koid: 10, band: 0, bytes: 100)
  let background = PressureCandidate(koid: 20, band: 2, bytes: 9000)
  #expect(selectVictim(cached, next: background).koid == 10)
  let bigger = PressureCandidate(koid: 11, band: 0, bytes: 200)
  #expect(selectVictim(cached, next: bigger).koid == 11)
  // §13.10.5: system-critical processes are invisible to victim selection.
  let critical = PressureCandidate(koid: 30, band: 6, bytes: UInt64.max)
  #expect(selectVictim(noCandidate(), next: critical).koid == 0)
  #expect(selectVictim(cached, next: critical).koid == 10)
}

@Test func memorySuiteJetsamActionAndPanicMisconfigured() {
  // §13.10.3: jetsam runs only when free memory is at or below the critical
  // threshold; §13.10.5: no eligible victim panics rather than killing a
  // system-critical process.
  let victim = PressureCandidate(koid: 10, band: 0, bytes: 100)
  #expect(jetsamAction(freeMemory: 2000, criticalThreshold: 1000, victim: victim) == .none)
  #expect(jetsamAction(freeMemory: 1000, criticalThreshold: 1000, victim: victim) == .terminate(10))
  #expect(jetsamAction(freeMemory: 500, criticalThreshold: 1000, victim: noCandidate()) == .panicMisconfigured)
}

@Test func memorySuiteFootprintLimitTermination() {
  // §13.10.4: exceeding the per-device-class footprint limit terminates the
  // process; system-critical band is exempt.
  #expect(exceedsFootprint(0, bytes: 101, limit: 100))
  #expect(!exceedsFootprint(0, bytes: 100, limit: 100))
  #expect(!exceedsFootprint(6, bytes: UInt64.max, limit: 100))
}

@Test func memorySuiteJetsamTerminationPreflightsEventCapacity() {
  // §13.10.3/4: every jetsam termination must have a jetsam event. When the
  // fixed evidence ledger is full, enforcement fails before termination rather
  // than creating a termination that can never be recorded.
  var storage = [JetsamEvent](repeating: JetsamEvent(), count: 1)
  storage.withUnsafeMutableBufferPointer { entries in
    var ledger = JetsamEventLedger(entries: entries)
    #expect(ledger.record(koid: 6, band: 0, bytes: 100, reason: .memoryPressure) == 1)
    var terminations = 0
    let outcome = enforceFootprintLimit(
      PressureCandidate(koid: 7, band: 1, bytes: 200), limit: 100,
      events: &ledger
    ) { _ in
      terminations += 1
      return true
    }
    #expect(outcome == .eventRecordingFailed(7))
    #expect(terminations == 0)
    #expect(ledger.count() == 1)
  }
}

@Test func memorySuiteJetsamEventLedgerIsMonotonicAndFailsClosed() {
  let entriesMemory = UnsafeMutablePointer<JetsamEvent>.allocate(capacity: 2)
  defer { entriesMemory.deallocate() }
  let entries = UnsafeMutableBufferPointer(start: entriesMemory, count: 2)
  var ledger = JetsamEventLedger(entries: entries)
  // §13.10.4: footprint-limit events carry that reason.
  guard let first = ledger.record(koid: 7, band: 0, bytes: 500, reason: .footprintLimit) else {
    Issue.record("first record")
    return
  }
  guard let second = ledger.record(koid: 8, band: 1, bytes: 300, reason: .memoryPressure) else {
    Issue.record("second record")
    return
  }
  #expect(second > first)
  #expect(ledger.event(first)?.reason == .footprintLimit)
  #expect(ledger.event(second)?.koid == 8)
  // A full ledger refuses new evidence rather than rewriting older events.
  #expect(ledger.record(koid: 9, band: 0, bytes: 1, reason: .memoryPressure) == nil)
  #expect(ledger.count() == 2)
}

@Test func memorySuitePressureSignallingOrder() {
  // §13.10.2: pressure is signalled starting with the lowest bands;
  // system-critical processes receive none.
  #expect(pressureSignalRank(0) == 0)
  #expect(pressureSignalRank(5) == 5)
  #expect(pressureSignalRank(6) == nil)
  for band: UInt8 in 0..<5 {
    #expect((pressureSignalRank(band) ?? 0) < (pressureSignalRank(band + 1) ?? 0))
  }
}

@Test func memorySuiteReclamationOrder() {
  // §13.10.3 / MM-028: purge, then compression, then swap where allowed;
  // exhausted is the exact jetsam precondition.
  #expect(reclaimMechanism(volatileAvailable: true, compressibleAvailable: true, swappableAvailable: true, device: .server) == .purgeVolatile)
  #expect(reclaimMechanism(volatileAvailable: false, compressibleAvailable: true, swappableAvailable: true, device: .server) == .compress)
  #expect(reclaimMechanism(volatileAvailable: false, compressibleAvailable: false, swappableAvailable: true, device: .server) == .swap)
  // On a phone swap never substitutes for compression.
  #expect(reclaimMechanism(volatileAvailable: false, compressibleAvailable: false, swappableAvailable: true, device: .phone) == .exhausted)
  #expect(reclaimMechanism(volatileAvailable: false, compressibleAvailable: false, swappableAvailable: false, device: .server) == .exhausted)
}

@Test func memorySuiteFootprintComposition() {
  // §13.13: resident private + compressed at compressed size + GPU + kernel.
  #expect(footprint(100, compressedStored: 50, gpu: 25, kernel: 10) == 185)
  #expect(footprint(0, compressedStored: 0, gpu: 0, kernel: 0) == 0)
}

// MARK: - §34.1 Memory: large pages

@Test func memorySuiteLargePageSizesAreSpecExact() {
  // §13.2.
  #expect(largePageSize(.aarch64, kind: .aarch64Contiguous2MiB) == 2 * 1024 * 1024)
  #expect(largePageSize(.aarch64, kind: .aarch64Block32MiB) == 32 * 1024 * 1024)
  #expect(largePageSize(.aarch64, kind: .aarch64Direct64GiB) == 64 * 1024 * 1024 * 1024)
  #expect(largePageSize(.x64, kind: .x64Page2MiB) == 2 * 1024 * 1024)
  #expect(largePageSize(.x64, kind: .x64Page1GiB) == 1024 * 1024 * 1024)
  #expect(largePageSize(.rv64, kind: .rv64Napot64KiB) == 64 * 1024)
  #expect(largePageSize(.rv64, kind: .rv64Page2MiB) == 2 * 1024 * 1024)
  #expect(largePageSize(.rv64, kind: .rv64Page1GiB) == 1024 * 1024 * 1024)
  // Cross-architecture kinds are never valid.
  #expect(largePageSize(.x64, kind: .aarch64Contiguous2MiB) == 0)
  #expect(largePageSize(.aarch64, kind: .rv64Napot64KiB) == 0)
}

@Test func memorySuiteLargePagePromotionRequiresAlignedFullUniform() {
  // §13.2: transparent use only when the mapping is aligned and fully
  // populated with uniform permissions.
  let base: UInt64 = 2 * 1024 * 1024
  let size: UInt64 = 2 * 1024 * 1024
  #expect(canPromoteLargePage(
    architecture: .x64, kind: .x64Page2MiB, mappingBase: 0, mappingSize: 4 * size,
    largeBase: base, populatedBytes: size, uniformPermissions: true))
  // Partially populated.
  #expect(!canPromoteLargePage(
    architecture: .x64, kind: .x64Page2MiB, mappingBase: 0, mappingSize: 4 * size,
    largeBase: base, populatedBytes: size - 4096, uniformPermissions: true))
  // Misaligned.
  #expect(!canPromoteLargePage(
    architecture: .x64, kind: .x64Page2MiB, mappingBase: 0, mappingSize: 4 * size,
    largeBase: base + 4096, populatedBytes: size, uniformPermissions: true))
  // Non-uniform permissions.
  #expect(!canPromoteLargePage(
    architecture: .x64, kind: .x64Page2MiB, mappingBase: 0, mappingSize: 4 * size,
    largeBase: base, populatedBytes: size, uniformPermissions: false))
  // Outside the mapping.
  #expect(!canPromoteLargePage(
    architecture: .x64, kind: .x64Page2MiB, mappingBase: 8 * size, mappingSize: size,
    largeBase: base, populatedBytes: size, uniformPermissions: true))
  // §13.2 reserves the 64 GiB aarch64 block form for the kernel direct map;
  // it is never an anonymous/file-cache transparent promotion candidate.
  let directBlock = UInt64(64) * 1024 * 1024 * 1024
  #expect(!canPromoteLargePage(
    architecture: .aarch64, kind: .aarch64Direct64GiB, mappingBase: 0,
    mappingSize: directBlock, largeBase: 0, populatedBytes: directBlock,
    uniformPermissions: true))
}

// MARK: - §34.1 Memory: tagging preservation and modes

@Test func memorySuiteTagModeSelection() {
  // §13.11: synchronous for system processes, drivers and development builds;
  // asymmetric for applications.
  #expect(userTagCheckMode(mte: true, systemProcess: true, driver: false, developmentBuild: false) == .synchronous)
  #expect(userTagCheckMode(mte: true, systemProcess: false, driver: true, developmentBuild: false) == .synchronous)
  #expect(userTagCheckMode(mte: true, systemProcess: false, driver: false, developmentBuild: true) == .synchronous)
  #expect(userTagCheckMode(mte: true, systemProcess: false, driver: false, developmentBuild: false) == .asymmetric)
  // Without MTE there is no tag mode to enable.
  #expect(userTagCheckMode(mte: false, systemProcess: true, driver: false, developmentBuild: false) == nil)
}

// MARK: - §34.1 Memory: randomization

@Test func memorySuiteRandomizationEntropyIsSpecExact() {
  // §13.9: the table gives the same entropy on all three reference ISAs.
  #expect(requiredRandomEntropy(.executableImage) == 28)
  #expect(requiredRandomEntropy(.frameworkImage) == 28)
  #expect(requiredRandomEntropy(.stack) == 30)
  #expect(requiredRandomEntropy(.heapSpan) == 30)
  #expect(requiredRandomEntropy(.gpuAddressSpace) == 24)
  #expect(requiredRandomEntropy(.kernelImage) == 18)
  #expect(validRandomDraw(.stack, entropyBits: 30, draw: (1 << 30) - 1))
  #expect(!validRandomDraw(.stack, entropyBits: 30, draw: 1 << 30))
  #expect(!validRandomDraw(.stack, entropyBits: 28, draw: 0))
}

// MARK: - §34.1 Memory: address space geometry and mapping rules

@Test func memorySuiteAddressSpaceGeometry() {
  // §13.1: 16 KiB pages on aarch64, 4 KiB on x64/rv64; 2^47 user ranges with
  // four translation levels on every reference ISA.
  #expect(validUserAddressWidth(.aarch64, userBits: 47))
  #expect(validUserAddressWidth(.x64, userBits: 47))
  #expect(validUserAddressWidth(.rv64, userBits: 47))
  #expect(addressTranslationLevels(.aarch64, userBits: 47) == 4)
  #expect(addressTranslationLevels(.x64, userBits: 47) == 4)
  #expect(addressTranslationLevels(.rv64, userBits: 47) == 4)
}

@Test func memorySuiteNoWritableExecutableMappingExists() {
  // §13.4.1: read-write-execute does not exist; read-execute requires a code
  // object and the Execute right.
  withMemorySpace { space in
    var mappings = [MappingRecord](repeating: MappingRecord(), count: 8)
    var reservations = [ReservationRecord](repeating: ReservationRecord(), count: 4)
    var userIndex = UserAddressSpaceIndex()
    mappings.withUnsafeMutableBufferPointer { mappingBuffer in
      reservations.withUnsafeMutableBufferPointer { reservationBuffer in
        guard let user = UserAddressSpace(
          mappings: mappingBuffer, reservations: reservationBuffer, index: &userIndex,
          architecture: .x64, userBits: 47)
        else {
          Issue.record("address space setup")
          return
        }
        guard let anonymous = space.create(kind: .anonymous, pages: 2) else {
          Issue.record("anonymous object")
          return
        }
        // Anonymous memory is never executable, even with the Execute right.
        let execAnon = user.map(
          space: space, object: anonymous, objectOffset: 0, size: 4096,
          fixedBase: nil, dynamicBase: 0x1_0000_0000, protection: .readExecute,
          writeRight: false, executeRight: true)
        #expect(execAnon == nil)
        // Read-write without the write right is refused.
        let writeNoRight = user.map(
          space: space, object: anonymous, objectOffset: 0, size: 4096,
          fixedBase: nil, dynamicBase: 0x1_0000_0000, protection: .readWrite,
          writeRight: false, executeRight: false)
        #expect(writeNoRight == nil)
        // Ordinary read-write with the right succeeds.
        let valid = user.map(
          space: space, object: anonymous, objectOffset: 0, size: 4096,
          fixedBase: nil, dynamicBase: 0x1_0000_0000, protection: .readWrite,
          writeRight: true, executeRight: false)
        #expect(valid == 0x1_0000_0000)
      }
    }
  }
}

@Test func memorySuiteReadExecuteRequiresSealedCodeObjectAndRight() {
  // §13.4.1: read-execute requires a code object and the Execute right; code
  // is the only mappable-executable kind.
  withMemorySpace { space in
    var mappings = [MappingRecord](repeating: MappingRecord(), count: 8)
    var reservations = [ReservationRecord](repeating: ReservationRecord(), count: 4)
    var userIndex = UserAddressSpaceIndex()
    mappings.withUnsafeMutableBufferPointer { mappingBuffer in
      reservations.withUnsafeMutableBufferPointer { reservationBuffer in
        guard let user = UserAddressSpace(
          mappings: mappingBuffer, reservations: reservationBuffer, index: &userIndex,
          architecture: .x64, userBits: 47)
        else {
          Issue.record("address space setup")
          return
        }
        guard let code = space.create(kind: .code, pages: 1) else {
          Issue.record("code object")
          return
        }
        // Unsealed code is never executable: the compile service seals memory
        // before it becomes mappable-executable.
        let unsealed = user.map(
          space: space, object: code, objectOffset: 0, size: 4096,
          fixedBase: nil, dynamicBase: 0x1_0000_0000, protection: .readExecute,
          writeRight: false, executeRight: true)
        #expect(unsealed == nil)
        let sealed = space.seal(code)
        #expect(sealed)
        // Sealed code without the Execute right is still refused.
        let noRight = user.map(
          space: space, object: code, objectOffset: 0, size: 4096,
          fixedBase: nil, dynamicBase: 0x1_0000_0000, protection: .readExecute,
          writeRight: false, executeRight: false)
        #expect(noRight == nil)
        // Sealed code with the Execute right maps read-execute.
        let valid = user.map(
          space: space, object: code, objectOffset: 0, size: 4096,
          fixedBase: nil, dynamicBase: 0x1_0000_0000, protection: .readExecute,
          writeRight: false, executeRight: true)
        #expect(valid == 0x1_0000_0000)
        // A sealed object accepts no further writes by anyone (§13.3).
        var byte = UInt8(1)
        let sealedWrite = withUnsafeBytes(of: &byte) { space.write(code, offset: 0, from: $0) }
        #expect(!sealedWrite)
      }
    }
  }
}

@Test func memorySuiteFixedMappingOnlyInsideReservation() {
  // §13.4.3: fixed-address mapping is allowed only inside a reserved range.
  withMemorySpace { space in
    var mappings = [MappingRecord](repeating: MappingRecord(), count: 8)
    var reservations = [ReservationRecord](repeating: ReservationRecord(), count: 4)
    var userIndex = UserAddressSpaceIndex()
    mappings.withUnsafeMutableBufferPointer { mappingBuffer in
      reservations.withUnsafeMutableBufferPointer { reservationBuffer in
        guard let user = UserAddressSpace(
          mappings: mappingBuffer, reservations: reservationBuffer, index: &userIndex,
          architecture: .x64, userBits: 47)
        else {
          Issue.record("address space setup")
          return
        }
        guard let object = space.create(kind: .anonymous, pages: 2) else {
          Issue.record("object")
          return
        }
        let unreserved = user.map(
          space: space, object: object, objectOffset: 0, size: 4096,
          fixedBase: 0x2_0000_0000, dynamicBase: 0, protection: .readWrite,
          writeRight: true, executeRight: false)
        #expect(unreserved == nil)
        let reservedRange = user.reserve(base: 0x2_0000_0000, size: 2 * 4096)
        #expect(reservedRange)
        let reserved = user.map(
          space: space, object: object, objectOffset: 0, size: 4096,
          fixedBase: 0x2_0000_0000, dynamicBase: 0, protection: .readWrite,
          writeRight: true, executeRight: false)
        #expect(reserved == 0x2_0000_0000)
      }
    }
  }
}

// MARK: - §34.1 Memory: shared virtual addressing

@Test func memorySuiteSharedVirtualAddressingUsesCpuPermissions() {
  // §13.12: device page requests are serviced like CPU faults with the same
  // permissions, bound to the process of the PASID binding.
  withMemorySpace { space in
    var mappings = [MappingRecord](repeating: MappingRecord(), count: 8)
    var reservations = [ReservationRecord](repeating: ReservationRecord(), count: 4)
    var userIndex = UserAddressSpaceIndex()
    var bindings = [SharedVirtualBinding](repeating: SharedVirtualBinding(), count: 4)
    var svaIndex = SharedVirtualAddressingIndex()
    mappings.withUnsafeMutableBufferPointer { mappingBuffer in
      reservations.withUnsafeMutableBufferPointer { reservationBuffer in
        bindings.withUnsafeMutableBufferPointer { bindingBuffer in
          guard let user = UserAddressSpace(
            mappings: mappingBuffer, reservations: reservationBuffer, index: &userIndex,
            architecture: .x64, userBits: 47)
          else {
            Issue.record("address space setup")
            return
          }
          let table = SharedVirtualAddressingTable(bindings: bindingBuffer, index: &svaIndex)
          guard let object = space.create(kind: .anonymous, pages: 1),
            let binding = table.bind(device: 1, pasid: 9, process: 77),
            user.map(
              space: space, object: object, objectOffset: 0, size: 4096,
              fixedBase: nil, dynamicBase: 0x1_0000_0000, protection: .readWrite,
              writeRight: true, executeRight: false) != nil
          else {
            Issue.record("binding setup")
            return
          }
          let readRequest = DevicePageRequest(
            kind: .pageRequestInterface, device: 1, pasid: 9, process: 77,
            address: 0x1_0000_0000, write: false, execute: false)
          let served = table.service(readRequest, space: user)
          #expect(served != nil)
          // The translation permission is exactly the CPU mapping permission.
          #expect(served?.protection == .readWrite)
          // The wrong process identity is never serviced.
          let alien = DevicePageRequest(
            kind: .pageRequestInterface, device: 1, pasid: 9, process: 78,
            address: 0x1_0000_0000, write: false, execute: false)
          let alienServed = table.service(alien, space: user)
          #expect(alienServed == nil)
          // An unbound PASID is never serviced.
          let unbound = DevicePageRequest(
            kind: .pageRequestInterface, device: 1, pasid: 10, process: 77,
            address: 0x1_0000_0000, write: false, execute: false)
          let unboundServed = table.service(unbound, space: user)
          #expect(unboundServed == nil)
          _ = binding
        }
      }
    }
  }
}

// MARK: - §8.3 kernel stacks

@Test func memorySuiteKernelStackLayoutIsSpecExact() {
  // §8.3: 32 KiB on aarch64, 24 KiB on x64/rv64, guard below, shadow beside,
  // 80% build budget.
  #expect(kernelStackBytes(for: .aarch64) == 32768)
  #expect(kernelStackBytes(for: .x64) == 24576)
  #expect(kernelStackBytes(for: .rv64) == 24576)
  #expect(kernelStackPageBytes(for: .aarch64) == 16384)
  #expect(kernelStackPageBytes(for: .x64) == 4096)
  #expect(kernelStackDepthBudgetBytes(for: .aarch64) == 32768 * 4 / 5)
  #expect(kernelStackDepthWithinBudget(.x64, measuredBytes: 24576 * 4 / 5))
  #expect(!kernelStackDepthWithinBudget(.x64, measuredBytes: 24576 * 4 / 5 + 1))
  guard let extent = KernelStackExtent(architecture: .x64, base: 0x10_0000, shadowBytes: 4096) else {
    Issue.record("extent")
    return
  }
  // Guard page is immediately below the data stack.
  #expect(extent.dataBase == extent.base + 4096)
  #expect(extent.guardBytes == 4096)
  // Shadow stack is beside the data stack, above its top.
  #expect(extent.shadowBase == extent.dataBase + extent.dataBytes)
  // The guard page is inaccessible to ordinary accesses.
  #expect(extent.ordinaryAccess(at: extent.base, length: 16) == .inaccessible)
  #expect(extent.ordinaryAccess(at: extent.dataBase, length: 16) == .data)
  // A range crossing guard into data is invalid rather than partially allowed.
  #expect(extent.ordinaryAccess(at: extent.dataBase - 8, length: 16) == .crossesRegions)
}

// MARK: - §34.1 Allocator: type isolation, zeroing, tagging, failure

@Test func allocatorSuiteAllocationsAreZeroFilled() {
  // §14.3: all kernel allocations are zero-filled, even when the backing
  // storage held non-zero bytes before provisioning.
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 4096)
  for i in raw.indices { raw[i] = 0xbc }
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 2)
  slabs.withUnsafeMutableBufferPointer { meta in
    guard var arena = HeapArena(storage: raw, metadata: meta, policy: .noHardwareTags),
      arena.provision(typeID: 111, sizeClass: 32, slots: 2)
    else {
      Issue.record("arena setup")
      return
    }
    guard let a = arena.allocate(size: 32, alignment: 16, typeID: 111) else {
      Issue.record("allocate")
      return
    }
    #expect(UnsafeRawBufferPointer(start: a, count: 32).allSatisfy { $0 == 0 })
  }
}

@Test func allocatorSuiteTypeIsolationAndQuarantine() {
  // §14.2: a zone serves exactly one type/size key; §14.3: without MTE, freed
  // memory is held in quarantine before reuse.
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 4096)
  for i in raw.indices { raw[i] = 0 }
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 2)
  slabs.withUnsafeMutableBufferPointer { meta in
    guard var arena = HeapArena(storage: raw, metadata: meta, policy: .noHardwareTags),
      arena.provision(typeID: 111, sizeClass: 32, slots: 1),
      arena.provision(typeID: 222, sizeClass: 32, slots: 1)
    else {
      Issue.record("arena setup")
      return
    }
    // A type without a provisioned zone is refused even at the same size.
    let wrongType = arena.allocate(size: 32, alignment: 16, typeID: 333)
    #expect(wrongType == nil)
    guard let a = arena.allocate(size: 32, alignment: 16, typeID: 111) else {
      Issue.record("allocate")
      return
    }
    let freed = arena.free(a)
    #expect(freed)
    // The freed slot is in quarantine: it cannot be reallocated yet.
    let tooEarly = arena.allocate(size: 32, alignment: 16, typeID: 111)
    #expect(tooEarly == nil)
    // Nor can another type ever occupy it.
    let otherType = arena.allocate(size: 32, alignment: 16, typeID: 222)
    #expect(otherType != nil && otherType != a)
    guard let batch = arena.beginQuarantine() else {
      Issue.record("quarantine batch")
      return
    }
    let completed = arena.completeQuarantine(batch)
    #expect(completed)
    // After the quarantine epoch ends the slot is reused only for its own type.
    let reused = arena.allocate(size: 32, alignment: 16, typeID: 111)
    #expect(reused == a)
  }
}

@Test func allocatorSuiteFailureBehaviorAtExhaustion() {
  // §14.5/§14.2: exhaustion fails the allocation; a zone never reaches into
  // another zone's memory to satisfy a request.
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 2048, alignment: 1024)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 2048)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  slabs.withUnsafeMutableBufferPointer { meta in
    guard var arena = HeapArena(storage: raw, metadata: meta, policy: .noHardwareTags),
      arena.provision(typeID: 1, sizeClass: 16, slots: 4)
    else {
      Issue.record("arena setup")
      return
    }
    var held: [UnsafeMutableRawPointer] = []
    for _ in 0..<4 {
      guard let p = arena.allocate(size: 16, alignment: 16, typeID: 1) else {
        Issue.record("capacity")
        return
      }
      held.append(p)
    }
    let overflow = arena.allocate(size: 16, alignment: 16, typeID: 1)
    #expect(overflow == nil)
  }
}

@Test func allocatorSuiteLargeAllocationsCarryGuardPages() {
  // §14.4: allocations larger than 64 KiB are mapped individually with guard
  // pages — one full guard page on each side.
  guard let layout = largeAllocationLayout(size: 65537, alignment: 4096, pageSize: 4096) else {
    Issue.record("layout")
    return
  }
  #expect(layout.guardBytes == 4096)
  #expect(layout.totalBytes == layout.alignedBytes + 2 * 4096)
  // At or below 64 KiB with base alignment is not an individual mapping.
  #expect(largeAllocationLayout(size: 65536, alignment: 4096, pageSize: 4096) == nil)
  // Same rule at the 16 KiB aarch64 page size.
  guard let wide = largeAllocationLayout(size: 65537, alignment: 16384, pageSize: 16384) else {
    Issue.record("wide layout")
    return
  }
  #expect(wide.guardBytes == 16384)
}

@Test func allocatorSuiteMteTaggingAndQuarantinePolicy() {
  // §14.3: on MTE the heap is tagged with random tags and retagged on free —
  // never substituted by quarantine; without randomness the MTE arena
  // refuses to initialize.
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 1024, alignment: 1024)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 1024)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  slabs.withUnsafeMutableBufferPointer { meta in
    let missingRandomness = HeapArena(storage: raw, metadata: meta, policy: .synchronousMTE)
    let missingRejected = missingRandomness == nil
    #expect(missingRejected)
  }
  // Retagging never reproduces the tag being retired. The logical tagged
  // pointer also preserves the kernel high half: bits 56...59 are the tag,
  // while untagging sign-extends bit 55 rather than aliasing high memory into
  // the low half.
  for tag: UInt8 in 0..<16 {
    #expect(HeapTags.retagged(tag, random: UInt8(tag &+ 1)) != tag)
  }
  let kernelHigh = UInt(0xffff_8000_0000_1000)
  let taggedHigh = HeapTags.tag(kernelHigh, tag: 7, mode: .synchronousMTE)
  #expect(HeapTags.tagOf(taggedHigh) == 7)
  #expect(taggedHigh & (UInt(1) << 63) != 0)
  #expect(HeapTags.untag(taggedHigh) == kernelHigh)
  #expect(HeapTags.tag(kernelHigh, tag: 3, mode: .noHardwareTags) == kernelHigh)
}

// MARK: - §13/§14 physical memory ownership

@Test func memorySuitePhysicalInventoryNeverAllocatesExcludedOrPartialPages() {
  // TW-005 page granularity is part of ownership: an unaligned edge cannot
  // expose a partial 16 KiB aarch64 page, and excluded memory inside one
  // buddy leaf remains zero in that leaf's usable bitmap.
  let entries = [
    PhysicalMemoryMapEntry(base: 0x2000, length: 0x1e000, kind: .usable),
    PhysicalMemoryMapEntry(base: 0x20000, length: 0x4000, kind: .reserved),
    PhysicalMemoryMapEntry(base: 0x24000, length: 0x4000, kind: .acpiReclaimable),
    PhysicalMemoryMapEntry(base: 0x28000, length: 0x8000, kind: .usable),
  ]
  entries.withUnsafeBufferPointer { map in
    var arenaStorage = [PageArena](repeating: makeArena(0, pageSize: 4096, usable: 0), count: 1)
    arenaStorage.withUnsafeMutableBufferPointer { arenas in
      guard let inventory = carvePhysicalMemoryArenas(
        map, pageSize: 16384, into: arenas, reclaimACPI: true)
      else {
        Issue.record("physical inventory")
        return
      }
      #expect(inventory.arenaCount == 1)
      // Whole 16 KiB pages 1...7, reclaimed page 9 and pages 10...11 are
      // usable. Partial page 0, reserved page 8 and every unmentioned page
      // stay excluded.
      #expect(inventory.usablePages == 10)
      #expect(arenas[0].base == 0)
      #expect(arenas[0].usable == (UInt64(0x7f) << 1) | (UInt64(0b111) << 9))
    }
  }
}
