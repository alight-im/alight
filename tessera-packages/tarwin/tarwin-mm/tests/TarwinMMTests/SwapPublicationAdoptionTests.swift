import TarwinMM
import Testing

private struct AdoptionTestTable: MatchTable {
  var entries = [UInt16](repeating: 0, count: 4096)

  mutating func clear() {
    for index in entries.indices { entries[index] = 0 }
  }

  func previous(_ bucket: UInt16) -> UInt16 { entries[Int(bucket)] }

  mutating func record(_ bucket: UInt16, positionPlusOne: UInt16) {
    entries[Int(bucket)] = positionPlusOne
  }
}

/// One compressed anonymous page with the pool, ledger, key, ciphertext image
/// and disjoint scratch storage needed to exercise split publication and
/// owner adoption. All storage is fixed for exactly the body's lifetime.
private func withCompressedAdoptionFixture(
  _ body: (
    borrowing MemoryObjectSpace, inout CompressedSegment, inout SwapLedger,
    MemoryObjectHandle, borrowing BootSwapKey,
    UnsafeMutableBufferPointer<UInt8>, UnsafeMutableBufferPointer<UInt8>,
    UnsafeMutableBufferPointer<UInt8>, UnsafeMutableBufferPointer<UInt8>
  ) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 3)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 3)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 3)
  var memoryIndex = MemoryObjectSpaceIndex()
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 3 * 4096, alignment: 4096)
  defer { backing.deallocate() }

  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 3 * 4096)
        guard let space = MemoryObjectSpace(
          objects: objects, entries: entries, pages: pages, bytes: bytes,
          index: &memoryIndex, pageCapacity: 1, pageSize: 4096)
        else { Issue.record("space"); return }

        var compressedBytes = [UInt8](repeating: 0, count: 4096)
        var compressedSlots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
        var swapSlots = [SwapSlot](repeating: SwapSlot(), count: 2)
        var imageBytes = [UInt8](repeating: 0, count: 8192)
        compressedBytes.withUnsafeMutableBufferPointer { poolStorage in
          compressedSlots.withUnsafeMutableBufferPointer { compressedSlotBuffer in
            swapSlots.withUnsafeMutableBufferPointer { swapSlotBuffer in
              imageBytes.withUnsafeMutableBufferPointer { image in
                guard var pool = CompressedSegment(
                  identity: 7331, storage: poolStorage, slots: compressedSlotBuffer)
                else { Issue.record("pool"); return }
                var ledger = SwapLedger(slots: swapSlotBuffer)
                guard let object = space.create(kind: .anonymous, pages: 1)
                else { Issue.record("create"); return }

                let inputMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                let scratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                let secondScratchMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                let keyMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 32)
                let nonceMemory = UnsafeMutablePointer<UInt8>.allocate(capacity: 24)
                defer {
                  inputMemory.deallocate()
                  scratchMemory.deallocate()
                  secondScratchMemory.deallocate()
                  keyMemory.deallocate()
                  nonceMemory.deallocate()
                }
                for i in 0..<4096 { inputMemory[i] = i % 128 < 112 ? 0x63 : UInt8(i % 239) }
                for i in 0..<32 { keyMemory[i] = UInt8(i &+ 19) }
                let input = UnsafeRawBufferPointer(start: inputMemory, count: 4096)
                let scratch = UnsafeMutableBufferPointer(start: scratchMemory, count: 4096)
                let secondScratch = UnsafeMutableBufferPointer(
                  start: secondScratchMemory, count: 4096)
                let nonceScratch = UnsafeMutableBufferPointer(start: nonceMemory, count: 24)
                guard let key = BootSwapKey(
                  key: UnsafeMutableBufferPointer(start: keyMemory, count: 32))
                else { Issue.record("key"); return }

                let inputWritten = space.write(object, offset: 0, from: input)
                #expect(inputWritten)
                var table = AdoptionTestTable()
                let compressed = space.compressPage(
                  object, page: 0, tagged: false, scratch: scratch,
                  pool: &pool, table: &table)
                #expect(compressed)
                body(
                  space, &pool, &ledger, object, key, scratch, secondScratch,
                  nonceScratch, image)
              }
            }
          }
        }
      }
    }
  }
}

/// Copy one compressed block and publish it through the memory-image write
/// primitive. This deliberately leaves object owners compressed so the test
/// exercises adoption rather than the monolithic conversion convenience.
private func publishFixtureCompressedFrame(
  _ compressed: CompressedPage,
  pool: borrowing CompressedSegment,
  ledger: inout SwapLedger,
  key: borrowing BootSwapKey,
  scratch: UnsafeMutableBufferPointer<UInt8>,
  nonceScratch: UnsafeMutableBufferPointer<UInt8>,
  image: UnsafeMutableBufferPointer<UInt8>
) -> (slot: Int, nonce: UInt64, compressedBytes: Int)? {
  let stored = Int(compressed.storedBytes)
  guard stored > 0, stored <= scratch.count else { return nil }
  let bytes = UnsafeMutableBufferPointer(start: scratch.baseAddress, count: stored)
  guard pool.copyStoredBytes(compressed, into: bytes) else { return nil }
  guard let slot = swapWriteFrame(
    ledger: &ledger, key: key, compressed: UnsafeRawBufferPointer(bytes),
    logicalBytes: 4096, tagged: false, codec: .lz4Reclaim,
    swapOutput: { _ in image }, nonceScratch: nonceScratch),
    let nonce = ledger.nonce(slot)
  else { return nil }
  return (slot, nonce, stored)
}

@Test func adoptionRetargetsEveryCloneOwnerOfPublishedCompressedSwap() {
  withCompressedAdoptionFixture { space, pool, ledger, object, key, scratch, _, nonceScratch, image in
    guard let clone = space.clone(object, compressedPool: &pool, swapLedger: &ledger),
      let compressed = space.compressedReference(object, page: 0)
    else { Issue.record("clone or compressed reference"); return }
    let representative = space.compressedOwnerReference(compressed)
    #expect(representative?.page == 0)
    #expect(representative.map { space.info($0.handle) != nil } == true)

    guard let published = publishFixtureCompressedFrame(
      compressed, pool: pool, ledger: &ledger, key: key, scratch: scratch,
      nonceScratch: nonceScratch, image: image)
    else { Issue.record("publication"); return }

    let adoption = space.adoptCompressedSwapPublication(
      compressed,
      slot: published.slot,
      nonce: published.nonce,
      compressedBytes: published.compressedBytes,
      logicalBytes: 4096,
      tagged: false,
      codec: .lz4Reclaim,
      pool: &pool,
      ledger: &ledger)
    #expect(adoption == .adopted(owners: 2))
    #expect(space.pageSwapped(object, page: 0) == true)
    #expect(space.pageSwapped(clone, page: 0) == true)
    #expect(space.pageCompressed(object, page: 0) == false)
    #expect(space.pageCompressed(clone, page: 0) == false)
    #expect(pool.usedBytes == 0)
    #expect(ledger.referenceCount(published.slot) == 2)

    // Destruction retires one reference per owner. The exact shared slot is
    // inactive only after both clone owners have released it.
    let objectDestroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
    #expect(objectDestroyed)
    #expect(ledger.referenceCount(published.slot) == 1)
    let cloneDestroyed = space.destroy(clone, compressedPool: &pool, swapLedger: &ledger)
    #expect(cloneDestroyed)
    #expect(ledger.activeSlotCount() == 0)
  }
}

@Test func adoptionRefusesConsumedOrMismatchedPublicationWithoutMutation() {
  withCompressedAdoptionFixture { space, pool, ledger, object, key, scratch, _, nonceScratch, image in
    guard let compressed = space.compressedReference(object, page: 0),
      let published = publishFixtureCompressedFrame(
        compressed, pool: pool, ledger: &ledger, key: key, scratch: scratch,
        nonceScratch: nonceScratch, image: image)
    else { Issue.record("publication"); return }

    let mismatched = space.adoptCompressedSwapPublication(
      compressed,
      slot: published.slot,
      nonce: published.nonce,
      compressedBytes: published.compressedBytes + 1,
      logicalBytes: 4096,
      tagged: false,
      codec: .lz4Reclaim,
      pool: &pool,
      ledger: &ledger)
    #expect(mismatched == .invalidPublication)
    #expect(space.pageCompressed(object, page: 0) == true)
    #expect(space.pageSwapped(object, page: 0) == false)

    // A second reference means the publication may already belong to memory.
    // Adoption must fail closed and leave both compressed backing and the
    // ledger exactly intact; abandoning in that state would risk memory loss.
    let retained = ledger.retainSlot(published.slot)
    #expect(retained)
    let consumed = space.adoptCompressedSwapPublication(
      compressed,
      slot: published.slot,
      nonce: published.nonce,
      compressedBytes: published.compressedBytes,
      logicalBytes: 4096,
      tagged: false,
      codec: .lz4Reclaim,
      pool: &pool,
      ledger: &ledger)
    #expect(consumed == .publicationAlreadyConsumed)
    #expect(space.pageCompressed(object, page: 0) == true)
    #expect(space.pageSwapped(object, page: 0) == false)
    #expect(pool.usedBytes != 0)
    #expect(ledger.referenceCount(published.slot) == 2)

    // The test itself removes its artificial extra reference and then the
    // initial transaction reference, leaving the compressed owner untouched.
    let firstRetired = ledger.retire(published.slot)
    let secondRetired = ledger.retire(published.slot)
    #expect(firstRetired)
    #expect(secondRetired)
    #expect(ledger.activeSlotCount() == 0)
    let objectDestroyed = space.destroy(object, compressedPool: &pool, swapLedger: &ledger)
    #expect(objectDestroyed)
    #expect(pool.usedBytes == 0)
  }
}
